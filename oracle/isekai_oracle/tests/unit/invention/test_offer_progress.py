"""The offer-progress tracker and its state reducer, by themselves, with no database (#687, RFC 0012 A10).

``GenerationProgress`` is what lets an ``offer_status`` frame say more than the
row can: a ``running`` row is claimed, waiting for a slot, inside its model call
or being judged, and only the tracker knows which. It also keeps the rolling
latency the frame carries. Everything here runs on ``FakeClock``, so no test
sleeps for an elapsed time, and the reducer is fed plain ``(id, status)`` rows.

The marker methods are called from inside ``invention.service._work``, so they
must never raise (a raise there would strand a row ``running``) and must only
listen to the task that claimed the job.
"""

from __future__ import annotations

import asyncio
import statistics
from collections.abc import Callable
from uuid import UUID, uuid4

import pytest

from isekai_oracle.contract.link_message import MAX_OFFER_CANDIDATES, MAX_OFFER_STATUS_LATENCY_MS, OfferStatusState
from isekai_oracle.invention.offer_progress import (
    LATENCY_WINDOW,
    RECENT_OFFERS,
    GenerationProgress,
    offer_state,
)
from isekai_oracle.models.invention_job import JobStatus
from isekai_oracle.tests.helpers.invention import FakeClock

Marker = Callable[[GenerationProgress, UUID], None]

GATED_MARKERS: list[Marker] = [
    GenerationProgress.thinking,
    GenerationProgress.validating,
    GenerationProgress.finish,
]
ALL_MARKERS: list[Marker] = [GenerationProgress.begin, *GATED_MARKERS]
GATED_IDS = ["thinking", "validating", "finish"]
ALL_IDS = ["begin", *GATED_IDS]

CLOSED = frozenset({JobStatus.GRANTED, JobStatus.DECLINED})
"""What the offer service hands the reducer: a choice already made for the offer."""


def _tracker() -> tuple[GenerationProgress, FakeClock]:
    clock = FakeClock()
    return GenerationProgress(clock=clock), clock


def _generate(progress: GenerationProgress, clock: FakeClock, seconds: float) -> UUID:
    """One candidate claimed, answered, judged and finished ``seconds`` after its claim, from the calling task."""
    job_id = uuid4()
    progress.begin(job_id)
    progress.thinking(job_id)
    progress.validating(job_id)
    clock.advance(seconds)
    progress.finish(job_id)
    return job_id


def _claim_before(marker: Marker, progress: GenerationProgress, job_id: UUID) -> None:
    """Claim ``job_id`` from the calling task, stopping at a phase ``marker`` would change if it were heard.

    ``thinking`` and ``validating`` would move a ``queued`` entry; ``finish``
    would pop a ``validating`` one and record a sample.
    """
    progress.begin(job_id)
    if marker is GenerationProgress.finish:
        progress.thinking(job_id)
        progress.validating(job_id)


def _snapshot(progress: GenerationProgress) -> dict[UUID, OfferStatusState]:
    """Every entry's phase, copied: the entries themselves are mutated in place."""
    return {job_id: generation.phase for job_id, generation in progress._generations.items()}


async def _from_another_task(marker: Marker, progress: GenerationProgress, job_id: UUID) -> None:
    async def call() -> None:
        marker(progress, job_id)

    await asyncio.create_task(call())


async def _from_a_loop_callback(marker: Marker, progress: GenerationProgress, job_id: UUID) -> None:
    """Call ``marker`` from a ``call_soon`` callback: a running loop, but no current task."""
    loop = asyncio.get_running_loop()
    called: asyncio.Future[None] = loop.create_future()

    def callback() -> None:
        assert asyncio.current_task() is None
        marker(progress, job_id)
        called.set_result(None)

    loop.call_soon(callback)
    await called


