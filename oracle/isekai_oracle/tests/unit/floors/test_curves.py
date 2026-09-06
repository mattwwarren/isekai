"""The depth curves A7 documents, pinned by table.

RFC 0001 A7 asks for depth to scale telegraph speed and roster complexity "per
a documented curve". The curve *is* this table: a change here is a change to
how the descent feels, so it should never be an incidental diff.
"""

from __future__ import annotations

import pytest

from isekai_oracle.floors import curves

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
    [(0, 1), (4, 1), (5, 2), (12, 3), (30, 7)],
)
def test_hostiles_per_room_grows_every_fifth_floor(floor: int, expected: int) -> None:
    assert curves.hostiles_per_room(floor) == expected


@pytest.mark.parametrize(
    ("floor", "expected"),
    [(0, 2), (3, 2), (4, 3), (11, 4), (12, 5), (30, 5)],
)
def test_persona_count_grows_every_fourth_floor_then_caps(floor: int, expected: int) -> None:
    assert curves.persona_count(floor) == expected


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


@pytest.mark.parametrize("floor", FLOORS)
def test_every_curve_is_monotonic_and_positive(floor: int) -> None:
    """A deeper floor is never smaller, easier, or emptier than a shallower one."""
    assert curves.chamber_count(floor + 1) >= curves.chamber_count(floor)
    assert curves.telegraph_tier(floor + 1) >= curves.telegraph_tier(floor)
    assert curves.hostiles_per_room(floor + 1) >= curves.hostiles_per_room(floor)
    assert curves.persona_count(floor + 1) >= curves.persona_count(floor)
    assert curves.extra_edges(floor + 1) >= curves.extra_edges(floor)
    assert curves.rumor_count(floor + 1) >= curves.rumor_count(floor)
    assert curves.hostiles_per_room(floor) >= 1
    assert curves.persona_count(floor) >= 1
