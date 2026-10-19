"""Only an NPC folds an event it merely watched into its own windows (D-NPC, #773).

A player who stands within perception range of an enemy used to accrue that
enemy's strikes as if they were its own, which is how strike motifs came to
dominate every level-up offer. The evaluators only ever match one body's own
steps, so dropping watched events from a player's or an enemy's windows loses
no pattern the grammar can express. NPCs keep learning by watching.
"""

from __future__ import annotations

from isekai_oracle.contract.common import Verb
from isekai_oracle.motifs.compiler import CompiledMotif
from isekai_oracle.motifs.engine import MotifEngine
from isekai_oracle.motifs.loader import load_shipped_motifs
from isekai_oracle.tests.helpers.events import make_turn_event
from isekai_oracle.tests.helpers.motifs import frequency_motif

PLAYER = "player:1"
ENEMY = "enemy:hollow-1"
NPC = "npc:persona:1"
STRIKE_STREAK = "mined:strike_streak"


def _strike_streak() -> CompiledMotif:
    return frequency_motif(motif_id=STRIKE_STREAK, threshold=5, verb="strike", count=2)


def _engine() -> MotifEngine:
    return MotifEngine([*load_shipped_motifs(), _strike_streak()])


def test_a_player_watching_enemy_strikes_accrues_no_strike_frequency_score() -> None:
    engine = _engine()
    hits: list[tuple[str, str]] = []

    for turn in range(20):
        hits.extend(engine.ingest(make_turn_event(turn, actor=ENEMY, verb=Verb.STRIKE, observers=[PLAYER])).hits)

    assert not [pair for pair in hits if pair[0] == PLAYER]
    assert not [key for key in engine._tracker.snapshot() if key[0] == PLAYER]
    assert PLAYER not in engine._persist_windows
    assert (ENEMY, STRIKE_STREAK) in hits


def test_the_same_player_striking_for_themselves_still_accrues() -> None:
    engine = _engine()
    hits: list[tuple[str, str]] = []

    for turn in range(3):
        hits.extend(engine.ingest(make_turn_event(turn, actor=PLAYER, verb=Verb.STRIKE)).hits)

    assert (PLAYER, STRIKE_STREAK) in hits


def test_a_player_watching_an_enemy_dodge_then_strike_scores_no_sequence_hit() -> None:
    engine = MotifEngine(load_shipped_motifs())

    engine.ingest(make_turn_event(0, actor=ENEMY, verb=Verb.DODGE, observers=[PLAYER]))
    result = engine.ingest(make_turn_event(1, actor=ENEMY, verb=Verb.STRIKE, observers=[PLAYER]))

    assert (PLAYER, "dodge_then_strike") not in result.hits
    assert (ENEMY, "dodge_then_strike") in result.hits


def test_an_npc_still_learns_by_watching_a_frequency_pattern() -> None:
    engine = _engine()
    hits: list[tuple[str, str]] = []

    for turn in range(2):
        hits.extend(engine.ingest(make_turn_event(turn, actor=PLAYER, verb=Verb.STRIKE, observers=[NPC])).hits)

    assert (NPC, STRIKE_STREAK) in hits


def test_an_enemy_observer_is_not_given_the_event() -> None:
    engine = _engine()

    engine.ingest(make_turn_event(0, actor=PLAYER, verb=Verb.STRIKE, observers=[ENEMY]))

    assert not [key for key in engine._windows if key[0] == ENEMY]
    assert ENEMY not in engine._persist_windows


def test_a_player_who_only_watched_has_no_persisted_window() -> None:
    engine = _engine()

    for turn in range(43):
        engine.ingest(make_turn_event(turn, actor=ENEMY, verb=Verb.STRIKE, observers=[PLAYER]))

    assert PLAYER not in engine._persist_windows
