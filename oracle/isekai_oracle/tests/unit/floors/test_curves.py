"""The depth curves A7 documents, pinned by table.

RFC 0001 A7 asks for depth to scale telegraph speed and roster complexity "per
a documented curve". The curve *is* this table: a change here is a change to
how the descent feels, so it should never be an incidental diff.
"""

from __future__ import annotations

import random

import pytest

from isekai_oracle.balance.stats import NEUTRAL_ATTRIBUTE_VALUE
from isekai_oracle.floors import curves
from isekai_oracle.tests.unit.floors.conftest import SEED_CORPUS

FLOORS = list(range(31))


@pytest.mark.parametrize(
    ("floor", "expected"),
    [(0, 6), (1, 6), (2, 7), (9, 10), (20, 16), (30, 21)],
)
def test_chamber_count_grows_every_second_floor(floor: int, expected: int) -> None:
    assert curves.chamber_count(floor) == expected


@pytest.mark.parametrize("floor", [38, 39, 100, 10_000])
def test_chamber_count_caps_past_the_max(floor: int) -> None:
    assert curves.chamber_count(floor) == curves.CHAMBER_COUNT_MAX


@pytest.mark.parametrize(
    ("floor", "expected"),
    [(0, 0), (2, 0), (3, 1), (8, 2), (15, 5), (30, 5)],
)
def test_telegraph_tier_grows_every_third_floor_then_caps(floor: int, expected: int) -> None:
    assert curves.telegraph_tier(floor) == expected


@pytest.mark.parametrize("floor", FLOORS)
def test_the_boss_always_telegraphs_one_tier_above_the_roster(floor: int) -> None:
    assert curves.boss_telegraph_tier(floor) == curves.telegraph_tier(floor) + 1


@pytest.mark.parametrize(
    ("floor", "expected"),
    [(0, 3), (4, 3), (5, 1), (6, 2), (10, 2), (11, 3), (15, 3), (16, 4), (30, 6)],
)
def test_hostiles_per_room_is_three_on_fodder_floors_then_steps_after_every_fifth(floor: int, expected: int) -> None:
    assert curves.hostiles_per_room(floor) == expected


def test_hostiles_per_room_drops_from_the_fodder_crowd_to_one_at_floor_five() -> None:
    """#1217: three one-strike bodies a room through floor four, then the stepping curve from one."""
    assert curves.hostiles_per_room(4) == 3
    assert curves.hostiles_per_room(5) == 1


@pytest.mark.parametrize("floor", [10, 15, 20, 25, 30])
def test_hostiles_per_room_never_steps_on_a_multiple_of_five(floor: int) -> None:
    """The step lands on 6, 11, 16, ...; a multiple of five keeps the count of the floor before."""
    assert curves.hostiles_per_room(floor) == curves.hostiles_per_room(floor - 1)


@pytest.mark.parametrize("floor", [-1, -7])
def test_hostiles_per_room_below_zero_is_the_floor_zero_count(floor: int) -> None:
    """A negative floor reads as a fodder floor, so it keeps the floor-zero count (Python and GDScript agree)."""
    assert curves.hostiles_per_room(floor) == 3


@pytest.mark.parametrize(
    ("floor", "expected"),
    [(0, 0), (3, 0), (4, 1), (16, 4), (30, 4)],
)
def test_extra_edges_grow_every_fourth_floor_then_cap(floor: int, expected: int) -> None:
    assert curves.extra_edges(floor) == expected


@pytest.mark.parametrize(
    ("floor", "expected"),
    [(0, 2), (2, 2), (3, 3), (9, 5), (12, 6), (30, 6)],
)
def test_rumor_count_grows_every_third_floor_then_caps(floor: int, expected: int) -> None:
    assert curves.rumor_count(floor) == expected


@pytest.mark.parametrize(
    ("floor", "expected"),
    [(0, 40), (1, 50), (4, 80), (7, 110), (8, 120), (30, 120)],
)
def test_persona_will_max_grows_ten_a_floor_then_caps(floor: int, expected: int) -> None:
    assert curves.persona_will_max(floor) == expected


@pytest.mark.parametrize(
    ("floor", "expected"),
    [(0, 30), (1, 35), (4, 50), (9, 75), (10, 80), (30, 80)],
)
def test_persona_hp_max_grows_five_a_floor_then_caps(floor: int, expected: int) -> None:
    assert curves.persona_hp_max(floor) == expected


@pytest.mark.parametrize(
    ("floor", "expected"),
    [(0, 120), (1, 160), (4, 280), (9, 480), (30, 1320)],
)
def test_boss_hp_max_grows_forty_a_floor_uncapped(floor: int, expected: int) -> None:
    assert curves.boss_hp_max(floor) == expected


