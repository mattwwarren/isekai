"""The boss below taunts whoever bested floor five's bravest (D-TAUNT, RFC 0008 A4).

Two frames can say the bravest went down, and either schedules a job: a
``death`` naming it, keyed to the ``killer``, and an ``event`` whose social verb
broke it into ``yield`` or ``follow``, keyed to the body that spoke. Both land
in one insert, and the insert is the whole "once per body per run" rule: the
oracle has no run, so ``taunt_job``'s partial unique index lets a body hold one
unarmed taunt, and a ``death`` or ``returned`` for that body re-arms it.

The line is usually written before either frame arrives (#1256): entering floor
four or five enqueues a ``taunt_line`` generation job, whose prompt is
``taunt_subject``'s, the same one a job here asks. When that line is ready the
row is inserted already ``granted`` and marked due before the frame is
answered, so the reply to the besting itself carries it. When it is not (still
queued, running, refused or failed, or recorded mode, which prepares none) the
job below asks on demand.

The job itself is ``backfill_service``'s state machine against its own table --
claimed out of ``queued``, one model call with retries under the shared
semaphore, one terminal compare-and-swap -- and for the same reasons. A line
granted that way is stored on the row and marked due on the link, so a
connected game gets it pushed once on its next frame. However it was granted,
``hello`` resends it from the row after that.

Work runs in a task with a session of its own: a job failing must not roll back
the link frame that reported the besting.
"""

from __future__ import annotations

import dataclasses
import logging
from datetime import UTC, datetime
from typing import Any
from uuid import UUID

from pydantic import ValidationError
from sqlalchemy import select, update
from sqlalchemy.dialects.postgresql import insert
from sqlalchemy.ext.asyncio import AsyncSession
from sqlmodel import col

from isekai_oracle.contract.event import Event
from isekai_oracle.contract.floor import Floor
from isekai_oracle.contract.link_death import DeathPayload
from isekai_oracle.contract.link_session import Taunt
from isekai_oracle.core.config import AUX_JOB_BOUND_ERROR_KEY, settings
from isekai_oracle.core.logging import get_logging_context
from isekai_oracle.domain import social
from isekai_oracle.floors import curves, roster, turn
from isekai_oracle.floors import fill as floor_fill
from isekai_oracle.floors.service import named_bravest
from isekai_oracle.invention import service as invention_service
from isekai_oracle.invention.client import TAUNT_MODEL_OPTIONS, ModelClient
from isekai_oracle.invention.model_calls import CallProvenance, RecordingModelClient, classify_client_kind
from isekai_oracle.invention.parse import parse_text_reply
from isekai_oracle.invention.prompt import TauntPromptInput, build_taunt_prompt
from isekai_oracle.models.activity_log import ActivityAction, ActivityLog
from isekai_oracle.models.generation_job import GenerationJob, GenerationJobKind
from isekai_oracle.models.invention_job import JobStatus
from isekai_oracle.models.model_call import ModelCallKind
from isekai_oracle.models.taunt_job import TauntJob
from isekai_oracle.services import backfill_service, ingested_event_service, job_runner, link_service

LOGGER = logging.getLogger(__name__)

TAUNT_FLOOR = curves.TAUNT_FLOOR

_JOB_RUNNER = job_runner.BackgroundJobs()


def default_model_client() -> ModelClient:
    """The invention pipeline's client with the taunt's own response format.

    Module-level for ``backfill_service.default_model_client``'s reason: a test
    replaces this one without also answering the other pipelines' prompts.
    """
    return invention_service.default_model_client(request_options=TAUNT_MODEL_OPTIONS)


async def schedule_taunt_for_death(session: AsyncSession, world: str, death: DeathPayload) -> UUID | None:
    """Queue the taunt a fallen bravest earns its killer, or ``None`` if nothing is owed.

    Safe on every death: anybody but floor five's bravest, or a killer whose
    taunt already fired this run, is ``None`` rather than an error.
    """
    return await _schedule_taunt(session, world, death.floor, death.actor, death.killer)


async def schedule_taunt_for_besting(session: AsyncSession, world: str, event: Event) -> UUID | None:
    """Queue the taunt a socially bested bravest earns the body that spoke, or ``None``.

    Called on every event frame, so the guard is cheap and first: two enum
    checks and a prefix test before anything touches the database.
    """
    if event.target is None or not social.social_bests_miniboss(event):
        return None
    return await _schedule_taunt(session, world, event.ctx.floor, event.target, event.actor)


