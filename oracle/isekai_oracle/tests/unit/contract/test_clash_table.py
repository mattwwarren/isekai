"""The clash table and its vectors (RFC 0020 S2, proposal D-ODDS, not yet in ARCHITECTURE.md).

``common.json``'s ``$defs/clash`` names, per reaction, which attribute of the
target meets which of the striker. No document validates against it, so its
``const`` is pinned here and in the game's ``test_clash_contract.gd``, not by
any schema check. The vectors in ``contract/fixtures/clash_vectors/`` hold the
chances and the draw order; the oracle has no chance or pick function yet (A2,
#1226), so this file checks them against the table and ``balance.gap`` with a
formula and a walk of its own.
"""

from __future__ import annotations

from collections.abc import Mapping
from itertools import product
from types import MappingProxyType
from typing import Any

import pytest

from isekai_oracle.balance import gap
from isekai_oracle.contract import clash, common, validate
from isekai_oracle.contract.clash import ClashPair
from isekai_oracle.tests.helpers.clash import doctored_clash_schema
from isekai_oracle.tests.helpers.contract_fixtures import (
    CLASH_VECTOR_FILE,
    CLASH_VECTORS_DIR,
    ClashChanceCase,
    ClashPickCase,
    clash_vectors,
)

VECTORS = clash_vectors()
TABLE = {
    "dodge": {"target": "dex", "striker": "dex"},
    "block": {"target": "con", "striker": "str"},
    "counter": {"target": "str", "striker": "dex"},
}


def _chance(case: ClashChanceCase, reaction: str, pair: ClashPair) -> float:
    curve = gap.gap(case.target[pair.target], case.striker[pair.striker])
    return min(case.base_rates[reaction] * VECTORS.factor * curve, VECTORS.ceiling)


def _walk(odds: Mapping[str, float], sample: float) -> str:
    total = 0.0
    for reaction in VECTORS.order:
        total += odds[reaction]
        if sample < total:
            return reaction
    return common.MetBy.NONE.value


def test_the_table_has_exactly_the_three_rows() -> None:
    assert dict(clash.clash_table()) == {
        "dodge": ClashPair(target="dex", striker="dex"),
        "block": ClashPair(target="con", striker="str"),
        "counter": ClashPair(target="str", striker="dex"),
    }


def test_the_rows_are_every_reaction_met_by_names_but_none() -> None:
    assert set(clash.clash_table()) == set(common.MetBy) - {common.MetBy.NONE}


def test_every_attribute_is_one_of_the_six() -> None:
    for pair in clash.clash_table().values():
        assert {pair.target, pair.striker} <= set(common.ATTRIBUTES)


def test_the_table_is_read_only() -> None:
    table = clash.clash_table()

    assert isinstance(table, MappingProxyType)
    writable: Any = table  # the type already forbids the write; this asks the runtime too
    with pytest.raises(TypeError):
        writable["dodge"] = ClashPair(target="wis", striker="wis")


def test_the_table_is_read_from_the_contract_not_restated(monkeypatch: pytest.MonkeyPatch) -> None:
    doctored = {"dodge": {"target": "wis", "striker": "cha"}}
    monkeypatch.setattr(validate, "load_schema", doctored_clash_schema(doctored))

    assert dict(clash.clash_table()) == {"dodge": ClashPair(target="wis", striker="cha")}


@pytest.mark.parametrize("side", ["target", "striker"])
def test_a_table_naming_a_non_attribute_is_refused(monkeypatch: pytest.MonkeyPatch, side: str) -> None:
    doctored = {"dodge": {"target": "dex", "striker": "dex", side: "mana"}}
    monkeypatch.setattr(validate, "load_schema", doctored_clash_schema(doctored))

    with pytest.raises(ValueError, match="mana"):
        clash.clash_table()


def test_the_schema_entry_is_a_const_object_with_its_proposal() -> None:
    entry = validate.load_schema("common")["$defs"]["clash"]

    assert entry["type"] == "object"
    assert entry["const"] == TABLE
    assert "D-ODDS" in entry["description"]
    assert "tuning, not contract" in entry["description"]


def test_the_directory_holds_exactly_the_one_file() -> None:
    assert sorted(path.name for path in CLASH_VECTORS_DIR.iterdir()) == [CLASH_VECTOR_FILE]


def test_the_draw_order_names_each_row_once() -> None:
    assert sorted(VECTORS.order) == sorted(clash.clash_table())


@pytest.mark.parametrize("case", VECTORS.chance_cases, ids=lambda case: case.id)
def test_every_chance_is_the_capped_base_rate_times_the_factored_gap(case: ClashChanceCase) -> None:
    chances = {reaction: _chance(case, reaction, pair) for reaction, pair in clash.clash_table().items()}
    chances[common.MetBy.NONE.value] = 1.0 - sum(chances.values())

    assert chances == pytest.approx(case.expect, abs=VECTORS.tolerance, rel=0)


@pytest.mark.parametrize("reaction", list(TABLE))
def test_the_chance_rows_tell_a_wrong_pair_from_the_right_one(reaction: str) -> None:
    right = clash.clash_table()[reaction]
    for target, striker in product(("dex", "con", "str"), ("dex", "str")):
        pair = ClashPair(target=target, striker=striker)
        missed = [
            case.id
            for case in VECTORS.chance_cases
            if abs(_chance(case, reaction, pair) - case.expect[reaction]) > VECTORS.tolerance
        ]
        assert bool(missed) is (pair != right), pair


@pytest.mark.parametrize("case", VECTORS.pick_cases, ids=lambda case: case.id)
def test_every_pick_is_the_first_reaction_past_the_sample(case: ClashPickCase) -> None:
    assert _walk(case.odds, case.sample) == case.expect
