"""The shared model-call gate's ordering, by itself, with no database (#656).

``PrioritySemaphore`` reorders who gets the next free slot and, since #916,
holds ``reserved_for_offers`` slots back for live offer candidates: it never
adds a slot and never takes one back. So what is pinned here is the hand-over
-- which waiter a ``release()`` admits, and when -- the reserve's bookkeeping,
and the cancel paths that must not leak or over-admit a slot. The aging window
runs on ``FakeClock``, so no test sleeps for it or races a loaded runner on it.
Every test outside ``TestReservedForOffers`` and ``TestReleaseAccounting``
runs with the reserve the autouse ``offer_slot_reserve_off`` pin sets, 0.
"""

from __future__ import annotations

import asyncio
from collections.abc import Hashable
from unittest.mock import MagicMock

import pytest

from isekai_oracle.core.config import Settings, settings
from isekai_oracle.invention import service as invention_service
from isekai_oracle.invention.model_slots import PrioritySemaphore, SlotGrant, SlotPriority, effective_reserve
from isekai_oracle.tests.helpers.invention import FakeClock, _wait_until

WINDOW_S = 10.0


def _gate(slots: int = 1, clock: FakeClock | None = None, reserved_for_offers: int | None = None) -> PrioritySemaphore:
    return PrioritySemaphore(
        slots,
        offer_window_s=WINDOW_S,
        clock=clock if clock is not None else FakeClock(),
        reserved_for_offers=reserved_for_offers,
    )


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
        grant = await sem.acquire(priority, key=key)
        _remember(sem, grant)
        admitted.append(label)
        release_requested = asyncio.Event()
        released = asyncio.Event()
        _RELEASE_REQUESTS[grant] = (release_requested, released)
        try:
            await release_requested.wait()
        finally:
            _RELEASE_REQUESTS.pop(grant, None)
            sem.release(grant)
            released.set()

    task = asyncio.create_task(wait_for_slot())
    await _wait_until(lambda: sem.waiting == expected)
    return task


async def _hand_over(sem: PrioritySemaphore, admitted: list[str]) -> str:
    """Free one slot and return the label of the waiter it admitted."""
    before = len(admitted)
    released = _release(sem)
    if released is not None:
        await released.wait()
    await _wait_until(lambda: len(admitted) == before + 1)
    return admitted[-1]


async def _yield_a_few() -> None:
    for _ in range(5):
        await asyncio.sleep(0)


async def _cancel_all(tasks: list[asyncio.Task[None]]) -> None:
    for task in tasks:
        task.cancel()
    await asyncio.gather(*tasks, return_exceptions=True)


_GRANTS: dict[PrioritySemaphore, list[SlotGrant]] = {}


def _remember(sem: PrioritySemaphore, grant: SlotGrant) -> None:
    _GRANTS.setdefault(sem, []).append(grant)


_RELEASE_REQUESTS: dict[SlotGrant, tuple[asyncio.Event, asyncio.Event]] = {}


def _release(sem: PrioritySemaphore, *, live: bool | None = None) -> asyncio.Event | None:
    grants = _GRANTS[sem]
    grant = grants.pop(next(index for index, grant in enumerate(grants) if live is None or grant.is_live is live))
    if grant._owner_task is asyncio.current_task():
        sem.release(grant)
        return None
    request, released = _RELEASE_REQUESTS[grant]
    request.set()
    return released


