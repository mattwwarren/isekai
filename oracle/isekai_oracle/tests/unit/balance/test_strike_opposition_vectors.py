"""The strike opposition multiplier's golden vectors (RFC 0013 A2, proposal D-OPPOSE), held against the sim.

``contract/fixtures/strike_opposition/01_vectors.json`` is the parity point the
game's plain strike (B1, landed, but derived from the ``gap_curve`` rows rather
than from this file) is to be held to; this suite holds the
oracle's ``fight.strike_opposition_multiplier``, and its composition with
``stats.strike_damage_multiplier``, to the same rows, so a change to either
side that forgets the other fails on one side rather than drifting (D-SPLIT).
D-OPPOSE is an RFC 0013 proposal, not yet in ARCHITECTURE.md.

Every expected value is twice a ``gap_curve`` row, each rounded to 12 decimals
there, so the oracle holds each opposition row to ``1e-12`` (exactly, for a
row of 1.0) and each combined row to the file's ``tolerance``.
"""

from __future__ import annotations

import pytest

from isekai_oracle.balance import fight, stats
from isekai_oracle.contract import opposition
from isekai_oracle.contract.common import Verb
from isekai_oracle.tests.helpers.contract_fixtures import (
    STRIKE_OPPOSITION_DIR,
    STRIKE_OPPOSITION_VECTOR_FILE,
    CombinedCase,
    OppositionCase,
    gap_curve_vectors,
    strike_opposition_vectors,
)

RETUNE = "retune: update contract/fixtures/strike_opposition/ and the game's twin in the same change"

ORACLE_TOLERANCE = 1e-12
"""The oracle's own bound on an opposition row: twice a 12-decimal gap row is within it of the true product."""

OPPOSITION_CASE_IDS = (
    "equal_neutral",
    "equal_zero",
    "equal_hundred",
    "no_block",
    "strong_vs_neutral",
    "weak_vs_neutral",
    "extreme_lead",
    "extreme_deficit",
    "ten_lead",
    "ten_deficit",
    "fractional_lead",
    "fractional_deficit",
)
"""Every row the rule names, so a deleted row is a failure rather than a smaller suite."""

COMBINED_CASE_IDS = (
    "strong_heat_resist_half",
    "weak_heat_weak_half",
    "equal_heat_resist_half",
    "strong_disabled_dark",
)

VECTORS = strike_opposition_vectors()

BLOCKED = tuple(case for case in VECTORS.opposition_cases if case.target_con is not None)


def _reverse_of(case: OppositionCase) -> OppositionCase:
    """The one row with ``case``'s attributes swapped; an equal row is its own reverse."""
    reverses = [
        other for other in BLOCKED if other.attacker_str == case.target_con and other.target_con == case.attacker_str
    ]
    assert len(reverses) == 1, f"{case.id} has {len(reverses)} reverse rows; {RETUNE}"
    return reverses[0]


def test_the_directory_holds_exactly_the_one_file() -> None:
    assert sorted(path.name for path in STRIKE_OPPOSITION_DIR.iterdir()) == [STRIKE_OPPOSITION_VECTOR_FILE], RETUNE


def test_the_factor_is_the_sim_s() -> None:
    assert VECTORS.factor == fight.STRIKE_OPPOSITION_FACTOR, RETUNE


def test_the_governing_and_opposing_attributes_are_the_table_row() -> None:
    assert fight.governing_attributes(Verb.STRIKE) == (VECTORS.governing,), RETUNE
    assert opposition.opposing_attribute(VECTORS.governing) == VECTORS.opposing, RETUNE


def test_the_declared_precision_is_the_gap_curve_s() -> None:
    """The rows are twice the gap curve's, so they carry its rounding and its twin's bound."""
    gap_vectors = gap_curve_vectors()

    assert VECTORS.tolerance == gap_vectors.tolerance, RETUNE
    assert VECTORS.decimals == gap_vectors.decimals, RETUNE


def test_every_named_row_is_present_once() -> None:
    assert tuple(case.id for case in VECTORS.opposition_cases) == OPPOSITION_CASE_IDS, RETUNE
    assert tuple(case.id for case in VECTORS.combined_cases) == COMBINED_CASE_IDS, RETUNE


def test_only_the_no_block_row_names_no_block() -> None:
    """A null ``target_con`` is an enemy with no attribute block, never a ``con`` of 0."""
    unblocked = [case for case in VECTORS.opposition_cases if case.target_con is None]

    assert [case.id for case in unblocked] == ["no_block"]
    assert all(case.arena.enemy_attributes is None for case in unblocked)
    assert all(case.arena.enemy_attributes is not None for case in BLOCKED)


@pytest.mark.parametrize("case", VECTORS.opposition_cases, ids=lambda case: case.id)
def test_every_opposition_case_is_the_sim_s_multiplier(case: OppositionCase) -> None:
    multiplier = fight.strike_opposition_multiplier(case.arena)

    if case.expect_multiplier == 1.0:
        assert multiplier == 1.0, f"{case.id}; {RETUNE}"
    else:
        assert multiplier == pytest.approx(case.expect_multiplier, abs=ORACLE_TOLERANCE, rel=0), f"{case.id}; {RETUNE}"


@pytest.mark.parametrize("case", BLOCKED, ids=lambda case: case.id)
def test_every_row_and_its_reverse_sum_to_two(case: OppositionCase) -> None:
    """The pairing rule: every row with a ``target_con`` has a reverse row, and the two multipliers sum to 2.0.

    An equal row is its own reverse (1.0 + 1.0). The file's values meet it to
    ``1e-12``; the sim meets it exactly, as ``gap`` does.
    """
    reverse = _reverse_of(case)

    assert case.expect_multiplier + reverse.expect_multiplier == pytest.approx(2.0, abs=ORACLE_TOLERANCE, rel=0), (
        f"{case.id}; {RETUNE}"
    )
    assert fight.strike_opposition_multiplier(case.arena) + fight.strike_opposition_multiplier(reverse.arena) == 2.0


@pytest.mark.parametrize("case", VECTORS.combined_cases, ids=lambda case: case.id)
def test_every_combined_case_is_the_opposition_times_the_typed_multiplier(case: CombinedCase) -> None:
    combined = fight.strike_opposition_multiplier(case.arena) * stats.strike_damage_multiplier(case.arena)

    assert combined == pytest.approx(case.expect_multiplier, abs=VECTORS.tolerance, rel=0), f"{case.id}; {RETUNE}"
