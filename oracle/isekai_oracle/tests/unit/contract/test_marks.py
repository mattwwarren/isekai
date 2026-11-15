"""The verb marks document (RFC 0018 S1, proposal D-MARKS, not yet in ARCHITECTURE.md).

``contract/marks/shipped.json`` holds one mark for each of the thirteen verbs,
the two modifier marks and a fallback, as stroke data every client draws. The
generic fixture sweep in ``test_fixtures.py`` judges ``fixtures/marks/`` once
``marks`` is a doc type; this suite pins what a sweep cannot: the closed sets
against their sources, the shipped file against its fixture copy, the unit
square the schema cannot fully express, and the refusals by name.
"""

from __future__ import annotations

import copy
import json
from collections.abc import Callable
from typing import Any

import pytest
from pydantic import JsonValue

from isekai_oracle.contract import common, validate

SHIPPED_PATH = validate.CONTRACT_ROOT / "marks" / "shipped.json"
FIXTURE_COPY_PATH = validate.FIXTURE_DIR / "marks" / "valid" / "01_shipped.json"
STROKE_KINDS = {"line", "arc", "dot"}
MODIFIERS = {"count", "condition"}
Mutation = Callable[[dict[str, Any]], None]


def _shipped() -> dict[str, Any]:
    document: dict[str, Any] = json.loads(SHIPPED_PATH.read_text())
    return document


def _stripped() -> JsonValue:
    return validate.strip_underscore_keys(_shipped())


def _mutated(mutation: Mutation) -> JsonValue:
    document = copy.deepcopy(_shipped())
    mutation(document)
    return validate.strip_underscore_keys(document)


def _drop_verb(doc: dict[str, Any]) -> None:
    del doc["verbs"]["soothe"]


def _add_verb(doc: dict[str, Any]) -> None:
    doc["verbs"]["levitate"] = doc["verbs"]["dodge"]


def _add_top_level_key(doc: dict[str, Any]) -> None:
    doc["palette"] = {}


def _add_stroke_key(doc: dict[str, Any]) -> None:
    doc["verbs"]["dodge"][0]["width"] = 2


def _set_kind(doc: dict[str, Any]) -> None:
    doc["verbs"]["dodge"][0] = {"kind": "curve", "points": [[0.1, 0.1], [0.9, 0.9]]}


def _set_first_point(value: object) -> Mutation:
    def apply(doc: dict[str, Any]) -> None:
        doc["verbs"]["dodge"][0]["points"][0][0] = value

    return apply


def _set_dot_radius(value: object) -> Mutation:
    def apply(doc: dict[str, Any]) -> None:
        doc["verbs"]["block"][1]["radius"] = value

    return apply


def _set_arc_angle(key: str, value: object) -> Mutation:
    def apply(doc: dict[str, Any]) -> None:
        doc["verbs"]["dodge"][1][key] = value

    return apply


def _one_point_line(doc: dict[str, Any]) -> None:
    doc["verbs"]["dodge"][0]["points"] = [[0.5, 0.5]]


def _three_number_point(doc: dict[str, Any]) -> None:
    doc["verbs"]["dodge"][0]["points"][0] = [0.5, 0.5, 0.5]


def _drop_kind(doc: dict[str, Any]) -> None:
    del doc["verbs"]["dodge"][0]["kind"]


def _stroke_not_an_object(doc: dict[str, Any]) -> None:
    doc["verbs"]["dodge"][0] = 5


def _mark_not_an_array(doc: dict[str, Any]) -> None:
    doc["verbs"]["dodge"] = "x"


def _points_not_an_array(doc: dict[str, Any]) -> None:
    doc["verbs"]["dodge"][0]["points"] = "x"


def _empty_mark(doc: dict[str, Any]) -> None:
    doc["verbs"]["dodge"] = []


def _drop_modifier(doc: dict[str, Any]) -> None:
    del doc["modifiers"]["condition"]


def _add_modifier(doc: dict[str, Any]) -> None:
    doc["modifiers"]["order"] = doc["modifiers"]["count"]


def _drop_fallback(doc: dict[str, Any]) -> None:
    del doc["fallback"]


REFUSED: dict[str, Mutation] = {
    "missing verb": _drop_verb,
    "fourteenth verb": _add_verb,
    "unknown top-level key": _add_top_level_key,
    "unknown stroke key": _add_stroke_key,
    "stroke kind curve": _set_kind,
    "coordinate above one": _set_first_point(1.01),
    "coordinate below zero": _set_first_point(-0.01),
    "boolean coordinate": _set_first_point(True),
    "string coordinate": _set_first_point("0.5"),
    "radius zero": _set_dot_radius(0),
    "radius above half": _set_dot_radius(0.6),
    "string radius": _set_dot_radius("0.1"),
    "arc from above range": _set_arc_angle("from", 360.5),
    "arc to below range": _set_arc_angle("to", -360.5),
    "string angle": _set_arc_angle("to", "90"),
    "line with one point": _one_point_line,
    "point with three numbers": _three_number_point,
    "stroke without a kind": _drop_kind,
    "stroke that is not an object": _stroke_not_an_object,
    "mark that is not an array": _mark_not_an_array,
    "points that are not an array": _points_not_an_array,
    "empty mark": _empty_mark,
    "missing modifier": _drop_modifier,
    "extra modifier": _add_modifier,
    "missing fallback": _drop_fallback,
}

