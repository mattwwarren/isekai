"""The engine's persistence seams: seeding a tracker and its windows, and reporting hits.

``ingest`` reports ``hits`` separately from ``crossings`` because a hit that
does not cross still moved the score, and the persisted copy has to move with
it. Seeding the sliding windows (issue #44) is the second seam: a restart that
lands mid-pattern has to come back holding the earlier steps, or the pattern is
lost for good. Nothing here touches Postgres -- the write-throughs themselves
are covered in ``tests/integration/test_motif_tracker_service.py`` and
``tests/integration/test_actor_window_service.py``.
"""

from __future__ import annotations

from typing import Any

from isekai_oracle.contract.common import Verb
from isekai_oracle.contract.event import Event
from isekai_oracle.motifs.compiler import CompiledMotif, compile_motif
from isekai_oracle.motifs.engine import MotifEngine
from isekai_oracle.motifs.window import MINING_WINDOW_EVENTS
from isekai_oracle.tests.helpers.events import make_ctx, make_event, make_turn_event

MOTIF_ID = "low-hp-dodge"
THRESHOLD = 1.5

SEQUENCE_ID = "dodge-then-strike"
SEQUENCE_GAP_TURNS = 1
"""A two-step sequence, so its derived window is exactly this one gap (#442)."""

HOSTILE = "enemy:hollow-1"
"""A body the miner never reads, so its persisted window is the plain turn trim (#773)."""


def _motif() -> CompiledMotif:
    doc: dict[str, Any] = {
        "id": MOTIF_ID,
        "kind": "context",
        "threshold": THRESHOLD,
        "decay_half_life_s": 60.0,
        "pattern": {"verb": "dodge", "where": {"field": "hp_pct", "op": "lt", "value": 25}},
    }
    return compile_motif(doc)


def _sequence_motif() -> CompiledMotif:
    """The ticket's literal scenario, shaped like the shipped ``dodge_then_strike``."""
    doc: dict[str, Any] = {
        "id": SEQUENCE_ID,
        "kind": "sequence",
        "threshold": THRESHOLD,
        "decay_half_life_s": 120.0,
        "pattern": {
            "steps": [{"verb": "dodge"}, {"verb": "strike"}],
            "max_gap_turns": SEQUENCE_GAP_TURNS,
        },
    }
    return compile_motif(doc)


def _window_times(engine: MotifEngine, actor: str, motif_id: str) -> list[int]:
    return [event.t_ticks for event in engine._windows[(actor, motif_id)]]


def _matching_event(actor: str = "player", t_ticks: int = 0, **overrides: object) -> Event:
    return make_event(actor=actor, t_ticks=t_ticks, ctx=make_ctx(hp_pct=10.0), **overrides)


def _non_matching_event(actor: str = "player", t_ticks: int = 0, **overrides: object) -> Event:
    return make_event(actor=actor, t_ticks=t_ticks, ctx=make_ctx(hp_pct=90.0), **overrides)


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

    engine.ingest(_matching_event(t_ticks=0))
    result = engine.ingest(_matching_event(t_ticks=100))

    assert result.hits == [("player", MOTIF_ID)]
    assert len(result.crossings) == 1
    crossing = result.crossings[0]
    assert (crossing.actor, crossing.motif_id) == ("player", MOTIF_ID)


def test_seed_starts_the_tracker_from_persisted_state() -> None:
    engine = MotifEngine([_motif()])
    engine.seed({("player", MOTIF_ID): (1.0, 0, False)})

    result = engine.ingest(_matching_event(t_ticks=100))

    assert len(result.crossings) == 1
    assert result.crossings[0].score > THRESHOLD


def test_an_unseeded_engine_does_not_cross_on_the_same_single_event() -> None:
    """The discriminator for the test above: cold, one hit is not enough."""
    engine = MotifEngine([_motif()])

    result = engine.ingest(_matching_event(t_ticks=100))

    assert result.crossings == []


def test_seed_is_scoped_to_the_pair_it_names() -> None:
    engine = MotifEngine([_motif()])
    engine.seed({("player", MOTIF_ID): (1.0, 0, False)})

    result = engine.ingest(_matching_event(actor="rival", t_ticks=100))

    assert result.hits == [("rival", MOTIF_ID)]
    assert result.crossings == []


def _window_turns_held(engine: MotifEngine, actor: str, motif_id: str) -> list[int | None]:
    return [event.actor_turn for event in engine._windows[(actor, motif_id)]]


