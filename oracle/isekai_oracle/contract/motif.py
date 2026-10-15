"""The Motif grammar: a predicate over a sliding event window (D-MOTIF).

Shipped YAML motifs and model-mined motifs are the same documents, so this is
the only place either shape is described.
"""

from __future__ import annotations

from typing import Annotated, Literal

from pydantic import Field, field_validator

from isekai_oracle.contract.common import (
    Condition,
    ContractModel,
    MotifKind,
    NonEmptyStr,
    Outcome,
    Verb,
    refuse_world_fields,
)

Turns = Annotated[int, Field(ge=0)]
"""A count of the acting body's own turns (``Event.actor_turn``), never the clock (D-WALL)."""


class SequenceStep(ContractModel):
    verb: Verb
    outcome: Outcome | None = None

    @field_validator("outcome", mode="before")
    @classmethod
    def _outcome_is_absent_not_null(cls, value: object) -> object:
        """The schema has no null branch; ``Vitals.calm_bonus``'s reason, and its fix."""
        if value is None:
            msg = "outcome must be omitted, not null: absent means any outcome matches this step"
            raise ValueError(msg)
        return value


class SocialStep(ContractModel):
    verb: Verb


class SequencePattern(ContractModel):
    """Steps in order inside the window."""

    steps: Annotated[list[SequenceStep], Field(min_length=1)]
    max_gap_turns: Turns


class ContextPattern(ContractModel):
    """A single verb use under a condition."""

    verb: Verb
    outcome: Outcome | None = None
    where: Condition
    """Evaluated over a recorded event's ctx (``common.json#/$defs/where_condition``, RFC 0012 S3).

    So ``red`` and ``social_break`` are legal here and the world fields are
    not: a replayed event carries no world state.
    """

    @field_validator("outcome", mode="before")
    @classmethod
    def _outcome_is_absent_not_null(cls, value: object) -> object:
        """The schema has no null branch; ``Vitals.calm_bonus``'s reason, and its fix."""
        if value is None:
            msg = "outcome must be omitted, not null: absent means any outcome matches this step"
            raise ValueError(msg)
        return value

    @field_validator("where", mode="after")
    @classmethod
    def _where_reads_no_world_field(cls, value: Condition) -> Condition:
        return refuse_world_fields(value)


class FrequencyPattern(ContractModel):
    """N uses of one verb inside a span."""

    verb: Verb
    count: Annotated[int, Field(ge=1)]
    span_turns: Turns


class SocialPattern(ContractModel):
    """A sequence constrained to one target."""

    steps: Annotated[list[SocialStep], Field(min_length=1)]
    same_target: bool
    max_gap_turns: Turns


class _MotifBase(ContractModel):
    """What every kind shares. There is no authored window: ``motifs.window.window_turns``
    derives it from the pattern's own turn counts (D-WALL, #442)."""

    id: NonEmptyStr
    threshold: float
    decay_half_life_s: Annotated[float, Field(ge=0)]


class SequenceMotif(_MotifBase):
    kind: Literal[MotifKind.SEQUENCE]
    pattern: SequencePattern


class ContextMotif(_MotifBase):
    kind: Literal[MotifKind.CONTEXT]
    pattern: ContextPattern


class FrequencyMotif(_MotifBase):
    kind: Literal[MotifKind.FREQUENCY]
    pattern: FrequencyPattern


class SocialMotif(_MotifBase):
    kind: Literal[MotifKind.SOCIAL]
    pattern: SocialPattern


Motif = Annotated[
    SequenceMotif | ContextMotif | FrequencyMotif | SocialMotif,
    Field(discriminator="kind"),
]
