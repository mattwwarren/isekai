"""The Event both processes exchange: one resolved verb use plus its context snapshot."""

from __future__ import annotations

from typing import Annotated, Literal

from pydantic import Field, field_validator, model_validator

from isekai_oracle.contract.common import (
    EVENT_CTX_FALLBACK_FIELD,
    EVENT_CTX_INFUSED_TYPE_FIELD,
    EVENT_CTX_MET_BY_FIELD,
    EVENT_CTX_OPENING_FIELD,
    EVENT_CTX_PRESSURE_FIELD,
    EVENT_CTX_STREAK_FIELD,
    ContractModel,
    DamageType,
    MetBy,
    NonEmptyStr,
    Outcome,
    Percent,
    RedPool,
    SocialBreakState,
    TargetKind,
    Verb,
)

LAST_VERBS_LEN = 3
PCT_MIN = -100.0
PCT_MAX = 100.0

EVENT_ID_FIELD = "id"
EVENT_TICKS_FIELD = "t_ticks"
EVENT_ACTOR_TURN_FIELD = "actor_turn"
EVENT_ACTOR_FIELD = "actor"
EVENT_VERB_FIELD = "verb"
EVENT_OUTCOME_FIELD = "outcome"
EVENT_TARGET_FIELD = "target"
EVENT_OBSERVERS_FIELD = "observers"
EVENT_SKILLS_FIRED_FIELD = "skills_fired"
EVENT_DAMAGE_TYPE_FIELD = "damage_type"
EVENT_RESIST_APPLIED_FIELD = "resist_applied"
EVENT_CTX_FIELD = "ctx"


class RedRoll(ContractModel):
    """The gamble a spend into the red bought (D-RED).

    A backfire is not a third outcome: it is a *successful* roll that surged,
    so ``backlash_id`` rides alongside ``success`` being true rather than
    replacing it.
    """

    deficit_pct: Percent
    chance: Annotated[float, Field(ge=0, le=1)]
    success: bool
    backlash_id: NonEmptyStr | None = None
    pool: RedPool | None = None

    @field_validator("backlash_id", mode="before")
    @classmethod
    def _backlash_id_is_absent_not_null(cls, value: object) -> object:
        """The schema has no null branch; ``Vitals.calm_bonus``'s reason, and its fix."""
        if value is None:
            msg = "backlash_id must be omitted, not null: absent means a clean success or a failure"
            raise ValueError(msg)
        return value

    @field_validator("pool", mode="before")
    @classmethod
    def _pool_is_absent_not_null(cls, value: object) -> object:
        """The schema has no null branch; absent means mana (RFC 0015 S1, D-POOLS)."""
        if value is None:
            msg = "pool must be omitted, not null: absent means mana"
            raise ValueError(msg)
        return value


