"""One body's skill XP state, folded from banked crossings (RFC 0017 A2, proposal D-SKILLXP).

Pure: no fixtures beyond ``monkeypatch`` for the bound. A new motif earns
``skill_xp_earned(floor)``; a strictly stronger score earns it again and raises
the best; an equal or lower score earns nothing. ``load`` reads an unreadable
value as ``None``, never as empty, and never raises.
"""

from __future__ import annotations

import math

import pytest

from isekai_oracle.domain import skill_xp_track
from isekai_oracle.domain.skill_xp import MAX_INPUT, skill_xp_earned
from isekai_oracle.domain.skill_xp_track import Accrual, SkillXpState, Skip, accrue, empty, load, load_for

STREAK = "streak"
FEINT = "feint"
THIRD = "third"
ACTOR = "player:1"


def _state(earned: int = 0, ordinal: int = 1, banked: dict[str, float] | None = None) -> SkillXpState:
    return {"earned": earned, "ordinal": ordinal, "banked": dict(banked or {})}


@pytest.mark.parametrize("raw", [None, {}])
def test_nothing_stored_is_the_empty_state(raw: object) -> None:
    assert load(raw) == {"earned": 0, "ordinal": 1, "banked": {}} == empty()


def test_a_well_formed_value_is_returned_as_a_copy() -> None:
    banked: dict[str, object] = {STREAK: 1.5, FEINT: 2}
    raw: dict[str, object] = {"earned": 4, "ordinal": 2, "banked": banked}

    loaded = load(raw)

    assert loaded == {"earned": 4, "ordinal": 2, "banked": {STREAK: 1.5, FEINT: 2.0}}
    assert loaded is not None
    loaded["banked"][THIRD] = 9.0
    assert THIRD not in banked


def test_the_empty_state_is_fresh_each_time() -> None:
    first = empty()
    first["banked"][STREAK] = 1.0

    assert empty()["banked"] == {}


@pytest.mark.parametrize(
    "raw",
    [
        "earned",
        [],
        7,
        {"earned": -1, "ordinal": 1, "banked": {}},
        {"earned": True, "ordinal": 1, "banked": {}},
        {"earned": "3", "ordinal": 1, "banked": {}},
        {"earned": 3.0, "ordinal": 1, "banked": {}},
        {"earned": MAX_INPUT + 1, "ordinal": 1, "banked": {}},
        {"earned": 0, "ordinal": 0, "banked": {}},
        {"earned": 0, "ordinal": True, "banked": {}},
        {"earned": 0, "ordinal": MAX_INPUT + 1, "banked": {}},
        {"earned": 0, "ordinal": 1, "banked": []},
        {"earned": 0, "ordinal": 1, "banked": {STREAK: True}},
        {"earned": 0, "ordinal": 1, "banked": {STREAK: "1.0"}},
        {"earned": 0, "ordinal": 1, "banked": {STREAK: math.inf}},
        {"earned": 0, "ordinal": 1, "banked": {STREAK: math.nan}},
        {"earned": 0, "ordinal": 1, "banked": {1: 1.0}},
        {"earned": 0, "ordinal": 1},
        {"earned": 0, "ordinal": 1, "banked": {}, "next": 1},
    ],
)
def test_an_unreadable_value_is_none_and_never_raises(raw: object) -> None:
    assert load(raw) is None


def test_a_stored_banked_larger_than_the_bound_is_unreadable(monkeypatch: pytest.MonkeyPatch) -> None:
    monkeypatch.setattr(skill_xp_track, "MAX_BANKED_MOTIFS", 2)

    assert load({"earned": 3, "ordinal": 1, "banked": {STREAK: 1.0, FEINT: 1.0, THIRD: 1.0}}) is None
    assert load({"earned": 2, "ordinal": 1, "banked": {STREAK: 1.0, FEINT: 1.0}}) is not None


@pytest.mark.parametrize("run_value", [None, [], "x", 3])
def test_a_run_value_that_is_not_an_object_is_unreadable(run_value: object) -> None:
    assert load_for(run_value, ACTOR) is None


