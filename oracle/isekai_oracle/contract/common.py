"""Vocabularies and the predicate tree shared by every contract document.

Hand-written to mirror ``contract/schema/common.json``; a unit test asserts the
two enumerations still match, so drift is a test failure rather than a mystery.
"""

from __future__ import annotations

import enum
from collections.abc import Callable, Iterator
from dataclasses import dataclass
from typing import Annotated, Any, Literal, cast

from pydantic import (
    BaseModel,
    ConfigDict,
    Field,
    SerializerFunctionWrapHandler,
    model_serializer,
    model_validator,
)
from pydantic_core import PydanticCustomError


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
    SHAPE = "shape"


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


# The pool a red roll was rolled against (D-RED; proposal D-POOLS, RFC 0015). Absent on the wire means mana.
class RedPool(enum.StrEnum):
    BODY = "body"
    MANA = "mana"


class SocialBreakState(enum.StrEnum):
    """What a social verb turned a body's will into (D-SOCIAL). Not a death: a break is a decision."""

    YIELD = "yield"
    FLEE = "flee"
    EXTRACT = "extract"
    BETRAY = "betray"
    FOLLOW = "follow"


class MetBy(enum.StrEnum):
    """How a struck body met a blow: the reaction it drew, or none (RFC 0020 S2, proposal D-CLASHFIELDS).

    ``COUNTER`` is the reaction, not ``Verb.PARRY``, the verb whose cost it pays.
    """

    NONE = "none"
    BLOCK = "block"
    DODGE = "dodge"
    COUNTER = "counter"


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


DISABLED_DAMAGE_TYPES: frozenset[DamageType] = frozenset({DamageType.DARK, DamageType.LIGHT})
"""Contract damage types a generated skill may not carry yet (RFC 0012 A3, D-TYPE).

The contract keeps all five (``DamageType``'s reserved note): ``dark`` and
``light`` wait for healing and necromancy (the S1 operator comment), so they
are never offered to the model, a simple effect carrying one is refused as
``damage_type_disabled``, and the balance sim gives one no effect. Enabling
one is a one-line edit here, and it moves the flag-on prompt hash. The
validator, the sim and the schema read this as
``common.DISABLED_DAMAGE_TYPES`` at call time, never as a copied name.

Defined here, beside ``DamageType``, rather than in ``skills.clamps``:
``balance`` reads it, and ``balance`` imports nothing from ``skills``
(``skills`` imports ``balance`` for the hold fraction, D-NET in ARCHITECTURE.md).
"""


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
    "body": ("max",),
    "hp": ("max", "regen"),
    "will": ("max", "regen"),
}
"""Which stats each resource actually has. Mana does not regen (D-MANA) -- it is
restored by meditating, not by waiting. Body has no regen target: its refill in a
fight is a flat rate no skill modifies (D-BODYFILL), so the resource segment of the target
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

WORLD_SCALE_MIN = 0
"""The world scale's lower bound, inclusive (RFC 0012 proposal): a floor's ``resilience`` may be 0.

Written in three places: ``common.json``'s ``world_scale``, this module, and
``contract_floor_checks.gd``. A unit test ties the schema to these, and the
drift matrix ties the game to the schema.
"""
WORLD_SCALE_MAX = 100
"""The world scale's upper bound, inclusive (RFC 0012 proposal), the same 100 as ``floor.json``'s ``attribute_score``.

Written in the same three places as ``WORLD_SCALE_MIN``: ``common.json``'s
``world_scale``, this module, and ``contract_floor_checks.gd``.
"""
WORLD_INTENSITY_MIN = 1
"""A present intensity's lower bound (RFC 0012 proposal): 0 would be a second way to say absent.

A shape's ``intensity`` and a floor's ambient ``intensity`` read it. Written in
three places: ``common.json``'s ``world_intensity``, this module, and
``contract_floor_checks.gd``.
"""

NonEmptyStr = Annotated[str, Field(min_length=1)]
Percent = Annotated[float, Field(ge=0, le=PCT_MAX)]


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


DURATION_TURNS_MIN = 1
"""A timed duration's lower bound, inclusive (RFC 0012 A6; D-TICKS in ARCHITECTURE.md).

