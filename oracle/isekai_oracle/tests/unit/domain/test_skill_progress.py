"""Unit tests for the pure skill-progression math (RFC 0001 A6).

The sibling of ``test_credit``: same shape, same I/O-free constraint, but the
x-axis is a *skill's* cumulative fires rather than a verb's weighted uses. The
inverse sigmoid is the load-bearing piece here -- decay subtracts from
``proficiency``, and only ``use_count_from_proficiency`` keeps the stored pair
consistent afterwards.
"""

from __future__ import annotations

import math

import pytest

from isekai_oracle.contract.common import Outcome
from isekai_oracle.domain import credit
from isekai_oracle.domain.skill_progress import (
    DECAY_BASE,
    DECAY_CAP,
    DECAY_PER_FLOOR,
    DORMANCY_FLOOR,
    DORMANT_CREDIT_MULTIPLIER,
    EFFECT_SCALE_MAX,
    EFFECT_SCALE_MIN,
    EVOLUTION_THRESHOLD,
    EVOLVE_USAGE_GATE,
    FIRE_CREDIT,
    SKILL_LOGISTIC_K,
    SKILL_LOGISTIC_M,
    decay_debt,
    effect_scale_for_proficiency,
    fire_credit,
    skill_proficiency_from_use_count,
    use_count_from_proficiency,
)
from isekai_oracle.tests.helpers.events import make_ctx, make_event

PCT_SCALE = 100.0


class TestSkillProficiencyCurve:
    def test_the_midpoint_is_half_proficiency(self) -> None:
        assert skill_proficiency_from_use_count(SKILL_LOGISTIC_M) == pytest.approx(50.0)

    def test_the_midpoint_is_sixty_fires_not_ninety(self) -> None:
        """A skill's curve is deliberately steeper in fires than a verb's is in uses."""
        assert SKILL_LOGISTIC_M == 60.0
        assert SKILL_LOGISTIC_M < credit.LOGISTIC_M

    @pytest.mark.parametrize("use_count", [0.0, 15.0, 60.0, 120.0, 400.0])
    def test_it_matches_the_logistic_it_claims(self, use_count: float) -> None:
        expected = PCT_SCALE / (1.0 + math.exp(-SKILL_LOGISTIC_K * (use_count - SKILL_LOGISTIC_M)))

        assert skill_proficiency_from_use_count(use_count) == pytest.approx(expected)

    def test_it_is_monotonic(self) -> None:
        values = [skill_proficiency_from_use_count(count) for count in (0.0, 10.0, 30.0, 60.0, 90.0, 150.0)]

        assert values == sorted(values)

    def test_it_stays_inside_the_percent_scale(self) -> None:
        """Saturates *to* 100 in float64 rather than approaching it, and never past."""
        assert 0.0 < skill_proficiency_from_use_count(0.0) < PCT_SCALE
        assert skill_proficiency_from_use_count(1000.0) <= PCT_SCALE


class TestUseCountFromProficiency:
    @pytest.mark.parametrize("use_count", [0.0, 15.0, 60.0, 120.0, 400.0])
    def test_it_round_trips_the_forward_curve(self, use_count: float) -> None:
        proficiency = skill_proficiency_from_use_count(use_count)

        assert use_count_from_proficiency(proficiency) == pytest.approx(use_count)

    def test_the_midpoint_inverts_to_the_midpoint(self) -> None:
        assert use_count_from_proficiency(50.0) == pytest.approx(SKILL_LOGISTIC_M)

    def test_zero_proficiency_is_finite_not_negative_infinity(self) -> None:
        """Decay can drive a skill to exactly 0, and the pair still has to be storable."""
        inverted = use_count_from_proficiency(0.0)

        assert math.isfinite(inverted)

    def test_a_full_hundred_is_finite_too(self) -> None:
        assert math.isfinite(use_count_from_proficiency(PCT_SCALE))


