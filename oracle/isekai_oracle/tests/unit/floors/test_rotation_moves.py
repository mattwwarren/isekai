"""The rotation grammar's validator, its stored codec and a floor's view of the moves (RFC 0010 A5, #533).

``validate_reply`` judges one model reply whole: anything outside the grammar,
over the budget of ``MOVE_BUDGET`` moves, naming a lineage the previous
run's record does not show killed on that floor, or leaning a floor the record
does not show shaped (D-LEAN in ARCHITECTURE.md)
refuses every move in it. Every contract fixture under
``contract/fixtures/rotation/`` is read here through ``doc_fixture``, so the
validator and the contract cannot disagree about which documents are moves.
"""

from __future__ import annotations

import dataclasses
import json
import logging

import pytest
from pydantic import JsonValue, ValidationError

from isekai_oracle.contract import common, validate
from isekai_oracle.contract.common import DamageType, Verb
from isekai_oracle.contract.floor import Ambient
from isekai_oracle.contract.rotation import (
    LEAN_INTENSITY_MAX,
    LEAN_INTENSITY_MIN,
    LEAN_RESILIENCE_MAX,
    LEAN_RESILIENCE_MIN,
    ROSTER_SHIFT_LIMIT,
    AddStanding,
    Answer,
    RosterMix,
    Rotation,
    RotationMove,
    StoredRotation,
)
from isekai_oracle.core.config import settings
from isekai_oracle.domain.run_record import PersonaKilled, VerbUsed
from isekai_oracle.floors import curves, rotation_moves
from isekai_oracle.floors.rotation_moves import (
    MOVE_BUDGET,
    NO_MOVES,
    FloorMoves,
    RefusalCode,
    StoredMoves,
    check_moves,
    dump_moves,
    floor_moves,
    load_moves,
    normalise_lineage,
    offered_moves_settled,
    record_lineages,
    record_shaped_floors,
    stored_answer,
    validate_reply,
)
from isekai_oracle.tests.helpers.contract_fixtures import doc_fixture, is_stored_only
from isekai_oracle.tests.helpers.logs import (
    capture_logs,
    logged_extra_fields,
    logged_list,
    logged_named,
    logged_number,
)
from isekai_oracle.tests.helpers.run_records import fold_facts, shaped

LINEAGES = {4: frozenset({"Oreni"})}
"""What the valid fixtures' ``add_standing`` needs: Oreni killed on floor 4."""

FULL = curves.PERSONAS_PER_DECADE_MAX
"""A decade's whole kin budget: the headroom of an admitted decade that drew no base persona (RFC 0019 A1)."""

SHAPED_FLOORS = frozenset({1, 2, 3})
"""What the valid fixtures' ``lean`` needs: the previous run shaped floors 1 to 3."""


def _offered(kind: str) -> list[str]:
    """The ``kind`` fixtures a model reply may carry: those with no stored-only op (RFC 0013 proposal D-ANSWER)."""
    return [
        path.name
        for path in validate.iter_fixtures("rotation", kind)
        if not is_stored_only(doc_fixture("rotation", kind, path.name))
    ]


VALID_FIXTURES = _offered("valid")

INVALID_CODES = {
    "01_shift_above_clamp.json": RefusalCode.PARAMETER_OUTSIDE_CLAMP,
    "02_shift_below_clamp.json": RefusalCode.PARAMETER_OUTSIDE_CLAMP,
    "03_op_outside_the_enum.json": RefusalCode.OP_OUTSIDE_ENUM,
    "04_op_missing.json": RefusalCode.OP_OUTSIDE_ENUM,
    "05_extra_property_on_move.json": RefusalCode.EXTRA_PROPERTY,
    "06_extra_top_level_property.json": RefusalCode.EXTRA_PROPERTY,
    "07_moves_missing.json": RefusalCode.MALFORMED_MOVE,
    "08_roster_mix_missing_shift.json": RefusalCode.MALFORMED_MOVE,
    "09_add_standing_missing_lineage.json": RefusalCode.MALFORMED_MOVE,
    "10_add_standing_lineage_too_long.json": RefusalCode.PARAMETER_OUTSIDE_CLAMP,
    "11_add_standing_lineage_empty.json": RefusalCode.PARAMETER_OUTSIDE_CLAMP,
    "12_negative_floor.json": RefusalCode.PARAMETER_OUTSIDE_CLAMP,
    "13_shift_not_a_number.json": RefusalCode.MALFORMED_MOVE,
    "14_lean_ambient_type_outside_vocabulary.json": RefusalCode.AMBIENT_OUTSIDE_VOCABULARY,
    "15_lean_intensity_above_clamp.json": RefusalCode.INTENSITY_OUTSIDE_CLAMP,
    "16_lean_intensity_below_clamp.json": RefusalCode.INTENSITY_OUTSIDE_CLAMP,
    "17_lean_resilience_above_clamp.json": RefusalCode.RESILIENCE_OUTSIDE_CLAMP,
    "18_lean_resilience_below_clamp.json": RefusalCode.RESILIENCE_OUTSIDE_CLAMP,
    "19_lean_with_neither_field.json": RefusalCode.MALFORMED_MOVE,
    "20_lean_ambient_partial.json": RefusalCode.MALFORMED_MOVE,
    "21_lean_ambient_extra_key.json": RefusalCode.EXTRA_PROPERTY,
    "22_lean_resilience_null.json": RefusalCode.MALFORMED_MOVE,
    "23_lean_intensity_not_a_whole_number.json": RefusalCode.MALFORMED_MOVE,
}

MESSAGES = {
    RefusalCode.UNREADABLE: "The reply is not one JSON object.",
    RefusalCode.OVER_BUDGET: f"The reply carries more than {MOVE_BUDGET} moves.",
    RefusalCode.OP_OUTSIDE_ENUM: "A move names an op the grammar does not have.",
    RefusalCode.EXTRA_PROPERTY: "The reply or a move carries a key the grammar does not have.",
    RefusalCode.PARAMETER_OUTSIDE_CLAMP: "A move carries a value outside its clamp.",
    RefusalCode.MALFORMED_MOVE: "The reply or a move is missing a field or carries one of the wrong type.",
    RefusalCode.UNKNOWN_LINEAGE: "An add_standing names nobody the record shows killed on its floor.",
    RefusalCode.AMBIENT_OUTSIDE_VOCABULARY: "A lean names an ambient type the vocabulary does not offer.",
    RefusalCode.INTENSITY_OUTSIDE_CLAMP: "A lean carries an ambient intensity outside 1 to 40.",
    RefusalCode.RESILIENCE_OUTSIDE_CLAMP: "A lean carries a resilience outside 0 to 70.",
    RefusalCode.LEAN_FLOOR_NOT_SHAPED: "A lean names a floor the record does not show shaped.",
    RefusalCode.DUPLICATE_LEAN: "Two leans name the same floor.",
}