@pytest.mark.parametrize(
    ("floor", "expected"),
    [(0, 100), (1, 120), (4, 180), (9, 280), (30, 700)],
)
def test_boss_will_max_grows_twenty_a_floor_uncapped(floor: int, expected: int) -> None:
    assert curves.boss_will_max(floor) == expected


@pytest.mark.parametrize(
    ("floor", "expected"),
    [(0, 60), (5, 110), (15, 210), (25, 310)],
)
def test_miniboss_will_max_mirrors_the_game_sides_sixty_plus_ten_a_floor(floor: int, expected: int) -> None:
    """The bravest's will pool (D-BRAVEST), in parity with `game/floors/local_floor_generator.gd`."""
    assert curves.miniboss_will_max(floor) == expected
    assert curves.miniboss_will_max(floor) == 60 + floor * 10
    assert curves.miniboss_will_max(floor) > 0


@pytest.mark.parametrize("floor", [50, 100, 10_000])
def test_the_boss_curves_never_cap(floor: int) -> None:
    """Deliberate, like ``boss_telegraph_tier``: the boss always out-scales its floor."""
    assert curves.boss_hp_max(floor + 1) > curves.boss_hp_max(floor)
    assert curves.boss_will_max(floor + 1) > curves.boss_will_max(floor)
    assert curves.boss_hp_max(floor) > curves.persona_hp_max(floor)
    assert curves.boss_will_max(floor) > curves.persona_will_max(floor)


@pytest.mark.parametrize(
    ("floor", "hp_max", "strike_power"),
    [(0, 10, 9), (4, 10, 9), (5, 42, 10), (7, 65, 11), (9, 88, 12), (10, 100, 12), (11, 112, 13)],
)
def test_the_hostile_toughness_curve_starts_at_fodder_and_meets_the_player_at_ten(
    floor: int, hp_max: int, strike_power: int
) -> None:
    """D-FODDER: flat 10/9 through the opening band, the player's own 100/12 by floor ten."""
    assert curves.hostile_hp_max(floor) == hp_max
    assert curves.hostile_strike_power(floor) == strike_power


@pytest.mark.parametrize(("floor", "expected"), [(5, 10), (9, 12), (13, 14)])
def test_hostile_strike_power_rounds_ties_away_from_zero_to_match_the_game(floor: int, expected: int) -> None:
    """The game's ``roundi`` rounds .5 up; Python's ``round`` rounds it to even.

    These three floors land exactly on a half, so the two rules disagree by one
    on every single one of them. D-SPLIT lets the runtimes be independent, not
    divergent: a hostile must not hit for 13 in Godot and 14 in the oracle.
    """
    assert curves.hostile_strike_power(floor) == expected


@pytest.mark.parametrize("floor", FLOORS)
def test_hostile_telegraph_is_flat_zero_through_the_fodder_band_then_rejoins_the_roster_curve(floor: int) -> None:
    """A fodder hostile is readable by construction -- the opening floors teach the verbs."""
    expected = 0 if curves.is_fodder_floor(floor) else curves.telegraph_tier(floor)
    assert curves.hostile_telegraph_tier(floor) == expected


@pytest.mark.parametrize("floor", range(31))
def test_boss_floors_are_every_tenth_floor_and_never_floor_zero(floor: int) -> None:
    assert curves.is_boss_floor(floor) == (floor > 0 and floor % 10 == 0)


@pytest.mark.parametrize("floor", range(31))
def test_miniboss_floors_are_five_modulo_ten(floor: int) -> None:
    assert curves.is_miniboss_floor(floor) == (floor % 10 == 5)


@pytest.mark.parametrize("floor", range(31))
def test_a_test_floor_is_a_boss_or_a_miniboss_floor(floor: int) -> None:
    """RFC 0017 D-TESTFLOOR (proposal, not yet in ARCHITECTURE.md): a crossing there banks nothing."""
    assert curves.is_test_floor(floor) == (curves.is_boss_floor(floor) or curves.is_miniboss_floor(floor))


@pytest.mark.parametrize("floor", [5, 10, 15, 20])
def test_the_cadence_floors_are_test_floors(floor: int) -> None:
    assert curves.is_test_floor(floor) is True


@pytest.mark.parametrize("floor", [0, 1, 4, 6, 9, 11])
def test_floor_zero_and_the_ordinary_floors_are_not_test_floors(floor: int) -> None:
    assert curves.is_test_floor(floor) is False


@pytest.mark.parametrize(("floor", "expected"), [(5, 10), (15, 20), (25, 30)])
def test_boss_floor_below_names_the_next_boss_floor(floor: int, expected: int) -> None:
    assert curves.boss_floor_below(floor) == expected


@pytest.mark.parametrize("floor", [0, 4, 10, 20])
def test_boss_floor_below_is_none_off_the_miniboss_cadence(floor: int) -> None:
    assert curves.boss_floor_below(floor) is None


