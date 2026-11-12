"""Unit tests for the vitality/resolve credit math (RFC 0004 A2, #185).

No database, for the reason ``test_credit.py`` has none: every function here is
I/O-free, and ``tests/unit``'s conftest hard-fails a DB fixture.
"""

from __future__ import annotations

from collections.abc import Callable
from itertools import pairwise

import pytest

from isekai_oracle.balance.gap import gap
from isekai_oracle.balance.stats import NEUTRAL_ATTRIBUTE_VALUE
from isekai_oracle.contract.common import ATTRIBUTES, Outcome, Verb
from isekai_oracle.contract.event import RedRoll
from isekai_oracle.contract.floor import ATTRIBUTE_SCALE_MAX, ATTRIBUTE_SCALE_MIN
from isekai_oracle.domain.credit import (
    DIFFICULTY_MAX,
    DIFFICULTY_MIN,
    FAIL_CREDIT_FLOOR,
    PARTIAL_CREDIT_WEIGHT,
    proficiency_from_use_count,
)
from isekai_oracle.domain.vitals import (
    BODY_MAX_BONUS_CAP,
    CALM_BONUS_CAP,
    CALM_CREDIT_PER_MEDITATION,
    HP_MAX_BONUS_CAP,
    LUCK_CREDIT_PER_SURVIVED_ROLL,
    MANA_MAX_BONUS_CAP,
    UNTRAINED_PROFICIENCY,
    VITAL_POOL_COEF,
    VITALS_DECAY_RATE,
    WILL_MAX_BONUS_CAP,
    attribute_on_neutral_scale,
    body_max_bonus,
    bonus_step_moved,
    calm_bonus,
    con_from_vitality,
    full_attribute_profile,
    hp_max_bonus,
    luck_credit_delta,
    mana_max_bonus,
    pool_fraction_moved,
    vital_credit_delta,
    vital_difficulty_weight,
    vitals_decay_amount,
    will_max_bonus,
)


class TestPoolFractionMoved:
    """How much of the pool the blow took, as a fraction of the whole."""

    def test_a_blow_that_took_a_quarter_reads_a_quarter(self) -> None:
        assert pool_fraction_moved(100.0, 75.0) == pytest.approx(0.25)

    def test_a_pool_that_did_not_move_reads_zero(self) -> None:
        assert pool_fraction_moved(60.0, 60.0) == 0.0

    def test_a_pool_that_refilled_reads_zero_rather_than_negative(self) -> None:
        """Healing is not damage survived. Crediting it would pay for a potion."""
        assert pool_fraction_moved(40.0, 90.0) == 0.0

    def test_a_full_pool_emptied_reads_one(self) -> None:
        assert pool_fraction_moved(100.0, 0.0) == pytest.approx(1.0)


class TestVitalDifficultyWeight:
    """The same clamp band ``credit.difficulty_weight`` is held to, on a different input."""

    def test_an_untouched_pool_sits_at_the_floor(self) -> None:
        assert vital_difficulty_weight(0.0) == pytest.approx(DIFFICULTY_MIN)

    def test_a_bigger_bite_weighs_more(self) -> None:
        assert vital_difficulty_weight(0.5) > vital_difficulty_weight(0.1)

    def test_it_is_linear_in_the_fraction_inside_the_band(self) -> None:
        assert vital_difficulty_weight(0.2) == pytest.approx(1.0 + VITAL_POOL_COEF * 0.2)

    def test_a_whole_pool_is_clamped_to_the_ceiling(self) -> None:
        assert vital_difficulty_weight(1.0) == pytest.approx(DIFFICULTY_MAX)

    def test_an_impossible_fraction_cannot_buy_past_the_ceiling(self) -> None:
        assert vital_difficulty_weight(12.0) == pytest.approx(DIFFICULTY_MAX)


