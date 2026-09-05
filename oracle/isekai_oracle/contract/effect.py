"""The Effect grammar -- the only vocabulary a generated skill may speak (D-GEN).

The simple effect carries no ``form``; the three compositional effects are
discriminated by it, so the union resolves without ambiguity.
"""

from __future__ import annotations

from typing import Annotated, Literal

from pydantic import AfterValidator, Field

from isekai_oracle.contract.common import (
    TARGET_PATHS,
    Condition,
    ContractModel,
    Duration,
    EffectForm,
    EffectOp,
    Verb,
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


Effect = SimpleEffect | ChainEffect | ConvertEffect | AuraEffect