def test_max_window_turns_is_the_largest_across_loaded_motifs() -> None:
    """The persisted per-actor window is a superset of every motif's own window.

    The context motif reaches back no turns, the two-step sequence one gap.
    """
    engine = MotifEngine([_motif(), _sequence_motif()])

    assert engine.max_window_turns == SEQUENCE_GAP_TURNS


def test_seed_windows_repopulates_each_motifs_window_trimmed_to_its_own_window_turns() -> None:
    """One persisted list per actor, but each motif gets only the turns its own window covers.

    At speed 0.5 the events sit 1400 ticks apart; the slice is counted in turns.
    """
    engine = MotifEngine([_motif(), _sequence_motif()])
    persisted = [make_turn_event(turn, speed=0.5, ctx=make_ctx(hp_pct=10.0)) for turn in range(3)]

    engine.seed_windows({"player": persisted})

    # No public per-motif-window getter exists; the engine only exposes windows
    # through ingest()'s hit/crossing results, which cannot show the trimmed
    # contents directly.
    assert _window_turns_held(engine, "player", MOTIF_ID) == [2]
    assert _window_turns_held(engine, "player", SEQUENCE_ID) == [1, 2]


def test_the_persisted_window_keeps_the_widest_motifs_turns_at_any_speed() -> None:
    """A slow body's persisted window spans the same turns as a fast one's, however many ticks that is.

    A hostile body, so the pure turn trim shows: a mineable body's window also
    keeps the mining floor (``MINING_WINDOW_EVENTS``, #773).
    """
    engine = MotifEngine([_motif(), _sequence_motif()])

    for turn in range(4):
        engine.ingest(make_turn_event(turn, speed=0.5, actor=HOSTILE, verb=Verb.DODGE))

    persisted = engine.actor_windows([HOSTILE])[HOSTILE]
    assert [event.actor_turn for event in persisted] == [2, 3]
    assert [event.t_ticks for event in persisted] == [2800, 4200]


def test_a_player_persisted_window_keeps_its_newest_forty_own_events() -> None:
    """The miner needs ``MINING_MIN_EVENTS`` of a player's own events, far past any motif's turns (#773)."""
    engine = MotifEngine([_motif(), _sequence_motif()])

    for turn in range(60):
        engine.ingest(make_turn_event(turn, actor="player:1", verb=Verb.DODGE))

    persisted = engine.actor_windows(["player:1"])["player:1"]
    assert len(persisted) == MINING_WINDOW_EVENTS
    assert [event.actor_turn for event in persisted] == list(range(60 - MINING_WINDOW_EVENTS, 60))


def test_a_hostile_or_npc_persisted_window_is_not_extended() -> None:
    """Hostile and NPC bodies are never mined, so they keep only the widest motif's turns."""
    engine = MotifEngine([_motif(), _sequence_motif()])

    for turn in range(60):
        engine.ingest(make_turn_event(turn, actor=HOSTILE, verb=Verb.DODGE))
        engine.ingest(make_turn_event(turn, actor="npc:1", t_ticks=turn * 700 + 350, verb=Verb.DODGE))
        engine.ingest(make_turn_event(turn, actor="player:1", t_ticks=turn * 700 + 500, observers=["npc:1"]))

    windows = engine.actor_windows([HOSTILE, "npc:1"])
    assert [event.actor_turn for event in windows[HOSTILE]] == [58, 59]
    assert [(event.actor, event.actor_turn) for event in windows["npc:1"]] == [
        ("npc:1", 58),
        ("player:1", 58),
        ("npc:1", 59),
        ("player:1", 59),
    ]


def test_the_mining_floor_does_not_widen_a_motifs_matching_window() -> None:
    """Only the persisted superset grows: every motif still matches over its own turns."""
    engine = MotifEngine([_motif(), _sequence_motif()])

    for turn in range(60):
        engine.ingest(make_turn_event(turn, verb=Verb.DODGE))

    assert _window_turns_held(engine, "player", MOTIF_ID) == [59]
    assert _window_turns_held(engine, "player", SEQUENCE_ID) == [58, 59]
    assert engine.max_window_turns == SEQUENCE_GAP_TURNS
    assert len(engine.actor_windows(["player"])["player"]) == MINING_WINDOW_EVENTS


