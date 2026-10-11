"""Text a floor gets after it is generated, one ``generation_job`` at a time (RFC 0010 S3, #528).

The first kind is a persona's live line. ``floors.service.generate_floor``
stores the recorded text, and when the gate is on its winning insert enqueues
one job per persona in the same transaction; the scheduler ``main.lifespan``
registers starts them after the commit (``schedule_jobs``), and a boot's
``redrive_unfinished`` starts whatever a dead process left. The second kind is
a floor's name (RFC 0010 A3), enqueued beside the persona jobs from rotation
one for a floor the previous run touched; from rotation one, a persona's line
is asked with that floor's slice of the record too. The third is the account
from above (RFC 0010 A4): ``floors.turn``'s hook enqueues one in a death
close's own transaction, ``run_service.close_run`` hands it to the same
registered scheduler after the commit, and ``_account_job`` writes the
paragraph back to the world through ``turn.apply_account``. RFC 0010 A5 adds a
``GenerationJobKind`` member and an entry in ``_HANDLERS`` here, and needs no
change to ``main.py``.

The lifecycle is ``backfill_service``'s, on the shared ``job_runner``
primitives: claim a ``queued`` row into ``running``, ask the model through
``RecordingModelClient`` under the shared ``model_call_semaphore`` (D-LLM: every
round-trip owes a ``model_call`` row), write the floor, then end the job with
exactly one terminal compare-and-swap. The floor write lands before the
terminal write, so a crash between them leaves a ``running`` job that a
redrive re-enters, finds the persona already ``source: model`` (or the floor
named, or the world's account already written for the job's rotation), and
finishes without asking again.

Whatever goes wrong, the stored document keeps what it had -- the recorded
text, no name, or the world's previous paragraph: a failed or rejected job
logs ``persona_job_fallback``, ``floor_name_job_fallback`` or
``account_job_fallback`` and ends, and nothing retries it.
"""

from __future__ import annotations

import asyncio
import dataclasses
import logging
from collections.abc import Awaitable, Callable, Sequence
from typing import Any
from uuid import UUID

from pydantic import ValidationError
from sqlalchemy import update
from sqlalchemy.ext.asyncio import AsyncSession
from sqlmodel import col

from isekai_oracle.contract.floor import Floor, Persona
from isekai_oracle.contract.link_message import Account
from isekai_oracle.core.config import settings
from isekai_oracle.core.logging import get_logging_context
from isekai_oracle.floors import service as floor_service
from isekai_oracle.floors import turn
from isekai_oracle.invention import service as invention_service
from isekai_oracle.invention.client import PERSONA_MODEL_OPTIONS, ModelClient
from isekai_oracle.invention.model_calls import CallProvenance, RecordingModelClient, classify_client_kind
from isekai_oracle.invention.parse import parse_line_reply, parse_text_reply
from isekai_oracle.invention.prompt import (
    AccountPromptInput,
    FloorNamePromptInput,
    PersonaPromptInput,
    build_account_prompt,
    build_floor_name_prompt,
    build_persona_prompt,
)
from isekai_oracle.models.generation_job import GenerationJob, GenerationJobKind
from isekai_oracle.models.invention_job import JobStatus
from isekai_oracle.models.model_call import ModelCallKind
from isekai_oracle.motifs import run_summary
from isekai_oracle.services import backfill_service, job_runner, link_service

LOGGER = logging.getLogger(__name__)

_JOB_RUNNER = job_runner.BackgroundJobs()

GONE_OR_RETIRED = "the persona is retired or gone"
ALREADY_APPLIED = "the persona text was already applied"
FLOOR_GONE = "the floor to name is gone"
FLOOR_NOT_TOUCHED = "the previous run never reached this floor"
FLOOR_ALREADY_NAMED = "the floor was already named"
ACCOUNT_SUPERSEDED = "the wheel has turned past this account's rotation"
ACCOUNT_NO_RECORD = "the turn has no record to tell"
ACCOUNT_ALREADY_APPLIED = "the account for this rotation was already written"


def default_model_client() -> ModelClient:
    """The invention pipeline's client, asked for a persona line, a floor's name or the account from above.

    Zero-argument and module-level, as ``backfill_service.default_model_client``
    is, so a test can replace this service's client without answering another
    service's prompts. One client for every kind: a floor-name or account call
    is labelled with the persona line's ``persona_line`` schema, which asks for
    the same one-key ``{"text": ...}`` reply but carries neither the
    40-character name bound nor the 600-character account bound; each is
    checked after the call (``PersonaName``, ``Account``), never cut.
    """
    return invention_service.default_model_client(request_options=PERSONA_MODEL_OPTIONS)


