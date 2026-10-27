"""The shared model-call gate's ordering, by itself, with no database (#656).

``PrioritySemaphore`` only reorders who gets the next free slot: it never adds
one and never takes one back. So what is pinned here is the hand-over -- which
waiter a ``release()`` admits, and when -- and the cancel paths that must not
leak or over-admit a slot. The aging window runs on ``FakeClock``, so no test
sleeps for it or races a loaded runner on it.
"""

from __future__ import annotations

import asyncio
from collections.abc import Hashable

import pytest

from isekai_oracle.core.config import Settings, settings
from isekai_oracle.invention import service as invention_service
from isekai_oracle.invention.model_slots import PrioritySemaphore, SlotPriority
from isekai_oracle.tests.helpers.invention import FakeClock, _wait_until

WINDOW_S = 10.0


def _gate(slots: int = 1, clock: FakeClock | None = None) -> PrioritySemaphore:
    return PrioritySemaphore(slots, offer_window_s=WINDOW_S, clock=clock if clock is not None else FakeClock())


async def _queue(
    sem: PrioritySemaphore,
    admitted: list[str],
    label: str,
    priority: SlotPriority = SlotPriority.DEFAULT,
    key: Hashable | None = None,
) -> asyncio.Task[None]:
    """Start a waiter and return once it is queued, so its clock stamp is the clock's current reading."""
    expected = sem.waiting + 1

    async def wait_for_slot() -> None:
        await sem.acquire(priority, key=key)
        admitted.append(label)

    task = asyncio.create_task(wait_for_slot())
    await _wait_until(lambda: sem.waiting == expected)
    return task


async def _hand_over(sem: PrioritySemaphore, admitted: list[str]) -> str:
    """Free one slot and return the label of the waiter it admitted."""
    before = len(admitted)
    sem.release()
    await _wait_until(lambda: len(admitted) == before + 1)
    return admitted[-1]


async def _yield_a_few() -> None:
    for _ in range(5):
        await asyncio.sleep(0)


async def _cancel_all(tasks: list[asyncio.Task[None]]) -> None:
    for task in tasks:
        task.cancel()
    await asyncio.gather(*tasks, return_exceptions=True)


class TestCapacity:
    @pytest.mark.asyncio
    async def test_a_third_acquire_blocks_until_a_release(self) -> None:
        sem = _gate(slots=2)
        admitted: list[str] = []
        await sem.acquire()
        await sem.acquire()

        third = await _queue(sem, admitted, "third")
        await _yield_a_few()
        assert admitted == []

        assert await _hand_over(sem, admitted) == "third"
        await third

    @pytest.mark.asyncio
    async def test_bare_acquire_and_release_need_no_argument(self) -> None:
        """Existing suites take and give back the shared slots directly."""
        sem = _gate(slots=1)
        await sem.acquire()
        sem.release()
        await asyncio.wait_for(sem.acquire(), timeout=1.0)
        sem.release()

    def test_the_default_window_is_the_offer_deadline_setting(self, monkeypatch: pytest.MonkeyPatch) -> None:
        monkeypatch.setattr(
            settings, "oracle_offer_deadline_s", Settings.model_fields["oracle_offer_deadline_s"].default
        )
        assert PrioritySemaphore(2).offer_window_s == 55.0

        monkeypatch.setattr(settings, "oracle_offer_deadline_s", 300.0)
        assert PrioritySemaphore(2).offer_window_s == 300.0

    def test_an_explicit_window_wins_over_the_setting(self, monkeypatch: pytest.MonkeyPatch) -> None:
        monkeypatch.setattr(settings, "oracle_offer_deadline_s", 300.0)

        assert PrioritySemaphore(2, offer_window_s=WINDOW_S).offer_window_s == WINDOW_S

    @pytest.mark.asyncio
    async def test_the_shared_gate_resolves_its_window_once_per_build(self, monkeypatch: pytest.MonkeyPatch) -> None:
        """``model_call_semaphore`` builds one gate per running loop; its window is the setting at that build."""
        monkeypatch.setattr(invention_service, "_MODEL_CALL_SEMAPHORES", {})
        monkeypatch.setattr(settings, "oracle_offer_deadline_s", 300.0)

        gate = invention_service.model_call_semaphore()
        assert gate.offer_window_s == 300.0

        monkeypatch.setattr(settings, "oracle_offer_deadline_s", 20.0)
        assert invention_service.model_call_semaphore() is gate
        assert gate.offer_window_s == 300.0


