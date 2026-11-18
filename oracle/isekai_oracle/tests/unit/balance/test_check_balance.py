"""The verdict A5 acts on: does this candidate skill move the win rate too far?"""

from __future__ import annotations

import dataclasses
import logging
from collections import Counter
from collections.abc import Callable, Mapping, Sequence
from typing import Any

import pytest

from isekai_oracle.balance import check, fight, modeled, policies, stats
from isekai_oracle.contract.common import DamageType, DecayClass, Verb
from isekai_oracle.contract.effect import Effect, SimpleEffect
from isekai_oracle.contract.skill import Skill
from isekai_oracle.invention import service
from isekai_oracle.motifs.tracker import MotifCrossing
from isekai_oracle.skills import budget
from isekai_oracle.tests.helpers.effects import (
    SHAPE_AT_CLAMP_MAX,
    make_aura,
    make_chain,
    make_convert,
    make_shape,
    make_simple,
    make_skill,
    typed_and_untyped,
)
from isekai_oracle.tests.helpers.sim_history import condition, make_round_context, patch_history, synthetic_history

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
        DecayClass.SLOW: (-0.02, 0.25),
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


def test_a_typed_skill_gets_its_untyped_twins_verdict_flagged_rider() -> None:
    """RFC 0012 A3: the gate's enemy resists nothing, so a type moves no rate (R5).

    RFC 0014 A1: the sim never models the rider a typed effect carries, so the
    verdict is the twin's apart from the two flags, ``unmodeled`` with ``"rider"``.
    """
    typed, untyped = typed_and_untyped("heat", target="verb.strike.power", op="mul", value=1.1)

    typed_verdict = check.check_balance(make_skill([typed]), crossing(), n=TRIALS)
    untyped_verdict = check.check_balance(make_skill([untyped]), crossing(), n=TRIALS)

    assert dataclasses.replace(typed_verdict, unmodeled=False, unmodeled_fields=()) == untyped_verdict
    assert (typed_verdict.unmodeled, typed_verdict.unmodeled_fields) == (True, (modeled.RIDER_UNMODELED,))
    assert (untyped_verdict.unmodeled, untyped_verdict.unmodeled_fields) == (False, ())


def test_a_type_with_no_rider_row_gets_its_untyped_twins_verdict_outright() -> None:
    """``dark`` has no rider-table row, so nothing flags it (the validator refuses it before the gate anyway)."""
    typed, untyped = typed_and_untyped("dark", target="verb.strike.power", op="mul", value=1.1)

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


def test_the_check_never_hands_the_sim_an_enemy_attribute_block(monkeypatch: pytest.MonkeyPatch) -> None:
    """RFC 0013 A2, proposal D-RECORDGATE: the gate's enemy has no attribute block, so a strike reads no opposition.

    A dominant skill is still judged DOMINANT against it; whether to grant it
    anyway is ``service``'s ``balance_gate`` decision, which this does not touch.
    """
    arenas: list[stats.Arena] = []
    real = fight.simulate_arena

    def spy(
        arena: stats.Arena,
        policy: str,
        *,
        seed: int,
        n: int = fight.DEFAULT_TRIALS,
        per_round: fight.PerRound | None = None,
    ) -> fight.SimResult:
        arenas.append(arena)
        return real(arena, policy, seed=seed, n=n, per_round=per_round)

    monkeypatch.setattr(fight, "simulate_arena", spy)

    verdict = check.check_balance(
        make_skill([make_simple(target="verb.strike.cooldown_turns", op="set", value=0.0)]), crossing(), n=TRIALS
    )

    assert verdict.code == check.DOMINANT
    assert len(arenas) == 2
    assert all(arena.enemy_attributes is None for arena in arenas)


# D-NET (ARCHITECTURE.md): the hold fraction, the one
# measurement predicate, and the unmodeled flag on the verdict.

FRESH = make_round_context()
DSS = make_round_context(last_verbs=(Verb.DODGE, Verb.STRIKE, Verb.STRIKE))
LOW_HP = make_round_context(hp_pct=30.0)

