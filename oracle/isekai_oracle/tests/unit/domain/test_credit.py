"""Unit tests for the pure credit math (RFC 0001 D-CREDIT).

No database: every function under test is I/O-free by construction, which is
what keeps these in ``tests/unit`` (whose conftest hard-fails a DB fixture).
"""

from __future__ import annotations

import math

import pytest

from isekai_oracle.contract.common import ATTRIBUTES, TARGET_PATHS, Outcome, TargetKind, Verb
from isekai_oracle.domain.credit import (
    BASE_CURVES,
    DIFFICULTY_MAX,
    DIFFICULTY_MIN,
    FAIL_CREDIT_FLOOR,
    GOVERNING_VERBS,
    IDLE_DIFFICULTY_WEIGHT,
    LOGISTIC_K,
    LOGISTIC_M,
    PARTIAL_CREDIT_WEIGHT,
    SOCIAL_VERBS,
    VERB_PARAM_BASE,
    attribute_means,
    base_curve_modifiers,
    difficulty_weight,
    outcome_weight,
    proficiency_from_use_count,
    use_count_delta,
    use_count_from_proficiency,
    verb_modifier_delta,
)
from isekai_oracle.tests.helpers import make_ctx, make_event


class TestOutcomeWeight:
    """R3: success 1.0, partial 0.6, fail a configurable nonzero floor."""

    def test_success_is_full_credit(self) -> None:
        assert outcome_weight(Outcome.SUCCESS) == 1.0

    def test_partial_is_partial_credit(self) -> None:
        assert outcome_weight(Outcome.PARTIAL) == PARTIAL_CREDIT_WEIGHT
        assert outcome_weight(Outcome.PARTIAL) == pytest.approx(0.6)

    def test_fail_is_the_configured_floor(self) -> None:
        assert outcome_weight(Outcome.FAIL) == FAIL_CREDIT_FLOOR
        assert outcome_weight(Outcome.FAIL) == pytest.approx(0.3)

    def test_fail_credit_is_never_zero(self) -> None:
        """Asserted against the constant, so retuning the floor cannot make it zero."""
        assert FAIL_CREDIT_FLOOR > 0
        assert outcome_weight(Outcome.FAIL) > 0

    @pytest.mark.parametrize("outcome", list(Outcome))
    def test_every_outcome_credits_something(self, outcome: Outcome) -> None:
        assert outcome_weight(outcome) > 0


