"""Feed events through every motif and report the thresholds they cross.

The engine holds one sliding window per ``(actor, motif)`` and evaluates on every
ingested event, so a motif that stops hitting still gets the tick that lets its
crossing re-arm. Motifs are held in id order and the replay stream is sorted by
``(t_ms, id)``, which is what makes a replay reproduce itself exactly.
"""

from __future__ import annotations

from collections import deque
from collections.abc import Sequence

from isekai_oracle.contract.event import Event
from isekai_oracle.motifs.compiler import CompiledMotif
from isekai_oracle.motifs.loader import load_shipped_motifs
from isekai_oracle.motifs.tracker import MotifCrossing, MotifTracker


class MotifEngine:
    def __init__(self, motifs: Sequence[CompiledMotif]) -> None:
        self._motifs = sorted(motifs, key=lambda compiled: compiled.motif.id)
        self._windows: dict[tuple[str, str], deque[Event]] = {}
        self._tracker = MotifTracker()

    def ingest(self, event: Event) -> list[MotifCrossing]:
        crossings: list[MotifCrossing] = []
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
            crossing = self._tracker.record_hit(event.actor, motif, hit, event.t_ms)
            if crossing is not None:
                crossings.append(crossing)
        return crossings


def replay(events: Sequence[Event], motifs: Sequence[CompiledMotif] | None = None) -> list[MotifCrossing]:
    """Fold a recorded stream through a fresh engine; identical input gives identical output."""
    engine = MotifEngine(load_shipped_motifs() if motifs is None else motifs)
    crossings: list[MotifCrossing] = []
    for event in sorted(events, key=lambda item: (item.t_ms, item.id)):
        crossings.extend(engine.ingest(event))
    return crossings
