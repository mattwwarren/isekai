"""The Effect grammar -- the only vocabulary a generated skill may speak (D-GEN).

The simple effect carries no ``form``; the three compositional effects are
discriminated by it, so the union resolves without ambiguity.
"""

from __future__ import annotations

from typing import Annotated, Literal

from pydantic import AfterValidator, Field, field_validator

from isekai_oracle.contract.common import (
    TARGET_PATHS,
    Condition,
    ContractModel,
    DamageType,
    Duration,
    EffectForm,
    EffectOp,
    Verb,
    refuse_resolution_fields,
)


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
    has no such key. Not shown to the model until RFC 0012 A3
    (``invention.schema.UNEXPOSED_SIMPLE_EFFECT_FIELDS``).
    """

    @field_validator("damage_type", mode="before")
    @classmethod
    def _damage_type_is_absent_not_null(cls, value: object) -> object:
        """The schema has no null branch; omitted is the only untyped form."""
        if value is None:
            msg = "damage_type must be omitted, not null: absent means untyped"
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
    window_ms: Annotated[int, Field(ge=0)]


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


Effect = SimpleEffect | ChainEffect | ConvertEffect | AuraEffect