class TestDifficultyWeight:
    """R4/R5: context-derived weight, social substitution, idle short-circuit, clamp."""

    def test_idle_use_barely_counts(self) -> None:
        """No target and no enemies in range: rolling in an empty room (R5)."""
        event = make_event(target=None, ctx=make_ctx(target_kind=TargetKind.NONE, enemies_in_range=0))

        assert difficulty_weight(event) == IDLE_DIFFICULTY_WEIGHT
        assert difficulty_weight(event) == pytest.approx(0.1)

    def test_idle_requires_both_no_target_and_no_enemies(self) -> None:
        """An enemy in range is not idle even with no explicit target."""
        event = make_event(target=None, ctx=make_ctx(target_kind=TargetKind.NONE, enemies_in_range=2))

        assert difficulty_weight(event) > IDLE_DIFFICULTY_WEIGHT

    def test_combat_case_reproduces_the_formula_by_hand(self) -> None:
        """1 + 0.5*telegraph + 0.8*(1 - hp) + 0.15*min(enemies, 5)."""
        event = make_event(
            verb=Verb.DODGE,
            ctx=make_ctx(hp_pct=50.0, telegraph_tier=2, enemies_in_range=3),
        )

        expected = 1 + 0.5 * 2 + 0.8 * (1 - 0.5) + 0.15 * 3

        assert difficulty_weight(event) == pytest.approx(expected)
        assert difficulty_weight(event) == pytest.approx(2.85)

    def test_enemies_in_range_is_capped(self) -> None:
        """Past the cap, extra bodies add nothing (R4's min(enemies, 5))."""
        at_cap = make_event(ctx=make_ctx(enemies_in_range=5))
        over_cap = make_event(ctx=make_ctx(enemies_in_range=40))

        assert difficulty_weight(at_cap) == pytest.approx(difficulty_weight(over_cap))

    @pytest.mark.parametrize(
        ("will_pct", "expected_tier"),
        [
            (0.0, 0),
            (33.0, 0),
            (46.5, 1),
            (66.7, 2),
            (100.0, 3),
        ],
    )
    def test_social_verbs_substitute_will_for_telegraph(self, will_pct: float, expected_tier: int) -> None:
        """Breaking a strong will credits like dodging a fast telegraph (R4).

        The 46.5 row is the ``03_persuade_partial.json`` fixture's own value.
        """
        event = make_event(
            verb=Verb.PERSUADE,
            target="npc:warden-1",
            ctx=make_ctx(
                hp_pct=100.0,
                target_kind=TargetKind.NEUTRAL,
                target_will_pct=will_pct,
                enemies_in_range=0,
                telegraph_tier=0,
            ),
        )

        expected = min(1 + 0.5 * expected_tier, DIFFICULTY_MAX)

        assert difficulty_weight(event) == pytest.approx(expected)

    def test_social_verb_ignores_telegraph_tier(self) -> None:
        """The substitution replaces telegraph_tier, it does not add to it."""
        event = make_event(
            verb=Verb.INTIMIDATE,
            target="npc:warden-1",
            ctx=make_ctx(hp_pct=100.0, target_will_pct=0.0, telegraph_tier=3, enemies_in_range=0),
        )

        assert difficulty_weight(event) == pytest.approx(1.0)

    def test_social_verb_without_a_will_reading_scores_tier_zero(self) -> None:
        event = make_event(
            verb=Verb.SOOTHE,
            target="npc:warden-1",
            ctx=make_ctx(hp_pct=100.0, target_will_pct=None, telegraph_tier=0, enemies_in_range=0),
        )

        assert difficulty_weight(event) == pytest.approx(1.0)

    def test_clamped_at_the_floor(self) -> None:
        """Full HP, no telegraph, no enemies is the easiest non-idle case."""
        event = make_event(
            target="enemy:hollow-1",
            ctx=make_ctx(hp_pct=100.0, telegraph_tier=0, enemies_in_range=0),
        )

        assert difficulty_weight(event) == DIFFICULTY_MIN

    def test_clamped_at_the_ceiling(self) -> None:
        event = make_event(ctx=make_ctx(hp_pct=0.0, telegraph_tier=9, enemies_in_range=5))

        assert difficulty_weight(event) == DIFFICULTY_MAX

    def test_non_social_verbs_are_not_in_the_social_set(self) -> None:
        assert {Verb.PERSUADE, Verb.INTIMIDATE, Verb.DECEIVE, Verb.SOOTHE} == SOCIAL_VERBS


class TestUseCountDelta:
    """R3: use_count += w_outcome * w_difficulty."""

    def test_delta_is_the_product_of_both_weights(self) -> None:
        event = make_event(
            outcome=Outcome.PARTIAL,
            ctx=make_ctx(hp_pct=50.0, telegraph_tier=2, enemies_in_range=3),
        )

        assert use_count_delta(event) == pytest.approx(PARTIAL_CREDIT_WEIGHT * difficulty_weight(event))

    def test_failure_still_credits_a_nonzero_amount(self) -> None:
        event = make_event(outcome=Outcome.FAIL)

        assert use_count_delta(event) > 0


