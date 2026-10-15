"""Where each level-up offer candidate's generation stands, and how long finished ones took (#687, RFC 0012 A10).

The ``invention_job`` row cannot say it: ``running`` covers the claim, the wait
for a model-call slot, the call itself and the judging. ``_work`` marks the
three stages a player can be told about -- ``queued`` at the claim,
``thinking`` once a slot is held, ``validating`` once the model has answered --
and this module keeps them, per job, in memory, for the link's
``offer_status`` reply.

It also keeps the latency that reply carries: a bounded window of the most
recent finished generations' claim-to-verdict times, reported as their low
median. Only offer candidates are marked, and only a candidate the model
answered counts as finished, so a retired or failed one adds no sample.

Process-local and lost on restart, by design: the figure is presentation only
(D-WALL), and a restarted oracle simply reports none until one generation has
finished, which is what the contract says an absent ``latency_ms`` means.

The markers run inside ``_work``, so they are total: none ever raises, and a
call from any task but the one that claimed the job is ignored. A raise there
would strand the row ``running``; a stale task left by a same-process redrive
must not advance, or end, the fresh claim's entry.
"""

from __future__ import annotations

import asyncio
import statistics
import time
from collections import deque
from collections.abc import Callable, Iterable
from dataclasses import dataclass
from typing import Final
from uuid import UUID

from isekai_oracle.contract.link_message import (
    MAX_OFFER_CANDIDATES,
    MAX_OFFER_STATUS_LATENCY_MS,
    OfferStatusState,
)
from isekai_oracle.models.invention_job import TERMINAL_STATUSES, JobStatus

RECENT_OFFERS = 4
LATENCY_WINDOW = RECENT_OFFERS * MAX_OFFER_CANDIDATES
"""How many finished generations the latency figure is drawn from: every candidate of the last few offers."""

MS_PER_SECOND = 1000

QUEUED: Final[OfferStatusState] = "queued"
THINKING: Final[OfferStatusState] = "thinking"
VALIDATING: Final[OfferStatusState] = "validating"

_PHASE_ORDER: dict[OfferStatusState, int] = {QUEUED: 0, THINKING: 1, VALIDATING: 2}


@dataclass(slots=True)
class _Generation:
    owner: asyncio.Task[object]
    started: float
    phase: OfferStatusState


def _current_task() -> asyncio.Task[object] | None:
    """The calling task, or ``None`` with no running loop or from a loop callback."""
    try:
        return asyncio.current_task()
    except RuntimeError:
        return None


class GenerationProgress:
    """Per-job generation phase and the rolling latency of finished generations.

    ``clock`` is injected the way ``PrioritySemaphore`` takes it, so a test can
    hand it a ``FakeClock``.
    """

    def __init__(self, clock: Callable[[], float] = time.monotonic) -> None:
        self._clock = clock
        self._generations: dict[UUID, _Generation] = {}
        self._latencies: deque[int] = deque(maxlen=LATENCY_WINDOW)

    def begin(self, job_id: UUID) -> None:
        """A fresh claim of ``job_id`` by the calling task, ``queued`` for a slot.

        Overwrites any entry already held for the id: a claim is a new
        generation, and whatever task held the old one is stale.
        """
        owner = _current_task()
        if owner is None:
            return
        # D-WALL: wall time, presentation only. Reported to the game as
        # `offer_status.latency_ms` and read by no gameplay decision.
        self._generations[job_id] = _Generation(owner=owner, started=self._clock(), phase=QUEUED)

    def thinking(self, job_id: UUID) -> None:
        """The claiming task holds a model-call slot and is asking the model."""
        generation = self._owned(job_id)
        if generation is not None:
            generation.phase = THINKING

    def validating(self, job_id: UUID) -> None:
        """The model answered; the claiming task is judging the answer."""
        generation = self._owned(job_id)
        if generation is not None:
            generation.phase = VALIDATING

    def finish(self, job_id: UUID) -> None:
        """The claiming task is done with ``job_id``; a generation the model answered adds a latency sample."""
        generation = self._owned(job_id)
        if generation is None:
            return
        del self._generations[job_id]
        if generation.phase != VALIDATING:
            return
        # D-WALL: wall time, presentation only. Reported to the game as
        # `offer_status.latency_ms` and read by no gameplay decision.
        elapsed_ms = round((self._clock() - generation.started) * MS_PER_SECOND)
        self._latencies.append(min(max(0, elapsed_ms), MAX_OFFER_STATUS_LATENCY_MS))

    def phase(self, job_id: UUID) -> OfferStatusState | None:
        generation = self._generations.get(job_id)
        return None if generation is None else generation.phase

    def latency_ms(self) -> int | None:
        """The low median of the window, in whole ms, or ``None`` until a generation has finished."""
        return statistics.median_low(self._latencies) if self._latencies else None

    def reset(self) -> None:
        self._generations.clear()
        self._latencies.clear()

    def _owned(self, job_id: UUID) -> _Generation | None:
        generation = self._generations.get(job_id)
        if generation is None or generation.owner is not _current_task():
            return None
        return generation


progress = GenerationProgress()
"""The process's one tracker. Read as ``offer_progress.progress`` at call time, so a test can swap it."""


def offer_state(
    rows: Iterable[tuple[UUID, JobStatus]],
    phase_of: Callable[[UUID], OfferStatusState | None],
    *,
    closed: frozenset[JobStatus],
) -> OfferStatusState | None:
    """Where one offer stands, from its candidate rows, or ``None`` when there is nothing to report.

    No rows, or any row in ``closed`` (the choice is already made), has no
    state. Otherwise the offer stands where its least advanced unfinished
    candidate does, because the answer waits on the slowest one; with every
    candidate finished and the answer not yet taken, it is ``validating``. A
    candidate's own stage is its marker, or, with none (a row no task of this
    process claimed), its row: ``queued`` reads ``queued``, ``running`` reads
    ``thinking``.
    """
    rows = list(rows)
    if not rows or any(status in closed for _, status in rows):
        return None
    unfinished = [
        _candidate_state(job_id, status, phase_of) for job_id, status in rows if status not in TERMINAL_STATUSES
    ]
    if not unfinished:
        return VALIDATING
    return min(unfinished, key=_PHASE_ORDER.__getitem__)


def _candidate_state(
    job_id: UUID, status: JobStatus, phase_of: Callable[[UUID], OfferStatusState | None]
) -> OfferStatusState:
    phase = phase_of(job_id)
    if phase is not None:
        return phase
    return QUEUED if status is JobStatus.QUEUED else THINKING
