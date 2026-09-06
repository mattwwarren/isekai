"""Feed events through every motif and report the thresholds they cross.

The engine holds one sliding window per ``(actor, motif)`` and evaluates on every
ingested event, so a motif that stops hitting still gets the tick that lets its
crossing re-arm. Motifs are held in id order and the replay stream is sorted by
``(t_ms, id)``, which is what makes a replay reproduce itself exactly.

Alongside those it keeps one superset window per actor, spanning the widest
loaded motif's ``window_ms``. That is the window that gets persisted (issue
#44): every per-motif window is a suffix of it, so reloading one row per actor
reconstructs them all.
"""

from __future__ import annotations

from collections import deque
from collections.abc import Iterable, Sequence
from dataclasses import dataclass

from sqlalchemy.ext.asyncio import AsyncSession

from isekai_oracle.contract.event import Event
from isekai_oracle.motifs.compiler import CompiledMotif
from isekai_oracle.motifs.loader import load_shipped_motifs
from isekai_oracle.motifs.tracker import MotifCrossing, MotifTracker, TrackedState

# The modules, not their names: motif_tracker_service imports motifs.tracker,
# which initialises the motifs package, which imports this module. Binding
# write_through at call time instead of import time is what breaks that cycle.
from isekai_oracle.services import actor_window_service, motif_tracker_service


@dataclass(slots=True)
class IngestResult:
    """One call's crossings, plus every ``(actor, motif_id)`` pair whose score changed.

    ``hits`` is broader than ``crossings``: a hit that does not reach the
    threshold still moved the score, and the persisted copy has to move with
    it. It is deliberately not derivable from a before/after score comparison,
    because ``tick``'s decay changes scores on events that scored nothing.
    """

    crossings: list[MotifCrossing]
    hits: list[tuple[str, str]]


class MotifEngine:
    def __init__(self, motifs: Sequence[CompiledMotif]) -> None:
        self._motifs = sorted(motifs, key=lambda compiled: compiled.motif.id)
        self._windows: dict[tuple[str, str], deque[Event]] = {}
        self._max_window_ms = max((compiled.motif.window_ms for compiled in motifs), default=0)
        self._persist_windows: dict[str, deque[Event]] = {}
        self._tracker = MotifTracker()

    @property
    def max_window_ms(self) -> int:
        """The widest loaded motif's window, which is what a persisted window has to span.

        One superset window per actor rather than one per ``(actor, motif)``:
        every motif's window is a suffix of this one, so reloading it can
        reconstruct them all (``seed_windows``).
        """
        return self._max_window_ms

    def ingest(self, event: Event) -> IngestResult:
        crossings: list[MotifCrossing] = []
        hits: list[tuple[str, str]] = []
        for compiled in self._motifs:
            motif = compiled.motif
            window = self._windows.setdefault((event.actor, motif.id), deque())
            _append_trimmed(window, event, motif.window_ms)

            self._tracker.tick(event.actor, motif, event.t_ms)
            hit = compiled.evaluate(tuple(window))
            if hit is None:
                continue
            hits.append((event.actor, motif.id))
            crossing = self._tracker.record_hit(event.actor, motif, hit, event.t_ms)
            if crossing is not None:
                crossings.append(crossing)

        _append_trimmed(self._persist_windows.setdefault(event.actor, deque()), event, self._max_window_ms)
        return IngestResult(crossings=crossings, hits=hits)

    def seed(self, states: dict[tuple[str, str], TrackedState]) -> None:
        """Restore persisted tracker state, as on oracle start.

        Scores only. ``seed_windows`` restores the events those scores were
        earned on; an engine given one without the other resumes a stream
        rather than reproducing one.
        """
        for (actor, motif_id), (score, last_hit_t, crossed) in states.items():
            self._tracker.restore(actor, motif_id, score=score, last_hit_t=last_hit_t, crossed=crossed)

    def seed_windows(self, windows: dict[str, list[Event]]) -> None:
        """Restore persisted sliding windows, as on oracle start (issue #44).

        Each actor's persisted window spans ``max_window_ms``, so every motif's
        own window is the suffix of it that motif's ``window_ms`` covers. The
        events go straight in rather than through ``ingest``: replaying them
        would re-run every evaluator and credit hits the tracker already holds,
        the same double-count ``MotifTracker.restore`` exists to avoid.
        """
        for actor, events in windows.items():
            self._persist_windows[actor] = deque(events)
            if not events:
                continue
            newest_t = events[-1].t_ms
            for compiled in self._motifs:
                cutoff = newest_t - compiled.motif.window_ms
                self._windows[(actor, compiled.motif.id)] = deque(event for event in events if event.t_ms >= cutoff)

    def actor_windows(self, actors: Iterable[str]) -> dict[str, list[Event]]:
        """A snapshot of the named actors' persisted windows, for write-through."""
        return {actor: list(self._persist_windows[actor]) for actor in sorted(actors)}

    async def ingest_batch(self, session: AsyncSession, events: Sequence[Event]) -> list[MotifCrossing]:
        """Ingest a batch and write what it changed through to Postgres in one transaction.

        One ``write_through`` per table per batch, so each lock pass happens
        once no matter how many events or repeat hits the batch carried. The
        two triggers differ: a tracker row moves only when its pair scored,
        while a window moves for every event the actor appeared in -- the event
        that hits nothing today is the earlier step a later event matches
        backwards to.

        Both writes share one commit, so a batch cannot leave a persisted score
        that its persisted window disagrees with. The tracker is written first
        because ``db/LOCK_ORDER.md`` ranks ``motif_tracker_state`` ahead of
        ``actor_event_window``.
        """
        crossings: list[MotifCrossing] = []
        hit_pairs: set[tuple[str, str]] = set()
        touched_actors: set[str] = set()
        for event in sorted(events, key=lambda item: (item.t_ms, item.id)):
            result = self.ingest(event)
            crossings.extend(result.crossings)
            hit_pairs.update(result.hits)
            touched_actors.add(event.actor)

        if not touched_actors:
            return crossings

        written_windows = self.actor_windows(touched_actors)
        if hit_pairs:
            await motif_tracker_service.write_through(session, self._tracker, sorted(hit_pairs))
        await actor_window_service.write_through(session, written_windows, self._max_window_ms)

        await session.commit()
        if hit_pairs:
            motif_tracker_service.log_persisted(sorted(hit_pairs))
        actor_window_service.log_persisted(written_windows)
        return crossings


def _append_trimmed(window: deque[Event], event: Event, window_ms: int) -> None:
    """Add the event, then drop everything the window no longer reaches back to."""
    window.append(event)
    cutoff = event.t_ms - window_ms
    while window and window[0].t_ms < cutoff:
        window.popleft()


def replay(events: Sequence[Event], motifs: Sequence[CompiledMotif] | None = None) -> list[MotifCrossing]:
    """Fold a recorded stream through a fresh engine; identical input gives identical output."""
    engine = MotifEngine(load_shipped_motifs() if motifs is None else motifs)
    crossings: list[MotifCrossing] = []
    for event in sorted(events, key=lambda item: (item.t_ms, item.id)):
        crossings.extend(engine.ingest(event).crossings)
    return crossings