HP_LOW = {"field": "hp_pct", "op": "lt", "value": 40}
DSS_WHEN = {"field": "last_verbs", "op": "eq", "value": ["dodge", "strike", "strike"]}
NEVER_HELD = {"field": "last_verbs", "op": "in", "value": [["observe", "persuade", "strike"]]}
TERRAIN_HEAT = {"field": "terrain", "op": "eq", "value": "heat"}
TELEGRAPH_FAST = {"field": "telegraph_tier", "op": "ge", "value": 2}
MIXED = {"any": [HP_LOW, TERRAIN_HEAT]}
SIXTY = {"target": "verb.strike.power", "op": "set", "value": 60.0}


def _rare_low_hp(monkeypatch: pytest.MonkeyPatch) -> None:
    """``hp_pct lt 40`` holds in one round of ten: measured, under the floor."""
    patch_history(monkeypatch, {"dodge_strike": {LOW_HP: 1, FRESH: 9}, "talker": {FRESH: 10}})


def _common_low_hp(monkeypatch: pytest.MonkeyPatch) -> None:
    """``hp_pct lt 40`` holds in half the rounds: measured, over the floor."""
    patch_history(monkeypatch, {"dodge_strike": {LOW_HP: 5, FRESH: 5}, "talker": {FRESH: 10}})


class _RoundHistorySpy:
    """A cheap ``fight.round_history`` that records how it was asked."""

    def __init__(self, history: Mapping[modeled.RoundContext, int]) -> None:
        self.history = history
        self.calls: list[tuple[str, int, int, int]] = []

    def __call__(self, policy: str, *, tier: int, seed: int, n: int = fight.DEFAULT_TRIALS) -> Counter[Any]:
        self.calls.append((policy, tier, seed, n))
        return Counter(self.history)


class TestHoldFraction:
    def test_a_vacuous_all_always_holds_and_an_empty_any_never_does(self, monkeypatch: pytest.MonkeyPatch) -> None:
        patch_history(monkeypatch, {"dodge_strike": {FRESH: 3, DSS: 1}, "talker": {FRESH: 4}})

        assert check.hold_fraction(condition({"all": []}), 1) == 1.0
        assert check.hold_fraction(condition({"any": []}), 1) == 0.0

    def test_k_rounds_held_of_n_is_one_pooled_division(self, monkeypatch: pytest.MonkeyPatch) -> None:
        patch_history(monkeypatch, {"dodge_strike": synthetic_history({DSS: 3, FRESH: 1})})

        assert check.hold_fraction(condition(DSS_WHEN), 0) == 0.75

    def test_the_fraction_is_the_largest_across_the_hold_policies(self, monkeypatch: pytest.MonkeyPatch) -> None:
        patch_history(monkeypatch, {"dodge_strike": {DSS: 1, FRESH: 3}, "talker": {DSS: 1, FRESH: 1}})

        assert check.hold_fraction(condition(DSS_WHEN), 2) == 0.5

    def test_the_hold_policies_are_the_bots_a_family_can_name(self) -> None:
        assert tuple(sorted(set(check.FAMILY_POLICIES.values()))) == check.HOLD_POLICIES
        assert check.HOLD_POLICIES == ("dodge_strike", "talker")

    def test_a_history_for_reckless_moves_nothing(self, monkeypatch: pytest.MonkeyPatch) -> None:
        """``reckless`` is the calibration floor; no motif family maps to it (Adopted Assumption 20)."""
        patch_history(monkeypatch, {"reckless": {DSS: 10}, "dodge_strike": {FRESH: 1}, "talker": {FRESH: 1}})

        assert check.hold_fraction(condition(DSS_WHEN), 1) == 0.0

    def test_the_real_history_never_holds_observe_persuade_strike(self) -> None:
        """A structural zero: ``talker`` never strikes and ``dodge_strike`` never observes."""
        assert check.hold_fraction(condition(NEVER_HELD), 1) == 0.0
        assert check.is_measured(condition(NEVER_HELD), 1) is False


