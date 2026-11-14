"""The pre-row admission gate on non-player invention work (#860).

The shared model-call slots (``invention/model_slots.py``) only reorder
waiters that already reached them, after their row was claimed. Nothing
bounded how many jobs could pile up behind those slots: one ingest batch could
enqueue a dozen jobs for one NPC, and each became a row, a task and a waiter.
This gate counts before the row is inserted. A job it refuses is *shed*: it
gets no ``invention_job`` row, logs ``invention_job_shed`` at WARNING, and the
producer in ``invention/service.py`` writes one ``activity_log`` row for it.

Three caps, each read from ``settings`` at call time and each counted **per
process**: unfinished jobs in all (``ORACLE_MAX_BACKGROUND_JOBS``), per actor
(``ORACLE_MAX_JOBS_PER_ACTOR``), and per actor within one fan-out group
(``ORACLE_MAX_JOBS_PER_CROSSING``). They cover non-player invention jobs only:
a ``player:`` actor is never counted and never shed, because shedding a
player's offer is worse than making it wait (the game already bounds a player
to one live offer of three candidates). A player's non-offer work is instead
deferred behind the offer slot reserve (``ORACLE_OFFER_RESERVED_SLOTS``, #916,
``invention/model_slots.py``), which logs ``invention_job_deferred``.

A shed crossing is lost until its score decays: the motif tracker has already
latched the (actor, motif) pair, and this gate does not un-latch it. That is
accepted, not an oversight; see ``oracle/CLAUDE.md``.

Counters are outstanding-only: a reservation counts from ``admit`` (or
``adopt``) until ``release()``, which the service attaches as the job task's
done-callback. Check and take happen with no ``await`` between them, so a cap
cannot overshoot.
"""

from __future__ import annotations

import asyncio
import contextlib
import logging
from collections.abc import Callable, Iterator
from contextvars import ContextVar
from dataclasses import dataclass
from enum import StrEnum
from uuid import uuid4

from isekai_oracle.core.config import settings
from isekai_oracle.core.logging import get_logging_context
from isekai_oracle.domain import social
from isekai_oracle.models.model_call import ModelCallKind

LOGGER = logging.getLogger(__name__)

JOB_SHED_RESOURCE_TYPE = "invention_job_shed"
"""The ``activity_log.resource_type`` of a shed job's audit row."""


class ShedReason(StrEnum):
    """Which counter a shed job would have pushed past its cap."""

    QUEUE_DEPTH = "queue_depth"
    ACTOR_CAP = "actor_cap"
    CROSSING_CAP = "crossing_cap"


class JobShedError(Exception):
    """A non-player invention job refused before its row exists.

    ``depth`` and ``limit`` describe the breached counter: the actor's
    outstanding count for ``ACTOR_CAP``, the ``(group, actor)`` count for
    ``CROSSING_CAP``, the global depth for ``QUEUE_DEPTH``. ``depth`` equals
    ``limit`` at an ordinary breach and exceeds it after ``adopt`` pushed the
    counter past its cap.
    """

    def __init__(self, *, actor: str, motif_id: str, reason: ShedReason, depth: int, limit: int) -> None:
        super().__init__(f"invention job for {actor} on {motif_id} shed: {reason.value} at {depth}/{limit}")
        self.actor = actor
        self.motif_id = motif_id
        self.reason = reason
        self.depth = depth
        self.limit = limit


class Reservation:
    """One admitted job's hold on the counters, given back exactly once by ``release``.

    A ``player:`` actor's reservation is inert: it was never counted, and
    releasing it does nothing.
    """

    def __init__(self, on_release: Callable[[], None] | None = None) -> None:
        self._on_release = on_release

    def release(self, _task: object = None) -> None:
        """Give the hold back. Idempotent.

        ``_task`` is there because ``asyncio`` calls a done-callback with the
        finished task as its sole argument, so ``task.add_done_callback(
        reservation.release)`` works as it is, and a bare ``release()`` does too.
        """
        on_release, self._on_release = self._on_release, None
        if on_release is not None:
            on_release()


@dataclass(frozen=True, slots=True)
class _Ask:
    """One admit's subject, which every cap check logs and raises with."""

    actor: str
    kind: ModelCallKind
    motif_id: str
    group: str | None

    def check(self, reason: ShedReason, depth: int, limit: int) -> None:
        """Log ``invention_job_shed`` and raise ``JobShedError`` when ``depth`` has reached ``limit``."""
        if depth < limit:
            return
        LOGGER.warning(
            JOB_SHED_RESOURCE_TYPE,
            extra={
                **get_logging_context(),
                "actor": self.actor,
                "motif_id": self.motif_id,
                "kind": self.kind.value,
                "reason": reason.value,
                "group": self.group,
                "depth": depth,
                "limit": limit,
            },
        )
        raise JobShedError(actor=self.actor, motif_id=self.motif_id, reason=reason, depth=depth, limit=limit)


