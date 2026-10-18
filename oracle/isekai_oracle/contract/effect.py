"""The Effect grammar -- the only vocabulary a generated skill may speak (D-GEN).

The simple effect carries no ``form``; the four compositional effects are
discriminated by it, so the union resolves without ambiguity.
"""

from __future__ import annotations

from collections.abc import Callable
from typing import Annotated, Literal

from pydantic import AfterValidator, Field, ValidationInfo, field_validator
from pydantic_core import PydanticCustomError

from isekai_oracle.contract.common import (
    TARGET_PATHS,
    WORLD_INTENSITY_MIN,
    WORLD_SCALE_MAX,
    Condition,
    ContractModel,
    DamageType,
    Duration,
    EffectForm,
    EffectOp,
    Verb,
    refuse_resolution_fields,
)
from isekai_oracle.contract.event import EVENT_DAMAGE_TYPE_FIELD

SHAPE_RADIUS_MIN = 1
SHAPE_RADIUS_MAX = 12
"""A shape's radius in tiles, inclusive at both ends (RFC 0012 proposal); not the pixels an aura's is in.

Also written in ``effect.json``'s ``shape_radius_tiles`` and ``contract_loader.gd``;
the unit test ties the schema to these, and the drift matrix ties the game to the schema.
"""
SHAPE_DURATION_TICKS_MIN = 700
SHAPE_DURATION_TICKS_MAX = 14000
"""How long a shape's cells last, in ticks, inclusive (RFC 0012 proposal): 700 is one turn.

Written in the same three places as the radius, in ``effect.json``'s ``shape_duration_ticks``.
"""
SHAPE_RADIUS_OUTSIDE_RANGE = "shape_radius_outside_range"
"""The pydantic error type a shape radius off its range raises."""
SHAPE_DURATION_OUTSIDE_RANGE = "shape_duration_outside_range"
"""The pydantic error type a shape ``duration_ticks`` off its range raises."""
SHAPE_INTENSITY_OUTSIDE_SCALE = "shape_intensity_outside_scale"
"""The pydantic error type a shape intensity off the 1..100 world scale raises."""
SHAPE_ERROR_TYPES: frozenset[str] = frozenset(
    {SHAPE_RADIUS_OUTSIDE_RANGE, SHAPE_DURATION_OUTSIDE_RANGE, SHAPE_INTENSITY_OUTSIDE_SCALE}
)
"""The pydantic error types a shape raises, read as codes by the skill validator.

Each message is a fixed sentence interpolating only the validated integer and
the literal bounds, never model-authored text.
"""


def _known_target_path(value: str) -> str:
    if value not in TARGET_PATHS:
        msg = f"{value!r} is not a legal target path"
        raise ValueError(msg)
    return value


TargetPath = Annotated[str, AfterValidator(_known_target_path)]
ConvertPool = Literal["hp", "will"]


class SimpleEffect(ContractModel):
    target: TargetPath
    op: EffectOp
    value: float
    when: Condition | None
    duration: Duration
    damage_type: DamageType | None = None
    """The type this effect carries (D-TYPE). Absent means untyped, which behaves exactly as before.

    Optional and never null: the schema has no null branch, so omitting it is
    the only untyped form. A simple effect only; a chain, convert or aura effect
    has no such key. Offered to the model only while ``ISEKAI_TYPED_EFFECTS``
    is on, and only the types outside ``common.DISABLED_DAMAGE_TYPES``
    (RFC 0012 A3, ``invention.schema.offered_damage_types``).
    """

    @field_validator(EVENT_DAMAGE_TYPE_FIELD, mode="before")
    @classmethod
    def _damage_type_is_absent_not_null(cls, value: object) -> object:
        """The schema has no null branch; omitted is the only untyped form."""
        if value is None:
            msg = f"{EVENT_DAMAGE_TYPE_FIELD} must be omitted, not null: absent means untyped"
            raise ValueError(msg)
        return value

    @field_validator("when", mode="after")
    @classmethod
    def _when_reads_no_resolution_field(cls, value: Condition | None) -> Condition | None:
        """A ``when`` is evaluated before the verb resolves (``common.json#/$defs/condition``, RFC 0012 S3)."""
        return refuse_resolution_fields(value)


