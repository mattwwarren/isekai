"""An invention job's model call is bounded from slot acquisition, and a crashed job's row ends ``failed`` (#861).

The five ``running`` rows the ticket saw were not leaked: they waited for one of
the two shared model-call slots with the row already ``running``. So the bound
counts from the moment a job holds a slot (time queued is #860's), a call held
past it ends the job ``failed``, and a task that raised after its claim no
longer leaves ``running`` behind. A cancelled task (the shutdown drain) still
writes nothing, so the next boot's ``redrive_unfinished`` recovers it.

Rows are awaited through ``drain_jobs`` under ``asyncio.wait_for`` and then
reloaded: ``_wait_until`` polls a synchronous predicate, so it can watch
in-memory state (the semaphore) but not a database row. No test hits a model
(D-LLM): ``StubClient`` and ``GatedClient`` only.
"""

from __future__ import annotations

import asyncio
import logging
from collections.abc import Callable
from uuid import UUID

import pytest
from sqlalchemy import exc as sa_exc
from sqlalchemy import select
from sqlalchemy.ext.asyncio import AsyncSession

from isekai_oracle.core.config import INVENTION_JOB_BOUND_ERROR_KEY, settings
from isekai_oracle.invention import service
from isekai_oracle.models.activity_log import ActivityLog
from isekai_oracle.models.invention_job import JobStatus
from isekai_oracle.models.model_call import ModelCallOutcome
from isekai_oracle.tests.helpers.invention import (
    DRAIN_TIMEOUT_S,
    GATE_TIMEOUT_S,
    GatedClient,
    StubClient,
    _release_all,
    _reload,
    _run_one,
    _serve,
    _serve_mining,
    _skill_count,
    _wait_until,
    make_crossing,
    model_calls_for,
    park_two_slots,
    valid_response,
)
from isekai_oracle.tests.helpers.logs import capture_logs, logged_events, logged_named, logged_text
from isekai_oracle.tests.integration.support.invention import patch_accepting_balance

SERVICE_LOGGER = logging.getLogger(service.__name__)

HELD_BOUND_S = 0.3
"""The explicit bound the held-call tests set: short enough to wait out, long enough to be unmistakable."""

QUEUED_BOUND_S = 1.0
"""The queued-wait guard's bound. It covers the provenance DB write, so 0.3 s can expire under load."""


async def _release_and_drain(*clients: GatedClient) -> None:
    """Open every gate and let the jobs finish; cancel what a failed test left hung so no task outlives it."""
    for client in clients:
        client.release()
    try:
        await asyncio.wait_for(service.drain_jobs(), DRAIN_TIMEOUT_S)
    except TimeoutError:
        for task in tuple(service._BACKGROUND_JOBS):
            task.cancel()
        await service.drain_jobs()


async def _assert_both_slots_are_free() -> None:
    """Take both shared slots through the public API: this hangs, and so times out, if either leaked."""
    semaphore = service.model_call_semaphore()
    async with asyncio.timeout(2), semaphore.slot(), semaphore.slot():
        pass
    assert semaphore.waiting == 0


async def _transition_rows(session: AsyncSession, job_id: UUID) -> list[ActivityLog]:
    result = await session.execute(
        select(ActivityLog).where(
            ActivityLog.resource_type == service.INVENTION_JOB_TRANSITION_RESOURCE, ActivityLog.resource_id == job_id
        )
    )
    return list(result.scalars().all())


