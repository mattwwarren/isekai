"""The generation schema accepts varied mechanics and refuses unusable structure."""

from __future__ import annotations

import hashlib
import json
from pathlib import Path
from typing import Any

import jsonschema
import pytest

from isekai_oracle.contract import common, validate
from isekai_oracle.contract.common import (
    EVENT_CONDITION_FIELDS,
    WHERE_CONDITION_FIELDS,
    WORLD_CONDITION_FIELDS,
    DamageType,
)
from isekai_oracle.contract.skill import SKILL_FLAVOR_MAX_LEN, SKILL_NAME_MAX_LEN, Provenance
from isekai_oracle.core.config import settings
from isekai_oracle.floors.rotation_moves import MOVE_BUDGET, RefusalCode, validate_reply
from isekai_oracle.invention.messages import prompt_response_format
from isekai_oracle.invention.parse import parse_skill_document
from isekai_oracle.invention.prompt import effect_grammar_excerpt, motif_grammar_excerpt
from isekai_oracle.invention.schema import (
    CONDITION_FIELDS,
    UNEXPOSED_CONDITION_FIELDS,
    UNEXPOSED_EFFECT_FORMS,
    UNEXPOSED_SIMPLE_EFFECT_FIELDS,
    UNEXPOSED_WHERE_FIELDS,
    enabled_damage_types,
    offered_damage_types,
    rotation_output_schema,
    shape_offered,
    skill_output_schema,
)
from isekai_oracle.skills import clamps
from isekai_oracle.skills.clamps import CLAMPS
from isekai_oracle.skills.validator import validate as validate_skill
from isekai_oracle.tests.helpers.contract_fixtures import doc_fixture, is_stored_only
from isekai_oracle.tests.helpers.effects import SHAPE_DEFAULTS
from isekai_oracle.tests.helpers.validation import dangling_refs, resolve_ref

SIMPLE = {"target": "verb.strike.power", "op": "mul", "value": 1.05, "when": None, "duration": "instant"}
SNAPSHOT_PATH = Path(__file__).resolve().parents[2] / "fixtures" / "invention" / "prompt_snapshot.txt"
FLAG_ON_SNAPSHOT_PATH = SNAPSHOT_PATH.with_name("prompt_snapshot_typed_effects.txt")
SHAPE_SNAPSHOT_PATH = SNAPSHOT_PATH.with_name("prompt_snapshot_shape_effects.txt")
TYPED_AND_SHAPE_SNAPSHOT_PATH = SNAPSHOT_PATH.with_name("prompt_snapshot_typed_and_shape_effects.txt")
DAMAGE_TYPE_VALUES = ["heat", "chill", "shock", "dark", "light"]
ADMITTED_BY_REQUEST_SCHEMA = {"19_lean_with_neither_field.json"}
"""Invalid rotation fixtures the request schema admits on purpose.

"At least one of ``ambient`` and ``resilience``" would need a sibling
``anyOf`` beside a lean's ``properties``, a shape grammar converters handle
poorly, so the request schema leaves it out: the validator
(``floors.rotation_moves.validate_reply``) is authoritative and refuses the
fixture as ``malformed_move``.
"""
OFFERED_VALID = [
    path
    for path in validate.iter_fixtures("rotation", "valid")
    if not is_stored_only(doc_fixture("rotation", "valid", path.name))
]
"""Valid rotation fixtures a model reply may carry: every one but the stored-only ``answer`` documents."""
STORED_ONLY_VALID = [path for path in validate.iter_fixtures("rotation", "valid") if path not in OFFERED_VALID]
"""Valid rotation fixtures only the stored grammar admits (RFC 0013 proposal D-ANSWER): never offered to the model."""
REQUEST_SCHEMA_PIN = SNAPSHOT_PATH.parents[1] / "floor_gen" / "rotation_request_schema.json"
REQUEST_SCHEMA_SHA256 = "4aede1427c0e3cef9aa877c77a3d33d14201a027737c8c832c77353809061ce8"
"""The pinned request schema's digest, measured before the ``answer`` op landed (RFC 0013 S2)."""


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
    draft = _draft(conditional, {"form": "chain", "from": "dodge", "to": "strike", "window_turns": 1})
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


def test_skill_output_schema_carries_the_prose_caps_to_the_decoder() -> None:
    properties = skill_output_schema()["properties"]

    assert properties["flavor"]["maxLength"] == SKILL_FLAVOR_MAX_LEN
    assert properties["name"]["maxLength"] == SKILL_NAME_MAX_LEN