ROSTER: dict[str, JsonValue] = {"op": "roster_mix", "floor": 3, "shift": 0.1}
STANDING: dict[str, JsonValue] = {"op": "add_standing", "floor": 4, "lineage": "Oreni"}
LEAN: dict[str, JsonValue] = {
    "op": "lean",
    "floor": 2,
    "ambient": {"damage_type": "heat", "intensity": 20},
    "resilience": 30,
}


def _reply(document: JsonValue) -> str:
    return json.dumps(document)


def _codes(
    raw: str, lineages: dict[int, frozenset[str]] | None = None, shaped_floors: frozenset[int] = SHAPED_FLOORS
) -> list[RefusalCode]:
    verdict = validate_reply(raw, lineages=LINEAGES if lineages is None else lineages, shaped_floors=shaped_floors)
    return [refusal.code for refusal in verdict.refusals]


def _lean(floor: int = 2, damage_type: str = "heat", intensity: int = 20) -> dict[str, JsonValue]:
    return {"op": "lean", "floor": floor, "ambient": {"damage_type": damage_type, "intensity": intensity}}


class TestTheContractFixtures:
    @pytest.mark.parametrize("name", VALID_FIXTURES)
    def test_every_valid_fixture_is_accepted(self, name: str) -> None:
        document = doc_fixture("rotation", "valid", name)

        verdict = validate_reply(_reply(document), lineages=LINEAGES, shaped_floors=SHAPED_FLOORS)

        assert verdict.refusals == []
        assert verdict.accepted == Rotation.model_validate(document)

    def test_every_invalid_fixture_has_a_code(self) -> None:
        assert sorted(INVALID_CODES) == _offered("invalid")

    @pytest.mark.parametrize(("name", "code"), sorted(INVALID_CODES.items()))
    def test_every_invalid_fixture_is_refused_whole_with_its_code(self, name: str, code: RefusalCode) -> None:
        verdict = validate_reply(
            _reply(doc_fixture("rotation", "invalid", name)), lineages=LINEAGES, shaped_floors=SHAPED_FLOORS
        )

        assert verdict.accepted is None
        assert [refusal.code for refusal in verdict.refusals] == [code]


class TestOneRuleForMoves:
    @pytest.mark.parametrize("moves", [None, "two moves", {"op": "roster_mix"}], ids=["null", "string", "object"])
    def test_moves_that_are_not_a_list_are_a_malformed_move(self, moves: JsonValue) -> None:
        verdict = validate_reply(_reply({"moves": moves}), lineages=LINEAGES)

        assert verdict.accepted is None
        [refusal] = verdict.refusals
        assert (refusal.code, refusal.path) == (RefusalCode.MALFORMED_MOVE, "moves")

    @pytest.mark.parametrize(
        "raw",
        ["I would rather not.", "[]", '"x"', "{not json at all}"],
        ids=["prose", "array", "string", "broken-object"],
    )
    def test_text_that_is_no_json_object_is_unreadable(self, raw: str) -> None:
        verdict = validate_reply(raw, lineages=LINEAGES)

        assert verdict.accepted is None
        [refusal] = verdict.refusals
        assert (refusal.code, refusal.path) == (RefusalCode.UNREADABLE, "")

    def test_a_bare_one_move_array_slices_to_an_object_with_no_moves(self) -> None:
        """``strip_wrapper`` keeps the braces' span, so ``[{...}]`` reads as the move object: no ``moves`` key."""
        assert _codes(_reply([ROSTER])) == [RefusalCode.MALFORMED_MOVE]

    @pytest.mark.parametrize(
        "raw",
        [
            f"Here are the moves:\n```json\n{_reply({'moves': [ROSTER]})}\n```",
            f"The stair grew. {_reply({'moves': [ROSTER]})} That is all.",
        ],
        ids=["fenced", "prose-wrapped"],
    )
    def test_a_fenced_or_prose_wrapped_reply_is_parsed(self, raw: str) -> None:
        verdict = validate_reply(raw, lineages=LINEAGES)

        assert verdict.refusals == []
        assert verdict.accepted == Rotation.model_validate({"moves": [ROSTER]})

    def test_a_refusal_path_is_pydantics_location_with_the_tag(self) -> None:
        verdict = validate_reply(_reply({"moves": [ROSTER, {**ROSTER, "shift": 0.3}]}), lineages=LINEAGES)

        [refusal] = verdict.refusals
        assert refusal.path == "moves.1.roster_mix.shift"

    def test_a_union_tag_refusal_is_addressed_to_the_move(self) -> None:
        verdict = validate_reply(_reply({"moves": [{"op": "add_room", "floor": 3}]}), lineages=LINEAGES)

        [refusal] = verdict.refusals
        assert (refusal.code, refusal.path) == (RefusalCode.OP_OUTSIDE_ENUM, "moves.0")


