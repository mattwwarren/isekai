"""The skill XP curve against its golden vectors (RFC 0017 S2, proposal D-SKILLXP).

``contract/fixtures/skill_xp/01_vectors.json`` is held by this oracle and by the
game's twin (``game/tests/test_skill_xp.gd``). Integers only, so every row is
asserted for exact equality, the hash rows included. A retune that forgets the
file or either twin fails on one of the three. Every number is a starting value,
tuning.
"""

from __future__ import annotations

import json
from itertools import pairwise
from typing import Any, cast

import pytest

from isekai_oracle.contract import validate
from isekai_oracle.domain.skill_xp import (
    BASE_REQUIRED,
    FLAT_FLOORS,
    INFLATE_PERCENT,
    JITTER_FLOORS_PER_STEP,
    MAX_INPUT,
    skill_xp_base,
    skill_xp_earned,
    skill_xp_jitter,
    skill_xp_jitter_hash,
    skill_xp_jitter_width,
    skill_xp_required,
)

SKILL_XP_DIR = validate.FIXTURE_DIR / "skill_xp"
VECTORS_FILE = "01_vectors.json"
RETUNE = "retune: update contract/fixtures/skill_xp/, game/run/skill_xp.gd and domain/skill_xp.py in the same change"
SEED_ONE = 1
SEED_2025 = 2025


def _vectors() -> dict[str, Any]:
    loaded: dict[str, Any] = json.loads((SKILL_XP_DIR / VECTORS_FILE).read_text(encoding="utf-8"))
    return loaded


def test_directory_holds_exactly_the_one_file() -> None:
    assert sorted(path.name for path in SKILL_XP_DIR.iterdir()) == [VECTORS_FILE], RETUNE


def test_declared_constants_match_the_oracle() -> None:
    vectors = _vectors()
    assert vectors["flat_floors"] == FLAT_FLOORS, RETUNE
    assert vectors["base_required"] == BASE_REQUIRED, RETUNE
    assert vectors["inflate_percent"] == INFLATE_PERCENT, RETUNE
    assert vectors["jitter_floors_per_step"] == JITTER_FLOORS_PER_STEP, RETUNE
    assert vectors["max_input"] == MAX_INPUT, RETUNE


def test_every_hash_row_is_the_oracles() -> None:
    rows = _vectors()["hash_vectors"]
    assert len(rows) >= 14, RETUNE
    assert {row["seed"] for row in rows} >= {SEED_ONE, SEED_2025}, RETUNE
    for row in rows:
        seed, ordinal, expected = row["seed"], row["ordinal"], row["hash"]
        for field in (seed, ordinal, expected):
            assert isinstance(field, int), f"not an integer: {row}"
        assert skill_xp_jitter_hash(seed, ordinal) == expected, f"hash({seed}, {ordinal}) != {expected}; {RETUNE}"


def test_every_vector_row_is_the_oracles() -> None:
    rows = _vectors()["vectors"]
    assert len(rows) >= 40, RETUNE
    for row in rows:
        seed, ordinal, floor = row["seed"], row["ordinal"], row["deepest_floor"]
        for field in (seed, ordinal, floor, row["base"], row["jitter"], row["required"]):
            assert isinstance(field, int), f"not an integer: {row}"
        where = f"(row {row}); {RETUNE}"
        assert skill_xp_base(floor) == row["base"], f"base {where}"
        assert skill_xp_jitter(seed, ordinal, floor) == row["jitter"], f"jitter {where}"
        assert skill_xp_required(ordinal, floor, seed) == row["required"], f"required {where}"


def test_vectors_cover_two_seeds_that_disagree_on_the_same_floor_and_ordinal() -> None:
    jitters: dict[tuple[int, int], set[int]] = {}
    seeds = set()
    for row in _vectors()["vectors"]:
        seeds.add(row["seed"])
        jitters.setdefault((row["ordinal"], row["deepest_floor"]), set()).add(row["jitter"])
    assert seeds >= {SEED_ONE, SEED_2025}, RETUNE
    assert any(len(values) > 1 for values in jitters.values()), RETUNE


def test_vectors_include_floor_zero_ten_eleven_and_a_floor_of_a_thousand() -> None:
    floors = {row["deepest_floor"] for row in _vectors()["vectors"]}
    assert {0, 10, 11} <= floors, RETUNE
    assert max(floors) >= 1000, RETUNE


def test_the_curve_is_flat_with_no_jitter_through_floor_ten() -> None:
    for floor in range(11):
        assert skill_xp_base(floor) == 5, f"floor {floor}"
        assert skill_xp_jitter_width(floor) == 0
        for ordinal in range(1, 6):
            assert skill_xp_jitter(SEED_2025, ordinal, floor) == 0
            assert skill_xp_required(ordinal, floor, SEED_2025) == 5


def test_base_never_falls_with_depth() -> None:
    bases = [skill_xp_base(floor) for floor in range(401)]
    for previous, current in pairwise(bases):
        assert current >= previous


def test_base_rises_by_one_a_floor_past_ten() -> None:
    assert skill_xp_base(11) == 6
    assert skill_xp_base(20) == 15
    assert skill_xp_base(1000) == 995


