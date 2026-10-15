"""Vocabularies and the predicate tree shared by every contract document.

Hand-written to mirror ``contract/schema/common.json``; a unit test asserts the
two enumerations still match, so drift is a test failure rather than a mystery.
"""

from __future__ import annotations

import enum
from typing import Annotated, Any, Literal

from pydantic import BaseModel, ConfigDict, Field, SerializerFunctionWrapHandler, model_serializer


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


class BacklashOp(enum.StrEnum):
    """What a bounded loss of control may do (D-BACKLASH)."""

    PANEL_SHUFFLE = "panel_shuffle"
    VERB_SUBSTITUTE = "verb_substitute"
    AIM_DRIFT = "aim_drift"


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


class FloorEventKind(enum.StrEnum):
    """A seeded opportunity or complication placed on a generated floor."""

    SHOP = "shop"
    FIREPIT = "firepit"
    SOCIAL = "social"
    MINIBOSS = "miniboss"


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


class DownedOption(enum.StrEnum):
    """The five things a downed body may do (D-DOWNED, RFC 0007).

    A closed set. The first four are each paid for with one sacrifice
    (D-SACRIFICE, named by ``PaidWith``); ``LET_GO`` is the body choosing to die
    while it still holds something, and pays nothing. The fallthrough when no
    option is payable is death (D-DEATH) rather than another member.
    """

    STRUGGLE = "struggle"
    AGGRESS = "aggress"
    ESCAPE = "escape"
    CALL_OUT = "call_out"
    LET_GO = "let_go"


class PaidWith(enum.StrEnum):
    """What paid for one downed panel option (D-SACRIFICE).

    The ceiling, proficiency from one skill, or one scar. Embers are not a
    general sacrifice (D-EMBER), so they are not a member.
    """

    HP_MAX = "hp_max"
    SKILL = "skill"
    SCAR = "scar"


class DamageType(enum.StrEnum):
    """The closed type vocabulary: one vocabulary, four uses (D-TYPE).

    The tag a strike or an effect carries; D-TYPE also names a body's signed
    resistance, a terrain cell's type and a readable condition field as uses
    of the same set. A tag, not magic (D-TRUTH): no member is a magic category
    and no fourteenth verb exists (D-VERBS). A damage type only: the resource a
    debuff drains, a delivery (range) and a channel (psychic or social) are not
    members and are out of scope. Closed, five members, in the order
    ``common.json`` lists them; an untyped strike or effect carries none, and a
    physical strike is untyped.

    ``DARK`` and ``LIGHT`` are reserved: the contract, the fixtures and stored
    documents accept them, but they are not offered to the model, not derived
    as a spawn resistance and given no engine effect until healing and
    necromancy are built. Appending a member later is a reader-first change.
    """

    HEAT = "heat"
    CHILL = "chill"
    SHOCK = "shock"
    DARK = "dark"
    LIGHT = "light"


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


VERB_PARAMS = ("cost", "range", "cooldown_turns", "power")
RESOURCE_STATS_BY_RESOURCE: dict[str, tuple[str, ...]] = {
    "mana": ("max",),
    "hp": ("max", "regen"),
    "will": ("max", "regen"),
}
"""Which stats each resource actually has. Mana does not regen (D-MANA) -- it is
restored by meditating, not by waiting -- so the resource segment of the target
path enum is no longer a clean cross product of resources and stats. Both this
module's ``TARGET_PATHS`` and ``skills.clamps.CLAMPS`` read the same mapping, so
the clamp table cannot drift out of step with the enum it must cover."""

ATTRIBUTES = ("dex", "str", "wis", "cha", "con", "lck")

TARGET_PATHS: frozenset[str] = frozenset(
    [f"verb.{verb}.{param}" for verb in Verb for param in VERB_PARAMS]
    + [f"resource.{resource}.{stat}" for resource, stats in RESOURCE_STATS_BY_RESOURCE.items() for stat in stats]
    + [f"attr.{attribute}" for attribute in ATTRIBUTES]
)

PCT_MAX = 100

NonEmptyStr = Annotated[str, Field(min_length=1)]
Percent = Annotated[float, Field(ge=0, le=PCT_MAX)]
Duration = Literal["instant", "while"] | Annotated[int, Field(ge=0)]


class ContractModel(BaseModel):
    """Contract documents are wire objects, not rows: unknown keys are a rejection."""

    model_config = ConfigDict(extra="forbid")

    @model_serializer(mode="wrap")
    def _drop_optional_none(self, handler: SerializerFunctionWrapHandler) -> dict[str, Any]:
        """An unset optional field goes out absent, never as an explicit null.

        The schema draws the distinction the Python type alone does not.
        ``taught_by`` and ``costs.mana`` are documented as *absent* when
        unset -- no null branch, ``minLength: 1`` -- while ``when`` is
        required-nullable: present and null, or the effect is malformed. So the
        rule is field-aware rather than a blanket ``exclude_none``: it drops a
        None only where the field carries a default, which is exactly the set
        the schema leaves out of its ``required`` list.

        It lives on the base rather than at each call site because every
        surface that emits a contract document -- the link socket, the stored
        ``skill_json``, the HTTP read through FastAPI's encoder -- needs the
        same answer, and a rule re-derived per caller is a rule that will be
        forgotten by one of them (#104).
        """
        data: dict[str, Any] = handler(self)
        for name, field in type(self).model_fields.items():
            if field.is_required():
                continue
            # by_alias decides which of the two spellings landed in the dump.
            alias = field.alias or name
            key = alias if alias in data else name
            if data.get(key, ...) is None:
                del data[key]
        return data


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
