"""Replacing a persona somebody killed (RFC 0001 C4, R3/R5).

The same state machine ``invention/service.py`` runs, against its own table: a
job is claimed out of ``queued`` into ``running``, calls the model once with
retries, and then writes exactly one terminal status as a compare-and-swap. The
claim discipline is not decoration -- a redrive landing on a genuinely in-flight
job is the ordinary case after a rolling restart, and the ``WHERE status =
'running'`` on the terminal write is the only thing that stops two tasks from
each appending their own replacement to the same floor.

Model calls go through ``invention.service``'s semaphore rather than one of
their own: the cap exists because a local model stampedes, and the model does
not care which table asked. They are wrapped in ``RecordingModelClient`` for
the same reason -- D-LLM asks every model round-trip for a ``model_call`` row,
and a pipeline missing from that table is invisible to every audit built on
it. The window a backfill row carries is the body and the floor it fell on,
since a death is what this pipeline is asked about; there is no motif.

Work runs in a task with a session of its own, mirroring ``invention.service``:
a job failing must not roll back the link frame that reported the death.

A wanderer is never backfilled (RFC 0019 A3, D-WANDER as proposed, not yet in
ARCHITECTURE.md): a persona that carries a ``kind`` is one the game wanders, so
the oracle replaces only a static, kind-less one (D-NPC). The gate has three
layers: ``schedule_backfill`` enqueues nothing for a wanderer, ``_work``
rejects a row enqueued before this build without calling the model, and
``floors.writers.apply_backfill`` refuses to retire one.
"""

from __future__ import annotations

import dataclasses
import logging
from typing import Any
from uuid import UUID

from pydantic import ValidationError
from sqlalchemy import update
from sqlalchemy.ext.asyncio import AsyncSession
from sqlmodel import col

from isekai_oracle.contract.common import RoomKind
from isekai_oracle.contract.floor import Floor, Persona
from isekai_oracle.contract.link_death import DeathPayload
from isekai_oracle.core.config import AUX_JOB_BOUND_ERROR_KEY, settings
from isekai_oracle.core.logging import get_logging_context
from isekai_oracle.domain import social
from isekai_oracle.floors import fill as floor_fill
from isekai_oracle.floors import personas as persona_builder
from isekai_oracle.floors import service as floor_service
from isekai_oracle.floors import stat_block, turn
from isekai_oracle.floors import writers as floor_writers
from isekai_oracle.invention import service as invention_service
from isekai_oracle.invention.client import BACKFILL_MODEL_OPTIONS, ModelClient
from isekai_oracle.invention.model_calls import CallProvenance, RecordingModelClient, classify_client_kind
from isekai_oracle.invention.parse import parse_text_reply
from isekai_oracle.invention.prompt import BackfillPromptInput, build_backfill_prompt
from isekai_oracle.models.activity_log import ActivityLog
from isekai_oracle.models.backfill_job import BackfillJob
from isekai_oracle.models.invention_job import JobStatus
from isekai_oracle.models.model_call import ModelCallKind
from isekai_oracle.motifs import run_summary
from isekai_oracle.services import job_runner, link_service

LOGGER = logging.getLogger(__name__)

_JOB_RUNNER = job_runner.BackgroundJobs()


def default_model_client() -> ModelClient:
    """The same client the invention pipeline uses, resolved the same way.

    A module-level indirection rather than a direct call so a test can replace
    it here without also replacing invention's, which would make one suite's
    stub answer the other suite's prompts.
    """
    return invention_service.default_model_client(request_options=BACKFILL_MODEL_OPTIONS)


async def _names_a_wanderer(session: AsyncSession, world: str, persona_id: str) -> bool:
    """Whether ``persona_id``'s own document names a persona the game wanders (RFC 0019 A3).

    The home floor and rotation come off the id, not the death frame: a
    wanderer dies wherever it wandered to. A persona id with no floor, a floor
    that is not stored, a persona the floor does not name, and a document the
    fill cannot read are all "no": the pipeline's existing handling stands.
    """
    home = persona_builder.persona_floor(persona_id)
    if home is None:
        return False
    try:
        document = await floor_fill.read_floor(
            session, world, home, rotation=persona_builder.persona_rotation(persona_id)
        )
    except floor_fill.FloorMigrationRequiredError:
        return False
    persona = None if document is None else document.persona(persona_id)
    return persona is not None and persona_builder.is_wanderer(persona)