class TestTheHoldFractionCaches:
    def test_a_history_is_computed_once_per_policy_and_tier(self, monkeypatch: pytest.MonkeyPatch) -> None:
        spy = _RoundHistorySpy({FRESH: 2, LOW_HP: 2})
        monkeypatch.setattr(fight, "round_history", spy)

        assert check.hold_fraction(condition(HP_LOW), 1) == 0.5
        assert check.hold_fraction(condition(DSS_WHEN), 1) == 0.0

        assert sorted(spy.calls) == [
            ("dodge_strike", 1, check.CHECK_SEED, fight.DEFAULT_TRIALS),
            ("talker", 1, check.CHECK_SEED, fight.DEFAULT_TRIALS),
        ]

    def test_no_baseline_runs_for_an_unconditional_or_unmodeled_skill(self, monkeypatch: pytest.MonkeyPatch) -> None:
        spy = _RoundHistorySpy({FRESH: 1})
        monkeypatch.setattr(fight, "round_history", spy)

        check.check_balance(make_skill([make_simple()]), crossing(), n=20)
        check.check_balance(make_skill([make_simple(when=TERRAIN_HEAT), make_aura(when=MIXED)]), crossing(), n=20)

        assert spy.calls == []

    def test_the_key_is_the_condition_not_the_effect(self, monkeypatch: pytest.MonkeyPatch) -> None:
        patch_history(monkeypatch, {"dodge_strike": {LOW_HP: 1, FRESH: 1}})
        first = make_simple(when=HP_LOW).when
        second = make_aura(when=HP_LOW).when
        assert first is not None
        assert second is not None
        assert first is not second

        check.hold_fraction(first, 0)
        check.hold_fraction(second, 0)

        info = check._hold_fraction_of.cache_info()
        assert (info.misses, info.hits) == (1, 1)

    def test_the_model_keyed_cache_is_bounded(self) -> None:
        assert check._hold_fraction_of.cache_info().maxsize == check.HOLD_FRACTION_CACHE_MAXSIZE

    def test_clearing_empties_both_caches(self, monkeypatch: pytest.MonkeyPatch) -> None:
        monkeypatch.setattr(fight, "round_history", _RoundHistorySpy({FRESH: 1}))
        check.hold_fraction(condition(HP_LOW), 0)
        assert check._history.cache_info().currsize == 2
        assert check._hold_fraction_of.cache_info().currsize == 1

        check.clear_hold_fraction_caches()

        assert check._history.cache_info().currsize == 0
        assert check._hold_fraction_of.cache_info().currsize == 0

    def test_the_cache_bearing_names_are_exactly_the_known_four(self) -> None:
        """A new cache in ``check`` is a deliberate decision: add it here and to the clear."""
        cached = {name for name, value in vars(check).items() if callable(getattr(value, "cache_clear", None))}

        assert cached == {"_shipped_verbs", "_history", "_hold_fraction_of", "_baseline"}

    @pytest.mark.parametrize(("asked", "clamped"), [(9, 3), (4, 3), (-1, 0)])
    def test_an_out_of_range_tier_is_clamped_before_the_cache(
        self, monkeypatch: pytest.MonkeyPatch, asked: int, clamped: int
    ) -> None:
        patch_history(
            monkeypatch,
            {"dodge_strike": {FRESH: 1}},
            by_tier={0: {"dodge_strike": {LOW_HP: 1}}, 3: {"dodge_strike": {LOW_HP: 1, FRESH: 3}}},
        )
        expected = check.hold_fraction(condition(HP_LOW), clamped)
        size = check._hold_fraction_of.cache_info().currsize

        assert check.hold_fraction(condition(HP_LOW), asked) == expected
        assert check._hold_fraction_of.cache_info().currsize == size