@pytest.mark.parametrize("floor", [0, 5, 10, 11, 12, 20, 21, 50, 100, 1000])
@pytest.mark.parametrize("seed", [0, SEED_ONE, SEED_2025, MAX_INPUT])
def test_the_jitter_stays_inside_its_band_and_the_threshold_stays_positive(seed: int, floor: int) -> None:
    width = skill_xp_jitter_width(floor)
    for ordinal in range(1, 41):
        assert abs(skill_xp_jitter(seed, ordinal, floor)) <= width, f"ordinal {ordinal}"
        assert skill_xp_required(ordinal, floor, seed) >= 1, f"ordinal {ordinal}"


def test_the_jitter_is_pure_and_two_seeds_hash_differently() -> None:
    for ordinal in range(1, 7):
        assert skill_xp_jitter_hash(SEED_ONE, ordinal) == skill_xp_jitter_hash(SEED_ONE, ordinal)
        assert skill_xp_jitter(SEED_ONE, ordinal, 100) == skill_xp_jitter(SEED_ONE, ordinal, 100)
    differing = sum(
        skill_xp_jitter_hash(SEED_ONE, ordinal) != skill_xp_jitter_hash(SEED_2025, ordinal) for ordinal in range(1, 7)
    )
    assert differing >= 5


def test_at_floor_one_hundred_the_jitter_reaches_both_signs_and_many_values() -> None:
    jitters = [skill_xp_jitter(SEED_ONE, ordinal, 100) for ordinal in range(1, 201)]
    assert min(jitters) < 0 < max(jitters)
    assert len(set(jitters)) >= 20


@pytest.mark.parametrize("seed", [0, MAX_INPUT])
@pytest.mark.parametrize("ordinal", [1, MAX_INPUT])
def test_the_hash_stays_in_31_bits_at_the_extremes(seed: int, ordinal: int) -> None:
    assert 0 <= skill_xp_jitter_hash(seed, ordinal) <= MAX_INPUT


def test_a_typical_run_opens_an_offer_near_floor_five_and_near_floor_ten() -> None:
    # Placeholder tied to the unit assumption: one newly banked pattern is one
    # skill XP and a typical run banks about one per floor (floor 0 banks
    # nothing), so a 5 XP offer opens near floor 5 (after the miniboss) and
    # again near floor 10 (after the boss), the bank resetting at each offer.
    # It moves when A2 or the E1 report retunes BASE_REQUIRED or the banking
    # rate: revisit this test first then.
    banked = sum(1 for floor in range(0, 6) if floor >= 1)
    assert banked == skill_xp_required(1, 5, SEED_2025) == 5
    banked = sum(1 for _floor in range(6, 11))
    assert banked == skill_xp_required(2, 10, SEED_2025) == 5


@pytest.mark.parametrize(
    ("ordinal", "floor", "seed", "needle"),
    [
        (0, 5, SEED_ONE, "ordinal"),
        (-1, 5, SEED_ONE, "ordinal"),
        (MAX_INPUT + 1, 5, SEED_ONE, "ordinal"),
        (1, -1, SEED_ONE, "deepest floor"),
        (1, MAX_INPUT + 1, SEED_ONE, "deepest floor"),
        (1, 5, -1, "seed"),
        (1, 5, MAX_INPUT + 1, "seed"),
    ],
)
def test_bad_input_raises(ordinal: int, floor: int, seed: int, needle: str) -> None:
    with pytest.raises(ValueError, match=needle):
        skill_xp_required(ordinal, floor, seed)


@pytest.mark.parametrize(
    ("ordinal", "floor", "seed", "needle"),
    [
        (True, 5, SEED_ONE, "ordinal"),
        (1, True, SEED_ONE, "deepest floor"),
        (1, 5, True, "seed"),
    ],
)
def test_a_bool_is_refused(ordinal: int, floor: int, seed: int, needle: str) -> None:
    with pytest.raises(ValueError, match=needle):
        skill_xp_required(ordinal, floor, seed)


@pytest.mark.parametrize(
    ("floor", "earned"),
    [(0, 1), (1, 1), (10, 1), (14, 1), (15, 2), (19, 2), (20, 3)],
)
def test_the_earn_side_is_one_through_floor_fourteen_then_inflates(floor: int, earned: int) -> None:
    assert skill_xp_earned(floor) == earned


def test_the_earn_side_is_the_base_over_the_flat_cost_never_below_one() -> None:
    for floor in (0, 5, 11, 15, 37, 100, 1000):
        assert skill_xp_earned(floor) == max(1, skill_xp_base(floor) // BASE_REQUIRED)


def test_the_earn_side_accepts_the_input_ceiling() -> None:
    assert skill_xp_earned(MAX_INPUT) >= 1


@pytest.mark.parametrize("floor", [-1, MAX_INPUT + 1, True, 1.0, "3"])
def test_the_earn_side_refuses_a_floor_skill_xp_required_would(floor: object) -> None:
    with pytest.raises(ValueError, match="skill_xp_earned needs a floor"):
        # A caller's wrong type, as the stored state could hand one: cast, since the parameter is typed int.
        skill_xp_earned(cast("int", floor))
