"""The shared model-call slots, handed out by priority rather than by arrival (#656), some held for offers (#916).

Every model call in the oracle -- invention, offers, mining, persona lines,
floor names, the account, rotation moves, backfill, taunts, conversation --
takes one of ``invention.service.MAX_INVENTION_JOBS_IN_FLIGHT`` slots before it
reaches the model. A plain ``asyncio.Semaphore`` admits its waiters first in,
first out, so a level-up offer the player is watching queued behind whatever
background work arrived first. This gate changes *who gets the next free
slot*, and holds ``ORACLE_OFFER_RESERVED_SLOTS`` of them (default 1, clamped to
the slot count minus 1) back for live offer candidates, so a pair of non-offer
calls already inside the model can no longer keep an offer out for a whole
call. It never adds a slot and never takes one back.
"""

from __future__ import annotations

import asyncio
import contextlib
import itertools
import time
from collections.abc import AsyncIterator, Callable, Hashable, Iterable
from contextvars import ContextVar
from dataclasses import dataclass
from enum import IntEnum
from types import TracebackType
from typing import cast

from isekai_oracle.core.config import settings


class SlotPriority(IntEnum):
    """Which class a waiter asks to be admitted in.

    ``OFFER`` is a player's level-up offer candidate. ``DEFAULT`` is every other
    model call (mining, persona, account, a player's own invention, ...), which
    ages: past the window it outranks live offers for an unreserved slot.
    ``BACKGROUND`` is non-player invention work (#860), which never ages, so a
    live offer always beats it however long it has waited.
    """

    OFFER = 0
    DEFAULT = 1
    BACKGROUND = 2


_RANK_AGED_DEFAULT = 0
_RANK_LIVE_OFFER = 1
_RANK_DEFAULT = 2


class SlotGrant:
    """Opaque proof of one slot acquisition, consumed exactly once by ``release``."""

    __slots__ = ("_live", "_owner")

    def __init__(self, owner: PrioritySemaphore, *, live: bool) -> None:
        self._owner = owner
        self._live = live

    @property
    def is_live(self) -> bool:
        """Whether this grant was admitted as a live offer."""
        return self._live


_DEFAULT_SLOT_GRANTS: ContextVar[tuple[SlotGrant, ...]] = ContextVar("default_slot_grants", default=())
_DIRECT_SLOT_GRANTS: ContextVar[tuple[SlotGrant, ...]] = ContextVar("direct_slot_grants", default=())


def effective_reserve(requested: int, slots: int) -> int:
    """The reserve a gate of ``slots`` enforces for a requested ``ORACLE_OFFER_RESERVED_SLOTS``: 0 to ``slots - 1``.

    The one clamp, shared by ``PrioritySemaphore`` and the startup line, so the
    logged reserve cannot drift from the enforced one. At least one slot always
    stays open to non-offer work. ``int()`` makes it total over a ``MagicMock``
    settings object, as a lifespan test patches in (``int(MagicMock())`` is 1).
    """
    return max(0, min(int(requested), slots - 1))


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
    grant: SlotGrant | None = None
    """Set at hand-over to the exact grant the waiter must return."""


