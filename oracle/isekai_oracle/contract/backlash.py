"""The backlash grammar -- the only vocabulary a bounded loss of control may speak (D-BACKLASH).

This extends D-GEN: the model may invent into this grammar as well as the
Effect grammar, and anything outside either is a validation failure.
"""

from __future__ import annotations

from typing import Annotated, Literal

from pydantic import Field

from isekai_oracle.contract.common import BacklashOp, ContractModel, NonEmptyStr, Verb

MAX_BACKLASH_DURATION_TURNS = 5
""""A few turns" per RFC 0004's D-BACKLASH; the RFC pins no exact bound, so
this is a placeholder tuned at hardening, the same way D-ASCENT's
respawn_after_s shipped as 300 pending tuning."""

DurationTurns = Annotated[int, Field(ge=1, le=MAX_BACKLASH_DURATION_TURNS)]


class PanelShuffleBacklash(ContractModel):
    """The turn action panel is reordered under the player."""

    id: NonEmptyStr
    op: Literal[BacklashOp.PANEL_SHUFFLE]
    duration_turns: DurationTurns


class VerbSubstituteBacklash(ContractModel):
    """One verb comes out as another -- a strike that blocks instead."""

    id: NonEmptyStr
    op: Literal[BacklashOp.VERB_SUBSTITUTE]
    from_: Verb = Field(alias="from")
    to: Verb
    duration_turns: DurationTurns


class AimDriftBacklash(ContractModel):
    """Aim wanders off the intended target by an unbounded magnitude."""

    id: NonEmptyStr
    op: Literal[BacklashOp.AIM_DRIFT]
    magnitude: Annotated[float, Field(gt=0)]
    duration_turns: DurationTurns


Backlash = PanelShuffleBacklash | VerbSubstituteBacklash | AimDriftBacklash
