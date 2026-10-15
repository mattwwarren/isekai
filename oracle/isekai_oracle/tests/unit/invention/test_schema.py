"""The generation schema accepts varied mechanics and refuses unusable structure."""

from __future__ import annotations

import json
from pathlib import Path
from typing import Any

import jsonschema
import pytest

from isekai_oracle.contract import validate
from isekai_oracle.contract.common import EVENT_CONDITION_FIELDS, WHERE_CONDITION_FIELDS, WORLD_CONDITION_FIELDS
from isekai_oracle.contract.skill import Provenance
from isekai_oracle.floors.rotation_moves import MOVE_BUDGET
from isekai_oracle.invention.messages import prompt_response_format
from isekai_oracle.invention.parse import parse_skill_document
from isekai_oracle.invention.prompt import effect_grammar_excerpt, motif_grammar_excerpt
from isekai_oracle.invention.schema import (
    CONDITION_FIELDS,
    UNEXPOSED_CONDITION_FIELDS,
    UNEXPOSED_EFFECT_FORMS,
    rotation_output_schema,
    skill_output_schema,
)
from isekai_oracle.skills.clamps import CLAMPS
from isekai_oracle.skills.validator import validate as validate_skill
from isekai_oracle.tests.helpers.contract_fixtures import doc_fixture
from isekai_oracle.tests.helpers.effects import SHAPE_DEFAULTS

SIMPLE = {"target": "verb.strike.power", "op": "mul", "value": 1.05, "when": None, "duration": "instant"}
SNAPSHOT_PATH = Path(__file__).resolve().parents[2] / "fixtures" / "invention" / "prompt_snapshot.txt"
DAMAGE_TYPE_VALUES = ["heat", "chill", "shock", "dark", "light"]


def _draft(*effects: dict[str, Any]) -> dict[str, Any]:
    return {
        "name": "A name chosen by the model",
        "flavor": "Its own voice.",
        "effects": list(effects),
        "costs": {},
        "decay_class": "normal",
    }


@pytest.mark.parametrize("effect", effect_grammar_excerpt()["effect_examples"])
def test_each_effect_form_has_a_valid_concrete_example(effect: dict[str, Any]) -> None:
    draft = _draft(effect)
    jsonschema.Draft202012Validator(skill_output_schema()).validate(draft)
    document = parse_skill_document(
        json.dumps(draft), provenance=Provenance(motif_id="test", event_ids=["test:1"], prompt_hash="test")
    )
    result = validate_skill(document, difficulty_tier=1, lineage_depth=0)
    assert result.accepted is not None, result.errors


def test_combinations_and_recursive_conditions_remain_available() -> None:
    conditional = SIMPLE | {
        "when": {
            "all": [
                {"field": "hp_pct", "op": "lt", "value": 50},
                {"not": {"field": "enemies_in_range", "op": "eq", "value": 0}},
            ]
        }
    }
    draft = _draft(conditional, {"form": "chain", "from": "dodge", "to": "strike", "window_ms": 300})
    jsonschema.Draft202012Validator(skill_output_schema()).validate(draft)


@pytest.mark.parametrize(
    "effect",
    [
        {"simple": SIMPLE},
        {"shape": SIMPLE},
        SIMPLE | {"form": "simple"},
        SIMPLE | {"target": "verb.teleport.power"},
        SIMPLE | {"op": "set"},
        SIMPLE | {"target": "attr.dex", "op": "mul"},
        SIMPLE | {"op": "add", "value": 15},
        SIMPLE | {"when": {"field": "verb.last.verb", "op": "eq", "value": "dodge"}},
        {key: value for key, value in SIMPLE.items() if key != "when"},
        {"form": "aura", "radius": 5000, "disposition_delta": 0.1, "when": None},
        SIMPLE | {"damage_type": "heat"},
        SIMPLE | {"damage_type": "dark"},
    ],
)
def test_invalid_or_unsupported_effect_structure_is_refused(effect: dict[str, Any]) -> None:
    assert not jsonschema.Draft202012Validator(skill_output_schema()).is_valid(_draft(effect))