async def schedule_backfill(session: AsyncSession, world: str, death: DeathPayload) -> UUID | None:
    """Record a death as a queued job and start working it, or ``None`` if nothing is owed.

    An anonymous body has no persona for the oracle to replace, so a death
    naming one is dropped here rather than enqueued and rejected later -- there
    is no failure to record, only nothing to do. A wanderer's death owes nothing
    either (RFC 0019 A3): its home floor's document names it a wanderer, so no
    row is written. Logs nothing on the way in, the
    same division ``invention.service.enqueue`` keeps: every terminal outcome is
    named below, and a line at the enqueue step would only ever say "a thing was
    asked for".

    Takes the wire payload whole rather than four unpacked fields: three of
    them are strings, and a caller that transposed two would enqueue a job
    that looked entirely valid.
    """
    dead_persona_id = social.persona_id_from_actor(death.actor)
    if dead_persona_id is None or await _names_a_wanderer(session, world, dead_persona_id):
        return None

    job = BackfillJob(
        world=world,
        floor=death.floor,
        dead_persona_id=dead_persona_id,
        dead_actor=death.actor,
        killer=death.killer,
        t_ms=death.t_ms,
        status=JobStatus.QUEUED,
    )
    session.add(job)
    # Committed before the task is scheduled: the task opens a session of its
    # own, and a row it cannot see yet is a job that runs against nothing.
    await session.commit()
    await session.refresh(job)
    _schedule(job.id)
    return job.id


async def redrive_unfinished(session: AsyncSession, model_client: ModelClient | None = None) -> int:
    """Restart every job a previous process left queued or running, returning how many.

    Same shape and same reasoning as ``invention.service.redrive_unfinished``: a
    row stuck in ``running`` is the whole reason the table exists, and resetting
    it to ``queued`` is safe only because the terminal write is a
    compare-and-swap -- whichever of the racing tasks commits first wins, and the
    loser writes nothing rather than appending a second replacement.
    """
    return await job_runner.redrive_unfinished(session, BackfillJob, _schedule, model_client)


async def drain_jobs() -> None:
    """Wait for every scheduled backfill to finish. For shutdown, and for tests that assert on one."""
    await _JOB_RUNNER.drain()


def _schedule(job_id: UUID, model_client: ModelClient | None = None) -> None:
    _JOB_RUNNER.schedule(run_backfill_job, job_id, model_client)


async def run_backfill_job(job_id: UUID, model_client: ModelClient | None = None) -> None:
    """Drive one job to a terminal status, in a session of its own.

    Swallows its own failures: this runs detached from the link frame that
    reported the death, so an exception here has no caller left to inform.
    """
    await job_runner.run_detached(job_id, model_client, _work, LOGGER, "backfill_job_crashed")


@dataclasses.dataclass(frozen=True, slots=True)
class _Terminal:
    """One terminal write's fields, gathered so the CAS below takes two arguments, not seven.

    Mirrors ``invention.service._JudgedJob``, and for the same reason: every
    branch that ends a job sets the same handful of columns and differs only in
    which status and which reason.
    """

    job_id: UUID
    status: JobStatus
    attempts: int = 0
    error: str | None = None
    response_json: dict[str, Any] | None = None
    new_persona_id: str | None = None