@pytest.mark.parametrize(
    ("floor", "expected"),
    [(0, 1.0), (4, 1.0), (5, 0.5), (9, 0.5), (10, 0.25), (15, 0.5), (20, 0.25)],
)
def test_heal_on_kill_tiers_by_fodder_deep_and_boss(floor: int, expected: float) -> None:
    assert curves.heal_on_kill(floor) == expected


@pytest.mark.parametrize("floor", range(5))
def test_effective_chamber_count_adds_two_through_the_fodder_band(floor: int) -> None:
    assert curves.effective_chamber_count(floor) == curves.chamber_count(floor) + 2


@pytest.mark.parametrize("floor", [5, 12, 30])
def test_effective_chamber_count_is_the_base_curve_past_the_fodder_band(floor: int) -> None:
    assert curves.effective_chamber_count(floor) == curves.chamber_count(floor)


def test_effective_chamber_count_recedes_after_the_fodder_band() -> None:
    """One of two deliberately non-monotonic curves (with ``hostiles_per_room``), so the sweep below leaves it out.

    The two extra chambers are a teaching space, not a difficulty knob: floor
    five takes them back because by then the player knows the verbs and the
    roster curve, not the floor plan, is what should be growing.
    """
    assert curves.effective_chamber_count(4) > curves.effective_chamber_count(5)


@pytest.mark.parametrize("floor", FLOORS)
def test_every_curve_is_monotonic_and_positive(floor: int) -> None:
    """A deeper floor is never smaller, easier, or emptier than a shallower one."""
    assert curves.chamber_count(floor + 1) >= curves.chamber_count(floor)
    assert curves.hostile_hp_max(floor + 1) >= curves.hostile_hp_max(floor)
    assert curves.hostile_strike_power(floor + 1) >= curves.hostile_strike_power(floor)
    assert curves.hostile_telegraph_tier(floor + 1) >= curves.hostile_telegraph_tier(floor)
    assert curves.hostile_hp_max(floor) >= 1
    assert curves.hostile_strike_power(floor) >= 1
    assert curves.telegraph_tier(floor + 1) >= curves.telegraph_tier(floor)
    if floor != curves.FODDER_FLOOR_MAX:  # the crowd thins to one there; pinned by its own test above
        assert curves.hostiles_per_room(floor + 1) >= curves.hostiles_per_room(floor)
    assert curves.extra_edges(floor + 1) >= curves.extra_edges(floor)
    assert curves.rumor_count(floor + 1) >= curves.rumor_count(floor)
    assert curves.persona_will_max(floor + 1) >= curves.persona_will_max(floor)
    assert curves.persona_hp_max(floor + 1) >= curves.persona_hp_max(floor)
    assert curves.boss_hp_max(floor + 1) >= curves.boss_hp_max(floor)
    assert curves.boss_will_max(floor + 1) >= curves.boss_will_max(floor)
    assert curves.hostiles_per_room(floor) >= 1
    assert curves.persona_will_max(floor) >= 1
    assert curves.persona_hp_max(floor) >= 1
    assert curves.boss_hp_max(floor) >= 1
    assert curves.boss_will_max(floor) >= 1


@pytest.mark.parametrize("floor", range(curves.FODDER_FLOOR_MAX + 1))
def test_attribute_base_is_flat_through_the_fodder_band(floor: int) -> None:
    """RFC 0012 A2: a fodder hostile is a neutral body, the same 50 on every opening floor."""
    assert curves.attribute_base(floor) == curves.ATTRIBUTE_BASE


@pytest.mark.parametrize("floor", range(curves.FODDER_FLOOR_MAX + 1, 31))
def test_attribute_base_rises_by_its_slope_past_the_fodder_band(floor: int) -> None:
    assert curves.attribute_base(floor) == curves.attribute_base(floor - 1) + curves.ATTRIBUTE_PER_FLOOR


@pytest.mark.parametrize("floor", FLOORS)
def test_attribute_base_is_monotonic(floor: int) -> None:
    assert curves.attribute_base(floor + 1) >= curves.attribute_base(floor)


@pytest.mark.parametrize("floor", FLOORS)
def test_a_boss_stands_its_lift_above_its_floors_attribute_base(floor: int) -> None:
    assert curves.boss_attribute_base(floor) == curves.attribute_base(floor) + curves.BOSS_ATTRIBUTE_LIFT


def test_the_attribute_base_is_the_simulations_neutral_body() -> None:
    """Parity: the oracle's floor curve and the balance sim agree on what a neutral body is."""
    assert curves.ATTRIBUTE_BASE == NEUTRAL_ATTRIBUTE_VALUE


# --- The decade persona allotment (#1045) -------------------------------------
#
# Personas are rare: each ten-floor decade draws 0 to PERSONAS_PER_DECADE_MAX
# persona floors from one keyed stream. A floor is persona-bearing only if the
# draw picked it, so the per-floor function is neither monotonic nor positive.

