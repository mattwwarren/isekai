"""The invention pipeline's integration seams: job readers, model stubs and the scheduler patches."""

import asyncio
import json
from collections.abc import Awaitable, Callable
from types import ModuleType
from uuid import UUID, uuid4

import pytest
from sqlalchemy import func, select, update
from sqlalchemy.ext.asyncio import AsyncSession, async_sessionmaker
from sqlmodel import col

from isekai_oracle.balance import check
from isekai_oracle.balance.check import ACCEPTED
from isekai_oracle.contract.skill import Skill
from isekai_oracle.floors.service import register_generation_job_scheduler
from isekai_oracle.invention import admission, offer_progress
from isekai_oracle.invention import service as invention_service
from isekai_oracle.invention.admission import Reservation
from isekai_oracle.invention.client import ModelClient
from isekai_oracle.invention.offer_progress import GenerationProgress
from isekai_oracle.models.activity_log import ActivityLog
from isekai_oracle.models.invention_job import InventionJob, JobStatus
from isekai_oracle.models.motif_tracker_state import MotifTrackerState
from isekai_oracle.motifs.engine import MotifEngine
from isekai_oracle.motifs.loader import load_shipped_motifs
from isekai_oracle.motifs.tracker import MotifCrossing
from isekai_oracle.services import generation_job_service, link_service
from isekai_oracle.tests.helpers.invention import (
    DODGE_THEN_STRIKE,
    GATE_TIMEOUT_S,
    FakeClock,
    GatedClient,
    StubClient,
    _run_one,
    _serve,
    make_crossing,
    valid_response,
    verdict,
)


async def _taught_jobs(session: AsyncSession, actor: str) -> list[InventionJob]:
    """Return teaching jobs for ``actor`` across the link integration suites."""
    session.expire_all()
    result = await session.execute(
        select(InventionJob).where(col(InventionJob.actor) == actor, col(InventionJob.teacher_persona_id).is_not(None))
    )
    return list(result.scalars().all())


async def _job_count(session: AsyncSession, actor: str) -> int:
    result = await session.execute(
        select(func.count()).select_from(InventionJob).where(col(InventionJob.actor) == actor)
    )
    return int(result.scalar_one())


def patch_accepting_balance(monkeypatch: pytest.MonkeyPatch) -> None:
    """Make balance checks accept for a grant-focused integration helper."""
    monkeypatch.setattr(check, "check_balance", lambda *_a, **_k: verdict(ACCEPTED, 0.01))


RiteGranter = Callable[..., Awaitable[str]]


@pytest.fixture
def rite_granter(monkeypatch: pytest.MonkeyPatch, session: AsyncSession) -> RiteGranter:
    """Grant ``actor`` one skill through the real invention pipeline and return its id.

    A Rite (RFC 0010) is a ``GrantedSkill``, and ``invention.service._grant`` is
    its only writer, so this drives that writer rather than inserting a row the
    way ``grant_skill`` does: what a run's record keeps of a Rite is folded at
    the grant, and a seeded row never reaches the fold.
    """
    patch_accepting_balance(monkeypatch)

    async def _grant(actor: str, *, name: str = "Answering Step", motif_id: str = DODGE_THEN_STRIKE) -> str:
        _serve(monkeypatch, StubClient(valid_response(name=name)))
        job_id = await _run_one(session, actor=actor, motif_id=motif_id)
        session.expire_all()
        job: InventionJob | None = await session.get(InventionJob, job_id)
        assert job is not None
        assert job.skill_id is not None, job.status
        return job.skill_id

    return _grant


@pytest.fixture
def parked_invention_jobs(monkeypatch: pytest.MonkeyPatch) -> None:
    """Leave every enqueued invention job ``queued``: for tests pinning what is enqueued, not what a model says.

    A parked job never reaches the model queue, so it gives its admission
    reservation (#860) straight back rather than holding depth it never uses.
    """

    def _park(_job_id: UUID, _model_client: ModelClient | None = None, reservation: Reservation | None = None) -> None:
        if reservation is not None:
            reservation.release()

    monkeypatch.setattr(invention_service, "_schedule", _park)


async def track_motif(
    session: AsyncSession, actor: str, motif_id: str, score: float, *, crossed: bool = False
) -> None:
    """Seed one committed tracker row: ``actor`` has ``score`` on ``motif_id``, crossed or not."""
    session.add(MotifTrackerState(actor=actor, motif_id=motif_id, score=score, last_hit_t=1, crossed=crossed))
    await session.commit()


def npc(name: str | None = None) -> str:
    """A non-player actor id, ``npc:<name>``, or ``npc:<8 hex chars>`` when no name is given (#860)."""
    return f"npc:{name if name is not None else uuid4().hex[:8]}"