class JobAdmission:
    """The counters one process keeps over its outstanding non-player invention jobs."""

    def __init__(self) -> None:
        self._depth = 0
        self._by_actor: dict[str, int] = {}
        self._by_group_actor: dict[tuple[str, str], int] = {}

    @property
    def depth(self) -> int:
        """Outstanding counted (non-player) reservations: the number ``ORACLE_MAX_BACKGROUND_JOBS`` bounds."""
        return self._depth

    def depth_for(self, actor: str) -> int:
        """``actor``'s outstanding counted reservations; always 0 for a player."""
        return self._by_actor.get(actor, 0)

    def admit(self, actor: str, *, kind: ModelCallKind, motif_id: str, group: str | None) -> Reservation:
        """Reserve room for one job of ``actor``'s, or log and raise ``JobShedError``.

        Checked in order: the per-crossing cap (``actor`` within ``group``; no
        group, no check), the per-actor cap, then the total depth. A player is
        admitted inert, whatever the counters say.
        """
        if social.is_player_actor(actor):
            return Reservation()
        ask = _Ask(actor=actor, kind=kind, motif_id=motif_id, group=group)
        group_key = None if group is None else (group, actor)
        if group_key is not None:
            ask.check(
                ShedReason.CROSSING_CAP,
                self._by_group_actor.get(group_key, 0),
                settings.oracle_max_jobs_per_crossing,
            )
        ask.check(ShedReason.ACTOR_CAP, self.depth_for(actor), settings.oracle_max_jobs_per_actor)
        ask.check(ShedReason.QUEUE_DEPTH, self._depth, settings.oracle_max_background_jobs)
        return self._take(actor, group_key)

    def adopt(self, actor: str) -> Reservation:
        """Count a job that already exists (a redriven row) past every cap. Never sheds.

        A rebooting process adopts every unfinished row it redrives, so it may
        start above its caps until those drain.
        """
        if social.is_player_actor(actor):
            return Reservation()
        return self._take(actor, None)

    def _take(self, actor: str, group_key: tuple[str, str] | None) -> Reservation:
        self._depth += 1
        self._by_actor[actor] = self._by_actor.get(actor, 0) + 1
        if group_key is not None:
            self._by_group_actor[group_key] = self._by_group_actor.get(group_key, 0) + 1

        def give_back() -> None:
            self._depth -= 1
            _decrement(self._by_actor, actor)
            if group_key is not None:
                _decrement(self._by_group_actor, group_key)

        return Reservation(give_back)


def _decrement[KeyT](counts: dict[KeyT, int], key: KeyT) -> None:
    """Drop one from ``counts[key]``, removing the entry at zero so past groups do not accumulate."""
    remaining = counts[key] - 1
    if remaining > 0:
        counts[key] = remaining
    else:
        del counts[key]


_ADMISSIONS: dict[asyncio.AbstractEventLoop, JobAdmission] = {}


def job_admission() -> JobAdmission:
    """The process's admission counters, rebuilt whenever the running loop changes.

    The ``_MODEL_CALL_SEMAPHORES`` pattern (``invention/service.py``): only one
    loop is ever live at a time, so the map holds one entry, and the test
    suite's per-case loops each get fresh counters a previous case's leaked
    tasks cannot bleed into. In production that is one instance per process.
    """
    loop = asyncio.get_running_loop()
    admission = _ADMISSIONS.get(loop)
    if admission is None:
        _ADMISSIONS.clear()
        admission = JobAdmission()
        _ADMISSIONS[loop] = admission
    return admission


# The fan-out group travels in a ContextVar rather than a ``group=`` argument on
# ``invention.service.enqueue`` because many tests replace ``enqueue`` with
# two-argument ``(db, crossing)`` spies, and a new keyword would raise
# ``TypeError`` in every one of them. (``core/logging.py``'s request-id
# contextvars show the mechanism is already used here; they are not the reason.)
# The group fails open: a producer that forgets ``fan_out_group()`` enqueues
# with ``group=None`` and the per-crossing cap does not apply to it. The
# remaining grouped producer is the offer, grouped by ``offer_id``
# (``invention/service.py``); the crossing path stopped enqueuing in RFC 0017
# A1 (proposal, not yet in ARCHITECTURE.md) and no longer enters a group.
_FAN_OUT_GROUP: ContextVar[str | None] = ContextVar("invention_fan_out_group", default=None)


@contextlib.contextmanager
def fan_out_group() -> Iterator[str]:
    """Enqueue the block's jobs as one fan-out group: a fresh token, reset on exit, an exception included.

    The group is a ``ContextVar``, not an ``enqueue`` argument, because the
    existing tests replace ``enqueue`` with two-argument ``(db, crossing)``
    spies. It fails open: a producer that never enters a group enqueues with
    ``group=None``, and the per-crossing cap does not apply to it.
    """
    group = uuid4().hex
    token = _FAN_OUT_GROUP.set(group)
    try:
        yield group
    finally:
        _FAN_OUT_GROUP.reset(token)


def current_group() -> str | None:
    """The fan-out group the caller is enqueuing in, or ``None`` outside every ``fan_out_group()`` block."""
    return _FAN_OUT_GROUP.get()
