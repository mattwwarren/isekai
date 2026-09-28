"""One entry point compiles every motif, and a refusal names the field it refused."""

from __future__ import annotations

from typing import Any

import pytest

from isekai_oracle.contract.common import MotifKind
from isekai_oracle.motifs import MotifCompileError, compile_motif

SEQUENCE_DOC: dict[str, Any] = {
    "id": "dodge_then_strike",
    "kind": "sequence",
    "window_ticks": 2000,
    "threshold": 12,
    "decay_half_life_s": 120,
    "pattern": {"steps": [{"verb": "dodge"}, {"verb": "strike", "outcome": "success"}], "max_gap_turns": 1},
}

CONTEXT_DOC: dict[str, Any] = {
    "id": "dodge_low_hp",
    "kind": "context",
    "window_ticks": 1000,
    "threshold": 8,
    "decay_half_life_s": 180,
    "pattern": {"verb": "dodge", "where": {"field": "hp_pct", "op": "lt", "value": 25}},
}

FREQUENCY_DOC: dict[str, Any] = {
    "id": "dodge_burst",
    "kind": "frequency",
    "window_ticks": 2000,
    "threshold": 10,
    "decay_half_life_s": 90,
    "pattern": {"verb": "dodge", "count": 3, "span_turns": 3},
}

SOCIAL_DOC: dict[str, Any] = {
    "id": "observe_then_persuade",
    "kind": "social",
    "window_ticks": 8000,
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
