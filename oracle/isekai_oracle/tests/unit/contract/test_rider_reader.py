"""The oracle's reader of the rider table (RFC 0014 A1, proposal D-RIDERTABLE, not yet in ARCHITECTURE.md).

``contract/rider.py`` reads ``common.json``'s ``$defs/rider`` through
``validate.load_schema`` and uses only its keys: which damage types carry a
rider. A doctored ``load_schema`` (``tests/helpers/rider.py``) moves the
answer, and with it the budget's surcharge and the balance check's ``"rider"``
flag, which shows both read the one predicate rather than a restated list. The
cached table is cleared around every unit test by ``tests/unit/conftest.py``.
"""

from __future__ import annotations

from types import MappingProxyType
from typing import Any

import pytest

from isekai_oracle.balance import modeled
from isekai_oracle.contract import rider, validate
from isekai_oracle.contract.effect import Effect
from isekai_oracle.skills import budget
from isekai_oracle.tests.helpers.effects import (
    make_aura,
    make_chain,
    make_convert,
    make_shape,
    make_simple,
)
from isekai_oracle.tests.helpers.rider import doctored_rider_schema

RIDER_TYPES = ("heat", "chill", "shock")
NO_RIDER_TYPES = ("dark", "light")


def _schema_const() -> dict[str, dict[str, str]]:
    const: dict[str, dict[str, str]] = validate.load_schema("common")["$defs"]["rider"]["const"]
    return const


def test_the_table_is_the_schemas_const() -> None:
    table = rider.rider_table()

    assert {key: dict(row) for key, row in table.items()} == _schema_const()


def test_the_table_and_its_rows_are_read_only() -> None:
    table = rider.rider_table()

    assert isinstance(table, MappingProxyType)
    assert all(isinstance(row, MappingProxyType) for row in table.values())
    writable: Any = table  # the type already forbids the write; this asks the runtime too
    with pytest.raises(TypeError):
        writable["dark"] = {"kind": "delay"}
    with pytest.raises(TypeError):
        writable["heat"]["kind"] = "delay"


@pytest.mark.parametrize("damage_type", RIDER_TYPES)
def test_a_type_with_a_row_has_a_rider(damage_type: str) -> None:
    assert rider.has_rider(damage_type) is True


@pytest.mark.parametrize("damage_type", NO_RIDER_TYPES)
def test_a_reserved_type_has_no_row_and_no_rider(damage_type: str) -> None:
    assert rider.has_rider(damage_type) is False


def test_the_table_is_read_from_the_contract_not_restated(monkeypatch: pytest.MonkeyPatch) -> None:
    """A doctored row moves the reader, the budget's surcharge and the balance flag together."""
    monkeypatch.setattr(validate, "load_schema", doctored_rider_schema({**_schema_const(), "dark": {"kind": "delay"}}))
    dark = make_simple(damage_type="dark")

    assert rider.has_rider("dark") is True
    assert rider.carries_rider(dark) is True
    assert budget.power_total([dark], tier=None) == pytest.approx(
        budget.power_total([make_simple()], tier=None) + budget.RIDER_SURCHARGE
    )
    assert modeled.unmodeled_fields([dark]) == (modeled.RIDER_UNMODELED,)


def test_a_dropped_row_drops_the_rider(monkeypatch: pytest.MonkeyPatch) -> None:
    table = {key: row for key, row in _schema_const().items() if key != "heat"}
    monkeypatch.setattr(validate, "load_schema", doctored_rider_schema(table))

    assert rider.has_rider("heat") is False
    assert rider.carries_rider(make_simple(damage_type="heat")) is False


@pytest.mark.parametrize(
    ("row_key", "row"),
    [
        ("magic", {"kind": "delay"}),
        ("heat", {"kind": "nope"}),
        ("heat", {"kind": "attr"}),
        ("heat", {"kind": "attr", "attribute": "mana"}),
        ("shock", {"kind": "delay", "attribute": "dex"}),
    ],
    ids=["unknown-key", "unknown-kind", "attr-without-attribute", "attr-non-attribute", "delay-with-attribute"],
)
def test_a_malformed_table_is_refused(monkeypatch: pytest.MonkeyPatch, row_key: str, row: dict[str, str]) -> None:
    monkeypatch.setattr(validate, "load_schema", doctored_rider_schema({**_schema_const(), row_key: row}))

    with pytest.raises(ValueError, match="rider table"):
        rider.rider_table()


class TestCarriesRider:
    """RFC 0014 A1: one predicate, a simple or shape effect whose ``damage_type`` has a row."""

    @pytest.mark.parametrize(
        "effect",
        [make_simple(), make_chain(), make_convert(), make_aura()],
        ids=["untyped-simple", "chain", "convert", "aura"],
    )
    def test_an_effect_with_no_type_carries_none(self, effect: Effect) -> None:
        assert rider.carries_rider(effect) is False

    @pytest.mark.parametrize("damage_type", RIDER_TYPES)
    def test_a_typed_simple_effect_carries_one(self, damage_type: str) -> None:
        assert rider.carries_rider(make_simple(damage_type=damage_type)) is True

    def test_a_typed_simple_effect_on_a_non_strike_target_carries_one(self) -> None:
        effect = make_simple(damage_type="chill", target="verb.dodge.cost", op="add", value=-2.0)

        assert rider.carries_rider(effect) is True

    @pytest.mark.parametrize("damage_type", RIDER_TYPES)
    def test_a_typed_shape_carries_one(self, damage_type: str) -> None:
        assert rider.carries_rider(make_shape(damage_type=damage_type)) is True

    @pytest.mark.parametrize("damage_type", NO_RIDER_TYPES)
    def test_a_reserved_type_carries_none(self, damage_type: str) -> None:
        assert rider.carries_rider(make_simple(damage_type=damage_type)) is False
        assert rider.carries_rider(make_shape(damage_type=damage_type)) is False


def test_the_budget_and_the_balance_check_share_the_one_predicate() -> None:
    """Both import the reader's own function; neither re-exports it, so the module namespaces are read directly."""
    assert vars(budget)["carries_rider"] is rider.carries_rider
    assert vars(modeled)["carries_rider"] is rider.carries_rider
