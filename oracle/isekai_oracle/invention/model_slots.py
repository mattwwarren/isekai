"""The shared model-call slots, handed out by priority rather than by arrival (#656).

Every model call in the oracle -- invention, offers, mining, persona lines,
floor names, the account, rotation moves, backfill, taunts, conversation --
takes one of ``invention.service.MAX_INVENTION_JOBS_IN_FLIGHT`` slots before it
reaches the model. A plain ``asyncio.Semaphore`` admits its waiters first in,
first out, so a level-up offer the player is watching queued behind whatever
background work arrived first. This gate only changes *who gets the next free
slot*: it never adds a slot and never takes one back.
"""

from __future__ import annotations

import asyncio
import contextlib
import itertools
import time
from collections.abc import AsyncIterator, Callable, Hashable, Iterable
from dataclasses import dataclass
from enum import IntEnum
from types import TracebackType

from isekai_oracle.core.config import settings


class SlotPriority(IntEnum):
    """Which class a waiter asks to be admitted in.

    ``OFFER`` is a player's level-up offer candidate. ``DEFAULT`` is every other
    model call (mining, persona, account, a player's own invention, ...), which
    ages: past the window it outranks live offers. ``BACKGROUND`` is non-player
    invention work (#860), which never ages, so a live offer always beats it
    however long it has waited.
    """

    OFFER = 0
    DEFAULT = 1
    BACKGROUND = 2


_RANK_AGED_DEFAULT = 0
_RANK_LIVE_OFFER = 1
_RANK_DEFAULT = 2


@dataclass(eq=False)
class _Waiter:
    future: asyncio.Future[None]
    key: Hashable | None
    enqueued: float
    seq: int
    offer: bool
    """A live offer: asked for ``OFFER`` and not demoted. Cleared by ``demote``."""
    aging: bool
    """A native ``DEFAULT`` waiter, which outranks live offers once it has waited the window.

    ``BACKGROUND`` and ``OFFER`` waiters never age (#860).
    """


