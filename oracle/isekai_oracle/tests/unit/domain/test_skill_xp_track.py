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
from isekai_oracle.domain.skill_xp_track import (
    Accrual,
    Consumed,
    SkillXpState,
    Skip,
    accrue,
    consume,
    dump,
    empty,
    load,
    load_for,
    open_offer,
)

STREAK = "streak"
FEINT = "feint"
THIRD = "third"
ACTOR = "player:1"
OFFER = "offer-1"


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


def test_accrue_only_reads_the_ordinal() -> None:
    state = _state(ordinal=3)
    accrue(state, STREAK, 1.0, 1)

    assert state["ordinal"] == 3


def test_accrue_leaves_an_open_offer_alone() -> None:
    state = _state(ordinal=2)
    open_offer(state, OFFER, 5)

    accrue(state, STREAK, 1.0, 1)

    assert state["offer"] == {"offer_id": OFFER, "required": 5}


def _with_offer(earned: int = 0, ordinal: int = 1, offer_id: str = OFFER, required: int = 5) -> SkillXpState:
    state = _state(earned=earned, ordinal=ordinal)
    state["offer"] = {"offer_id": offer_id, "required": required}
    return state


def test_a_well_formed_open_offer_is_read() -> None:
    raw: dict[str, object] = {
        "earned": 7,
        "ordinal": 2,
        "banked": {STREAK: 1.0},
        "offer": {"offer_id": OFFER, "required": 5},
    }

    assert load(raw) == {
        "earned": 7,
        "ordinal": 2,
        "banked": {STREAK: 1.0},
        "offer": {"offer_id": OFFER, "required": 5},
    }


def test_a_loaded_open_offer_is_a_copy() -> None:
    offer: dict[str, object] = {"offer_id": OFFER, "required": 5}
    loaded = load({"earned": 7, "ordinal": 2, "banked": {}, "offer": offer})

    assert loaded is not None
    loaded["offer"]["required"] = 9
    assert offer["required"] == 5


@pytest.mark.parametrize(
    "offer",
    [
        None,
        "offer-1",
        [],
        {},
        {"offer_id": "", "required": 5},
        {"offer_id": 7, "required": 5},
        {"offer_id": OFFER, "required": True},
        {"offer_id": OFFER, "required": 0},
        {"offer_id": OFFER, "required": 5.0},
        {"offer_id": OFFER, "required": MAX_INPUT + 1},
        {"offer_id": OFFER},
        {"required": 5},
        {"offer_id": OFFER, "required": 5, "extra": 1},
    ],
)
def test_a_malformed_open_offer_makes_the_state_unreadable(offer: object) -> None:
    assert load({"earned": 0, "ordinal": 1, "banked": {}, "offer": offer}) is None


def test_dump_round_trips_through_load() -> None:
    state = _with_offer(earned=4, ordinal=3)
    state["banked"][STREAK] = 1.5

    assert load(dump(state)) == state


def test_dump_leaves_the_offer_key_out_when_none_is_open() -> None:
    assert dump(_state(earned=4, banked={STREAK: 1.5})) == {"earned": 4, "ordinal": 1, "banked": {STREAK: 1.5}}


def test_dump_is_a_copy() -> None:
    state = _with_offer()
    dumped = dump(state)

    state["banked"][STREAK] = 1.0
    state["earned"] = 99
    assert dumped["banked"] == {}
    assert dumped["earned"] == 0


def test_the_first_open_stamps_the_record_and_reports_a_change() -> None:
    state = _state()

    assert open_offer(state, OFFER, 5) is True
    assert state["offer"] == {"offer_id": OFFER, "required": 5}


def test_a_repeat_open_of_the_same_offer_does_not_restamp() -> None:
    state = _with_offer(required=5)

    assert open_offer(state, OFFER, 9) is False
    assert state["offer"] == {"offer_id": OFFER, "required": 5}


def test_a_different_offer_replaces_the_record() -> None:
    state = _with_offer(offer_id="old", required=5)

    assert open_offer(state, OFFER, 9) is True
    assert state["offer"] == {"offer_id": OFFER, "required": 9}


def test_a_matching_offer_consumes_required_advances_the_ordinal_and_clears_the_record() -> None:
    state = _with_offer(earned=7, ordinal=1, required=5)

    assert consume(state, OFFER) == Consumed(taken=5, required=5)
    assert state == {"earned": 2, "ordinal": 2, "banked": {}}


def test_consuming_more_than_earned_clamps_at_zero_and_still_advances() -> None:
    state = _with_offer(earned=3, ordinal=1, required=5)

    assert consume(state, OFFER) == Consumed(taken=3, required=5)
    assert state["earned"] == 0
    assert state["ordinal"] == 2
    assert "offer" not in state


def test_a_mismatched_offer_consumes_nothing_and_leaves_the_state() -> None:
    state = _with_offer(earned=7, offer_id="other")
    before = dump(state)

    assert consume(state, OFFER) is None
    assert dump(state) == before


def test_no_open_offer_consumes_nothing() -> None:
    state = _state(earned=7)

    assert consume(state, OFFER) is None
    assert state == _state(earned=7)


def test_a_second_consume_of_the_same_offer_does_nothing() -> None:
    state = _with_offer(earned=9, required=5)
    consume(state, OFFER)
    after = dump(state)

    assert consume(state, OFFER) is None
    assert dump(state) == after


def test_the_ordinal_saturates_at_the_input_ceiling() -> None:
    state = _with_offer(ordinal=MAX_INPUT)

    assert consume(state, OFFER) is not None
    assert state["ordinal"] == MAX_INPUT
