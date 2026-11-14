"""The placed attribute layer's pure math (RFC 0017 A3, proposal D-PLACED).

The refusal check, the body-wide unspent balance, the sum onto the neutral
scale and the death decay. The decay pins are literals worked out from
``vitals_decay_amount(decay_debt(floor))`` through the neutral scale's slope,
never computed with ``decay_placed`` itself.
"""

from __future__ import annotations

import pytest

from isekai_oracle.contract.common import ATTRIBUTES
from isekai_oracle.contract.floor import ATTRIBUTE_NEUTRAL, ATTRIBUTE_SCALE_MAX
from isekai_oracle.contract.link_placed import PLACED_CEILING
from isekai_oracle.domain.placed import (
    POINTS_PER_LEVEL_UP,
    LayerState,
    PlacementRefusal,
    add_placed,
    decay_placed,
    refusal_for,
    unspent_points,
)
from isekai_oracle.domain.skill_progress import decay_debt
from isekai_oracle.domain.vitals import UNTRAINED_PROFICIENCY, attribute_on_neutral_scale, vitals_decay_amount

ZERO = LayerState(points=0, life_spent=0, life_ordinal=0)


def _layer(**rows: LayerState) -> dict[str, LayerState]:
    """All six rows, zero unless named."""
    return {attribute: rows.get(attribute, ZERO) for attribute in ATTRIBUTES}


def _spent(points: int, ordinal: int) -> LayerState:
    """A row holding ``points`` it spent in this life, up to level-up ``ordinal``."""
    return LayerState(points=points, life_spent=points, life_ordinal=ordinal)


class TestRefusalFor:
    def test_an_empty_layer_accepts_one_level_ups_award(self) -> None:
        assert refusal_for(_layer(), "dex", POINTS_PER_LEVEL_UP, 1) is None

    def test_exactly_at_the_ceiling_passes(self) -> None:
        layer = _layer(dex=LayerState(points=PLACED_CEILING - 1, life_spent=0, life_ordinal=0))
        assert refusal_for(layer, "dex", 1, 1) is None

    def test_past_the_ceiling_is_judged_against_the_attributes_current_layer(self) -> None:
        layer = _layer(dex=LayerState(points=PLACED_CEILING - 1, life_spent=0, life_ordinal=0))
        assert refusal_for(layer, "dex", 2, 10) is PlacementRefusal.OVER_CEILING

    def test_another_attributes_points_do_not_count_toward_the_ceiling(self) -> None:
        layer = _layer(str=LayerState(points=PLACED_CEILING, life_spent=0, life_ordinal=0))
        assert refusal_for(layer, "dex", 1, 1) is None

    def test_exactly_at_the_balance_passes(self) -> None:
        assert refusal_for(_layer(), "dex", POINTS_PER_LEVEL_UP * 2, 2) is None

    def test_one_past_the_balance_is_past_unspent(self) -> None:
        assert refusal_for(_layer(), "dex", POINTS_PER_LEVEL_UP + 1, 1) is PlacementRefusal.PAST_UNSPENT

    def test_a_claimed_ordinal_above_the_high_water_raises_the_award(self) -> None:
        layer = _layer(str=_spent(POINTS_PER_LEVEL_UP, 1))
        assert refusal_for(layer, "dex", POINTS_PER_LEVEL_UP, 2) is None

    def test_a_lower_claimed_ordinal_keeps_the_high_water_award(self) -> None:
        layer = _layer(str=_spent(POINTS_PER_LEVEL_UP, 3))
        assert refusal_for(layer, "dex", POINTS_PER_LEVEL_UP * 2, 1) is None

    def test_the_ceiling_is_checked_first_when_both_fail(self) -> None:
        layer = _layer(dex=LayerState(points=PLACED_CEILING, life_spent=0, life_ordinal=0))
        assert refusal_for(layer, "dex", POINTS_PER_LEVEL_UP + 1, 1) is PlacementRefusal.OVER_CEILING


