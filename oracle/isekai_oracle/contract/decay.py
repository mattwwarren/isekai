"""The two documents a death exchanges: what is owed, and how it is paid (A6, D-DEATH).

Death does not pick which skills fade. The oracle states the debt and lists
what the actor has; the player decides where it lands. Splitting that into two
documents rather than one round-trip mutation is what makes the choice
inspectable -- a ``DecayDebt`` can be shown, saved, and answered later.

RFC 0007 A2 (#319) retired the player half of this flow: a player death now
goes through ``skill_service.apply_player_death``, which drops every skill but
the ones ``DeathPayload.kept_skills`` names, up to the slots the body holds
(RFC 0011 (proposed) A2), and neither states a debt nor accepts a
distribution. ``DecayDebt`` has no caller left in the app; it stays only so
``validate.py``'s fixture-drift test still has a model to check
``contract/schema/decay_debt.json`` against, pending that schema's removal in a
later, game-inclusive ticket (RFC 0007 B3). ``DecayDistribution`` keeps two
live callers, both stream broadcasts under the ``decay`` event name:
``apply_panel_sacrifice``'s per-skill distribution and ``apply_player_death``'s
``reset=True``. An NPC death, which persona backfill (C4) reads, is unaffected
either way.

``DECAY_DEBT_CAP`` restates ``domain.skill_progress.DECAY_CAP`` by value rather
than importing it, following ``contract/skill.py``'s precedent: a contract
document is a wire shape, and a wire shape that imports domain tunables makes
retuning the domain a breaking protocol change.
"""

from __future__ import annotations

from typing import Annotated

from pydantic import Field, model_validator

from isekai_oracle.contract.common import ContractModel, NonEmptyStr
from isekai_oracle.contract.skill import SKILL_NAME_MAX_LEN

DECAY_DEBT_CAP = 60.0


class SkillProficiencySnapshot(ContractModel):
    """One granted skill as it stood *before* this document's decay was applied."""

    skill_id: NonEmptyStr
    name: Annotated[str, Field(min_length=1, max_length=SKILL_NAME_MAX_LEN)]
    proficiency: Annotated[float, Field(ge=0)]


class DecayDebt(ContractModel):
    """What a death costs, and the skills it may be taken from."""

    actor: NonEmptyStr
    floor: Annotated[int, Field(ge=0)]
    pending_decay: Annotated[float, Field(ge=0, le=DECAY_DEBT_CAP)]
    skills: list[SkillProficiencySnapshot]


class DecayDistribution(ContractModel):
    """The player's answer: where the debt lands, or a request to start over.

    ``distribution`` maps a granted skill's id to the proficiency subtracted
    from it, and must sum to the matching debt's ``pending_decay`` -- the
    service refuses anything else rather than quietly scaling it, because a
    distribution that does not add up means the two sides disagree about what
    was owed.
    """

    actor: NonEmptyStr
    distribution: dict[NonEmptyStr, Annotated[float, Field(ge=0)]] = Field(default_factory=dict)
    reset: bool = False

    @model_validator(mode="after")
    def _reset_excludes_a_distribution(self) -> DecayDistribution:
        """The two are alternatives; accepting both would hide which one was honoured."""
        if self.reset and self.distribution:
            msg = "reset and distribution are mutually exclusive"
            raise ValueError(msg)
        return self
