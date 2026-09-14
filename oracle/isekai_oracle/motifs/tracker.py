"""Accumulate motif hits per actor, decay them over time, and fire one crossing.

A crossing latches: it fires the first time the score reaches the threshold and
stays silent until the score has decayed below half of it. Without the re-arm a
motif would announce itself once per run; without the latch it would announce
itself on every hit above the line.
"""

from __future__ import annotations

import math
from dataclasses import dataclass, field

from isekai_oracle.contract.motif import Motif
from isekai_oracle.motifs.evaluators import Hit

RE_ARM_FACTOR = 0.5
MAX_DIFFICULTY_TIER = 3
MS_PER_SECOND = 1000.0

TrackedState = tuple[float, int | None, bool]
"""One pair's ``(score, last_hit_t, crossed)``, the unit both persistence directions speak."""


@dataclass(frozen=True, slots=True)
class MotifCrossing:
    """One actor's motif reached its threshold on the hit ending at ``event_ids[-1]``."""

    actor: str
    motif_id: str
    score: float
    difficulty_tier: int
    event_ids: tuple[str, ...]
    offer_id: str | None = None
    """The level-up offer this crossing was synthesized for (#141), or ``None``
    for a crossing the tracker actually fired. Carried on the crossing rather
    than passed alongside it so a job row round-trips through
    ``crossing_to_json`` with the tag intact, the way a redrive needs."""


@dataclass(slots=True)
class _State:
    score: float = 0.0
    last_hit_t: int | None = None
    crossed: bool = False


@dataclass(slots=True)
class MotifTracker:
    """In-memory scores for every ``(actor, motif)`` pair seen so far."""

    _states: dict[tuple[str, str], _State] = field(default_factory=dict)

    def score(self, actor: str, motif: Motif, t_ms: int) -> float:
        """The running score decayed forward to ``t_ms``, without recording anything."""
        state = self._states.get((actor, motif.id))
        if state is None or state.last_hit_t is None:
            return 0.0
        return state.score * _decay(motif, t_ms - state.last_hit_t)

    def tick(self, actor: str, motif: Motif, t_ms: int) -> None:
        """Re-arm a latched crossing once its decayed score falls below half the threshold."""
        state = self._states.get((actor, motif.id))
        if state is None or not state.crossed:
            return
        if self.score(actor, motif, t_ms) < motif.threshold * RE_ARM_FACTOR:
            state.crossed = False

    def record_hit(self, actor: str, motif: Motif, hit: Hit, t_ms: int) -> MotifCrossing | None:
        self.tick(actor, motif, t_ms)
        state = self._states.setdefault((actor, motif.id), _State())

        state.score = 1.0 if state.last_hit_t is None else state.score * _decay(motif, t_ms - state.last_hit_t) + 1.0
        state.last_hit_t = t_ms

        if state.crossed or state.score < motif.threshold:
            return None
        state.crossed = True
        return MotifCrossing(
            actor=actor,
            motif_id=motif.id,
            score=state.score,
            difficulty_tier=difficulty_tier(hit),
            event_ids=tuple(event.id for event in hit.events),
        )

    def snapshot(self) -> dict[tuple[str, str], TrackedState]:
        """Every tracked pair's current ``(score, last_hit_t, crossed)``, for write-through."""
        return {key: (state.score, state.last_hit_t, state.crossed) for key, state in self._states.items()}

    def get(self, actor: str, motif_id: str) -> TrackedState:
        """One pair's current ``(score, last_hit_t, crossed)``, without materializing every pair."""
        state = self._states[(actor, motif_id)]
        return (state.score, state.last_hit_t, state.crossed)

    def restore(self, actor: str, motif_id: str, *, score: float, last_hit_t: int | None, crossed: bool) -> None:
        """Seed one pair's state directly, bypassing ``record_hit``'s decay math.

        Reload-on-start only: the persisted row is already a decayed score as of
        ``last_hit_t``, so replaying it through ``record_hit`` would credit it a
        second time. Everything after the seed goes through the normal path.
        """
        self._states[(actor, motif_id)] = _State(score=score, last_hit_t=last_hit_t, crossed=crossed)


def difficulty_tier(hit: Hit) -> int:
    """How hard the hit's events were, from their telegraph tiers (D-CREDIT)."""
    tiers = [event.ctx.telegraph_tier for event in hit.events]
    return min(MAX_DIFFICULTY_TIER, round(sum(tiers) / len(tiers)))


def _decay(motif: Motif, delta_ms: int) -> float:
    if delta_ms <= 0:
        return 1.0
    half_life_ms = motif.decay_half_life_s * MS_PER_SECOND
    if half_life_ms <= 0:
        return 0.0
    return math.exp(-delta_ms / half_life_ms)