class TestCapacity:
    @pytest.mark.asyncio
    async def test_a_third_acquire_blocks_until_a_release(self) -> None:
        sem = _gate(slots=2)
        admitted: list[str] = []
        await _take(sem)
        await _take(sem)

        third = await _queue(sem, admitted, "third")
        await _yield_a_few()
        assert admitted == []

        assert await _hand_over(sem, admitted) == "third"
        _release(sem)
        _release(sem)
        await third

    @pytest.mark.asyncio
    async def test_a_released_slot_can_be_taken_again(self) -> None:
        sem = _gate(slots=1)
        grant = await sem.acquire()
        sem.release(grant)

        sem.release(await sem.acquire())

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
        await _take(sem)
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
        await _take(sem)
        tasks = [await _queue(sem, admitted, f"default-{index}") for index in range(3)]

        for _ in tasks:
            await _hand_over(sem, admitted)

        assert admitted == ["default-0", "default-1", "default-2"]
        await _cancel_all(tasks)

    @pytest.mark.asyncio
    async def test_a_held_slot_is_never_taken_back(self) -> None:
        """Non-preemption: an offer waits for a release, however many defaults hold the slots."""
        sem = _gate()
        admitted: list[str] = []
        await _take(sem)
        offer = await _queue(sem, admitted, "offer", SlotPriority.OFFER)

        await _yield_a_few()

        assert admitted == []
        assert sem.waiting == 1
        await _hand_over(sem, admitted)
        _release(sem)
        await offer


class TestCancellation:
    @pytest.mark.asyncio
    async def test_a_cancelled_waiter_leaks_no_slot_and_stops_counting_at_once(self) -> None:
        sem = _gate()
        admitted: list[str] = []
        await _take(sem)
        waiter = await _queue(sem, admitted, "cancelled")

        waiter.cancel()
        assert sem.waiting == 0

        await asyncio.gather(waiter, return_exceptions=True)
        _release(sem)
        await asyncio.wait_for(sem.acquire(), timeout=1.0)

    @pytest.mark.asyncio
    async def test_a_waiter_cancelled_while_blocked_does_not_over_admit(self) -> None:
        """A cancelled future is ``done()`` too; releasing a slot for it would admit two."""
        sem = _gate()
        admitted: list[str] = []
        await _take(sem)
        waiter = await _queue(sem, admitted, "cancelled")

        waiter.cancel()
        with pytest.raises(asyncio.CancelledError):
            await waiter
        _release(sem)

        await asyncio.wait_for(sem.acquire(), timeout=1.0)
        second = await _queue(sem, admitted, "second")
        await _yield_a_few()
        assert admitted == []
        await _cancel_all([second])

    @pytest.mark.asyncio
    async def test_a_waiter_cancelled_after_hand_over_returns_its_slot(self) -> None:
        sem = _gate()
        admitted: list[str] = []
        await _take(sem)
        waiter = await _queue(sem, admitted, "handed-over")

        _release(sem)
        waiter.cancel()
        with pytest.raises(asyncio.CancelledError):
            await waiter

        assert admitted == []
        await asyncio.wait_for(sem.acquire(), timeout=1.0)

    @pytest.mark.asyncio
    async def test_hand_over_pops_the_waiter_before_it_resumes(self) -> None:
        sem = _gate()
        admitted: list[str] = []
        await _take(sem)
        waiter = await _queue(sem, admitted, "next")

        _release(sem)

        assert sem.waiting == 0
        assert admitted == []
        await _wait_until(lambda: admitted == ["next"])
        _release(sem)
        await waiter
        assert admitted == ["next"]


