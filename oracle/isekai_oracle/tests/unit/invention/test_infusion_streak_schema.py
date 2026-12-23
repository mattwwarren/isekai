"""The derived skill schema and mining excerpt under infusion, fallback, streak and the clash (RFC 0015 S3, RFC 0020 S2).

Sits beside ``test_schema.py`` and ``test_body_pool_schema.py``: these
assertions pin what S3 must not move. ``EventCtx`` now references
``DamageType`` through ``infused_type``, so the skill schema's narrowed
``DamageType`` must survive the context merge (R6), and the two new ``where``
fields compile without reaching the mining model (R7). RFC 0020 S2 adds
``met_by``, ``pressure`` and ``opening`` under the same two hold-backs: no
``MetBy`` definition reaches the skill schema, and the excerpt does not list them.
"""

from __future__ import annotations

import json

import pytest

from isekai_oracle.contract.common import WHERE_CONDITION_FIELDS
from isekai_oracle.invention.prompt import motif_grammar_excerpt
from isekai_oracle.invention.schema import (
    UNEXPOSED_WHERE_FIELDS,
    enabled_damage_types,
    offered_damage_types,
    shape_offered,
    skill_output_schema,
)
from isekai_oracle.motifs.compiler import compile_motif

S1_WHERE_FIELDS = [
    "distance",
    "enemies_in_range",
    "exhaustion",
    "floor",
    "hp_pct",
    "last_verbs",
    "mana_pct",
    "ms_since_last_verb",
    "red",
    "social_break",
    "target_kind",
    "target_will_pct",
    "telegraph_tier",
]
"""The thirteen ``where`` fields the mining prompt listed before S3; it must still list exactly these."""


def _assert_damage_type_is_narrowed_or_absent() -> None:
    definitions = skill_output_schema()["$defs"]
    shown = offered_damage_types() or (enabled_damage_types() if shape_offered() else ())
    if not shown:
        assert "DamageType" not in definitions
        return
    assert definitions["DamageType"]["enum"] == [member.value for member in shown]
    assert "dark" not in definitions["DamageType"]["enum"]
    assert "light" not in definitions["DamageType"]["enum"]


@pytest.mark.parametrize("name", ["infused_type", "streak", "fallback"])
def test_the_skill_schema_never_names_a_new_field(name: str) -> None:
    assert f'"{name}"' not in json.dumps(skill_output_schema(), sort_keys=True)


def test_damage_type_is_absent_with_typed_and_shape_effects_off() -> None:
    assert "DamageType" not in skill_output_schema()["$defs"]
    _assert_damage_type_is_narrowed_or_absent()


@pytest.mark.usefixtures("typed_effects_on")
def test_damage_type_stays_narrowed_with_typed_effects_on() -> None:
    _assert_damage_type_is_narrowed_or_absent()
    assert "DamageType" in skill_output_schema()["$defs"]


@pytest.mark.usefixtures("shape_effects_on")
def test_damage_type_stays_narrowed_with_shape_effects_on() -> None:
    _assert_damage_type_is_narrowed_or_absent()
    assert "DamageType" in skill_output_schema()["$defs"]


def _assert_the_skill_schema_names_no_clash_field() -> None:
    schema = skill_output_schema()
    assert "MetBy" not in schema["$defs"]
    dumped = json.dumps(schema, sort_keys=True)
    for name in ("met_by", "pressure", "opening"):
        assert f'"{name}"' not in dumped


def test_the_skill_schema_names_no_clash_field_with_typed_and_shape_effects_off() -> None:
    _assert_the_skill_schema_names_no_clash_field()


@pytest.mark.usefixtures("typed_effects_on")
def test_the_skill_schema_names_no_clash_field_with_typed_effects_on() -> None:
    _assert_the_skill_schema_names_no_clash_field()


@pytest.mark.usefixtures("shape_effects_on")
def test_the_skill_schema_names_no_clash_field_with_shape_effects_on() -> None:
    _assert_the_skill_schema_names_no_clash_field()


def test_unexposed_where_fields_are_the_five_held_back_where_fields() -> None:
    assert frozenset({"infused_type", "streak", "met_by", "pressure", "opening"}) == UNEXPOSED_WHERE_FIELDS
    assert UNEXPOSED_WHERE_FIELDS <= WHERE_CONDITION_FIELDS


def test_the_mining_excerpt_is_byte_stable_at_the_thirteen_s1_fields() -> None:
    assert motif_grammar_excerpt()["context"]["fields"] == S1_WHERE_FIELDS


@pytest.mark.parametrize(
    "where",
    [
        {"field": "infused_type", "op": "eq", "value": "heat"},
        {"field": "infused_type", "op": "in", "value": ["chill", "shock"]},
        {"field": "streak", "op": "ge", "value": 2},
        {"field": "streak", "op": "in", "value": [0, 1]},
        {"field": "met_by", "op": "in", "value": ["dodge", "counter"]},
        {"field": "pressure", "op": "ge", "value": 1.2},
        {"field": "opening", "op": "eq", "value": True},
    ],
)
def test_the_mining_compile_path_accepts_each_new_where_field(where: dict[str, object]) -> None:
    document = {
        "id": "motif:mined-streak",
        "kind": "context",
        "threshold": 3,
        "decay_half_life_s": 600,
        "pattern": {"verb": "strike", "where": where},
    }

    compiled = compile_motif(document)

    assert compiled.motif.id == "motif:mined-streak"
    assert where["field"] not in motif_grammar_excerpt()["context"]["fields"]