class TestVitalCreditDelta:
    def test_damage_taken_and_survived_credits(self) -> None:
        credit = vital_credit_delta(100.0, 70.0, Outcome.SUCCESS, require_survival=True)

        assert credit == pytest.approx(vital_difficulty_weight(0.3))

    def test_a_lethal_blow_credits_nothing_when_survival_is_required(self) -> None:
        """D-VITALS: vitality is damage taken *and survived*. A body on the floor learned nothing."""
        assert vital_credit_delta(100.0, 0.0, Outcome.SUCCESS, require_survival=True) == 0.0

    def test_will_broken_outright_still_credits_when_survival_is_not_required(self) -> None:
        """Resolve has no survival gate: a will driven to zero is the exchange, not a death."""
        credit = vital_credit_delta(100.0, 0.0, Outcome.SUCCESS, require_survival=False)

        assert credit == pytest.approx(DIFFICULTY_MAX)

    def test_a_pool_that_did_not_move_credits_nothing(self) -> None:
        assert vital_credit_delta(80.0, 80.0, Outcome.SUCCESS, require_survival=True) == 0.0

    def test_a_failed_outcome_still_credits_a_nonzero_fraction(self) -> None:
        """D-CREDIT's fail floor reaches vitals too -- a failure that teaches nothing is ruled out."""
        failed = vital_credit_delta(100.0, 70.0, Outcome.FAIL, require_survival=True)
        succeeded = vital_credit_delta(100.0, 70.0, Outcome.SUCCESS, require_survival=True)

        assert failed > 0.0
        assert failed == pytest.approx(succeeded * FAIL_CREDIT_FLOOR)

    def test_a_partial_outcome_sits_between_the_floor_and_full_credit(self) -> None:
        partial = vital_credit_delta(100.0, 70.0, Outcome.PARTIAL, require_survival=True)
        succeeded = vital_credit_delta(100.0, 70.0, Outcome.SUCCESS, require_survival=True)

        assert partial == pytest.approx(succeeded * PARTIAL_CREDIT_WEIGHT)


class TestBonusCurves:
    """Additive bonuses over a base the game owns, not multipliers: zero at zero."""

    def test_every_bonus_is_zero_at_zero_proficiency(self) -> None:
        assert hp_max_bonus(0.0) == 0.0
        assert will_max_bonus(0.0) == 0.0
        assert mana_max_bonus(0.0) == 0.0
        assert calm_bonus(0.0) == 0.0

    def test_every_bonus_reaches_its_cap_at_full_proficiency(self) -> None:
        assert hp_max_bonus(100.0) == pytest.approx(HP_MAX_BONUS_CAP)
        assert will_max_bonus(100.0) == pytest.approx(WILL_MAX_BONUS_CAP)
        assert calm_bonus(100.0) == pytest.approx(CALM_BONUS_CAP)

    def test_it_is_linear_between_the_ends(self) -> None:
        assert hp_max_bonus(50.0) == pytest.approx(HP_MAX_BONUS_CAP / 2)
        assert calm_bonus(50.0) == pytest.approx(CALM_BONUS_CAP / 2)

    def test_a_proficiency_past_the_end_of_the_scale_is_clamped(self) -> None:
        assert hp_max_bonus(140.0) == pytest.approx(HP_MAX_BONUS_CAP)
        assert calm_bonus(140.0) == pytest.approx(CALM_BONUS_CAP)

    def test_a_negative_proficiency_cannot_push_a_bonus_below_zero(self) -> None:
        """The contract's ``vitals`` object is ``minimum: 0``; a clamp here is what keeps it true."""
        assert will_max_bonus(-10.0) == 0.0
        assert calm_bonus(-10.0) == 0.0


class TestEarnedBonusCurves:
    """Body and mana are earned above the untrained baseline, so a floored body reads zero (RFC 0015 A2)."""

    @pytest.mark.parametrize("bonus", [body_max_bonus, mana_max_bonus])
    def test_fresh_and_floored_both_read_zero(self, bonus: Callable[[float], float]) -> None:
        assert bonus(proficiency_from_use_count(0.0)) == 0.0
        assert bonus(UNTRAINED_PROFICIENCY) == 0.0
        assert bonus(0.0) == 0.0

    @pytest.mark.parametrize(
        ("bonus", "cap"), [(body_max_bonus, BODY_MAX_BONUS_CAP), (mana_max_bonus, MANA_MAX_BONUS_CAP)]
    )
    def test_it_is_linear_above_the_baseline_and_capped_at_the_top(
        self, bonus: Callable[[float], float], cap: float
    ) -> None:
        midpoint = (UNTRAINED_PROFICIENCY + 100.0) / 2
        assert bonus(midpoint) == pytest.approx(cap * (midpoint - UNTRAINED_PROFICIENCY) / 100.0)
        assert bonus(140.0) == pytest.approx(cap * (100.0 - UNTRAINED_PROFICIENCY) / 100.0)

    def test_a_negative_input_cannot_go_below_zero(self) -> None:
        assert body_max_bonus(-10.0) == 0.0
        assert mana_max_bonus(-10.0) == 0.0


