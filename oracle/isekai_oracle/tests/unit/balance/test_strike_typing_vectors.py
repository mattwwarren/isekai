"""The typed strike's golden vectors (RFC 0012 B4, D-TYPE), held against the sim's readers.

``contract/fixtures/strike_typing/01_vectors.json`` is the parity point the
game's reader (``EffectInterpreter.strike_damage_type`` and
``Attack.damage_multiplier``, through ``Attack.engine_type``) is held to by
``game/tests/test_strike_typing_vectors.gd``; this suite holds the oracle's
``stats.strike_damage_type`` and ``stats.strike_damage_multiplier`` to the same
rows, so a change to either rule that forgets the other fails on one side
rather than drifting (D-SPLIT). D-TYPE is an RFC 0012 proposal, not yet in
ARCHITECTURE.md.
"""

from __future__ import annotations

import pytest

from isekai_oracle.balance import stats
from isekai_oracle.contract import common
from isekai_oracle.tests.helpers.contract_fixtures import (
    STRIKE_TYPING_DIR,
    STRIKE_TYPING_VECTOR_FILE,
    StrikeMultiplierCase,
    StrikeTypeCase,
    strike_typing_vectors,
)

RETUNE = "retune: update contract/fixtures/strike_typing/ and the game's twin in the same change"

TYPE_CASE_IDS = (
    "untyped",
    "single_heat",
    "last_wins",
    "negative_add",
    "mul_below_one",
    "set",
    "gated_by_when",
    "typed_on_persuade_power",
    "typed_on_strike_cost",
    "disabled_dark_is_the_raw_type",
    "typed_then_untyped",
)
"""Every row the rule names, so a deleted row is a failure rather than a smaller suite."""

MULTIPLIER_CASE_IDS = (
    "heat_resist_half",
    "heat_weak_half",
    "heat_immune",
    "heat_weak_full",
    "type_absent_from_table",
    "untyped",
    "disabled_dark",
)

VECTORS = strike_typing_vectors()


def test_the_directory_holds_exactly_the_one_file() -> None:
    assert sorted(path.name for path in STRIKE_TYPING_DIR.iterdir()) == [STRIKE_TYPING_VECTOR_FILE], RETUNE


def test_the_disabled_list_is_the_oracle_s() -> None:
    assert set(VECTORS.disabled) == {member.value for member in common.DISABLED_DAMAGE_TYPES}, RETUNE
    assert len(VECTORS.disabled) == len(common.DISABLED_DAMAGE_TYPES), RETUNE


def test_every_named_row_is_present_once() -> None:
    assert tuple(case.id for case in VECTORS.type_cases) == TYPE_CASE_IDS, RETUNE
    assert tuple(case.id for case in VECTORS.multiplier_cases) == MULTIPLIER_CASE_IDS, RETUNE


@pytest.mark.parametrize("case", VECTORS.type_cases, ids=lambda case: case.id)
def test_every_type_case_is_the_sim_s_type(case: StrikeTypeCase) -> None:
    typed = stats.strike_damage_type(case.effects)

    assert (None if typed is None else typed.value) == case.expect_type, f"{case.id}; {RETUNE}"


@pytest.mark.parametrize("case", VECTORS.multiplier_cases, ids=lambda case: case.id)
def test_every_multiplier_case_is_the_sim_s_multiplier(case: StrikeMultiplierCase) -> None:
    """Every expected value is exact in binary, so the comparison is exact too."""
    assert stats.strike_damage_multiplier(case.arena) == case.expect_multiplier, f"{case.id}; {RETUNE}"