def test_seed_windows_with_a_forty_event_window_derives_the_same_motif_windows() -> None:
    """Seeding the deeper persisted window re-derives exactly the matching windows a short one does."""
    persisted = [make_turn_event(turn, ctx=make_ctx(hp_pct=10.0)) for turn in range(45)]
    deep = MotifEngine([_motif(), _sequence_motif()])
    short = MotifEngine([_motif(), _sequence_motif()])

    deep.seed_windows({"player": persisted})
    short.seed_windows({"player": persisted[-3:]})

    for motif_id in (MOTIF_ID, SEQUENCE_ID):
        assert [event.id for event in deep._windows[("player", motif_id)]] == [
            event.id for event in short._windows[("player", motif_id)]
        ]


def test_seed_windows_does_not_touch_the_tracker() -> None:
    """Windows and scores are two separate reloads; seeding one must not credit the other."""
    engine = MotifEngine([_motif()])

    engine.seed_windows({"player": [_matching_event(t_ticks=0)]})

    # No public per-pair tracker-state getter exists; ingest()'s crossings
    # below only proves the pair never crossed, not that it holds no state.
    assert engine._tracker.snapshot() == {}
    result = engine.ingest(_matching_event(t_ticks=100))
    assert result.crossings == []


def test_seed_windows_then_ingest_completes_a_sequence_pattern_split_across_restart() -> None:
    """The ticket's bug at engine level: the dodge comes back, so the strike can match backwards."""
    engine = MotifEngine([_sequence_motif()])
    dodge = make_event(t_ticks=0, verb=Verb.DODGE)

    engine.seed_windows({"player": [dodge]})
    result = engine.ingest(make_event(t_ticks=300, actor_turn=1, verb=Verb.STRIKE))

    assert result.hits == [("player", SEQUENCE_ID)]


def test_seed_windows_with_an_empty_list_leaves_the_motif_windows_unopened() -> None:
    """An actor with nothing in the window has no newest event to trim against."""
    engine = MotifEngine([_motif()])

    engine.seed_windows({"player": []})

    assert ("player", MOTIF_ID) not in engine._windows

    # Behavioral half: an empty-seeded engine must ingest exactly like one that
    # was never seeded at all -- same discriminator as
    # test_an_unseeded_engine_does_not_cross_on_the_same_single_event.
    result = engine.ingest(_matching_event(t_ticks=100))
    assert result.crossings == []


def test_without_seed_windows_the_split_sequence_is_lost() -> None:
    """Negative control: the same strike against an empty window finds no earlier step."""
    engine = MotifEngine([_sequence_motif()])

    result = engine.ingest(make_event(t_ticks=300, actor_turn=1, verb=Verb.STRIKE))

    assert result.hits == []


class TestSkillFires:
    """A6 credits a skill on every hit, not only on the threshold crossings A5 acts on."""

    def test_a_hit_that_did_not_cross_still_reports_a_fire(self) -> None:
        engine = MotifEngine([_motif()])

        result = engine.ingest(_matching_event())

        assert result.crossings == []
        assert len(result.fires) == 1
        fire = result.fires[0]
        assert (fire.actor, fire.motif_id) == ("player", MOTIF_ID)

    def test_an_event_that_matches_nothing_reports_no_fire(self) -> None:
        engine = MotifEngine([_motif()])

        result = engine.ingest(_non_matching_event())

        assert result.hits == []
        assert result.fires == []

    def test_the_fire_carries_the_triggering_event_itself(self) -> None:
        """Difficulty weighting reads ``event.ctx``, so an id alone is not enough."""
        engine = MotifEngine([_motif()])
        event = _matching_event(t_ticks=400)

        fire = engine.ingest(event).fires[0]

        assert fire.event is event
        assert fire.t_ticks == 400

    def test_the_fire_carries_every_event_that_formed_the_match(self) -> None:
        engine = MotifEngine([_sequence_motif()])
        dodge = make_event(t_ticks=0, verb=Verb.DODGE)
        strike = make_event(t_ticks=300, actor_turn=1, verb=Verb.STRIKE)

        engine.ingest(dodge)
        fire = engine.ingest(strike).fires[0]

        assert fire.event_ids == (dodge.id, strike.id)
        assert fire.event is strike

    def test_fires_and_hits_stay_in_step(self) -> None:
        engine = MotifEngine([_motif(), _sequence_motif()])

        result = engine.ingest(_matching_event())

        assert [(fire.actor, fire.motif_id) for fire in result.fires] == result.hits

    def test_a_crossing_event_reports_its_fire_too(self) -> None:
        engine = MotifEngine([_motif()])

        engine.ingest(_matching_event(t_ticks=0))
        result = engine.ingest(_matching_event(t_ticks=100))

        assert len(result.crossings) == 1
        assert len(result.fires) == 1


