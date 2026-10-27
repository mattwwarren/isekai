"""Asking the model what an actor keeps doing that has no name yet (RFC 0001 C3).

The same state machine ``invention/service.py`` runs, against its own table: a
job is claimed out of ``queued`` into ``running``, calls the model with
retries, and then writes exactly one terminal status as a compare-and-swap. The
claim discipline is not decoration -- a redrive landing on a genuinely in-flight
job is the ordinary case after a rolling restart, and the ``WHERE status =
'running'`` on the terminal write is the only thing that stops two tasks from
each activating the same motif twice.

Three refusals are deliberately different things, and only two of them are the
model's fault. A transport failure is ``failed``: the model never answered, so
nothing was judged. An unparseable or ungrammatical reply is ``dropped``, and
is not retried, because asking the same question again gets the same illegal
answer. A duplicate is ``dropped`` too, but it is not a defect at all -- a model
handed a summary of play the shipped motifs already name will answer with that
same pattern, which is the expected case rather than an exotic one.

Model calls go through ``invention.service``'s semaphore rather than one of
their own: the cap exists because a local model stampedes, and the model does
not care which table asked.

Work runs in a task with a session of its own, mirroring ``invention.service``:
a mining job failing must not roll back the ingest that offered the window.
"""

from __future__ import annotations

import asyncio
import contextlib
import dataclasses
import enum
import json
import logging
from collections.abc import Sequence
from typing import Any
from uuid import UUID

from sqlalchemy import select, update
from sqlalchemy.exc import IntegrityError
from sqlalchemy.ext.asyncio import AsyncSession
from sqlmodel import col

from isekai_oracle.contract.event import Event
from isekai_oracle.core.config import AUX_JOB_BOUND_ERROR_KEY, settings
from isekai_oracle.core.logging import get_logging_context
from isekai_oracle.core.metrics import mined_motifs_total
from isekai_oracle.db import session as db_session
from isekai_oracle.db.locking import lock_or_create_rows
from isekai_oracle.domain import social
from isekai_oracle.invention import service as invention_service
from isekai_oracle.invention.client import MINING_MODEL_OPTIONS, ModelClient
from isekai_oracle.invention.model_calls import CallProvenance, RecordingModelClient, classify_client_kind
from isekai_oracle.invention.parse import strip_wrapper
from isekai_oracle.invention.prompt import build_mining_prompt
from isekai_oracle.models.activity_log import ActivityLog
from isekai_oracle.models.actor_mining_state import ActorMiningState
from isekai_oracle.models.mined_motif import MinedMotif, MinedMotifStatus
from isekai_oracle.models.mining_job import UNFINISHED_STATUSES, MiningJob, MiningJobStatus
from isekai_oracle.models.model_call import ModelCallKind
from isekai_oracle.motifs.compiler import AnyMotif, CompiledMotif, MotifCompileError, compile_motif
from isekai_oracle.motifs.dedupe import is_duplicate
from isekai_oracle.motifs.loader import load_mined_motifs, load_shipped_motifs
from isekai_oracle.motifs.retire import retire_uncompilable_mined_motifs
from isekai_oracle.motifs.summary import summarise
from isekai_oracle.services import link_service

LOGGER = logging.getLogger(__name__)

MINING_MIN_EVENTS = 40
"""How much play an actor has to have behind them before it is worth asking.

A model handed a handful of events answers with whatever pattern those events
happen to contain, which is noise rather than a habit -- and every ask costs a
model call. The gate is on the window, not on time, because an idle actor
should not accumulate mining calls for standing still.
"""

MAX_MINED_GAP_TURNS = 43
"""The longest gap or span a mined motif is allowed to claim, in the body's own turns.

A shipped motif's gap and span are chosen by a human who can see the whole
engine. A mined one is chosen by the model, and a motif's window is derived
from exactly these counts (``motifs.window.window_turns``, #442), which
``MotifEngine.add_motifs`` folds straight into the engine-wide
``max_window_turns`` -- the persisted-window trim for *every* actor, not just
the one being mined. One absurd gap would silently make every actor's
persisted window that much longer. The cap is generous relative to the widest
shipped gap (nine turns) rather than tight, because it exists to catch a
runaway value, not to second-guess a reasonable one. It is the old 30 000-tick
window cap at 700 ticks a turn, kept at the value #431 gave it.
"""

