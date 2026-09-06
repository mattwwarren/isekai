"""Feed events through every motif and report the thresholds they cross.

The engine holds one sliding window per ``(actor, motif)`` and evaluates on every
ingested event, so a motif that stops hitting still gets the tick that lets its
crossing re-arm. Motifs are held in id order and the replay stream is sorted by
``(t_ms, id)``, which is what makes a replay reproduce itself exactly.
"""

from __future__ import annotations

from collections import deque
from collections.abc import Sequence
from dataclasses import dataclass

from sqlalchemy.ext.asyncio import AsyncSession

from isekai_oracle.contract.event import Event
from isekai_oracle.motifs.compiler import CompiledMotif
from isekai_oracle.motifs.loader import load_shipped_motifs
from isekai_oracle.motifs.tracker import MotifCrossing, MotifTracker, TrackedState

# The module, not its names: motif_tracker_service imports motifs.tracker,
# which initialises the motifs package, which imports this module. Binding
# write_through at call time instead of import time is what breaks that cycle.
from isekai_oracle.services import motif_tracker_service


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
        self._tracker = MotifTracker()

    def ingest(self, event: Event) -> IngestResult:
        crossings: list[MotifCrossing] = []
        hits: list[tuple[str, str]] = []
        for compiled in self._motifs:
            motif = compiled.motif
            window = self._windows.setdefault((event.actor, motif.id), deque())
            window.append(event)
            cutoff = event.t_ms - motif.window_ms
            while window and window[0].t_ms < cutoff:
                window.popleft()

            self._tracker.tick(event.actor, motif, event.t_ms)
            hit = compiled.evaluate(tuple(window))
            if hit is None:
                continue
            hits.append((event.actor, motif.id))
            crossing = self._tracker.record_hit(event.actor, motif, hit, event.t_ms)
            if crossing is not None:
                crossings.append(crossing)
        return IngestResult(crossings=crossings, hits=hits)

    def seed(self, states: dict[tuple[str, str], TrackedState]) -> None:
        """Restore persisted tracker state, as on oracle start.

        Only the tracker is restored; the sliding windows are not persisted, so
        a seeded engine resumes a stream rather than reproducing one.
        """
        for (actor, motif_id), (score, last_hit_t, crossed) in states.items():
            self._tracker.restore(actor, motif_id, score=score, last_hit_t=last_hit_t, crossed=crossed)

    async def ingest_batch(self, session: AsyncSession, events: Sequence[Event]) -> list[MotifCrossing]:
        """Ingest a batch and write the pairs it scored through to Postgres.

        One ``write_through`` per batch, so the lock pass, the commit, and the
        log line each happen once no matter how many events or repeat hits the
        batch carried -- and not at all when nothing hit.
        """
        crossings: list[MotifCrossing] = []
        hit_pairs: set[tuple[str, str]] = set()
        for event in sorted(events, key=lambda item: (item.t_ms, item.id)):
            result = self.ingest(event)
            crossings.extend(result.crossings)
            hit_pairs.update(result.hits)

        if hit_pairs:
            await motif_tracker_service.write_through(session, self._tracker, sorted(hit_pairs))
        return crossings


def replay(events: Sequence[Event], motifs: Sequence[CompiledMotif] | None = None) -> list[MotifCrossing]:
    """Fold a recorded stream through a fresh engine; identical input gives identical output."""
    engine = MotifEngine(load_shipped_motifs() if motifs is None else motifs)
    crossings: list[MotifCrossing] = []
    for event in sorted(events, key=lambda item: (item.t_ms, item.id)):
        crossings.extend(engine.ingest(event).crossings)
    return crossings