class TestBonusStepMoved:
    @pytest.mark.parametrize(
        ("before", "after", "moved"),
        [(0.499, 0.501, True), (0.51, 0.99, False), (1.49, 1.5, True), (5.0, 5.0, False), (2.0, 1.4, True)],
    )
    def test_a_whole_point_crossing_is_a_step(self, before: float, after: float, moved: bool) -> None:
        assert bonus_step_moved(before, after) is moved


class TestCalmCurve:
    """What calm adds beyond the shared bonus curve: its own x-axis (D-CALM, RFC 0006 A1).

    Only what ``TestBonusCurves`` does not already cover. Calm's credit is flat
    per credited meditation, so the interesting property is that the count of
    meditated floors is what moves it.
    """

    def test_more_credited_meditations_mean_more_calm(self) -> None:
        """D-CALM: a body meditates deeper only by having meditated before."""
        proficiencies = [proficiency_from_use_count(n * CALM_CREDIT_PER_MEDITATION) for n in range(1, 6)]
        bonuses = [calm_bonus(proficiency) for proficiency in proficiencies]

        assert proficiencies == sorted(proficiencies)
        assert len(set(proficiencies)) == len(proficiencies)
        assert bonuses == sorted(bonuses)
        assert len(set(bonuses)) == len(bonuses)

    def test_both_calm_constants_are_positive(self) -> None:
        """A zero credit would make meditation free of consequence; a zero cap would make it pointless."""
        assert CALM_CREDIT_PER_MEDITATION > 0.0
        assert CALM_BONUS_CAP > 0.0


class TestVitalsDecayAmount:
    """D-DEATH costs vitals half what it costs a skill."""

    def test_it_is_half_the_skill_rate(self) -> None:
        assert vitals_decay_amount(30.0) == pytest.approx(30.0 * VITALS_DECAY_RATE)
        assert VITALS_DECAY_RATE == 0.5

    def test_no_debt_costs_nothing(self) -> None:
        assert vitals_decay_amount(0.0) == 0.0


def _red(*, success: bool) -> RedRoll:
    return RedRoll(deficit_pct=40.0, chance=0.6, success=success)


class TestConFromVitality:
    """D-ATTR: ``con`` is what vitality credit already measures, read under another name."""

    def test_it_reports_the_vitality_proficiency_unchanged(self) -> None:
        assert con_from_vitality(37.5) == pytest.approx(37.5)

    def test_an_untrained_body_reads_the_curves_own_baseline(self) -> None:
        baseline = proficiency_from_use_count(0.0)
        assert con_from_vitality(baseline) == pytest.approx(baseline)


class TestLuckCreditDelta:
    """D-ATTR: ``lck`` is grown by reds survived, and only by reds survived."""

    def test_a_survived_roll_credits_the_flat_constant(self) -> None:
        assert luck_credit_delta(_red(success=True)) == pytest.approx(LUCK_CREDIT_PER_SURVIVED_ROLL)

    def test_a_failed_roll_credits_nothing(self) -> None:
        assert luck_credit_delta(_red(success=False)) == 0.0

    def test_an_event_that_never_went_to_the_red_credits_nothing(self) -> None:
        """Mana covered the cost, so no gamble was taken and no luck was proved."""
        assert luck_credit_delta(None) == 0.0