MINED_ID_PREFIX = "mined:"
"""What every accepted mined id is forced to carry (R6).

Not cosmetic: it is what makes "where did this motif come from" answerable from
the id alone, in a log line or a crossing, without a lookup. Applied by the
pipeline rather than asked of the model, because a model that forgot the prefix
would otherwise mint an id indistinguishable from a shipped one.
"""

_BACKGROUND_JOBS: set[asyncio.Task[None]] = set()


def default_model_client() -> ModelClient:
    """The client the invention pipeline uses, resolved the same way, on mining's own profile.

    ``MINING_MODEL_OPTIONS`` turns reasoning off and caps the output: a motif
    document is a few hundred tokens, and a reasoning model that spends the
    call thinking only times out. A capped overrun is a ``ModelOutputError``,
    which is not retried, so the job fails once instead of three times over.

    A module-level indirection rather than a direct call so a test can replace
    it here without also replacing invention's, which would make one suite's
    stub answer the other suite's prompts. It stays zero-argument because those
    tests replace it with ``lambda: client``.
    """
    return invention_service.default_model_client(request_options=MINING_MODEL_OPTIONS)


async def maybe_schedule(session: AsyncSession, actor: str, events: Sequence[Event]) -> UUID | None:
    """Offer one actor's window to the miner, returning a job id if this one earned a call.

    Only the actor's own events count: a persisted window can still hold
    events the actor merely watched (a row written before #773), and those are
    someone else's play. Everything below -- the gates, the watermark, the job
    window and so the summary -- reads only ``own``.

    Four gates, cheapest first. An ``enemy:`` or ``npc:`` actor is never mined
    (``social.is_hostile_or_npc``): a mined motif is world-wide, so a hostile's
    or an NPC's habits must not become one. Fewer than ``MINING_MIN_EVENTS``
    own events have not shown enough play to mine. Fewer than
    ``MINING_MIN_EVENTS`` own events newer than ``last_mined_t_ms`` is play
    that has mostly been mined already -- the engine keeps that many own events
    in the window permanently (``motifs.window.MINING_WINDOW_EVENTS``), so
    without counting only new ones the same window would be re-mined on every
    batch, which is a model call per frame. And an actor with a job already in
    flight is left alone, because the answer to the question already being
    asked is not in yet.

    The state row is locked, not merely read: two concurrent batches for one
    actor would otherwise both see no job in flight and both enqueue.
    """
    if social.is_hostile_or_npc(actor):
        return None

    own = [event for event in events if event.actor == actor]
    if len(own) < MINING_MIN_EVENTS:
        return None

    newest = max(event.t_ticks for event in own)
    locked = await lock_or_create_rows(session, ActorMiningState, ["actor"], [{"actor": actor}])
    state = locked[(actor,)]
    watermark = state.last_mined_t_ms
    if watermark is not None and len([event for event in own if event.t_ticks > watermark]) < MINING_MIN_EVENTS:
        await session.commit()
        return None

    if await _has_job_in_flight(session, actor):
        await session.commit()
        return None

    # Claimed here rather than on acceptance: the window is spoken for the
    # moment a call is made about it, and a job that ends up rejected or failed
    # must not leave the same window free to be asked about again immediately.
    state.last_mined_t_ms = newest
    return await enqueue(session, actor, settings.world_id, own)