class TestTimeInTurns:
    """RFC 0012 A6: the model is offered turns, inside the oracle's clamps, and never a millisecond integer."""

    def test_the_duration_turns_are_the_clamp(self) -> None:
        definitions = skill_output_schema()["$defs"]
        turns = definitions["DurationTurns"]["properties"]["turns"]

        assert (turns["type"], turns["minimum"], turns["maximum"]) == ("integer", *clamps.DURATION_TURNS_CLAMP)
        assert definitions["DurationTurns"]["required"] == ["turns"]
        assert definitions["DurationTurns"]["additionalProperties"] is False

    def test_the_chain_window_is_the_clamp(self) -> None:
        window = skill_output_schema()["$defs"]["ChainEffect"]["properties"]["window_turns"]

        assert (window["type"], window["minimum"], window["maximum"]) == ("integer", *clamps.CHAIN_WINDOW_TURNS_CLAMP)
        assert "window_ms" not in skill_output_schema()["$defs"]["ChainEffect"]["properties"]

    def test_no_simple_variant_offers_an_integer_duration(self) -> None:
        for variant in skill_output_schema()["$defs"]["SimpleEffect"]["anyOf"]:
            branches = variant["properties"]["duration"]["anyOf"]
            assert {"$ref": "#/$defs/DurationTurns"} in branches
            assert not [branch for branch in branches if branch.get("type") == "integer"]

    @pytest.mark.parametrize(
        ("duration", "valid"),
        [("instant", True), ("while", True), ({"turns": 10}, True), ({"turns": 11}, False), (1500, False)],
        ids=["instant", "while", "clamp-max", "past-clamp", "bare-integer"],
    )
    def test_a_draft_duration_is_judged_by_the_request_schema(
        self, duration: str | int | dict[str, int], valid: bool
    ) -> None:
        validator = jsonschema.Draft202012Validator(skill_output_schema())

        assert validator.is_valid(_draft(SIMPLE | {"duration": duration})) is valid