ACCEPTED: dict[str, Mutation] = {
    "coordinate zero": _set_first_point(0),
    "coordinate one": _set_first_point(1),
    "radius half": _set_dot_radius(0.5),
    "arc from at the floor": _set_arc_angle("from", -360),
    "arc to at the ceiling": _set_arc_angle("to", 360),
}


def _schema() -> dict[str, Any]:
    return validate.load_schema("marks")


def _stroke_kinds(schema: dict[str, Any]) -> set[str]:
    return {branch["properties"]["kind"]["const"] for branch in schema["$defs"]["stroke"]["oneOf"]}


def _marks(document: dict[str, Any]) -> dict[str, list[dict[str, Any]]]:
    """Every mark in the document, the fallback under its own name."""
    named: dict[str, list[dict[str, Any]]] = {
        **{f"verb:{name}": mark for name, mark in document["verbs"].items()},
        **{f"modifier:{name}": mark for name, mark in document["modifiers"].items()},
    }
    named["fallback"] = document["fallback"]
    return named


def _extent(stroke: dict[str, Any]) -> list[tuple[float, float]]:
    """The least and greatest x and y a stroke reaches, as two corner points."""
    if stroke["kind"] == "line":
        points = stroke["points"]
        return [
            (min(p[0] for p in points), min(p[1] for p in points)),
            (max(p[0] for p in points), max(p[1] for p in points)),
        ]
    (x, y), radius = stroke["center"], stroke["radius"]
    return [(x - radius, y - radius), (x + radius, y + radius)]


def test_verb_keys_equal_the_common_verb_enum_and_the_python_enum() -> None:
    verbs = _schema()["properties"]["verbs"]
    common_enum = set(validate.load_schema("common")["$defs"]["verb"]["enum"])
    assert set(verbs["required"]) == common_enum
    assert set(verbs["properties"]) == common_enum
    assert common_enum == {verb.value for verb in common.Verb}
    assert verbs["additionalProperties"] is False


def test_the_modifier_and_stroke_kind_sets_are_closed() -> None:
    schema = _schema()
    modifiers = schema["properties"]["modifiers"]
    assert set(modifiers["required"]) == MODIFIERS
    assert set(modifiers["properties"]) == MODIFIERS
    assert modifiers["additionalProperties"] is False
    assert _stroke_kinds(schema) == STROKE_KINDS
    assert schema["additionalProperties"] is False
    assert set(schema["required"]) == {"verbs", "modifiers", "fallback"}
    for branch in schema["$defs"]["stroke"]["oneOf"]:
        assert branch["additionalProperties"] is False


def test_the_shipped_document_is_valid_by_both_validators() -> None:
    check = validate.check_document("marks", _stripped())
    assert check.schema_valid, check.detail
    assert check.pydantic_valid, check.detail


def test_the_shipped_document_names_the_thirteen_verbs_and_two_modifiers() -> None:
    document = _shipped()
    assert set(document["verbs"]) == {verb.value for verb in common.Verb}
    assert set(document["modifiers"]) == MODIFIERS


def test_the_fixture_copy_is_byte_identical_to_the_shipped_document() -> None:
    assert FIXTURE_COPY_PATH.read_bytes() == SHIPPED_PATH.read_bytes()


def test_every_shipped_stroke_stays_inside_the_unit_square() -> None:
    for name, mark in _marks(_shipped()).items():
        for index, stroke in enumerate(mark):
            low, high = _extent(stroke)
            assert min(low) >= 0, f"{name} stroke {index} leaves the box at the low edge"
            assert max(high) <= 1, f"{name} stroke {index} leaves the box at the high edge"


def test_the_marks_are_pairwise_distinct_and_the_fallback_is_none_of_them() -> None:
    named = _marks(_shipped())
    encoded = {name: json.dumps(mark, sort_keys=True) for name, mark in named.items()}
    assert len(set(encoded.values())) == len(encoded) == len(common.Verb) + len(MODIFIERS) + 1
    others = {value for name, value in encoded.items() if name != "fallback"}
    assert encoded["fallback"] not in others


@pytest.mark.parametrize("label", list(REFUSED))
def test_a_violation_is_refused_by_both_validators(label: str) -> None:
    check = validate.check_document("marks", _mutated(REFUSED[label]))
    assert not check.schema_valid, label
    assert not check.pydantic_valid, label


@pytest.mark.parametrize("label", list(ACCEPTED))
def test_a_bound_itself_is_accepted_by_both_validators(label: str) -> None:
    check = validate.check_document("marks", _mutated(ACCEPTED[label]))
    assert check.schema_valid, f"{label}: {check.detail}"
    assert check.pydantic_valid, f"{label}: {check.detail}"


def test_the_document_survives_a_model_round_trip() -> None:
    document = _stripped()
    assert validate.round_trip("marks", document) == document
