"""One entry point compiles every motif, and a refusal names the field it refused."""

from __future__ import annotations

from typing import Any

import pytest

from isekai_oracle.contract.common import MotifKind
from isekai_oracle.motifs import MotifCompileError, compile_motif

SEQUENCE_DOC: dict[str, Any] = {
    "id": "dodge_then_strike",
    "kind": "sequence",
    "threshold": 12,
    "decay_half_life_s": 120,
    "pattern": {"steps": [{"verb": "dodge"}, {"verb": "strike", "outcome": "success"}], "max_gap_turns": 1},
}

CONTEXT_DOC: dict[str, Any] = {
    "id": "dodge_low_hp",
    "kind": "context",
    "threshold": 8,
    "decay_half_life_s": 180,
    "pattern": {"verb": "dodge", "where": {"field": "hp_pct", "op": "lt", "value": 25}},
}

FREQUENCY_DOC: dict[str, Any] = {
    "id": "dodge_burst",
    "kind": "frequency",
    "threshold": 10,
    "decay_half_life_s": 90,
    "pattern": {"verb": "dodge", "count": 3, "span_turns": 3},
}

SOCIAL_DOC: dict[str, Any] = {
    "id": "observe_then_persuade",
    "kind": "social",
    "threshold": 6,
    "decay_half_life_s": 240,
    "pattern": {"steps": [{"verb": "observe"}, {"verb": "persuade"}], "same_target": True, "max_gap_turns": 6},
}

VALID_DOCS = [
    (SEQUENCE_DOC, MotifKind.SEQUENCE),
    (CONTEXT_DOC, MotifKind.CONTEXT),
    (FREQUENCY_DOC, MotifKind.FREQUENCY),
    (SOCIAL_DOC, MotifKind.SOCIAL),
]


def _without(doc: dict[str, Any], key: str) -> dict[str, Any]:
    pattern = {k: v for k, v in doc["pattern"].items() if k != key}
    return {**doc, "pattern": pattern}


@pytest.mark.parametrize("case", VALID_DOCS, ids=lambda case: str(case[1]))
def test_each_kind_compiles(case: tuple[dict[str, Any], MotifKind]) -> None:
    doc, kind = case

    compiled = compile_motif(doc)

    assert compiled.motif.kind is kind
    assert compiled.motif.id == doc["id"]


def test_compiling_does_not_mutate_the_source_document() -> None:
    doc = dict(SEQUENCE_DOC)

    compile_motif(doc)

    assert doc == SEQUENCE_DOC


REJECTIONS: list[tuple[str, dict[str, Any], str]] = [
    ("sequence missing steps", _without(SEQUENCE_DOC, "steps"), "pattern.steps"),
    ("context missing where", _without(CONTEXT_DOC, "where"), "pattern.where"),
    (
        "frequency count below one",
        {**FREQUENCY_DOC, "pattern": {**FREQUENCY_DOC["pattern"], "count": 0}},
        "pattern.count",
    ),
    ("social missing same_target", _without(SOCIAL_DOC, "same_target"), "pattern.same_target"),
    ("unknown top level key", {**SEQUENCE_DOC, "colour": "red"}, "colour"),
    ("unknown kind", {**SEQUENCE_DOC, "kind": "vibes"}, "kind"),
    ("empty id", {**SEQUENCE_DOC, "id": ""}, "id"),
]


@pytest.mark.parametrize("case", REJECTIONS, ids=lambda case: case[0])
def test_malformed_motifs_are_rejected_naming_the_field(case: tuple[str, dict[str, Any], str]) -> None:
    _label, doc, expected_field = case

    with pytest.raises(MotifCompileError) as excinfo:
        compile_motif(doc)

    assert expected_field in str(excinfo.value)


def test_a_non_mapping_document_is_rejected() -> None:
    with pytest.raises(MotifCompileError):
        compile_motif({"id": "nope"})


def _with_where(where: dict[str, Any]) -> dict[str, Any]:
    return {**CONTEXT_DOC, "pattern": {**CONTEXT_DOC["pattern"], "where": where}}


CONDITION_REJECTIONS: list[tuple[str, dict[str, Any], str, str]] = [
    (
        "world field in where",
        {"all": [{"field": "hp_pct", "op": "lt", "value": 25}, {"field": "terrain", "op": "eq", "value": "heat"}]},
        "condition_world_field_in_where",
        "Condition field terrain reads the world and is legal under an effect's when only.",
    ),
    (
        "unknown field",
        {"field": "a model-invented field", "op": "eq", "value": 1},
        "condition_unknown_field",
        "A condition names a field the contract does not have.",
    ),
    (
        "wrong value type",
        {"not": {"field": "enemies_in_range", "op": "ge", "value": "a model-invented value"}},
        "condition_value_type",
        "The value of a condition on enemies_in_range is not the type that field holds.",
    ),
    (
        "fraction threshold on hp_pct",
        {"field": "hp_pct", "op": "ge", "value": 0.5},
        "condition_pct_threshold",
        "A threshold on condition field hp_pct is a percent: exactly 0, or at least 1.",
    ),
]


@pytest.mark.parametrize("case", CONDITION_REJECTIONS, ids=lambda case: case[0])
def test_a_bad_where_carries_its_condition_code(case: tuple[str, dict[str, Any], str, str]) -> None:
    """RFC 0012 S3: the code is read off the error type; the message is a fixed sentence, never the model's value."""
    _label, where, code, sentence = case

    with pytest.raises(MotifCompileError) as excinfo:
        compile_motif(_with_where(where))

    assert excinfo.value.code == code
    assert sentence in str(excinfo.value)
    assert "a model-invented" not in str(excinfo.value)


def test_a_non_condition_refusal_carries_no_code() -> None:
    with pytest.raises(MotifCompileError) as excinfo:
        compile_motif(_without(SEQUENCE_DOC, "steps"))

    assert excinfo.value.code is None


@pytest.mark.parametrize(
    "where",
    [
        {"field": "social_break", "op": "eq", "value": "yield"},
        {"field": "red", "op": "ne", "value": None},
        {"field": "red", "op": "eq", "value": {"deficit_pct": 10, "chance": 0.5, "success": False}},
    ],
    ids=["social_break", "red ne null", "red eq roll"],
)
def test_a_where_on_a_resolution_field_compiles(where: dict[str, Any]) -> None:
    compiled = compile_motif(_with_where(where))

    assert compiled.motif.kind is MotifKind.CONTEXT
