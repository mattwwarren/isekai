"""Unit tests for the vitality/resolve credit math (RFC 0004 A2, #185).

No database, for the reason ``test_credit.py`` has none: every function here is
I/O-free, and ``tests/unit``'s conftest hard-fails a DB fixture.
"""

from __future__ import annotations

import pytest

from isekai_oracle.contract.common import Outcome
from isekai_oracle.domain.credit import (
    DIFFICULTY_MAX,
    DIFFICULTY_MIN,
    FAIL_CREDIT_FLOOR,
    PARTIAL_CREDIT_WEIGHT,
)
from isekai_oracle.domain.vitals import (
    HP_MAX_BONUS_CAP,
    MANA_MAX_BONUS_CAP,
    VITAL_POOL_COEF,
    VITALS_DECAY_RATE,
    WILL_MAX_BONUS_CAP,
    hp_max_bonus,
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

    def test_every_bonus_reaches_its_cap_at_full_proficiency(self) -> None:
        assert hp_max_bonus(100.0) == pytest.approx(HP_MAX_BONUS_CAP)
        assert will_max_bonus(100.0) == pytest.approx(WILL_MAX_BONUS_CAP)
        assert mana_max_bonus(100.0) == pytest.approx(MANA_MAX_BONUS_CAP)

    def test_it_is_linear_between_the_ends(self) -> None:
        assert hp_max_bonus(50.0) == pytest.approx(HP_MAX_BONUS_CAP / 2)

    def test_a_proficiency_past_the_end_of_the_scale_is_clamped(self) -> None:
        assert hp_max_bonus(140.0) == pytest.approx(HP_MAX_BONUS_CAP)

    def test_a_negative_proficiency_cannot_push_a_bonus_below_zero(self) -> None:
        """The contract's ``vitals`` object is ``minimum: 0``; a clamp here is what keeps it true."""
        assert will_max_bonus(-10.0) == 0.0


class TestVitalsDecayAmount:
    """D-DEATH costs vitals half what it costs a skill."""

    def test_it_is_half_the_skill_rate(self) -> None:
        assert vitals_decay_amount(30.0) == pytest.approx(30.0 * VITALS_DECAY_RATE)
        assert VITALS_DECAY_RATE == 0.5

    def test_no_debt_costs_nothing(self) -> None:
        assert vitals_decay_amount(0.0) == 0.0
