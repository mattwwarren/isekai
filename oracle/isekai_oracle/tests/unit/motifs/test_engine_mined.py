"""A mined motif joins a running engine without disturbing what it already tracks (C3, R3).

``add_motifs`` exists because a mined motif activates mid-process: the engine
holding every actor's sliding window is the one the lifespan seeded, and
building a second one would silently reset every actor's progress toward a
crossing. So the interesting assertions here are all about what does *not*
move.

Reaches into ``_motifs``/``_windows`` the way ``test_engine_persistence.py``
already does: these pin an internal invariant (id order, no window rebuild)
that no public accessor exposes, and inventing one only for the tests would be
API nobody calls.
"""

from __future__ import annotations

from typing import Any

from isekai_oracle.motifs.compiler import compile_motif
from isekai_oracle.motifs.engine import MotifEngine
from isekai_oracle.motifs.loader import load_shipped_motifs
from isekai_oracle.tests.helpers.events import make_event
from isekai_oracle.tests.unit.motifs.test_model_mined import MINED_DOC

MINED_ID = str(MINED_DOC["id"])

WIDE_GAP_TURNS = 40
"""Far past every shipped motif's derived window (the widest is nine turns)."""
WIDE_DOC: dict[str, Any] = {
    **MINED_DOC,
    "id": "mined_wide",
    "pattern": {**MINED_DOC["pattern"], "max_gap_turns": WIDE_GAP_TURNS},
}
NARROW_DOC: dict[str, Any] = {
    **MINED_DOC,
    "id": "mined_narrow",
    "pattern": {**MINED_DOC["pattern"], "max_gap_turns": 0},
}


def _engine() -> MotifEngine:
    return MotifEngine(load_shipped_motifs())


class TestAddMotifs:
    def test_the_new_motif_is_tracked(self) -> None:
        engine = _engine()

        engine.add_motifs([compile_motif(MINED_DOC)])

        assert MINED_ID in {compiled.motif.id for compiled in engine._motifs}

    def test_motifs_stay_in_id_order(self) -> None:
        """The fold visits motifs in id order, which is half of what makes a replay reproducible."""
        engine = _engine()

        engine.add_motifs([compile_motif(MINED_DOC)])

        ids = [compiled.motif.id for compiled in engine._motifs]
        assert ids == sorted(ids)

    def test_a_duplicate_id_is_not_added_twice(self) -> None:
        engine = _engine()
        compiled = compile_motif(MINED_DOC)
        engine.add_motifs([compiled])

        engine.add_motifs([compiled])

        assert [compiled.motif.id for compiled in engine._motifs].count(MINED_ID) == 1

    def test_existing_windows_are_not_rebuilt(self) -> None:
        engine = _engine()
        for index in range(4):
            engine.ingest(make_event(id=f"event:{index}", t_ticks=index * 100, actor="player:1", verb="dodge"))
        before = engine.actor_windows(["player:1"])

        engine.add_motifs([compile_motif(MINED_DOC)])

        assert engine.actor_windows(["player:1"]) == before

    def test_existing_tracker_scores_are_untouched(self) -> None:
        engine = _engine()
        engine.ingest(make_event(id="event:0", t_ticks=0, actor="player:1", verb="dodge"))
        engine.ingest(make_event(id="event:1", t_ticks=200, actor="player:1", verb="strike"))
        before = engine._tracker.snapshot()

        engine.add_motifs([compile_motif(MINED_DOC)])

        assert engine._tracker.snapshot() == before

    def test_a_wider_motif_grows_the_persisted_window_span(self) -> None:
        engine = _engine()

        engine.add_motifs([compile_motif(WIDE_DOC)])

        # Two steps, so the derived window is one gap (#442).
        assert engine.max_window_turns == WIDE_GAP_TURNS

    def test_a_narrower_motif_does_not_shrink_it(self) -> None:
        engine = _engine()
        before = engine.max_window_turns

        engine.add_motifs([compile_motif(NARROW_DOC)])

        assert engine.max_window_turns == before


class TestFiringAfterwards:
    def test_the_new_motif_fires_on_a_pattern_played_after_it_was_added(self) -> None:
        engine = _engine()
        engine.add_motifs([compile_motif(MINED_DOC)])

        engine.ingest(make_event(id="event:a", t_ticks=0, actor="player:2", verb="sprint"))
        result = engine.ingest(make_event(id="event:b", t_ticks=500, actor="player:2", verb="jump", outcome="success"))

        assert ("player:2", MINED_ID) in result.hits

    def test_it_fires_once_even_if_the_motif_was_offered_twice(self) -> None:
        engine = _engine()
        compiled = compile_motif(MINED_DOC)
        engine.add_motifs([compiled])
        engine.add_motifs([compiled])

        engine.ingest(make_event(id="event:a", t_ticks=0, actor="player:4", verb="sprint"))
        result = engine.ingest(make_event(id="event:b", t_ticks=500, actor="player:4", verb="jump", outcome="success"))

        assert result.hits.count(("player:4", MINED_ID)) == 1

    def test_it_does_not_fire_backwards_over_events_already_ingested(self) -> None:
        """Adding a motif starts tracking; it does not backfill the window with older play."""
        engine = _engine()
        engine.ingest(make_event(id="event:a", t_ticks=0, actor="player:3", verb="sprint"))

        engine.add_motifs([compile_motif(MINED_DOC)])
        result = engine.ingest(make_event(id="event:b", t_ticks=500, actor="player:3", verb="jump", outcome="success"))

        assert ("player:3", MINED_ID) not in result.hits