class TestIsMeasured:
    @pytest.mark.parametrize("when", [TERRAIN_HEAT, TELEGRAPH_FAST, MIXED], ids=["world", "event", "mixed"])
    def test_an_unmodeled_condition_is_unmeasured_without_a_history(
        self, monkeypatch: pytest.MonkeyPatch, when: dict[str, Any]
    ) -> None:
        patched = patch_history(monkeypatch, {"dodge_strike": {FRESH: 1}})

        assert check.is_measured(condition(when), 1) is False
        assert patched.calls == []

    def test_a_modeled_condition_no_bot_ever_holds_is_unmeasured(self, monkeypatch: pytest.MonkeyPatch) -> None:
        patch_history(monkeypatch, {"dodge_strike": {DSS: 4, FRESH: 1}, "talker": {FRESH: 1}})

        assert check.is_measured(condition(NEVER_HELD), 1) is False
        assert check.is_measured(condition({"any": []}), 1) is False

    def test_a_modeled_condition_some_bot_holds_is_measured(self, monkeypatch: pytest.MonkeyPatch) -> None:
        _rare_low_hp(monkeypatch)

        assert check.is_measured(condition(HP_LOW), 1) is True
        assert check.is_measured(condition({"all": []}), 1) is True

    @pytest.mark.parametrize(
        ("when", "names"),
        [
            (TERRAIN_HEAT, ("terrain",)),
            (MIXED, ("terrain",)),
            (NEVER_HELD, ("last_verbs",)),
            ({"all": [NEVER_HELD, {"field": "hp_pct", "op": "lt", "value": 0}]}, ("hp_pct", "last_verbs")),
            ({"any": []}, ()),
        ],
        ids=["world", "mixed", "never-held", "never-held-all", "empty-any"],
    )
    def test_an_unmeasured_condition_names_its_fields(self, when: dict[str, Any], names: tuple[str, ...]) -> None:
        assert check.unmeasured_field_names(condition(when)) == names