async def test_a_call_held_past_the_bound_ends_the_job_failed(
    session: AsyncSession, monkeypatch: pytest.MonkeyPatch, actor_factory: Callable[[], str]
) -> None:
    monkeypatch.setattr(settings, "invention_job_bound_s", HELD_BOUND_S)
    patch_accepting_balance(monkeypatch)
    client = _serve(monkeypatch, GatedClient(valid_response()))
    actor = actor_factory()

    with capture_logs(SERVICE_LOGGER, logging.INFO) as records:
        try:
            job_id = await service.enqueue(session, make_crossing(actor=actor))
            await asyncio.wait_for(client.entered.wait(), GATE_TIMEOUT_S)
            await asyncio.wait_for(service.drain_jobs(), DRAIN_TIMEOUT_S)
        finally:
            await _release_and_drain(client)

    job = await _reload(session, job_id)
    assert job.status == JobStatus.FAILED
    assert job.error is not None
    assert INVENTION_JOB_BOUND_ERROR_KEY in job.error
    assert job.attempts == client.calls == 1
    assert await _skill_count(session, actor) == 0
    # A cancelled attempt writes no ``model_call`` row (the same gap ``generation_job_service._ask`` documents).
    assert await model_calls_for(session, job_id) == []
    (failed,) = logged_named(records, "invention_job_failed")
    assert INVENTION_JOB_BOUND_ERROR_KEY in logged_text(failed, "error")
    assert "invention_job_crashed" not in logged_events(records)
    # The timeout ends the job through the same audited transition as a crash: one row, reason == the row's error.
    (audit,) = await _transition_rows(session, job_id)
    assert audit.details["reason"] == job.error
    assert audit.details["actor"] == actor
    assert audit.details["prior_status"] == JobStatus.RUNNING.value
    assert audit.details["next_status"] == JobStatus.FAILED.value
    await _assert_both_slots_are_free()


@pytest.mark.usefixtures("configured_engine")
async def test_time_queued_for_a_slot_does_not_count_against_the_bound(
    session: AsyncSession, monkeypatch: pytest.MonkeyPatch, actor_factory: Callable[[], str]
) -> None:
    """A guard: the bound starts at slot acquisition, so a job waiting behind a backlog is not failed for it."""
    monkeypatch.setattr(settings, "invention_job_bound_s", QUEUED_BOUND_S)
    patch_accepting_balance(monkeypatch)
    arrivals: list[str] = []
    mining = _serve_mining(monkeypatch, arrivals, count=2)
    stub = _serve(monkeypatch, StubClient(valid_response()))
    semaphore = service.model_call_semaphore()

    try:
        await park_two_slots(session, mining, actor_factory)
        job_id = await service.enqueue(session, make_crossing(actor=actor_factory()))
        await _wait_until(lambda: semaphore.waiting == 1)
        # A negative assertion needs elapsed time: three times the bound, spent queued.
        await asyncio.sleep(QUEUED_BOUND_S * 3)

        queued = await _reload(session, job_id)
        assert queued.status == JobStatus.RUNNING
        assert queued.error is None
        assert stub.calls == 0

        await _release_all(mining)
        await asyncio.wait_for(service.drain_jobs(), DRAIN_TIMEOUT_S)
    finally:
        await _release_all(mining)

    done = await _reload(session, job_id)
    assert done.status == JobStatus.GRANTED
    assert done.error is None
    assert stub.calls == 1


async def test_a_crash_after_the_claim_ends_the_row_failed(
    session: AsyncSession, monkeypatch: pytest.MonkeyPatch, actor_factory: Callable[[], str]
) -> None:
    monkeypatch.setattr(settings, "invention_job_bound_s", None)
    _serve(monkeypatch, StubClient(valid_response()))

    def exploding_judge(*_args: object, **_kwargs: object) -> service._Outcome:
        msg = "boom"
        raise RuntimeError(msg)

    monkeypatch.setattr(service, "_judge", exploding_judge)
    actor = actor_factory()

    with capture_logs(SERVICE_LOGGER, logging.INFO) as records:
        job_id = await _run_one(session, actor=actor)

    job = await _reload(session, job_id)
    assert job.status == JobStatus.FAILED
    assert job.error is not None
    assert "RuntimeError" in job.error
    assert "invention_job_crashed" in job.error
    # The crash write cannot know the recorder's count; the ``model_call`` rows hold the truth.
    assert job.attempts == 0
    assert len(logged_named(records, "invention_job_crashed")) == 1
    assert len(logged_named(records, "invention_job_failed")) == 1
    assert await _skill_count(session, actor) == 0
    (call,) = await model_calls_for(session, job_id)
    assert call.outcome == ModelCallOutcome.OK


