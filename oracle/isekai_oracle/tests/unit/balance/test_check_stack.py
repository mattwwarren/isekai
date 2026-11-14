"""The armed stack's verdict: a candidate fought with the held skills it would share a hand with (RFC 0016 A1).

``check.check_stack`` is the sibling of ``check_balance``: the same bot, tier and
seed, but the skill the sim plays is the held skills' effects and the
candidate's, concatenated in that order. It records and never gates, so it
returns a ``StackVerdict`` and logs no ``balance_rejected``.
"""

from __future__ import annotations

import logging

import pytest

from isekai_oracle.balance import check, fight, modeled
from isekai_oracle.balance.check import StackVerdict
from isekai_oracle.contract.skill import Skill
from isekai_oracle.tests.helpers.effects import make_shape, make_simple, make_skill
from isekai_oracle.tests.helpers.invention import make_crossing
from isekai_oracle.tests.helpers.logs import capture_logs, logged_events
from isekai_oracle.tests.unit.skills.test_budget_recorded_fixtures import RECORDED_IDS, load_recorded_effects

TRIALS = 200
SMALL_TRIALS = 40
TERRAIN_HEAT = {"field": "terrain", "op": "eq", "value": "heat"}


def strike_skill(skill_id: str, value: float = 1.15) -> Skill:
    return make_skill([make_simple(target="verb.strike.power", op="mul", value=value)], id=skill_id)


class TestAStackOfOne:
    def test_with_nothing_held_it_is_the_solo_verdict(self) -> None:
        candidate = strike_skill("skill:candidate", 1.2)
        crossing = make_crossing()

        stacked = check.check_stack(candidate, [], crossing, n=TRIALS)
        solo = check.check_balance(candidate, crossing, n=TRIALS)

        assert isinstance(stacked, StackVerdict)
        assert stacked.size == 1
        assert stacked.verdict == solo

    def test_it_is_judged_at_the_crossings_tier_and_policy(self) -> None:
        candidate = strike_skill("skill:candidate", 1.2)
        crossing = make_crossing(difficulty_tier=3, motif_id="crowd_intimidate")

        stacked = check.check_stack(candidate, [], crossing, n=TRIALS)

        assert stacked.verdict == check.check_balance(candidate, crossing, n=TRIALS)
        assert stacked.verdict.policy == check.policy_for("crowd_intimidate")