def schedule_jobs(job_ids: Sequence[UUID]) -> None:
    """Start committed jobs. The scheduler ``main.lifespan`` registers with ``floors.service``."""
    for job_id in job_ids:
        _schedule(job_id)


async def redrive_unfinished(session: AsyncSession, model_client: ModelClient | None = None) -> int:
    """Restart every job a previous process left queued or running, returning how many.

    Safe for ``backfill_service.redrive_unfinished``'s reason: the terminal
    write is a compare-and-swap, and a job that finds its text already written
    finishes ``granted`` without a second call.
    """
    return await job_runner.redrive_unfinished(session, GenerationJob, _schedule, model_client)


async def drain_jobs() -> None:
    """Wait for every scheduled generation job to finish. For shutdown, and for tests that assert on one."""
    await _JOB_RUNNER.drain()


def _schedule(job_id: UUID, model_client: ModelClient | None = None) -> None:
    _JOB_RUNNER.schedule(run_generation_job, job_id, model_client)


async def run_generation_job(job_id: UUID, model_client: ModelClient | None = None) -> None:
    """Drive one job to a terminal status, in a session of its own, swallowing its own failures."""
    await job_runner.run_detached(job_id, model_client, _work, LOGGER, "generation_job_crashed")


@dataclasses.dataclass(frozen=True, slots=True)
class _JobKey:
    """What a claimed job is for, read off the row once and carried whole.

    Read once because a redrive can reset the row mid-flight (see
    ``backfill_service._work``), and carried whole so no helper takes six
    loose scalars.
    """

    job_id: UUID
    kind: GenerationJobKind
    world: str
    floor: int | None
    rotation: int
    subject: str


@dataclasses.dataclass(frozen=True, slots=True)
class _Terminal:
    """One terminal write's fields; ``job_runner.finish`` writes ``text`` as a column."""

    job_id: UUID
    status: JobStatus
    attempts: int = 0
    error: str | None = None
    response_json: dict[str, Any] | None = None
    text: str | None = None


@dataclasses.dataclass(frozen=True, slots=True)
class _Outcome:
    terminal: _Terminal
    context: dict[str, Any]


Handler = Callable[[AsyncSession, _JobKey, ModelClient | None], Awaitable[_Outcome]]


async def _work(session: AsyncSession, job_id: UUID, model_client: ModelClient | None) -> None:
    """Claim one job, run its kind's handler, and write the terminal status the handler chose."""
    job = await job_runner.claim_job(session, GenerationJob, job_id)
    if job is None:
        return
    key = _JobKey(job_id, job.kind, job.world, job.floor, job.rotation, job.subject)
    outcome = await _HANDLERS[key.kind](session, key, model_client)
    await job_runner.finish(
        session,
        GenerationJob,
        outcome.terminal,
        outcome.context,
        job_runner.FinishConfig(_TERMINAL_EVENTS, "generation_job_claim_lost", LOGGER),
    )


_TERMINAL_EVENTS = {
    JobStatus.GRANTED: "generation_job_completed",
    JobStatus.REJECTED: "generation_job_rejected",
    JobStatus.FAILED: "generation_job_failed",
}


async def _persona_job(session: AsyncSession, key: _JobKey, model_client: ModelClient | None) -> _Outcome:
    """Ask for one persona's line and write it onto the floor, or leave the recorded one standing."""
    document = await _read_document(session, key)
    persona = None if document is None else document.persona(key.subject)
    if document is None or persona is None or persona.retired:
        return _fallback(key, _Terminal(key.job_id, JobStatus.REJECTED, error=GONE_OR_RETIRED), GONE_OR_RETIRED)
    if persona.source == floor_service.PERSONA_TEXT_SOURCE_MODEL:
        # A redrive of a job whose floor write already landed: finished, with no second call.
        return _Outcome(_Terminal(key.job_id, JobStatus.GRANTED), _context(key, 0) | {"reason": ALREADY_APPLIED})

    previous = await turn.previous_run(session, key.world, key.rotation)
    prompt = build_persona_prompt(
        PersonaPromptInput(
            name=persona.name,
            archetype=persona.archetype,
            disposition=persona.disposition,
            room_kind=backfill_service.room_kind(document, persona.room),
            world_flavor=settings.world_flavor,
            stair_record=run_summary.floor_section(previous, document.floor),
        )
    )
    recorder = await _recorder(session, key, prompt, model_client)
    raw, attempts, error = await _ask(recorder, prompt)
    if raw is None:
        reason = error or "the model gave no reply"
        return _fallback(key, _Terminal(key.job_id, JobStatus.FAILED, attempts=attempts, error=reason), reason)
    return await _apply(session, key, _Reply(raw, attempts, persona, document.floor))


