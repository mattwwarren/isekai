"""Vocabularies and the predicate tree shared by every contract document.

Hand-written to mirror ``contract/schema/common.json``; a unit test asserts the
two enumerations still match, so drift is a test failure rather than a mystery.
"""

from __future__ import annotations

import enum
from typing import Annotated, Any, Literal

from pydantic import BaseModel, ConfigDict, Field


class Verb(enum.StrEnum):
    """The thirteen verbs (D-VERBS). The model invents skills, never verbs."""

    DODGE = "dodge"
    STRIKE = "strike"
    BLOCK = "block"
    PARRY = "parry"
    SPRINT = "sprint"
    JUMP = "jump"
    CROUCH = "crouch"
    SNEAK = "sneak"
    OBSERVE = "observe"
    PERSUADE = "persuade"
    INTIMIDATE = "intimidate"
    DECEIVE = "deceive"
    SOOTHE = "soothe"


class Outcome(enum.StrEnum):
    SUCCESS = "success"
    FAIL = "fail"
    PARTIAL = "partial"


class TargetKind(enum.StrEnum):
    HOSTILE = "hostile"
    NEUTRAL = "neutral"
    FRIENDLY = "friendly"
    NONE = "none"


class DecayClass(enum.StrEnum):
    FAST = "fast"
    NORMAL = "normal"
    SLOW = "slow"


class EffectOp(enum.StrEnum):
    ADD = "add"
    MUL = "mul"
    SET = "set"


class EffectForm(enum.StrEnum):
    CHAIN = "chain"
    CONVERT = "convert"
    AURA = "aura"


class MotifKind(enum.StrEnum):
    SEQUENCE = "sequence"
    CONTEXT = "context"
    FREQUENCY = "frequency"
    SOCIAL = "social"


class RoomKind(enum.StrEnum):
    ENTRY = "entry"
    CHAMBER = "chamber"
    CHECKPOINT = "checkpoint"
    BOSS = "boss"


class ActorKind(enum.StrEnum):
    HOSTILE = "hostile"
    NEUTRAL = "neutral"
    FRIENDLY = "friendly"


class SocialBreakState(enum.StrEnum):
    """What a social verb turned a body's will into (D-SOCIAL). Not a death: a break is a decision."""

    YIELD = "yield"
    FLEE = "flee"
    EXTRACT = "extract"
    BETRAY = "betray"
    FOLLOW = "follow"


class RumorAbout(enum.StrEnum):
    FLOOR = "floor"
    PERSONA = "persona"
    PLAYER = "player"


class ConditionOp(enum.StrEnum):
    LT = "lt"
    LE = "le"
    GT = "gt"
    GE = "ge"
    EQ = "eq"
    NE = "ne"
    IN = "in"


VERB_PARAMS = ("cost", "window_ms", "range", "cooldown_ms", "power")
RESOURCES = ("stamina", "hp", "will")
RESOURCE_STATS = ("max", "regen")
ATTRIBUTES = ("dex", "str", "wis", "cha")

TARGET_PATHS: frozenset[str] = frozenset(
    [f"verb.{verb}.{param}" for verb in Verb for param in VERB_PARAMS]
    + [f"resource.{resource}.{stat}" for resource in RESOURCES for stat in RESOURCE_STATS]
    + [f"attr.{attribute}" for attribute in ATTRIBUTES]
)

PCT_MAX = 100

NonEmptyStr = Annotated[str, Field(min_length=1)]
Percent = Annotated[float, Field(ge=0, le=PCT_MAX)]
Duration = Literal["instant", "while"] | Annotated[int, Field(ge=0)]


class ContractModel(BaseModel):
    """Contract documents are wire objects, not rows: unknown keys are a rejection."""

    model_config = ConfigDict(extra="forbid")


class AllCondition(ContractModel):
    all: list[Condition]


class AnyCondition(ContractModel):
    any: list[Condition]


class NotCondition(ContractModel):
    not_: Condition = Field(alias="not")


class LeafCondition(ContractModel):
    field: str = Field(min_length=1)
    op: ConditionOp
    # Ellipsis, not a bare annotation: `Any` with no default would otherwise be optional.
    value: Any = Field(...)


Condition = AllCondition | AnyCondition | NotCondition | LeafCondition

AllCondition.model_rebuild()
AnyCondition.model_rebuild()
NotCondition.model_rebuild()