class TestTheBudget:
    def test_the_budget_is_two(self) -> None:
        assert MOVE_BUDGET == 2

    def test_two_valid_moves_are_accepted(self) -> None:
        verdict = validate_reply(_reply({"moves": [ROSTER, STANDING]}), lineages=LINEAGES)

        assert verdict.refusals == []
        assert verdict.accepted is not None
        assert len(verdict.accepted.moves) == MOVE_BUDGET

    def test_a_third_move_is_over_budget_even_when_each_is_valid(self) -> None:
        verdict = validate_reply(_reply({"moves": [ROSTER, STANDING, ROSTER]}), lineages=LINEAGES)

        assert verdict.accepted is None
        [refusal] = verdict.refusals
        assert (refusal.code, refusal.path) == (RefusalCode.OVER_BUDGET, "moves")

    def test_the_budget_does_not_short_circuit_and_leads(self) -> None:
        bad: dict[str, JsonValue] = {"op": "add_room", "floor": 3}

        assert _codes(_reply({"moves": [ROSTER, STANDING, bad]})) == [
            RefusalCode.OVER_BUDGET,
            RefusalCode.OP_OUTSIDE_ENUM,
        ]

    def test_over_budget_is_listed_once_beside_an_unknown_lineage(self) -> None:
        stranger = {**STANDING, "lineage": "Nobody"}

        assert _codes(_reply({"moves": [ROSTER, ROSTER, stranger]})) == [
            RefusalCode.OVER_BUDGET,
            RefusalCode.UNKNOWN_LINEAGE,
        ]


class TestTheLineage:
    def test_a_lineage_killed_on_another_floor_is_unknown(self) -> None:
        assert _codes(_reply({"moves": [STANDING]}), {3: frozenset({"Oreni"})}) == [RefusalCode.UNKNOWN_LINEAGE]

    def test_a_lineage_never_killed_is_unknown(self) -> None:
        assert _codes(_reply({"moves": [{**STANDING, "lineage": "Mara"}]})) == [RefusalCode.UNKNOWN_LINEAGE]

    def test_a_killed_entry_with_no_name_matches_nothing(self) -> None:
        record = fold_facts([PersonaKilled(floor=4, persona_id="persona:4:0", name=None, killer="Old Tam")])

        assert record_lineages(record) == {4: frozenset()}
        assert _codes(_reply({"moves": [STANDING]}), record_lineages(record)) == [RefusalCode.UNKNOWN_LINEAGE]

    def test_a_lineage_that_normalises_to_empty_is_unknown(self) -> None:
        assert _codes(_reply({"moves": [{**STANDING, "lineage": "   "}]})) == [RefusalCode.UNKNOWN_LINEAGE]

    def test_a_padded_lineage_matches_the_record_name(self) -> None:
        verdict = validate_reply(_reply({"moves": [{**STANDING, "lineage": "  Oreni  "}]}), lineages=LINEAGES)

        assert verdict.refusals == []

    def test_the_unknown_lineage_is_addressed_to_its_move(self) -> None:
        verdict = validate_reply(_reply({"moves": [ROSTER, {**STANDING, "lineage": "Mara"}]}), lineages=LINEAGES)

        [refusal] = verdict.refusals
        assert refusal.path == "moves.1.lineage"

    def test_normalising_collapses_every_run_of_whitespace(self) -> None:
        assert normalise_lineage("  Old \n Tam ") == "Old Tam"


class TestTheRejectionLog:
    def test_one_warning_per_refused_reply_with_counts_only(self) -> None:
        raw = _reply({"moves": [ROSTER, STANDING, {"op": "add_room", "floor": 3, "secret": "SENTINEL-TEXT"}]})

        with capture_logs(rotation_moves.LOGGER) as records:
            validate_reply(raw, lineages=LINEAGES)

        [rejected] = logged_named(records, "rotation_rejected")
        assert rejected.levelno == logging.WARNING
        assert logged_extra_fields(rejected) == {"codes", "move_count", "length"}
        assert logged_list(rejected, "codes") == ["over_budget", "op_outside_enum"]
        assert logged_number(rejected, "move_count") == 3
        assert logged_number(rejected, "length") == len(raw)
        assert "SENTINEL-TEXT" not in repr(rejected.__dict__)

    def test_distinct_codes_are_listed_once_in_order(self) -> None:
        raw = _reply({"moves": [{**ROSTER, "shift": 0.9}, {**ROSTER, "shift": -0.9}]})

        with capture_logs(rotation_moves.LOGGER) as records:
            verdict = validate_reply(raw, lineages=LINEAGES)

        assert len(verdict.refusals) == 2
        [rejected] = logged_named(records, "rotation_rejected")
        assert logged_list(rejected, "codes") == ["parameter_outside_clamp"]

    def test_an_unreadable_reply_counts_no_moves(self) -> None:
        with capture_logs(rotation_moves.LOGGER) as records:
            validate_reply("no", lineages=LINEAGES)

        [rejected] = logged_named(records, "rotation_rejected")
        assert logged_number(rejected, "move_count") == 0

    def test_an_accepted_reply_logs_nothing(self) -> None:
        with capture_logs(rotation_moves.LOGGER, logging.DEBUG) as records:
            validate_reply(_reply({"moves": [ROSTER]}), lineages=LINEAGES)

        assert records == []

    def test_check_moves_logs_nothing(self) -> None:
        moves = Rotation.model_validate({"moves": [ROSTER, ROSTER, {**STANDING, "lineage": "Mara"}]}).moves

        with capture_logs(rotation_moves.LOGGER, logging.DEBUG) as records:
            refusals = check_moves(moves, LINEAGES)

        assert [refusal.code for refusal in refusals] == [RefusalCode.OVER_BUDGET, RefusalCode.UNKNOWN_LINEAGE]
        assert records == []


class TestTheRefusalShape:
    @pytest.mark.parametrize("code", list(RefusalCode))
    def test_every_code_has_a_fixed_sentence(self, code: RefusalCode) -> None:
        assert rotation_moves.REFUSAL_MESSAGES[code] == MESSAGES[code]

    def test_as_json_is_code_path_and_the_fixed_sentence_never_pydantics(self) -> None:
        raw = _reply({"moves": [{**ROSTER, "shift": 0.9}]})

        [refusal] = validate_reply(raw, lineages=LINEAGES).refusals

        assert refusal.as_json() == {
            "code": "parameter_outside_clamp",
            "path": "moves.0.roster_mix.shift",
            "message": MESSAGES[RefusalCode.PARAMETER_OUTSIDE_CLAMP],
        }
        assert "0.9" not in json.dumps(refusal.as_json())