async def _floor_name_job(session: AsyncSession, key: _JobKey, model_client: ModelClient | None) -> _Outcome:
    """Ask for a floor's name from what happened on it, and write it once (RFC 0010 A3).

    Enqueued only for a floor the previous run touched, but checked again here:
    a floor that has no slice to be named after is rejected without a call.
    """
    document = await _read_document(session, key)
    if document is None:
        return _fallback(key, _Terminal(key.job_id, JobStatus.REJECTED, error=FLOOR_GONE), FLOOR_GONE)
    if document.name is not None:
        # A redrive of a job whose floor write already landed: finished, with no second call.
        return _Outcome(_Terminal(key.job_id, JobStatus.GRANTED), _context(key, 0) | {"reason": FLOOR_ALREADY_NAMED})
    previous = await turn.previous_run(session, key.world, key.rotation)
    section = run_summary.floor_section(previous, document.floor)
    if section is None:
        return _fallback(key, _Terminal(key.job_id, JobStatus.REJECTED, error=FLOOR_NOT_TOUCHED), FLOOR_NOT_TOUCHED)

    prompt = build_floor_name_prompt(
        FloorNamePromptInput(world_flavor=settings.world_flavor, floor=document.floor, stair_record=section)
    )
    recorder = await _recorder(session, key, prompt, model_client)
    raw, attempts, error = await _ask(recorder, prompt)
    if raw is None:
        reason = error or "the model gave no reply"
        return _fallback(key, _Terminal(key.job_id, JobStatus.FAILED, attempts=attempts, error=reason), reason)
    return await _apply_name(session, key, _NameReply(raw, attempts, document))


async def _account_job(session: AsyncSession, key: _JobKey, model_client: ModelClient | None) -> _Outcome:
    """Ask what the people above now say about the stair, and write it as the world's account (RFC 0010 A4).

    In order, each check before any call: an account already written for this
    rotation finishes ``granted`` (a redrive whose write landed, even after the
    wheel moved on); a world no longer at this rotation is ``rejected`` as
    superseded; a turn with no record to tell (a command turn, a run row gone
    or unreadable, an empty record at depth zero) is ``rejected``. The prompt
    continues from the paragraph the world serves now.
    """
    served = await turn.served_account(session, key.world)
    if served.rotation == key.rotation:
        # A redrive of a job whose world write already landed: finished, with no second call.
        return _Outcome(
            _Terminal(key.job_id, JobStatus.GRANTED), _context(key, 0) | {"reason": ACCOUNT_ALREADY_APPLIED}
        )
    if (await turn.peek_rotation(session, key.world)).rotation != key.rotation:
        return _fallback(key, _Terminal(key.job_id, JobStatus.REJECTED, error=ACCOUNT_SUPERSEDED), ACCOUNT_SUPERSEDED)
    section = run_summary.record_section(await turn.previous_run(session, key.world, key.rotation))
    if section is None:
        return _fallback(key, _Terminal(key.job_id, JobStatus.REJECTED, error=ACCOUNT_NO_RECORD), ACCOUNT_NO_RECORD)

    prompt = build_account_prompt(
        AccountPromptInput(world_flavor=settings.world_flavor, previous=served.text, stair_record=section)
    )
    recorder = await _recorder(session, key, prompt, model_client)
    raw, attempts, error = await _ask(recorder, prompt)
    if raw is None:
        reason = error or "the model gave no reply"
        return _fallback(key, _Terminal(key.job_id, JobStatus.FAILED, attempts=attempts, error=reason), reason)
    return await _apply_account(session, key, raw, attempts)


async def _read_document(session: AsyncSession, key: _JobKey) -> Floor | None:
    if key.floor is None:
        return None
    return await floor_service.read_floor(session, key.world, key.floor, rotation=key.rotation)


async def _recorder(
    session: AsyncSession, key: _JobKey, prompt: str, model_client: ModelClient | None
) -> RecordingModelClient:
    """Record the prompt hash, end this task's transaction, and wrap the client so every attempt is a row.

    The commit releases the pooled connection before a call that can take
    minutes; it does not expire this session's identity map, which is why
    ``floors.service`` refreshes the floor row when it locks it to apply.
    """
    prompt_hash = invention_service.compute_prompt_hash(prompt)
    await session.execute(
        update(GenerationJob).where(col(GenerationJob.id) == key.job_id).values(prompt_hash=prompt_hash)
    )
    await session.commit()
    client = model_client or default_model_client()
    return RecordingModelClient(
        client,
        CallProvenance(
            kind=_CALL_KINDS[key.kind],
            generation_job_id=key.job_id,
            client_kind=classify_client_kind(client),
            motif_id=None,
            event_ids=_event_ids(key),
            prompt_hash=prompt_hash,
            model=settings.oracle_model_name,
            base_url=settings.oracle_model_base_url,
        ),
        # The same one-key ``{"text": ...}`` reply a replacement line is, so the
        # same classifier; referenced rather than copied a third time.
        malformed_check=backfill_service._backfill_is_malformed,
    )