class ChainEffect(ContractModel):
    """One verb opens a window in which another is cheaper or stronger."""

    form: Literal[EffectForm.CHAIN]
    from_: Verb = Field(alias="from")
    to: Verb
    window_turns: Annotated[int, Field(strict=True, ge=1)]
    """Whole turns of the acting body's own (RFC 0012 A6; RFC 0012 proposal D-TICKS); replaces ``window_ms``."""


class ConvertEffect(ContractModel):
    """Damage dealt to one pool feeds the other -- the seam social verbs need."""

    form: Literal[EffectForm.CONVERT]
    from_: ConvertPool = Field(alias="from")
    to: ConvertPool
    ratio: Annotated[float, Field(gt=0)]


class AuraEffect(ContractModel):
    form: Literal[EffectForm.AURA]
    radius: Annotated[float, Field(ge=0)]
    disposition_delta: float
    when: Condition | None

    @field_validator("when", mode="after")
    @classmethod
    def _when_reads_no_resolution_field(cls, value: Condition | None) -> Condition | None:
        """The same placement as a simple effect's ``when``: evaluated before the verb resolves."""
        return refuse_resolution_fields(value)


def _shape_bound(code: str, message: str, minimum: int, maximum: int) -> Callable[[int, ValidationInfo], int]:
    """A shape's inclusive range check, raising ``code`` with the value and the literal bounds.

    The effects union is plain, so every member judges every effect document,
    and an aura's ``radius`` shares a key name with a shape's. ``form`` is the
    shape's first field: unless it validated as ``shape`` it is not in
    ``info.data``, and the bound stays silent rather than pin a shape code on
    another form's document.
    """

    def check(value: int, info: ValidationInfo) -> int:
        if "form" not in info.data:
            return value
        if not (minimum <= value <= maximum):
            raise PydanticCustomError(code, message, {"value": value, "minimum": minimum, "maximum": maximum})
        return value

    return check


ShapeRadius = Annotated[
    int,
    Field(strict=True),
    AfterValidator(
        _shape_bound(
            SHAPE_RADIUS_OUTSIDE_RANGE,
            "shape radius {value} is outside the {minimum}..{maximum} tile range",
            SHAPE_RADIUS_MIN,
            SHAPE_RADIUS_MAX,
        )
    ),
]
ShapeIntensity = Annotated[
    int,
    Field(strict=True),
    AfterValidator(
        _shape_bound(
            SHAPE_INTENSITY_OUTSIDE_SCALE,
            "shape intensity {value} is outside the {minimum}..{maximum} world scale",
            WORLD_INTENSITY_MIN,
            WORLD_SCALE_MAX,
        )
    ),
]
ShapeDurationTicks = Annotated[
    int,
    Field(strict=True),
    AfterValidator(
        _shape_bound(
            SHAPE_DURATION_OUTSIDE_RANGE,
            "shape duration_ticks {value} is outside the {minimum}..{maximum} tick range",
            SHAPE_DURATION_TICKS_MIN,
            SHAPE_DURATION_TICKS_MAX,
        )
    ),
]


class ShapeEffect(ContractModel):
    """A typed change to a floor's terrain that rides one of the thirteen verbs (RFC 0012 proposal).

    ``verb`` is the verb it rides and ``damage_type`` the type its written
    cells carry, required and never null, reserved ``dark`` and ``light``
    included. ``radius`` is in tiles, ``intensity`` on the 1..100 world scale and
    ``duration_ticks`` in ticks; each is a strict integer, because the oracle
    writes this document and the schema refuses a bool or a numeric string. It
    carries no ``when`` and adds no verb and no ``verb.shape.*`` target. RFC
    0012 A7 prices it and clamps it inside these bounds (``skills.budget``,
    ``skills.clamps``), and shows it to the model only while
    ``ISEKAI_SHAPE_EFFECTS`` is on (``invention.schema.shape_offered``).
    """

    form: Literal[EffectForm.SHAPE]
    verb: Verb
    damage_type: DamageType
    radius: ShapeRadius
    intensity: ShapeIntensity
    duration_ticks: ShapeDurationTicks

    @field_validator("damage_type", mode="before")
    @classmethod
    def _damage_type_is_never_null(cls, value: object) -> object:
        """Required and never null; the schema has no null branch, and a null would only read as an enum miss."""
        if value is None:
            msg = "damage_type is required and never null: a shape with no type has nothing to write"
            raise ValueError(msg)
        return value


Effect = SimpleEffect | ChainEffect | ConvertEffect | AuraEffect | ShapeEffect
