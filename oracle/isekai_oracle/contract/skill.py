"""The Skill document the model produces and the engine grants."""

from __future__ import annotations

from typing import Annotated

from pydantic import Field

from isekai_oracle.contract.common import ContractModel, DecayClass, NonEmptyStr
from isekai_oracle.contract.effect import Effect

# A3's validator truncates an overrun rather than rejecting it; these bound the
# stored document, not the model's output.
SKILL_NAME_MAX_LEN = 40
SKILL_FLAVOR_MAX_LEN = 280


class Costs(ContractModel):
    stamina: Annotated[float, Field(ge=0)] | None = None


class Provenance(ContractModel):
    """The play that earned the skill, traceable back to the prompt (D-LLM)."""

    motif_id: NonEmptyStr
    event_ids: list[NonEmptyStr]
    prompt_hash: NonEmptyStr
    taught_by: NonEmptyStr | None = None
    """The persona whose broken will taught this skill (C4), or ``None`` if nobody did."""


class Skill(ContractModel):
    id: NonEmptyStr
    name: Annotated[str, Field(min_length=1, max_length=SKILL_NAME_MAX_LEN)]
    flavor: Annotated[str, Field(max_length=SKILL_FLAVOR_MAX_LEN)]
    lineage: list[NonEmptyStr]
    trigger: NonEmptyStr
    effects: Annotated[list[Effect], Field(min_length=1)]
    costs: Costs
    decay_class: DecayClass
    provenance: Provenance
    proficiency: Annotated[float, Field(ge=0)]