_CALL_KINDS: dict[GenerationJobKind, ModelCallKind] = {
    GenerationJobKind.PERSONA: ModelCallKind.PERSONA,
    GenerationJobKind.FLOOR_NAME: ModelCallKind.FLOOR_NAME,
    GenerationJobKind.ACCOUNT: ModelCallKind.ACCOUNT,
}
"""The ``model_call.kind`` each job kind's call is recorded under."""


def _event_ids(key: _JobKey) -> list[str]:
    """A call's provenance window: the persona and its floor, a floor name's floor, or an account's rotation.

    A floor-name job's subject is the floor document's id, so repeating it
    beside ``floor:<n>`` would add nothing. An account belongs to a turn, not a
    floor (its ``floor`` is ``None``); the job's subject names the turn's run.
    """
    if key.kind is GenerationJobKind.FLOOR_NAME:
        return [f"floor:{key.floor}"]
    if key.kind is GenerationJobKind.ACCOUNT:
        return [f"rotation:{key.rotation}"]
    return [key.subject, f"floor:{key.floor}"]


async def _ask(recorder: RecordingModelClient, prompt: str) -> tuple[str | None, int, str | None]:
    """The reply, the attempts spent on it, and why there is none if there is none.

    Only the time after a model-call slot is free counts against the bound:
    queueing behind conversation turns and backfills is not the model hanging.
    A cancelled attempt writes no ``model_call`` row (the recorder catches
    ``Exception``, not ``CancelledError``), but it was counted.
    """
    bound = settings.persona_job_bound_s
    async with invention_service.model_call_semaphore():
        try:
            # wall-clock: a bounded wait on a downstream round-trip (D-WALL); no run clock waits on this job.
            raw, attempts, transport_error = await asyncio.wait_for(
                invention_service.complete_with_retry(recorder, prompt), bound
            )
        except TimeoutError:
            return None, recorder.attempts, f"no reply within persona_job_bound_s ({bound} s)"
    return raw, attempts, None if transport_error is None else str(transport_error)


@dataclasses.dataclass(frozen=True, slots=True)
class _Reply:
    """A reply in hand, with the persona it is for and the floor that persona stands on."""

    raw: str
    attempts: int
    persona: Persona
    floor: int


async def _apply(session: AsyncSession, key: _JobKey, reply: _Reply) -> _Outcome:
    """Validate the line as a persona's text, write it, and say how the job ends (N5)."""
    try:
        text = parse_text_reply(reply.raw)
        Persona.model_validate(reply.persona.model_dump() | {"text": text})
    except (ValueError, ValidationError) as exc:
        reason = backfill_service._reason(exc)
        terminal = _Terminal(
            key.job_id, JobStatus.REJECTED, attempts=reply.attempts, error=reason, response_json={"raw": reply.raw}
        )
        return _fallback(key, terminal, reason)

    outcome = await floor_service.apply_persona_text(session, key.world, reply.floor, key.subject, text)
    context = _context(key, reply.attempts)
    if outcome is floor_service.PersonaTextOutcome.APPLIED:
        link_service.mark_refresh_due(reply.floor)
        return _Outcome(
            _Terminal(
                key.job_id,
                JobStatus.GRANTED,
                attempts=reply.attempts,
                response_json={"raw": reply.raw, "text": text},
                text=text,
            ),
            context,
        )
    if outcome is floor_service.PersonaTextOutcome.ALREADY_MODEL:
        # Another run wrote this persona's line while this one was asking: not
        # a failure, and not this job's text to claim or to announce.
        terminal = _Terminal(key.job_id, JobStatus.GRANTED, attempts=reply.attempts, response_json={"raw": reply.raw})
        return _Outcome(terminal, context | {"reason": ALREADY_APPLIED})
    terminal = _Terminal(
        key.job_id,
        JobStatus.REJECTED,
        attempts=reply.attempts,
        error=GONE_OR_RETIRED,
        response_json={"raw": reply.raw},
    )
    return _fallback(key, terminal, GONE_OR_RETIRED)