class TestLatency:
    def test_it_is_absent_before_any_generation_finishes(self) -> None:
        progress, _ = _tracker()

        assert progress.latency_ms() is None

    async def test_a_validated_generation_records_its_claim_to_verdict_time_in_whole_ms(self) -> None:
        progress, clock = _tracker()
        clock.advance(10.0)

        _generate(progress, clock, 2.5)

        latency = progress.latency_ms()
        assert latency == 2500
        assert isinstance(latency, int)

    @pytest.mark.parametrize("reached", ["queued", "thinking"])
    async def test_a_generation_that_never_reached_validating_records_nothing(self, reached: OfferStatusState) -> None:
        """Retired while waiting for a slot (``queued``), or a transport failure (``thinking``)."""
        progress, clock = _tracker()
        job_id = uuid4()
        progress.begin(job_id)
        if reached == "thinking":
            progress.thinking(job_id)
        clock.advance(3.0)

        progress.finish(job_id)

        assert progress.latency_ms() is None
        assert progress.phase(job_id) is None

    async def test_the_window_keeps_only_the_most_recent_samples(self) -> None:
        assert LATENCY_WINDOW == RECENT_OFFERS * MAX_OFFER_CANDIDATES == 12
        progress, clock = _tracker()
        seconds = list(range(1, LATENCY_WINDOW + 6))

        for second in seconds:
            _generate(progress, clock, float(second))

        kept = [second * 1000 for second in seconds[-LATENCY_WINDOW:]]
        assert len(progress._latencies) == LATENCY_WINDOW
        assert list(progress._latencies) == kept
        assert progress.latency_ms() == statistics.median_low(kept)

    async def test_a_sample_beyond_the_contract_ceiling_is_clamped_to_it(self) -> None:
        progress, clock = _tracker()

        _generate(progress, clock, MAX_OFFER_STATUS_LATENCY_MS / 1000 + 100.0)

        assert progress.latency_ms() == MAX_OFFER_STATUS_LATENCY_MS

    @pytest.mark.parametrize(
        ("seconds", "expected"),
        [([3.0, 1.0, 2.0], 2000), ([4.0, 1.0, 3.0, 2.0], 2000)],
        ids=["odd", "even"],
    )
    async def test_the_figure_is_the_low_median_of_the_window(self, seconds: list[float], expected: int) -> None:
        """``median_low``: always one of the samples, so always a whole-ms int, never a mean of two."""
        progress, clock = _tracker()

        for second in seconds:
            _generate(progress, clock, second)

        latency = progress.latency_ms()
        assert latency == expected
        assert isinstance(latency, int)
        assert 0 <= latency <= MAX_OFFER_STATUS_LATENCY_MS


class TestOwnership:
    @pytest.mark.parametrize("marker", GATED_MARKERS, ids=GATED_IDS)
    async def test_a_call_from_a_task_that_did_not_claim_the_job_is_ignored(self, marker: Marker) -> None:
        progress, clock = _tracker()
        job_id = uuid4()
        _claim_before(marker, progress, job_id)
        before = _snapshot(progress)
        clock.advance(1.0)

        await _from_another_task(marker, progress, job_id)

        assert _snapshot(progress) == before
        assert progress.latency_ms() is None

    async def test_the_claiming_task_advances_its_own_job(self) -> None:
        progress, clock = _tracker()
        job_id = uuid4()

        progress.begin(job_id)
        assert progress.phase(job_id) == "queued"
        progress.thinking(job_id)
        assert progress.phase(job_id) == "thinking"
        progress.validating(job_id)
        assert progress.phase(job_id) == "validating"
        clock.advance(1.0)
        progress.finish(job_id)

        assert progress.phase(job_id) is None
        assert progress.latency_ms() == 1000

    async def test_a_fresh_claim_supersedes_a_stale_owner(self) -> None:
        """A same-process redrive: the stale task can neither advance nor pop the fresh claim's entry."""
        progress, clock = _tracker()
        job_id = uuid4()
        progress.begin(job_id)
        clock.advance(5.0)
        claimed = asyncio.Event()
        answered = asyncio.Event()

        async def fresh() -> None:
            progress.begin(job_id)
            claimed.set()
            await answered.wait()
            progress.thinking(job_id)
            progress.validating(job_id)
            clock.advance(2.0)
            progress.finish(job_id)

        task = asyncio.create_task(fresh())
        await claimed.wait()

        progress.thinking(job_id)
        progress.validating(job_id)
        progress.finish(job_id)
        assert progress.phase(job_id) == "queued"
        assert progress.latency_ms() is None

        answered.set()
        await task
        # Measured from the fresh claim's stamp (5.0), not the stale one's (0.0).
        assert progress.latency_ms() == 2000
        assert progress.phase(job_id) is None


