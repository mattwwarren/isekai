"""The rotation grammar's ``answer``: the world's answer to a wipe (RFC 0013 S2, proposal D-ANSWER).

Not yet in ARCHITECTURE.md. An answer is derived by the oracle from the dead
run's record, stored as a rotation move and never offered to the model, so the
stored grammar (``StoredRotation``, the contract's ``rotation.json``) has four
ops and the offered one (``Rotation``, the model's reply) keeps three. The
derivation itself is A4's and what a floor does with one is A5's; this suite
pins the shape both validators judge.
"""

from __future__ import annotations

import copy
import json
from typing import Any, get_args

import pytest
from pydantic import BaseModel, JsonValue, ValidationError

from isekai_oracle.contract import common, validate
from isekai_oracle.contract.common import DamageType, Verb
from isekai_oracle.contract.rotation import (
    ANSWER_STRENGTH_MAX,
    ANSWER_STRENGTH_MIN,
    Answer,
    Rotation,
    StoredRotation,
)
from isekai_oracle.floors.rotation_moves import StoredMoves, dump_moves, load_moves
from isekai_oracle.tests.helpers.contract_fixtures import doc_fixture, is_stored_only

ANSWER_TAG = "RFC 0013 proposal D-ANSWER"
OFFERED_OPS = {"roster_mix", "add_standing", "lean"}
ANSWER_FIELDS = {"op", "verb", "attribute", "strength", "damage_type"}
UNTYPED_FIXTURE = "12_answer_without_damage_type.json"
TYPED_FIXTURE = "13_answer_with_damage_type.json"
STORED_ONLY_VALID = (UNTYPED_FIXTURE, TYPED_FIXTURE, "14_answer_beside_both_offered_moves.json")
ANSWER_INVALID_DETAILS = {
    "24_answer_strength_above_clamp.json": "less than or equal to 3",
    "25_answer_strength_below_clamp.json": "greater than or equal to 1",
    "26_answer_strength_not_a_whole_number.json": "Input should be a valid integer",
    "27_answer_verb_outside_the_thirteen.json": "Input should be 'dodge', 'strike'",
    "28_answer_attribute_outside_the_six.json": "Input should be 'dex', 'str'",
    "29_answer_damage_type_outside_vocabulary.json": "Input should be 'heat', 'chill', 'shock', 'dark' or 'light'",
    "30_answer_damage_type_null.json": "must be omitted, not null",
    "31_answer_missing_strength.json": "Field required",
    "32_answer_carries_a_floor.json": "Extra inputs are not permitted",
}
"""Every invalid answer fixture and the first pydantic message ``check_document`` reports for it."""

ANSWER: dict[str, JsonValue] = {"op": "answer", "verb": "strike", "attribute": "con", "strength": 2}


def _answer_def() -> dict[str, Any]:
    answer: dict[str, Any] = validate.load_schema("rotation")["$defs"]["answer"]
    return answer


def _ops_of(model: type[BaseModel]) -> set[str]:
    """The ``op`` tags of the discriminated union ``model.moves`` is a list of."""
    annotated = get_args(model.model_fields["moves"].annotation)[0]
    union = get_args(annotated)[0]
    return {get_args(m.model_fields["op"].annotation)[0] for m in get_args(union)}


