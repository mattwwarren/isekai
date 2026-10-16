"""The balance Monte Carlo: play a candidate skill and see whether it breaks the fight (D-SIM).

Sits after ``skills/`` -- a document is already schema-clean, clamp-clean and
inside its power budget by the time anything here asks whether it is *fun*.
That is pipeline order, not import order: ``skills.budget`` imports
``balance.check`` to price a condition by its hold fraction (RFC 0012 proposal
D-NET, not yet in ARCHITECTURE.md), and nothing here imports ``skills``, which
``test_modeled`` holds in a fresh interpreter.
"""

from isekai_oracle.balance.check import (
    ACCEPTED,
    BANDS,
    DOMINANT,
    HARMFUL,
    HOLD_POLICIES,
    BalanceVerdict,
    check_balance,
    classify,
    hold_fraction,
    is_measured,
    merge_unmodeled,
    motif_family,
    policy_for,
)
from isekai_oracle.balance.fight import (
    FightOutcome,
    RoundState,
    SimResult,
    play,
    resolve_round,
    round_history,
    simulate,
)
from isekai_oracle.balance.modeled import MODELED_CONDITION_FIELDS, RoundContext, unmodeled_fields
from isekai_oracle.balance.policies import POLICIES, FightObservation, PolicyFn
from isekai_oracle.balance.stats import (
    Arena,
    ConditionalArenas,
    apply_effects,
    arena_for,
    conditional_arenas,
    enemy_power,
    telegraph_ms,
)

__all__ = [
    "ACCEPTED",
    "BANDS",
    "DOMINANT",
    "HARMFUL",
    "HOLD_POLICIES",
    "MODELED_CONDITION_FIELDS",
    "POLICIES",
    "Arena",
    "BalanceVerdict",
    "ConditionalArenas",
    "FightObservation",
    "FightOutcome",
    "PolicyFn",
    "RoundContext",
    "RoundState",
    "SimResult",
    "apply_effects",
    "arena_for",
    "check_balance",
    "classify",
    "conditional_arenas",
    "enemy_power",
    "hold_fraction",
    "is_measured",
    "merge_unmodeled",
    "motif_family",
    "play",
    "policy_for",
    "resolve_round",
    "round_history",
    "simulate",
    "telegraph_ms",
    "unmodeled_fields",
]
