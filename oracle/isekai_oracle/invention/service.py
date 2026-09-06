"""The crossing-to-grant state machine, and the job row that lets a restart finish it.

Three refusals are deliberately different things. A transport failure is
retried, because the model not answering says nothing about the skill. A
validation failure is not, because asking the same question again gets the same
illegal answer. A balance failure is not either, and it is checked at two tiers
rather than one: a skill that is fair where it was earned and dominant one
floor down is not fair (R1).

Work runs in a task of its own with a session of its own, mirroring
``credit_service._generate_floors_below``: a job failing must not roll back the
ingest that produced the crossing.
"""

from __future__ import annotations

import asyncio
import contextlib
import dataclasses
import logging
from collections.abc import Awaitable, Callable
from dataclasses import asdict
from typing import Any
from uuid import UUID

from sqlalchemy import select, update
from sqlalchemy.ext.asyncio import AsyncSession
from sqlmodel import col

from isekai_oracle.balance import check
from isekai_oracle.balance.check import BalanceVerdict
from isekai_oracle.contract.skill import Skill
from isekai_oracle.core.config import settings
from isekai_oracle.core.logging import get_logging_context
from isekai_oracle.db import session as db_session
from isekai_oracle.domain.credit import attribute_means
from isekai_oracle.invention.client import LiveModelClient, ModelClient, RecordedModelClient, prompt_key
from isekai_oracle.invention.parse import parse_skill_document
from isekai_oracle.invention.prompt import PromptInput, build_prompt
from isekai_oracle.models.invention_job import UNFINISHED_STATUSES, InventionJob, JobStatus
from isekai_oracle.models.skill import GrantedSkill
from isekai_oracle.motifs.loader import shipped_motif
from isekai_oracle.motifs.tracker import MAX_DIFFICULTY_TIER, MotifCrossing
from isekai_oracle.services import credit_service
from isekai_oracle.skills import validator

LOGGER = logging.getLogger(__name__)

MAX_ATTEMPTS = 3
BACKOFF_SECONDS = (0.5, 1.0)
"""Waits *between* attempts, so three attempts wait twice. Literal rather than
configurable: C2 owns a real retry policy once live mode has one to tune."""

MIN_BALANCE_TIER = 1
LINEAGE_DEPTH = 0
"""A5 only ever grants a first-generation skill; A6's evolution is what supplies depth."""

SLEEP: Callable[[float], Awaitable[None]] = asyncio.sleep

_BACKGROUND_JOBS: set[asyncio.Task[None]] = set()


def compute_prompt_hash(prompt: str) -> str:
    """The job row's hash and the recorded fixture's key are the same function, on purpose."""
    return prompt_key(prompt)


def crossing_to_json(crossing: MotifCrossing) -> dict[str, Any]:
    return asdict(crossing) | {"event_ids": list(crossing.event_ids)}


def crossing_from_json(document: dict[str, Any]) -> MotifCrossing:
    return MotifCrossing(**{**document, "event_ids": tuple(document["event_ids"])})


def default_model_client() -> ModelClient:
    if settings.oracle_model_mode == "live":
        return LiveModelClient.from_settings(settings)
    return RecordedModelClient()


def balance_tiers(crossing: MotifCrossing) -> tuple[int, int]:
    """The two tiers R1 requires: where the skill was earned, and one floor deeper."""
    return (
        max(crossing.difficulty_tier, MIN_BALANCE_TIER),
        min(crossing.difficulty_tier + 1, MAX_DIFFICULTY_TIER),
    )


def harsher_verdict(first: BalanceVerdict, second: BalanceVerdict) -> BalanceVerdict:
    """Whichever of the two tiers judged the skill more severely.

    Record-keeping only: a grant already requires both verdicts to be accepted,
    so this never decides an outcome. A refusal outranks an acceptance; between
    two acceptances the thinner margin to a band edge wins, and an exact tie
    goes to the second (deeper-tier) verdict.
    """
    if first.accepted != second.accepted:
        return second if first.accepted else first
    return second if _band_margin(second) <= _band_margin(first) else first


def _band_margin(verdict: BalanceVerdict) -> float:
    low, high = verdict.band
    return min(high - verdict.delta, verdict.delta - low)


async def enqueue(session: AsyncSession, crossing: MotifCrossing) -> UUID:
    """Record the crossing as a queued job and start working it, returning the job id.

    Commits before scheduling: the task opens its own session, so a job row
    that is not yet visible to it is a job that runs against nothing.
    """
    job = InventionJob(
        actor=crossing.actor,
        motif_id=crossing.motif_id,
        crossing_json=crossing_to_json(crossing),
        status=JobStatus.QUEUED,
    )
    session.add(job)
    await session.commit()
    await session.refresh(job)

    _schedule(job.id)
    return job.id


