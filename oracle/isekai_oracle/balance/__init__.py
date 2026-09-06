"""The balance Monte Carlo: play a candidate skill and see whether it breaks the fight (D-SIM).

Sits after ``skills/`` -- a document is already schema-clean, clamp-clean and
inside its power budget by the time anything here asks whether it is *fun*.
"""

from isekai_oracle.balance.check import (
    ACCEPTED,
    BANDS,
    DOMINANT,
    HARMFUL,
    BalanceVerdict,
    check_balance,
    classify,
    motif_family,
    policy_for,
)
from isekai_oracle.balance.fight import FightOutcome, RoundState, SimResult, play, resolve_round, simulate
from isekai_oracle.balance.policies import POLICIES, FightObservation, PolicyFn
from isekai_oracle.balance.stats import Arena, apply_effects, arena_for, enemy_power, telegraph_ms

__all__ = [
    "ACCEPTED",
    "BANDS",
    "DOMINANT",
    "HARMFUL",
    "POLICIES",
    "Arena",
    "BalanceVerdict",
    "FightObservation",
    "FightOutcome",
    "PolicyFn",
    "RoundState",
    "SimResult",
    "apply_effects",
    "arena_for",
    "check_balance",
    "classify",
    "enemy_power",
    "motif_family",
    "play",
    "policy_for",
    "resolve_round",
    "simulate",
    "telegraph_ms",
]
