"""The rider table (RFC 0014 S1, proposals D-RIDERTABLE, D-RIDERSCALE, D-RIDERSTACK, not yet in ARCHITECTURE.md).

``common.json``'s ``$defs/rider`` names what a typed blow, or a typed hazard
tick, attaches to the body it lands on. No document validates against it, so
its ``const`` is pinned here and in the game's ``test_rider_table.gd``, not by
any schema check. The vectors in ``contract/fixtures/rider_vectors/`` hold the
magnitudes, which are tuning: this file pins their shape (the directory, the
header keys, each case's consistency with the table) and never their values,
and it reads no reader module and does not evaluate the formula. The readers
(A1 for the oracle, B1 for the game) prove parity against the values.
"""

from __future__ import annotations

import json

from pydantic import JsonValue

from isekai_oracle.contract import common, validate

RIDER_VECTORS_DIR = validate.FIXTURE_DIR / "rider_vectors"
RIDER_VECTORS_FILE = "01_vectors.json"
RETUNE = "retune: update contract/fixtures/rider_vectors/ and the game's twin in the same change"

TABLE = {
    "heat": {"kind": "attr", "attribute": "con"},
    "chill": {"kind": "attr", "attribute": "dex"},
    "shock": {"kind": "delay"},
}
CASE_LISTS = ("strength_cases", "refresh_cases", "coexist_cases")


def _const() -> dict[str, dict[str, str]]:
    entry = validate.load_schema("common")["$defs"]["rider"]
    const: dict[str, dict[str, str]] = entry["const"]
    return const


def _vectors() -> dict[str, JsonValue]:
    """The vectors file with its ``_reason`` annotations stripped, narrowed to an object."""
    raw: JsonValue = json.loads((RIDER_VECTORS_DIR / RIDER_VECTORS_FILE).read_text())
    stripped = validate.strip_underscore_keys(raw)
    assert isinstance(stripped, dict)
    return stripped


def _cases(vectors: dict[str, JsonValue], name: str) -> list[dict[str, JsonValue]]:
    value = vectors[name]
    assert isinstance(value, list)
    cases: list[dict[str, JsonValue]] = []
    for case in value:
        assert isinstance(case, dict)
        cases.append(case)
    return cases


def test_the_schema_entry_is_a_const_object_with_its_proposal() -> None:
    entry = validate.load_schema("common")["$defs"]["rider"]

    assert entry["type"] == "object"
    assert entry["const"] == TABLE
    assert "D-RIDERTABLE" in entry["description"]
    assert "tuning, not contract" in entry["description"]


def test_the_table_has_exactly_the_three_rows_and_none_for_dark_or_light() -> None:
    const = _const()

    assert set(const) == {"heat", "chill", "shock"}
    assert "dark" not in const
    assert "light" not in const
    assert set(const) <= set(validate.load_schema("common")["$defs"]["damage_type"]["enum"])


def test_an_attr_row_names_an_attribute_and_a_delay_row_names_none() -> None:
    for damage_type, row in _const().items():
        assert row["kind"] in {"attr", "delay"}, damage_type
        if row["kind"] == "attr":
            assert set(row) == {"kind", "attribute"}, damage_type
            assert row["attribute"] in common.ATTRIBUTES, damage_type
        else:
            assert set(row) == {"kind"}, damage_type


def test_the_directory_holds_exactly_the_one_file() -> None:
    names = sorted(path.name for path in RIDER_VECTORS_DIR.iterdir())

    assert names == [RIDER_VECTORS_FILE], RETUNE


def test_the_header_keys_are_the_documented_ones() -> None:
    vectors = _vectors()
    const = _const()

    assert set(vectors) == {"magnitudes", *CASE_LISTS}
    magnitudes = vectors["magnitudes"]
    assert isinstance(magnitudes, dict)
    assert set(magnitudes) == set(const)
    for damage_type, row in const.items():
        per_type = magnitudes[damage_type]
        assert isinstance(per_type, dict)
        expected = {"base_delta", "turns"} if row["kind"] == "attr" else {"base_delay"}
        assert set(per_type) == expected, damage_type
        for key, value in per_type.items():
            assert isinstance(value, int | float), f"{damage_type}.{key}"
            assert not isinstance(value, bool), f"{damage_type}.{key}"


def test_every_case_is_consistent_with_the_table() -> None:
    vectors = _vectors()
    const = _const()
    strength_cases = _cases(vectors, "strength_cases")
    refresh_cases = _cases(vectors, "refresh_cases")
    coexist_cases = _cases(vectors, "coexist_cases")

    for name in CASE_LISTS:
        cases = _cases(vectors, name)
        assert cases, name  # a vacuous pass would prove nothing below
        ids = [case["id"] for case in cases]
        assert len(ids) == len(set(ids)), name

    for case in strength_cases:
        damage_type = case["type"]
        assert isinstance(damage_type, str)
        assert damage_type in const, case["id"]
        expect = case["expect"]
        if expect is None:
            continue
        assert isinstance(expect, dict)
        row = const[damage_type]
        assert expect["kind"] == row["kind"], case["id"]
        if row["kind"] == "attr":
            assert expect["attribute"] == row["attribute"], case["id"]
        else:
            assert "attribute" not in expect, case["id"]

    for damage_type in const:
        zero = [case for case in strength_cases if case["type"] == damage_type and case["strength"] == 0]
        assert zero, damage_type
        assert all(case["expect"] is None for case in zero), damage_type

    weaknesses = [
        case for case in strength_cases if isinstance(case["strength"], int | float) and case["strength"] > 1
    ]
    assert weaknesses

    for case in refresh_cases:
        damage_type = case["type"]
        assert isinstance(damage_type, str)
        assert damage_type in const, case["id"]
        assert const[damage_type]["kind"] == "attr", case["id"]
        assert damage_type != "shock", case["id"]

    for case in coexist_cases:
        for key in ("held", "expect"):
            rows = case[key]
            assert isinstance(rows, list), case["id"]
            for held_row in rows:
                assert isinstance(held_row, dict)
                assert held_row["type"] in const, case["id"]
