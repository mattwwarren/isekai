"""Judge a candidate skill by how far it moves the win rate (D-SIM, D-BUDGET).

Runs the same bot, the same tier and the same seed twice -- once on the bare stat
block and once with the candidate's effects applied -- so the two runs share
their random draws and the difference between them is the skill, not the noise.

The band is per decay class rather than global: fast decay is the narrowest
band, normal the middle, and slow -- the closest to permanent -- the widest.
See ``BANDS`` for the ticket's literal thresholds, and
``docs/evaluations/2026-11-17-balance-bands.md`` for why the slow ceiling is 0.25.

Conditions (D-NET in ARCHITECTURE.md). A modeled
``when`` (``modeled.is_modeled``) is priced and gated by its *hold fraction*:
the share of baseline rounds in which it holds, measured before any skill is
simulated, from skill-less fights (``fight.round_history``) at ``CHECK_SEED``
and ``fight.DEFAULT_TRIALS``, as pooled integer counts per policy, maximum
over ``HOLD_POLICIES``. Baseline-only and policy-free on purpose: a fraction
measured with the skill applied would move with the skill's own values, and
the budget's bisection would chase it.

``is_measured`` is the one predicate for "the sim can price and gate this":
modeled, and held in at least one baseline round. Everything else is
*unmeasured* -- an unmodeled field, a modeled condition no shipped bot ever
satisfies at the tier, an empty ``any`` -- and is priced at full, banks no
credit as a drawback, is applied always in the check's sim run, and flags the
verdict ``unmodeled``. ``skills.budget`` asks it at the validator's
``difficulty_tier`` (and treats a missing tier as unmeasured); ``check_balance``
asks it at the crossing's tier, which ``invention.service`` and
``invention.evaluation`` set to each tier ``balance_tiers`` names, so the flag
describes the gate tier and a consumer that wants "any tier" merges both
verdicts with ``merge_unmodeled``.

``check_stack`` (RFC 0016 A1, proposal D-STACK, not yet in ARCHITECTURE.md) is
the sibling that records and never gates: the candidate and the held skills it
would share an armed hand with, their effects concatenated in order and fought
as one skill at the crossing's tier, so the verdict is the stack's, not the
candidate's marginal one. Which held skills make the hand is not decided here:
ranking needs ``skills.budget`` and nothing in ``balance`` imports ``skills``
(``invention.stack.select_stack``).
"""

from __future__ import annotations

import logging
from collections import Counter
from collections.abc import Iterable, Sequence
from dataclasses import asdict, dataclass
from functools import cache, lru_cache
from typing import Literal

from pydantic import TypeAdapter

from isekai_oracle.balance import fight, modeled
from isekai_oracle.balance.policies import DODGE_STRIKE, TALKER
from isekai_oracle.contract.common import WHEN_CONDITION_FIELDS, Condition, DecayClass, Verb
from isekai_oracle.contract.effect import AuraEffect, Effect, SimpleEffect
from isekai_oracle.contract.motif import ContextMotif, FrequencyMotif
from isekai_oracle.contract.skill import Skill
from isekai_oracle.motifs.compiler import AnyMotif
from isekai_oracle.motifs.loader import load_shipped_motifs
from isekai_oracle.motifs.tracker import MAX_DIFFICULTY_TIER, MotifCrossing

LOGGER = logging.getLogger(__name__)

ACCEPTED = "balance_accepted"
DOMINANT = "balance_dominant"
HARMFUL = "balance_harmful"

# The harmful floor is shared by every class and unchanged. The slow ceiling sits in an empty
# gap of the measured lift distribution (docs/evaluations/2026-11-17-balance-bands.md).
BANDS: dict[DecayClass, tuple[float, float]] = {
    DecayClass.FAST: (-0.02, 0.10),
    DecayClass.NORMAL: (-0.02, 0.15),
    DecayClass.SLOW: (-0.02, 0.25),
}

CHECK_SEED = 20260906
"""Fixed, so the same skill and crossing always produce the same verdict (D-SIM)."""

MotifFamily = Literal["dodge", "social", "other"]

SOCIAL_VERBS = frozenset({Verb.PERSUADE, Verb.INTIMIDATE, Verb.DECEIVE, Verb.SOOTHE})
"""DECEIVE and SOOTHE route here, but neither ``stats.PLAYER_STATS`` nor
``policies.talker`` represents or invokes them -- a skill targeting a
``verb.deceive.*``/``verb.soothe.*`` path is inert in this sim. Undocumented
until now; mirrors the ChainEffect/ConvertEffect/AuraEffect no-op documented
in ``stats.py``."""