class TestAttributeOnTheNeutralScale:
    """A proficiency, restated on the scale the hostiles' attributes and the gap curve share.

    Proficiency is a logistic over use: an untrained verb sits at ~1.7 and the
    midpoint (50) is ~90 weighted uses away. A hostile's attribute block centres
    on 50 and RFC 0012 asks that a neutral player and a floor-zero hostile sit
    near equality, so the untrained body has to land on 50, not on 1.7.
    """

    def test_the_untrained_baseline_is_the_neutral_attribute(self) -> None:
        assert attribute_on_neutral_scale(proficiency_from_use_count(0.0)) == pytest.approx(NEUTRAL_ATTRIBUTE_VALUE)

    def test_the_top_of_the_proficiency_scale_is_the_top_of_the_attribute_scale(self) -> None:
        assert attribute_on_neutral_scale(100.0) == pytest.approx(ATTRIBUTE_SCALE_MAX)

    def test_zero_proficiency_is_the_bottom_of_the_attribute_scale(self) -> None:
        assert attribute_on_neutral_scale(0.0) == pytest.approx(ATTRIBUTE_SCALE_MIN)

    def test_it_rises_strictly_with_proficiency(self) -> None:
        samples = [0.0, 0.5, proficiency_from_use_count(0.0), 10.0, 50.0, 99.0, 100.0]
        values = [attribute_on_neutral_scale(sample) for sample in samples]

        assert all(lower < higher for lower, higher in pairwise(values))

    def test_it_has_no_step_at_the_baseline(self) -> None:
        baseline = proficiency_from_use_count(0.0)
        below = attribute_on_neutral_scale(baseline - 1e-6)
        at = attribute_on_neutral_scale(baseline)
        above = attribute_on_neutral_scale(baseline + 1e-6)

        assert abs(at - below) < 1e-3
        assert abs(above - at) < 1e-3

    def test_each_half_is_linear_with_literal_values(self) -> None:
        """Interior points worked by hand from the formula, so a curve that only hits the anchors fails.

        With baseline b = 1.7124: below b the line runs 0 -> 50, so b/2 is 25; above it the
        line runs 50 -> 100 over (100 - b), so 50 is 50 + 50 * (50 - b) / (100 - b).
        """
        baseline = proficiency_from_use_count(0.0)

        assert attribute_on_neutral_scale(baseline / 2) == pytest.approx(25.0)
        assert attribute_on_neutral_scale(14.0) == pytest.approx(56.251, abs=1e-3)
        assert attribute_on_neutral_scale(50.0) == pytest.approx(74.564, abs=1e-3)
        assert attribute_on_neutral_scale(61.0) == pytest.approx(80.160, abs=1e-3)

    def test_a_proficiency_off_the_scale_is_held_to_its_ends(self) -> None:
        assert attribute_on_neutral_scale(-5.0) == pytest.approx(ATTRIBUTE_SCALE_MIN)
        assert attribute_on_neutral_scale(150.0) == pytest.approx(ATTRIBUTE_SCALE_MAX)

    def test_an_untrained_body_trades_evenly_with_a_neutral_one(self) -> None:
        untrained = attribute_on_neutral_scale(proficiency_from_use_count(0.0))

        assert gap(untrained, NEUTRAL_ATTRIBUTE_VALUE) == pytest.approx(0.5)


class TestFullAttributeProfile:
    """All six attributes in one object -- the four averaged ones plus ``con`` and ``lck``."""

    def test_it_reports_every_contract_attribute(self) -> None:
        profile = full_attribute_profile({}, None, None)

        assert sorted(profile) == sorted(ATTRIBUTES)

    def test_an_actor_with_no_credit_at_all_sits_on_the_neutral_attribute(self) -> None:
        profile = full_attribute_profile({}, None, None)

        assert all(value == pytest.approx(NEUTRAL_ATTRIBUTE_VALUE) for value in profile.values())

    def test_con_and_lck_read_their_stored_proficiencies_on_the_neutral_scale(self) -> None:
        profile = full_attribute_profile({Verb.DODGE: 80.0}, 61.0, 14.0)

        assert con_from_vitality(61.0) == 61.0
        assert profile["con"] == pytest.approx(80.160, abs=1e-3)
        assert profile["lck"] == pytest.approx(56.251, abs=1e-3)

    def test_the_averaged_four_are_the_mean_proficiency_on_the_neutral_scale(self) -> None:
        """``con``/``lck`` are merged in beside them, never folded into their average."""
        baseline = proficiency_from_use_count(0.0)
        profile = full_attribute_profile({Verb.DODGE: 100.0}, 61.0, 14.0)

        # The mean sits a quarter of the way from the baseline to 100, so it is a quarter of the
        # way from 50 to 100 on the attribute scale, whatever the baseline is.
        assert (100.0 + baseline * 3) / 4 - baseline == pytest.approx((100.0 - baseline) / 4)
        assert profile["dex"] == pytest.approx(62.5)
        assert profile["str"] == pytest.approx(NEUTRAL_ATTRIBUTE_VALUE)

    def test_a_body_wiped_to_zero_proficiency_reports_the_bottom_of_the_scale(self) -> None:
        profile = full_attribute_profile({}, 0.0, 0.0)

        assert profile["con"] == pytest.approx(ATTRIBUTE_SCALE_MIN)
        assert profile["lck"] == pytest.approx(ATTRIBUTE_SCALE_MIN)
