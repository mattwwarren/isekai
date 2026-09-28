"""The boss below taunts whoever bested floor five's bravest (D-TAUNT, RFC 0008 A4).

Two frames can say the bravest went down, and either schedules a job: a
``death`` naming it, keyed to the ``killer``, and an ``event`` whose social verb
broke it into ``yield`` or ``follow``, keyed to the body that spoke. Both land
in one insert, and the insert is the whole "once per body per run" rule: the
oracle has no run, so ``taunt_job``'s partial unique index lets a body hold one
unarmed taunt, and a ``death`` or ``returned`` for that body re-arms it.

The job itself is ``backfill_service``'s state machine against its own table --
claimed out of ``queued``, one model call with retries under the shared
semaphore, one terminal compare-and-swap -- and for the same reasons. A granted
line is stored on the row and marked due on the link, so a connected game gets
it pushed once on its next frame; ``hello`` resends it from the row after that.

Work runs in a task with a session of its own: a job failing must not roll back
the link frame that reported the besting.
"""

from __future__ import annotations

import asyncio
import contextlib
import dataclasses
import logging
from typing import Any
from uuid import UUID

from pydantic import ValidationError
from sqlalchemy import func, select, update
from sqlalchemy.dialects.postgresql import insert
from sqlalchemy.ext.asyncio import AsyncSession
from sqlmodel import col

from isekai_oracle.contract.event import Event
from isekai_oracle.contract.link_message import DeathPayload, Taunt
from isekai_oracle.core.config import settings
from isekai_oracle.core.logging import get_logging_context
from isekai_oracle.db import session as db_session
from isekai_oracle.domain import social
from isekai_oracle.floors import curves, roster
from isekai_oracle.floors import service as floor_service
from isekai_oracle.invention import service as invention_service
from isekai_oracle.invention.client import TAUNT_MODEL_OPTIONS, ModelClient
from isekai_oracle.invention.model_calls import CallProvenance, RecordingModelClient, classify_client_kind
from isekai_oracle.invention.parse import parse_text_reply
from isekai_oracle.invention.prompt import TauntPromptInput, build_taunt_prompt
from isekai_oracle.models.invention_job import UNFINISHED_STATUSES, JobStatus
from isekai_oracle.models.model_call import ModelCallKind
from isekai_oracle.models.taunt_job import TauntJob
from isekai_oracle.services import backfill_service, link_service

LOGGER = logging.getLogger(__name__)

TAUNT_FLOOR = 5
"""The literal cadence floor, not every miniboss floor: no deeper bravest triggers one (D-TAUNT)."""