async def redrive_unfinished(session: AsyncSession, model_client: ModelClient | None = None) -> int:
    """Restart every job a previous process left queued or running, returning how many.

    Called from the lifespan. A job stuck in ``running`` is the whole reason
    the table exists: the process that owned it died between the model
    answering and the skill landing, and nothing else remembers the call.

    Resets every matched row to ``queued`` before scheduling it: ``_work``'s
    claim only ever accepts a ``queued`` row, so a job already picked up by a
    still-live task (this row genuinely ``running``, not orphaned) is simply
    reclaimed as queued and then re-raced for -- ``_work``'s ``FOR UPDATE``
    claim is what decides which of the resulting tasks, if more than one, is
    the one that actually runs the pipeline. Scheduling a duplicate task for a
    job already claimed is harmless; two tasks quietly granting the same skill
    is not, which is what made this necessary in the first place.
    """
    result = await session.execute(
        update(InventionJob)
        .where(col(InventionJob.status).in_(sorted(UNFINISHED_STATUSES)))
        .values(status=JobStatus.QUEUED)
        .returning(InventionJob.id)
    )
    job_ids = list(result.scalars().all())
    await session.commit()
    for job_id in job_ids:
        _schedule(job_id, model_client)
    return len(job_ids)


async def drain_jobs() -> None:
    """Wait for every scheduled job to finish. For shutdown, and for tests that assert on one."""
    while _BACKGROUND_JOBS:
        await asyncio.gather(*tuple(_BACKGROUND_JOBS), return_exceptions=True)


def _schedule(job_id: UUID, model_client: ModelClient | None = None) -> None:
    task = asyncio.create_task(run_job(job_id, model_client))
    _BACKGROUND_JOBS.add(task)
    task.add_done_callback(_BACKGROUND_JOBS.discard)


async def run_job(job_id: UUID, model_client: ModelClient | None = None) -> None:
    """Drive one job to a terminal status, in a session of its own.

    Swallows its own failures the way ``credit_service._generate_floors_below``
    does: this runs detached from whatever produced the crossing, so an
    exception here has no caller left to inform.
    """
    async with db_session.async_session_maker() as session:
        try:
            await _work(session, job_id, model_client)
        except Exception:
            LOGGER.exception("invention_job_crashed", extra={**get_logging_context(), "job_id": str(job_id)})
            with contextlib.suppress(Exception):
                await session.rollback()


async def _work(session: AsyncSession, job_id: UUID, model_client: ModelClient | None) -> None:
    """Claim one job and drive it to a terminal status.

    The claim only ever accepts a ``queued`` row: ``queued -> running`` is a
    real transition, so of two tasks racing the ``FOR UPDATE`` lock on the
    same row, the second to acquire it always re-reads ``running`` and bails
    here. Accepting ``running`` too (as if it might still be unclaimed) is
    exactly the gap that let two tasks both run the pipeline and both grant.
    """
    job: InventionJob | None = await session.get(InventionJob, job_id, with_for_update=True)
    if job is None or job.status != JobStatus.QUEUED:
        return

    job.status = JobStatus.RUNNING
    await session.commit()

    crossing = crossing_from_json(job.crossing_json)
    prompt = build_prompt(await _prompt_input_for(session, crossing))
    job.prompt_hash = compute_prompt_hash(prompt)

    client = model_client or default_model_client()
    raw, attempts, transport_error = await _complete_with_retry(client, prompt)
    job.attempts = attempts

    if raw is None:
        await _terminate(session, job, JobStatus.FAILED, error=str(transport_error))
        LOGGER.info(
            "invention_job_failed",
            extra=_job_context(job) | {"error": job.error},
        )
        return

    outcome = await asyncio.to_thread(_judge, raw, crossing, job.prompt_hash)
    job.response_json = {"raw": raw, "document": outcome.document}
    job.balance_code = outcome.balance_code
    job.balance_delta = outcome.balance_delta

    if outcome.skill is None:
        await _terminate(session, job, JobStatus.REJECTED, error=outcome.message)
        LOGGER.info("invention_job_rejected", extra=_job_context(job) | {"reason": outcome.message})
        return

    await _grant(session, job, crossing, outcome.skill)
    LOGGER.info(
        "skill_granted",
        extra=_job_context(job)
        | {"skill_id": outcome.skill.id, "skill_name": outcome.skill.name, "power_total": outcome.power_total},
    )


@dataclasses.dataclass(frozen=True)
class _Outcome:
    """What judging one response decided. ``message`` is ``None`` only on a grant."""

    document: dict[str, Any] | None = None
    skill: Skill | None = None
    power_total: float = 0.0
    balance_code: str | None = None
    balance_delta: float | None = None
    message: str | None = None