class TestRecordLineages:
    def test_killed_names_are_read_per_floor(self) -> None:
        record = fold_facts(
            [
                VerbUsed(floor=2, verb=Verb.PERSUADE, break_state=None),
                PersonaKilled(floor=3, persona_id="persona:3:0", name="Mara", killer="Old Tam"),
                PersonaKilled(floor=3, persona_id="persona:3:1", name="Oreni", killer="player"),
                PersonaKilled(floor=5, persona_id="persona:5:0", name="Hesk", killer="player"),
            ]
        )

        assert record_lineages(record) == {
            2: frozenset(),
            3: frozenset({"Mara", "Oreni"}),
            5: frozenset({"Hesk"}),
        }


def _moves(*documents: dict[str, JsonValue]) -> list[RotationMove]:
    return StoredRotation.model_validate({"moves": list(documents)}).moves


class TestTheStoredCodec:
    def test_dump_then_load_round_trips(self) -> None:
        moves = _moves(ROSTER, STANDING)

        loaded = load_moves(dump_moves(1, moves))

        assert loaded == StoredMoves(rotation=1, moves=moves)
        assert json.loads(dump_moves(1, moves)) == {"rotation": 1, "moves": [ROSTER, STANDING]}

    @pytest.mark.parametrize(
        "stored",
        ["not json", json.dumps({"rotation": 1}), json.dumps({"rotation": 1, "moves": None})],
        ids=["non-json", "no-moves", "null-moves"],
    )
    def test_an_unreadable_value_raises_validation_error(self, stored: str) -> None:
        with pytest.raises(ValidationError):
            load_moves(stored)

    def test_a_three_move_stored_object_loads_and_check_moves_refuses_it(self) -> None:
        """No ``maxItems`` on the stored shape: the budget is ``check_moves``' to enforce (R6)."""
        loaded = load_moves(json.dumps({"rotation": 1, "moves": [ROSTER, ROSTER, ROSTER]}))

        assert len(loaded.moves) == MOVE_BUDGET + 1
        assert [refusal.code for refusal in check_moves(loaded.moves, LINEAGES)] == [RefusalCode.OVER_BUDGET]


class TestAFloorsView:
    def test_shifts_on_one_floor_sum_and_clamp(self) -> None:
        moves = _moves({**ROSTER, "shift": 0.2}, {**ROSTER, "shift": 0.2})

        assert floor_moves(moves, 3, kin_headroom=FULL) == FloorMoves(shift=ROSTER_SHIFT_LIMIT)

    def test_a_negative_sum_clamps_at_the_lower_edge(self) -> None:
        moves = _moves({**ROSTER, "shift": -0.2}, {**ROSTER, "shift": -0.2})

        assert floor_moves(moves, 3, kin_headroom=FULL) == FloorMoves(shift=-ROSTER_SHIFT_LIMIT)

    def test_moves_for_another_floor_are_not_this_floors(self) -> None:
        assert floor_moves(_moves(ROSTER, STANDING), 2, kin_headroom=FULL) == NO_MOVES

    def test_lineages_are_normalised_and_kept_in_move_order(self) -> None:
        moves = _moves({**STANDING, "lineage": "  Oreni "}, {**STANDING, "lineage": "Old  Tam"})

        assert floor_moves(moves, 4, kin_headroom=FULL) == FloorMoves(lineages=("Oreni", "Old Tam"))

    def test_each_move_keeps_its_own_floor(self) -> None:
        moves = _moves(ROSTER, STANDING)

        assert floor_moves(moves, 3, kin_headroom=FULL) == FloorMoves(shift=0.1)
        assert floor_moves(moves, 4, kin_headroom=FULL) == FloorMoves(lineages=("Oreni",))
        assert isinstance(moves[0], RosterMix)
        assert isinstance(moves[1], AddStanding)

    def test_a_lean_gives_its_floor_an_ambient_and_a_resilience(self) -> None:
        moves = _moves(LEAN)

        assert floor_moves(moves, 2, kin_headroom=FULL) == FloorMoves(
            ambient=Ambient(damage_type=DamageType.HEAT, intensity=20), resilience=30
        )

    def test_a_resilience_only_lean_leaves_the_ambient_unset(self) -> None:
        moves = _moves({"op": "lean", "floor": 2, "resilience": 0})

        assert floor_moves(moves, 2, kin_headroom=FULL) == FloorMoves(resilience=0)
        assert floor_moves(moves, 2, kin_headroom=FULL) != NO_MOVES

    def test_a_floor_no_lean_names_is_no_moves(self) -> None:
        assert floor_moves(_moves(LEAN), 3, kin_headroom=FULL) == NO_MOVES
        assert FloorMoves() == NO_MOVES

    def test_a_lean_only_floor_is_not_no_moves(self) -> None:
        assert floor_moves(_moves(_lean()), 2, kin_headroom=FULL) != NO_MOVES

    def test_a_lean_and_a_roster_mix_on_one_floor_act_independently(self) -> None:
        moves = _moves(_lean(floor=3), ROSTER)

        assert floor_moves(moves, 3, kin_headroom=FULL) == FloorMoves(
            shift=0.1, ambient=Ambient(damage_type=DamageType.HEAT, intensity=20)
        )


def _kin(floor: int, lineage: str = "Oreni") -> dict[str, JsonValue]:
    return {"op": "add_standing", "floor": floor, "lineage": lineage}