class TestContextManagers:
    @pytest.mark.asyncio
    async def test_slot_releases_a_default_slot_on_exception(self) -> None:
        sem = _gate()
        message = "inside the slot"
        with pytest.raises(RuntimeError, match=message):
            async with sem.slot():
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
        await _take(sem)
        tasks = [await _queue(sem, admitted, "default"), await _queue(sem, admitted, "offer", SlotPriority.OFFER)]
        clock.advance(5.0)
        assert await _hand_over(sem, admitted) == "offer"
        await _cancel_all(tasks)

        clock = FakeClock()
        sem = _gate(clock=clock)
        admitted = []
        await _take(sem)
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
        await _take(sem)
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
        await _take(sem)
        tasks = [await _queue(sem, admitted, "aged-default")]
        clock.advance(WINDOW_S + 1.0)
        tasks.append(await _queue(sem, admitted, "offer", SlotPriority.OFFER))
        tasks.append(await _queue(sem, admitted, "fresh-default"))

        assert await _hand_over(sem, admitted) == "aged-default"
        assert await _hand_over(sem, admitted) == "offer"
        assert await _hand_over(sem, admitted) == "fresh-default"
        await _cancel_all(tasks)

    @pytest.mark.asyncio
    async def test_an_expired_offer_no_longer_outranks_a_live_one(self) -> None:
        clock = FakeClock()
        sem = _gate(clock=clock)
        admitted: list[str] = []
        await _take(sem)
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
        await _take(sem)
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
        await _take(sem)
        tasks = [
            await _queue(sem, admitted, "default"),
            await _queue(sem, admitted, "offer", SlotPriority.OFFER, key="job-1"),
        ]

        assert sem.demote(["job-1"]) == 1
        assert sem.waiting_at(SlotPriority.OFFER) == 0

        assert await _hand_over(sem, admitted) == "default"
        assert await _hand_over(sem, admitted) == "offer"
        await _cancel_all(tasks)

    @pytest.mark.asyncio
    async def test_demoting_an_unknown_or_admitted_key_is_a_noop(self) -> None:
        sem = _gate()
        admitted: list[str] = []
        await _take(sem)
        offer = await _queue(sem, admitted, "offer", SlotPriority.OFFER, key="job-1")

        assert sem.demote(["job-unknown"]) == 0
        assert sem.waiting_at(SlotPriority.OFFER) == 1

        await _hand_over(sem, admitted)
        _release(sem)
        await offer
        assert sem.demote(["job-1"]) == 0


class TestBackground:
    """Non-player invention work waits at ``BACKGROUND``, which never ages into rank 0 (#860)."""

    @pytest.mark.asyncio
    async def test_a_live_offer_beats_a_background_waiter_that_has_waited_past_the_window(self) -> None:
        clock = FakeClock()
        sem = _gate(clock=clock)
        admitted: list[str] = []
        await _take(sem)
        tasks = [await _queue(sem, admitted, "background", SlotPriority.BACKGROUND)]
        clock.advance(WINDOW_S + 1.0)
        tasks.append(await _queue(sem, admitted, "offer", SlotPriority.OFFER))

        assert await _hand_over(sem, admitted) == "offer"
        assert await _hand_over(sem, admitted) == "background"
        await _cancel_all(tasks)

    @pytest.mark.asyncio
    async def test_a_default_waiter_in_the_same_position_wins_instead(self) -> None:
        """The control: the same arrangement with a native default waiter is the aging rule at work."""
        clock = FakeClock()
        sem = _gate(clock=clock)
        admitted: list[str] = []
        await _take(sem)
        tasks = [await _queue(sem, admitted, "default")]
        clock.advance(WINDOW_S + 1.0)
        tasks.append(await _queue(sem, admitted, "offer", SlotPriority.OFFER))

        assert await _hand_over(sem, admitted) == "default"
        assert await _hand_over(sem, admitted) == "offer"
        await _cancel_all(tasks)

    @pytest.mark.asyncio
    async def test_waiting_at_still_sums_to_waiting_with_background_waiters(self) -> None:
        clock = FakeClock()
        sem = _gate(clock=clock)
        admitted: list[str] = []
        await _take(sem)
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
        await _take(sem)
        tasks = [
            await _queue(sem, admitted, "background-1", SlotPriority.BACKGROUND),
            await _queue(sem, admitted, "default"),
            await _queue(sem, admitted, "background-2", SlotPriority.BACKGROUND),
        ]

        for _ in tasks:
            await _hand_over(sem, admitted)

        assert admitted == ["background-1", "default", "background-2"]