Turns of the acting body's own. Written in three places: ``common.json``'s
``duration``, this module, and ``contract_loader.gd``. A unit test ties the
schema to these, and the drift matrix ties the game to the schema.
"""
DURATION_TURNS_MAX = 100
"""A timed duration's upper bound, inclusive (RFC 0012 A6): the contract's own bound, wider than the oracle's clamp.

Written in the same three places as ``DURATION_TURNS_MIN``: ``common.json``'s
``duration``, this module, and ``contract_loader.gd``. The oracle's tighter
``skills.clamps.DURATION_TURNS_CLAMP`` judges only what a model writes.
"""


class DurationTurns(ContractModel):
    """A timed duration: ``{"turns": n}``, ``n`` whole turns of the acting body's own (RFC 0012 A6).

    Strict, because a lax int accepts ``True``. A bare integer is not a
    duration at all: the last build read one as milliseconds, so it is refused
    on its type rather than read as turns.
    """

    turns: Annotated[int, Field(strict=True, ge=DURATION_TURNS_MIN, le=DURATION_TURNS_MAX)]


Duration = Literal["instant", "while"] | DurationTurns
"""``"instant"``, ``"while"`` or ``{"turns": n}`` (``common.json#/$defs/duration``)."""

EVENT_CONDITION_FIELDS: frozenset[str] = frozenset(
    {
        "hp_pct",
        "mana_pct",
        "exhaustion",
        "distance",
        "enemies_in_range",
        "ms_since_last_verb",
        "telegraph_tier",
        "floor",
        "target_kind",
        "last_verbs",
        "target_will_pct",
    }
)
"""The event-context fields known before a verb resolves: ``EventCtx``'s required fields (RFC 0012 S3).

Legal in a motif's ``where`` and an effect's ``when``. Mirrors
``common.json#/$defs/event_condition_field``.
"""
EVENT_CTX_INFUSED_TYPE_FIELD = "infused_type"
"""The ``EventCtx`` key for the authority's infusion damage type (RFC 0015 S3)."""
EVENT_CTX_FALLBACK_FIELD = "fallback"
"""The ``EventCtx`` key marking payment from the fallback pool (RFC 0015 S3)."""
EVENT_CTX_STREAK_FIELD = "streak"
"""The ``EventCtx`` key for consecutive prior same-verb decisions (RFC 0015 S3)."""
EVENT_CTX_MET_BY_FIELD = "met_by"
"""The ``EventCtx`` key for how the struck body met the blow (RFC 0020 S2)."""
EVENT_CTX_PRESSURE_FIELD = "pressure"
"""The ``EventCtx`` key for how hard a countered striker was pressed (RFC 0020 S2)."""
EVENT_CTX_OPENING_FIELD = "opening"
"""The ``EventCtx`` key marking a blow that spent an opening (RFC 0020 S2)."""

RESOLUTION_CONDITION_FIELDS: frozenset[str] = frozenset(
    {
        "red",
        "social_break",
        EVENT_CTX_INFUSED_TYPE_FIELD,
        EVENT_CTX_STREAK_FIELD,
        EVENT_CTX_MET_BY_FIELD,
        EVENT_CTX_PRESSURE_FIELD,
        EVENT_CTX_OPENING_FIELD,
    }
)
"""Populated only once the verb resolves, so legal in a motif's ``where`` only.

An effect's ``when`` is evaluated before resolution, where none of them
exists, so a ``when`` on any would always be false. ``infused_type`` and
``streak`` joined in RFC 0015 S3 (proposals D-INFUSE, D-MOMENTUM), and
``met_by``, ``pressure`` and ``opening`` in RFC 0020 S2 (proposal
D-CLASHFIELDS); the optional ``EventCtx.fallback`` and ``EventCtx.body_pct``
are in no condition set. Mirrors ``common.json#/$defs/resolution_condition_field``.
"""
WORLD_CONDITION_FIELDS: frozenset[str] = frozenset({"terrain", "last_damage_type", "opponents_in_reach"})
"""Read off the world rather than the event, so legal in an effect's ``when`` only.

A motif's ``where`` is evaluated over a replayed event's ctx, which carries no
world state (D-READ, an RFC 0012 proposal). ``terrain`` and
``last_damage_type`` hold a ``DamageType`` (D-TYPE). Mirrors
``common.json#/$defs/world_condition_field``.
"""
WHERE_CONDITION_FIELDS: frozenset[str] = EVENT_CONDITION_FIELDS | RESOLUTION_CONDITION_FIELDS
WHEN_CONDITION_FIELDS: frozenset[str] = EVENT_CONDITION_FIELDS | WORLD_CONDITION_FIELDS

CONDITION_UNKNOWN_FIELD = "condition_unknown_field"
"""A leaf names a field in neither placement's set -- an attribute, a top-level Event key, an invention."""
CONDITION_VALUE_TYPE = "condition_value_type"
"""A leaf's value is not the type its field holds, or its op is not one the field holds."""
CONDITION_WORLD_FIELD_IN_WHERE = "condition_world_field_in_where"
"""A world field in a motif's ``where``, at any depth."""
CONDITION_RESOLUTION_FIELD_IN_WHEN = "condition_resolution_field_in_when"
"""A ``RESOLUTION_CONDITION_FIELDS`` member in an effect's ``when``, at any depth.

``red``, ``social_break``, ``infused_type`` or ``streak`` (RFC 0015 S3), ``met_by``,
``pressure`` or ``opening`` (RFC 0020 S2).
"""
CONDITION_PCT_THRESHOLD = "condition_pct_threshold"
"""A threshold on ``hp_pct`` that is neither exactly 0 nor at least 1 (D-PCT, RFC 0013 S3).

A fraction strictly between 0 and 1 is a percent written as a fraction, always
true below it; a negative can never be reached. Judged only once the value is
a number, so a string or a bool is still ``condition_value_type``.
"""
CONDITION_ERROR_TYPES: frozenset[str] = frozenset(
    {
        CONDITION_UNKNOWN_FIELD,
        CONDITION_VALUE_TYPE,
        CONDITION_PCT_THRESHOLD,
        CONDITION_WORLD_FIELD_IN_WHERE,
        CONDITION_RESOLUTION_FIELD_IN_WHEN,
    }
)
"""The pydantic error types a condition raises, read as codes by the skill validator and the motif compiler.

Each message is a fixed sentence (the rule ``floors/rotation_moves.py``
records): only ``{field}`` and ``{op}`` are interpolated, and only once the
field is known, so both are members of a closed vocabulary. Never the value,
and never an unknown field's own string -- both are model-authored.
"""

_ORDERING_OPS = frozenset({ConditionOp.LT, ConditionOp.LE, ConditionOp.GT, ConditionOp.GE})
_LAST_VERBS_LEN = 3
_RED_ROLL_REQUIRED = frozenset({"deficit_pct", "chance", "success"})
_RED_ROLL_KEYS = _RED_ROLL_REQUIRED | {"backlash_id", "pool"}


def _is_number(value: object) -> bool:
    """A JSON number: ``bool`` is an ``int`` to Python and never a number to the schema."""
    return isinstance(value, int | float) and not isinstance(value, bool)


def _is_bounded(value: object, low: float, high: float) -> bool:
    return _is_number(value) and low <= cast("float", value) <= high


def _is_member(value: object, vocabulary: type[enum.StrEnum]) -> bool:
    return isinstance(value, str) and value in {member.value for member in vocabulary}


def _is_will_pct(value: object) -> bool:
    return value is None or _is_bounded(value, 0, PCT_MAX)


PERCENT_THRESHOLD_MIN = 1
"""The smallest non-zero threshold on ``hp_pct`` (D-PCT, RFC 0013 S3): exactly 0, or at least this.

Written in three places: ``common.json``'s ``hp_pct_threshold``, this module,
and ``contract_condition_checks.gd``. No upper bound: above 100 is legal.
"""
HP_PCT_MODEL_DESCRIPTION = (
    "hp_pct is a percent of full health from 0 to 100: write 25 for a quarter, never a fraction such as 0.25."
)
"""The one description the model-facing schema carries, on each ``hp_pct`` value (D-PCT, D-SCHEMA)."""


def _is_percent_threshold(value: object) -> bool:
    """Exactly 0 or at least ``PERCENT_THRESHOLD_MIN``; called only once the value is known to be a number."""
    number = cast("float", value)
    return number == 0 or number >= PERCENT_THRESHOLD_MIN


def _is_target_kind(value: object) -> bool:
    return _is_member(value, TargetKind)


def _is_damage_type(value: object) -> bool:
    return _is_member(value, DamageType)


def _is_met_by(value: object) -> bool:
    return _is_member(value, MetBy)


def _is_true(value: object) -> bool:
    """``const true``: ``False`` and a truthy ``1`` are refused, as the event refuses them."""
    return value is True


def _is_social_break(value: object) -> bool:
    return value is None or _is_member(value, SocialBreakState)


def _is_verb_triple(value: object) -> bool:
    return (
        isinstance(value, list)
        and len(value) == _LAST_VERBS_LEN
        and all(entry is None or _is_member(entry, Verb) for entry in value)
    )


def _is_red_roll(value: object) -> bool:
    """``event.json``'s ``ctx.red``, which ``common.json#/$defs/red_roll`` restates, or null."""
    if value is None:
        return True
    if not isinstance(value, dict) or not _RED_ROLL_REQUIRED <= set(value) <= _RED_ROLL_KEYS:
        return False
    backlash_id = value.get("backlash_id", "-")
    return (
        _is_bounded(value["deficit_pct"], 0, PCT_MAX)
        and _is_bounded(value["chance"], 0, 1)
        and isinstance(value["success"], bool)
        and isinstance(backlash_id, str)
        and len(backlash_id) >= 1
        and ("pool" not in value or _is_member(value["pool"], RedPool))
    )


@dataclass(frozen=True)
class _FieldRule:
    """What one condition field holds: the ``eq``/``ne`` value (and each ``in`` item), and whether it orders.

    The predicates are hand-written rather than pydantic types so that no value
    is coerced and the verdict is the JSON Schema's: a list only, never a tuple,
    and a boolean is never a number. An ordering op always compares against a
    plain number, even on ``target_will_pct``, whose equality values are bounded.
    ``threshold``, when set, is a further rule on each number a leaf compares
    against, under every op and on each ``in`` item (``hp_pct``'s D-PCT).
    """

    holds: Callable[[object], bool]
    ordered: bool = False
    threshold: Callable[[object], bool] | None = None


_NUMBER = _FieldRule(holds=_is_number, ordered=True)
_CONDITION_FIELD_RULES: dict[str, _FieldRule] = {
    "hp_pct": _FieldRule(holds=_is_number, ordered=True, threshold=_is_percent_threshold),
    **dict.fromkeys(
        (
            "mana_pct",
            "exhaustion",
            "distance",
            "enemies_in_range",
            "ms_since_last_verb",
            "telegraph_tier",
            "floor",
            "opponents_in_reach",
            EVENT_CTX_STREAK_FIELD,
            EVENT_CTX_PRESSURE_FIELD,
        ),
        _NUMBER,
    ),
    "target_kind": _FieldRule(holds=_is_target_kind),
    "last_verbs": _FieldRule(holds=_is_verb_triple),
    "target_will_pct": _FieldRule(holds=_is_will_pct, ordered=True),
    "social_break": _FieldRule(holds=_is_social_break),
    "red": _FieldRule(holds=_is_red_roll),
    EVENT_CTX_INFUSED_TYPE_FIELD: _FieldRule(holds=_is_damage_type),
    EVENT_CTX_MET_BY_FIELD: _FieldRule(holds=_is_met_by),
    EVENT_CTX_OPENING_FIELD: _FieldRule(holds=_is_true),
    "terrain": _FieldRule(holds=_is_damage_type),
    "last_damage_type": _FieldRule(holds=_is_damage_type),
}


PERCENT_THRESHOLD_FIELDS: frozenset[str] = frozenset(
    field for field, rule in _CONDITION_FIELD_RULES.items() if rule.threshold is not None
)
"""The condition fields whose thresholds are percents (D-PCT, RFC 0013 S3): ``hp_pct``."""


def _value_holds(rule: _FieldRule, op: ConditionOp, value: object) -> bool:
    if op is ConditionOp.IN:
        return isinstance(value, list) and all(rule.holds(item) for item in value)
    if op in _ORDERING_OPS:
        return _is_number(value)
    return rule.holds(value)


class AllCondition(ContractModel):
    all: list[Condition]


class AnyCondition(ContractModel):
    any: list[Condition]


class NotCondition(ContractModel):
    not_: Condition = Field(alias="not")


class LeafCondition(ContractModel):
    """One comparison of a typed event-context or world field (RFC 0012 S3).

    The leaf knows its field, not its placement: it refuses a field in neither
    set, an op the field does not hold, a value of the wrong type and a
    threshold its field's rule refuses (``hp_pct``'s D-PCT), in that order.
    Whether the field is legal where the leaf sits is the placement's check
    (``ContextPattern.where``, ``SimpleEffect.when``, ``AuraEffect.when``).
    """

    field: str
    op: ConditionOp
    # Ellipsis, not a bare annotation: `Any` with no default would otherwise be optional.
    value: Any = Field(...)

    @model_validator(mode="after")
    def _field_op_and_value_are_typed(self) -> LeafCondition:
        rule = _CONDITION_FIELD_RULES.get(self.field)
        if rule is None:
            raise PydanticCustomError(CONDITION_UNKNOWN_FIELD, "A condition names a field the contract does not have.")
        if self.op in _ORDERING_OPS and not rule.ordered:
            raise PydanticCustomError(
                CONDITION_VALUE_TYPE,
                "Op {op} is not legal on condition field {field}.",
                {"op": self.op.value, "field": self.field},
            )
        if not _value_holds(rule, self.op, self.value):
            raise PydanticCustomError(
                CONDITION_VALUE_TYPE,
                "The value of a condition on {field} is not the type that field holds.",
                {"field": self.field},
            )
        if rule.threshold is not None:
            items = self.value if self.op is ConditionOp.IN else [self.value]
            if not all(rule.threshold(item) for item in items):
                raise PydanticCustomError(
                    CONDITION_PCT_THRESHOLD,
                    "A threshold on condition field {field} is a percent: exactly 0, or at least 1.",
                    {"field": self.field},
                )
        return self


Condition = AllCondition | AnyCondition | NotCondition | LeafCondition

AllCondition.model_rebuild()
AnyCondition.model_rebuild()
NotCondition.model_rebuild()


def condition_leaves(condition: Condition) -> Iterator[LeafCondition]:
    """Every leaf of a condition tree, at any depth under ``all``, ``any`` and ``not``."""
    if isinstance(condition, AllCondition):
        for branch in condition.all:
            yield from condition_leaves(branch)
    elif isinstance(condition, AnyCondition):
        for branch in condition.any:
            yield from condition_leaves(branch)
    elif isinstance(condition, NotCondition):
        yield from condition_leaves(condition.not_)
    else:
        yield condition


def refuse_world_fields(condition: Condition) -> Condition:
    """A motif's ``where`` placement check: no world field at any depth."""
    for leaf in condition_leaves(condition):
        if leaf.field in WORLD_CONDITION_FIELDS:
            raise PydanticCustomError(
                CONDITION_WORLD_FIELD_IN_WHERE,
                "Condition field {field} reads the world and is legal under an effect's when only.",
                {"field": leaf.field},
            )
    return condition


def refuse_resolution_fields(condition: Condition | None) -> Condition | None:
    """An effect's ``when`` placement check: no ``RESOLUTION_CONDITION_FIELDS`` member at any depth."""
    if condition is None:
        return None
    for leaf in condition_leaves(condition):
        if leaf.field in RESOLUTION_CONDITION_FIELDS:
            raise PydanticCustomError(
                CONDITION_RESOLUTION_FIELD_IN_WHEN,
                "Condition field {field} is known only after the verb resolves "
                "and is legal under a motif's where only.",
                {"field": leaf.field},
            )
    return condition
