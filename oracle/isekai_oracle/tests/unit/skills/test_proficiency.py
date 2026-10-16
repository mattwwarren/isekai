"""Scaling a granted skill's effects by how well its owner actually knows it (A6).

Reuses ``budget.scale_toward_neutral`` rather than restating the per-form
arithmetic, which is what makes the result clamp-safe by construction: neutral
is the least powerful *legal* value, so a factor in ``[0, 1]`` can never walk a
value out of its clamp.
"""

from __future__ import annotations

import pytest

from isekai_oracle.contract.effect import AuraEffect, ChainEffect, ConvertEffect, Effect, SimpleEffect
from isekai_oracle.domain.skill_progress import EFFECT_SCALE_MAX, effect_scale_for_proficiency
from isekai_oracle.skills import budget, clamps
from isekai_oracle.skills.proficiency import scale_by_proficiency
from isekai_oracle.tests.helpers.effects import make_aura, make_chain, make_convert, make_simple

PROFICIENCIES = [0.0, 25.0, 50.0, 75.0, 100.0]

ALL_FORMS: list[Effect] = [
    make_simple(target="verb.strike.power", op="mul", value=2.0),
    make_simple(target="attr.dex", op="add", value=8.0),
    make_chain(window_ms=1200),
    make_convert(ratio=0.7),
    make_aura(radius=300.0, disposition_delta=0.4),
]


class TestScaleByProficiency:
    @pytest.mark.parametrize("proficiency", PROFICIENCIES)
    def test_every_scaled_effect_stays_inside_its_clamp(self, proficiency: float) -> None:
        scaled = scale_by_proficiency(ALL_FORMS, proficiency)

        assert [clamps.violation(effect) for effect in scaled] == [None] * len(ALL_FORMS)

    def test_full_proficiency_leaves_the_effects_untouched(self) -> None:
        assert effect_scale_for_proficiency(100.0) == pytest.approx(EFFECT_SCALE_MAX)

        scaled = scale_by_proficiency(ALL_FORMS, 100.0)

        assert scaled == ALL_FORMS

    def test_an_untrained_skill_is_weaker_than_a_mastered_one(self) -> None:
        untrained = scale_by_proficiency(ALL_FORMS, 0.0)
        mastered = scale_by_proficiency(ALL_FORMS, 100.0)

        assert budget.power_total(untrained, tier=None) < budget.power_total(mastered, tier=None)

    @pytest.mark.parametrize("proficiency", PROFICIENCIES)
    def test_it_never_raises_an_effects_power(self, proficiency: float) -> None:
        scaled = scale_by_proficiency(ALL_FORMS, proficiency)

        assert budget.power_total(scaled, tier=None) <= budget.power_total(ALL_FORMS, tier=None) + 1e-9

    def test_it_returns_a_new_list_and_leaves_the_input_alone(self) -> None:
        original = make_simple(target="verb.strike.power", op="mul", value=2.0)
        effects: list[Effect] = [original]

        scaled = scale_by_proficiency(effects, 0.0)

        assert scaled is not effects
        assert effects == [original]

    def test_a_simple_multiplier_moves_toward_one(self) -> None:
        effect = make_simple(target="verb.strike.power", op="mul", value=2.0)

        scaled = scale_by_proficiency([effect], 0.0)[0]

        assert isinstance(scaled, SimpleEffect)
        assert 1.0 < scaled.value < 2.0

    def test_a_simple_addend_moves_toward_zero(self) -> None:
        effect = make_simple(target="attr.dex", op="add", value=8.0)

        scaled = scale_by_proficiency([effect], 0.0)[0]

        assert isinstance(scaled, SimpleEffect)
        assert 0.0 < scaled.value < 8.0

    def test_a_chain_window_shrinks_toward_its_floor(self) -> None:
        effect = make_chain(window_ms=1200)

        scaled = scale_by_proficiency([effect], 0.0)[0]

        assert isinstance(scaled, ChainEffect)
        assert clamps.CHAIN_WINDOW_MS_CLAMP[0] <= scaled.window_ms < 1200

    def test_a_convert_ratio_shrinks_toward_its_floor(self) -> None:
        effect = make_convert(ratio=0.7)

        scaled = scale_by_proficiency([effect], 0.0)[0]

        assert isinstance(scaled, ConvertEffect)
        assert clamps.CONVERT_RATIO_CLAMP[0] <= scaled.ratio < 0.7

    def test_an_aura_shrinks_on_both_axes(self) -> None:
        effect = make_aura(radius=300.0, disposition_delta=0.4)

        scaled = scale_by_proficiency([effect], 0.0)[0]

        assert isinstance(scaled, AuraEffect)
        assert clamps.AURA_RADIUS_CLAMP[0] <= scaled.radius < 300.0
        assert abs(scaled.disposition_delta) < 0.4

    def test_an_empty_effect_list_scales_to_an_empty_list(self) -> None:
        assert scale_by_proficiency([], 50.0) == []

    def test_scaling_is_monotonic_in_proficiency(self) -> None:
        totals = [
            budget.power_total(scale_by_proficiency(ALL_FORMS, proficiency), tier=None)
            for proficiency in PROFICIENCIES
        ]

        assert totals == sorted(totals)