_BACKGROUND_JOBS: set[asyncio.Task[None]] = set()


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
    """Insert one queued job and start it, unless the owner already holds an unarmed taunt.

    ``ON CONFLICT DO NOTHING`` against the partial unique index rather than a
    read-then-write: two frames reporting one besting -- a resend, or a death
    and a social break landing together -- race, and only the index can say
    which of them was first. The loser inserts nothing and returns ``None``.
    """
    bravest_event_id = social.miniboss_event_id_from_actor(bravest_actor)
    if bravest_event_id is None or floor != TAUNT_FLOOR:
        return None

    result = await session.execute(
        insert(TauntJob)
        .values(
            world=world,
            floor=floor,
            actor=owner,
            bravest_actor=bravest_actor,
            bravest_event_id=bravest_event_id,
            status=JobStatus.QUEUED,
            attempts=0,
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
    _schedule(job_id)
    return job_id


async def rearm_taunt(session: AsyncSession, actor: str) -> None:
    """End ``actor``'s run for the taunt's purposes: its next besting may fire one again.

    Called for every body a ``death`` or ``returned`` names, and a no-op for
    any body that holds no unarmed taunt -- the bravest itself, a persona, a
    player who never bested anybody.
    """
    await session.execute(
        update(TauntJob)
        .where(col(TauntJob.actor) == actor, col(TauntJob.rearmed_at).is_(None))
        .values(rearmed_at=func.now())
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
    result = await session.execute(
        update(TauntJob)
        .where(col(TauntJob.status).in_(sorted(UNFINISHED_STATUSES)))
        .values(status=JobStatus.QUEUED)
        .returning(TauntJob.id)
    )
    job_ids = list(result.scalars().all())
    await session.commit()
    for job_id in job_ids:
        _schedule(job_id, model_client)
    return len(job_ids)


async def drain_jobs() -> None:
    """Wait for every scheduled taunt to finish. For shutdown, and for tests that assert on one."""
    while _BACKGROUND_JOBS:
        await asyncio.gather(*tuple(_BACKGROUND_JOBS), return_exceptions=True)


def _schedule(job_id: UUID, model_client: ModelClient | None = None) -> None:
    task = asyncio.create_task(run_taunt_job(job_id, model_client))
    _BACKGROUND_JOBS.add(task)
    task.add_done_callback(_BACKGROUND_JOBS.discard)


async def run_taunt_job(job_id: UUID, model_client: ModelClient | None = None) -> None:
    """Drive one job to a terminal status, in a session of its own, swallowing its own failures."""
    async with db_session.async_session_maker() as session:
        try:
            await _work(session, job_id, model_client)
        except Exception:
            LOGGER.exception("taunt_job_crashed", extra={**get_logging_context(), "job_id": str(job_id)})
            with contextlib.suppress(Exception):
                await session.rollback()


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
    job: TauntJob | None = await session.get(TauntJob, job_id, with_for_update=True)
    if job is None or job.status != JobStatus.QUEUED:
        return

    world, floor, actor = job.world, job.floor, job.actor
    bravest_actor, bravest_event_id = job.bravest_actor, job.bravest_event_id

    job.status = JobStatus.RUNNING
    await session.commit()

    identity = _taunt_job_context(job_id, world, floor, actor, bravest_actor)
    context = identity | {"attempts": 0}
    document = await floor_service.read_floor(session, world, floor)
    bravest = None if document is None else document.event(bravest_event_id)
    boss_floor = curves.boss_floor_below(floor)
    if document is None or bravest is None or bravest.name is None or boss_floor is None:
        reason = "the floor no longer names this bravest"
        await _finish(session, _Terminal(job_id, JobStatus.REJECTED, error=reason), context | {"reason": reason})
        return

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
    async with invention_service.model_call_semaphore():
        raw, attempts, transport_error = await invention_service.complete_with_retry(recorder, prompt)
    context = identity | {"attempts": attempts}

    if raw is None:
        error = str(transport_error)
        await _finish(
            session,
            _Terminal(job_id, JobStatus.FAILED, attempts=attempts, error=error),
            context | {"error": error},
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


def _reason(exc: Exception) -> str:
    """One readable line out of either refusal, since the two carry it differently."""
    if isinstance(exc, ValidationError):
        return str(exc.errors()[0]["msg"])
    return str(exc)


async def _finish(session: AsyncSession, terminal: _Terminal, context: dict[str, Any]) -> bool:
    """Write one terminal status and log the event naming it; whether this task's claim landed."""
    if not await _claim_terminal(session, terminal):
        LOGGER.warning("taunt_job_claim_lost", extra=context)
        return False
    LOGGER.info(_TERMINAL_EVENTS[terminal.status], extra=context)
    return True


_TERMINAL_EVENTS = {
    JobStatus.GRANTED: "taunt_job_completed",
    JobStatus.REJECTED: "taunt_job_rejected",
    JobStatus.FAILED: "taunt_job_failed",
}


async def _claim_terminal(session: AsyncSession, terminal: _Terminal) -> bool:
    """Move the job from ``running`` to a terminal status, if this task still owns the claim."""
    result = await session.execute(
        update(TauntJob)
        .where(col(TauntJob.id) == terminal.job_id, col(TauntJob.status) == JobStatus.RUNNING)
        .values(
            status=terminal.status,
            error=terminal.error,
            attempts=terminal.attempts,
            response_json=terminal.response_json,
            boss_name=terminal.boss_name,
            boss_archetype=terminal.boss_archetype,
            text=terminal.text,
        )
    )
    await session.commit()
    return bool(result.rowcount == 1)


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