class TestOrdering:
    @pytest.mark.asyncio
    async def test_an_offer_queued_after_two_defaults_is_woken_first(self) -> None:
        sem = _gate()
        admitted: list[str] = []
        await sem.acquire()
        tasks = [
            await _queue(sem, admitted, "default-1"),
            await _queue(sem, admitted, "default-2"),
            await _queue(sem, admitted, "offer", SlotPriority.OFFER),
        ]

        assert await _hand_over(sem, admitted) == "offer"
        await _cancel_all(tasks)

    @pytest.mark.asyncio
    async def test_one_level_is_first_in_first_out(self) -> None:
        sem = _gate()
        admitted: list[str] = []
        await sem.acquire()
        tasks = [await _queue(sem, admitted, f"default-{index}") for index in range(3)]

        for _ in tasks:
            await _hand_over(sem, admitted)

        assert admitted == ["default-0", "default-1", "default-2"]

    @pytest.mark.asyncio
    async def test_a_held_slot_is_never_taken_back(self) -> None:
        """Non-preemption: an offer waits for a release, however many defaults hold the slots."""
        sem = _gate()
        admitted: list[str] = []
        await sem.acquire()
        offer = await _queue(sem, admitted, "offer", SlotPriority.OFFER)

        await _yield_a_few()

        assert admitted == []
        assert sem.waiting == 1
        await _hand_over(sem, admitted)
        await offer


class TestCancellation:
    @pytest.mark.asyncio
    async def test_a_cancelled_waiter_leaks_no_slot_and_stops_counting_at_once(self) -> None:
        sem = _gate()
        admitted: list[str] = []
        await sem.acquire()
        waiter = await _queue(sem, admitted, "cancelled")

        waiter.cancel()
        assert sem.waiting == 0

        await asyncio.gather(waiter, return_exceptions=True)
        sem.release()
        await asyncio.wait_for(sem.acquire(), timeout=1.0)

    @pytest.mark.asyncio
    async def test_a_waiter_cancelled_while_blocked_does_not_over_admit(self) -> None:
        """A cancelled future is ``done()`` too; releasing a slot for it would admit two."""
        sem = _gate()
        admitted: list[str] = []
        await sem.acquire()
        waiter = await _queue(sem, admitted, "cancelled")

        waiter.cancel()
        with pytest.raises(asyncio.CancelledError):
            await waiter
        sem.release()

        await asyncio.wait_for(sem.acquire(), timeout=1.0)
        second = await _queue(sem, admitted, "second")
        await _yield_a_few()
        assert admitted == []
        await _cancel_all([second])

    @pytest.mark.asyncio
    async def test_a_waiter_cancelled_after_hand_over_returns_its_slot(self) -> None:
        sem = _gate()
        admitted: list[str] = []
        await sem.acquire()
        waiter = await _queue(sem, admitted, "handed-over")

        sem.release()
        waiter.cancel()
        with pytest.raises(asyncio.CancelledError):
            await waiter

        assert admitted == []
        await asyncio.wait_for(sem.acquire(), timeout=1.0)

    @pytest.mark.asyncio
    async def test_hand_over_pops_the_waiter_before_it_resumes(self) -> None:
        sem = _gate()
        admitted: list[str] = []
        await sem.acquire()
        waiter = await _queue(sem, admitted, "next")

        sem.release()

        assert sem.waiting == 0
        assert admitted == []
        await waiter
        assert admitted == ["next"]


class TestContextManagers:
    @pytest.mark.asyncio
    async def test_async_with_releases_on_exception(self) -> None:
        sem = _gate()
        message = "inside the slot"
        with pytest.raises(RuntimeError, match=message):
            async with sem:
                raise RuntimeError(message)

        await asyncio.wait_for(sem.acquire(), timeout=1.0)

    @pytest.mark.asyncio
    async def test_slot_releases_on_exception(self) -> None:
        sem = _gate()
        message = "inside the offer slot"
        with pytest.raises(RuntimeError, match=message):
            async with sem.slot(SlotPriority.OFFER, key="job"):
                raise RuntimeError(message)

        await asyncio.wait_for(sem.acquire(), timeout=1.0)