async def _take(sem: PrioritySemaphore, priority: SlotPriority = SlotPriority.DEFAULT) -> SlotGrant:
    """Acquire a slot that must be granted at once and remember its grant token."""
    grant = await sem.acquire(priority)
    _remember(sem, grant)
    return grant


class TestReservedForOffers:
    """One slot held back for live offer candidates: non-offer work holds at most ``slots - reserved`` (#916)."""

    @pytest.mark.asyncio
    async def test_a_second_default_stays_blocked_while_a_slot_is_free(self) -> None:
        sem = _gate(slots=2, reserved_for_offers=1)
        admitted: list[str] = []
        assert not (await _take(sem)).is_live

        second = await _queue(sem, admitted, "default-2")
        await _yield_a_few()

        assert admitted == []
        assert sem.restricted_held == 1
        assert sem.waiting == 1
        await _cancel_all([second])

    @pytest.mark.asyncio
    async def test_a_later_offer_takes_the_reserved_slot_at_once_with_no_release(self) -> None:
        sem = _gate(slots=2, reserved_for_offers=1)
        admitted: list[str] = []
        assert not (await _take(sem)).is_live
        blocked = await _queue(sem, admitted, "default-2")

        assert (await _take(sem, SlotPriority.OFFER)).is_live

        await _yield_a_few()
        assert admitted == []
        assert sem.waiting == 1
        assert sem.restricted_held == 1
        await _cancel_all([blocked])

    @pytest.mark.asyncio
    async def test_background_is_restricted_the_same_way(self) -> None:
        sem = _gate(slots=2, reserved_for_offers=1)
        admitted: list[str] = []
        assert not (await _take(sem, SlotPriority.BACKGROUND)).is_live
        blocked = await _queue(sem, admitted, "background-2", SlotPriority.BACKGROUND)
        await _yield_a_few()

        assert admitted == []
        assert (await _take(sem, SlotPriority.OFFER)).is_live
        await _cancel_all([blocked])

    @pytest.mark.asyncio
    async def test_an_aged_default_outranks_a_live_offer_only_for_a_restricted_slot(self) -> None:
        """#656's aging still holds for the unreserved slot, but an aged default never takes the reserved one."""
        clock = FakeClock()
        sem = _gate(slots=2, clock=clock, reserved_for_offers=1)
        admitted: list[str] = []
        assert not (await _take(sem)).is_live
        assert (await _take(sem, SlotPriority.OFFER)).is_live
        tasks = [await _queue(sem, admitted, "aged-default")]
        clock.advance(WINDOW_S + 1.0)
        tasks.append(await _queue(sem, admitted, "offer-1", SlotPriority.OFFER))

        _release(sem, live=True)
        await _wait_until(lambda: len(admitted) == 1)
        assert admitted == ["offer-1"]

        tasks.append(await _queue(sem, admitted, "offer-2", SlotPriority.OFFER))
        assert await _hand_over(sem, admitted) == "aged-default"
        assert sem.restricted_held == 1
        assert sem.waiting == 1
        await _cancel_all(tasks)

    @pytest.mark.asyncio
    async def test_a_demoted_offer_is_restricted(self) -> None:
        sem = _gate(slots=2, reserved_for_offers=1)
        admitted: list[str] = []
        assert not (await _take(sem)).is_live
        assert (await _take(sem, SlotPriority.OFFER)).is_live
        demoted = await _queue(sem, admitted, "demoted", SlotPriority.OFFER, key="job-1")
        assert sem.demote(["job-1"]) == 1

        _release(sem, live=True)
        await _yield_a_few()

        assert admitted == []
        assert sem.waiting == 1
        await _cancel_all([demoted])

    @pytest.mark.asyncio
    async def test_a_window_lapsed_offer_is_restricted(self) -> None:
        clock = FakeClock()
        sem = _gate(slots=2, clock=clock, reserved_for_offers=1)
        admitted: list[str] = []
        assert not (await _take(sem)).is_live
        assert (await _take(sem, SlotPriority.OFFER)).is_live
        lapsed = await _queue(sem, admitted, "lapsed", SlotPriority.OFFER)
        clock.advance(WINDOW_S + 1.0)

        _release(sem, live=True)
        await _yield_a_few()

        assert admitted == []
        assert sem.waiting == 1
        await _cancel_all([lapsed])

    @pytest.mark.asyncio
    async def test_releasing_by_class_books_the_restricted_count(self) -> None:
        sem = _gate(slots=2, reserved_for_offers=1)
        assert not (await _take(sem)).is_live
        assert (await _take(sem, SlotPriority.OFFER)).is_live

        _release(sem, live=True)
        assert sem.restricted_held == 1
        assert (await _take(sem, SlotPriority.OFFER)).is_live

        _release(sem)
        assert sem.restricted_held == 0

    @pytest.mark.asyncio
    async def test_slot_releases_a_live_offer_in_its_own_class(self) -> None:
        sem = _gate(slots=2, reserved_for_offers=1)
        assert not (await _take(sem)).is_live

        async with sem.slot(SlotPriority.OFFER, key="job"):
            assert sem.restricted_held == 1

        assert sem.restricted_held == 1
        assert (await _take(sem, SlotPriority.OFFER)).is_live

    @pytest.mark.asyncio
    async def test_a_cancelled_granted_live_offer_returns_its_slot_in_its_own_class(self) -> None:
        sem = _gate(slots=2, reserved_for_offers=1)
        admitted: list[str] = []
        assert not (await _take(sem)).is_live
        assert (await _take(sem, SlotPriority.OFFER)).is_live
        late = await _queue(sem, admitted, "late-offer", SlotPriority.OFFER)

        _release(sem, live=True)
        late.cancel()
        with pytest.raises(asyncio.CancelledError):
            await late

        assert admitted == []
        assert sem.restricted_held == 1
        blocked = await _queue(sem, admitted, "default-2")
        await _yield_a_few()
        assert admitted == []
        assert (await _take(sem, SlotPriority.OFFER)).is_live
        await _cancel_all([blocked])

    @pytest.mark.asyncio
    async def test_one_release_admits_only_as_many_restricted_waiters_as_there_is_room(self) -> None:
        """``_dispatch`` recomputes the room each iteration: a grant can use the last of it."""
        sem = _gate(slots=3, reserved_for_offers=1)
        admitted: list[str] = []
        assert not (await _take(sem)).is_live
        assert not (await _take(sem)).is_live
        tasks = [await _queue(sem, admitted, "default-3"), await _queue(sem, admitted, "default-4")]

        assert await _hand_over(sem, admitted) == "default-3"
        await _yield_a_few()

        assert admitted == ["default-3"]
        assert sem.restricted_held == 2
        assert sem.waiting == 1
        assert (await _take(sem, SlotPriority.OFFER)).is_live
        await _cancel_all(tasks)

    def test_the_reserve_clamps_to_one_less_than_the_slots(self, monkeypatch: pytest.MonkeyPatch) -> None:
        monkeypatch.setattr(settings, "oracle_offer_reserved_slots", 1)

        assert PrioritySemaphore(1).reserved_for_offers == 0
        assert PrioritySemaphore(2, reserved_for_offers=5).reserved_for_offers == 1

    @pytest.mark.asyncio
    async def test_a_single_slot_gate_with_the_default_reserve_still_admits_default_work(
        self, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        monkeypatch.setattr(settings, "oracle_offer_reserved_slots", 1)
        sem = PrioritySemaphore(1)

        assert not (await _take(sem)).is_live
        _release(sem)
        assert not (await _take(sem)).is_live

    @pytest.mark.asyncio
    async def test_a_zero_reserve_is_the_old_reorder_only_gate(self) -> None:
        sem = _gate(slots=2, reserved_for_offers=0)

        assert not (await _take(sem)).is_live
        assert not (await _take(sem)).is_live
        assert sem.restricted_held == 2
        assert sem.blocked_by_reserve(SlotPriority.DEFAULT) is False

    def test_the_default_reserve_is_the_setting_and_an_explicit_value_wins(
        self, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        monkeypatch.setattr(settings, "oracle_offer_reserved_slots", 1)
        assert PrioritySemaphore(2).reserved_for_offers == 1
        assert PrioritySemaphore(2, reserved_for_offers=0).reserved_for_offers == 0

        monkeypatch.setattr(settings, "oracle_offer_reserved_slots", 0)
        assert PrioritySemaphore(2).reserved_for_offers == 0
        assert PrioritySemaphore(2, reserved_for_offers=1).reserved_for_offers == 1

    @pytest.mark.asyncio
    async def test_the_shared_gate_resolves_its_reserve_once_per_build(self, monkeypatch: pytest.MonkeyPatch) -> None:
        monkeypatch.setattr(invention_service, "_MODEL_CALL_SEMAPHORES", {})
        monkeypatch.setattr(settings, "oracle_offer_reserved_slots", 1)

        gate = invention_service.model_call_semaphore()
        assert gate.reserved_for_offers == 1

        monkeypatch.setattr(settings, "oracle_offer_reserved_slots", 0)
        assert invention_service.model_call_semaphore() is gate
        assert gate.reserved_for_offers == 1

    @pytest.mark.asyncio
    async def test_blocked_by_reserve_is_true_once_the_restricted_cap_is_full(self) -> None:
        sem = _gate(slots=2, reserved_for_offers=1)
        for priority in SlotPriority:
            assert sem.blocked_by_reserve(priority) is False

        assert not (await _take(sem)).is_live
        assert sem.blocked_by_reserve(SlotPriority.OFFER) is False
        assert sem.blocked_by_reserve(SlotPriority.DEFAULT) is True
        assert sem.blocked_by_reserve(SlotPriority.BACKGROUND) is True

        # The cap is full and now no slot is free either: still the reserve that defers a non-offer ask.
        assert (await _take(sem, SlotPriority.OFFER)).is_live
        assert sem.blocked_by_reserve(SlotPriority.OFFER) is False
        assert sem.blocked_by_reserve(SlotPriority.DEFAULT) is True
        assert sem.blocked_by_reserve(SlotPriority.BACKGROUND) is True

    @pytest.mark.asyncio
    async def test_blocked_by_reserve_is_always_false_with_no_reserve(self) -> None:
        sem = _gate(slots=2, reserved_for_offers=0)
        assert not (await _take(sem)).is_live
        assert not (await _take(sem)).is_live

        for priority in SlotPriority:
            assert sem.blocked_by_reserve(priority) is False


class TestEffectiveReserve:
    """The one clamp the gate and the startup line both use, so the logged reserve is the enforced one."""

    @pytest.mark.parametrize(
        ("requested", "slots", "expected"),
        [(1, 2, 1), (5, 2, 1), (0, 2, 0), (-3, 2, 0), (1, 1, 0)],
    )
    def test_the_reserve_is_clamped_to_zero_through_one_less_than_the_slots(
        self, requested: int, slots: int, expected: int
    ) -> None:
        assert effective_reserve(requested, slots) == expected

    def test_a_mock_settings_value_is_coerced_rather_than_raising(self) -> None:
        """A lifespan test patches ``settings`` with a ``MagicMock``; ``int()`` of one is 1."""
        assert effective_reserve(MagicMock(), 2) == 1


class TestReleaseAccounting:
    """A grant frees exactly the slot it was taken for, once (#916)."""

    @pytest.mark.asyncio
    async def test_a_live_grant_and_a_restricted_grant_each_return_the_count_they_took(self) -> None:
        sem = _gate(slots=2, reserved_for_offers=1)
        restricted = await _take(sem)
        live = await _take(sem, SlotPriority.OFFER)
        assert (restricted.is_live, live.is_live) == (False, True)
        assert sem.restricted_held == 1

        sem.release(live)
        assert sem.restricted_held == 1, "returning a live-offer grant must not touch the restricted count"
        live_again = await _take(sem, SlotPriority.OFFER)
        assert live_again.is_live

        sem.release(restricted)
        assert sem.restricted_held == 0, "returning a restricted grant lowers the count with a live grant outstanding"
        sem.release(live_again)
        assert sem.restricted_held == 0

    @pytest.mark.asyncio
    async def test_releasing_the_same_grant_twice_raises_and_changes_nothing(self) -> None:
        sem = _gate(slots=2, reserved_for_offers=1)
        grant = await _take(sem)
        await _take(sem, SlotPriority.OFFER)
        _release(sem)

        with pytest.raises(ValueError, match="already released"):
            sem.release(grant)

        assert sem.restricted_held == 0
        # The refused second release must not have freed a slot: one is free, so a second offer
        # fits and a third has to wait, then goes in when ``held_by_another`` returns its own.
        await _take(sem, SlotPriority.OFFER)
        blocked = await _queue(sem, [], "offer-3", SlotPriority.OFFER)
        await _yield_a_few()
        assert sem.waiting == 1
        _release(sem)
        await _yield_a_few()
        _release(sem, live=True)
        _release(sem, live=True)
        await blocked

    @pytest.mark.asyncio
    async def test_a_grant_from_another_semaphore_is_refused(self) -> None:
        sem = _gate(slots=1)
        other = _gate(slots=1)
        foreign = await _take(other)

        with pytest.raises(ValueError, match="another semaphore"):
            sem.release(foreign)

        assert other.restricted_held == 1, "a refused release must leave the grant's own semaphore untouched"
        other.release(foreign)

    @pytest.mark.asyncio
    async def test_a_task_that_releases_its_own_grant_never_frees_another_tasks_slot(self) -> None:
        """Task A holds a slot; task B takes and returns one. Only B's slot comes back."""
        sem = _gate(slots=2, reserved_for_offers=0)
        a_holds = asyncio.Event()
        b_done = asyncio.Event()
        a_release = asyncio.Event()
        a_grants: list[SlotGrant] = []

        async def task_a() -> None:
            a_grants.append(await sem.acquire())
            a_holds.set()
            await a_release.wait()
            sem.release(a_grants[0])

        async def task_b() -> None:
            await a_holds.wait()
            grant = await sem.acquire()
            sem.release(grant)
            with pytest.raises(ValueError, match="already released"):
                sem.release(grant)
            b_done.set()

        a_task = asyncio.create_task(task_a())
        b_task = asyncio.create_task(task_b())
        await b_done.wait()
        await b_task

        assert sem.restricted_held == 1, "A still holds its slot after B returned its own"
        await _take(sem)
        third = await _queue(sem, [], "third")
        await _yield_a_few()
        assert sem.waiting == 1, "with A and the second holder in, the cap is full"

        a_release.set()
        await a_task
        _release(sem)
        _release(sem)
        await third
        await _cancel_all([third])

    @pytest.mark.asyncio
    async def test_a_task_cannot_release_another_tasks_grant(self) -> None:
        sem = _gate(slots=1, reserved_for_offers=0)
        grant: list[SlotGrant] = []
        acquired = asyncio.Event()
        release = asyncio.Event()

        async def task_a() -> None:
            grant.append(await sem.acquire())
            acquired.set()
            await release.wait()
            sem.release(grant[0])

        async def task_b() -> None:
            await acquired.wait()
            with pytest.raises(ValueError, match="another task"):
                sem.release(grant[0])

        task_a_handle = asyncio.create_task(task_a())
        await acquired.wait()
        await asyncio.create_task(task_b())
        assert sem.restricted_held == 1

        release.set()
        await task_a_handle