class TestEffectScale:
    def test_an_untrained_skill_lands_at_the_floor(self) -> None:
        assert effect_scale_for_proficiency(0.0) == pytest.approx(EFFECT_SCALE_MIN)
        assert pytest.approx(0.6) == EFFECT_SCALE_MIN

    def test_a_mastered_skill_lands_at_full_strength(self) -> None:
        assert effect_scale_for_proficiency(PCT_SCALE) == pytest.approx(EFFECT_SCALE_MAX)
        assert pytest.approx(1.0) == EFFECT_SCALE_MAX

    def test_the_midpoint_is_linear_between_them(self) -> None:
        assert effect_scale_for_proficiency(50.0) == pytest.approx((EFFECT_SCALE_MIN + EFFECT_SCALE_MAX) / 2)

    @pytest.mark.parametrize("proficiency", [-10.0, 0.0, 25.0, 100.0, 250.0])
    def test_it_never_leaves_its_band(self, proficiency: float) -> None:
        assert EFFECT_SCALE_MIN <= effect_scale_for_proficiency(proficiency) <= EFFECT_SCALE_MAX


class TestDecayDebt:
    def test_the_first_floor_costs_the_base(self) -> None:
        assert decay_debt(0) == pytest.approx(DECAY_BASE)
        assert decay_debt(0) == pytest.approx(10.0)

    def test_it_grows_per_floor(self) -> None:
        assert decay_debt(5) == pytest.approx(DECAY_BASE + DECAY_PER_FLOOR * 5)

    def test_it_caps(self) -> None:
        assert decay_debt(10) == pytest.approx(DECAY_CAP)
        assert decay_debt(50) == pytest.approx(DECAY_CAP)
        assert pytest.approx(60.0) == DECAY_CAP

    def test_it_is_never_above_the_cap(self) -> None:
        assert all(decay_debt(floor) <= DECAY_CAP for floor in range(0, 100))


class TestFireCredit:
    def test_a_dormant_fire_credits_double(self) -> None:
        event = make_event()

        assert fire_credit(event, dormant=True) == pytest.approx(
            DORMANT_CREDIT_MULTIPLIER * fire_credit(event, dormant=False)
        )
        assert pytest.approx(2.0) == DORMANT_CREDIT_MULTIPLIER

    @pytest.mark.parametrize(
        "event_kwargs",
        [
            {},
            {"ctx": make_ctx(hp_pct=10.0, enemies_in_range=3)},
            {"ctx": make_ctx(telegraph_tier=3)},
            {"target": None, "ctx": make_ctx(enemies_in_range=0)},
            {"outcome": Outcome.FAIL},
        ],
    )
    def test_it_is_the_fire_constant_times_the_shared_difficulty_weight(self, event_kwargs: dict[str, object]) -> None:
        """A6 reuses ``credit.difficulty_weight`` rather than restating the context model."""
        event = make_event(**event_kwargs)

        assert fire_credit(event, dormant=False) == pytest.approx(FIRE_CREDIT * credit.difficulty_weight(event))

    def test_a_hard_fire_credits_more_than_an_idle_one(self) -> None:
        hard = make_event(ctx=make_ctx(hp_pct=10.0, enemies_in_range=3))
        idle = make_event(target=None, ctx=make_ctx(enemies_in_range=0))

        assert fire_credit(hard, dormant=False) > fire_credit(idle, dormant=False)

    def test_outcome_does_not_weight_a_fire(self) -> None:
        """A skill fires because a motif matched; the verb's own outcome is already priced by A1."""
        succeeded = make_event(outcome=Outcome.SUCCESS)
        failed = make_event(outcome=Outcome.FAIL)

        assert fire_credit(succeeded, dormant=False) == pytest.approx(fire_credit(failed, dormant=False))


class TestEvolveUsageGate:
    """The proficiency at which a held skill may be offered for a picked evolution (RFC 0015 A4)."""

    def test_the_gate_starts_at_25(self) -> None:
        assert EVOLVE_USAGE_GATE == 25.0

    def test_the_gate_sits_between_dormancy_and_the_passive_threshold(self) -> None:
        """A dormant skill is below the gate, and a pick is an earlier door than the passive route's."""
        assert DORMANCY_FLOOR < EVOLVE_USAGE_GATE < EVOLUTION_THRESHOLD