class EventCtx(ContractModel):
    """What made the verb use hard or easy, for difficulty-weighted credit (D-CREDIT)."""

    hp_pct: Percent
    mana_pct: Annotated[float, Field(ge=PCT_MIN, le=PCT_MAX)]
    """Mana left as a share of the pool (D-MANA).

    Unlike every other percentage here this one goes negative: spending into the
    red (D-RED) leaves the pool below empty, and the size of that hole is what
    the roll is priced against.
    """
    exhaustion: Percent
    """How far the actor has run themselves down (D-EXHAUST). 0 is rested."""
    red: RedRoll | None = None
    """The roll a spend into the red paid for, absent whenever the pool covered the cost."""
    target_kind: TargetKind
    target_will_pct: Percent | None
    distance: Annotated[float, Field(ge=0)]
    enemies_in_range: Annotated[int, Field(ge=0)]
    ms_since_last_verb: Annotated[int, Field(ge=0)]
    last_verbs: Annotated[list[Verb | None], Field(min_length=LAST_VERBS_LEN, max_length=LAST_VERBS_LEN)]
    telegraph_tier: Annotated[int, Field(ge=0)]
    floor: Annotated[int, Field(ge=0)]
    social_break: SocialBreakState | None = None
    """Set only on the event that broke this target, naming what it broke into.

    Not derivable from ``target_will_pct``: that is snapshotted before the verb
    applies, so the breaking event still reads a nonzero bar -- and soothe reaches
    ``follow`` without spending any will at all. Optional, so every event written
    before C4 stays valid.
    """
    body_pct: Annotated[float, Field(ge=PCT_MIN, le=PCT_MAX)] | None = None
    """The body pool's share, as ``mana_pct`` is for mana (RFC 0015 S1, proposal D-POOLS).

    Optional so every event written before the body pool stays valid. Goes
    negative in the red, like ``mana_pct``, and is never null.
    """
    infused_type: DamageType | None = None
    """The damage type the verb was infused with (RFC 0015 S3, proposal D-INFUSE).

    On an infused strike it equals the event's top-level ``damage_type``; on an
    infused social verb it is the rider's type. That is the authority's rule,
    not one the model enforces. Optional and never null: absent means the verb
    was not infused.
    """
    fallback: Literal[True] | None = None
    """True only when the verb's cost was paid out of the fallback pool (RFC 0015 S3, proposal D-FALLBACK).

    ``const true`` in the schema: omission is the only way to say the fallback
    did not pay, so ``False``, ``None`` and a truthy ``1`` are all refused. Not
    a condition field in either placement.
    """
    streak: Annotated[int, Field(strict=True, ge=0)] | None = None
    """Consecutive prior decisions of the same verb by this body (RFC 0015 S3, proposal D-MOMENTUM).

    The first decision stamps 0, and the contract sets no cap. Stamped by the
    authority before the verb's cost is paid, never by a client. Strict, so a
    float or a bool is refused even where JSON Schema would take ``1.0``.
    Optional and never null.
    """
    met_by: MetBy | None = None
    """How the struck body met this blow (RFC 0020 S2, proposal D-CLASHFIELDS).

    Optional and never null: absent means no clash was stamped, and
    ``none`` that no reaction met the blow.
    """
    pressure: Annotated[float, Field(strict=True, ge=0, allow_inf_nan=False)] | None = None
    """How hard the striker was pressed when a counter met its blow (RFC 0020 S2, proposal D-CLASHFIELDS).

    A sum of weighted gaps, so at least 0 and uncapped. That it rides only with
    a counter is the authority's rule, not one the model enforces. Strict, so a
    bool or a numeric string is refused; an int is still a number. Optional and
    never null.
    """
    opening: Literal[True] | None = None
    """True only when this blow spent an opening on its target (RFC 0020 S2, proposal D-CLASHFIELDS).

    ``const true`` in the schema, as ``fallback`` is: omission is the only way
    to say none was spent.
    """

    @field_validator(EVENT_CTX_INFUSED_TYPE_FIELD, mode="before")
    @classmethod
    def _infused_type_is_absent_not_null(cls, value: object) -> object:
        """The schema has no null branch; omitted is the only uninfused form (RFC 0015 S3)."""
        if value is None:
            msg = f"{EVENT_CTX_INFUSED_TYPE_FIELD} must be omitted, not null: absent means the verb was not infused"
            raise ValueError(msg)
        return value

    @field_validator(EVENT_CTX_FALLBACK_FIELD, mode="before")
    @classmethod
    def _fallback_is_true_or_absent(cls, value: object) -> object:
        """``const true`` (RFC 0015 S3).

        ``Literal[True]`` alone lax-accepts ``1``, and ``Field(strict=True)``
        cannot apply to a Literal, so the predicate is ``value is True``.
        """
        if value is None:
            msg = f"{EVENT_CTX_FALLBACK_FIELD} must be omitted, not null: absent means the fallback pool did not pay"
            raise ValueError(msg)
        if value is not True:
            msg = f"{EVENT_CTX_FALLBACK_FIELD} must be true when present: absent means the fallback pool did not pay"
            raise ValueError(msg)
        return value

    @field_validator(EVENT_CTX_STREAK_FIELD, mode="before")
    @classmethod
    def _streak_is_absent_not_null(cls, value: object) -> object:
        """The schema has no null branch; omitted is the only unstamped form (RFC 0015 S3)."""
        if value is None:
            msg = f"{EVENT_CTX_STREAK_FIELD} must be omitted, not null: absent means no streak was stamped"
            raise ValueError(msg)
        return value

    @field_validator(EVENT_CTX_MET_BY_FIELD, mode="before")
    @classmethod
    def _met_by_is_absent_not_null(cls, value: object) -> object:
        """The schema has no null branch; omitted is the only unstamped form (RFC 0020 S2)."""
        if value is None:
            msg = f"{EVENT_CTX_MET_BY_FIELD} must be omitted, not null: absent means no clash was stamped"
            raise ValueError(msg)
        return value

    @field_validator(EVENT_CTX_PRESSURE_FIELD, mode="before")
    @classmethod
    def _pressure_is_absent_not_null(cls, value: object) -> object:
        """The schema has no null branch; omitted is the only unstamped form (RFC 0020 S2)."""
        if value is None:
            msg = f"{EVENT_CTX_PRESSURE_FIELD} must be omitted, not null: absent means no counter pressed the striker"
            raise ValueError(msg)
        return value

    @field_validator(EVENT_CTX_OPENING_FIELD, mode="before")
    @classmethod
    def _opening_is_true_or_absent(cls, value: object) -> object:
        """``const true`` (RFC 0020 S2), judged by identity for ``_fallback_is_true_or_absent``'s reason."""
        if value is None:
            msg = f"{EVENT_CTX_OPENING_FIELD} must be omitted, not null: absent means no opening was spent"
            raise ValueError(msg)
        if value is not True:
            msg = f"{EVENT_CTX_OPENING_FIELD} must be true when present: absent means no opening was spent"
            raise ValueError(msg)
        return value

    @field_validator("body_pct", mode="before")
    @classmethod
    def _body_pct_is_absent_not_null(cls, value: object) -> object:
        """The schema has no null branch; ``Vitals.calm_bonus``'s reason, and its fix (RFC 0015 S1)."""
        if value is None:
            msg = "body_pct must be omitted, not null: absent means the body pool is not reported"
            raise ValueError(msg)
        return value

    @field_validator("red", mode="before")
    @classmethod
    def _red_is_absent_not_null(cls, value: object) -> object:
        """The schema has no null branch, unlike ``social_break``'s; ``Vitals.calm_bonus``'s reason, and its fix."""
        if value is None:
            msg = "red must be omitted, not null: absent means the pool covered the cost"
            raise ValueError(msg)
        return value


