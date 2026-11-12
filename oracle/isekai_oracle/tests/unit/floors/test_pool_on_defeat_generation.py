"""Every generated floor carries its defeat shares (RFC 0015 A3, D-DEFEATPAY).

Structure only: the absolute pairs are pinned in ``curves`` and in the parity
file, so an E1 retune is a one-line change per side. These tests assert which
pair a floor takes, never the values themselves.
"""

from __future__ import annotations

import pytest

from isekai_oracle.contract import validate
from isekai_oracle.contract.floor import POOL_ON_DEFEAT_FIELD
from isekai_oracle.floors import curves, document
from isekai_oracle.floors.persona_source import RecordedPersonaSource
from isekai_oracle.floors.personas import MintContext
from isekai_oracle.floors.rotation_moves import FloorMoves
from isekai_oracle.tests.unit.floors.conftest import FLOOR_CORPUS, SEED, SEED_CORPUS, WORLD, _build


def _pair(floor: int) -> tuple[float, float]:
    return curves.POOL_ON_DEFEAT_BOSS if curves.is_boss_floor(floor) else curves.POOL_ON_DEFEAT_NON_BOSS


@pytest.mark.parametrize("floor", range(31))
def test_the_curve_takes_the_non_boss_pair_off_boss_floors_and_the_boss_pair_on_them(floor: int) -> None:
    assert curves.pool_on_defeat(floor) == _pair(floor)


@pytest.mark.parametrize("floor", range(31))
def test_both_shares_sit_in_the_unit_range(floor: int) -> None:
    body, mana = curves.pool_on_defeat(floor)
    assert 0.0 <= body <= 1.0
    assert 0.0 <= mana <= 1.0


def test_the_boss_pair_is_strictly_lower_on_both_shares() -> None:
    assert curves.POOL_ON_DEFEAT_BOSS[0] < curves.POOL_ON_DEFEAT_NON_BOSS[0]
    assert curves.POOL_ON_DEFEAT_BOSS[1] < curves.POOL_ON_DEFEAT_NON_BOSS[1]


def test_boss_floors_are_exactly_the_lower_ones() -> None:
    boss_floors = [floor for floor in range(31) if curves.is_boss_floor(floor)]
    assert boss_floors == [10, 20, 30]


@pytest.mark.parametrize("seed", SEED_CORPUS)
@pytest.mark.parametrize("floor", FLOOR_CORPUS)
def test_every_generated_floor_carries_its_shares(floor: int, seed: int) -> None:
    built = _build(floor, RecordedPersonaSource(), seed)
    assert built.pool_on_defeat is not None
    assert (built.pool_on_defeat.body, built.pool_on_defeat.mana) == _pair(floor)


def test_two_builds_with_the_same_seed_dump_identically() -> None:
    first = _build(7, RecordedPersonaSource(), SEED).model_dump(mode="json")
    second = _build(7, RecordedPersonaSource(), SEED).model_dump(mode="json")
    assert first == second


def test_different_seeds_give_the_same_shares() -> None:
    shares = set()
    for seed in SEED_CORPUS:
        share = _build(12, RecordedPersonaSource(), seed).pool_on_defeat
        assert share is not None
        shares.add((share.body, share.mana))
    assert shares == {_pair(12)}


def test_a_remembered_view_with_moves_carries_the_same_shares() -> None:
    built = document.build_remembered_floor_document(
        MintContext(12, SEED, 0), WORLD, RecordedPersonaSource(), None, moves=FloorMoves(answer=None)
    )
    assert built.pool_on_defeat is not None
    assert (built.pool_on_defeat.body, built.pool_on_defeat.mana) == _pair(12)


@pytest.mark.parametrize("floor", [0, 3, 10])
def test_the_dump_passes_the_contract_and_names_the_key(floor: int) -> None:
    dump = _build(floor, RecordedPersonaSource()).model_dump(mode="json")
    assert POOL_ON_DEFEAT_FIELD in dump
    check = validate.check_document("floor", dump)
    assert check.schema_valid, check.detail
    assert check.pydantic_valid, check.detail