FAMILY_POLICIES: dict[MotifFamily, str] = {
    "dodge": DODGE_STRIKE,
    "social": TALKER,
    # A motif about footwork or stealth still has to survive something swinging at it.
    "other": DODGE_STRIKE,
}

HOLD_POLICIES: tuple[str, ...] = tuple(sorted(set(FAMILY_POLICIES.values())))
"""The bots a hold fraction is measured over: exactly those ``policy_for`` can name.

``policies.RECKLESS`` is deliberately outside it: no motif family maps to it
and it exists as the calibration floor. A consequence: ``last_verbs`` of three
strikes is held by neither of these (``dodge_strike`` dodges every third
round, ``talker`` never strikes), so it is unmeasured although ``reckless``
would hold it every round.
"""

HOLD_FRACTION_CACHE_MAXSIZE = 512
"""Bounded because the key is model-authored: continuous thresholds make the key space unbounded."""

_CONDITION_ADAPTER: TypeAdapter[Condition] = TypeAdapter(Condition)


@dataclass(frozen=True)
class BalanceVerdict:
    """Whether a skill may be granted, and the two win rates that decided it.

    ``unmodeled`` is set when some ``when`` was unmeasured at this verdict's
    tier, or the skill carries a shape or an effect that carries a rider
    (D-NET in ARCHITECTURE.md); ``unmodeled_fields`` names the fields it read
    and, for a shape, the sentinel ``"shape"`` (``modeled.SHAPE_UNMODELED``)
    and, for a rider, ``"rider"`` (``modeled.RIDER_UNMODELED``, RFC 0014 A1),
    code constants, never model-authored, sorted. Two fields, because an empty
    ``any`` is unmeasured with no field to name.
    """

    code: str
    baseline_win_rate: float
    skill_win_rate: float
    delta: float
    band: tuple[float, float]
    policy: str
    unmodeled: bool = False
    unmodeled_fields: tuple[str, ...] = ()

    @property
    def accepted(self) -> bool:
        return self.code == ACCEPTED


@dataclass(frozen=True)
class StackVerdict:
    """A stack's verdict and how many skills it fought, the candidate included (RFC 0016 A1).

    ``verdict.delta`` is the stack's win rate less the bare baseline's, not the
    candidate's marginal contribution over the held skills alone. ``verdict.unmodeled``
    and ``unmodeled_fields`` are the union over every member.
    """

    verdict: BalanceVerdict
    size: int


def classify(delta: float, decay_class: DecayClass) -> str:
    low, high = BANDS[decay_class]
    if delta > high:
        return DOMINANT
    if delta < low:
        return HARMFUL
    return ACCEPTED


def motif_family(motif_id: str) -> MotifFamily:
    """Which bot exercises this motif. An unknown id is played straight (``other``)."""
    verbs = _shipped_verbs().get(motif_id, frozenset())
    if verbs & SOCIAL_VERBS:
        return "social"
    if Verb.DODGE in verbs:
        return "dodge"
    return "other"


def policy_for(motif_id: str) -> str:
    return FAMILY_POLICIES[motif_family(motif_id)]


def hold_fraction(condition: Condition, tier: int) -> float:
    """The largest share of baseline rounds, over ``HOLD_POLICIES``, in which ``condition`` holds.

    ``tier`` is clamped to ``[0, MAX_DIFFICULTY_TIER]`` before the cache, so
    an out-of-range tier neither misses nor grows it. The key is the
    condition's canonical dump, never an effect's identity. Lazy: a policy's
    history is computed on the first miss at its tier and kept for the process
    lifetime (``clear_hold_fraction_caches`` drops both caches). There is no
    lock: concurrent cold misses recompute the same value, costing only
    duplicate CPU.
    """
    clamped = min(max(tier, 0), MAX_DIFFICULTY_TIER)
    return _hold_fraction_of(condition.model_dump_json(by_alias=True), clamped)


def is_measured(condition: Condition, tier: int) -> bool:
    """True when the sim can price and gate ``condition``: every leaf modeled, and held in some baseline round.

    The one predicate; ``skills.budget`` and ``check_balance`` are its only
    callers. A condition with an unmodeled leaf never computes a history.
    """
    return modeled.is_modeled(condition) and hold_fraction(condition, tier) > 0.0