class TestTheUnmodeledFlag:
    @pytest.mark.parametrize(
        ("when", "names"),
        [
            (TERRAIN_HEAT, ("terrain",)),
            (TELEGRAPH_FAST, ("telegraph_tier",)),
            (MIXED, ("terrain",)),
            (NEVER_HELD, ("last_verbs",)),
            ({"any": []}, ()),
        ],
        ids=["world", "event", "mixed", "never-held", "empty-any"],
    )
    def test_an_unmeasured_when_flags_the_verdict(
        self, monkeypatch: pytest.MonkeyPatch, when: dict[str, Any], names: tuple[str, ...]
    ) -> None:
        _rare_low_hp(monkeypatch)
        skill = make_skill([make_simple(target="verb.strike.power", op="mul", value=1.1, when=when)])

        verdict = check.check_balance(skill, crossing(), n=TRIALS)

        assert verdict.unmodeled is True
        assert verdict.unmodeled_fields == names

    @pytest.mark.parametrize("patcher", [_rare_low_hp, _common_low_hp], ids=["floored", "over-the-floor"])
    def test_a_measured_when_is_not_flagged(
        self, monkeypatch: pytest.MonkeyPatch, patcher: Callable[[pytest.MonkeyPatch], None]
    ) -> None:
        patcher(monkeypatch)
        skill = make_skill([make_simple(target="verb.strike.power", op="mul", value=1.1, when=HP_LOW)])

        verdict = check.check_balance(skill, crossing(), n=TRIALS)

        assert verdict.unmodeled is False
        assert verdict.unmodeled_fields == ()

    def test_no_when_is_not_flagged(self) -> None:
        verdict = check.check_balance(make_skill([make_simple()]), crossing(), n=TRIALS)

        assert (verdict.unmodeled, verdict.unmodeled_fields) == (False, ())

    def test_the_flag_rides_in_the_logged_verdict(
        self, monkeypatch: pytest.MonkeyPatch, caplog: pytest.LogCaptureFixture
    ) -> None:
        _rare_low_hp(monkeypatch)
        skill = make_skill([make_simple(target="verb.strike.cooldown_turns", op="set", value=0.0, when=TERRAIN_HEAT)])

        with caplog.at_level(logging.WARNING, logger=CHECK_LOGGER):
            check.check_balance(skill, crossing(), n=TRIALS)

        [record] = [record for record in caplog.records if record.name == CHECK_LOGGER]
        assert record.__dict__["verdict"]["unmodeled"] is True
        assert record.__dict__["verdict"]["unmodeled_fields"] == ("terrain",)

    def test_a_shape_rides_in_the_logged_verdict_beside_a_when_field(
        self, monkeypatch: pytest.MonkeyPatch, caplog: pytest.LogCaptureFixture
    ) -> None:
        """RFC 0012 A7: ``balance_rejected``'s payload is ``asdict(verdict)``, so the sentinel reaches it."""
        _rare_low_hp(monkeypatch)
        skill = make_skill(
            [
                make_simple(target="verb.strike.cooldown_turns", op="set", value=0.0, when=TERRAIN_HEAT),
                make_shape(),
            ]
        )

        with caplog.at_level(logging.WARNING, logger=CHECK_LOGGER):
            check.check_balance(skill, crossing(), n=TRIALS)

        [record] = [record for record in caplog.records if record.name == CHECK_LOGGER]
        assert record.__dict__["verdict"]["unmodeled"] is True
        assert record.__dict__["verdict"]["unmodeled_fields"] == ("rider", "shape", "terrain")

    def test_a_shape_only_skill_always_passes_and_is_flagged(self) -> None:
        """The sim never sees a shape, so the budget's price is the only gate on its power (RFC 0012 A7)."""
        skill = make_skill([make_shape(**SHAPE_AT_CLAMP_MAX)])
        before = skill.model_dump()

        verdict = check.check_balance(skill, crossing(), n=TRIALS)

        assert verdict.code == check.ACCEPTED
        assert verdict.delta == 0.0
        # The default shape is heat, so it carries a rider too (RFC 0014 A1).
        assert (verdict.unmodeled, verdict.unmodeled_fields) == (True, ("rider", "shape"))
        assert skill.model_dump() == before

    def test_a_shape_beside_an_unmeasured_when_names_both(self) -> None:
        skill = make_skill([make_simple(when=TERRAIN_HEAT), make_shape()])
        before = skill.model_dump()

        verdict = check.check_balance(skill, crossing(), n=TRIALS)

        assert (verdict.unmodeled, verdict.unmodeled_fields) == (True, ("rider", "shape", "terrain"))
        assert skill.model_dump() == before

    def test_a_shape_with_no_rider_row_names_the_shape_alone(self) -> None:
        verdict = check.check_balance(make_skill([make_shape(damage_type="dark")]), crossing(), n=TRIALS)

        assert (verdict.unmodeled, verdict.unmodeled_fields) == (True, ("shape",))

    def test_a_skill_with_no_shape_is_unchanged(self) -> None:
        verdict = check.check_balance(make_skill([make_simple(), make_aura()]), crossing(), n=TRIALS)

        assert (verdict.unmodeled, verdict.unmodeled_fields) == (False, ())

    def test_a_shape_only_skill_reaches_the_sim_as_is(self, monkeypatch: pytest.MonkeyPatch) -> None:
        """No ``when`` was cleared, so the sim plays the skill itself, not a copy."""
        spy = _SimulateSpy()
        monkeypatch.setattr(fight, "simulate", spy)
        skill = make_skill([make_simple(), make_shape()])

        check.check_balance(skill, crossing(), n=20)

        assert spy.skills == [None, skill]
        assert spy.skills[1] is skill

    def test_the_flag_depends_on_the_gate_tier(self, monkeypatch: pytest.MonkeyPatch) -> None:
        """Held at tier 2 and never at tier 1 (Adopted Assumption 21)."""
        patch_history(
            monkeypatch,
            {"dodge_strike": {FRESH: 1}, "talker": {FRESH: 1}},
            by_tier={2: {"dodge_strike": {LOW_HP: 1, FRESH: 1}}},
        )
        skill = make_skill([make_simple(target="verb.strike.power", op="mul", value=1.1, when=HP_LOW)])

        deeper = check.check_balance(skill, crossing(difficulty_tier=2), n=TRIALS)
        earned = check.check_balance(skill, crossing(difficulty_tier=1), n=TRIALS)

        assert (deeper.unmodeled, deeper.unmodeled_fields) == (False, ())
        assert (earned.unmodeled, earned.unmodeled_fields) == (True, ("hp_pct",))
        assert check.merge_unmodeled([earned, deeper]) == (True, ("hp_pct",))