class TestBodyWideUnspent:
    """Acceptance bullet 1: the body's unspent points, never one row's."""

    def test_spending_the_whole_award_on_str_leaves_dex_no_headroom_at_that_ordinal(self) -> None:
        layer = _layer(str=_spent(POINTS_PER_LEVEL_UP, 1))

        assert refusal_for(layer, "dex", 1, 1) is PlacementRefusal.PAST_UNSPENT
        assert refusal_for(layer, "dex", 1, 2) is None

    def test_a_split_that_sums_to_the_award_leaves_con_no_headroom(self) -> None:
        first = POINTS_PER_LEVEL_UP - 1
        layer = _layer(str=_spent(first, 1), dex=_spent(POINTS_PER_LEVEL_UP - first, 1))

        assert unspent_points(layer, 1) == 0
        assert refusal_for(layer, "con", 1, 1) is PlacementRefusal.PAST_UNSPENT

    def test_unspent_is_the_award_minus_every_rows_life_spent(self) -> None:
        layer = _layer(str=_spent(1, 2), wis=_spent(2, 1))
        assert unspent_points(layer, 2) == POINTS_PER_LEVEL_UP * 2 - 3
        assert unspent_points(layer, 4) == POINTS_PER_LEVEL_UP * 4 - 3

    def test_points_carried_over_a_death_are_not_spent_in_this_life(self) -> None:
        layer = _layer(str=LayerState(points=PLACED_CEILING, life_spent=0, life_ordinal=0))
        assert unspent_points(layer, 1) == POINTS_PER_LEVEL_UP


class TestRefusalVocabulary:
    def test_there_are_exactly_four_reasons_with_pinned_values(self) -> None:
        assert {reason.value for reason in PlacementRefusal} == {
            "over_ceiling",
            "past_unspent",
            "not_a_player",
            "body_moved",
        }
        assert PlacementRefusal.OVER_CEILING.value == "over_ceiling"
        assert PlacementRefusal.PAST_UNSPENT.value == "past_unspent"
        assert PlacementRefusal.NOT_A_PLAYER.value == "not_a_player"
        assert PlacementRefusal.BODY_MOVED.value == "body_moved"

    def test_refusal_for_decides_only_the_ceiling_and_the_balance(self) -> None:
        seen = {
            refusal_for(_layer(dex=_spent(points, 1)), "dex", extra, ordinal)
            for points in range(PLACED_CEILING + 1)
            for extra in range(1, PLACED_CEILING + 1)
            for ordinal in range(1, 8)
        }
        assert seen == {None, PlacementRefusal.OVER_CEILING, PlacementRefusal.PAST_UNSPENT}


class TestAddPlaced:
    def test_points_add_as_neutral_scale_units(self) -> None:
        profile = dict.fromkeys(ATTRIBUTES, ATTRIBUTE_NEUTRAL)
        summed = add_placed(profile, {"dex": 7})
        assert summed["dex"] == ATTRIBUTE_NEUTRAL + 7
        assert summed["str"] == ATTRIBUTE_NEUTRAL

    def test_the_sum_is_clamped_at_the_scale_maximum(self) -> None:
        summed = add_placed({"dex": ATTRIBUTE_SCALE_MAX - 3.0}, {"dex": 10})
        assert summed["dex"] == ATTRIBUTE_SCALE_MAX

    def test_an_empty_layer_returns_the_profile_unchanged(self) -> None:
        profile = {attribute: 40.0 + index for index, attribute in enumerate(ATTRIBUTES)}
        assert add_placed(profile, {}) == profile


class TestDecayPlaced:
    @pytest.mark.parametrize(
        ("floor", "taken"),
        [(0, 3), (3, 7), (5, 10), (8, 15), (9, 15)],
    )
    def test_pinned_values_from_a_full_layer(self, floor: int, taken: int) -> None:
        assert decay_placed(PLACED_CEILING, vitals_decay_amount(decay_debt(floor))) == taken

    def test_it_is_clamped_to_the_points_held(self) -> None:
        assert decay_placed(2, vitals_decay_amount(decay_debt(5))) == 2

    def test_zero_points_stay_zero(self) -> None:
        assert decay_placed(0, vitals_decay_amount(decay_debt(8))) == 0

    @pytest.mark.parametrize("floor", range(11))
    def test_the_rate_matches_a_use_derived_attribute_above_its_baseline(self, floor: int) -> None:
        """R3: the same death moves a placed point as far as a ``con`` above its baseline, within rounding."""
        amount = vitals_decay_amount(decay_debt(floor))
        taken = decay_placed(PLACED_CEILING, amount)
        start = UNTRAINED_PROFICIENCY + amount
        for step in range(21):
            proficiency = start + (100.0 - start) * step / 20
            drop = attribute_on_neutral_scale(proficiency) - attribute_on_neutral_scale(proficiency - amount)
            assert abs(taken - drop) <= 0.5, (floor, proficiency)