class PrioritySemaphore:
    """A counting semaphore whose next free slot goes to the best-ranked eligible waiter.

    Reorder plus one reservation (#916), and no preemption: a held slot is
    released only by its holder. ``reserved_for_offers`` slots (the setting
    ``ORACLE_OFFER_RESERVED_SLOTS``, default 1, clamped by
    ``effective_reserve`` to ``slots - 1``) are held back for live offers.
    Every other waiter is *restricted*: a ``DEFAULT`` waiter (aged or not), a
    ``BACKGROUND`` one, and an ``OFFER`` waiter that was demoted or has waited
    the window. Restricted holders hold at most ``slots - reserved_for_offers``
    slots at once. A free slot beyond that cap goes only to a live offer, and
    idles otherwise: the gate is not work-conserving, on purpose, because with
    no preemption a slot handed to non-offer work cannot be had back for an
    offer until its call ends. With 2 slots and the default reserve, non-offer
    work runs one call at a time even when no offer is pending, and a live
    offer takes the other slot at once.

    The class a slot was granted in, live or restricted, is decided once, at
    hand-over, and ``acquire`` returns its opaque grant token. A holder that
    was granted a live-offer slot must return that token; ``slot()`` does that.
    A holder whose window lapses while it holds keeps its class. A caller must
    never acquire a second restricted
    slot while holding one: with the default reserve on 2 slots that
    deadlocks even though a slot is free. No production caller nests today.

    An offer candidate still waits for another offer's call already in flight
    (offer-versus-offer contention is not this gate's), and a call is not
    preempted and holds its slot across ``complete_with_provenance``'s retries,
    so one call can outlast the offer window (``ORACLE_OFFER_DEADLINE_S``,
    default 55 s). For an unreserved slot an aged default waiter still
    outranks a live offer (#656), so a stream of offers cannot starve default
    work; it never takes a reserved slot. With ``reserved_for_offers=0`` the
    gate is the old reorder-only one exactly.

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
    rank wins among the eligible; ties go to the earlier arrival:

    - 0, aged: a native ``DEFAULT`` waiter that has waited at least the window.
      Without this, a stream of fresh offers could hold mining, persona or
      account work indefinitely, because the game re-arms an offer on every XP
      gain after an ``exhausted`` answer. Restricted.
    - 1, live offer: an ``OFFER`` waiter that has waited less than the window
      and has not been demoted. The only rank eligible for a reserved slot.
    - 2, default: a fresh ``DEFAULT`` waiter, every ``BACKGROUND`` waiter
      whatever its age, and an ``OFFER`` waiter that has waited the window or
      was demoted. A demoted offer keeps its arrival order, and a
      ``BACKGROUND`` waiter ties with a fresh ``DEFAULT`` one by arrival.
      Restricted.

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
    The reserve is resolved the same way, once, from
    ``settings.oracle_offer_reserved_slots``; an explicit
    ``reserved_for_offers`` wins.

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
        reserved_for_offers: int | None = None,
    ) -> None:
        if slots < 1:
            msg = f"a semaphore needs at least one slot, not {slots}"
            raise ValueError(msg)
        self.offer_window_s: float = settings.oracle_offer_deadline_s if offer_window_s is None else offer_window_s
        requested = settings.oracle_offer_reserved_slots if reserved_for_offers is None else reserved_for_offers
        self._slots = slots
        self._reserved = effective_reserve(requested, slots)
        self._free = slots
        self._held_restricted = 0
        self._grants: set[SlotGrant] = set()
        # D-WALL: a waiter's age bounds a wait on a downstream round trip (the
        # model call holding the slot), so it is measured on the wall clock.
        self._clock = clock
        self._waiters: list[_Waiter] = []
        self._seq = itertools.count()

    @property
    def reserved_for_offers(self) -> int:
        """The slots held back for live offers, after ``effective_reserve``'s clamp."""
        return self._reserved

    @property
    def restricted_held(self) -> int:
        """Slots held now by restricted (non-live-offer) holders; at most ``slots - reserved_for_offers``."""
        return self._held_restricted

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

    def blocked_by_reserve(self, priority: SlotPriority) -> bool:
        """Whether a waiter asking at ``priority`` now would be held back by the reserve (#916).

        True for any priority but ``OFFER`` while the restricted cap is full,
        whether or not a slot is free: a free slot then idles for an offer, and
        one held by a live offer goes back to an offer when it frees. Always
        False with no reserve. Read at ask time; a waiter that asked while
        restricted room existed and was admitted late is not reported.
        """
        return (
            priority is not SlotPriority.OFFER
            and self._reserved > 0
            and self._held_restricted >= self._slots - self._reserved
        )

    async def acquire(
        self, priority: SlotPriority = SlotPriority.DEFAULT, *, key: Hashable | None = None
    ) -> SlotGrant:
        """Take a slot, waiting until a hand-over admits this waiter, and return its grant token.

        The waiter always queues and the hand-over runs at once, so a slot
        free for this waiter is taken with no suspension. There is no fast
        path: a free reserved slot with restricted waiters blocked is a legal
        state now, and only the hand-over knows who may take it.
        """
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
        self._dispatch()
        try:
            await future
        except asyncio.CancelledError:
            # A cancelled future is ``done()`` too. Only a future the hand-over
            # actually resolved holds a slot (and was already popped), so only
            # that one gives it back, in the class it was granted in; returning
            # one for a cancelled future would admit a waiter the capacity does
            # not have room for.
            if future.done() and not future.cancelled():
                self.release(cast(SlotGrant, waiter.grant))
            elif waiter in self._waiters:
                self._waiters.remove(waiter)
            raise
        grant = cast(SlotGrant, waiter.grant)
        _DIRECT_SLOT_GRANTS.set((*_DIRECT_SLOT_GRANTS.get(), grant))
        return grant

    def release(self, grant: SlotGrant | None = None) -> None:
        """Give a slot back and hand it straight to the best-ranked eligible waiter if there is one.

        ``grant`` must be the live token returned by this semaphore's ``acquire``
        for the slot being returned. For compatibility with existing direct
        acquire/release consumers, a bare release returns the most recent
        restricted grant acquired in this task. Live-offer grants must always be
        returned explicitly so a release cannot silently decrement restricted
        accounting for the wrong class.
        """
        if grant is None:
            grants = _DIRECT_SLOT_GRANTS.get()
            grant = next((candidate for candidate in reversed(grants) if candidate._owner is self), None)
            if grant is None or grant.is_live:
                raise TypeError
            _DIRECT_SLOT_GRANTS.set(tuple(candidate for candidate in grants if candidate is not grant))
        else:
            grants = _DIRECT_SLOT_GRANTS.get()
            if grant in grants:
                _DIRECT_SLOT_GRANTS.set(tuple(candidate for candidate in grants if candidate is not grant))
        if not isinstance(grant, SlotGrant) or grant._owner is not self or grant not in self._grants:
            raise ValueError
        if not grant.is_live and self._held_restricted <= 0:
            raise RuntimeError
        self._grants.remove(grant)
        self._free += 1
        if not grant.is_live:
            self._held_restricted -= 1
        self._dispatch()

    def _dispatch(self) -> None:
        """Hand free slots to eligible waiters: anyone while restricted room exists, else only a live offer."""
        self._waiters = [waiter for waiter in self._waiters if not waiter.future.done()]
        while self._free > 0 and self._waiters:
            now = self._clock()
            # Recomputed per iteration: a restricted grant just now may have used the last room.
            room = self._held_restricted < self._slots - self._reserved
            ranked = [(self._rank(waiter, now), waiter) for waiter in self._waiters]
            eligible = ranked if room else [(rank, waiter) for rank, waiter in ranked if rank == _RANK_LIVE_OFFER]
            if not eligible:
                break
            rank, chosen = min(eligible, key=lambda pair: (pair[0], pair[1].seq))
            self._waiters.remove(chosen)
            self._free -= 1
            chosen.grant = SlotGrant(self, live=rank == _RANK_LIVE_OFFER)
            self._grants.add(chosen.grant)
            if not chosen.grant.is_live:
                self._held_restricted += 1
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
        """Hold one slot for the body of an ``async with``, admitted at ``priority``, released in its own class."""
        grant = await self.acquire(priority, key=key)
        try:
            yield
        finally:
            self.release(grant)

    async def __aenter__(self) -> None:
        grant = await self.acquire()
        _DEFAULT_SLOT_GRANTS.set((*_DEFAULT_SLOT_GRANTS.get(), grant))

    async def __aexit__(
        self,
        exc_type: type[BaseException] | None,
        exc: BaseException | None,
        traceback: TracebackType | None,
    ) -> None:
        grants = _DEFAULT_SLOT_GRANTS.get()
        if not grants or grants[-1]._owner is not self:
            raise RuntimeError
        _DEFAULT_SLOT_GRANTS.set(grants[:-1])
        self.release(grants[-1])

    def _rank(self, waiter: _Waiter, now: float) -> int:
        window = self.offer_window_s
        age = now - waiter.enqueued
        if waiter.aging and age >= window:
            return _RANK_AGED_DEFAULT
        if waiter.offer and age < window:
            return _RANK_LIVE_OFFER
        return _RANK_DEFAULT