class TestKinSpendsFromTheDecadeBudget:
    """RFC 0019 A1: a decade's kin take only its remaining headroom, in stored order; the rest are dropped and counted."""

    def test_with_one_left_the_first_stored_kin_keeps_its_lineage_and_the_second_is_dropped(self) -> None:
        moves = _moves(_kin(3), _kin(7, "Old Tam"))

        assert floor_moves(moves, 3, kin_headroom=1) == FloorMoves(lineages=("Oreni",))
        assert floor_moves(moves, 7, kin_headroom=1) == FloorMoves(kin_dropped=1)

    def test_with_none_left_every_kin_is_dropped(self) -> None:
        moves = _moves(_kin(3), _kin(7, "Old Tam"))

        assert floor_moves(moves, 3, kin_headroom=0) == FloorMoves(kin_dropped=1)
        assert floor_moves(moves, 7, kin_headroom=0) == FloorMoves(kin_dropped=1)
        assert floor_moves(moves, 3, kin_headroom=0) != NO_MOVES

    def test_with_two_left_both_kin_are_kept(self) -> None:
        moves = _moves(_kin(3), _kin(7, "Old Tam"))

        assert floor_moves(moves, 3, kin_headroom=2) == FloorMoves(lineages=("Oreni",))
        assert floor_moves(moves, 7, kin_headroom=2) == FloorMoves(lineages=("Old Tam",))

    def test_another_decades_kin_do_not_spend_this_decades_headroom(self) -> None:
        moves = _moves(_kin(13), _kin(3, "Old Tam"))

        assert floor_moves(moves, 3, kin_headroom=1) == FloorMoves(lineages=("Old Tam",))
        assert floor_moves(moves, 13, kin_headroom=1) == FloorMoves(lineages=("Oreni",))

    def test_the_kept_kin_do_not_depend_on_which_floor_is_asked_first(self) -> None:
        moves = _moves(_kin(3), _kin(7, "Old Tam"))

        later_first = [floor_moves(moves, floor, kin_headroom=1) for floor in (7, 3)]
        earlier_first = [floor_moves(moves, floor, kin_headroom=1) for floor in (3, 7)]

        assert later_first == earlier_first[::-1]

    def test_two_kin_on_one_floor_with_one_left_keep_the_first(self) -> None:
        moves = _moves(_kin(3), _kin(3, "Old Tam"))

        assert floor_moves(moves, 3, kin_headroom=1) == FloorMoves(lineages=("Oreni",), kin_dropped=1)

    def test_a_shift_a_lean_and_the_answer_are_not_spent(self) -> None:
        moves = _moves(ROSTER, _lean(floor=3), _kin(3), ANSWER)

        assert floor_moves(moves, 3, kin_headroom=0) == FloorMoves(
            shift=0.1,
            ambient=Ambient(damage_type=DamageType.HEAT, intensity=20),
            answer=Answer.model_validate(ANSWER),
            kin_dropped=1,
        )