class TestTheSchema:
    def test_the_answer_has_exactly_its_fields_and_is_closed(self) -> None:
        answer = _answer_def()

        assert set(answer["properties"]) == ANSWER_FIELDS
        assert answer["required"] == ["op", "verb", "attribute", "strength"]
        assert answer["additionalProperties"] is False
        assert answer["type"] == "object"
        assert answer["properties"]["op"] == {"const": "answer"}

    def test_every_field_but_the_op_says_what_it_is(self) -> None:
        properties = _answer_def()["properties"]

        for name in ANSWER_FIELDS - {"op"}:
            assert properties[name]["description"], f"{name} has no description"

    def test_the_strength_is_a_whole_number_from_one_to_three(self) -> None:
        strength = _answer_def()["properties"]["strength"]

        assert (strength["type"], strength["minimum"], strength["maximum"]) == ("integer", 1, 3)
        assert (strength["minimum"], strength["maximum"]) == (ANSWER_STRENGTH_MIN, ANSWER_STRENGTH_MAX)

    def test_the_verb_is_the_thirteen(self) -> None:
        verb = _answer_def()["properties"]["verb"]

        assert verb["type"] == "string"
        assert verb["enum"] == validate.load_schema("common")["$defs"]["verb"]["enum"]
        assert verb["enum"] == [member.value for member in Verb]

    def test_the_attribute_is_any_of_the_six(self) -> None:
        attribute = _answer_def()["properties"]["attribute"]
        attribute_block = validate.load_schema("floor")["$defs"]["attribute_block"]

        assert attribute["type"] == "string"
        assert attribute["enum"] == list(common.ATTRIBUTES)
        assert attribute["enum"] == list(attribute_block["properties"])

    def test_the_damage_type_is_the_five_with_no_null_branch(self) -> None:
        damage_type = _answer_def()["properties"]["damage_type"]

        assert damage_type["type"] == "string"
        assert damage_type["enum"] == [member.value for member in DamageType]
        assert damage_type["enum"] == validate.load_schema("common")["$defs"]["damage_type"]["enum"]
        assert "null" not in json.dumps(damage_type["enum"])
        assert "anyOf" not in damage_type
        assert "oneOf" not in damage_type

    def test_the_move_one_of_carries_the_answer(self) -> None:
        move = validate.load_schema("rotation")["$defs"]["move"]

        assert {"$ref": "#/$defs/answer"} in move["oneOf"]
        assert len(move["oneOf"]) == len(OFFERED_OPS) + 1

    @pytest.mark.parametrize("phrase", ["derived", "never offered to the model", "outside the move budget"])
    def test_both_descriptions_say_it_is_derived_and_never_offered(self, phrase: str) -> None:
        schema = validate.load_schema("rotation")

        assert phrase in schema["description"]
        assert phrase in _answer_def()["description"]

    def test_the_top_level_description_keeps_the_three_offered_ops(self) -> None:
        description = validate.load_schema("rotation")["description"]

        assert "Three ops ship" in description
        assert ANSWER_TAG in description
        assert description.index("Three ops ship") < description.index("A fourth op, `answer`")
        assert description.index("A fourth op, `answer`") < description.index("Refused, and so not ops")

    @pytest.mark.parametrize("phrase", [ANSWER_TAG, "any of the six attributes", "dropped at 0"])
    def test_the_answer_description_states_its_proposal_and_its_bounds(self, phrase: str) -> None:
        assert phrase in _answer_def()["description"]


class TestTheModels:
    def test_the_offered_model_has_three_ops(self) -> None:
        assert _ops_of(Rotation) == OFFERED_OPS

    def test_the_stored_model_adds_the_answer(self) -> None:
        assert _ops_of(StoredRotation) == OFFERED_OPS | {"answer"}

    def test_the_attribute_literal_is_the_contracts_six(self) -> None:
        assert get_args(Answer.model_fields["attribute"].annotation) == common.ATTRIBUTES

    def test_a_null_damage_type_is_refused(self) -> None:
        with pytest.raises(ValidationError, match="damage_type must be omitted, not null"):
            Answer.model_validate({**ANSWER, "damage_type": None})

    @pytest.mark.parametrize("strength", [1.0, "2", True], ids=["integral-float", "string", "boolean"])
    def test_the_strength_is_strict(self, strength: JsonValue) -> None:
        with pytest.raises(ValidationError):
            Answer.model_validate({**ANSWER, "strength": strength})

    @pytest.mark.parametrize("name", STORED_ONLY_VALID)
    def test_the_offered_model_refuses_every_answer(self, name: str) -> None:
        with pytest.raises(ValidationError, match="does not match any of the expected tags"):
            Rotation.model_validate(doc_fixture("rotation", "valid", name))


