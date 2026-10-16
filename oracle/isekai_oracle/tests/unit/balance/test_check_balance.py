"""The verdict A5 acts on: does this candidate skill move the win rate too far?"""

from __future__ import annotations

import logging
from collections.abc import Mapping, Sequence

import pytest

from isekai_oracle.balance import check, stats
from isekai_oracle.contract.common import DamageType, DecayClass
from isekai_oracle.contract.effect import Effect
from isekai_oracle.motifs.tracker import MotifCrossing
from isekai_oracle.tests.helpers.effects import make_simple, make_skill, typed_and_untyped

TRIALS = 200
CHECK_LOGGER = "isekai_oracle.balance.check"


def crossing(motif_id: str = "dodge_then_strike", *, difficulty_tier: int = 2) -> MotifCrossing:
    return MotifCrossing(
        actor="actor:1",
        motif_id=motif_id,
        score=12.0,
        difficulty_tier=difficulty_tier,
        event_ids=("event:1", "event:2"),
    )


@pytest.mark.parametrize("decay_class", list(DecayClass))
def test_every_decay_class_has_a_band(decay_class: DecayClass) -> None:
    low, high = check.BANDS[decay_class]

    assert low < 0.0 < high


def test_a_slower_decay_is_allowed_a_wider_swing() -> None:
    fast_low, fast_high = check.BANDS[DecayClass.FAST]
    normal_low, normal_high = check.BANDS[DecayClass.NORMAL]
    slow_low, slow_high = check.BANDS[DecayClass.SLOW]

    assert slow_high > normal_high > fast_high
    # All three share the same harmful floor -- only the dominant ceiling widens by class.
    assert fast_low == normal_low == slow_low


def test_bands_pin_the_tickets_literal_accept_thresholds() -> None:
    assert check.BANDS == {
        DecayClass.FAST: (-0.02, 0.10),
        DecayClass.NORMAL: (-0.02, 0.15),
        DecayClass.SLOW: (-0.02, 0.20),
    }


@pytest.mark.parametrize("decay_class", list(DecayClass))
def test_classify_bands_a_delta(decay_class: DecayClass) -> None:
    low, high = check.BANDS[decay_class]

    assert check.classify(0.0, decay_class) == check.ACCEPTED
    assert check.classify(high + 0.01, decay_class) == check.DOMINANT
    assert check.classify(low - 0.01, decay_class) == check.HARMFUL


@pytest.mark.parametrize("decay_class", list(DecayClass))
def test_the_band_edges_are_inclusive(decay_class: DecayClass) -> None:
    low, high = check.BANDS[decay_class]

    assert check.classify(high, decay_class) == check.ACCEPTED
    assert check.classify(low, decay_class) == check.ACCEPTED


@pytest.mark.parametrize(
    ("motif_id", "family"),
    [
        ("dodge_then_strike", "dodge"),
        ("dodge_burst", "dodge"),
        ("dodge_low_hp", "dodge"),
        ("crowd_intimidate", "social"),
        ("deceive_after_soothe", "social"),
        ("observe_then_persuade", "social"),
        ("observe_then_intimidate", "social"),
        ("jump_over_sweep", "other"),
        ("parry_then_strike", "other"),
        ("sneak_observe", "other"),
    ],
)
def test_motif_family_reads_the_verbs_off_both_pattern_shapes(motif_id: str, family: str) -> None:
    assert check.motif_family(motif_id) == family


def test_an_unknown_motif_falls_back_to_the_other_family() -> None:
    assert check.motif_family("motif:invented-by-the-model") == "other"


@pytest.mark.parametrize(
    ("motif_id", "policy"),
    [
        ("dodge_then_strike", "dodge_strike"),
        ("crowd_intimidate", "talker"),
        ("observe_then_persuade", "talker"),
        ("sneak_observe", "dodge_strike"),
        ("motif:unknown", "dodge_strike"),
    ],
)
def test_policy_for_picks_the_bot_that_exercises_the_motif(motif_id: str, policy: str) -> None:
    assert check.policy_for(motif_id) == policy


def test_a_zero_strike_cooldown_is_dominant() -> None:
    skill = make_skill([make_simple(target="verb.strike.cooldown_turns", op="set", value=0.0)])

    verdict = check.check_balance(skill, crossing(), n=TRIALS)

    assert verdict.code == check.DOMINANT
    assert verdict.accepted is False