async def _work(session: AsyncSession, job_id: UUID, model_client: ModelClient | None) -> None:
    """Claim one job and drive it to a terminal status.

    The claim only ever accepts a ``queued`` row, so of two tasks racing the
    ``FOR UPDATE`` lock the second re-reads ``running`` and bails. Everything
    after the claim works off local variables rather than the ORM object, for
    the reason ``invention.service._work`` spells out: a redrive can reset the
    row mid-flight, and re-reading it would silently pick up someone else's
    state.
    """
    job = await job_runner.claim_job(session, BackfillJob, job_id)
    if job is None:
        return
    world, floor = job.world, job.floor
    dead_persona_id, killer, dead_actor = job.dead_persona_id, job.killer, job.dead_actor

    # The job carries no rotation: the dead persona's id names the document it
    # stood on (RFC 0010 D-WHEEL),
    # so a job queued before a turn completes against the floor it was queued for.
    document = await floor_fill.read_floor(
        session, world, floor, rotation=persona_builder.persona_rotation(dead_persona_id)
    )
    dead = None if document is None else document.persona(dead_persona_id)
    context = _backfill_job_context(job_id, world, floor, dead_persona_id, attempts=0)
    if document is None or dead is None:
        reason = "the floor no longer names this persona"
        await _finish(
            session,
            _Terminal(job_id, JobStatus.REJECTED, error=reason),
            context | {"reason": reason},
        )
        return
    if persona_builder.is_wanderer(dead):
        # A row queued before this build and redriven after it (RFC 0019 A3): the
        # game wanders this persona, so no replacement is owed and no model is asked.
        reason = "a wanderer is not backfilled"
        await _finish(session, _Terminal(job_id, JobStatus.REJECTED, error=reason), context | {"reason": reason})
        return
    if dead.retired:
        # A redrive of a job whose floor write already landed. Not a failure and
        # not a second replacement: the one this job was for is already standing,
        # so it terminates without calling the model at all.
        await _finish(
            session,
            _Terminal(job_id, JobStatus.GRANTED),
            context | {"new_persona_id": None, "reason": "the replacement already stands"},
        )
        return

    # Draft the deterministic identity before writing its voice. The old text is
    # only a valid placeholder; this draft is never persisted. From here on the
    # document's own rotation decides the seed and the minted id.
    # ``ISEKAI_SPAWN_ATTRIBUTES`` is read here, once per job (RFC 0012 A2): on,
    # the replacement and her spawn carry a block keyed on her new id; off,
    # neither does, exactly as before.
    rotation = document.rotation or 0
    replacement = persona_builder.backfill_persona(
        persona_builder.MintContext(
            floor, floor_service.seed_for_world(world, rotation), rotation, stat_block.derivation_enabled()
        ),
        room=dead.room,
        text=dead.text,
        existing=document.personas,
    )
    # From rotation one the replacement speaks knowing what happened on this
    # floor last time (RFC 0010 A3); rotation zero reads no record.
    previous = await turn.previous_run(session, world, rotation)
    prompt = build_backfill_prompt(
        BackfillPromptInput(
            dead_name=dead.name,
            archetype=dead.archetype,
            room_kind=room_kind(document, dead.room),
            killer=killer,
            world_flavor=settings.world_flavor,
            replacement_name=replacement.name,
            replacement_archetype=replacement.archetype,
            replacement_disposition=replacement.disposition,
            stair_record=run_summary.floor_section(previous, floor),
        )
    )
    prompt_hash = invention_service.compute_prompt_hash(prompt)
    await session.execute(update(BackfillJob).where(col(BackfillJob.id) == job_id).values(prompt_hash=prompt_hash))
    # Ends this task's transaction before the retry loop, so a burst of jobs
    # cannot hold the connection pool for the several minutes a live model
    # retry can take -- the same reason invention's own prompt-hash commit is
    # placed here rather than after the call.
    await session.commit()

    client = model_client or default_model_client()
    recorder = RecordingModelClient(
        client,
        CallProvenance(
            kind=ModelCallKind.BACKFILL,
            backfill_job_id=job_id,
            client_kind=classify_client_kind(client),
            # No motif: this call is asked about a death, not about a pattern of
            # play. The window that justifies it is the body and the floor it
            # fell on, which is the provenance D-LLM asks for.
            motif_id=None,
            event_ids=[dead_actor, f"floor:{floor}"],
            prompt_hash=prompt_hash,
            model=settings.oracle_model_name,
            base_url=settings.oracle_model_base_url,
        ),
        malformed_check=_backfill_is_malformed,
    )
    async with invention_service.model_call_semaphore().slot():
        # Bounded from slot acquisition (#873): time queued for the slot is not the model hanging.
        bound = invention_service.aux_job_bound_s()
        raw, attempts, transport_error = await invention_service.bounded_call(
            recorder,
            prompt,
            invention_service.complete_with_retry,
            bound=bound,
            bound_name=AUX_JOB_BOUND_ERROR_KEY,
        )
    context = _backfill_job_context(job_id, world, floor, dead_persona_id, attempts)

    if raw is None:
        audit = (
            invention_service.aux_job_bound_transition_audit(
                job_id, kind=ModelCallKind.BACKFILL, bound=bound, attempts=attempts, service_account=killer
            )
            if isinstance(transport_error, invention_service.JobBoundExceededError)
            else None
        )
        await _finish(
            session,
            _Terminal(job_id, JobStatus.FAILED, attempts=attempts, error=str(transport_error)),
            context | {"error": str(transport_error)},
            audit=audit,
        )
        return

    # Both ways a reply can fail to become a persona are the same refusal, and
    # neither is retried: asking again gets the same illegal answer.
    try:
        text = parse_text_reply(raw)
        replacement = Persona.model_validate(replacement.model_dump() | {"text": text})
    except (ValueError, ValidationError) as exc:
        reason = _reason(exc)
        await _finish(
            session,
            _Terminal(
                job_id,
                JobStatus.REJECTED,
                attempts=attempts,
                error=reason,
                response_json={"raw": raw},
            ),
            context | {"reason": reason},
        )
        return

    # The floor write lands before the terminal claim, not after: `apply_backfill`
    # is idempotent (a replacement already in the list is a no-op), so a crash
    # between the two leaves a `running` job that a redrive re-enters, sees the
    # dead persona already `retired`, and finishes without calling the model
    # again (the branch above). Claiming first, the old order, could instead
    # leave a job permanently marked `GRANTED` with no floor write behind it --
    # success on record, nothing on the floor, and no retry would ever look.
    await floor_writers.apply_backfill(session, world, floor, dead_persona_id, replacement)
    link_service.mark_refresh_due(floor)
    await _finish(
        session,
        _Terminal(
            job_id,
            JobStatus.GRANTED,
            attempts=attempts,
            response_json={"raw": raw, "text": text},
            new_persona_id=replacement.id,
        ),
        context | {"dead_persona_id": dead_persona_id, "new_persona_id": replacement.id},
    )