class TestTheLeanRefusals:
    """D-LEAN (ARCHITECTURE.md): five codes of its own, each refusing the reply whole."""

    @pytest.mark.parametrize("damage_type", ["dark", "light"])
    def test_a_reserved_type_is_outside_the_vocabulary(self, damage_type: str) -> None:
        verdict = validate_reply(
            _reply({"moves": [_lean(damage_type=damage_type)]}), lineages=LINEAGES, shaped_floors=SHAPED_FLOORS
        )

        assert verdict.accepted is None
        [refusal] = verdict.refusals
        assert (refusal.code, refusal.path) == (RefusalCode.AMBIENT_OUTSIDE_VOCABULARY, "moves.0.ambient.damage_type")

    def test_a_type_outside_the_contract_is_outside_the_vocabulary(self) -> None:
        verdict = validate_reply(
            _reply({"moves": [_lean(damage_type="fire")]}), lineages=LINEAGES, shaped_floors=SHAPED_FLOORS
        )

        [refusal] = verdict.refusals
        assert (refusal.code, refusal.path) == (
            RefusalCode.AMBIENT_OUTSIDE_VOCABULARY,
            "moves.0.lean.ambient.damage_type",
        )

    @pytest.mark.parametrize(
        "intensity",
        [LEAN_INTENSITY_MIN - 1, LEAN_INTENSITY_MAX + 1, common.WORLD_SCALE_MAX, common.WORLD_SCALE_MAX + 1],
    )
    def test_an_intensity_outside_the_clamp_is_its_own_code(self, intensity: int) -> None:
        """Between the clamp and S4's bound, or past S4's bound, a lean's intensity is this code, never S4's."""
        verdict = validate_reply(
            _reply({"moves": [_lean(intensity=intensity)]}), lineages=LINEAGES, shaped_floors=SHAPED_FLOORS
        )

        [refusal] = verdict.refusals
        assert (refusal.code, refusal.path) == (RefusalCode.INTENSITY_OUTSIDE_CLAMP, "moves.0.lean.ambient.intensity")

    @pytest.mark.parametrize(
        "resilience", [LEAN_RESILIENCE_MIN - 1, LEAN_RESILIENCE_MAX + 1, common.WORLD_SCALE_MAX + 1]
    )
    def test_a_resilience_outside_the_clamp_is_its_own_code(self, resilience: int) -> None:
        document: JsonValue = {"moves": [{"op": "lean", "floor": 2, "resilience": resilience}]}

        verdict = validate_reply(_reply(document), lineages=LINEAGES, shaped_floors=SHAPED_FLOORS)

        [refusal] = verdict.refusals
        assert (refusal.code, refusal.path) == (RefusalCode.RESILIENCE_OUTSIDE_CLAMP, "moves.0.lean.resilience")

    def test_a_shift_outside_its_clamp_keeps_the_old_code(self) -> None:
        """The lean's mapping is keyed by its own paths, so a ``roster_mix`` still says ``parameter_outside_clamp``."""
        assert _codes(_reply({"moves": [{**ROSTER, "shift": 0.3}]})) == [RefusalCode.PARAMETER_OUTSIDE_CLAMP]

    @pytest.mark.parametrize(
        "lean",
        [
            {"op": "lean", "floor": 2},
            {"op": "lean", "floor": 2, "resilience": None},
            {"op": "lean", "floor": 2, "ambient": None},
            {"op": "lean", "floor": 2, "ambient": {"damage_type": "heat"}},
            {"op": "lean", "floor": 2, "ambient": {"damage_type": "heat", "intensity": "10"}},
            {"op": "lean", "floor": 2, "resilience": True},
        ],
        ids=["neither", "null-resilience", "null-ambient", "partial-ambient", "string-intensity", "bool-resilience"],
    )
    def test_a_lean_missing_a_half_or_carrying_the_wrong_type_is_malformed(self, lean: dict[str, JsonValue]) -> None:
        assert _codes(_reply({"moves": [lean]})) == [RefusalCode.MALFORMED_MOVE]

    def test_an_extra_key_on_the_ambient_is_an_extra_property(self) -> None:
        lean: JsonValue = {"op": "lean", "floor": 2, "ambient": {"damage_type": "heat", "intensity": 5, "radius": 2}}

        assert _codes(_reply({"moves": [lean]})) == [RefusalCode.EXTRA_PROPERTY]

    def test_a_record_that_shaped_nothing_refuses_every_lean(self) -> None:
        verdict = validate_reply(
            _reply({"moves": [_lean(floor=1), _lean(floor=2)]}), lineages=LINEAGES, shaped_floors=frozenset()
        )

        assert verdict.accepted is None
        assert [(refusal.code, refusal.path) for refusal in verdict.refusals] == [
            (RefusalCode.LEAN_FLOOR_NOT_SHAPED, "moves.0.floor"),
            (RefusalCode.LEAN_FLOOR_NOT_SHAPED, "moves.1.floor"),
        ]

    def test_with_no_shaped_floors_given_a_lean_is_refused(self) -> None:
        """The default is fail-closed: a caller that passes no shaped floors has a record that shaped nothing."""
        verdict = validate_reply(_reply({"moves": [_lean()]}), lineages=LINEAGES)

        assert [refusal.code for refusal in verdict.refusals] == [RefusalCode.LEAN_FLOOR_NOT_SHAPED]

    def test_a_lean_on_a_floor_the_record_did_not_shape_is_refused(self) -> None:
        assert _codes(_reply({"moves": [_lean(floor=5)]})) == [RefusalCode.LEAN_FLOOR_NOT_SHAPED]

    def test_two_leans_on_one_floor_are_a_duplicate(self) -> None:
        verdict = validate_reply(
            _reply({"moves": [_lean(), {"op": "lean", "floor": 2, "resilience": 5}]}),
            lineages=LINEAGES,
            shaped_floors=SHAPED_FLOORS,
        )

        assert verdict.accepted is None
        [refusal] = verdict.refusals
        assert (refusal.code, refusal.path) == (RefusalCode.DUPLICATE_LEAN, "moves.1.floor")

    def test_leans_on_two_floors_are_accepted(self) -> None:
        verdict = validate_reply(
            _reply({"moves": [_lean(floor=1), _lean(floor=3)]}), lineages=LINEAGES, shaped_floors=SHAPED_FLOORS
        )

        assert verdict.refusals == []
        assert verdict.accepted is not None

    def test_a_lean_beside_a_roster_mix_on_its_floor_is_accepted(self) -> None:
        assert _codes(_reply({"moves": [_lean(floor=3), ROSTER]})) == []

    def test_over_budget_leads_and_does_not_stop_the_lean_checks(self) -> None:
        moves: list[JsonValue] = [_lean(floor=1), _lean(floor=5), _lean(floor=1)]

        assert _codes(_reply({"moves": moves})) == [
            RefusalCode.OVER_BUDGET,
            RefusalCode.LEAN_FLOOR_NOT_SHAPED,
            RefusalCode.DUPLICATE_LEAN,
        ]

    def test_an_unknown_lineage_is_listed_before_a_lean_refusal(self) -> None:
        moves: list[JsonValue] = [_lean(floor=7), {**STANDING, "lineage": "Mara"}]

        assert _codes(_reply({"moves": moves})) == [RefusalCode.UNKNOWN_LINEAGE, RefusalCode.LEAN_FLOOR_NOT_SHAPED]

    def test_distinct_codes_are_logged_once_in_order_with_counts_only(self) -> None:
        raw = _reply({"moves": [_lean(floor=9, damage_type="dark"), _lean(floor=9)]})

        with capture_logs(rotation_moves.LOGGER) as records:
            verdict = validate_reply(raw, lineages=LINEAGES, shaped_floors=SHAPED_FLOORS)

        assert [refusal.code for refusal in verdict.refusals] == [
            RefusalCode.AMBIENT_OUTSIDE_VOCABULARY,
            RefusalCode.LEAN_FLOOR_NOT_SHAPED,
            RefusalCode.LEAN_FLOOR_NOT_SHAPED,
            RefusalCode.DUPLICATE_LEAN,
        ]
        [rejected] = logged_named(records, "rotation_rejected")
        assert logged_extra_fields(rejected) == {"codes", "move_count", "length"}
        assert logged_list(rejected, "codes") == [
            "ambient_outside_vocabulary",
            "lean_floor_not_shaped",
            "duplicate_lean",
        ]
        assert logged_number(rejected, "move_count") == 2
        assert "dark" not in repr(rejected.__dict__)

    def test_the_refusal_is_the_fixed_sentence_never_what_the_model_wrote(self) -> None:
        raw = _reply({"moves": [_lean(intensity=77)]})

        [refusal] = validate_reply(raw, lineages=LINEAGES, shaped_floors=SHAPED_FLOORS).refusals

        assert refusal.as_json() == {
            "code": "intensity_outside_clamp",
            "path": "moves.0.lean.ambient.intensity",
            "message": MESSAGES[RefusalCode.INTENSITY_OUTSIDE_CLAMP],
        }
        assert "77" not in json.dumps(refusal.as_json())

    def test_the_clamp_sentences_are_formatted_from_the_constants(self) -> None:
        assert f"{LEAN_INTENSITY_MIN} to {LEAN_INTENSITY_MAX}" in MESSAGES[RefusalCode.INTENSITY_OUTSIDE_CLAMP]
        assert f"{LEAN_RESILIENCE_MIN} to {LEAN_RESILIENCE_MAX}" in MESSAGES[RefusalCode.RESILIENCE_OUTSIDE_CLAMP]


class TestTheVocabularyIsReadAtCallTime:
    def test_a_newly_disabled_type_is_refused(self, monkeypatch: pytest.MonkeyPatch) -> None:
        monkeypatch.setattr(
            common, "DISABLED_DAMAGE_TYPES", frozenset({DamageType.SHOCK, DamageType.DARK, DamageType.LIGHT})
        )

        assert _codes(_reply({"moves": [_lean(damage_type="shock")]})) == [RefusalCode.AMBIENT_OUTSIDE_VOCABULARY]

    def test_a_newly_enabled_type_is_accepted(self, monkeypatch: pytest.MonkeyPatch) -> None:
        monkeypatch.setattr(common, "DISABLED_DAMAGE_TYPES", frozenset({DamageType.LIGHT}))

        assert _codes(_reply({"moves": [_lean(damage_type="dark")]})) == []

    @pytest.mark.parametrize("typed_effects", [True, False])
    def test_it_does_not_follow_the_typed_effects_setting(
        self, monkeypatch: pytest.MonkeyPatch, typed_effects: bool
    ) -> None:
        monkeypatch.setattr(settings, "typed_effects", typed_effects)

        assert _codes(_reply({"moves": [_lean(damage_type="chill")]})) == []
        assert _codes(_reply({"moves": [_lean(damage_type="dark")]})) == [RefusalCode.AMBIENT_OUTSIDE_VOCABULARY]


