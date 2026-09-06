"""Judge a candidate skill by how far it moves the win rate (D-SIM, D-BUDGET).

Runs the same bot, the same tier and the same seed twice -- once on the bare stat
block and once with the candidate's effects applied -- so the two runs share
their random draws and the difference between them is the skill, not the noise.

The band is per decay class rather than global: fast decay is the narrowest
band, normal the middle, and slow -- the closest to permanent -- the widest.
See ``BANDS`` for the ticket's literal thresholds.
"""

from __future__ import annotations

import logging
from dataclasses import asdict, dataclass
from functools import cache
from typing import Literal

from isekai_oracle.balance import fight
from isekai_oracle.balance.policies import DODGE_STRIKE, TALKER
from isekai_oracle.contract.common import DecayClass, Verb
from isekai_oracle.contract.motif import ContextMotif, FrequencyMotif
from isekai_oracle.contract.skill import Skill
from isekai_oracle.motifs.compiler import AnyMotif
from isekai_oracle.motifs.loader import load_shipped_motifs
from isekai_oracle.motifs.tracker import MotifCrossing

LOGGER = logging.getLogger(__name__)

ACCEPTED = "balance_accepted"
DOMINANT = "balance_dominant"
HARMFUL = "balance_harmful"

BANDS: dict[DecayClass, tuple[float, float]] = {
    DecayClass.FAST: (-0.02, 0.10),
    DecayClass.NORMAL: (-0.02, 0.15),
    DecayClass.SLOW: (-0.02, 0.20),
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


@dataclass(frozen=True)
class BalanceVerdict:
    """Whether a skill may be granted, and the two win rates that decided it."""

    code: str
    baseline_win_rate: float
    skill_win_rate: float
    delta: float
    band: tuple[float, float]
    policy: str

    @property
    def accepted(self) -> bool:
        return self.code == ACCEPTED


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


def check_balance(skill: Skill, crossing: MotifCrossing, *, n: int = fight.DEFAULT_TRIALS) -> BalanceVerdict:
    policy = policy_for(crossing.motif_id)
    baseline = fight.simulate(None, policy, tier=crossing.difficulty_tier, seed=CHECK_SEED, n=n)
    with_skill = fight.simulate(skill, policy, tier=crossing.difficulty_tier, seed=CHECK_SEED, n=n)

    delta = with_skill.win_rate - baseline.win_rate
    verdict = BalanceVerdict(
        code=classify(delta, skill.decay_class),
        baseline_win_rate=baseline.win_rate,
        skill_win_rate=with_skill.win_rate,
        delta=delta,
        band=BANDS[skill.decay_class],
        policy=policy,
    )

    if not verdict.accepted:
        _rejected(verdict, crossing)
    return verdict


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
