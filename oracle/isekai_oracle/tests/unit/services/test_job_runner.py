"""The shared drains must not spin on a task that is done but not yet forgotten (#899).

``asyncio.gather`` over only-finished tasks completes eagerly, and awaiting it
does not yield to the event loop. A drain that loops ``while tasks: await
gather(*tasks)`` therefore spins forever, at 100% CPU, when it runs after a
task finished but before that task's ``discard`` done-callback got its loop
turn: the callback can never run. ``asyncio.wait_for`` cannot rescue it, since
it needs the loop. So these tests bound the drain by counting ``gather`` calls.
"""

import asyncio
from collections.abc import Awaitable
from typing import Any
from uuid import UUID, uuid4

import pytest

from isekai_oracle.invention import service as invention_service
from isekai_oracle.invention.client import ModelClient
from isekai_oracle.services import job_runner, mining_service, offer_service

SPIN_LIMIT = 50
"""More ``gather`` calls than this without the loop turning is a spin, not progress."""

WAIT_TIMEOUT_S = 5.0


@pytest.fixture
def bounded_gather(monkeypatch: pytest.MonkeyPatch) -> list[int]:
    """Fail the test, instead of hanging the gate, when a drain calls ``gather`` in a spin."""
    real_gather = asyncio.gather
    calls: list[int] = []

    def bounded(*aws: Awaitable[Any], return_exceptions: bool = False) -> asyncio.Future[Any]:
        calls.append(1)
        if len(calls) > SPIN_LIMIT:
            message = f"drain called gather {len(calls)} times without yielding to the loop"
            raise AssertionError(message)
        return real_gather(*aws, return_exceptions=return_exceptions)

    monkeypatch.setattr(asyncio, "gather", bounded)
    return calls


async def _noop() -> None:
    return None


async def _finished_task() -> asyncio.Task[None]:
    """A task that has finished and has no done-callback at all."""
    task: asyncio.Task[None] = asyncio.create_task(_noop())
    await task
    return task


@pytest.mark.usefixtures("bounded_gather")
async def test_drain_returns_when_a_task_finishes_before_its_done_callback_runs() -> None:
    jobs = job_runner.BackgroundJobs()

    async def run(_job_id: UUID, _model_client: ModelClient | None) -> None:
        return None

    jobs.schedule(run, uuid4())
    task = next(iter(jobs._tasks))
    await asyncio.sleep(0)

    assert task.done()
    assert task in jobs._tasks

    await jobs.drain()

    assert not jobs._tasks


@pytest.mark.usefixtures("bounded_gather")
async def test_drain_forgets_a_finished_task_whose_done_callback_never_ran() -> None:
    jobs = job_runner.BackgroundJobs()
    jobs._tasks.add(await _finished_task())

    await jobs.drain()

    assert not jobs._tasks


@pytest.mark.usefixtures("bounded_gather")
async def test_drain_still_waits_for_an_unfinished_task() -> None:
    jobs = job_runner.BackgroundJobs()
    release = asyncio.Event()

    async def run(_job_id: UUID, _model_client: ModelClient | None) -> None:
        await release.wait()

    jobs.schedule(run, uuid4())
    drain_task = asyncio.create_task(jobs.drain())
    await asyncio.sleep(0)
    await asyncio.sleep(0)

    assert not drain_task.done()

    release.set()
    await asyncio.wait_for(drain_task, WAIT_TIMEOUT_S)

    assert not jobs._tasks


@pytest.mark.usefixtures("bounded_gather")
async def test_invention_drain_forgets_a_finished_task_without_a_done_callback(
    monkeypatch: pytest.MonkeyPatch,
) -> None:
    monkeypatch.setattr(invention_service, "_BACKGROUND_JOBS", {await _finished_task()})

    await invention_service.drain_jobs()

    assert not invention_service._BACKGROUND_JOBS


@pytest.mark.usefixtures("bounded_gather")
async def test_mining_drain_forgets_a_finished_task_without_a_done_callback(
    monkeypatch: pytest.MonkeyPatch,
) -> None:
    monkeypatch.setattr(mining_service, "_BACKGROUND_JOBS", {await _finished_task()})

    await mining_service.drain_jobs()

    assert not mining_service._BACKGROUND_JOBS


@pytest.mark.usefixtures("bounded_gather")
async def test_offer_drain_forgets_a_finished_collection_without_a_done_callback(
    monkeypatch: pytest.MonkeyPatch,
) -> None:
    monkeypatch.setitem(offer_service._COLLECTING, "o", await _finished_task())
    monkeypatch.setitem(offer_service._FLIGHTS, "o", offer_service._Flight(actor="player:x", job_ids=()))

    await offer_service.drain_offers()

    assert not offer_service._COLLECTING
    assert not offer_service._FLIGHTS