async def _schedule_taunt(
    session: AsyncSession, world: str, floor: int, bravest_actor: str, owner: str
) -> UUID | None:
    """Insert the owner's taunt, unless it already holds an unarmed one: granted if a line is ready, else a job.

    ``ON CONFLICT DO NOTHING`` against the partial unique index rather than a
    read-then-write: two frames reporting one besting -- a resend, or a death
    and a social break landing together -- race, and only the index can say
    which of them was first. The loser inserts nothing and returns ``None``.
    """
    bravest_event_id = social.miniboss_event_id_from_actor(bravest_actor)
    if bravest_event_id is None or floor != TAUNT_FLOOR:
        return None

    prepared = await _prepared_line(session, world, floor, bravest_event_id)
    line: dict[str, Any] = {"status": JobStatus.QUEUED} if prepared is None else prepared.columns()
    result = await session.execute(
        insert(TauntJob)
        .values(
            world=world,
            floor=floor,
            actor=owner,
            bravest_actor=bravest_actor,
            bravest_event_id=bravest_event_id,
            attempts=0,
            **line,
        )
        .on_conflict_do_nothing(index_elements=["actor"], index_where=col(TauntJob.rearmed_at).is_(None))
        .returning(col(TauntJob.id))
    )
    job_id: UUID | None = result.scalar_one_or_none()
    # Committed before the task is scheduled: the task opens a session of its
    # own, and a row it cannot see yet is a job that runs against nothing.
    await session.commit()
    if job_id is None:
        return None
    if prepared is None:
        _schedule(job_id)
        return job_id
    link_service.mark_actor_taunt_due(owner)
    LOGGER.info(
        "taunt_released_prepared",
        extra=_taunt_job_context(job_id, world, floor, owner, bravest_actor)
        | {"generation_job_id": str(prepared.source_job_id)},
    )
    return job_id


@dataclasses.dataclass(frozen=True, slots=True)
class _PreparedLine:
    """A granted ``taunt_line`` job's result, as the taunt row that releases it stores it."""

    source_job_id: UUID
    text: str
    boss_name: str
    boss_archetype: str
    prompt_hash: str | None

    def columns(self) -> dict[str, Any]:
        return {
            "status": JobStatus.GRANTED,
            "text": self.text,
            "boss_name": self.boss_name,
            "boss_archetype": self.boss_archetype,
            "prompt_hash": self.prompt_hash,
            "response_json": {"text": self.text, "generation_job_id": str(self.source_job_id)},
        }


async def _prepared_line(session: AsyncSession, world: str, floor: int, bravest_event_id: str) -> _PreparedLine | None:
    """The line already written for the bravest that fell, or ``None`` when the taunt must be asked for (#1256).

    Matched on the current rotation's own document, so a line from before the
    wheel turned is never released, and only for the bravest that document
    names. Runs on the frame path before anything about this besting is
    written, so any failure is logged as ``taunt_prepared_lookup_failed``,
    rolled back and answered with ``None``: the on-demand job still runs.
    """
    try:
        rotation = await turn.current_rotation(session, world)
        document = await floor_fill.read_floor(session, world, floor, rotation=rotation)
        bravest = None if document is None else named_bravest(document)
        if document is None or bravest is None or bravest.id != bravest_event_id:
            return None
        job: GenerationJob | None = (
            await session.execute(
                select(GenerationJob).where(
                    col(GenerationJob.world) == world,
                    col(GenerationJob.rotation) == rotation,
                    col(GenerationJob.kind) == GenerationJobKind.TAUNT_LINE,
                    col(GenerationJob.subject) == document.id,
                    col(GenerationJob.status) == JobStatus.GRANTED,
                )
            )
        ).scalar_one_or_none()
        if job is None or job.text is None or job.response_json is None:
            return None
        return _PreparedLine(
            source_job_id=job.id,
            text=job.text,
            boss_name=job.response_json["boss_name"],
            boss_archetype=job.response_json["boss_archetype"],
            prompt_hash=job.prompt_hash,
        )
    except Exception as exc:
        await session.rollback()
        LOGGER.warning(
            "taunt_prepared_lookup_failed",
            extra={**get_logging_context(), "world": world, "floor": floor, "error_type": type(exc).__name__},
        )
        return None


@dataclasses.dataclass(frozen=True, slots=True)
class TauntSubject:
    """What one taunt is asked with, and who speaks it: the same for every body that bests this bravest."""

    prompt: str
    boss_name: str
    boss_archetype: str


def taunt_subject(document: Floor, bravest_event_id: str) -> TauntSubject | None:
    """The taunt the boss below ``document`` owes for ``bravest_event_id``, or ``None`` if it names no such bravest.

    The one prompt both the prepared line and the on-demand job ask. It names
    no killer, which is what lets the line be written before there is one.
    """
    bravest = document.event(bravest_event_id)
    boss_floor = curves.boss_floor_below(document.floor)
    if bravest is None or bravest.name is None or boss_floor is None:
        return None
    # The seed the floor was built from, so the boss named here is the one
    # floor five's own rumor already names (floors/document.py).
    boss_name, boss_archetype = roster.boss_identity(document.seed, boss_floor)
    prompt = build_taunt_prompt(
        TauntPromptInput(
            bravest_name=bravest.name,
            room_kind=backfill_service.room_kind(document, bravest.room),
            boss_name=boss_name,
            boss_archetype=boss_archetype,
            world_flavor=settings.world_flavor,
        )
    )
    return TauntSubject(prompt, boss_name, boss_archetype)