ALLOTMENT_SEEDS = tuple(SEED_CORPUS) + tuple(range(200))
ALLOTMENT_ROTATIONS = tuple(range(6))
ALLOTMENT_DECADES = tuple(range(12))


def test_the_allotment_constants_are_the_shipped_shape() -> None:
    assert curves.DECADE_FLOORS == 10
    assert curves.PERSONAS_PER_DECADE_MAX == 2


@pytest.mark.parametrize("seed", ALLOTMENT_SEEDS)
def test_each_decade_holds_at_most_two_persona_floors_inside_its_own_range(seed: int) -> None:
    for rotation in ALLOTMENT_ROTATIONS:
        for decade in ALLOTMENT_DECADES:
            held = curves.persona_floors(seed, rotation, decade)
            first = decade * curves.DECADE_FLOORS
            assert len(held) <= 2
            assert all(first <= floor < first + curves.DECADE_FLOORS for floor in held)


def test_every_count_zero_one_and_two_is_reachable_and_zero_is_legal_on_decade_zero() -> None:
    counts = set()
    zero_on_decade_zero = False
    for seed in ALLOTMENT_SEEDS:
        for rotation in ALLOTMENT_ROTATIONS:
            for decade in ALLOTMENT_DECADES:
                size = len(curves.persona_floors(seed, rotation, decade))
                counts.add(size)
                if decade == 0 and size == 0:
                    zero_on_decade_zero = True
    assert counts == {0, 1, 2}
    assert zero_on_decade_zero


def test_the_per_floor_sum_over_a_decade_equals_its_persona_floor_count() -> None:
    for seed in ALLOTMENT_SEEDS[:40]:
        for rotation in ALLOTMENT_ROTATIONS[1:]:
            for decade in ALLOTMENT_DECADES:
                first = decade * curves.DECADE_FLOORS
                total = sum(curves.persona_count(seed, rotation, f, admitted=True) for f in range(first, first + 10))
                assert total == len(curves.persona_floors(seed, rotation, decade))


@pytest.mark.parametrize(
    ("seed", "rotation", "decade", "expected"),
    [
        (20260905, 0, 0, [7, 9]),
        (20260905, 0, 1, []),
        (1, 0, 0, [3, 4]),
        (1, 0, 2, [27]),
        (424242, 0, 0, []),
        (424242, 0, 1, [16]),
        (99991, 0, 0, [0, 1]),
        (99991, 0, 2, [24, 27]),
        (7, 0, 1, [10, 13]),
        (7, 0, 2, [21, 26]),
        (20260905, 1, 0, [7]),
        (20260905, 1, 2, [20, 22]),
    ],
)
def test_the_allotment_is_pinned_by_its_keyed_draw(seed: int, rotation: int, decade: int, expected: list[int]) -> None:
    assert sorted(curves.persona_floors(seed, rotation, decade)) == expected


def test_the_allotment_is_deterministic_across_calls() -> None:
    assert curves.persona_floors(20260905, 0, 0) == curves.persona_floors(20260905, 0, 0)


def test_a_floor_agrees_with_its_decades_persona_floor_set_in_any_query_order() -> None:
    seed, rotation, decade = 20260905, 1, 0
    floors = list(range(10))
    random.Random(0).shuffle(floors)
    held = curves.persona_floors(seed, rotation, decade)
    for floor in floors:
        assert curves.persona_count(seed, rotation, floor, admitted=True) == int(floor in held)


def test_changing_the_rotation_or_the_seed_moves_some_decade() -> None:
    base = [curves.persona_floors(SEED_CORPUS[0], 0, d) for d in ALLOTMENT_DECADES]
    assert base != [curves.persona_floors(SEED_CORPUS[0], 1, d) for d in ALLOTMENT_DECADES]
    assert base != [curves.persona_floors(SEED_CORPUS[0] + 1, 0, d) for d in ALLOTMENT_DECADES]


def test_querying_a_later_decade_does_not_change_an_earlier_one() -> None:
    before = curves.persona_floors(SEED_CORPUS[0], 0, 0)
    curves.persona_floors(SEED_CORPUS[0], 0, 1)
    curves.persona_floors(SEED_CORPUS[0], 0, 2)
    assert curves.persona_floors(SEED_CORPUS[0], 0, 0) == before


def test_floor_nine_is_in_decade_zero_and_floor_ten_is_in_decade_one() -> None:
    assert curves.decade_of(9) == 0
    assert curves.decade_of(10) == 1


def test_a_floor_holds_at_most_one_persona_because_floors_are_distinct() -> None:
    for floor in range(120):
        assert curves.persona_count(SEED_CORPUS[0], 1, floor, admitted=True) in (0, 1)
