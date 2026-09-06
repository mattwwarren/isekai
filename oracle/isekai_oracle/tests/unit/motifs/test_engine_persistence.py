"""The engine's persistence seams: seeding a tracker, and reporting which pairs were hit.

``ingest`` reports ``hits`` separately from ``crossings`` because a hit that
does not cross still moved the score, and the persisted copy has to move with
it. Nothing here touches Postgres -- the write-through itself is covered in
``tests/integration/test_motif_tracker_service.py``.
"""

from __future__ import annotations

from typing import Any

from isekai_oracle.contract.event import Event
from isekai_oracle.motifs.compiler import CompiledMotif, compile_motif
from isekai_oracle.motifs.engine import MotifEngine
from isekai_oracle.tests.helpers.events import make_ctx, make_event

MOTIF_ID = "low-hp-dodge"
THRESHOLD = 1.5


def _motif() -> CompiledMotif:
    doc: dict[str, Any] = {
        "id": MOTIF_ID,
        "kind": "context",
        "window_ms": 1000,
        "threshold": THRESHOLD,
        "decay_half_life_s": 60.0,
        "pattern": {"verb": "dodge", "where": {"field": "hp_pct", "op": "lt", "value": 25}},
    }
    return compile_motif(doc)


def _matching_event(actor: str = "player", t_ms: int = 0) -> Event:
    return make_event(actor=actor, t_ms=t_ms, ctx=make_ctx(hp_pct=10.0))


def _non_matching_event(actor: str = "player", t_ms: int = 0) -> Event:
    return make_event(actor=actor, t_ms=t_ms, ctx=make_ctx(hp_pct=90.0))


def test_ingest_reports_no_hits_for_an_event_that_matches_nothing() -> None:
    engine = MotifEngine([_motif()])

    result = engine.ingest(_non_matching_event())

    assert result.hits == []
    assert result.crossings == []


def test_ingest_reports_a_hit_that_did_not_cross_the_threshold() -> None:
    engine = MotifEngine([_motif()])

    result = engine.ingest(_matching_event())

    assert result.hits == [("player", MOTIF_ID)]
    assert result.crossings == []


def test_ingest_reports_a_crossing_pair_in_both_hits_and_crossings() -> None:
    engine = MotifEngine([_motif()])

    engine.ingest(_matching_event(t_ms=0))
    result = engine.ingest(_matching_event(t_ms=100))

    assert result.hits == [("player", MOTIF_ID)]
    assert len(result.crossings) == 1
    crossing = result.crossings[0]
    assert (crossing.actor, crossing.motif_id) == ("player", MOTIF_ID)


def test_seed_starts_the_tracker_from_persisted_state() -> None:
    engine = MotifEngine([_motif()])
    engine.seed({("player", MOTIF_ID): (1.0, 0, False)})

    result = engine.ingest(_matching_event(t_ms=100))

    assert len(result.crossings) == 1
    assert result.crossings[0].score > THRESHOLD


def test_an_unseeded_engine_does_not_cross_on_the_same_single_event() -> None:
    """The discriminator for the test above: cold, one hit is not enough."""
    engine = MotifEngine([_motif()])

    result = engine.ingest(_matching_event(t_ms=100))

    assert result.crossings == []


def test_seed_is_scoped_to_the_pair_it_names() -> None:
    engine = MotifEngine([_motif()])
    engine.seed({("player", MOTIF_ID): (1.0, 0, False)})

    result = engine.ingest(_matching_event(actor="rival", t_ms=100))

    assert result.hits == [("rival", MOTIF_ID)]
    assert result.crossings == []
