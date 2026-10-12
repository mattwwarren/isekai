"""The rotation grammar's validator, its stored codec and a floor's view of the moves (RFC 0010 A5, #533).

``validate_reply`` judges one model reply whole: anything outside the grammar,
over the budget of ``MOVE_BUDGET`` moves, or naming a lineage the previous
run's record does not show killed on that floor refuses every move in it. Every
contract fixture under ``contract/fixtures/rotation/`` is read here through
``doc_fixture``, so the validator and the contract cannot disagree about which
documents are moves.
"""

from __future__ import annotations

import json
import logging

import pytest
from pydantic import JsonValue, ValidationError

from isekai_oracle.contract import validate
from isekai_oracle.contract.common import Verb
from isekai_oracle.contract.rotation import ROSTER_SHIFT_LIMIT, AddStanding, RosterMix, Rotation, RotationMove
from isekai_oracle.domain.run_record import PersonaKilled, VerbUsed
from isekai_oracle.floors import rotation_moves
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
    record_lineages,
    validate_reply,
)
from isekai_oracle.tests.helpers.contract_fixtures import doc_fixture
from isekai_oracle.tests.helpers.logs import (
    capture_logs,
    logged_extra_fields,
    logged_list,
    logged_named,
    logged_number,
)
from isekai_oracle.tests.helpers.run_records import fold_facts

LINEAGES = {4: frozenset({"Oreni"})}
"""What the valid fixtures' ``add_standing`` needs: Oreni killed on floor 4."""

VALID_FIXTURES = [path.name for path in validate.iter_fixtures("rotation", "valid")]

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
}

MESSAGES = {
    RefusalCode.UNREADABLE: "The reply is not one JSON object.",
    RefusalCode.OVER_BUDGET: f"The reply carries more than {MOVE_BUDGET} moves.",
    RefusalCode.OP_OUTSIDE_ENUM: "A move names an op the grammar does not have.",
    RefusalCode.EXTRA_PROPERTY: "The reply or a move carries a key the grammar does not have.",
    RefusalCode.PARAMETER_OUTSIDE_CLAMP: "A move carries a value outside its clamp.",
    RefusalCode.MALFORMED_MOVE: "The reply or a move is missing a field or carries one of the wrong type.",
    RefusalCode.UNKNOWN_LINEAGE: "An add_standing names nobody the record shows killed on its floor.",
}

ROSTER: dict[str, JsonValue] = {"op": "roster_mix", "floor": 3, "shift": 0.1}
STANDING: dict[str, JsonValue] = {"op": "add_standing", "floor": 4, "lineage": "Oreni"}


def _reply(document: JsonValue) -> str:
    return json.dumps(document)


def _codes(raw: str, lineages: dict[int, frozenset[str]] | None = None) -> list[RefusalCode]:
    return [
        refusal.code for refusal in validate_reply(raw, lineages=LINEAGES if lineages is None else lineages).refusals
    ]


class TestTheContractFixtures:
    @pytest.mark.parametrize("name", VALID_FIXTURES)
    def test_every_valid_fixture_is_accepted(self, name: str) -> None:
        document = doc_fixture("rotation", "valid", name)

        verdict = validate_reply(_reply(document), lineages=LINEAGES)

        assert verdict.refusals == []
        assert verdict.accepted == Rotation.model_validate(document)

    def test_every_invalid_fixture_has_a_code(self) -> None:
        assert sorted(INVALID_CODES) == [path.name for path in validate.iter_fixtures("rotation", "invalid")]

    @pytest.mark.parametrize(("name", "code"), sorted(INVALID_CODES.items()))
    def test_every_invalid_fixture_is_refused_whole_with_its_code(self, name: str, code: RefusalCode) -> None:
        verdict = validate_reply(_reply(doc_fixture("rotation", "invalid", name)), lineages=LINEAGES)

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
    return Rotation.model_validate({"moves": list(documents)}).moves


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

        assert floor_moves(moves, 3) == FloorMoves(shift=ROSTER_SHIFT_LIMIT)

    def test_a_negative_sum_clamps_at_the_lower_edge(self) -> None:
        moves = _moves({**ROSTER, "shift": -0.2}, {**ROSTER, "shift": -0.2})

        assert floor_moves(moves, 3) == FloorMoves(shift=-ROSTER_SHIFT_LIMIT)

    def test_moves_for_another_floor_are_not_this_floors(self) -> None:
        assert floor_moves(_moves(ROSTER, STANDING), 2) == NO_MOVES

    def test_lineages_are_normalised_and_kept_in_move_order(self) -> None:
        moves = _moves({**STANDING, "lineage": "  Oreni "}, {**STANDING, "lineage": "Old  Tam"})

        assert floor_moves(moves, 4) == FloorMoves(lineages=("Oreni", "Old Tam"))

    def test_each_move_keeps_its_own_floor(self) -> None:
        moves = _moves(ROSTER, STANDING)

        assert floor_moves(moves, 3) == FloorMoves(shift=0.1)
        assert floor_moves(moves, 4) == FloorMoves(lineages=("Oreni",))
        assert isinstance(moves[0], RosterMix)
        assert isinstance(moves[1], AddStanding)