class TestObserverWindows:
    """R1: an event an NPC *watched* folds into that NPC's own windows too (D-NPC).

    An NPC runs the player's engine, so watching a pattern is how it learns one.
    Only an NPC does: a player or an enemy that merely watched folds nothing
    (#773, ``test_observed_events.py``). The acting actor's own path is
    untouched -- every test above ingests events with the default empty
    ``observers`` and still passes unmodified, which is the regression guard for
    that half.
    """

    def test_an_observed_event_folds_into_the_observers_own_motif_window(self) -> None:
        engine = MotifEngine([_motif()])

        engine.ingest(_matching_event(t_ticks=0, observers=["npc:1"]))

        assert _window_times(engine, "npc:1", MOTIF_ID) == [0]

    def test_an_observed_event_folds_into_the_observers_persisted_window(self) -> None:
        engine = MotifEngine([_motif()])

        engine.ingest(_matching_event(t_ticks=0, observers=["npc:1"]))

        assert [event.t_ticks for event in engine.actor_windows(["npc:1"])["npc:1"]] == [0]

    def test_an_observer_crosses_on_its_own_window_reaching_the_threshold(self) -> None:
        engine = MotifEngine([_motif()])

        engine.ingest(_matching_event(t_ticks=0, observers=["npc:1"]))
        result = engine.ingest(_matching_event(t_ticks=100, observers=["npc:1"]))

        crossed = {crossing.actor for crossing in result.crossings}
        assert crossed == {"player", "npc:1"}

    def test_an_observer_crossing_does_not_depend_on_the_actors_own_state(self) -> None:
        """The observer watched two, the actor acted one each -- only the observer crosses."""
        engine = MotifEngine([_motif()])

        engine.ingest(_matching_event(actor="player:1", t_ticks=0, observers=["npc:1"]))
        result = engine.ingest(_matching_event(actor="player:2", t_ticks=100, observers=["npc:1"]))

        assert [crossing.actor for crossing in result.crossings] == ["npc:1"]

    def test_an_observed_event_reports_the_observers_hit_as_well(self) -> None:
        engine = MotifEngine([_motif()])

        result = engine.ingest(_matching_event(observers=["npc:1"]))

        assert sorted(result.hits) == [("npc:1", MOTIF_ID), ("player", MOTIF_ID)]

    def test_an_event_that_matches_nothing_credits_no_observer(self) -> None:
        engine = MotifEngine([_motif()])

        result = engine.ingest(_non_matching_event(observers=["npc:1"]))

        assert result.hits == []
        assert result.crossings == []

    def test_an_observer_that_is_also_the_actor_is_folded_once(self) -> None:
        """A body cannot watch itself into a second window: the subjects are distinct."""
        engine = MotifEngine([_motif()])

        result = engine.ingest(_matching_event(actor="player", observers=["player"]))

        assert result.hits == [("player", MOTIF_ID)]
        assert _window_times(engine, "player", MOTIF_ID) == [0]

    def test_no_observers_leaves_exactly_one_window_open(self) -> None:
        """The regression guard, asserted directly: the empty case opens nothing extra."""
        engine = MotifEngine([_motif()])

        engine.ingest(_matching_event())

        assert list(engine._windows) == [("player", MOTIF_ID)]


class TestOutOfOrderWindowInsertion:
    """A reconnect can replay an older batch after a newer one already folded (#105)."""

    def test_ingest_inserts_a_late_older_event_at_its_t_ticks_position(self) -> None:
        engine = MotifEngine([_motif()])

        engine.ingest(_matching_event(t_ticks=200))
        engine.ingest(_matching_event(t_ticks=100))  # older, arrives second

        assert _window_times(engine, "player", MOTIF_ID) == [100, 200]

    def test_ingest_recomputes_the_cutoff_from_the_windows_true_newest_element(self) -> None:
        """The context motif reaches back no turns: the late turn-0 event is five turns behind the
        true newest (turn 5) and must be trimmed, even though it is the event that just folded."""
        engine = MotifEngine([_motif()])

        engine.ingest(_matching_event(t_ticks=2000, actor_turn=5))
        engine.ingest(_matching_event(t_ticks=100, actor_turn=0))

        assert _window_times(engine, "player", MOTIF_ID) == [2000]