class TestRecordShapedFloors:
    def test_a_record_that_shaped_nothing_has_no_shaped_floors(self) -> None:
        record = fold_facts([VerbUsed(floor=2, verb=Verb.PERSUADE, break_state=None)])

        assert "shaped" not in record
        assert record_shaped_floors(record) == frozenset()

    def test_every_shaped_floor_is_read_as_an_int_whatever_its_types(self) -> None:
        record = fold_facts([*shaped(10, "heat"), *shaped(3, "dark"), *shaped(1, "light", times=2), *shaped(3)])

        floors = record_shaped_floors(record)

        assert floors == frozenset({1, 3, 10})
        assert all(isinstance(floor, int) for floor in floors)

    def test_a_record_built_from_it_lets_its_lean_through(self) -> None:
        floors = record_shaped_floors(fold_facts(shaped(2, "chill")))

        assert _codes(_reply({"moves": [_lean(floor=2)]}), shaped_floors=floors) == []
        assert _codes(_reply({"moves": [_lean(floor=3)]}), shaped_floors=floors) == [RefusalCode.LEAN_FLOOR_NOT_SHAPED]


class TestCheckMovesOnALean:
    """The stored path's recheck mirrors the reply's lean refusals and fails closed."""

    def test_an_unshaped_floor_is_refused(self) -> None:
        refusals = check_moves(_moves(_lean(floor=5)), LINEAGES, SHAPED_FLOORS)

        assert [(refusal.code, refusal.path) for refusal in refusals] == [
            (RefusalCode.LEAN_FLOOR_NOT_SHAPED, "moves.0.floor")
        ]

    def test_with_no_shaped_floors_given_every_lean_is_refused(self) -> None:
        assert [refusal.code for refusal in check_moves(_moves(_lean()), LINEAGES)] == [
            RefusalCode.LEAN_FLOOR_NOT_SHAPED
        ]

    def test_a_duplicate_is_refused(self) -> None:
        refusals = check_moves(_moves(_lean(), _lean()), LINEAGES, SHAPED_FLOORS)

        assert [refusal.code for refusal in refusals] == [RefusalCode.DUPLICATE_LEAN]

    def test_a_stored_reserved_type_is_refused(self) -> None:
        """A stored ``dark`` lean is contract-valid, so it loads; the recheck refuses it."""
        loaded = load_moves(json.dumps({"rotation": 1, "moves": [_lean(damage_type="dark")]}))

        refusals = check_moves(loaded.moves, LINEAGES, SHAPED_FLOORS)

        assert [(refusal.code, refusal.path) for refusal in refusals] == [
            (RefusalCode.AMBIENT_OUTSIDE_VOCABULARY, "moves.0.ambient.damage_type")
        ]

    def test_a_valid_lean_passes(self) -> None:
        assert check_moves(_moves(_lean(), ROSTER), LINEAGES, SHAPED_FLOORS) == []


class TestTheLeanCodec:
    @pytest.mark.parametrize(
        "lean",
        [LEAN, {"op": "lean", "floor": 2, "resilience": 0}, _lean()],
        ids=["both", "resilience-zero", "ambient-only"],
    )
    def test_a_stored_lean_round_trips_with_absent_halves_left_absent(self, lean: dict[str, JsonValue]) -> None:
        moves = _moves(lean)

        stored = dump_moves(1, moves)

        assert json.loads(stored) == {"rotation": 1, "moves": [lean]}
        assert load_moves(stored) == StoredMoves(rotation=1, moves=moves)


ANSWER: dict[str, JsonValue] = {"op": "answer", "verb": "strike", "attribute": "con", "strength": 2}
"""A stored answer (RFC 0013 proposal D-ANSWER): strike opposed by con, outside the move budget."""

NEVER_OFFERED = {
    ("valid", "12_answer_without_damage_type.json"): [RefusalCode.OP_OUTSIDE_ENUM],
    ("valid", "13_answer_with_damage_type.json"): [RefusalCode.OP_OUTSIDE_ENUM],
    ("valid", "14_answer_beside_both_offered_moves.json"): [RefusalCode.OVER_BUDGET, RefusalCode.OP_OUTSIDE_ENUM],
    ("invalid", "24_answer_strength_above_clamp.json"): [RefusalCode.OP_OUTSIDE_ENUM],
    ("invalid", "25_answer_strength_below_clamp.json"): [RefusalCode.OP_OUTSIDE_ENUM],
    ("invalid", "26_answer_strength_not_a_whole_number.json"): [RefusalCode.OP_OUTSIDE_ENUM],
    ("invalid", "27_answer_verb_outside_the_thirteen.json"): [RefusalCode.OP_OUTSIDE_ENUM],
    ("invalid", "28_answer_attribute_outside_the_six.json"): [RefusalCode.OP_OUTSIDE_ENUM],
    ("invalid", "29_answer_damage_type_outside_vocabulary.json"): [RefusalCode.OP_OUTSIDE_ENUM],
    ("invalid", "30_answer_damage_type_null.json"): [RefusalCode.OP_OUTSIDE_ENUM],
    ("invalid", "31_answer_missing_strength.json"): [RefusalCode.OP_OUTSIDE_ENUM],
    ("invalid", "32_answer_carries_a_floor.json"): [RefusalCode.OP_OUTSIDE_ENUM],
}
"""Every stored-only fixture and the exact codes ``validate_reply`` refuses it with, in order.

The raw list is counted against the budget before the offered ``Rotation``
refuses the unknown tag, so fixture 14's three entries are over the budget too.
"""


