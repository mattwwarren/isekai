"""The derived skill schema and mining excerpt under the body pool (RFC 0015 S1).

Sits beside ``test_schema.py`` rather than inside it: these assertions pin what
the S1 change moves in the derived schema and the mining prompt
(``resource.body.max`` in the target enum, ``RedRoll.pool``, the ``RedPool``
def, and ``body_pct`` kept out of every condition field set). Each one guards a
hash-input pin in ``auto-dev-impl`` Phase 2 step 6.
"""

from __future__ import annotations

import json

from isekai_oracle.contract.common import WHERE_CONDITION_FIELDS
from isekai_oracle.invention.prompt import motif_grammar_excerpt
from isekai_oracle.invention.schema import UNEXPOSED_WHERE_FIELDS, skill_output_schema


def _enum_lists(node: object) -> list[list[object]]:
    """Every ``enum`` list anywhere in a JSON-like tree."""
    found: list[list[object]] = []
    if isinstance(node, dict):
        for key, value in node.items():
            if key == "enum" and isinstance(value, list):
                found.append(value)
            found.extend(_enum_lists(value))
    elif isinstance(node, list):
        for item in node:
            found.extend(_enum_lists(item))
    return found


def _named_defs(node: object, name: str) -> list[object]:
    """Every value stored under ``name`` inside a ``$defs`` or ``definitions`` map."""
    found: list[object] = []
    if isinstance(node, dict):
        for key, value in node.items():
            if key in ("$defs", "definitions") and isinstance(value, dict) and name in value:
                found.append(value[name])
            found.extend(_named_defs(value, name))
    elif isinstance(node, list):
        for item in node:
            found.extend(_named_defs(item, name))
    return found


def test_the_target_enum_gains_resource_body_max_beside_mana_max() -> None:
    target_enums = [enum for enum in _enum_lists(skill_output_schema()) if "resource.mana.max" in enum]

    assert target_enums
    for enum in target_enums:
        assert "resource.body.max" in enum


def test_the_red_pool_def_is_exactly_body_then_mana() -> None:
    pool_defs = _named_defs(skill_output_schema(), "RedPool")

    assert pool_defs == [{"enum": ["body", "mana"], "type": "string"}]


def test_red_roll_pool_is_an_optional_red_pool_reference() -> None:
    red_rolls = _named_defs(skill_output_schema(), "RedRoll")

    assert red_rolls
    for red_roll in red_rolls:
        assert isinstance(red_roll, dict)
        properties = red_roll["properties"]
        assert isinstance(properties, dict)
        assert properties["pool"] == {"anyOf": [{"$ref": "#/$defs/RedPool"}, {"type": "null"}]}


def test_no_schema_branch_names_body_pct_as_a_condition_field() -> None:
    schema_text = json.dumps(skill_output_schema(), sort_keys=True)

    assert "body_pct" not in schema_text


def test_the_mining_excerpt_lists_exactly_the_where_fields_and_not_body_pct() -> None:
    fields = motif_grammar_excerpt()["context"]["fields"]

    assert fields == sorted(WHERE_CONDITION_FIELDS - UNEXPOSED_WHERE_FIELDS)
    assert "body_pct" not in fields
    assert "infused_type" not in fields
    assert "streak" not in fields