class TestMergeUnmodeled:
    def _verdict(self, *, unmodeled: bool, fields: tuple[str, ...], delta: float) -> check.BalanceVerdict:
        return check.BalanceVerdict(
            code=check.ACCEPTED,
            baseline_win_rate=0.5,
            skill_win_rate=0.5 + delta,
            delta=delta,
            band=check.BANDS[DecayClass.NORMAL],
            policy="dodge_strike",
            unmodeled=unmodeled,
            unmodeled_fields=fields,
        )

    def test_it_is_the_union_over_every_verdict(self) -> None:
        first = self._verdict(unmodeled=True, fields=("terrain", "last_verbs"), delta=0.01)
        second = self._verdict(unmodeled=True, fields=("terrain",), delta=0.02)
        bare = self._verdict(unmodeled=False, fields=(), delta=0.0)

        assert check.merge_unmodeled([first, second, bare]) == (True, ("last_verbs", "terrain"))

    def test_the_shape_sentinel_unions_with_when_fields(self) -> None:
        shaped = self._verdict(unmodeled=True, fields=("shape",), delta=0.0)
        typed = self._verdict(unmodeled=True, fields=("terrain",), delta=0.01)
        bare = self._verdict(unmodeled=False, fields=(), delta=0.0)

        assert check.merge_unmodeled([shaped, bare]) == (True, ("shape",))
        assert check.merge_unmodeled([typed, shaped]) == (True, ("shape", "terrain"))

    def test_a_leafless_flag_survives_with_no_names(self) -> None:
        leafless = self._verdict(unmodeled=True, fields=(), delta=0.0)

        assert check.merge_unmodeled([leafless]) == (True, ())

    def test_no_verdicts_is_unflagged(self) -> None:
        assert check.merge_unmodeled([]) == (False, ())

    def test_harsher_verdict_picks_one_and_does_not_union(self) -> None:
        earned = self._verdict(unmodeled=True, fields=("last_verbs",), delta=0.01)
        deeper = self._verdict(unmodeled=True, fields=("terrain",), delta=0.14)

        harsher = service.harsher_verdict(earned, deeper)

        assert harsher in (earned, deeper)
        assert harsher.unmodeled_fields in {("last_verbs",), ("terrain",)}


class _SimulateSpy:
    """Delegates to the real ``fight.simulate`` and records the skill each call was handed."""

    def __init__(self) -> None:
        self.skills: list[Skill | None] = []
        self._real = fight.simulate

    def __call__(self, skill: Skill | None, policy: str, *, tier: int, seed: int, n: int) -> fight.SimResult:
        self.skills.append(skill)
        return self._real(skill, policy, tier=tier, seed=seed, n=n)