class PrioritySemaphore:
    """A counting semaphore whose next free slot goes to the best-ranked waiter.

    Reorder only. There is no reserved slot for offers and no preemption: a
    held slot is released only by its holder. An offer candidate waits for the
    calls already in flight to free a slot, and, while default waiters that have
    waited at least the window are queued, behind those too, because an aged
    default waiter outranks a live offer. A call is not preempted and holds its
    slot across ``complete_with_provenance``'s retries, so one call can outlast
    the offer window (``ORACLE_OFFER_DEADLINE_S``, default 55 s). The
    offer-first guarantee holds only against default waiters younger than the
    window, and against ``BACKGROUND`` waiters (non-player invention work,
    #860) of any age: those never age into rank 0.

    The window is how long an offer waiter outranks default work, and how long
    default work waits before it outranks fresh offers. It is the same setting
    as the offer collection deadline, on purpose: an offer stops being worth
    priority exactly when collection stops waiting for it. One number, two
    clock anchors. The window is measured from the moment a waiter enqueues
    here, inside ``_work`` after the row claim and prompt build; the deadline is
    measured from the start of ``offer_service._collect``. They are not the
    same instant, and the skew is a job's pre-slot prep time. It is absorbed:
    when the deadline lapses, collection retires or demotes every unfinished
    candidate itself, so the window lapsing a little later changes nothing for
    an offer that was already answered.

    A waiter's rank is read when a slot frees, from a monotonic clock stamped
    at enqueue, against ``offer_window_s`` as it stands at that moment. Lowest
    rank wins; ties go to the earlier arrival:

    - 0, aged: a native ``DEFAULT`` waiter that has waited at least the window.
      Without this, a stream of fresh offers could hold mining, persona or
      account work indefinitely, because the game re-arms an offer on every XP
      gain after an ``exhausted`` answer.
    - 1, live offer: an ``OFFER`` waiter that has waited less than the window
      and has not been demoted.
    - 2, default: a fresh ``DEFAULT`` waiter, every ``BACKGROUND`` waiter
      whatever its age, and an ``OFFER`` waiter that has waited the window or
      was demoted. A demoted offer keeps its arrival order, and a
      ``BACKGROUND`` waiter ties with a fresh ``DEFAULT`` one by arrival.

    ``demote(keys)`` drops matching offer waiters to rank 2 at once, for an
    offer that was answered or retired: its candidates no longer have anyone
    waiting on them. A candidate re-run by a redrive enqueues a fresh waiter in
    its own task, so a stale offer candidate is offer rank for one more window
    and then lapses to default; ``_work`` re-checks its row inside the slot, so
    one that was retired meanwhile skips its call.

    ``offer_window_s`` is a public, mutable instance attribute read at every
    hand-over, never captured at construction, so a test can shrink it. Only
    its default is resolved at construction, once, from
    ``settings.oracle_offer_deadline_s``; an explicit ``offer_window_s`` wins.

    Waiters sit in a plain list scanned with ``min`` at each hand-over rather
    than in a heap: a waiter's rank changes with time, so a heap's order would
    go stale. The list holds at most a few dozen entries.

    Not a subclass of ``asyncio.Semaphore``, whose waiter queue is private.
    """

    def __init__(
        self,
        slots: int,
        *,
        offer_window_s: float | None = None,
        clock: Callable[[], float] = time.monotonic,
    ) -> None:
        if slots < 1:
            msg = f"a semaphore needs at least one slot, not {slots}"
            raise ValueError(msg)
        self.offer_window_s: float = settings.oracle_offer_deadline_s if offer_window_s is None else offer_window_s
        self._free = slots
        # D-WALL: a waiter's age bounds a wait on a downstream round trip (the
        # model call holding the slot), so it is measured on the wall clock.
        self._clock = clock
        self._waiters: list[_Waiter] = []
        self._seq = itertools.count()

    @property
    def waiting(self) -> int:
        """Waiters still blocked. A cancelled one stops counting the moment it is cancelled."""
        return sum(1 for waiter in self._waiters if not waiter.future.done())

    def waiting_at(self, priority: SlotPriority) -> int:
        """Blocked waiters by the class the next hand-over would rank them in, not the one they asked for.

        ``OFFER`` counts live offers (rank 1); ``DEFAULT`` counts every other
        blocked waiter, ``BACKGROUND`` ones included, so the two always sum to
        ``waiting``; asking for ``BACKGROUND`` counts the same as ``DEFAULT``.
        An offer that has waited the window is reported as ``DEFAULT`` before any hand-over
        notices, because that is how it will be ranked.
        """
        now = self._clock()
        live = [waiter for waiter in self._waiters if not waiter.future.done()]
        offers = sum(1 for waiter in live if self._rank(waiter, now) == _RANK_LIVE_OFFER)
        return offers if priority is SlotPriority.OFFER else len(live) - offers

    async def acquire(self, priority: SlotPriority = SlotPriority.DEFAULT, *, key: Hashable | None = None) -> None:
        """Take a slot, waiting for a release if none is free or someone is already queued."""
        if self._free > 0 and not self._has_blocked_waiter():
            self._free -= 1
            return
        future: asyncio.Future[None] = asyncio.get_running_loop().create_future()
        waiter = _Waiter(
            future=future,
            key=key,
            enqueued=self._clock(),
            seq=next(self._seq),
            offer=priority is SlotPriority.OFFER,
            aging=priority is SlotPriority.DEFAULT,
        )
        self._waiters.append(waiter)
        try:
            await future
        except asyncio.CancelledError:
            # A cancelled future is ``done()`` too. Only a future ``release``
            # actually resolved holds a slot (and was already popped), so only
            # that one gives it back; returning one for a cancelled future would
            # admit a waiter the capacity does not have room for.
            if future.done() and not future.cancelled():
                self.release()
            elif waiter in self._waiters:
                self._waiters.remove(waiter)
            raise

    def release(self) -> None:
        """Give a slot back, handing it straight to the best-ranked blocked waiter if there is one."""
        self._free += 1
        self._waiters = [waiter for waiter in self._waiters if not waiter.future.done()]
        while self._free > 0 and self._waiters:
            now = self._clock()
            chosen = min(self._waiters, key=lambda waiter: (self._rank(waiter, now), waiter.seq))
            self._waiters.remove(chosen)
            self._free -= 1
            chosen.future.set_result(None)

    def demote(self, keys: Iterable[Hashable]) -> int:
        """Drop the offer rank of every blocked waiter whose key is in ``keys``. Returns how many changed.

        An unknown key, or one whose waiter was already admitted, is a no-op.
        """
        wanted = set(keys)
        demoted = 0
        for waiter in self._waiters:
            if waiter.offer and waiter.key is not None and waiter.key in wanted and not waiter.future.done():
                waiter.offer = False
                demoted += 1
        return demoted

    @contextlib.asynccontextmanager
    async def slot(
        self, priority: SlotPriority = SlotPriority.DEFAULT, key: Hashable | None = None
    ) -> AsyncIterator[None]:
        """Hold one slot for the body of an ``async with``, admitted at ``priority``."""
        await self.acquire(priority, key=key)
        try:
            yield
        finally:
            self.release()

    async def __aenter__(self) -> None:
        await self.acquire()

    async def __aexit__(
        self,
        exc_type: type[BaseException] | None,
        exc: BaseException | None,
        traceback: TracebackType | None,
    ) -> None:
        self.release()

    def _has_blocked_waiter(self) -> bool:
        return any(not waiter.future.done() for waiter in self._waiters)

    def _rank(self, waiter: _Waiter, now: float) -> int:
        window = self.offer_window_s
        age = now - waiter.enqueued
        if waiter.aging and age >= window:
            return _RANK_AGED_DEFAULT
        if waiter.offer and age < window:
            return _RANK_LIVE_OFFER
        return _RANK_DEFAULT
