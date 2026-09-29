"""The five documents both processes exchange, and the validators that judge them.

``contract/schema/`` at the repo root is the source of truth; these models are
hand-written to mirror it and a test asserts the two never disagree.
"""

from isekai_oracle.contract.backlash import (
    AimDriftBacklash,
    Backlash,
    PanelShuffleBacklash,
    VerbSubstituteBacklash,
)
from isekai_oracle.contract.common import (
    TARGET_PATHS,
    ActorKind,
    BacklashOp,
    Condition,
    ConditionOp,
    DecayClass,
    EffectForm,
    EffectOp,
    MotifKind,
    Outcome,
    RoomKind,
    RumorAbout,
    TargetKind,
    Verb,
)
from isekai_oracle.contract.effect import AuraEffect, ChainEffect, ConvertEffect, Effect, SimpleEffect
from isekai_oracle.contract.event import (
    EVENT_ACTOR_FIELD,
    EVENT_ACTOR_TURN_FIELD,
    EVENT_CTX_FIELD,
    EVENT_ID_FIELD,
    EVENT_OBSERVERS_FIELD,
    EVENT_OUTCOME_FIELD,
    EVENT_SKILLS_FIRED_FIELD,
    EVENT_TARGET_FIELD,
    EVENT_TICKS_FIELD,
    EVENT_VERB_FIELD,
    Event,
    EventCtx,
)
from isekai_oracle.contract.floor import Boss, Floor, Persona, Room, Rumor, Spawn
from isekai_oracle.contract.motif import ContextMotif, FrequencyMotif, Motif, SequenceMotif, SocialMotif
from isekai_oracle.contract.skill import Costs, Provenance, Skill

__all__ = [
    "EVENT_ACTOR_FIELD",
    "EVENT_ACTOR_TURN_FIELD",
    "EVENT_CTX_FIELD",
    "EVENT_ID_FIELD",
    "EVENT_OBSERVERS_FIELD",
    "EVENT_OUTCOME_FIELD",
    "EVENT_SKILLS_FIRED_FIELD",
    "EVENT_TARGET_FIELD",
    "EVENT_TICKS_FIELD",
    "EVENT_VERB_FIELD",
    "TARGET_PATHS",
    "ActorKind",
    "AimDriftBacklash",
    "AuraEffect",
    "Backlash",
    "BacklashOp",
    "Boss",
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
    "Floor",
    "FrequencyMotif",
    "Motif",
    "MotifKind",
    "Outcome",
    "PanelShuffleBacklash",
    "Persona",
    "Provenance",
    "Room",
    "RoomKind",
    "Rumor",
    "RumorAbout",
    "SequenceMotif",
    "SimpleEffect",
    "Skill",
    "SocialMotif",
    "Spawn",
    "TargetKind",
    "Verb",
    "VerbSubstituteBacklash",
]