class TestTheSimChannel:
    """R-A reaches the sim as a copy of the skill with each unmeasured ``when`` cleared."""

    def test_the_sim_sees_the_unmeasured_when_cleared_and_the_measured_one_kept(
        self, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        _common_low_hp(monkeypatch)
        spy = _SimulateSpy()
        monkeypatch.setattr(fight, "simulate", spy)
        skill = make_skill(
            [
                make_simple(target="verb.strike.power", op="mul", value=1.1, when=HP_LOW),
                make_simple(target="verb.strike.cooldown_turns", op="mul", value=0.9, when=NEVER_HELD),
            ]
        )
        before = skill.model_dump()

        check.check_balance(skill, crossing(), n=20)

        baseline, simulated = spy.skills
        assert baseline is None
        assert simulated is not None
        assert simulated is not skill
        measured, unmeasured = simulated.effects
        assert isinstance(measured, SimpleEffect)
        assert isinstance(unmeasured, SimpleEffect)
        assert measured.when == condition(HP_LOW)
        assert unmeasured.when is None
        assert skill.model_dump() == before

    def test_a_skill_with_nothing_unmeasured_reaches_the_sim_as_is(self, monkeypatch: pytest.MonkeyPatch) -> None:
        _common_low_hp(monkeypatch)
        spy = _SimulateSpy()
        monkeypatch.setattr(fight, "simulate", spy)
        skill = make_skill([make_simple(target="verb.strike.power", op="mul", value=1.1, when=HP_LOW)])

        check.check_balance(skill, crossing(), n=20)

        assert spy.skills[1] is skill

    def test_a_never_held_when_judges_exactly_as_its_unconditional_twin(self, monkeypatch: pytest.MonkeyPatch) -> None:
        _common_low_hp(monkeypatch)
        never = check.check_balance(make_skill([make_simple(**SIXTY, when=NEVER_HELD)]), crossing(), n=TRIALS)
        twin = check.check_balance(make_skill([make_simple(**SIXTY)]), crossing(), n=TRIALS)

        assert never.delta == twin.delta != 0.0
        assert never.skill_win_rate == twin.skill_win_rate
        assert never.code == twin.code

    def test_a_measured_when_still_differs_from_its_twin(self, monkeypatch: pytest.MonkeyPatch) -> None:
        _common_low_hp(monkeypatch)
        gated = check.check_balance(make_skill([make_simple(**SIXTY, when=HP_LOW)]), crossing(), n=TRIALS)
        twin = check.check_balance(make_skill([make_simple(**SIXTY)]), crossing(), n=TRIALS)

        assert gated.skill_win_rate != twin.skill_win_rate


def test_a_measured_last_verbs_verdict_matches_a_hand_built_gated_fight() -> None:
    """A fixed-seed regression on the real history: ``dodge, strike, strike`` is held by ``dodge_strike``."""
    effects = [make_simple(target="verb.strike.power", op="mul", value=1.15, when=DSS_WHEN)]
    skill = make_skill(effects)
    moment = crossing(difficulty_tier=1)
    assert check.is_measured(condition(DSS_WHEN), 1) is True

    arenas = stats.conditional_arenas(skill.effects, 1)
    assert arenas is not None
    tally, _ = fight._tally(
        arenas.base, policies.dodge_strike, seed=check.CHECK_SEED, n=TRIALS, per_round=arenas.arena_for_round
    )
    baseline = fight.simulate(None, "dodge_strike", tier=1, seed=check.CHECK_SEED, n=TRIALS)
    skill_win_rate = (tally[fight.FightOutcome.WIN] + tally[fight.FightOutcome.YIELD]) / TRIALS

    verdict = check.check_balance(skill, moment, n=TRIALS)

    assert verdict.skill_win_rate == skill_win_rate
    assert verdict.baseline_win_rate == baseline.win_rate
    assert verdict.delta == pytest.approx(skill_win_rate - baseline.win_rate)
    assert verdict.code == check.classify(verdict.delta, skill.decay_class)
    assert (verdict.unmodeled, verdict.unmodeled_fields) == (False, ())


def test_a_gated_typed_skill_is_never_fought_against_a_resist_table(monkeypatch: pytest.MonkeyPatch) -> None:
    """R5 on the per-round path (RFC 0012 A3 with D-NET): every round's arena resists nothing."""
    _common_low_hp(monkeypatch)
    resists: list[Mapping[DamageType, float] | None] = []
    real = stats.arena_for

    def spy(
        effects: Sequence[Effect] | None,
        tier: int,
        attributes: Mapping[str, float] | None = None,
        enemy_resist: Mapping[DamageType, float] | None = None,
    ) -> stats.Arena:
        resists.append(enemy_resist)
        return real(effects, tier, attributes, enemy_resist)

    monkeypatch.setattr(stats, "arena_for", spy)
    typed, untyped = typed_and_untyped("heat", target="verb.strike.power", op="mul", value=1.1, when=HP_LOW)

    check.check_balance(make_skill([typed]), crossing(), n=20)

    assert len(resists) > 2
    assert all(resist is None for resist in resists)
    typed_verdict = check.check_balance(make_skill([typed]), crossing(), n=TRIALS)
    untyped_verdict = check.check_balance(make_skill([untyped]), crossing(), n=TRIALS)
    # The ``when`` is measured here, so only the rider names the typed verdict (RFC 0014 A1).
    assert dataclasses.replace(typed_verdict, unmodeled=False, unmodeled_fields=()) == untyped_verdict
    assert (typed_verdict.unmodeled, typed_verdict.unmodeled_fields) == (True, (modeled.RIDER_UNMODELED,))
    assert (untyped_verdict.unmodeled, untyped_verdict.unmodeled_fields) == (False, ())


# RFC 0015 A1: the two pools under the verdict.

BODY_MAX_ADD_40 = make_simple(target="resource.body.max", op="add", value=40.0)


def test_a_body_max_only_skill_has_a_nonzero_verdict() -> None:
    """The body pool is a live sim stat now: a body.max-only skill moves the win rate."""
    verdict = check.check_balance(make_skill([BODY_MAX_ADD_40]), crossing(), n=TRIALS)

    assert verdict.delta > 0.0


@pytest.mark.parametrize("tier", [1, 2])
def test_a_body_max_effect_at_its_add_clamp_maximum_resolves_into_the_band(tier: int) -> None:
    """At the gate tiers' budgets, ``budget.PATH_WEIGHT_OVERRIDES``'s 3.0 resolves +40 to +15 and +20.

    Measured at n 1000: delta 0.071 at tier 1 and 0.102 at tier 2, both accepted.
    At weight 1.0 the same effect resolved unscaled and was dominant (0.206, 0.202).
    """
    resolution = budget.resolve_budget([BODY_MAX_ADD_40], budget.compute_budget(tier, 0), tier=tier)

    verdict = check.check_balance(make_skill(resolution.effects), crossing(difficulty_tier=tier))

    assert verdict.code == check.ACCEPTED
    assert verdict.delta > 0.0


def test_the_check_never_hands_the_sim_a_skill_pour(monkeypatch: pytest.MonkeyPatch) -> None:
    """``skill.costs.mana`` is not read (RFC 0015 A1): every arena the check fights pours nothing."""
    arenas: list[stats.Arena] = []
    real = fight.simulate_arena

    def spy(
        arena: stats.Arena,
        policy: str,
        *,
        seed: int,
        n: int = fight.DEFAULT_TRIALS,
        per_round: fight.PerRound | None = None,
    ) -> fight.SimResult:
        arenas.append(arena)
        return real(arena, policy, seed=seed, n=n, per_round=per_round)

    monkeypatch.setattr(fight, "simulate_arena", spy)
    skill = make_skill([make_simple()], costs={"mana": 12.0})
    assert skill.costs.mana == 12.0

    check.check_balance(skill, crossing(), n=TRIALS)

    assert len(arenas) == 2
    assert all(arena.skill_mana_cost == 0.0 for arena in arenas)


@pytest.mark.parametrize(
    "effect",
    [
        make_chain(),
        make_convert(),
        make_aura(),
        make_simple(target="resource.hp.regen", op="add", value=2.0),
        make_simple(target="resource.will.regen", op="add", value=2.0),
    ],
    ids=["chain", "convert", "aura", "hp_regen", "will_regen"],
)
def test_chain_convert_aura_regen_skills_are_inert_and_unflagged(effect: Effect) -> None:
    """Proposal D-LIVEFORMS (RFC 0015, not yet in ARCHITECTURE.md): the game applies these, the sim passes them."""
    verdict = check.check_balance(make_skill([effect]), crossing(), n=TRIALS)

    assert verdict.delta == 0.0
    assert verdict.unmodeled_fields == ()