class Event(ContractModel):
    id: NonEmptyStr
    t_ticks: Annotated[int, Field(ge=0)]
    """When the authority resolved this verb use, on the run clock (D-CLOCK)."""
    actor_turn: Annotated[int | None, Field(ge=0)] = None
    """How many of its own turns the acting body had taken at resolution.

    What a motif's ``max_gap_turns`` and ``span_turns`` count. Defaulted rather
    than required, so every event written before #431 stays valid. A legacy
    event has unknown turn position, not turn zero, and is excluded from
    turn-based motif matching until the window refills with stamped events.
    """

    @field_validator("actor_turn", mode="before")
    @classmethod
    def _actor_turn_is_absent_not_null(cls, value: object) -> object:
        """The schema has no null branch; omitted is the only legacy form."""
        if value is None:
            msg = "actor_turn must be omitted, not null: absent means unknown history"
            raise ValueError(msg)
        return value

    actor: NonEmptyStr
    verb: Verb
    outcome: Outcome
    target: NonEmptyStr | None
    observers: list[NonEmptyStr]
    skills_fired: list[NonEmptyStr] = Field(default_factory=list)
    """Granted skill ids the authority's own trigger matching fired here (D-PREDICT).

    Defaulted rather than required, so every event written before #75 stays
    valid. The oracle credits these through the same path a natively-detected
    crossing takes; where the two readings disagree, the oracle's is the one
    that persists.
    """
    damage_type: DamageType | None = None
    """The type a strike carried when it resolved (D-TYPE). Absent means untyped.

    Defaulted rather than required, so every event written before RFC 0012 S1
    stays valid, and never null: omitting it is the only untyped form. A
    physical strike is untyped. Not verb-conditional in the schema; the
    authority sets it on strike resolutions. An untyped event dumps without
    the key.
    """

    @field_validator("damage_type", mode="before")
    @classmethod
    def _damage_type_is_absent_not_null(cls, value: object) -> object:
        """The schema has no null branch; omitted is the only untyped form."""
        if value is None:
            msg = "damage_type must be omitted, not null: absent means untyped"
            raise ValueError(msg)
        return value

    resist_applied: Annotated[float | None, Field(ge=-1, le=1)] = None
    """The target's resistance to the strike's type that scaled its HP damage (D-TYPE). Absent means none was applied.

    Defaulted rather than required, so every event written before RFC 0012 B4
    stays valid, and never null: omitting it is the only absent form. Stamped
    by the authority only on a strike that landed with a type, from the same
    clamped value the damage multiplier used (``1 - resist_applied``), so it
    is ``0.0`` when the target's table names no entry for the type. Requires
    ``damage_type``. An event without it dumps without the key.
    """

    @field_validator("resist_applied", mode="before")
    @classmethod
    def _resist_applied_is_absent_not_null(cls, value: object) -> object:
        """The schema has no null branch; omitted is the only absent form."""
        if value is None:
            msg = f"{EVENT_RESIST_APPLIED_FIELD} must be omitted, not null: absent means no resistance was applied"
            raise ValueError(msg)
        return value

    ctx: EventCtx

    @model_validator(mode="after")
    def _resist_applied_requires_damage_type(self) -> Event:
        """Mirrors the schema's ``dependentRequired``: a resistance is a resistance to a type."""
        if self.resist_applied is not None and self.damage_type is None:
            msg = f"{EVENT_RESIST_APPLIED_FIELD} requires {EVENT_DAMAGE_TYPE_FIELD}: a resistance is to a type"
            raise ValueError(msg)
        return self