async def test_a_crash_after_the_terminal_write_leaves_the_terminal_row_alone(
    session: AsyncSession, monkeypatch: pytest.MonkeyPatch, actor_factory: Callable[[], str]
) -> None:
    """A guard: the crash write is a compare-and-swap on ``running``, so it cannot overwrite a landed grant."""
    monkeypatch.setattr(settings, "invention_job_bound_s", None)
    patch_accepting_balance(monkeypatch)
    _serve(monkeypatch, StubClient(valid_response()))

    def exploding_log(*_args: object, **_kwargs: object) -> None:
        msg = "boom after the grant"
        raise RuntimeError(msg)

    monkeypatch.setattr(service, "_log_balance_gate_recorded", exploding_log)
    actor = actor_factory()

    with capture_logs(SERVICE_LOGGER, logging.INFO) as records:
        job_id = await _run_one(session, actor=actor)

    job = await _reload(session, job_id)
    assert job.status == JobStatus.GRANTED
    assert job.error is None
    assert job.skill_id is not None
    assert await _skill_count(session, actor) == 1
    assert len(logged_named(records, "invention_job_crashed")) == 1
    assert "invention_job_failed" not in logged_events(records)


async def test_a_crash_from_an_old_claim_cannot_fail_a_redriven_claim(
    session: AsyncSession, monkeypatch: pytest.MonkeyPatch, actor_factory: Callable[[], str]
) -> None:
    """A crash handler carries its claim token, so redrive cannot make an old task fail the new owner."""
    monkeypatch.setattr(settings, "invention_job_bound_s", None)
    patch_accepting_balance(monkeypatch)
    old_client = GatedClient(valid_response())
    new_client = GatedClient(valid_response())
    real_judge = service._judge

    def exploding_judge(*_args: object, **_kwargs: object) -> service._Outcome:
        msg = "old task crashed"
        raise RuntimeError(msg)

    monkeypatch.setattr(service, "_judge", exploding_judge)
    actor = actor_factory()

    with capture_logs(SERVICE_LOGGER, logging.INFO) as records:
        try:
            job_id = await service.enqueue(session, make_crossing(actor=actor), old_client)
            await asyncio.wait_for(old_client.entered.wait(), GATE_TIMEOUT_S)
            (old_task,) = tuple(service._BACKGROUND_JOBS)

            assert await service.redrive_unfinished(session, new_client) == 1
            await asyncio.wait_for(new_client.entered.wait(), GATE_TIMEOUT_S)

            old_client.release()
            await old_task
            assert (await _reload(session, job_id)).status == JobStatus.RUNNING

            monkeypatch.setattr(service, "_judge", real_judge)
            new_client.release()
            await asyncio.wait_for(service.drain_jobs(), DRAIN_TIMEOUT_S)
        finally:
            await _release_and_drain(old_client, new_client)

    assert (await _reload(session, job_id)).status == JobStatus.GRANTED
    assert len(logged_named(records, "invention_job_crashed")) == 1
    assert "invention_job_failed" not in logged_events(records)