class TestStackingEffects:
    def test_two_strike_buffs_move_the_win_rate_further_than_either_alone(self) -> None:
        held = strike_skill("skill:held")
        candidate = strike_skill("skill:candidate")
        crossing = make_crossing()

        solo_candidate = check.check_stack(candidate, [], crossing, n=TRIALS).verdict.delta
        solo_held = check.check_stack(held, [], crossing, n=TRIALS).verdict.delta
        stacked = check.check_stack(candidate, [held], crossing, n=TRIALS)

        assert stacked.size == 2
        assert stacked.verdict.delta > max(solo_candidate, solo_held)

    def test_the_stack_is_the_effects_concatenated_held_first_then_the_candidate(
        self, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        held_a = strike_skill("skill:a", 1.1)
        held_b = strike_skill("skill:b", 1.3)
        candidate = strike_skill("skill:candidate", 1.2)
        played: list[Skill | None] = []
        real = fight.simulate

        def spy(skill: Skill | None, policy: str, **kwargs: int) -> fight.SimResult:
            played.append(skill)
            return real(skill, policy, **kwargs)

        monkeypatch.setattr(fight, "simulate", spy)

        stacked = check.check_stack(candidate, [held_a, held_b], make_crossing(), n=SMALL_TRIALS)

        (stack_played,) = [skill for skill in played if skill is not None]
        assert stack_played.effects == [*held_a.effects, *held_b.effects, *candidate.effects]
        assert stacked.size == 3

    def test_the_candidates_decay_class_picks_the_band(self) -> None:
        candidate = make_skill([make_simple()], id="skill:candidate", decay_class="fast")

        stacked = check.check_stack(candidate, [], make_crossing(), n=SMALL_TRIALS)

        assert stacked.verdict.band == check.BANDS[candidate.decay_class]


class TestUnmodeled:
    def test_a_held_skill_with_an_unmeasured_when_clears_the_gate_and_flags_the_verdict(self) -> None:
        held = make_skill([make_simple(when=TERRAIN_HEAT)], id="skill:held")
        candidate = strike_skill("skill:candidate")

        stacked = check.check_stack(candidate, [held], make_crossing(), n=SMALL_TRIALS)

        assert (stacked.verdict.unmodeled, stacked.verdict.unmodeled_fields) == (True, ("terrain",))

    def test_the_names_are_the_sorted_union_over_every_member_with_the_sentinels(self) -> None:
        held_when = make_skill([make_simple(when=TERRAIN_HEAT)], id="skill:when")
        held_shape = make_skill([make_shape()], id="skill:shape")
        candidate = strike_skill("skill:candidate")

        stacked = check.check_stack(candidate, [held_when, held_shape], make_crossing(), n=SMALL_TRIALS)

        assert stacked.verdict.unmodeled is True
        assert stacked.verdict.unmodeled_fields == ("rider", "shape", "terrain")
        assert {modeled.SHAPE_UNMODELED, modeled.RIDER_UNMODELED} <= set(stacked.verdict.unmodeled_fields)

    def test_a_fully_modeled_stack_is_not_flagged(self) -> None:
        stacked = check.check_stack(
            strike_skill("skill:c"), [strike_skill("skill:h")], make_crossing(), n=SMALL_TRIALS
        )

        assert (stacked.verdict.unmodeled, stacked.verdict.unmodeled_fields) == (False, ())


class TestItOnlyRecords:
    def test_inputs_are_not_mutated(self) -> None:
        held = make_skill([make_simple(when=TERRAIN_HEAT)], id="skill:held")
        candidate = strike_skill("skill:candidate")
        held_before, candidate_before = held.model_dump(), candidate.model_dump()
        held_list = [held]

        check.check_stack(candidate, held_list, make_crossing(), n=SMALL_TRIALS)

        assert held.model_dump() == held_before
        assert candidate.model_dump() == candidate_before
        assert held_list == [held]

    def test_a_dominant_stack_logs_no_balance_rejected(self) -> None:
        held = strike_skill("skill:held", 3.0)
        candidate = strike_skill("skill:candidate", 3.0)

        with capture_logs(check.LOGGER, logging.DEBUG) as records:
            stacked = check.check_stack(candidate, [held], make_crossing(), n=TRIALS)

        assert stacked.verdict.code == check.DOMINANT
        assert "balance_rejected" not in logged_events(records)

    def test_it_leaves_check_balance_unchanged_on_every_recorded_effect_list(self) -> None:
        """The ``balance_code`` of every recorded fixture is the same before and after a stack is priced."""
        recorded = load_recorded_effects()
        crossing = make_crossing()
        skills = {
            fixture_id: make_skill(recorded[fixture_id], id=f"skill:{index}")
            for index, fixture_id in enumerate(RECORDED_IDS)
        }
        companion = strike_skill("skill:companion")

        before = {
            fixture_id: check.check_balance(skill, crossing, n=SMALL_TRIALS) for fixture_id, skill in skills.items()
        }
        for skill in skills.values():
            check.check_stack(skill, [companion], crossing, n=SMALL_TRIALS)
        after = {
            fixture_id: check.check_balance(skill, crossing, n=SMALL_TRIALS) for fixture_id, skill in skills.items()
        }

        assert after == before


class TestTheSharedBaseline:
    def test_the_bare_baseline_is_simulated_once_per_policy_tier_and_trials(
        self, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        check.clear_hold_fraction_caches()
        baselines = 0
        real = fight.simulate

        def spy(skill: Skill | None, policy: str, **kwargs: int) -> fight.SimResult:
            nonlocal baselines
            if skill is None:
                baselines += 1
            return real(skill, policy, **kwargs)

        monkeypatch.setattr(fight, "simulate", spy)
        crossing = make_crossing()

        first = check.check_stack(strike_skill("skill:one"), [], crossing, n=SMALL_TRIALS)
        second = check.check_stack(strike_skill("skill:two", 1.3), [strike_skill("skill:h")], crossing, n=SMALL_TRIALS)

        assert baselines == 1
        assert first.verdict.baseline_win_rate == second.verdict.baseline_win_rate

    def test_clearing_the_caches_drops_the_baseline(self, monkeypatch: pytest.MonkeyPatch) -> None:
        check.clear_hold_fraction_caches()
        baselines = 0
        real = fight.simulate

        def spy(skill: Skill | None, policy: str, **kwargs: int) -> fight.SimResult:
            nonlocal baselines
            if skill is None:
                baselines += 1
            return real(skill, policy, **kwargs)

        monkeypatch.setattr(fight, "simulate", spy)
        crossing = make_crossing()

        check.check_stack(strike_skill("skill:one"), [], crossing, n=SMALL_TRIALS)
        check.clear_hold_fraction_caches()
        check.check_stack(strike_skill("skill:one"), [], crossing, n=SMALL_TRIALS)

        assert baselines == 2