async def rearm_taunt(
    session: AsyncSession,
    actor: str,
    *,
    source_frame_type: str = "unknown",
    source_frame_identity: str | None = None,
) -> None:
    """End ``actor``'s run for the taunt's purposes: its next besting may fire one again.

    Called for every body a ``death`` or ``returned`` names, and a no-op for
    any body that holds no unarmed taunt -- the bravest itself, a persona, a
    player who never bested anybody.
    """
    if source_frame_type == "returned" and source_frame_identity is not None:
        claimed = await ingested_event_service.claim_events(session, {source_frame_identity})
        if not claimed[source_frame_identity]:
            await session.rollback()
            LOGGER.info(
                "taunt_rearm_replayed",
                extra={
                    **get_logging_context(),
                    "actor": actor,
                    "replay_key": source_frame_identity,
                },
            )
            return

    jobs = (
        (
            await session.execute(
                select(TauntJob)
                .where(col(TauntJob.actor) == actor, col(TauntJob.rearmed_at).is_(None))
                .with_for_update()
            )
        )
        .scalars()
        .all()
    )
    rearmed_at = datetime.now(UTC)
    identity = source_frame_identity or actor
    for job in jobs:
        before = job.rearmed_at
        job.rearmed_at = rearmed_at
        session.add(
            ActivityLog(
                action=ActivityAction.UPDATE,
                resource_type="taunt_rearm",
                resource_id=job.id,
                details={
                    "taunt_job_id": str(job.id),
                    "actor": job.actor,
                    "world": job.world,
                    "source_frame_type": source_frame_type,
                    "source_frame_identity": identity,
                    "timestamp": rearmed_at.isoformat(),
                    "before_rearmed_at": before.isoformat() if before is not None else None,
                    "after_rearmed_at": rearmed_at.isoformat(),
                },
            )
        )
    await session.commit()


async def stored_taunts(session: AsyncSession, actors: list[str]) -> list[Taunt]:
    """The written, still-armed taunt of each named body, in actor order.

    Scoped to the caller's own list for ``send_hello_vitals``'s reason: never a
    scan of everybody who was ever taunted.
    """
    if not actors:
        return []
    result = await session.execute(
        select(TauntJob)
        .where(
            col(TauntJob.actor).in_(actors),
            col(TauntJob.status) == JobStatus.GRANTED,
            col(TauntJob.rearmed_at).is_(None),
        )
        .order_by(col(TauntJob.actor))
    )
    return [
        Taunt.model_validate({"actor": job.actor, "floor": job.floor, "boss_name": job.boss_name, "text": job.text})
        for job in result.scalars().all()
    ]


async def redrive_unfinished(session: AsyncSession, model_client: ModelClient | None = None) -> int:
    """Restart every job a previous process left queued or running, returning how many.

    ``backfill_service.redrive_unfinished``'s shape and reasoning: the terminal
    write is a compare-and-swap, so a redrive racing a live task loses cleanly.
    """
    return await job_runner.redrive_unfinished(session, TauntJob, _schedule, model_client)


async def drain_jobs() -> None:
    """Wait for every scheduled taunt to finish. For shutdown, and for tests that assert on one."""
    await _JOB_RUNNER.drain()


def _schedule(job_id: UUID, model_client: ModelClient | None = None) -> None:
    _JOB_RUNNER.schedule(run_taunt_job, job_id, model_client)


async def run_taunt_job(job_id: UUID, model_client: ModelClient | None = None) -> None:
    """Drive one job to a terminal status, in a session of its own, swallowing its own failures."""
    await job_runner.run_detached(job_id, model_client, _work, LOGGER, "taunt_job_crashed")


@dataclasses.dataclass(frozen=True, slots=True)
class _Terminal:
    """One terminal write's fields, for ``backfill_service._Terminal``'s reason."""

    job_id: UUID
    status: JobStatus
    attempts: int = 0
    error: str | None = None
    response_json: dict[str, Any] | None = None
    boss_name: str | None = None
    boss_archetype: str | None = None
    text: str | None = None