async def enqueue(session: AsyncSession, actor: str, world: str, events: Sequence[Event]) -> UUID:
    """Record a window as a queued job and start working it, returning the job id."""
    job = MiningJob(
        actor=actor,
        world=world,
        window_json=[event.model_dump(mode="json") for event in _ordered(events)],
        status=MiningJobStatus.QUEUED,
    )
    session.add(job)
    # Committed before the task is scheduled: the task opens a session of its
    # own, and a row it cannot see yet is a job that runs against nothing.
    await session.commit()
    await session.refresh(job)
    _schedule(job.id)
    return job.id


async def _has_job_in_flight(session: AsyncSession, actor: str) -> bool:
    result = await session.execute(
        select(MiningJob.id).where(
            col(MiningJob.actor) == actor,
            col(MiningJob.status).in_(sorted(UNFINISHED_STATUSES)),
        )
    )
    return result.first() is not None


async def redrive_unfinished(session: AsyncSession, model_client: ModelClient | None = None) -> int:
    """Restart every job a previous process left queued or running, returning how many.

    Same shape and same reasoning as ``invention.service.redrive_unfinished``: a
    row stuck in ``running`` is the whole reason the table exists, and resetting
    it to ``queued`` is safe only because the terminal write is a
    compare-and-swap -- whichever of the racing tasks commits first wins, and the
    loser writes nothing rather than activating a second copy of the motif.
    """
    result = await session.execute(
        update(MiningJob)
        .where(col(MiningJob.status).in_(sorted(UNFINISHED_STATUSES)))
        .values(status=MiningJobStatus.QUEUED)
        .returning(MiningJob.id)
    )
    job_ids = list(result.scalars().all())
    await session.commit()
    for job_id in job_ids:
        _schedule(job_id, model_client)
    return len(job_ids)


async def drain_jobs() -> None:
    """Wait for every scheduled mining job to finish. For shutdown, and for tests that assert on one."""
    while _BACKGROUND_JOBS:
        await asyncio.gather(*tuple(_BACKGROUND_JOBS), return_exceptions=True)


def _schedule(job_id: UUID, model_client: ModelClient | None = None) -> None:
    task = asyncio.create_task(run_job(job_id, model_client))
    _BACKGROUND_JOBS.add(task)
    task.add_done_callback(_BACKGROUND_JOBS.discard)


async def run_job(job_id: UUID, model_client: ModelClient | None = None) -> None:
    """Drive one job to a terminal status, in a session of its own.

    Swallows its own failures the way ``invention.service.run_job`` does: this
    runs detached from whatever offered the window, so an exception here has no
    caller left to inform.
    """
    async with db_session.async_session_maker() as session:
        try:
            await _work(session, job_id, model_client)
        except Exception:
            LOGGER.exception("mining_job_crashed", extra={**get_logging_context(), "job_id": str(job_id)})
            with contextlib.suppress(Exception):
                await session.rollback()