async def test_a_cancelled_job_stays_running_and_a_redrive_finishes_it(
    session: AsyncSession, monkeypatch: pytest.MonkeyPatch, actor_factory: Callable[[], str]
) -> None:
    """A guard: cancellation (the shutdown drain) writes nothing, so the next boot's redrive recovers the row."""
    monkeypatch.setattr(settings, "invention_job_bound_s", None)
    patch_accepting_balance(monkeypatch)
    gated = _serve(monkeypatch, GatedClient(valid_response()))
    job_id: UUID

    with capture_logs(SERVICE_LOGGER, logging.INFO) as records:
        try:
            job_id = await service.enqueue(session, make_crossing(actor=actor_factory()))
            await asyncio.wait_for(gated.entered.wait(), GATE_TIMEOUT_S)
            (task,) = tuple(service._BACKGROUND_JOBS)
            task.cancel()
            with pytest.raises(asyncio.CancelledError):
                await task
        finally:
            await _release_and_drain(gated)

    stranded = await _reload(session, job_id)
    assert stranded.status == JobStatus.RUNNING
    assert "invention_job_crashed" not in logged_events(records)
    assert "invention_job_failed" not in logged_events(records)
    assert service.model_call_semaphore().waiting == 0
    await _assert_both_slots_are_free()

    stub = _serve(monkeypatch, StubClient(valid_response()))
    assert await service.redrive_unfinished(session) == 1
    await asyncio.wait_for(service.drain_jobs(), DRAIN_TIMEOUT_S)

    assert (await _reload(session, job_id)).status == JobStatus.GRANTED
    assert stub.calls == 1


def _statement_error(cls: type[sa_exc.DBAPIError]) -> sa_exc.DBAPIError:
    return cls("SELECT 1", {}, Exception("driver said no"))


PERMANENT_DB_ERRORS = [
    pytest.param(lambda: _statement_error(sa_exc.IntegrityError), id="integrity"),
    pytest.param(lambda: _statement_error(sa_exc.ProgrammingError), id="programming"),
    pytest.param(lambda: sa_exc.SQLAlchemyError("some orm failure"), id="base"),
]
TRANSIENT_DB_ERRORS = [
    pytest.param(lambda: _statement_error(sa_exc.OperationalError), id="operational"),
    pytest.param(lambda: _statement_error(sa_exc.InterfaceError), id="interface"),
    pytest.param(lambda: sa_exc.DisconnectionError("connection gone"), id="disconnection"),
    pytest.param(lambda: sa_exc.TimeoutError("pool exhausted"), id="pool-timeout"),
    pytest.param(lambda: OSError("socket reset"), id="os-error"),
]


async def _run_with_judge_raising(
    session: AsyncSession,
    monkeypatch: pytest.MonkeyPatch,
    actor_factory: Callable[[], str],
    make_error: Callable[[], Exception],
) -> UUID:
    monkeypatch.setattr(settings, "invention_job_bound_s", None)
    _serve(monkeypatch, StubClient(valid_response()))

    def raising_judge(*_args: object, **_kwargs: object) -> service._Outcome:
        raise make_error()

    monkeypatch.setattr(service, "_judge", raising_judge)
    return await _run_one(session, actor=actor_factory())


@pytest.mark.parametrize("make_error", PERMANENT_DB_ERRORS)
async def test_a_permanent_database_error_after_the_claim_ends_the_row_failed(
    session: AsyncSession,
    monkeypatch: pytest.MonkeyPatch,
    actor_factory: Callable[[], str],
    make_error: Callable[[], Exception],
) -> None:
    """``SQLAlchemyError`` is the base of integrity and programming errors too: only transient ones are redriven."""
    job_id = await _run_with_judge_raising(session, monkeypatch, actor_factory, make_error)

    job = await _reload(session, job_id)
    assert job.status == JobStatus.FAILED
    assert job.error is not None
    assert "invention_job_crashed" in job.error
    assert len(await _transition_rows(session, job_id)) == 1


@pytest.mark.parametrize("make_error", TRANSIENT_DB_ERRORS)
async def test_a_transient_infrastructure_error_after_the_claim_leaves_the_row_for_redrive(
    session: AsyncSession,
    monkeypatch: pytest.MonkeyPatch,
    actor_factory: Callable[[], str],
    make_error: Callable[[], Exception],
) -> None:
    job_id = await _run_with_judge_raising(session, monkeypatch, actor_factory, make_error)

    job = await _reload(session, job_id)
    assert job.status == JobStatus.RUNNING
    assert job.error is None
    assert await _transition_rows(session, job_id) == []