class TestProficiencyFromUseCount:
    """R6: 100 / (1 + exp(-k * (use_count - m))), k=0.045, m=90."""

    @pytest.mark.parametrize(
        ("use_count", "expected"),
        [
            (0.0, 1.7124),
            (45.0, 11.6603),
            (90.0, 50.0),
            (140.0, 90.4651),
            (200.0, 99.2967),
        ],
    )
    def test_five_pinned_points(self, use_count: float, expected: float) -> None:
        assert proficiency_from_use_count(use_count) == pytest.approx(expected, abs=1e-3)

    def test_matches_the_closed_form(self) -> None:
        for use_count in (0.0, 12.5, 90.0, 175.0):
            expected = 100 / (1 + math.exp(-LOGISTIC_K * (use_count - LOGISTIC_M)))
            assert proficiency_from_use_count(use_count) == pytest.approx(expected)

    def test_diminishing_returns_past_the_inflection(self) -> None:
        """A 30-use block bought at 140 is worth less than the same block at 90."""
        early_gain = proficiency_from_use_count(120) - proficiency_from_use_count(90)
        late_gain = proficiency_from_use_count(170) - proficiency_from_use_count(140)

        assert late_gain < early_gain

    def test_bounded_to_the_zero_to_one_hundred_range(self) -> None:
        """Strictly inside (0, 100) in the useful range; asymptotes to 100."""
        assert 0 < proficiency_from_use_count(0.0) < 100
        assert proficiency_from_use_count(300.0) < 100
        assert proficiency_from_use_count(10_000.0) == pytest.approx(100.0, abs=1e-6)


class TestBaseCurveModifiers:
    """R7: linear-in-proficiency multipliers keyed by contract target path."""

    @pytest.mark.parametrize("proficiency", [0.0, 25.0, 50.0, 75.0, 100.0])
    @pytest.mark.parametrize(
        ("verb", "param", "slope"),
        [
            (Verb.DODGE, "window_ms", 0.6),
            (Verb.DODGE, "cost", -0.35),
            (Verb.DODGE, "range", 0.25),
            (Verb.STRIKE, "power", 0.5),
            (Verb.STRIKE, "cooldown_ms", -0.25),
            (Verb.PARRY, "window_ms", 0.8),
            (Verb.PERSUADE, "power", 0.6),
            (Verb.PERSUADE, "cost", -0.3),
            (Verb.OBSERVE, "cooldown_ms", -0.5),
            (Verb.OBSERVE, "range", 0.4),
            (Verb.SNEAK, "cost", -0.3),
        ],
    )
    def test_table_driven_multipliers(self, verb: Verb, param: str, slope: float, proficiency: float) -> None:
        modifiers = base_curve_modifiers(verb, proficiency)

        assert modifiers[f"verb.{verb}.{param}"] == pytest.approx(1 + slope * (proficiency / 100))

    def test_proficiency_zero_is_the_identity_modifier(self) -> None:
        for verb in Verb:
            for multiplier in base_curve_modifiers(verb, 0.0).values():
                assert multiplier == pytest.approx(1.0)

    def test_every_verb_has_a_base_curve(self) -> None:
        assert set(BASE_CURVES) == set(Verb)

    def test_every_emitted_key_is_a_contract_target_path(self) -> None:
        for verb in Verb:
            for path in base_curve_modifiers(verb, 50.0):
                assert path in TARGET_PATHS

    def test_cost_only_verbs_emit_only_cost(self) -> None:
        for verb in (Verb.JUMP, Verb.CROUCH, Verb.SNEAK, Verb.SPRINT, Verb.BLOCK):
            assert set(base_curve_modifiers(verb, 100.0)) == {f"verb.{verb}.cost"}

    def test_social_verbs_share_one_curve(self) -> None:
        expected = base_curve_modifiers(Verb.PERSUADE, 60.0)
        for verb in SOCIAL_VERBS:
            actual = base_curve_modifiers(verb, 60.0)
            assert {path.rsplit(".", 1)[-1]: value for path, value in actual.items()} == {
                path.rsplit(".", 1)[-1]: value for path, value in expected.items()
            }