async def _work(session: AsyncSession, job_id: UUID, model_client: ModelClient | None) -> None:
    """Claim one job and drive it to a terminal status.

    The claim only ever accepts a ``queued`` row, so of two tasks racing the
    ``FOR UPDATE`` lock the second re-reads ``running`` and bails. Everything
    after the claim works off local variables rather than the ORM object, for
    the reason ``invention.service._work`` spells out: a redrive can reset the
    row mid-flight, and re-reading it would silently pick up someone else's
    state.
    """
    job: MiningJob | None = await session.get(MiningJob, job_id, with_for_update=True)
    if job is None or job.status != MiningJobStatus.QUEUED:
        return

    actor, world = job.actor, job.world
    events = [Event.model_validate(document) for document in job.window_json]

    job.status = MiningJobStatus.RUNNING
    await session.commit()

    existing = await _dedupe_candidates(session)
    prompt = build_mining_prompt(summarise(events), existing_motif_ids=[motif.id for motif in existing])
    prompt_hash = invention_service.compute_prompt_hash(prompt)
    await session.execute(update(MiningJob).where(col(MiningJob.id) == job_id).values(prompt_hash=prompt_hash))
    # Ends this task's transaction before the retry loop, so a burst of jobs
    # cannot hold the connection pool for the several minutes a live model
    # retry can take -- the same placement invention's own prompt-hash commit
    # has, and for the same reason.
    await session.commit()

    event_ids = [event.id for event in events]
    client = model_client or default_model_client()
    recorder = RecordingModelClient(
        client,
        CallProvenance(
            kind=ModelCallKind.MINING,
            mining_job_id=job_id,
            client_kind=classify_client_kind(client),
            # The window, not a motif: this call is what *produces* a motif id,
            # so there is not one yet to name. The event ids are the provenance
            # that matters here (D-LLM).
            motif_id=None,
            event_ids=event_ids,
            prompt_hash=prompt_hash,
            model=settings.oracle_model_name,
            base_url=settings.oracle_model_base_url,
        ),
        malformed_check=_is_not_a_motif,
    )
    async with invention_service.model_call_semaphore():
        # Bounded from slot acquisition (#873): time queued for the slot is not the model hanging.
        bound = invention_service.aux_job_bound_s()
        if bound is None:
            raw, attempts, transport_error = await invention_service.complete_with_retry(recorder, prompt)
        else:
            raw, attempts, transport_error = await invention_service.bounded_call(
                recorder,
                prompt,
                invention_service.complete_with_retry,
                bound=bound,
                bound_name=AUX_JOB_BOUND_ERROR_KEY,
            )

    context = _mining_job_context(job_id, actor, None, attempts)
    if raw is None:
        audit = (
            invention_service.aux_job_bound_transition_audit(
                job_id,
                kind=ModelCallKind.MINING,
                bound=bound,
                attempts=attempts,
                service_account=actor,
            )
            if isinstance(transport_error, invention_service.JobBoundExceededError) and bound is not None
            else None
        )
        await _finish(
            session,
            _Terminal(job_id, MiningJobStatus.FAILED, attempts=attempts, error=str(transport_error)),
            context | {"error": str(transport_error)},
            audit=audit,
        )
        return

    outcome = _judge_mining(raw, existing)
    context = _mining_job_context(job_id, actor, outcome.motif_id, attempts)
    terminal = _Terminal(
        job_id,
        MiningJobStatus.DROPPED,
        attempts=attempts,
        error=outcome.reason,
        response_json={"raw": raw},
        motif_id=outcome.motif_id,
    )

    if outcome.compiled is None:
        await _finish(session, terminal, context | {"reason": outcome.reason}, duplicate=outcome.duplicate)
        return

    acceptance = _Acceptance(
        world=world,
        actor=actor,
        event_ids=event_ids,
        prompt_hash=prompt_hash,
        compiled=outcome.compiled,
    )
    await _accept(session, terminal, acceptance, context)


@dataclasses.dataclass(frozen=True, slots=True)
class _Terminal:
    """One terminal write's fields, gathered so the CAS below takes two arguments, not seven.

    Mirrors ``backfill_service._Terminal``, and for the same reason: every
    branch that ends a job sets the same handful of columns and differs only in
    which status and which reason.
    """

    job_id: UUID
    status: MiningJobStatus
    attempts: int = 0
    error: str | None = None
    response_json: dict[str, Any] | None = None
    motif_id: str | None = None


@dataclasses.dataclass(frozen=True, slots=True)
class _Outcome:
    """What judging one reply decided. ``compiled`` is set only on a motif worth activating."""

    compiled: CompiledMotif | None = None
    motif_id: str | None = None
    reason: str | None = None
    duplicate: bool = False


