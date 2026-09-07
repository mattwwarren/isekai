"""The Event both processes exchange: one resolved verb use plus its context snapshot."""

from __future__ import annotations

from typing import Annotated

from pydantic import Field

from isekai_oracle.contract.common import (
    ContractModel,
    NonEmptyStr,
    Outcome,
    Percent,
    SocialBreakState,
    TargetKind,
    Verb,
)

LAST_VERBS_LEN = 3


class EventCtx(ContractModel):
    """What made the verb use hard or easy, for difficulty-weighted credit (D-CREDIT)."""

    hp_pct: Percent
    stamina_pct: Percent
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


class Event(ContractModel):
    id: NonEmptyStr
    t_ms: Annotated[int, Field(ge=0)]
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
    ctx: EventCtx
