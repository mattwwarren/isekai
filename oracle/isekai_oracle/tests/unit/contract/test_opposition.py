"""The opposition table (RFC 0013 S2, proposal D-OPPOSE, not yet in ARCHITECTURE.md).

``common.json``'s ``$defs/opposition`` names which attribute opposes a
governing one. No document validates against it, so its ``const`` is pinned
here and in the game's ``test_contract_loader.gd``, not by any schema check.
The oracle reads the table from the contract rather than restating it: a
doctored ``load_schema`` moves the answer.
"""

from __future__ import annotations

from collections.abc import Callable, Iterator
from types import MappingProxyType
from typing import Any

import pytest

from isekai_oracle.contract import common, opposition, validate


@pytest.fixture(autouse=True)
def _fresh_table() -> Iterator[None]:
    """Clear the cached table before and after each test, so a doctored one never reaches a later test.

    Set up before ``monkeypatch`` and torn down after it has undone, so the
    after-clear runs once the real ``load_schema`` is back.
    """
    opposition.opposition_table.cache_clear()
    yield
    opposition.opposition_table.cache_clear()


def _doctored(table: dict[str, str]) -> Callable[[str], dict[str, Any]]:
    """A ``load_schema`` whose ``common`` carries ``table`` as the opposition ``const``; every other schema is real."""
    real = validate.load_schema

    def fake(name: str) -> dict[str, Any]:
        schema = real(name)
        if name != "common":
            return schema
        defs = {**schema["$defs"], "opposition": {**schema["$defs"]["opposition"], "const": table}}
        return {**schema, "$defs": defs}

    return fake


def test_the_table_has_exactly_one_row_str_to_con() -> None:
    table = opposition.opposition_table()

    assert dict(table) == {"str": "con"}
    assert len(table) == 1


def test_every_key_and_value_is_an_attribute() -> None:
    table = opposition.opposition_table()

    assert set(table) <= set(common.ATTRIBUTES)
    assert set(table.values()) <= set(common.ATTRIBUTES)


def test_the_table_is_read_only() -> None:
    table = opposition.opposition_table()

    assert isinstance(table, MappingProxyType)
    writable: Any = table  # the type already forbids the write; this asks the runtime too
    with pytest.raises(TypeError):
        writable["dex"] = "wis"


def test_the_opposing_attribute_is_the_tables() -> None:
    assert opposition.opposing_attribute("str") == "con"


def test_an_attribute_with_no_row_opposes_nothing() -> None:
    assert opposition.opposing_attribute("dex") is None


def test_the_table_is_read_from_the_contract_not_restated(monkeypatch: pytest.MonkeyPatch) -> None:
    monkeypatch.setattr(validate, "load_schema", _doctored({"str": "dex"}))

    assert dict(opposition.opposition_table()) == {"str": "dex"}
    assert opposition.opposing_attribute("str") == "dex"


@pytest.mark.parametrize("table", [{"mana": "con"}, {"str": "mana"}], ids=["key", "value"])
def test_a_table_naming_a_non_attribute_is_refused(monkeypatch: pytest.MonkeyPatch, table: dict[str, str]) -> None:
    monkeypatch.setattr(validate, "load_schema", _doctored(table))

    with pytest.raises(ValueError, match="mana"):
        opposition.opposition_table()


def test_the_schema_entry_is_a_const_object_with_its_proposal() -> None:
    entry = validate.load_schema("common")["$defs"]["opposition"]

    assert entry["type"] == "object"
    assert entry["const"] == {"str": "con"}
    assert "D-OPPOSE" in entry["description"]
    assert "tuning, not contract" in entry["description"]
