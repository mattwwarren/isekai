"""An invention job naming a stale or missing mined motif ends ``failed``, never ``running`` (#726).

The prompt build refuses such a job with ``UnknownMotifError`` after the claim
has committed ``running``. Through the crash handler alone the row stayed
``running``, and every boot's ``redrive_unfinished`` reset and re-crashed it.
``run_job`` now writes ``failed`` first and then, best-effort and in a
transaction of its own, retires the stale row so its id is free again.

No model is ever called here (D-LLM): the refusal lands before the call, and
every test pins that with ``StubClient.calls == 0`` and no ``model_call`` row.
"""

from __future__ import annotations

import logging
from collections.abc import Callable, Collection
from typing import Any
from uuid import UUID

import pytest
from sqlalchemy.ext.asyncio import AsyncSession

from isekai_oracle.invention import offer_progress, service
from isekai_oracle.invention.offer_progress import GenerationProgress
from isekai_oracle.models.invention_job import InventionJob, JobStatus
from isekai_oracle.models.mined_motif import MinedMotifStatus
from isekai_oracle.models.model_call import ModelCallClientKind
from isekai_oracle.tests.helpers.invention import (
    FakeClock,
    ModelCallSpec,
    StubClient,
    _make_job,
    _reload,
    _run_one,
    _serve,
    model_calls_for,
    valid_response,
)
from isekai_oracle.tests.helpers.logs import capture_logs, logged_events, logged_named, logged_number, logged_text
from isekai_oracle.tests.helpers.motifs import STALE_WHERE_DOC
from isekai_oracle.tests.integration.support.skills import MinedMotifRowFactory, mined_motif_status

STALE_ID = str(STALE_WHERE_DOC["id"])
MISSING_ID = "mined:nobody_has_this_one"

VALID_DOC: dict[str, Any] = {
    "id": "mined:sprint_then_jump_stale_suite",
    "kind": "sequence",
    "threshold": 4,
    "decay_half_life_s": 150,
    "pattern": {"steps": [{"verb": "sprint"}, {"verb": "jump"}], "max_gap_turns": 1},
}

SERVICE_LOGGER = logging.getLogger(service.__name__)


async def _run_logged(session: AsyncSession, **crossing: object) -> tuple[UUID, list[logging.LogRecord]]:
    with capture_logs(SERVICE_LOGGER, logging.INFO) as records:
        job_id = await _run_one(session, **crossing)
    return job_id, records


@pytest.fixture
def stub(monkeypatch: pytest.MonkeyPatch) -> StubClient:
    """A client that would answer if asked; every test here asserts it never is."""
    return _serve(monkeypatch, StubClient(valid_response()))