class TestTheDamageTypeSettingIsOff:
    """RFC 0012 A3 with ``ISEKAI_TYPED_EFFECTS`` off (the default): the model's view does not move (D-SCHEMA).

    ``UNEXPOSED_SIMPLE_EFFECT_FIELDS`` holds the field back while nothing is
    offered, so the derived schema is byte-identical and every recorded prompt
    hash stands. The autouse ``typed_effects_off`` pin is this class's state.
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
    def test_no_type_value_is_offered_to_the_model(self, value: str) -> None:
        """Nothing is offered while the setting is off, so ``dark`` and ``light`` a fortiori are not."""
        assert f'"{value}"' not in json.dumps(skill_output_schema())

    @pytest.mark.parametrize("path", validate.iter_fixtures("skill", "valid"), ids=lambda path: path.name)
    def test_every_golden_skill_round_trips_untyped(self, path: Path) -> None:
        dumped = validate.round_trip("skill", doc_fixture("skill", "valid", path.name))

        assert "damage_type" not in json.dumps(dumped)

    def test_nothing_is_offered_and_the_field_is_held_back(self) -> None:
        assert offered_damage_types() == ()
        assert UNEXPOSED_SIMPLE_EFFECT_FIELDS == ("damage_type",)


def _simple_variants(schema: dict[str, Any]) -> list[dict[str, Any]]:
    variants: list[dict[str, Any]] = schema["$defs"]["SimpleEffect"]["anyOf"]
    return variants


@pytest.mark.usefixtures("typed_effects_on")
class TestTheDamageTypeSettingIsOn:
    """RFC 0012 A3 with ``ISEKAI_TYPED_EFFECTS`` on: heat, chill and shock are offered, optionally, never null."""

    def test_the_offered_types_are_the_enabled_ones_in_contract_order(self) -> None:
        assert offered_damage_types() == (DamageType.HEAT, DamageType.CHILL, DamageType.SHOCK)

    def test_the_schema_lists_exactly_the_enabled_vocabulary(self) -> None:
        enum = skill_output_schema()["$defs"]["DamageType"]["enum"]

        assert enum == ["heat", "chill", "shock"]
        assert enum == [member.value for member in DamageType if member not in common.DISABLED_DAMAGE_TYPES]

    def test_one_definition_carries_the_types_and_no_reserved_value_appears(self) -> None:
        schema = skill_output_schema()
        encoded = json.dumps(schema)

        carriers = [name for name, definition in schema["$defs"].items() if "heat" in json.dumps(definition)]
        assert carriers == ["DamageType"]
        assert '"dark"' not in encoded
        assert '"light"' not in encoded

    def test_every_simple_variant_carries_an_optional_bare_reference(self) -> None:
        variants = _simple_variants(skill_output_schema())

        assert variants
        for variant in variants:
            assert variant["properties"]["damage_type"] == {"$ref": "#/$defs/DamageType"}
            assert "damage_type" not in variant["required"]

    @pytest.mark.parametrize("value", ["heat", "chill", "shock"])
    @pytest.mark.parametrize(
        "effect",
        [
            SIMPLE,
            SIMPLE | {"target": "verb.strike.cost", "op": "add", "value": -1.0},
            SIMPLE | {"target": "attr.dex", "op": "add", "value": 1.0},
            SIMPLE | {"target": "resource.hp.max", "op": "add", "value": 2.0},
        ],
        ids=["strike-power", "cost", "attr", "resource"],
    )
    def test_a_typed_effect_on_every_target_group_is_accepted(self, effect: dict[str, Any], value: str) -> None:
        jsonschema.Draft202012Validator(skill_output_schema()).validate(_draft(effect | {"damage_type": value}))

    @pytest.mark.parametrize("value", ["dark", "light", None, "magic"])
    def test_a_disabled_null_or_unknown_type_is_refused(self, value: str | None) -> None:
        validator = jsonschema.Draft202012Validator(skill_output_schema())

        assert not validator.is_valid(_draft(SIMPLE | {"damage_type": value}))

    @pytest.mark.parametrize(
        "effect",
        [
            {"form": "chain", "from": "dodge", "to": "strike", "window_turns": 1},
            {"form": "convert", "from": "hp", "to": "will", "ratio": 0.15},
            {"form": "aura", "radius": 96.0, "disposition_delta": 0.1, "when": None},
        ],
        ids=["chain", "convert", "aura"],
    )
    def test_a_composed_effect_may_not_carry_a_type(self, effect: dict[str, Any]) -> None:
        validator = jsonschema.Draft202012Validator(skill_output_schema())

        validator.validate(_draft(effect))
        assert not validator.is_valid(_draft(effect | {"damage_type": "heat"}))

    def test_an_untyped_draft_stays_valid(self) -> None:
        jsonschema.Draft202012Validator(skill_output_schema()).validate(_draft(SIMPLE))

    @pytest.mark.parametrize("needle", ['"ShapeEffect"', "duration_ticks"])
    def test_the_shape_form_stays_held_back(self, needle: str) -> None:
        assert needle not in json.dumps(skill_output_schema())

    def test_the_offered_schema_is_the_flag_on_snapshot(self) -> None:
        response_format = prompt_response_format(FLAG_ON_SNAPSHOT_PATH.read_text())

        assert response_format is not None
        assert skill_output_schema() == response_format["json_schema"]["schema"]

    def test_enabling_a_reserved_type_is_one_constant(self, monkeypatch: pytest.MonkeyPatch) -> None:
        """The offered set is read at call time, so the constant moves the enum without a reload (R7)."""
        monkeypatch.setattr(common, "DISABLED_DAMAGE_TYPES", frozenset())

        assert skill_output_schema()["$defs"]["DamageType"]["enum"] == DAMAGE_TYPE_VALUES

    def test_every_type_disabled_offers_the_setting_off_schema(self, monkeypatch: pytest.MonkeyPatch) -> None:
        """An empty enum is unsatisfiable, so nothing offered takes the held-back shape (A10)."""
        monkeypatch.setattr(common, "DISABLED_DAMAGE_TYPES", frozenset(DamageType))
        response_format = prompt_response_format(SNAPSHOT_PATH.read_text())

        assert offered_damage_types() == ()
        assert response_format is not None
        assert skill_output_schema() == response_format["json_schema"]["schema"]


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

    @pytest.mark.parametrize("field", sorted(WORLD_CONDITION_FIELDS))
    def test_a_world_field_when_is_refused_by_the_model_schema(self, field: str) -> None:
        leaf = {"field": field, "op": "eq", "value": 1 if field == "opponents_in_reach" else "heat"}

        assert not jsonschema.Draft202012Validator(skill_output_schema()).is_valid(_draft(SIMPLE | {"when": leaf}))

    def test_the_mining_prompt_advertises_exactly_the_where_fields(self) -> None:
        """The mining excerpt and the compiler agree with no prompt hash moving (R2)."""
        fields = motif_grammar_excerpt()["context"]["fields"]

        assert fields == sorted(WHERE_CONDITION_FIELDS - UNEXPOSED_WHERE_FIELDS)
        assert "infused_type" not in fields
        assert "streak" not in fields


def _leaf_branches(schema: dict[str, Any]) -> list[dict[str, Any]]:
    branches: list[dict[str, Any]] = schema["$defs"]["LeafCondition"]["anyOf"]
    return branches


class TestTheHpPctThresholdIsAPercent:
    """D-PCT (RFC 0013 S3): ``hp_pct`` gets its own branches, offered as 1..100 with a description (D-SCHEMA).

    The narrowing replaces no check: the contract accepts exactly 0 too, and
    above 100, and the validator stays authoritative.
    """

    SHARED_NUMBER_FIELDS = (
        "distance",
        "enemies_in_range",
        "exhaustion",
        "floor",
        "mana_pct",
        "ms_since_last_verb",
        "telegraph_tier",
    )

    def _hp_branches(self) -> dict[str, dict[str, Any]]:
        found = {}
        for branch in _leaf_branches(skill_output_schema()):
            properties = branch["properties"]
            if properties["field"]["enum"] == ["hp_pct"]:
                found["in" if properties["op"]["enum"] == ["in"] else "ops"] = properties
        return found

    def test_hp_pct_has_its_own_two_branches(self) -> None:
        branches = self._hp_branches()

        assert set(branches) == {"ops", "in"}
        assert branches["ops"]["op"]["enum"] == ["eq", "ne", "lt", "le", "gt", "ge"]
        assert branches["in"]["op"]["enum"] == ["in"]

    def test_the_value_is_a_described_number_from_1_to_100(self) -> None:
        branches = self._hp_branches()
        ops_value = branches["ops"]["value"]
        in_value = branches["in"]["value"]

        assert ops_value == {"type": "number", "minimum": 1, "maximum": 100, "description": ops_value["description"]}
        assert in_value == {
            "type": "array",
            "items": {"type": "number", "minimum": 1, "maximum": 100},
            "description": in_value["description"],
        }
        for description in (ops_value["description"], in_value["description"]):
            assert "percent" in description
            assert "0 to 100" in description
        assert ops_value["description"] == common.HP_PCT_MODEL_DESCRIPTION

    def test_the_description_is_the_only_one_in_the_schema(self) -> None:
        assert json.dumps(skill_output_schema()).count('"description"') == 2

    def test_hp_pct_left_the_shared_number_group(self) -> None:
        shared = [
            branch["properties"]
            for branch in _leaf_branches(skill_output_schema())
            if "distance" in branch["properties"]["field"]["enum"]
        ]

        assert len(shared) == 2
        for properties in shared:
            assert tuple(properties["field"]["enum"]) == self.SHARED_NUMBER_FIELDS
        assert shared[0]["value"] == {"type": "number"}
        assert shared[1]["value"] == {"type": "array", "items": {"type": "number"}}

    @pytest.mark.parametrize(("value", "valid"), [(0.5, False), (0.25, False), (30, True), (1, True), (100, True)])
    def test_the_request_schema_judges_a_hp_pct_threshold(self, value: float, valid: bool) -> None:
        leaf = {"field": "hp_pct", "op": "lt", "value": value}

        assert (
            jsonschema.Draft202012Validator(skill_output_schema()).is_valid(_draft(SIMPLE | {"when": leaf})) is valid
        )


class TestTheShapeSettingIsOff:
    """RFC 0012 S4 added the ``shape`` form to the contract; A7 offers it only behind ``ISEKAI_SHAPE_EFFECTS``.

    With the setting off (the autouse default) ``UNEXPOSED_EFFECT_FORMS`` is the
    hold-back that keeps the derived schema byte-identical, so every recorded
    prompt hash stands.
    """

    def test_the_derived_schema_is_still_the_recorded_snapshot(self) -> None:
        response_format = prompt_response_format(SNAPSHOT_PATH.read_text())

        assert response_format is not None
        assert skill_output_schema() == response_format["json_schema"]["schema"]

    def test_the_held_back_form_is_the_shape(self) -> None:
        assert settings.shape_effects is False
        assert shape_offered() is False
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


def _shape(**overrides: object) -> dict[str, Any]:
    return {**SHAPE_DEFAULTS, "form": "shape"} | overrides


@pytest.mark.usefixtures("shape_effects_on")
class TestTheShapeSettingIsOn:
    """RFC 0012 A7: with ``ISEKAI_SHAPE_EFFECTS`` on, the schema offers the shape form inside its clamps."""

    def test_the_effects_union_gains_the_shape_branch(self) -> None:
        branches = skill_output_schema()["properties"]["effects"]["items"]["anyOf"]

        assert branches == [
            {"$ref": "#/$defs/SimpleEffect"},
            {"$ref": "#/$defs/ChainEffect"},
            {"$ref": "#/$defs/ConvertEffect"},
            {"$ref": "#/$defs/AuraEffect"},
            {"$ref": "#/$defs/ShapeEffect"},
        ]

    def test_the_shape_ranges_are_the_a7_clamps_as_integers(self) -> None:
        properties = skill_output_schema()["$defs"]["ShapeEffect"]["properties"]

        for field, bounds in (
            ("radius", clamps.SHAPE_RADIUS_CLAMP),
            ("intensity", clamps.SHAPE_INTENSITY_CLAMP),
            ("duration_ticks", clamps.SHAPE_DURATION_TICKS_CLAMP),
        ):
            assert properties[field]["type"] == "integer"
            assert (properties[field]["minimum"], properties[field]["maximum"]) == bounds
            assert type(properties[field]["minimum"]) is int
            assert type(properties[field]["maximum"]) is int

    def test_the_shape_type_resolves_to_the_enabled_types(self) -> None:
        schema = skill_output_schema()
        shape = resolve_ref(schema, {"$ref": "#/$defs/ShapeEffect"})

        damage_type = resolve_ref(schema, shape["properties"]["damage_type"])

        assert damage_type["enum"] == [
            member.value for member in DamageType if member not in common.DISABLED_DAMAGE_TYPES
        ]
        assert damage_type["enum"] == [member.value for member in enabled_damage_types()]
        assert '"dark"' not in json.dumps(schema)
        assert '"light"' not in json.dumps(schema)

    def test_with_typed_off_no_simple_variant_carries_a_type_and_no_reference_dangles(self) -> None:
        """The trap: the shape keeps ``DamageType`` alive, and it must not leak onto a simple effect."""
        schema = skill_output_schema()

        assert offered_damage_types() == ()
        for variant in _simple_variants(schema):
            assert "damage_type" not in variant["properties"]
        assert "DamageType" in schema["$defs"]
        assert dangling_refs(schema) == []

    @pytest.mark.usefixtures("typed_effects_on")
    def test_with_both_on_the_simple_variants_and_the_shape_share_one_definition(self) -> None:
        schema = skill_output_schema()

        for variant in _simple_variants(schema):
            assert variant["properties"]["damage_type"] == {"$ref": "#/$defs/DamageType"}
        assert schema["$defs"]["ShapeEffect"]["properties"]["damage_type"] == {"$ref": "#/$defs/DamageType"}
        assert dangling_refs(schema) == []

    @pytest.mark.parametrize(
        "overrides", [{}, {"radius": 1, "intensity": 1, "duration_ticks": 700}, {"radius": 6, "intensity": 60}]
    )
    def test_a_shape_inside_its_clamps_is_accepted(self, overrides: dict[str, Any]) -> None:
        jsonschema.Draft202012Validator(skill_output_schema()).validate(_draft(_shape(**overrides)))

    @pytest.mark.parametrize(
        "shape",
        [
            _shape(radius=7),
            _shape(intensity=61),
            _shape(duration_ticks=7001),
            _shape(duration_ticks=699),
            _shape(damage_type="dark"),
            _shape(damage_type="light"),
            _shape(damage_type=None),
            _shape(damage_type="magic"),
            {key: value for key, value in _shape().items() if key != "damage_type"},
            {key: value for key, value in _shape().items() if key != "duration_ticks"},
            _shape(radius=True),
            _shape(radius=2.5),
            _shape(intensity="12"),
            _shape(when=None),
        ],
        ids=[
            "radius-7",
            "intensity-61",
            "duration-7001",
            "duration-699",
            "dark",
            "light",
            "null-type",
            "unknown-type",
            "missing-type",
            "missing-duration",
            "bool",
            "float",
            "string",
            "extra-key",
        ],
    )
    def test_an_illegal_shape_is_refused(self, shape: dict[str, Any]) -> None:
        assert not jsonschema.Draft202012Validator(skill_output_schema()).is_valid(_draft(shape))

    def test_every_type_disabled_holds_the_shape_back(self, monkeypatch: pytest.MonkeyPatch) -> None:
        """An empty enum is unsatisfiable, so the shape takes the held-back schema (Adopted Assumption 7)."""
        monkeypatch.setattr(common, "DISABLED_DAMAGE_TYPES", frozenset(DamageType))
        response_format = prompt_response_format(SNAPSHOT_PATH.read_text())

        assert enabled_damage_types() == ()
        assert shape_offered() is False
        assert response_format is not None
        assert skill_output_schema() == response_format["json_schema"]["schema"]

    def test_the_offered_schema_is_the_shape_snapshot(self) -> None:
        response_format = prompt_response_format(SHAPE_SNAPSHOT_PATH.read_text())

        assert response_format is not None
        assert skill_output_schema() == response_format["json_schema"]["schema"]

    @pytest.mark.usefixtures("typed_effects_on")
    def test_the_both_on_schema_is_the_typed_and_shape_snapshot(self) -> None:
        response_format = prompt_response_format(TYPED_AND_SHAPE_SNAPSHOT_PATH.read_text())

        assert response_format is not None
        assert skill_output_schema() == response_format["json_schema"]["schema"]

    def test_the_schema_follows_the_setting_with_no_stale_cache(self, monkeypatch: pytest.MonkeyPatch) -> None:
        on = skill_output_schema()
        monkeypatch.setattr(settings, "shape_effects", False)
        off = skill_output_schema()
        monkeypatch.setattr(settings, "shape_effects", True)

        assert "ShapeEffect" in on["$defs"]
        assert "ShapeEffect" not in off["$defs"]
        assert "DamageType" not in off["$defs"]
        assert skill_output_schema() == on


def test_the_dangling_reference_helper_cannot_pass_vacuously() -> None:
    """``dangling_refs`` finds a reference whose target is missing, so the trap assertion above is real."""
    schema = {
        "$defs": {"Present": {"type": "string"}},
        "properties": {"a": {"$ref": "#/$defs/Present"}, "b": {"items": [{"$ref": "#/$defs/Missing"}]}},
    }

    assert dangling_refs(schema) == ["#/$defs/Missing"]
    assert resolve_ref(schema, {"$ref": "#/$defs/Present"}) == {"type": "string"}
    with pytest.raises(AssertionError, match="Missing"):
        resolve_ref(schema, {"$ref": "#/$defs/Missing"})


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

    @pytest.mark.parametrize("path", OFFERED_VALID, ids=lambda path: path.name)
    def test_every_valid_fixture_is_accepted(self, path: Path) -> None:
        """Every offered one; the stored-only ``answer`` documents are refused below."""
        validator = jsonschema.Draft202012Validator(rotation_output_schema(MOVE_BUDGET))

        validator.validate(doc_fixture("rotation", "valid", path.name))

    @pytest.mark.parametrize("path", STORED_ONLY_VALID, ids=lambda path: path.name)
    def test_a_stored_only_fixture_is_rejected_by_the_request_schema(self, path: Path) -> None:
        """RFC 0013 proposal D-ANSWER: an ``answer`` is derived and stored, never offered to the model."""
        validator = jsonschema.Draft202012Validator(rotation_output_schema(MOVE_BUDGET))

        assert not validator.is_valid(doc_fixture("rotation", "valid", path.name))

    def test_the_request_schema_is_pinned_whole(self) -> None:
        """Captured before the ``answer`` op landed: the stored grammar grew, the model-facing schema did not."""
        schema = rotation_output_schema(MOVE_BUDGET)
        dumped = json.dumps(schema, indent=2, sort_keys=True)

        assert json.loads(REQUEST_SCHEMA_PIN.read_text()) == schema
        assert REQUEST_SCHEMA_PIN.read_text() == dumped + "\n"
        assert hashlib.sha256(dumped.encode()).hexdigest() == REQUEST_SCHEMA_SHA256

    def test_the_request_schema_has_three_ops_and_no_answer(self) -> None:
        schema = rotation_output_schema(MOVE_BUDGET)

        refs = [branch["$ref"] for branch in schema["properties"]["moves"]["items"]["anyOf"]]
        assert refs == ["#/$defs/RosterMix", "#/$defs/AddStanding", "#/$defs/Lean"]
        assert "Answer" not in schema["$defs"]
        assert "answer" not in json.dumps(schema)

    @pytest.mark.parametrize("path", validate.iter_fixtures("rotation", "invalid"), ids=lambda path: path.name)
    def test_every_invalid_fixture_is_rejected(self, path: Path) -> None:
        """Every one but ``ADMITTED_BY_REQUEST_SCHEMA``, which only the validator refuses."""
        validator = jsonschema.Draft202012Validator(rotation_output_schema(MOVE_BUDGET))

        valid = validator.is_valid(doc_fixture("rotation", "invalid", path.name))

        assert valid is (path.name in ADMITTED_BY_REQUEST_SCHEMA)

    def test_the_admitted_fixture_is_still_refused_by_the_validator(self) -> None:
        [name] = ADMITTED_BY_REQUEST_SCHEMA
        raw = json.dumps(doc_fixture("rotation", "invalid", name))

        verdict = validate_reply(raw, lineages={}, shaped_floors=frozenset({1, 2, 3}))

        assert [refusal.code for refusal in verdict.refusals] == [RefusalCode.MALFORMED_MOVE]

    def test_the_lean_types_are_the_enabled_ones_and_never_the_reserved(self) -> None:
        schema = rotation_output_schema(MOVE_BUDGET)

        assert schema["$defs"]["DamageType"]["enum"] == [member.value for member in enabled_damage_types()]
        assert schema["$defs"]["DamageType"]["enum"] == ["heat", "chill", "shock"]
        encoded = json.dumps(schema)
        assert '"dark"' not in encoded
        assert '"light"' not in encoded

    def test_the_lean_has_no_null_branch_and_keeps_both_halves_optional(self) -> None:
        schema = rotation_output_schema(MOVE_BUDGET)
        lean = schema["$defs"]["Lean"]

        assert lean["properties"]["ambient"] == {"$ref": "#/$defs/LeanAmbient"}
        assert lean["properties"]["resilience"] == {"type": "integer", "minimum": 0, "maximum": 70}
        assert lean["required"] == ["op", "floor"]
        assert '"null"' not in json.dumps(schema)
        assert dangling_refs(schema) == []

    def test_the_lean_ambient_is_closed_and_clamped(self) -> None:
        ambient = rotation_output_schema(MOVE_BUDGET)["$defs"]["LeanAmbient"]

        assert ambient["required"] == ["damage_type", "intensity"]
        assert ambient["additionalProperties"] is False
        assert ambient["properties"]["damage_type"] == {"$ref": "#/$defs/DamageType"}
        intensity = ambient["properties"]["intensity"]
        assert (intensity["type"], intensity["minimum"], intensity["maximum"]) == ("integer", 1, 40)

    @pytest.mark.parametrize("lean", [{"resilience": None}, {"ambient": None}], ids=["resilience", "ambient"])
    def test_a_null_half_is_rejected(self, lean: dict[str, Any]) -> None:
        validator = jsonschema.Draft202012Validator(rotation_output_schema(MOVE_BUDGET))

        assert not validator.is_valid({"moves": [{"op": "lean", "floor": 2, **lean}]})

    def test_the_types_follow_the_disabled_set_at_call_time(self, monkeypatch: pytest.MonkeyPatch) -> None:
        monkeypatch.setattr(common, "DISABLED_DAMAGE_TYPES", frozenset({DamageType.SHOCK, DamageType.LIGHT}))

        enum = rotation_output_schema(MOVE_BUDGET)["$defs"]["DamageType"]["enum"]

        assert enum == ["heat", "chill", "dark"]

    @pytest.mark.parametrize("typed_effects", [True, False])
    def test_the_types_do_not_follow_the_typed_effects_setting(
        self, monkeypatch: pytest.MonkeyPatch, typed_effects: bool
    ) -> None:
        monkeypatch.setattr(settings, "typed_effects", typed_effects)

        assert rotation_output_schema(MOVE_BUDGET)["$defs"]["DamageType"]["enum"] == ["heat", "chill", "shock"]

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