async def _work(session: AsyncSession, job_id: UUID, model_client: ModelClient | None) -> None:
    """Claim one job and drive it to a terminal status, working off locals after the claim."""
    job = await job_runner.claim_job(session, TauntJob, job_id)
    if job is None:
        return
    world, floor, actor = job.world, job.floor, job.actor
    bravest_actor, bravest_event_id = job.bravest_actor, job.bravest_event_id

    identity = _taunt_job_context(job_id, world, floor, actor, bravest_actor)
    context = identity | {"attempts": 0}
    document = await floor_fill.read_floor(session, world, floor)
    subject = None if document is None else taunt_subject(document, bravest_event_id)
    if subject is None:
        reason = "the floor no longer names this bravest"
        await _finish(session, _Terminal(job_id, JobStatus.REJECTED, error=reason), context | {"reason": reason})
        return

    prompt, boss_name, boss_archetype = subject.prompt, subject.boss_name, subject.boss_archetype
    prompt_hash = invention_service.compute_prompt_hash(prompt)
    await session.execute(update(TauntJob).where(col(TauntJob.id) == job_id).values(prompt_hash=prompt_hash))
    # Ends this task's transaction before the retry loop, for backfill's reason:
    # a live retry can take minutes and must not hold a pooled connection.
    await session.commit()

    client = model_client or default_model_client()
    recorder = RecordingModelClient(
        client,
        CallProvenance(
            kind=ModelCallKind.TAUNT,
            taunt_job_id=job_id,
            client_kind=classify_client_kind(client),
            motif_id=None,
            event_ids=[bravest_actor, f"floor:{floor}"],
            prompt_hash=prompt_hash,
            model=settings.oracle_model_name,
            base_url=settings.oracle_model_base_url,
        ),
        malformed_check=_taunt_is_malformed,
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
    context = identity | {"attempts": attempts}

    if raw is None:
        error = str(transport_error)
        audit = (
            invention_service.aux_job_bound_transition_audit(
                job_id, kind=ModelCallKind.TAUNT, bound=bound, attempts=attempts, service_account=actor
            )
            if isinstance(transport_error, invention_service.JobBoundExceededError)
            else None
        )
        await _finish(
            session,
            _Terminal(job_id, JobStatus.FAILED, attempts=attempts, error=error),
            context | {"error": error},
            audit=audit,
        )
        return

    # A reply with no line, or a line the contract would refuse, is the same
    # refusal, and neither is retried: asking again gets the same answer.
    try:
        taunt = Taunt(actor=actor, floor=floor, boss_name=boss_name, text=parse_text_reply(raw))
    except (ValueError, ValidationError) as exc:
        reason = _reason(exc)
        await _finish(
            session,
            _Terminal(job_id, JobStatus.REJECTED, attempts=attempts, error=reason, response_json={"raw": raw}),
            context | {"reason": reason},
        )
        return

    granted = await _finish(
        session,
        _Terminal(
            job_id,
            JobStatus.GRANTED,
            attempts=attempts,
            response_json={"raw": raw, "text": taunt.text},
            boss_name=boss_name,
            boss_archetype=boss_archetype,
            text=taunt.text,
        ),
        context | {"boss_name": boss_name, "boss_archetype": boss_archetype, "text": taunt.text},
    )
    if granted:
        link_service.mark_actor_taunt_due(actor)
        # The link only ever replies, so this line waits for the owner's next event or hello.
        LOGGER.info("taunt_held", extra=context | {"reason": "waiting_for_next_frame"})


def _reason(exc: Exception) -> str:
    """One readable line out of either refusal, since the two carry it differently."""
    if isinstance(exc, ValidationError):
        return str(exc.errors()[0]["msg"])
    return str(exc)


async def _finish(
    session: AsyncSession, terminal: _Terminal, context: dict[str, Any], *, audit: ActivityLog | None = None
) -> bool:
    """Write one terminal status and log the event naming it; whether this task's claim landed."""
    return await job_runner.finish(
        session,
        TauntJob,
        terminal,
        context,
        job_runner.FinishConfig(_TERMINAL_EVENTS, "taunt_job_claim_lost", LOGGER, audit),
    )


_TERMINAL_EVENTS = {
    JobStatus.GRANTED: "taunt_job_completed",
    JobStatus.REJECTED: "taunt_job_rejected",
    JobStatus.FAILED: "taunt_job_failed",
}


def _taunt_is_malformed(raw: str) -> bool:
    """Whether ``raw`` has a line in it at all -- the real parse, for ``_backfill_is_malformed``'s reason."""
    try:
        parse_text_reply(raw)
    except ValueError:  # JSONDecodeError is one of these
        return True
    return False


def _taunt_job_context(job_id: UUID, world: str, floor: int, actor: str, bravest_actor: str) -> dict[str, Any]:
    """Both identities a taunt carries: who it is for, and whom it names as fallen.

    ``attempts`` is merged in by the caller, since it is the one field that
    changes between the claim and the terminal write.
    """
    return {
        **get_logging_context(),
        "job_id": str(job_id),
        "world": world,
        "floor": floor,
        "actor": actor,
        "bravest_actor": bravest_actor,
    }