class TestAStaleMotifFailsTheJob:
    async def test_the_job_ends_failed_and_the_stale_row_is_retired(
        self,
        session: AsyncSession,
        stub: StubClient,
        actor_factory: Callable[[], str],
        mined_motif_row: MinedMotifRowFactory,
    ) -> None:
        actor = actor_factory()
        row_id = (await mined_motif_row(actor, STALE_WHERE_DOC)).id

        job_id, records = await _run_logged(session, actor=actor, motif_id=STALE_ID)

        job = await _reload(session, job_id)
        assert job.status == JobStatus.FAILED
        assert job.error is not None
        assert STALE_ID in job.error
        assert job.attempts == 0
        assert stub.calls == 0
        assert await model_calls_for(session, job_id) == []
        assert await mined_motif_status(session, row_id) == MinedMotifStatus.DROPPED
        assert "invention_job_crashed" not in logged_events(records)

    async def test_it_logs_the_failure_with_the_jobs_context(
        self,
        session: AsyncSession,
        stub: StubClient,
        actor_factory: Callable[[], str],
        mined_motif_row: MinedMotifRowFactory,
    ) -> None:
        actor = actor_factory()
        await mined_motif_row(actor, STALE_WHERE_DOC)

        job_id, records = await _run_logged(session, actor=actor, motif_id=STALE_ID)

        (record,) = logged_named(records, "invention_job_failed")
        assert logged_text(record, "job_id") == str(job_id)
        assert logged_text(record, "motif_id") == STALE_ID
        assert logged_text(record, "actor") == actor
        assert logged_number(record, "attempts") == 0
        assert STALE_ID in logged_text(record, "error")
        assert stub.calls == 0

    async def test_an_id_with_no_row_fails_and_leaves_every_other_row_alone(
        self,
        session: AsyncSession,
        stub: StubClient,
        actor_factory: Callable[[], str],
        mined_motif_row: MinedMotifRowFactory,
    ) -> None:
        actor = actor_factory()
        valid_id = (await mined_motif_row(actor, VALID_DOC)).id
        stale_id = (await mined_motif_row(actor, STALE_WHERE_DOC)).id

        job_id = await _run_one(session, actor=actor, motif_id=MISSING_ID)

        job = await _reload(session, job_id)
        assert job.status == JobStatus.FAILED
        assert job.error is not None
        assert MISSING_ID in job.error
        assert stub.calls == 0
        assert await mined_motif_status(session, valid_id) == MinedMotifStatus.ACTIVE
        assert await mined_motif_status(session, stale_id) == MinedMotifStatus.ACTIVE

    async def test_an_offer_candidate_fails_and_its_progress_marker_is_cleared(
        self,
        session: AsyncSession,
        stub: StubClient,
        actor_factory: Callable[[], str],
        mined_motif_row: MinedMotifRowFactory,
        tracked_progress: tuple[GenerationProgress, FakeClock],
    ) -> None:
        tracked, _clock = tracked_progress
        actor = actor_factory()
        await mined_motif_row(actor, STALE_WHERE_DOC)

        job_id = await _run_one(session, actor=actor, motif_id=STALE_ID, offer_id="offer:stale-motif")

        assert (await _reload(session, job_id)).status == JobStatus.FAILED
        assert tracked.phase(job_id) is None
        assert offer_progress.progress is tracked
        assert stub.calls == 0


class TestNotRedrivenAfterRestart:
    async def test_a_running_orphan_fails_once_and_is_never_redriven_again(
        self,
        session: AsyncSession,
        stub: StubClient,
        actor_factory: Callable[[], str],
        mined_motif_row: MinedMotifRowFactory,
    ) -> None:
        """The restart shape the ticket names: a process died with the job ``running``."""
        actor = actor_factory()
        row_id = (await mined_motif_row(actor, STALE_WHERE_DOC)).id
        # ``_make_job`` rather than an inline row, as ``TestRedriveAfterRestart`` builds it: shorter by a clause.
        job_id = await _make_job(
            session,
            status=JobStatus.RUNNING,
            actor=actor,
            spec=ModelCallSpec(client_kind=ModelCallClientKind.RECORDED, motif_id=STALE_ID),
        )

        first = await service.redrive_unfinished(session)
        await service.drain_jobs()

        assert first == 1
        assert (await _reload(session, job_id)).status == JobStatus.FAILED

        second = await service.redrive_unfinished(session)

        assert second == 0
        assert not service._BACKGROUND_JOBS
        await service.drain_jobs()
        assert (await _reload(session, job_id)).status == JobStatus.FAILED
        assert stub.calls == 0
        assert await model_calls_for(session, job_id) == []
        assert await mined_motif_status(session, row_id) == MinedMotifStatus.DROPPED


class TestALostClaim:
    @pytest.mark.usefixtures("stolen_claim")
    async def test_it_logs_the_lost_claim_and_writes_nothing(
        self,
        session: AsyncSession,
        stub: StubClient,
        actor_factory: Callable[[], str],
        mined_motif_row: MinedMotifRowFactory,
    ) -> None:
        actor = actor_factory()
        row_id = (await mined_motif_row(actor, STALE_WHERE_DOC)).id

        job_id, records = await _run_logged(session, actor=actor, motif_id=STALE_ID)

        assert (await _reload(session, job_id)).status == JobStatus.QUEUED
        (record,) = logged_named(records, "invention_job_claim_lost")
        assert logged_text(record, "actor") == actor
        assert logged_number(record, "attempts") == 0
        assert logged_text(record, "motif_id") == STALE_ID
        assert logged_events(records).isdisjoint({"invention_job_crashed", "invention_job_failed"})
        # The staleness is a fact about the row, not about who owns the job.
        assert await mined_motif_status(session, row_id) == MinedMotifStatus.DROPPED
        assert stub.calls == 0