def _judge_mining(raw: str, existing: Sequence[AnyMotif]) -> _Outcome:
    """Parse, compile and dedupe one reply. Never retries: none of these get better.

    The ``mined:`` prefix is applied *before* compiling, not after, so the id
    the compiler validated is the id that gets stored and the id the engine
    keys windows by. Applying it afterwards would mean the document on the row
    and the motif in memory disagreed about their own name.
    """
    try:
        document = json.loads(strip_wrapper(raw))
    except ValueError as exc:  # JSONDecodeError is one of these
        return _Outcome(reason=f"unparseable: {exc}")

    if not isinstance(document, dict):
        return _Outcome(reason=f"expected a mapping, got {type(document).__name__}")

    raw_id = document.get("id")
    if not isinstance(raw_id, str) or not raw_id.strip():
        return _Outcome(reason="the reply carried no motif id")
    motif_id = raw_id if raw_id.startswith(MINED_ID_PREFIX) else f"{MINED_ID_PREFIX}{raw_id}"

    try:
        compiled = _compile_within_cap({**document, "id": motif_id})
    except MotifCompileError as exc:
        return _Outcome(motif_id=motif_id, reason=str(exc))

    # Compared on the *unprefixed* id too: a model answering with a shipped
    # motif's own id would otherwise be prefixed into a novel-looking one and
    # sail past the id half of the check.
    if is_duplicate(compiled.motif, existing=existing) or any(motif.id == raw_id for motif in existing):
        return _Outcome(motif_id=motif_id, reason=f"{motif_id} restates a motif already named", duplicate=True)

    return _Outcome(compiled=compiled, motif_id=motif_id)


def _compile_within_cap(document: dict[str, Any]) -> CompiledMotif:
    """``compile_motif``, plus the one rule the grammar itself does not express.

    A gap or span past ``MAX_MINED_GAP_TURNS`` is well-formed by every rule
    ``compile_motif`` checks -- it is a mining-only policy, not a grammar
    violation -- but raising the same exception the grammar raises is what
    lets ``_judge_mining`` treat both refusals as one ``except`` clause instead
    of running the compiled-but-oversized case down a return path of its own.
    """
    compiled = compile_motif(document)
    if _exceeds_turn_cap(compiled.motif):
        msg = f"a gap or span over {MAX_MINED_GAP_TURNS} turns"
        raise MotifCompileError(msg)
    return compiled


def _exceeds_turn_cap(motif: AnyMotif) -> bool:
    """Whether any gap or span is over ``MAX_MINED_GAP_TURNS``.

    Walks the compiled document rather than switching on ``kind``, the way
    ``dedupe.canonical_pattern`` already does: ``max_gap_turns``/``span_turns``
    live on only some pattern kinds, and a per-kind branch would need a
    hand-edit every time the grammar grows a fifth one.
    """
    document = motif.model_dump(mode="json", by_alias=True)
    pattern = document.get("pattern")
    if not isinstance(pattern, dict):
        return False
    return any(
        isinstance(pattern.get(key), int) and pattern[key] > MAX_MINED_GAP_TURNS
        for key in ("max_gap_turns", "span_turns")
    )


def _is_not_a_motif(raw: str) -> bool:
    """Whether ``raw`` has a motif document in it at all, for ``model_call.outcome``.

    Deliberately the real compiler rather than a cheaper "does it contain a
    brace" check, mirroring ``model_calls._is_malformed``: the question is
    exactly "would ``_judge_mining`` refuse to read this", and only one function
    answers that. The dedupe verdict is *not* part of it -- a duplicate is a
    perfectly well-formed answer, and recording it as ``MALFORMED`` would make
    the model look broken when it was merely unoriginal.
    """
    outcome = _judge_mining(raw, [])
    return outcome.compiled is None


async def _dedupe_candidates(session: AsyncSession) -> list[AnyMotif]:
    """Every motif already named, from both of D-MOTIF's sources.

    Both the prompt's "do not repeat these" list and the dedupe gate read this
    one call, so the model cannot be told one thing and judged against another.

    Delegates the mined half to ``loader.load_mined_motifs`` rather than
    running its own select: the two were the same query with a silently
    different failure mode (this one swallowed an uncompilable row with no log
    line; the loader warns and skips). One query, one behaviour. Named for
    what it does here, not what it returns, so it can't be confused with
    ``invention.prompt._existing_motifs`` -- that one formats ids into prompt
    text and returns a string.
    """
    shipped = [compiled.motif for compiled in load_shipped_motifs()]
    mined = [compiled.motif for compiled in await load_mined_motifs(session)]
    return [*shipped, *mined]


