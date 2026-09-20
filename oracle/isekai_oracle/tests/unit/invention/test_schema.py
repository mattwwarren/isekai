"""The generation schema accepts varied mechanics and refuses unusable structure."""

from __future__ import annotations

import json
from typing import Any

import jsonschema
import pytest

from isekai_oracle.contract.skill import Provenance
from isekai_oracle.invention.parse import parse_skill_document
from isekai_oracle.invention.prompt import effect_grammar_excerpt
from isekai_oracle.invention.schema import skill_output_schema
from isekai_oracle.skills.validator import validate

SIMPLE = {"target": "verb.strike.power", "op": "mul", "value": 1.05, "when": None, "duration": "instant"}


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
    result = validate(document, difficulty_tier=1, lineage_depth=0)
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
    ],
)
def test_invalid_or_unsupported_effect_structure_is_refused(effect: dict[str, Any]) -> None:
    assert not jsonschema.Draft202012Validator(skill_output_schema()).is_valid(_draft(effect))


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