class TestAgingWindow:
    @pytest.mark.asyncio
    async def test_the_window_is_a_public_attribute_read_at_hand_over(self, monkeypatch: pytest.MonkeyPatch) -> None:
        """R6: tests and the integration suite shrink the window through this attribute."""
        clock = FakeClock()
        sem = _gate(clock=clock)
        admitted: list[str] = []
        await sem.acquire()
        tasks = [await _queue(sem, admitted, "default"), await _queue(sem, admitted, "offer", SlotPriority.OFFER)]
        clock.advance(5.0)
        assert await _hand_over(sem, admitted) == "offer"
        await _cancel_all(tasks)

        clock = FakeClock()
        sem = _gate(clock=clock)
        admitted = []
        await sem.acquire()
        tasks = [await _queue(sem, admitted, "default"), await _queue(sem, admitted, "offer", SlotPriority.OFFER)]
        clock.advance(5.0)
        monkeypatch.setattr(sem, "offer_window_s", 3.0)
        assert await _hand_over(sem, admitted) == "default"
        await _cancel_all(tasks)

    @pytest.mark.asyncio
    async def test_a_stream_of_fresh_offers_cannot_hold_a_default_past_the_window(self) -> None:
        """R2: a default waiter is admitted at the first hand-over at or past the window, not never."""
        clock = FakeClock()
        sem = _gate(clock=clock)
        admitted: list[str] = []
        await sem.acquire()
        tasks = [await _queue(sem, admitted, "mining")]

        step_s = 3.0
        while "mining" not in admitted:
            clock.advance(step_s)
            tasks.append(await _queue(sem, admitted, f"offer@{clock.now:g}", SlotPriority.OFFER))
            winner = await _hand_over(sem, admitted)
            assert (winner == "mining") == (clock.now >= WINDOW_S)

        assert clock.now == 12.0
        assert admitted == ["offer@3", "offer@6", "offer@9", "mining"]
        await _cancel_all(tasks)

    @pytest.mark.asyncio
    async def test_an_offer_queued_after_an_aged_default_loses_the_next_hand_over(self) -> None:
        """R5: the offer guarantee holds only against default waiters younger than the window."""
        clock = FakeClock()
        sem = _gate(clock=clock)
        admitted: list[str] = []
        await sem.acquire()
        tasks = [await _queue(sem, admitted, "aged-default")]
        clock.advance(WINDOW_S + 1.0)
        tasks.append(await _queue(sem, admitted, "offer", SlotPriority.OFFER))
        tasks.append(await _queue(sem, admitted, "fresh-default"))

        assert await _hand_over(sem, admitted) == "aged-default"
        assert await _hand_over(sem, admitted) == "offer"
        assert await _hand_over(sem, admitted) == "fresh-default"
        await asyncio.gather(*tasks)

    @pytest.mark.asyncio
    async def test_an_expired_offer_no_longer_outranks_a_live_one(self) -> None:
        clock = FakeClock()
        sem = _gate(clock=clock)
        admitted: list[str] = []
        await sem.acquire()
        tasks = [await _queue(sem, admitted, "expired-offer", SlotPriority.OFFER)]
        clock.advance(WINDOW_S + 1.0)
        tasks.append(await _queue(sem, admitted, "live-offer", SlotPriority.OFFER))

        assert await _hand_over(sem, admitted) == "live-offer"
        await _cancel_all(tasks)

    @pytest.mark.asyncio
    async def test_waiting_at_reports_the_class_the_next_hand_over_will_rank_by(self) -> None:
        clock = FakeClock()
        sem = _gate(clock=clock)
        admitted: list[str] = []
        await sem.acquire()
        offer = await _queue(sem, admitted, "offer", SlotPriority.OFFER)

        assert sem.waiting_at(SlotPriority.OFFER) == 1
        assert sem.waiting_at(SlotPriority.DEFAULT) == 0
        assert sem.waiting_at(SlotPriority.OFFER) + sem.waiting_at(SlotPriority.DEFAULT) == sem.waiting

        clock.advance(WINDOW_S + 1.0)

        assert sem.waiting_at(SlotPriority.OFFER) == 0
        assert sem.waiting_at(SlotPriority.DEFAULT) == 1
        assert sem.waiting_at(SlotPriority.OFFER) + sem.waiting_at(SlotPriority.DEFAULT) == sem.waiting
        await _cancel_all([offer])