@dataclasses.dataclass(frozen=True, slots=True)
class _Acceptance:
    """The ``mined_motif`` row's fields, gathered so ``_accept`` takes four arguments, not eight."""

    world: str
    actor: str
    event_ids: Sequence[str]
    prompt_hash: str
    compiled: CompiledMotif


async def _accept(
    session: AsyncSession,
    terminal: _Terminal,
    acceptance: _Acceptance,
    context: dict[str, Any],
) -> None:
    """Activate the motif and close the job in one transaction, if the claim still holds.

    The claim is checked *before* the ``MinedMotif`` row is added -- via the
    non-committing form of ``_claim_terminal``, so the UPDATE and the INSERT
    share one transaction and one trailing commit -- for the reason
    ``invention.service._grant`` gives: an active motif nobody can trace back to
    an accepted job, or a job claiming an acceptance with no motif behind it,
    are both worse than the whole thing failing and being re-driven. Two
    separate commits would let a crash land exactly in the gap between them.

    The partial unique index on ``mined_motif.motif_id`` can still refuse the
    insert: the insert's ``IntegrityError`` rolls back the whole transaction
    (the claim included), and the job is still, correctly, ``running``. That
    is not the claim being stolen, so it is handled separately, by what holds
    the id. A stored row that no longer compiles (the dedupe skipped it, which
    is why the model could propose its id at all) is retired, that one row and
    no other, and the insert is retried once (#726). A row that compiles is a
    *different* job's acceptance of the same id landing between this session's
    claim and its commit: a true race, so the job is re-claimed as a dropped
    duplicate instead, rather than left ``accepted`` with no row to show for
    it. The retire commits on its own before the retry: it is a true statement
    about a row nothing can score, whatever this job's fate.

    ``link_service.add_mined_motif`` is called only after the commit. The engine
    is process memory and cannot be rolled back, so telling it about a motif
    whose row did not land would leave this process scoring a motif no restart
    would ever reload.
    """
    accepted = dataclasses.replace(terminal, status=MiningJobStatus.ACCEPTED, error=None)
    motif = acceptance.compiled.motif
    landing = await _land(session, accepted, acceptance)
    # Once, never a loop: a second collision is a real winner, not a stale holder.
    if landing is _Landing.COLLIDED and await _release_stale_holder(session, motif.id, context):
        landing = await _land(session, accepted, acceptance)

    if landing is _Landing.CLAIM_LOST:
        LOGGER.warning("mining_job_claim_lost", extra=context)
        return
    if landing is _Landing.COLLIDED:
        duplicate = dataclasses.replace(
            terminal, status=MiningJobStatus.DROPPED, error=f"{motif.id} lost a race to another acceptance"
        )
        await _finish(session, duplicate, context | {"motif_id": motif.id, "actor": acceptance.actor}, duplicate=True)
        return

    link_service.add_mined_motif(acceptance.compiled)
    mined_motifs_total.labels(outcome="accepted").inc()
    LOGGER.info("mined_motif_accepted", extra=context | {"motif_id": motif.id, "actor": acceptance.actor})


class _Landing(enum.Enum):
    """How one claim-and-insert attempt in ``_accept`` ended."""

    LANDED = enum.auto()
    CLAIM_LOST = enum.auto()
    COLLIDED = enum.auto()
    """The partial unique index refused the insert; the transaction, claim included, is rolled back."""