def _judge(raw: str, crossing: MotifCrossing, prompt_hash: str) -> _Outcome:
    """Parse, validate, and balance-check one response. Never retries: none of these get better."""
    try:
        document = parse_skill_document(
            raw,
            motif_id=crossing.motif_id,
            event_ids=crossing.event_ids,
            prompt_hash=prompt_hash,
        )
    except ValueError as exc:  # JSONDecodeError is one of these
        return _Outcome(message=f"unparseable: {exc}")

    result = validator.validate(document, difficulty_tier=crossing.difficulty_tier, lineage_depth=LINEAGE_DEPTH)
    if result.accepted is None:
        # Already logged once inside the validator; this only carries it onto the row.
        errors = "; ".join(f"{error.code} at {error.path}: {error.message}" for error in result.errors)
        return _Outcome(document=document, message=errors)

    low_tier, high_tier = balance_tiers(crossing)
    verdicts = [
        check.check_balance(result.accepted, dataclasses.replace(crossing, difficulty_tier=tier))
        for tier in (low_tier, high_tier)
    ]
    recorded = harsher_verdict(*verdicts)

    if not all(verdict.accepted for verdict in verdicts):
        return _Outcome(
            document=document,
            balance_code=recorded.code,
            balance_delta=recorded.delta,
            message=f"{recorded.code}/{recorded.delta:.4f}",
        )

    return _Outcome(
        document=document,
        skill=result.accepted,
        power_total=result.power_total,
        balance_code=recorded.code,
        balance_delta=recorded.delta,
    )


async def _complete_with_retry(client: ModelClient, prompt: str) -> tuple[str | None, int, Exception | None]:
    """Up to ``MAX_ATTEMPTS`` calls, backing off between them. Only transport failures are retried."""
    last_error: Exception | None = None
    for attempt in range(1, MAX_ATTEMPTS + 1):
        try:
            return await client.complete(prompt), attempt, None
        # Broad on purpose: every way a transport can fail is retryable, and
        # narrowing this to httpx's hierarchy would make the retry policy a
        # property of whichever client happens to be installed.
        except Exception as exc:
            last_error = exc
            if attempt < MAX_ATTEMPTS:
                await SLEEP(BACKOFF_SECONDS[attempt - 1])
    return None, MAX_ATTEMPTS, last_error


async def _terminate(session: AsyncSession, job: InventionJob, status: JobStatus, *, error: str | None) -> None:
    job.status = status
    job.error = error
    await session.commit()


async def _grant(session: AsyncSession, job: InventionJob, crossing: MotifCrossing, skill: Skill) -> None:
    """Write the skill row and the job's ``granted`` status in one transaction.

    One commit, not two: a skill nobody can trace back to a granted job, or a
    job claiming a grant with no skill behind it, are both worse than the whole
    thing failing and being re-driven.
    """
    session.add(
        GrantedSkill(
            id=skill.id,
            actor=crossing.actor,
            skill_json=skill.model_dump(mode="json", by_alias=True),
            motif_id=crossing.motif_id,
            crossing_json=crossing_to_json(crossing),
            prompt_hash=job.prompt_hash or "",
        )
    )
    job.status = JobStatus.GRANTED
    job.skill_id = skill.id
    job.error = None
    await session.commit()


async def _prompt_input_for(session: AsyncSession, crossing: MotifCrossing) -> PromptInput:
    """Rebuild everything the prompt conditions on from the crossing alone.

    One construction path rather than two. A redrive after a restart has only
    the job row to work from, and a fixture is keyed by the prompt's hash, so a
    second path that built the prompt even slightly differently would mean a
    restart could not replay the job it exists to resume.
    """
    proficiencies = await credit_service.get_verb_proficiencies(session, crossing.actor)
    return PromptInput(
        motif=shipped_motif(crossing.motif_id),
        existing_skills=await _existing_skills(session, crossing.actor),
        attribute_profile=attribute_means(proficiencies),
        world_flavor=settings.world_flavor,
    )


async def _existing_skills(session: AsyncSession, actor: str) -> list[Skill]:
    result = await session.execute(
        select(GrantedSkill).where(col(GrantedSkill.actor) == actor).order_by(col(GrantedSkill.id))
    )
    return [Skill.model_validate(row.skill_json) for row in result.scalars().all()]


def _job_context(job: InventionJob) -> dict[str, Any]:
    return {
        **get_logging_context(),
        "job_id": str(job.id),
        "actor": job.actor,
        "motif_id": job.motif_id,
        "attempts": job.attempts,
    }