class TestTotality:
    """None of the four markers ever raises: they run inside ``_work``, where a raise strands the row."""

    @pytest.mark.parametrize("marker", GATED_MARKERS, ids=GATED_IDS)
    async def test_an_unknown_job_is_a_silent_no_op(self, marker: Marker) -> None:
        progress, _ = _tracker()
        job_id = uuid4()

        marker(progress, job_id)

        assert progress.phase(job_id) is None
        assert progress._generations == {}
        assert progress.latency_ms() is None

    @pytest.mark.parametrize("marker", ALL_MARKERS, ids=ALL_IDS)
    def test_no_running_loop_is_a_silent_no_op(self, marker: Marker) -> None:
        progress, clock = _tracker()
        job_id = uuid4()

        async def claim() -> None:
            _claim_before(marker, progress, job_id)

        if marker is not GenerationProgress.begin:
            asyncio.run(claim())
        before = _snapshot(progress)
        clock.advance(1.0)

        marker(progress, job_id)

        assert _snapshot(progress) == before
        assert progress.latency_ms() is None

    @pytest.mark.parametrize("marker", ALL_MARKERS, ids=ALL_IDS)
    async def test_a_loop_callback_with_no_current_task_is_a_silent_no_op(self, marker: Marker) -> None:
        progress, clock = _tracker()
        job_id = uuid4()
        if marker is not GenerationProgress.begin:
            _claim_before(marker, progress, job_id)
        before = _snapshot(progress)
        clock.advance(1.0)

        await _from_a_loop_callback(marker, progress, job_id)

        assert _snapshot(progress) == before
        assert progress.latency_ms() is None


async def test_reset_empties_every_entry_and_the_window() -> None:
    progress, clock = _tracker()
    _generate(progress, clock, 1.0)
    in_flight = uuid4()
    progress.begin(in_flight)

    progress.reset()

    assert progress.latency_ms() is None
    assert progress.phase(in_flight) is None


def _phases(marked: dict[UUID, OfferStatusState]) -> Callable[[UUID], OfferStatusState | None]:
    return marked.get


class TestOfferState:
    def test_no_rows_has_no_state(self) -> None:
        assert offer_state([], _phases({}), closed=CLOSED) is None

    def test_the_least_advanced_unfinished_candidate_wins(self) -> None:
        judged, answering, waiting = uuid4(), uuid4(), uuid4()
        marked: dict[UUID, OfferStatusState] = {judged: "validating", answering: "thinking", waiting: "queued"}
        rows = [(judged, JobStatus.RUNNING), (answering, JobStatus.RUNNING), (waiting, JobStatus.RUNNING)]

        assert offer_state(rows, _phases(marked), closed=CLOSED) == "queued"
        assert offer_state(rows[:2], _phases(marked), closed=CLOSED) == "thinking"
        assert offer_state(rows[:1], _phases(marked), closed=CLOSED) == "validating"

    def test_finished_candidates_do_not_hold_the_state_back(self) -> None:
        answering = uuid4()
        rows = [(uuid4(), JobStatus.OFFERED), (uuid4(), JobStatus.REJECTED), (answering, JobStatus.RUNNING)]

        assert offer_state(rows, _phases({answering: "thinking"}), closed=CLOSED) == "thinking"

    def test_every_candidate_finished_but_unanswered_is_validating(self) -> None:
        rows = [(uuid4(), JobStatus.OFFERED), (uuid4(), JobStatus.REJECTED), (uuid4(), JobStatus.FAILED)]

        assert offer_state(rows, _phases({}), closed=CLOSED) == "validating"

    @pytest.mark.parametrize("resolved", sorted(CLOSED))
    def test_a_closed_row_means_the_menu_is_closed(self, resolved: JobStatus) -> None:
        waiting = uuid4()
        rows = [(uuid4(), resolved), (waiting, JobStatus.RUNNING)]

        assert offer_state(rows, _phases({waiting: "queued"}), closed=CLOSED) is None

    @pytest.mark.parametrize(
        ("status", "expected"),
        [(JobStatus.RUNNING, "thinking"), (JobStatus.QUEUED, "queued")],
    )
    def test_a_row_with_no_marker_falls_back_to_its_db_status(
        self, status: JobStatus, expected: OfferStatusState
    ) -> None:
        assert offer_state([(uuid4(), status)], _phases({}), closed=CLOSED) == expected

    @pytest.mark.parametrize(
        ("status", "marked"),
        [(JobStatus.QUEUED, "thinking"), (JobStatus.RUNNING, "queued"), (JobStatus.RUNNING, "validating")],
    )
    def test_a_marker_overrides_the_db_fallback(self, status: JobStatus, marked: OfferStatusState) -> None:
        job_id = uuid4()

        assert offer_state([(job_id, status)], _phases({job_id: marked}), closed=CLOSED) == marked