async def _land(session: AsyncSession, accepted: _Terminal, acceptance: _Acceptance) -> _Landing:
    """Claim the job ``accepted`` and insert its motif's row, in one transaction and one commit.

    The claim is checked before the row is added, the order and the reason
    ``_accept`` gives. Callable a second time after ``COLLIDED``: the rollback
    undid the claim's UPDATE, and the job row is still ``running`` from
    ``_work``'s claim commit, so the claim re-acquires it.
    """
    if not await _claim_terminal(session, accepted, commit=False):
        return _Landing.CLAIM_LOST

    motif = acceptance.compiled.motif
    session.add(
        MinedMotif(
            world=acceptance.world,
            actor=acceptance.actor,
            motif_id=motif.id,
            document=motif.model_dump(mode="json", by_alias=True),
            source_window=sorted(acceptance.event_ids),
            prompt_hash=acceptance.prompt_hash,
            status=MinedMotifStatus.ACTIVE,
        )
    )
    try:
        await session.commit()
    except IntegrityError:
        await session.rollback()
        return _Landing.COLLIDED
    return _Landing.LANDED


async def _release_stale_holder(session: AsyncSession, motif_id: str, context: dict[str, Any]) -> bool:
    """Retire the stored row holding ``motif_id`` if it no longer compiles; return whether one was retired.

    Only the one id the insert collided on (R1): never a sweep of every stale
    row. Commits only when it retired something; a compilable holder is left
    alone and reported as ``False``, which ``_accept`` reads as a true race.
    """
    retired = await retire_uncompilable_mined_motifs(session, [motif_id], context)
    if retired:
        await session.commit()
    return bool(retired)


async def _finish(
    session: AsyncSession,
    terminal: _Terminal,
    context: dict[str, Any],
    *,
    duplicate: bool = False,
    audit: ActivityLog | None = None,
) -> None:
    """Write one non-accepting terminal status and the log line that names it.

    The counter and the log event are chosen from ``duplicate`` rather than
    from the status, because a duplicate and a refusal share the ``dropped``
    status but are not the same event: one says the model answered badly, the
    other that it answered a question already answered. Collapsing them would
    make the counter unreadable as evidence about the model.
    """
    if not await _claim_terminal(session, terminal, audit=audit):
        LOGGER.warning("mining_job_claim_lost", extra=context)
        return

    outcome, event = _DUPLICATE_OUTCOME if duplicate else _TERMINAL_OUTCOMES[terminal.status]
    mined_motifs_total.labels(outcome=outcome).inc()
    LOGGER.info(event, extra=context)


_TERMINAL_OUTCOMES = {
    MiningJobStatus.DROPPED: ("rejected", "mined_motif_rejected"),
    MiningJobStatus.FAILED: ("failed", "mining_job_failed"),
}

_DUPLICATE_OUTCOME = ("duplicate", "mined_motif_duplicate")


async def _claim_terminal(
    session: AsyncSession, terminal: _Terminal, *, commit: bool = True, audit: ActivityLog | None = None
) -> bool:
    """Move the job from ``running`` to a terminal status, if this task still owns the claim.

    A compare-and-swap, not a blind write: a claim a redrive stole has already
    moved on, so this affects zero rows and the caller must not treat its own
    outcome as having landed. Returns whether it did.

    ``commit=False`` leaves a successful claim uncommitted, for a caller
    (``_accept``) that has more writes to make in the same transaction -- a
    failed claim always rolls back regardless, since there is nothing there
    worth keeping open.
    """
    result = await session.execute(
        update(MiningJob)
        .where(col(MiningJob.id) == terminal.job_id, col(MiningJob.status) == MiningJobStatus.RUNNING)
        .values(
            status=terminal.status,
            error=terminal.error,
            attempts=terminal.attempts,
            response_json=terminal.response_json,
            motif_id=terminal.motif_id,
        )
    )
    if result.rowcount != 1:
        await session.rollback()
        return False
    if audit is not None:
        session.add(audit)
    if commit:
        await session.commit()
    return True


def _ordered(events: Sequence[Event]) -> list[Event]:
    """The window in the order the summary will fold it, so the row replays as the call ran."""
    return sorted(events, key=lambda event: (event.t_ticks, event.id))


def _mining_job_context(job_id: UUID, actor: str, motif_id: str | None, attempts: int) -> dict[str, Any]:
    return {
        **get_logging_context(),
        "job_id": str(job_id),
        "actor": actor,
        "motif_id": motif_id,
        "attempts": attempts,
    }