def test_load_for_reads_one_actors_entry() -> None:
    run_value = {ACTOR: {"earned": 2, "ordinal": 1, "banked": {STREAK: 1.0}}, "player:2": {"earned": "x"}}

    assert load_for(run_value, ACTOR) == {"earned": 2, "ordinal": 1, "banked": {STREAK: 1.0}}
    assert load_for(run_value, "player:3") == empty()
    assert load_for(run_value, "player:2") is None


def test_a_new_motif_earns_the_floors_xp_and_records_the_score() -> None:
    state = empty()

    assert accrue(state, STREAK, 1.25, 3) == Accrual(skill_xp_earned(3), None)
    assert state == {"earned": 1, "ordinal": 1, "banked": {STREAK: 1.25}}


def test_a_new_motif_past_floor_fourteen_earns_more() -> None:
    state = empty()

    assert accrue(state, STREAK, 1.0, 16) == Accrual(2, None)
    assert state["earned"] == 2


def test_a_strictly_stronger_score_earns_again_and_raises_the_best() -> None:
    state = _state(earned=1, banked={STREAK: 1.0})

    assert accrue(state, STREAK, 1.5, 2) == Accrual(1, None)
    assert state["earned"] == 2
    assert state["banked"][STREAK] == 1.5


@pytest.mark.parametrize("score", [1.0, 0.5])
def test_an_equal_or_lower_score_earns_nothing_and_keeps_the_best(score: float) -> None:
    state = _state(earned=1, banked={STREAK: 1.0})

    assert accrue(state, STREAK, score, 2) == Accrual(0, None)
    assert state == _state(earned=1, banked={STREAK: 1.0})


def test_the_best_is_never_lowered_so_only_a_score_above_it_earns() -> None:
    state = empty()
    accrue(state, STREAK, 2.0, 1)
    accrue(state, STREAK, 1.0, 1)

    assert state["banked"][STREAK] == 2.0
    assert accrue(state, STREAK, 1.5, 1) == Accrual(0, None)
    assert accrue(state, STREAK, 2.5, 1) == Accrual(1, None)
    assert state == {"earned": 2, "ordinal": 1, "banked": {STREAK: 2.5}}


def test_earned_saturates_at_the_input_ceiling() -> None:
    state = _state(earned=MAX_INPUT)

    assert accrue(state, STREAK, 1.0, 1) == Accrual(0, None)
    assert state["earned"] == MAX_INPUT
    assert state["banked"] == {STREAK: 1.0}


def test_earned_saturates_part_way() -> None:
    state = _state(earned=MAX_INPUT - 1)

    assert accrue(state, STREAK, 1.0, 20) == Accrual(1, None)
    assert state["earned"] == MAX_INPUT


def test_at_the_bound_a_new_motif_is_skipped_and_a_known_one_still_earns(monkeypatch: pytest.MonkeyPatch) -> None:
    monkeypatch.setattr(skill_xp_track, "MAX_BANKED_MOTIFS", 2)
    state = empty()
    accrue(state, STREAK, 1.0, 1)
    accrue(state, FEINT, 1.0, 1)
    before = _state(earned=2, banked={STREAK: 1.0, FEINT: 1.0})

    assert accrue(state, THIRD, 9.0, 1) == Accrual(0, Skip.BANKED_BOUND)
    assert state == before
    assert accrue(state, THIRD, 9.0, 1) == Accrual(0, Skip.BANKED_BOUND)
    assert accrue(state, STREAK, 2.0, 1) == Accrual(1, None)
    assert state["banked"] == {STREAK: 2.0, FEINT: 1.0}


@pytest.mark.parametrize(
    ("score", "floor"),
    [(math.inf, 1), (-math.inf, 1), (math.nan, 1), (1.0, -1), (1.0, MAX_INPUT + 1), (True, 1), (1.0, True)],
)
def test_bad_input_earns_nothing_and_leaves_the_state(score: float, floor: int) -> None:
    state = _state(earned=1, banked={FEINT: 1.0})

    assert accrue(state, STREAK, score, floor) == Accrual(0, Skip.BAD_INPUT)
    assert state == _state(earned=1, banked={FEINT: 1.0})


def test_the_ordinal_is_only_read() -> None:
    state = _state(ordinal=3)
    accrue(state, STREAK, 1.0, 1)

    assert state["ordinal"] == 3