class TestTheDamageTypeIsHeldBack:
    """RFC 0012 S1 adds ``damage_type`` to the contract, not to the model's view of it (D-SCHEMA).

    ``UNEXPOSED_SIMPLE_EFFECT_FIELDS`` keeps the derived schema byte-identical,
    so every recorded prompt hash stands; A3 (#693) deletes the exclusion.
    """

    def test_the_derived_schema_is_the_recorded_snapshot(self) -> None:
        response_format = prompt_response_format(SNAPSHOT_PATH.read_text())

        assert response_format is not None
        assert skill_output_schema() == response_format["json_schema"]["schema"]

    def test_the_field_and_its_definition_are_absent(self) -> None:
        encoded = json.dumps(skill_output_schema())

        assert "damage_type" not in encoded
        assert "DamageType" not in encoded

    @pytest.mark.parametrize("value", DAMAGE_TYPE_VALUES)
    def test_reserved_values_are_never_offered_to_the_model(self, value: str) -> None:
        """No value is offered in S1, so ``dark`` and ``light`` a fortiori are not."""
        assert f'"{value}"' not in json.dumps(skill_output_schema())

    @pytest.mark.parametrize("path", validate.iter_fixtures("skill", "valid"), ids=lambda path: path.name)
    def test_every_golden_skill_round_trips_untyped(self, path: Path) -> None:
        dumped = validate.round_trip("skill", doc_fixture("skill", "valid", path.name))

        assert "damage_type" not in json.dumps(dumped)


class TestTheWorldConditionFieldsAreHeldBack:
    """RFC 0012 S3 types the contract's condition fields; the model's view of them does not move (D-SCHEMA).

    The derived schema already bound each event field to its type, so only the
    source of ``CONDITION_FIELDS`` changes. The world fields are held back by
    ``UNEXPOSED_CONDITION_FIELDS`` until #725 exposes them, after A5 (#694)
    prices them.
    """

    def test_condition_fields_are_the_contract_event_enum(self) -> None:
        assert set(CONDITION_FIELDS) == EVENT_CONDITION_FIELDS
        assert list(CONDITION_FIELDS) == sorted(
            validate.load_schema("common")["$defs"]["event_condition_field"]["enum"]
        )

    def test_the_held_back_fields_are_the_world_fields(self) -> None:
        assert UNEXPOSED_CONDITION_FIELDS == WORLD_CONDITION_FIELDS
        assert not set(CONDITION_FIELDS) & UNEXPOSED_CONDITION_FIELDS

    @pytest.mark.parametrize("field", sorted(WORLD_CONDITION_FIELDS))
    def test_no_world_field_reaches_the_model(self, field: str) -> None:
        assert f'"{field}"' not in json.dumps(skill_output_schema())

    def test_the_damage_type_definition_stays_absent(self) -> None:
        assert "DamageType" not in json.dumps(skill_output_schema())

    @pytest.mark.parametrize("field", sorted(WORLD_CONDITION_FIELDS))
    def test_a_world_field_when_is_refused_by_the_model_schema(self, field: str) -> None:
        leaf = {"field": field, "op": "eq", "value": 1 if field == "opponents_in_reach" else "heat"}

        assert not jsonschema.Draft202012Validator(skill_output_schema()).is_valid(_draft(SIMPLE | {"when": leaf}))

    def test_the_mining_prompt_advertises_exactly_the_where_fields(self) -> None:
        """The mining excerpt and the compiler agree with no prompt hash moving (R2)."""
        assert motif_grammar_excerpt()["context"]["fields"] == sorted(WHERE_CONDITION_FIELDS)


class TestTheShapeFormIsHeldBack:
    """RFC 0012 proposal S4 adds the ``shape`` form to the contract, not to the model's view of it (D-SCHEMA).

    ``UNEXPOSED_EFFECT_FORMS`` keeps the derived schema byte-identical, so every
    recorded prompt hash stands. A shape is priced ``inf`` until A7 (#695), which
    deletes the hold-back once a finite price exists.
    """

    def test_the_derived_schema_is_still_the_recorded_snapshot(self) -> None:
        response_format = prompt_response_format(SNAPSHOT_PATH.read_text())

        assert response_format is not None
        assert skill_output_schema() == response_format["json_schema"]["schema"]

    def test_the_held_back_form_is_the_shape(self) -> None:
        assert UNEXPOSED_EFFECT_FORMS == ("ShapeEffect",)

    @pytest.mark.parametrize("needle", ['"ShapeEffect"', '"shape"', '"const": "shape"', "duration_ticks"])
    def test_no_trace_of_the_shape_reaches_the_model(self, needle: str) -> None:
        assert needle not in json.dumps(skill_output_schema())

    def test_the_effects_union_keeps_its_four_branches(self) -> None:
        branches = skill_output_schema()["properties"]["effects"]["items"]["anyOf"]

        assert branches == [
            {"$ref": "#/$defs/SimpleEffect"},
            {"$ref": "#/$defs/ChainEffect"},
            {"$ref": "#/$defs/ConvertEffect"},
            {"$ref": "#/$defs/AuraEffect"},
        ]

    def test_a_shape_is_refused_by_the_model_schema(self) -> None:
        shape = {**SHAPE_DEFAULTS, "form": "shape"}

        assert not jsonschema.Draft202012Validator(skill_output_schema()).is_valid(_draft(shape))

    def test_the_prompt_and_the_clamps_name_no_shape(self) -> None:
        excerpt = effect_grammar_excerpt()

        assert "shape" not in excerpt
        assert all(effect.get("form") != "shape" for effect in excerpt["effect_examples"])
        assert not [target for target in CLAMPS if target.startswith("verb.shape.")]