def unmeasured_field_names(condition: Condition) -> tuple[str, ...]:
    """The names an unmeasured condition is flagged with, sorted.

    Its leaves outside the modeled set when it has any; otherwise every leaf it
    reads (a never-held ``last_verbs`` reports ``("last_verbs",)``); an empty
    ``any`` reports nothing. Filtered to ``WHEN_CONDITION_FIELDS``, so only a
    closed-enum name can reach a log line; the only other name a verdict can
    carry are ``_measure``'s code-constant shape and rider sentinels (``modeled.UNMODELED_NAMES``).
    """
    outside = modeled.unmodeled_leaf_fields(condition)
    names = outside or modeled.condition_fields(condition)
    return tuple(sorted(names & WHEN_CONDITION_FIELDS))


def merge_unmodeled(verdicts: Iterable[BalanceVerdict]) -> tuple[bool, tuple[str, ...]]:
    """The flag over several tiers' verdicts: any flagged, and the sorted union of their names.

    The single derivation the gate event (``invention.service``) and the judged
    row (``invention.evaluation``) both read, so the two cannot disagree.
    ``service.harsher_verdict`` returns one verdict and never unions.
    """
    flagged = False
    names: set[str] = set()
    for verdict in verdicts:
        flagged = flagged or verdict.unmodeled
        names.update(verdict.unmodeled_fields)
    return flagged, tuple(sorted(names))


def clear_hold_fraction_caches() -> None:
    """Drop every cached baseline history, hold fraction and stack baseline (the test suite's reset between tests)."""
    _history.cache_clear()
    _hold_fraction_of.cache_clear()
    _baseline.cache_clear()


def check_balance(skill: Skill, crossing: MotifCrossing, *, n: int = fight.DEFAULT_TRIALS) -> BalanceVerdict:
    """Simulate ``skill`` against the baseline at the crossing's tier.

    Each unmeasured ``when`` (``is_measured`` at this tier) is cleared in the
    copy the sim plays, so the sim applies that effect always; the verdict is
    flagged ``unmodeled`` and names the fields. A shape (RFC 0012 A7) is
    flagged and named ``"shape"`` too, and moves nothing in the fight: a
    shape-only skill always passes, so the budget's price is the only gate on
    a shape's power. An effect that carries a rider (RFC 0014 A1) is flagged
    and named ``"rider"``: the sim never models the rider, so the fight is
    its untyped twin's and the budget's ``RIDER_SURCHARGE`` prices it. The
    input skill is never mutated, and the baseline run is untouched.

    ``skill.costs.mana`` is deliberately not read (RFC 0015 A1): the sim has no
    fire model, so the arena's ``skill_mana_cost`` stays 0.0 and the verdict
    judges the effects alone.
    """
    tier = crossing.difficulty_tier
    policy = policy_for(crossing.motif_id)
    sim_skill, unmodeled, unmodeled_fields = _measure(skill, tier)
    baseline = fight.simulate(None, policy, tier=tier, seed=CHECK_SEED, n=n)
    with_skill = fight.simulate(sim_skill, policy, tier=tier, seed=CHECK_SEED, n=n)

    verdict = _build_verdict(
        baseline,
        with_skill,
        skill.decay_class,
        policy,
        (unmodeled, unmodeled_fields),
    )

    if not verdict.accepted:
        _rejected(verdict, crossing)
    return verdict


def check_stack(
    candidate: Skill, held: Sequence[Skill], crossing: MotifCrossing, *, n: int = fight.DEFAULT_TRIALS
) -> StackVerdict:
    """Simulate ``candidate`` fought together with ``held`` against the baseline at the crossing's tier (RFC 0016 A1).

    Every member goes through ``_measure`` at the crossing's tier, so an unmeasured ``when`` is cleared
    and a shape or rider named exactly as ``check_balance`` does; the sim then plays one skill whose
    effects are the members' concatenated, ``held`` in the order given and the candidate last
    (``stats.apply_effects`` resolves in submission order). The verdict is classified with the
    candidate's decay class and carries the sorted union of the members' unmodeled names. It records
    and never gates: no ``_rejected`` call, so a dominant stack logs no ``balance_rejected``. No
    input is mutated, and the bare baseline is shared across candidates (``_baseline``).
    """
    tier = crossing.difficulty_tier
    policy = policy_for(crossing.motif_id)
    members = [*held, candidate]
    effects: list[Effect] = []
    unmodeled = False
    names: set[str] = set()
    for member in members:
        sim_member, member_unmodeled, member_names = _measure(member, tier)
        effects.extend(sim_member.effects)
        unmodeled = unmodeled or member_unmodeled
        names.update(member_names)
    baseline = _baseline(policy, tier, n)
    with_stack = fight.simulate(
        candidate.model_copy(update={"effects": effects}), policy, tier=tier, seed=CHECK_SEED, n=n
    )

    verdict = _build_verdict(
        baseline,
        with_stack,
        candidate.decay_class,
        policy,
        (unmodeled, tuple(sorted(names))),
    )
    return StackVerdict(verdict=verdict, size=len(members))