class TestTheFixtures:
    def test_the_stored_only_valid_fixtures_are_exactly_twelve_to_fourteen(self) -> None:
        stored_only = [
            path.name
            for path in validate.iter_fixtures("rotation", "valid")
            if is_stored_only(doc_fixture("rotation", "valid", path.name))
        ]

        assert stored_only == list(STORED_ONLY_VALID)

    def test_the_stored_only_invalid_fixtures_are_exactly_twenty_four_to_thirty_two(self) -> None:
        stored_only = [
            path.name
            for path in validate.iter_fixtures("rotation", "invalid")
            if is_stored_only(doc_fixture("rotation", "invalid", path.name))
        ]

        assert stored_only == sorted(ANSWER_INVALID_DETAILS)

    def test_the_older_fixtures_are_not_stored_only(self) -> None:
        older = [
            (kind, path.name)
            for kind, last in (("valid", 11), ("invalid", 23))
            for path in validate.iter_fixtures("rotation", kind)
            if int(path.name[:2]) <= last
        ]

        assert len(older) == 11 + 23
        assert not any(is_stored_only(doc_fixture("rotation", kind, name)) for kind, name in older)

    @pytest.mark.parametrize("value", [None, [], "moves", {"moves": None}, {"moves": ["answer"]}, {}])
    def test_the_classifier_reads_only_a_list_of_moves(self, value: JsonValue) -> None:
        assert not is_stored_only(value)

    @pytest.mark.parametrize("name", STORED_ONLY_VALID)
    def test_each_valid_answer_fixture_is_accepted_on_both_sides(self, name: str) -> None:
        check = validate.check_document("rotation", doc_fixture("rotation", "valid", name))

        assert check.schema_valid, check.detail
        assert check.pydantic_valid, check.detail

    def test_a_typed_answer_round_trips_with_its_damage_type(self) -> None:
        document = doc_fixture("rotation", "valid", TYPED_FIXTURE)

        dumped = validate.round_trip("rotation", document)

        assert dumped == document
        assert isinstance(dumped, dict)
        moves = dumped["moves"]
        assert isinstance(moves, list)
        assert isinstance(moves[0], dict)
        assert moves[0]["damage_type"] == "heat"

    def test_an_untyped_answer_round_trips_without_the_key(self) -> None:
        document = doc_fixture("rotation", "valid", UNTYPED_FIXTURE)

        dumped = validate.round_trip("rotation", document)

        assert dumped == document
        assert isinstance(dumped, dict)
        moves = dumped["moves"]
        assert isinstance(moves, list)
        assert isinstance(moves[0], dict)
        assert "damage_type" not in moves[0]

    @pytest.mark.parametrize("name", sorted(ANSWER_INVALID_DETAILS))
    def test_each_invalid_answer_fixture_is_refused_on_both_sides_for_its_reason(self, name: str) -> None:
        check = validate.check_document("rotation", doc_fixture("rotation", "invalid", name))

        assert not check.schema_valid, f"the schema accepted {name}"
        assert not check.pydantic_valid, f"the model accepted {name}"
        assert check.detail is not None
        assert ANSWER_INVALID_DETAILS[name] in check.detail, check.detail

    def test_the_matrix_judges_every_answer_fixture(self) -> None:
        matrix = validate.build_matrix()

        for name in STORED_ONLY_VALID:
            assert matrix[f"rotation/valid/{name}"] == {"schema_valid": True}
        for name in ANSWER_INVALID_DETAILS:
            assert matrix[f"rotation/invalid/{name}"] == {"schema_valid": False}


class TestTheStoredCodec:
    @pytest.mark.parametrize("name", STORED_ONLY_VALID)
    def test_a_stored_answer_round_trips(self, name: str) -> None:
        document = doc_fixture("rotation", "valid", name)
        moves = StoredRotation.model_validate(document).moves

        stored = dump_moves(3, moves)

        assert json.loads(stored) == {"rotation": 3, **document}
        assert load_moves(stored) == StoredMoves(rotation=3, moves=moves)

    def test_a_stored_untyped_answer_keeps_the_key_absent(self) -> None:
        moves = StoredRotation.model_validate({"moves": [copy.deepcopy(ANSWER)]}).moves

        stored = json.loads(dump_moves(1, moves))

        assert stored["moves"] == [ANSWER]
        assert "damage_type" not in stored["moves"][0]