@pytest.mark.parametrize("field", ["id", "trigger", "lineage", "provenance", "proficiency"])
def test_pipeline_owned_fields_are_not_generated(field: str) -> None:
    assert not jsonschema.Draft202012Validator(skill_output_schema()).is_valid(_draft(SIMPLE) | {field: "invented"})


def test_empty_effects_and_null_mana_are_refused() -> None:
    validator = jsonschema.Draft202012Validator(skill_output_schema())
    assert not validator.is_valid(_draft())
    assert not validator.is_valid(_draft(SIMPLE) | {"costs": {"mana": None}})
    validator.validate(_draft(SIMPLE) | {"costs": {"mana": 2}})


def test_schema_cannot_be_mutated_for_future_requests() -> None:
    schema = skill_output_schema()
    schema["properties"].clear()
    assert len(skill_output_schema()["properties"]) == 5


@pytest.mark.parametrize(
    ("condition", "valid"),
    [
        ({"field": "last_verbs", "op": "eq", "value": "dodge"}, False),
        ({"field": "last_verbs", "op": "eq", "value": ["dodge"]}, False),
        ({"field": "last_verbs", "op": "in", "value": ["dodge"]}, False),
        ({"field": "last_verbs", "op": "eq", "value": [None, "dodge", "strike"]}, True),
        ({"field": "last_verbs", "op": "in", "value": [[None, "dodge", "strike"]]}, True),
        ({"field": "hp_pct", "op": "lt", "value": "low"}, False),
        ({"field": "hp_pct", "op": "lt", "value": 30}, True),
        ({"field": "target_kind", "op": "eq", "value": "hostile"}, True),
        ({"field": "target_kind", "op": "lt", "value": "hostile"}, False),
        ({"field": "target_will_pct", "op": "eq", "value": None}, True),
        ({"field": "target_will_pct", "op": "lt", "value": 30}, True),
        ({"field": "target_will_pct", "op": "lt", "value": None}, False),
        ({"field": "red", "op": "ne", "value": None}, False),
    ],
)
def test_conditions_match_runtime_operand_types(condition: dict[str, Any], valid: bool) -> None:
    validator = jsonschema.Draft202012Validator(skill_output_schema())
    assert validator.is_valid(_draft(SIMPLE | {"when": condition})) is valid


class TestTheRotationRequestSchema:
    """RFC 0010 A5: the request schema derived from the contract's ``Rotation``. It narrows; it replaces no check."""

    @pytest.mark.parametrize("path", validate.iter_fixtures("rotation", "valid"), ids=lambda path: path.name)
    def test_every_valid_fixture_is_accepted(self, path: Path) -> None:
        validator = jsonschema.Draft202012Validator(rotation_output_schema(MOVE_BUDGET))

        validator.validate(doc_fixture("rotation", "valid", path.name))

    @pytest.mark.parametrize("path", validate.iter_fixtures("rotation", "invalid"), ids=lambda path: path.name)
    def test_every_invalid_fixture_is_rejected(self, path: Path) -> None:
        validator = jsonschema.Draft202012Validator(rotation_output_schema(MOVE_BUDGET))

        assert not validator.is_valid(doc_fixture("rotation", "invalid", path.name))

    def test_it_has_no_one_of_and_no_discriminator(self) -> None:
        encoded = json.dumps(rotation_output_schema(MOVE_BUDGET))

        assert "oneOf" not in encoded
        assert "discriminator" not in encoded

    def test_the_list_is_bounded_by_the_budget(self) -> None:
        schema = rotation_output_schema(MOVE_BUDGET)
        move = {"op": "roster_mix", "floor": 3, "shift": 0.1}

        assert schema["properties"]["moves"]["maxItems"] == MOVE_BUDGET
        assert not jsonschema.Draft202012Validator(schema).is_valid({"moves": [move] * (MOVE_BUDGET + 1)})

    def test_it_cannot_be_mutated_for_future_requests(self) -> None:
        schema = rotation_output_schema(MOVE_BUDGET)
        schema["properties"].clear()

        assert set(rotation_output_schema(MOVE_BUDGET)["properties"]) == {"moves"}
