"""How many record facts the lost persona carries, by how deep her run went (RFC 0019 A2).

``curves.lost_fact_count`` is pure in the deepest floor: one fact from the
unlock, one more every ``LOST_FLOORS_PER_FACT`` floors past it, clamped to
``LOST_FACTS_MIN..LOST_FACTS_MAX``. The values are tuning (E1 #1099).
"""

from __future__ import annotations

import pytest

from isekai_oracle.floors import curves, rumors


@pytest.mark.parametrize(
    ("deepest", "expected"),
    [(0, 1), (10, 1), (11, 1), (15, 1), (16, 2), (20, 2), (21, 3), (25, 3), (26, 4), (31, 4), (100, 4), (10000, 4)],
)
def test_lost_fact_count_table(deepest: int, expected: int) -> None:
    assert curves.lost_fact_count(deepest) == expected


def test_lost_fact_count_is_monotone_non_decreasing() -> None:
    counts = [curves.lost_fact_count(deepest) for deepest in range(300)]

    assert counts == sorted(counts)


def test_lost_fact_count_stays_inside_the_clamp() -> None:
    assert {curves.lost_fact_count(deepest) for deepest in range(300)} == set(
        range(curves.LOST_FACTS_MIN, curves.LOST_FACTS_MAX + 1)
    )


def test_the_clamp_cannot_exceed_what_a_pool_can_hold() -> None:
    assert curves.LOST_FACTS_MAX <= curves.RUMOR_COUNT_MAX - rumors.MIN_BASE_RUMORS
    assert (curves.LOST_FACTS_MIN, curves.LOST_FACTS_MAX, curves.LOST_FLOORS_PER_FACT) == (1, 4, 5)