async def park_invention(session: AsyncSession, client: GatedClient, actor: str) -> None:
    """Enqueue one invention job for ``actor`` and wait until it is inside its model call, holding a slot.

    The invention analogue of ``_park_mining``: a non-player holder counts in
    the admission depth (#860), where a mining holder does not.
    """
    await invention_service.enqueue(session, make_crossing(actor=actor), client)
    await asyncio.wait_for(client.entered.wait(), timeout=GATE_TIMEOUT_S)


async def shed_rows(session_maker: async_sessionmaker[AsyncSession]) -> list[ActivityLog]:
    """Every committed ``invention_job_shed`` audit row, oldest first, read through a session of its own."""
    async with session_maker() as observer:
        result = await observer.execute(
            select(ActivityLog)
            .where(col(ActivityLog.resource_type) == admission.JOB_SHED_RESOURCE_TYPE)
            .order_by(col(ActivityLog.created_at))
        )
        return list(result.scalars().all())


def persona_response(text: str) -> str:
    """The one-key ``{"text": ...}`` reply a spoken-line prompt asks for, wrapped in a model's prose."""
    return f"Certainly:\n```json\n{json.dumps({'text': text})}\n```"


@pytest.fixture
def serve_persona(monkeypatch: pytest.MonkeyPatch) -> Callable[..., StubClient]:
    """Answer one service's model calls from a script.

    Takes the service module whose own ``default_model_client`` to replace:
    backfill and taunt each resolve their client through their own indirection,
    so a stub installed on one never answers the other's prompts.
    """

    def _serve(module: ModuleType, *script: str | Exception) -> StubClient:
        client = StubClient(*script)
        monkeypatch.setattr(module, "default_model_client", lambda: client)
        return client

    return _serve


@pytest.fixture
def no_backoff(monkeypatch: pytest.MonkeyPatch) -> None:
    async def instant(_seconds: float) -> None:
        return None

    monkeypatch.setattr(invention_service, "SLEEP", instant)


@pytest.fixture
def generation_jobs_scheduled() -> None:
    """Start generation jobs through the production post-commit seam, as ``main.lifespan`` does.

    Teardown is ``no_generation_job_scheduler``'s reset, which runs after this.
    """
    register_generation_job_scheduler(generation_job_service.schedule_jobs)


@pytest.fixture
def configured_engine() -> MotifEngine:
    """``add_mined_motif`` reaches the process-lifetime engine; a suite needs its own.

    Not autouse: only a test that drives a mining job to acceptance reaches
    ``link_service._require_engine``. ``quiet_refresh_state``'s ``reset()``
    leaves the engine alone, so a test that needs one must ask for it rather
    than inherit whatever an earlier suite configured.
    """
    engine = MotifEngine(load_shipped_motifs())
    link_service.configure(engine)
    return engine


@pytest.fixture
def tracked_progress(monkeypatch: pytest.MonkeyPatch) -> tuple[GenerationProgress, FakeClock]:
    """A fresh offer-progress tracker on a hand-advanced clock, installed where ``_work`` and the offer service look.

    Both read ``offer_progress.progress`` at call time, so swapping the module
    attribute is enough. The clock is the tracker's alone: it moves no slot
    gate and no collection deadline (``_gated_collection`` patches
    ``offer_service.time`` separately), so a test advances it only to make a
    latency sample read a known figure (D-WALL: presentation only).
    """
    clock = FakeClock()
    tracked = GenerationProgress(clock=clock)
    monkeypatch.setattr(offer_progress, "progress", tracked)
    return tracked, clock


@pytest.fixture
def stolen_claim(monkeypatch: pytest.MonkeyPatch, session: AsyncSession) -> None:
    """Move the job row back to ``queued`` just before its terminal write, as a redrive reset would.

    The real compare-and-swap then runs against a row that is no longer
    ``running`` and affects zero rows, which is the lost-claim case reached
    deterministically rather than by racing two tasks. Shared by the invention
    suites (#726): a refused stale motif loses its claim the same way.
    """
    real_terminate = invention_service._terminate
    real_grant = invention_service._grant

    async def steal(job_id: UUID) -> None:
        await session.execute(
            update(InventionJob).where(col(InventionJob.id) == job_id).values(status=JobStatus.QUEUED)
        )
        await session.commit()

    async def terminate(
        work_session: AsyncSession, judged: invention_service._JudgedJob, status: JobStatus, *, error: str | None
    ) -> bool:
        await steal(judged.job_id)
        return await real_terminate(work_session, judged, status, error=error)

    async def grant(
        work_session: AsyncSession,
        judged: invention_service._JudgedJob,
        crossing: MotifCrossing,
        skill: Skill,
        *,
        from_status: JobStatus = JobStatus.RUNNING,
    ) -> bool:
        await steal(judged.job_id)
        return await real_grant(work_session, judged, crossing, skill, from_status=from_status)

    monkeypatch.setattr(invention_service, "_terminate", terminate)
    monkeypatch.setattr(invention_service, "_grant", grant)