class TestVerbParamBase:
    """A3 (D-VERBMOD): the additive-delta conversion table for ``base_curve_modifiers``."""

    def test_every_base_curve_param_has_a_base_value(self) -> None:
        for verb, params in BASE_CURVES.items():
            for param in params:
                assert param in VERB_PARAM_BASE[verb]

    @pytest.mark.parametrize(
        ("verb", "param"),
        [
            (Verb.DODGE, "window_ms"),
            (Verb.DODGE, "cost"),
            (Verb.STRIKE, "power"),
            (Verb.PARRY, "window_ms"),
            (Verb.PERSUADE, "cost"),
            (Verb.CROUCH, "cost"),
        ],
    )
    def test_verb_modifier_delta_is_zero_at_the_identity_multiplier(self, verb: Verb, param: str) -> None:
        assert verb_modifier_delta(verb, param, 1.0) == 0.0

    @pytest.mark.parametrize(
        ("verb", "param", "multiplier", "expected"),
        [
            (Verb.DODGE, "window_ms", 1.6, 260.0 * 0.6),
            (Verb.DODGE, "cost", 0.65, 22.0 * -0.35),
        ],
    )
    def test_verb_modifier_delta_scales_with_base_value(
        self, verb: Verb, param: str, multiplier: float, expected: float
    ) -> None:
        assert verb_modifier_delta(verb, param, multiplier) == pytest.approx(expected)

    def test_zero_base_verb_always_yields_zero_delta(self) -> None:
        assert verb_modifier_delta(Verb.CROUCH, "cost", 0.5) == 0.0


class TestAttributeMeans:
    """R8: derived attributes are the mean proficiency of their governing verbs."""

    def test_governing_verbs_cover_every_verb_derived_attribute(self) -> None:
        """con and lck are grown elsewhere (D-ATTR); the other four are verb means."""
        assert set(GOVERNING_VERBS) < set(ATTRIBUTES)
        assert set(ATTRIBUTES) - set(GOVERNING_VERBS) == {"con", "lck"}

    def test_governing_verbs_are_real_verbs(self) -> None:
        for verbs in GOVERNING_VERBS.values():
            for verb in verbs:
                assert verb in set(Verb)

    def test_mean_over_governing_verbs(self) -> None:
        proficiencies = {
            Verb.DODGE: 80.0,
            Verb.JUMP: 40.0,
            Verb.SNEAK: 20.0,
            Verb.PARRY: 60.0,
            Verb.STRIKE: 30.0,
            Verb.BLOCK: 60.0,
            Verb.SPRINT: 90.0,
            Verb.OBSERVE: 10.0,
            Verb.CROUCH: 20.0,
            Verb.DECEIVE: 30.0,
            Verb.PERSUADE: 40.0,
            Verb.INTIMIDATE: 50.0,
            Verb.SOOTHE: 60.0,
        }

        means = attribute_means(proficiencies)

        assert means["dex"] == pytest.approx((80.0 + 40.0 + 20.0 + 60.0) / 4)
        assert means["str"] == pytest.approx((30.0 + 60.0 + 90.0) / 3)
        assert means["wis"] == pytest.approx((10.0 + 20.0 + 30.0) / 3)
        assert means["cha"] == pytest.approx((40.0 + 50.0 + 30.0 + 60.0) / 4)

    def test_untrained_verb_falls_back_to_the_zero_use_baseline(self) -> None:
        """An unused verb sits at the curve's own zero-use value, not at 0."""
        baseline = proficiency_from_use_count(0.0)

        means = attribute_means({})

        for attribute in GOVERNING_VERBS:
            assert means[attribute] == pytest.approx(baseline)

    def test_partial_input_mixes_measured_and_baseline(self) -> None:
        baseline = proficiency_from_use_count(0.0)

        means = attribute_means({Verb.STRIKE: 90.0})

        assert means["str"] == pytest.approx((90.0 + baseline + baseline) / 3)


class TestUseCountFromProficiency:
    """The inverse of the credit curve, which vitals decay needs for the reason skills do."""

    def test_it_round_trips_the_curve(self) -> None:
        for use_count in (0.0, 12.5, LOGISTIC_M, 200.0):
            assert use_count_from_proficiency(proficiency_from_use_count(use_count)) == pytest.approx(use_count)

    def test_the_midpoint_inverts_to_the_curve_midpoint(self) -> None:
        assert use_count_from_proficiency(50.0) == pytest.approx(LOGISTIC_M)

    def test_zero_proficiency_inverts_to_a_finite_use_count(self) -> None:
        """Decay can drive a stored proficiency to exactly 0, and that row still needs a number."""
        assert math.isfinite(use_count_from_proficiency(0.0))
        assert use_count_from_proficiency(0.0) < 0.0

    def test_full_proficiency_inverts_to_a_finite_use_count(self) -> None:
        assert math.isfinite(use_count_from_proficiency(100.0))