class TestWriteFailures:
    async def test_a_retire_failure_still_leaves_the_job_failed(
        self,
        session: AsyncSession,
        stub: StubClient,
        monkeypatch: pytest.MonkeyPatch,
        actor_factory: Callable[[], str],
        mined_motif_row: MinedMotifRowFactory,
    ) -> None:
        """FAILED is written first, so a retire that raises cannot reopen the redrive loop."""

        async def broken_retire(
            _session: AsyncSession, _motif_ids: Collection[str], _job_context: dict[str, object]
        ) -> list[str]:
            msg = "the retire could not reach the database"
            raise RuntimeError(msg)

        monkeypatch.setattr(service, "retire_uncompilable_mined_motifs", broken_retire)
        actor = actor_factory()
        row_id = (await mined_motif_row(actor, STALE_WHERE_DOC)).id

        job_id, records = await _run_logged(session, actor=actor, motif_id=STALE_ID)

        assert (await _reload(session, job_id)).status == JobStatus.FAILED
        (record,) = logged_named(records, "mined_motif_retire_failed")
        assert logged_text(record, "motif_id") == STALE_ID
        assert "invention_job_crashed" not in logged_events(records)
        assert await mined_motif_status(session, row_id) == MinedMotifStatus.ACTIVE
        assert stub.calls == 0

    async def test_a_terminal_write_the_database_refuses_every_time_leaves_the_job_redrivable(
        self,
        session: AsyncSession,
        stub: StubClient,
        monkeypatch: pytest.MonkeyPatch,
        actor_factory: Callable[[], str],
        mined_motif_row: MinedMotifRowFactory,
    ) -> None:
        """The residual that is left: when no terminal write can land, the row stays ``running`` and redrivable.

        The crash handler tries its own ``failed`` write (#861), so the stale-motif write and the crash write both
        raise here: two ``_terminate`` calls, and the failure of the second is logged as unrecorded.
        """
        terminate_calls = 0

        async def broken_terminate(
            _session: AsyncSession, _judged: service._JudgedJob, _status: JobStatus, *, error: str | None
        ) -> bool:
            nonlocal terminate_calls
            terminate_calls += 1
            msg = f"the terminal write could not land: {error}"
            raise RuntimeError(msg)

        monkeypatch.setattr(service, "_terminate", broken_terminate)
        actor = actor_factory()
        await mined_motif_row(actor, STALE_WHERE_DOC)

        job_id, records = await _run_logged(session, actor=actor, motif_id=STALE_ID)

        job: InventionJob = await _reload(session, job_id)
        assert job.status == JobStatus.RUNNING
        assert terminate_calls == 2
        assert "invention_job_crashed" in logged_events(records)
        assert len(logged_named(records, "invention_job_crash_unrecorded")) == 1
        assert stub.calls == 0

    async def test_a_transient_fault_on_the_failed_write_is_ended_by_the_crash_handler(
        self,
        session: AsyncSession,
        stub: StubClient,
        monkeypatch: pytest.MonkeyPatch,
        actor_factory: Callable[[], str],
        mined_motif_row: MinedMotifRowFactory,
    ) -> None:
        """#861: a fault on the first ``failed`` write no longer strands the row; the crash handler ends it."""
        real_terminate = service._terminate
        terminate_calls = 0

        async def flaky_terminate(
            terminate_session: AsyncSession, judged: service._JudgedJob, status: JobStatus, *, error: str | None
        ) -> bool:
            nonlocal terminate_calls
            terminate_calls += 1
            if terminate_calls == 1:
                msg = "the first terminal write could not land"
                raise RuntimeError(msg)
            return await real_terminate(terminate_session, judged, status, error=error)

        monkeypatch.setattr(service, "_terminate", flaky_terminate)
        actor = actor_factory()
        row_id = (await mined_motif_row(actor, STALE_WHERE_DOC)).id

        job_id, records = await _run_logged(session, actor=actor, motif_id=STALE_ID)

        job: InventionJob = await _reload(session, job_id)
        assert job.status == JobStatus.FAILED
        assert job.error is not None
        assert "RuntimeError" in job.error
        assert len(logged_named(records, "invention_job_crashed")) == 1
        assert len(logged_named(records, "invention_job_failed")) == 1
        assert stub.calls == 0
        # ``_fail_unknown_motif`` raised before ``_release_refused_motif``, so the stale row was never retired.
        assert await mined_motif_status(session, row_id) == MinedMotifStatus.ACTIVE
