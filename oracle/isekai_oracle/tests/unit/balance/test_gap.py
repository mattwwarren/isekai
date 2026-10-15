"""The gap curve (RFC 0012 A1, D-GAP): its shape, its exactness, and its golden vectors.

The curve is one function of the difference of two attributes, so every
property here is a property of that difference. The vectors under
``contract/fixtures/gap_curve/`` are what the game's twin (B2) asserts
against; a retune of ``GAP_SCALE`` updates that directory in the same change.
"""

from __future__ import annotations

import math
from itertools import pairwise

import pytest

from isekai_oracle.balance.gap import GAP_SCALE, gap
from isekai_oracle.tests.helpers.contract_fixtures import (
    GAP_CURVE_DIR,
    GAP_CURVE_VECTOR_FILE,
    gap_curve_vectors,
)

RETUNE = "retune: update contract/fixtures/gap_curve/"

OPPOSITIONS = (0.0, 50.0, 100.0)
"""The two ends of the attribute scale and its neutral midpoint."""

FRACTIONAL_PAIRS = ((30.5, 42.25), (0.1, 99.9), (37.3, 12.7), (1e-9, 3.0))


class TestShape:
    @pytest.mark.parametrize("value", [0.0, 1.0, 37.3, 50.0, 100.0, 1e6])
    def test_equal_attributes_are_exactly_even(self, value: float) -> None:
        assert gap(value, value) == 0.5, RETUNE

    @pytest.mark.parametrize("opposition", OPPOSITIONS)
    def test_strictly_increasing_in_actor(self, opposition: float) -> None:
        for actor in range(200):
            assert gap(actor + 1.0, opposition) > gap(float(actor), opposition), f"actor {actor}; {RETUNE}"

    @pytest.mark.parametrize("actor", OPPOSITIONS)
    def test_strictly_decreasing_in_opposition(self, actor: float) -> None:
        for opposition in range(200):
            assert gap(actor, opposition + 1.0) < gap(actor, float(opposition)), f"opposition {opposition}; {RETUNE}"

    def test_open_interval_over_the_attribute_scale(self) -> None:
        for actor in range(101):
            for opposition in range(101):
                value = gap(float(actor), float(opposition))
                assert 0.0 < value < 1.0, f"({actor}, {opposition}) -> {value}; {RETUNE}"

    def test_scale_is_wired(self) -> None:
        assert gap(GAP_SCALE, 0.0) == pytest.approx(1.0 / (1.0 + math.exp(-1.0))), RETUNE

    def test_reads_only_the_difference(self) -> None:
        for actor, opposition in ((60.0, 50.0), (10.0, 90.0), (30.5, 42.25)):
            assert gap(actor + 7.0, opposition + 7.0) == pytest.approx(gap(actor, opposition)), RETUNE


class TestExactness:
    def test_a_pair_and_its_reverse_sum_to_exactly_one(self) -> None:
        for actor in range(201):
            for opposition in range(201):
                total = gap(float(actor), float(opposition)) + gap(float(opposition), float(actor))
                assert total == 1.0, f"({actor}, {opposition}) -> {total!r}; {RETUNE}"

    @pytest.mark.parametrize(("actor", "opposition"), FRACTIONAL_PAIRS)
    def test_fractional_pairs_sum_to_exactly_one(self, actor: float, opposition: float) -> None:
        assert gap(actor, opposition) + gap(opposition, actor) == 1.0, RETUNE


class TestDomain:
    def test_saturates_without_overflow(self) -> None:
        assert gap(0.0, 1e9) == 0.0
        assert gap(1e9, 0.0) == 1.0

    @pytest.mark.parametrize("bad", [math.nan, math.inf, -math.inf])
    def test_non_finite_actor_raises(self, bad: float) -> None:
        with pytest.raises(ValueError, match="finite"):
            gap(bad, 50.0)

    @pytest.mark.parametrize("bad", [math.nan, math.inf, -math.inf])
    def test_non_finite_opposition_raises(self, bad: float) -> None:
        with pytest.raises(ValueError, match="finite"):
            gap(50.0, bad)


class TestGoldenVectors:
    def test_directory_holds_exactly_the_one_file(self) -> None:
        assert sorted(p.name for p in GAP_CURVE_DIR.iterdir()) == [GAP_CURVE_VECTOR_FILE], RETUNE

    def test_file_declares_the_scale_the_oracle_runs(self) -> None:
        assert gap_curve_vectors().scale == GAP_SCALE, RETUNE

    def test_declared_tolerance_and_decimals(self) -> None:
        vectors = gap_curve_vectors()
        assert vectors.tolerance == 1e-9, RETUNE
        assert vectors.decimals == 12, RETUNE

    def test_every_vector_is_the_oracle_value(self) -> None:
        vectors = gap_curve_vectors()
        assert len(vectors.vectors) >= 20, RETUNE
        for vector in vectors.vectors:
            actual = gap(vector.actor, vector.opposition)
            assert abs(actual - vector.gap) <= 1e-12, (
                f"({vector.actor}, {vector.opposition}): file {vector.gap!r}, oracle {actual!r}; {RETUNE}"
            )

    def test_every_pair_is_present_in_both_orderings(self) -> None:
        by_pair = {(v.actor, v.opposition): v.gap for v in gap_curve_vectors().vectors}
        for (actor, opposition), expected in by_pair.items():
            assert (opposition, actor) in by_pair, f"({actor}, {opposition}) has no reverse; {RETUNE}"
            assert expected + by_pair[(opposition, actor)] == pytest.approx(1.0, abs=2e-12), RETUNE

    def test_an_equal_pair_expects_one_half(self) -> None:
        equal = [v for v in gap_curve_vectors().vectors if v.actor == v.opposition]
        assert equal, RETUNE
        assert all(v.gap == 0.5 for v in equal), RETUNE

    def test_expected_values_rise_with_the_actor_at_neutral_opposition(self) -> None:
        at_neutral = sorted((v.actor, v.gap) for v in gap_curve_vectors().vectors if v.opposition == 50.0)
        assert len(at_neutral) >= 5, RETUNE
        values = [value for _, value in at_neutral]
        assert all(later > earlier for earlier, later in pairwise(values)), RETUNE

    def test_vectors_span_the_attribute_scale(self) -> None:
        attributes = [x for v in gap_curve_vectors().vectors for x in (v.actor, v.opposition)]
        assert min(attributes) <= 0.0, RETUNE
        assert max(attributes) >= 100.0, RETUNE