def _build_verdict(
    baseline: fight.SimResult,
    simulated: fight.SimResult,
    decay_class: DecayClass,
    policy: str,
    unmodeled_metadata: tuple[bool, tuple[str, ...]],
) -> BalanceVerdict:
    unmodeled, unmodeled_fields = unmodeled_metadata
    delta = simulated.win_rate - baseline.win_rate
    return BalanceVerdict(
        code=classify(delta, decay_class),
        baseline_win_rate=baseline.win_rate,
        skill_win_rate=simulated.win_rate,
        delta=delta,
        band=BANDS[decay_class],
        policy=policy,
        unmodeled=unmodeled,
        unmodeled_fields=unmodeled_fields,
    )


def _measure(skill: Skill, tier: int) -> tuple[Skill, bool, tuple[str, ...]]:
    """The skill the sim plays, whether anything was unmodeled, and the names it read.

    The names start from the form sentinels (``modeled.unmodeled_form_names``:
    ``"shape"`` for a skill carrying a shape, RFC 0012 A7, and ``"rider"`` for
    one with an effect that carries a rider, RFC 0014 A1), then add each
    unmeasured ``when``'s fields. The skill is copied only when a ``when`` was
    cleared; a shape or a typed effect is handed to the sim as is.
    ``model_copy(update=...)`` does not validate, the convention
    ``budget.scale_toward_neutral`` follows; clearing a ``when`` cannot make a
    valid effect invalid.
    """
    effects: list[Effect] = []
    unmeasured_when = False
    names: set[str] = set(modeled.unmodeled_form_names(skill.effects))
    for effect in skill.effects:
        if (
            isinstance(effect, SimpleEffect | AuraEffect)
            and effect.when is not None
            and not is_measured(effect.when, tier)
        ):
            unmeasured_when = True
            names.update(unmeasured_field_names(effect.when))
            effects.append(effect.model_copy(update={"when": None}))
        else:
            effects.append(effect)
    unmodeled = unmeasured_when or bool(names)
    sim_skill = skill.model_copy(update={"effects": effects}) if unmeasured_when else skill
    return sim_skill, unmodeled, tuple(sorted(names))


@cache
def _baseline(policy: str, tier: int, n: int) -> fight.SimResult:
    """The bare-stat-block run every stack at one ``(policy, tier, n)`` shares; ``SimResult`` is frozen."""
    return fight.simulate(None, policy, tier=tier, seed=CHECK_SEED, n=n)


@cache
def _history(policy: str, tier: int) -> Counter[modeled.RoundContext]:
    """One policy's baseline round contexts at one tier; the key space is the closed ``(policy, tier)`` product."""
    return fight.round_history(policy, tier=tier, seed=CHECK_SEED, n=fight.DEFAULT_TRIALS)


@lru_cache(maxsize=HOLD_FRACTION_CACHE_MAXSIZE)
def _hold_fraction_of(canonical: str, tier: int) -> float:
    """``hold_fraction`` keyed on the canonical dump, re-parsed on a miss: a pydantic model is unhashable."""
    condition = _CONDITION_ADAPTER.validate_json(canonical)
    return max(_fraction_held(condition, _history(policy, tier)) for policy in HOLD_POLICIES)


def _fraction_held(condition: Condition, history: Counter[modeled.RoundContext]) -> float:
    """Held rounds over all rounds, one division of pooled integer counts; each distinct context evaluated once."""
    total = sum(history.values())
    if total == 0:
        return 0.0
    held = sum(count for context, count in history.items() if modeled.evaluate_round(condition, context))
    return held / total


def _rejected(verdict: BalanceVerdict, crossing: MotifCrossing) -> None:
    """The single rejection log site, so one refused skill is one warning."""
    LOGGER.warning(
        "balance_rejected",
        extra={
            "motif_id": crossing.motif_id,
            "difficulty_tier": crossing.difficulty_tier,
            "verdict": asdict(verdict),
        },
    )


@cache
def _shipped_verbs() -> dict[str, frozenset[Verb]]:
    return {compiled.motif.id: _verbs_of(compiled.motif) for compiled in load_shipped_motifs()}


def _verbs_of(motif: AnyMotif) -> frozenset[Verb]:
    """Verb location is not uniform across the four pattern shapes -- dispatch, never guess."""
    if isinstance(motif, ContextMotif | FrequencyMotif):
        return frozenset({motif.pattern.verb})
    return frozenset(step.verb for step in motif.pattern.steps)