def _reason(exc: Exception) -> str:
    """One readable line out of either refusal, since the two carry it differently."""
    if isinstance(exc, ValidationError):
        return str(exc.errors()[0]["msg"])
    return str(exc)


async def _finish(
    session: AsyncSession, terminal: _Terminal, context: dict[str, Any], *, audit: ActivityLog | None = None
) -> None:
    """Write one terminal status and log the event that names it.

    One helper rather than a branch per outcome, because every terminal here
    does the same two things and differs only in which event it names -- and a
    claim lost during any of them is the same warning.
    """
    await job_runner.finish(
        session,
        BackfillJob,
        terminal,
        context,
        job_runner.FinishConfig(_TERMINAL_EVENTS, "backfill_job_claim_lost", LOGGER, audit),
    )


_TERMINAL_EVENTS = {
    JobStatus.GRANTED: "backfill_job_completed",
    JobStatus.REJECTED: "backfill_job_rejected",
    JobStatus.FAILED: "backfill_job_failed",
}


def _backfill_is_malformed(raw: str) -> bool:
    """Whether ``raw`` has a persona line in it at all.

    The default classifier parses for a skill document, which a persona reply
    never is -- left to it, every backfill call would be recorded ``MALFORMED``
    and ``model_calls_total`` would read as evidence about the model when it was
    evidence about the wrong parser. Deliberately the real ``parse_text_reply``
    rather than a cheaper check, for the reason ``invention.model_calls._is_malformed``
    gives: the question is exactly "would ``_work`` call this unusable", and only
    one function answers it.
    """
    try:
        parse_text_reply(raw)
    except ValueError:  # JSONDecodeError is one of these
        return True
    return False


def room_kind(document: Floor, room_id: str) -> str:
    """The kind of room somebody fell in, for a spoken-line prompt's sense of place.

    Falls back to the shared vocabulary's ordinary room rather than raising: a
    body whose room has gone missing is a floor document problem, and it must
    not cost the floor its replacement body or the boss its taunt.
    """
    room = next((entry for entry in document.rooms if entry.id == room_id), None)
    return RoomKind.CHAMBER.value if room is None else room.kind.value


def _backfill_job_context(job_id: UUID, world: str, floor: int, dead_persona_id: str, attempts: int) -> dict[str, Any]:
    return {
        **get_logging_context(),
        "job_id": str(job_id),
        "world": world,
        "floor": floor,
        "dead_persona_id": dead_persona_id,
        "attempts": attempts,
    }