class TestAnswerIsNeverOffered:
    """RFC 0013 proposal D-ANSWER: an answer is derived and stored, never offered, and outside the move budget."""

    def test_the_table_is_every_stored_only_fixture(self) -> None:
        stored_only = {
            (kind, path.name)
            for kind in ("valid", "invalid")
            for path in validate.iter_fixtures("rotation", kind)
            if is_stored_only(doc_fixture("rotation", kind, path.name))
        }

        assert stored_only == set(NEVER_OFFERED)

    @pytest.mark.parametrize(
        ("kind", "name", "codes"),
        [
            pytest.param(kind, name, codes, id=f"{kind}/{name}")
            for (kind, name), codes in sorted(NEVER_OFFERED.items())
        ],
    )
    def test_a_reply_carrying_an_answer_is_refused_whole(self, kind: str, name: str, codes: list[RefusalCode]) -> None:
        verdict = validate_reply(
            _reply(doc_fixture("rotation", kind, name)), lineages=LINEAGES, shaped_floors=SHAPED_FLOORS
        )

        assert verdict.accepted is None
        assert [refusal.code for refusal in verdict.refusals] == codes

    def test_beside_two_offered_moves_the_answer_is_refused_at_its_own_index(self) -> None:
        verdict = validate_reply(
            _reply(doc_fixture("rotation", "valid", "14_answer_beside_both_offered_moves.json")),
            lineages=LINEAGES,
            shaped_floors=SHAPED_FLOORS,
        )

        assert [(refusal.code, refusal.path) for refusal in verdict.refusals] == [
            (RefusalCode.OVER_BUDGET, "moves"),
            (RefusalCode.OP_OUTSIDE_ENUM, "moves.2"),
        ]

    def test_an_answer_is_outside_the_budget(self) -> None:
        moves = _moves(ROSTER, ROSTER, ANSWER)

        assert len(moves) == MOVE_BUDGET + 1
        assert check_moves(moves, LINEAGES) == []

    def test_the_offered_moves_still_count_against_the_budget(self) -> None:
        moves = _moves(ROSTER, ROSTER, ROSTER, ANSWER)

        assert [refusal.code for refusal in check_moves(moves, LINEAGES)] == [RefusalCode.OVER_BUDGET]

    def test_an_answer_alone_adds_no_refusal(self) -> None:
        assert check_moves(_moves(ANSWER), LINEAGES) == []

    def test_an_answer_beside_a_lean_on_a_shaped_floor_adds_no_refusal(self) -> None:
        assert check_moves(_moves(_lean(), ANSWER), LINEAGES, SHAPED_FLOORS) == []

    @pytest.mark.parametrize(
        "answer", [ANSWER, {**ANSWER, "damage_type": "heat", "strength": 3}], ids=["untyped", "typed"]
    )
    def test_a_stored_answer_round_trips(self, answer: dict[str, JsonValue]) -> None:
        moves = _moves(ROSTER, answer)

        stored = dump_moves(1, moves)

        assert json.loads(stored) == {"rotation": 1, "moves": [ROSTER, answer]}
        assert load_moves(stored) == StoredMoves(rotation=1, moves=moves)
        assert isinstance(load_moves(stored).moves[1], Answer)

    @pytest.mark.parametrize("floor", range(6))
    def test_an_answer_reaches_every_floors_view_beside_the_offered_moves(self, floor: int) -> None:
        """RFC 0013 A5 (#803): the answer names no floor, so every floor's view carries it."""
        without = _moves(ROSTER, STANDING, _lean())

        with_answer = _moves(ROSTER, STANDING, _lean(), ANSWER)

        assert floor_moves(with_answer, floor, kin_headroom=FULL) == dataclasses.replace(
            floor_moves(without, floor, kin_headroom=FULL), answer=Answer.model_validate(ANSWER)
        )

    @pytest.mark.parametrize("floor", range(3))
    def test_an_answer_only_list_is_a_view_of_the_answer_alone(self, floor: int) -> None:
        view = floor_moves(_moves(ANSWER), floor, kin_headroom=FULL)

        assert view == FloorMoves(answer=Answer.model_validate(ANSWER))
        assert view != NO_MOVES

    def test_a_list_with_no_answer_carries_none(self) -> None:
        assert floor_moves(_moves(ROSTER), 0, kin_headroom=FULL) == NO_MOVES
        assert floor_moves(_moves(ROSTER), 3, kin_headroom=FULL).answer is None

    def test_of_two_answers_the_first_wins(self) -> None:
        second = {**ANSWER, "verb": "block", "strength": 3}

        view = floor_moves(_moves(ANSWER, second), 0, kin_headroom=FULL)

        assert view.answer == Answer.model_validate(ANSWER)


class TestTheStoredAnswerReaders:
    """RFC 0013 A4 (#802): A4 derives the answer at a wipe; this module only reads it back and judges.

    ``check_moves`` keeping an answer outside the budget is pinned above
    (``test_an_answer_is_outside_the_budget``, two offered moves beside it, and
    ``test_the_offered_moves_still_count_against_the_budget``, three); these
    are the two readers the wipe and the rotation job's redrive guard share.
    """

    def test_stored_answer_is_the_first_answer(self) -> None:
        second = {**ANSWER, "verb": "block"}

        found = stored_answer(_moves(ROSTER, ANSWER, second))

        assert found == Answer.model_validate(ANSWER)

    @pytest.mark.parametrize("moves", [[], [ROSTER], [ROSTER, STANDING, _lean()]], ids=["none", "one", "three"])
    def test_moves_with_no_answer_have_none(self, moves: list[dict[str, JsonValue]]) -> None:
        assert stored_answer(_moves(*moves)) is None

    def test_nothing_stored_is_not_settled(self) -> None:
        assert offered_moves_settled(None) is False

    def test_a_stored_empty_reply_is_settled(self) -> None:
        """The model said the stair grew nothing: the job's write landed."""
        assert offered_moves_settled(()) is True

    def test_an_answer_only_store_is_not_settled(self) -> None:
        """The wipe stored the answer; the model's moves have not landed yet."""
        assert offered_moves_settled(tuple(_moves(ANSWER))) is False

    @pytest.mark.parametrize(
        "moves",
        [[ROSTER], [ROSTER, ANSWER], [ANSWER, STANDING]],
        ids=["offered", "offered-then-answer", "answer-first"],
    )
    def test_any_offered_move_is_settled(self, moves: list[dict[str, JsonValue]]) -> None:
        assert offered_moves_settled(tuple(_moves(*moves))) is True
