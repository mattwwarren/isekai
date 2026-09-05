"""The four documents both processes exchange, and the validators that judge them.

``contract/schema/`` at the repo root is the source of truth; these models are
hand-written to mirror it and a test asserts the two never disagree.
"""

from isekai_oracle.contract.common import (
    TARGET_PATHS,
    Condition,
    ConditionOp,
    DecayClass,
    EffectForm,
    EffectOp,
    MotifKind,
    Outcome,
    TargetKind,
    Verb,
)
from isekai_oracle.contract.effect import AuraEffect, ChainEffect, ConvertEffect, Effect, SimpleEffect
from isekai_oracle.contract.event import Event, EventCtx
from isekai_oracle.contract.motif import ContextMotif, FrequencyMotif, Motif, SequenceMotif, SocialMotif
from isekai_oracle.contract.skill import Costs, Provenance, Skill

__all__ = [
    "TARGET_PATHS",
    "AuraEffect",
    "ChainEffect",
    "Condition",
    "ConditionOp",
    "ContextMotif",
    "ConvertEffect",
    "Costs",
    "DecayClass",
    "Effect",
    "EffectForm",
    "EffectOp",
    "Event",
    "EventCtx",
    "FrequencyMotif",
    "Motif",
    "MotifKind",
    "Outcome",
    "Provenance",
    "SequenceMotif",
    "SimpleEffect",
    "Skill",
    "SocialMotif",
    "TargetKind",
    "Verb",
]