def test_halving_strike_power_is_harmful() -> None:
    skill = make_skill([make_simple(target="verb.strike.power", op="mul", value=0.5)])

    verdict = check.check_balance(skill, crossing(), n=TRIALS)

    assert verdict.code == check.HARMFUL
    assert verdict.accepted is False


def test_a_verdict_carries_both_win_rates_and_the_band_it_was_judged_against() -> None:
    skill = make_skill([make_simple(target="verb.strike.cooldown_turns", op="set", value=0.0)])

    verdict = check.check_balance(skill, crossing(), n=TRIALS)

    assert verdict.skill_win_rate > verdict.baseline_win_rate
    assert verdict.delta == pytest.approx(verdict.skill_win_rate - verdict.baseline_win_rate)
    assert verdict.band == check.BANDS[DecayClass.NORMAL]
    assert verdict.policy == "dodge_strike"


def test_a_do_nothing_skill_is_accepted() -> None:
    skill = make_skill([make_simple(target="attr.dex", op="mul", value=1.01)])

    verdict = check.check_balance(skill, crossing(), n=TRIALS)

    assert verdict.code == check.ACCEPTED
    assert verdict.accepted is True
    assert verdict.delta == pytest.approx(0.0)


def test_the_decay_class_picks_the_band() -> None:
    effects = [make_simple(target="verb.strike.cooldown_turns", op="set", value=0.0)]
    slow = check.check_balance(make_skill(effects, decay_class="slow"), crossing(), n=TRIALS)

    assert slow.band == check.BANDS[DecayClass.SLOW]


def test_check_balance_is_deterministic() -> None:
    skill = make_skill([make_simple(target="verb.strike.power", op="mul", value=1.1)])

    assert check.check_balance(skill, crossing(), n=TRIALS) == check.check_balance(skill, crossing(), n=TRIALS)


def test_a_rejection_logs_exactly_one_warning(caplog: pytest.LogCaptureFixture) -> None:
    skill = make_skill([make_simple(target="verb.strike.cooldown_turns", op="set", value=0.0)])
    moment = crossing()

    with caplog.at_level(logging.WARNING, logger=CHECK_LOGGER):
        verdict = check.check_balance(skill, moment, n=TRIALS)

    records = [record for record in caplog.records if record.name == CHECK_LOGGER]
    assert len(records) == 1
    assert records[0].message == "balance_rejected"
    assert records[0].__dict__["motif_id"] == moment.motif_id
    assert records[0].__dict__["difficulty_tier"] == moment.difficulty_tier
    assert records[0].__dict__["verdict"]["code"] == verdict.code


def test_an_acceptance_is_not_logged(caplog: pytest.LogCaptureFixture) -> None:
    skill = make_skill([make_simple(target="attr.dex", op="mul", value=1.01)])

    with caplog.at_level(logging.WARNING, logger=CHECK_LOGGER):
        check.check_balance(skill, crossing(), n=TRIALS)

    assert [record for record in caplog.records if record.name == CHECK_LOGGER] == []


def test_a_typed_skill_gets_its_untyped_twins_verdict() -> None:
    """RFC 0012 A3: the gate's enemy resists nothing, so a type moves no verdict (R5)."""
    typed, untyped = typed_and_untyped("heat", target="verb.strike.power", op="mul", value=1.1)

    assert check.check_balance(make_skill([typed]), crossing(), n=TRIALS) == check.check_balance(
        make_skill([untyped]), crossing(), n=TRIALS
    )


def test_the_check_never_hands_the_sim_a_resist_table(monkeypatch: pytest.MonkeyPatch) -> None:
    """R5: ``enemy_resist`` has no production caller until B4 (#700); every arena the check fights resists nothing."""
    arenas: list[stats.Arena] = []
    real = stats.arena_for

    def spy(
        effects: Sequence[Effect] | None,
        tier: int,
        attributes: Mapping[str, float] | None = None,
        enemy_resist: Mapping[DamageType, float] | None = None,
    ) -> stats.Arena:
        assert enemy_resist is None
        arenas.append(real(effects, tier, attributes, enemy_resist))
        return arenas[-1]

    monkeypatch.setattr(stats, "arena_for", spy)

    check.check_balance(make_skill([make_simple(damage_type="heat")]), crossing(), n=TRIALS)

    assert len(arenas) == 2
    assert [dict(arena.enemy_resist) for arena in arenas] == [{}, {}]
    assert [arena.strike_type for arena in arenas] == [None, DamageType.HEAT]
