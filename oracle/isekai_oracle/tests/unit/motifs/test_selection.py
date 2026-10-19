"""Level-up offer selection: exclude what is held, one motif per primary verb, then fill by rank (#773).

Raw ``ORDER BY score DESC LIMIT 3`` let one verb's motifs take every slot of
the menu. The policy is pure, so ordering and diversity are tested here with no
database; the Postgres path is ``tests/integration/test_offer_service.py``.
"""

from __future__ import annotations

import random

import pytest

from isekai_oracle.contract.common import Verb
from isekai_oracle.contract.event import Event
from isekai_oracle.motifs.compiler import AnyMotif
from isekai_oracle.motifs.engine import MotifEngine
from isekai_oracle.motifs.loader import load_shipped_motifs, shipped_motif
from isekai_oracle.motifs.selection import primary_verb, select_candidates
from isekai_oracle.tests.helpers.events import make_ctx, make_turn_event
from isekai_oracle.tests.helpers.motifs import frequency_motif

PLAYER = "player:1"
ENEMY = "enemy:hollow-1"
LIMIT = 3

STRIKE_IDS = [f"mined:strike_{index}" for index in range(5)]


def _shipped() -> dict[str, AnyMotif]:
    return {compiled.motif.id: compiled.motif for compiled in load_shipped_motifs()}


def _with_strike_motifs(count: int = 5) -> dict[str, AnyMotif]:
    mined = {
        motif_id: frequency_motif(motif_id=motif_id, threshold=5, verb="strike", count=2).motif
        for motif_id in STRIKE_IDS[:count]
    }
    return {**_shipped(), **mined}


class TestPrimaryVerb:
    @pytest.mark.parametrize(
        ("motif_id", "verb"),
        [
            ("dodge_burst", Verb.DODGE),
            ("crowd_intimidate", Verb.INTIMIDATE),
            ("dodge_then_strike", Verb.DODGE),
            ("parry_then_strike", Verb.PARRY),
            ("deceive_after_soothe", Verb.SOOTHE),
        ],
    )
    def test_it_is_the_pattern_verb_or_the_first_steps(self, motif_id: str, verb: Verb) -> None:
        """Frequency and context name one verb; a sequence or social pattern leads with its first step."""
        assert primary_verb(shipped_motif(motif_id)) is verb


class TestDiversity:
    def test_it_picks_one_motif_per_primary_verb_ordered_by_score(self) -> None:
        scores = {
            **dict(zip(STRIKE_IDS, [30.0, 28.0, 26.0, 24.0, 22.0], strict=True)),
            "dodge_burst": 4.0,
            "parry_then_strike": 3.0,
        }

        picked = select_candidates(scores, _with_strike_motifs(), limit=LIMIT)

        assert picked == [(STRIKE_IDS[0], 30.0), ("dodge_burst", 4.0), ("parry_then_strike", 3.0)]

    def test_it_fills_remaining_slots_by_rank_when_only_one_verb_qualifies(self) -> None:
        scores = dict(zip(STRIKE_IDS, [30.0, 28.0, 26.0, 24.0, 22.0], strict=True))

        picked = select_candidates(scores, _with_strike_motifs(), limit=LIMIT)

        assert picked == [(STRIKE_IDS[0], 30.0), (STRIKE_IDS[1], 28.0), (STRIKE_IDS[2], 26.0)]

    def test_it_is_deterministic(self) -> None:
        scores = {
            "parry_then_strike": 5.0,
            "dodge_burst": 5.0,
            "crowd_intimidate": 5.0,
            "sneak_observe": 5.0,
            "dodge_low_hp": 5.0,
        }
        items = list(scores.items())
        random.Random(773).shuffle(items)

        picked = select_candidates(scores, _shipped(), limit=LIMIT)

        assert picked == [("crowd_intimidate", 5.0), ("dodge_burst", 5.0), ("parry_then_strike", 5.0)]
        assert select_candidates(dict(items), _shipped(), limit=LIMIT) == picked

    def test_excluded_motifs_are_never_returned(self) -> None:
        scores = {"dodge_then_strike": 9.0, "parry_then_strike": 7.0, "dodge_burst": 1.0}

        picked = select_candidates(scores, _shipped(), limit=LIMIT, excluded=frozenset({"dodge_then_strike"}))

        assert picked == [("parry_then_strike", 7.0), ("dodge_burst", 1.0)]

    def test_a_tracker_row_with_no_resolvable_motif_is_skipped(self) -> None:
        scores = {"mined:retired": 50.0, "dodge_burst": 2.0}

        picked = select_candidates(scores, _shipped(), limit=LIMIT)

        assert picked == [("dodge_burst", 2.0)]

    def test_no_rows_select_nothing(self) -> None:
        assert select_candidates({}, _shipped(), limit=LIMIT) == []


def _dodge_heavy_stream() -> list[Event]:
    """Forty enemy strikes the player watched, then the player's own twelve dodges and four strikes."""
    watched = [make_turn_event(turn, actor=ENEMY, verb=Verb.STRIKE, observers=[PLAYER]) for turn in range(40)]
    own = [
        make_turn_event(
            turn,
            actor=PLAYER,
            verb=Verb.DODGE,
            t_ticks=turn * 700 + 350,
            ctx=make_ctx(hp_pct=20.0 if turn % 3 == 0 else 80.0),
        )
        for turn in range(12)
    ]
    own += [make_turn_event(turn, actor=PLAYER, verb=Verb.STRIKE, t_ticks=turn * 700 + 350) for turn in range(12, 16)]
    return sorted([*watched, *own], key=lambda event: (event.t_ticks, event.id))


class TestADodgeHeavyPlayer:
    """The ticket's first test: a dodge-heavy player is offered a dodge motif."""

    def test_the_engine_and_the_selector_offer_a_dodge_motif(self) -> None:
        mined = [
            frequency_motif(motif_id=motif_id, threshold=5, verb="strike", count=2) for motif_id in STRIKE_IDS[:3]
        ]
        engine = MotifEngine([*load_shipped_motifs(), *mined])
        motifs = _with_strike_motifs(3)

        for event in _dodge_heavy_stream():
            engine.ingest(event)
        scores = {
            motif_id: score
            for (actor, motif_id), (score, _, _) in engine._tracker.snapshot().items()
            if actor == PLAYER
        }

        for motif_id in STRIKE_IDS[:3]:
            assert scores[motif_id] <= 4.0
        picked = [motif_id for motif_id, _ in select_candidates(scores, motifs, limit=LIMIT)]
        assert any(primary_verb(motifs[motif_id]) is not Verb.STRIKE for motif_id in picked)
        assert "dodge_burst" in picked

    def test_inflated_strike_rows_still_leave_room_for_a_dodge_motif(self) -> None:
        """Rows a polluted tracker already holds: raw top-3 would be all strike."""
        scores = {STRIKE_IDS[0]: 50.0, STRIKE_IDS[1]: 49.0, STRIKE_IDS[2]: 48.0, "dodge_burst": 5.0}

        picked = [motif_id for motif_id, _ in select_candidates(scores, _with_strike_motifs(3), limit=LIMIT)]

        assert sorted(scores, key=lambda motif_id: -scores[motif_id])[:LIMIT] == STRIKE_IDS[:3]
        assert "dodge_burst" in picked