class TestDemotion:
    @pytest.mark.asyncio
    async def test_a_demoted_offer_loses_to_an_earlier_default(self) -> None:
        sem = _gate()
        admitted: list[str] = []
        await sem.acquire()
        tasks = [
            await _queue(sem, admitted, "default"),
            await _queue(sem, admitted, "offer", SlotPriority.OFFER, key="job-1"),
        ]

        assert sem.demote(["job-1"]) == 1
        assert sem.waiting_at(SlotPriority.OFFER) == 0

        assert await _hand_over(sem, admitted) == "default"
        assert await _hand_over(sem, admitted) == "offer"
        await asyncio.gather(*tasks)

    @pytest.mark.asyncio
    async def test_demoting_an_unknown_or_admitted_key_is_a_noop(self) -> None:
        sem = _gate()
        admitted: list[str] = []
        await sem.acquire()
        offer = await _queue(sem, admitted, "offer", SlotPriority.OFFER, key="job-1")

        assert sem.demote(["job-unknown"]) == 0
        assert sem.waiting_at(SlotPriority.OFFER) == 1

        await _hand_over(sem, admitted)
        await offer
        assert sem.demote(["job-1"]) == 0


class TestBackground:
    """Non-player invention work waits at ``BACKGROUND``, which never ages into rank 0 (#860)."""

    @pytest.mark.asyncio
    async def test_a_live_offer_beats_a_background_waiter_that_has_waited_past_the_window(self) -> None:
        clock = FakeClock()
        sem = _gate(clock=clock)
        admitted: list[str] = []
        await sem.acquire()
        tasks = [await _queue(sem, admitted, "background", SlotPriority.BACKGROUND)]
        clock.advance(WINDOW_S + 1.0)
        tasks.append(await _queue(sem, admitted, "offer", SlotPriority.OFFER))

        assert await _hand_over(sem, admitted) == "offer"
        assert await _hand_over(sem, admitted) == "background"
        await asyncio.gather(*tasks)

    @pytest.mark.asyncio
    async def test_a_default_waiter_in_the_same_position_wins_instead(self) -> None:
        """The control: the same arrangement with a native default waiter is the aging rule at work."""
        clock = FakeClock()
        sem = _gate(clock=clock)
        admitted: list[str] = []
        await sem.acquire()
        tasks = [await _queue(sem, admitted, "default")]
        clock.advance(WINDOW_S + 1.0)
        tasks.append(await _queue(sem, admitted, "offer", SlotPriority.OFFER))

        assert await _hand_over(sem, admitted) == "default"
        assert await _hand_over(sem, admitted) == "offer"
        await asyncio.gather(*tasks)

    @pytest.mark.asyncio
    async def test_waiting_at_still_sums_to_waiting_with_background_waiters(self) -> None:
        clock = FakeClock()
        sem = _gate(clock=clock)
        admitted: list[str] = []
        await sem.acquire()
        tasks = [
            await _queue(sem, admitted, "background", SlotPriority.BACKGROUND),
            await _queue(sem, admitted, "offer", SlotPriority.OFFER),
            await _queue(sem, admitted, "default"),
        ]

        assert sem.waiting_at(SlotPriority.OFFER) == 1
        assert sem.waiting_at(SlotPriority.OFFER) + sem.waiting_at(SlotPriority.DEFAULT) == sem.waiting

        clock.advance(WINDOW_S + 1.0)

        assert sem.waiting_at(SlotPriority.OFFER) == 0
        assert sem.waiting_at(SlotPriority.OFFER) + sem.waiting_at(SlotPriority.DEFAULT) == sem.waiting == 3
        await _cancel_all(tasks)

    @pytest.mark.asyncio
    async def test_background_and_a_fresh_default_tie_by_arrival_order(self) -> None:
        sem = _gate()
        admitted: list[str] = []
        await sem.acquire()
        tasks = [
            await _queue(sem, admitted, "background-1", SlotPriority.BACKGROUND),
            await _queue(sem, admitted, "default"),
            await _queue(sem, admitted, "background-2", SlotPriority.BACKGROUND),
        ]

        for _ in tasks:
            await _hand_over(sem, admitted)

        assert admitted == ["background-1", "default", "background-2"]