@dataclasses.dataclass(frozen=True, slots=True)
class _NameReply:
    """A floor-name reply in hand, with the document it would name."""

    raw: str
    attempts: int
    document: Floor


async def _apply_name(session: AsyncSession, key: _JobKey, reply: _NameReply) -> _Outcome:
    """Validate the name as the floor's ``name`` (at most 40 characters, never cut), write it, and end the job."""
    try:
        name = parse_line_reply(reply.raw)
        Floor.model_validate(reply.document.model_dump() | {"name": name})
    except (ValueError, ValidationError) as exc:
        reason = backfill_service._reason(exc)
        terminal = _Terminal(
            key.job_id, JobStatus.REJECTED, attempts=reply.attempts, error=reason, response_json={"raw": reply.raw}
        )
        return _fallback(key, terminal, reason)

    floor = reply.document.floor
    outcome = await floor_service.apply_floor_name(session, key.world, floor, key.rotation, name)
    context = _context(key, reply.attempts)
    if outcome is floor_service.FloorNameOutcome.APPLIED:
        link_service.mark_refresh_due(floor)
        terminal = _Terminal(
            key.job_id,
            JobStatus.GRANTED,
            attempts=reply.attempts,
            response_json={"raw": reply.raw, "text": name},
            text=name,
        )
        return _Outcome(terminal, context)
    if outcome is floor_service.FloorNameOutcome.ALREADY_NAMED:
        # Another run named this floor while this one was asking: not a failure, and not this job's name.
        terminal = _Terminal(key.job_id, JobStatus.GRANTED, attempts=reply.attempts, response_json={"raw": reply.raw})
        return _Outcome(terminal, context | {"reason": FLOOR_ALREADY_NAMED})
    terminal = _Terminal(
        key.job_id, JobStatus.REJECTED, attempts=reply.attempts, error=FLOOR_GONE, response_json={"raw": reply.raw}
    )
    return _fallback(key, terminal, FLOOR_GONE)


async def _apply_account(session: AsyncSession, key: _JobKey, raw: str, attempts: int) -> _Outcome:
    """Validate the paragraph as the contract's ``Account`` (at most 600 characters, never cut), write it, end the job.

    No ``mark_refresh_due``: the account is served on ``hello`` only.
    """
    try:
        text = parse_line_reply(raw)
        Account.model_validate({"rotation": key.rotation, "text": text})
    except (ValueError, ValidationError) as exc:
        reason = backfill_service._reason(exc)
        terminal = _Terminal(
            key.job_id, JobStatus.REJECTED, attempts=attempts, error=reason, response_json={"raw": raw}
        )
        return _fallback(key, terminal, reason)

    outcome = await turn.apply_account(session, key.world, key.rotation, text)
    if outcome is turn.AccountOutcome.APPLIED:
        terminal = _Terminal(
            key.job_id, JobStatus.GRANTED, attempts=attempts, response_json={"raw": raw, "text": text}, text=text
        )
        return _Outcome(terminal, _context(key, attempts))
    # The wheel turned while this job was asking: the late paragraph is dropped, never written over a newer turn.
    terminal = _Terminal(
        key.job_id, JobStatus.REJECTED, attempts=attempts, error=ACCOUNT_SUPERSEDED, response_json={"raw": raw}
    )
    return _fallback(key, terminal, ACCOUNT_SUPERSEDED)


def _fallback(key: _JobKey, terminal: _Terminal, reason: str) -> _Outcome:
    """Log that the document keeps what it had, and end the job with ``reason``.

    ``persona_job_fallback`` for a persona's line, ``floor_name_job_fallback``
    for a floor's name, ``account_job_fallback`` for the account from above:
    the event is named by the job's kind.
    """
    context = _context(key, terminal.attempts) | {"reason": reason}
    LOGGER.warning(f"{key.kind.value}_job_fallback", extra=context | {"status": terminal.status.value})
    return _Outcome(terminal, context)


def _context(key: _JobKey, attempts: int) -> dict[str, Any]:
    """Every ``generation_job_*`` event's fields. No actor id: nothing here names or embeds a player."""
    return {
        **get_logging_context(),
        "job_id": str(key.job_id),
        "kind": key.kind.value,
        "world": key.world,
        "floor": key.floor,
        "rotation": key.rotation,
        "subject": key.subject,
        "attempts": attempts,
    }


_HANDLERS: dict[GenerationJobKind, Handler] = {
    GenerationJobKind.PERSONA: _persona_job,
    GenerationJobKind.FLOOR_NAME: _floor_name_job,
    GenerationJobKind.ACCOUNT: _account_job,
}
"""One handler per kind. RFC 0010 A3, A4 and A5 each add a member and an entry, and nothing else here."""
