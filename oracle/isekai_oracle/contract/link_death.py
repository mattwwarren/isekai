"""The ``death`` frame's payload: a body on the floor fell (C4, D-DEATH).

``death`` and ``panel_resolved`` are also the two frames the oracle dedups by a
replay key, so both may carry the sending game process's ``epoch`` (#335): the
game's ``seq`` restarts at 1 with its process, and the epoch is what keeps a
restarted process's frame from being mistaken for a resend.
"""

from __future__ import annotations

from typing import Annotated

from pydantic import Field, field_validator

from isekai_oracle.contract.common import ContractModel, DamageType, NonEmptyStr, Verb

MAX_KEPT_SKILLS = 5

KEPT_SKILLS_FIELD = "kept_skills"
BOUGHT_SLOT_FIELD = "bought_slot"


class DeathPayload(ContractModel):
    """A body on the floor fell (C4).

    ``actor`` is the dying body's own id -- a bravest's death is worth reporting
    too, not only a persona-backed one's (D-BRAVEST, RFC 0008). What the oracle
    does with a death naming no persona lives in
    ``domain.social.persona_id_from_actor`` rather than here, because a wire
    shape has no business knowing how an id is built.

    ``kept_skills`` names the skills the dying body keeps into its next run,
    each at the proficiency it held (D-DEATH, RFC 0011): unique
    ids, at most ``MAX_KEPT_SKILLS``. It is optional: absent and ``[]`` are one
    answer -- the body kept nothing -- so the model holds ``[]`` either way, as
    ``HelloPayload.actors`` does, and a death from before RFC 0007 keeps
    validating. Order is significant: ``skill_service.apply_player_death``
    keeps the first ids named, up to the slots the body holds, that it finds
    held; an id it does not find held is dropped and a later one never takes
    its place. ``bought_slot`` is true when the body is paying to keep one more
    skill than the slots it holds; it is optional, ``False`` when absent, and it
    buys the slot only when the oracle accepts the purchase
    (``domain.skill_keep.decide_keep``): a refused purchase keeps only the first
    ids up to the slots already held. Neither is ever null. The single
    ``kept_skill`` of RFC 0007 S2 is gone: the model forbids extra keys, so a
    frame still carrying it is refused.

    ``epoch`` names the sending game process's own link epoch (#335). The
    game's ``seq`` lives in memory and restarts at 1 with its process, so the
    oracle folds ``epoch`` into this frame's replay key to tell a restarted
    process's frame from a resend of an earlier one. It rides the frame rather
    than a hello, so a resend carries the identical value whichever connection
    it lands on. Optional: absent means a game from before #335.

    ``overkill``, ``verb`` and ``damage_type`` describe the killing blow (RFC
    0013 S1, D-OVERKILL): its damage over the HP the body had before it, never
    below 1.0 and computed once by the authority at the death edge (D-AUTH);
    its verb; and the type it carried, absent for an untyped kill. The schema
    requires ``overkill`` and ``verb`` on a new message, but this model leaves
    both optional on purpose: installed game builds cannot be forced to
    upgrade (``oracle/CLAUDE.md``), so absent ``overkill`` and ``verb`` mean a
    game from before RFC 0013 and the frame still ingests. A reader of the
    figure (A3, #800) reads ``None`` as "no figure". None of the three is ever
    null.
    """

    actor: NonEmptyStr
    floor: Annotated[int, Field(ge=0)]
    killer: NonEmptyStr
    t_ms: Annotated[int, Field(ge=0)]
    overkill: Annotated[float, Field(strict=True, ge=1.0)] | None = None
    verb: Verb | None = None
    damage_type: DamageType | None = None
    kept_skills: Annotated[list[NonEmptyStr], Field(max_length=MAX_KEPT_SKILLS)] = Field(default_factory=list)
    bought_slot: bool = False
    epoch: NonEmptyStr | None = None

    @field_validator(KEPT_SKILLS_FIELD, BOUGHT_SLOT_FIELD, mode="before")
    @classmethod
    def _kept_skills_and_bought_slot_are_absent_not_null(cls, value: object) -> object:
        """The schema has no null branch; ``Vitals.calm_bonus``'s reason, and its fix."""
        if value is None:
            msg = (
                "kept_skills and bought_slot must be omitted, not null: "
                "absent means the body kept nothing and bought nothing"
            )
            raise ValueError(msg)
        return value

    @field_validator(KEPT_SKILLS_FIELD, mode="after")
    @classmethod
    def _kept_skills_are_unique(cls, value: list[str]) -> list[str]:
        """``uniqueItems`` has no Pydantic spelling, so the schema's rule is restated here; the list
        comes back unchanged, so the order the player named them in survives.
        """
        if len(set(value)) != len(value):
            msg = "kept_skills must not repeat a skill id: each skill is kept once"
            raise ValueError(msg)
        return value

    @field_validator("epoch", mode="before")
    @classmethod
    def _epoch_is_absent_not_null(cls, value: object) -> object:
        """The schema has no null branch; ``Vitals.calm_bonus``'s reason, and its fix."""
        if value is None:
            msg = "epoch must be omitted, not null: absent means a game from before #335"
            raise ValueError(msg)
        return value

    @field_validator("overkill", "verb", "damage_type", mode="before")
    @classmethod
    def _killing_blow_is_absent_not_null(cls, value: object) -> object:
        """The schema has no null branch; ``Vitals.calm_bonus``'s reason, and its fix."""
        if value is None:
            msg = "overkill, verb and damage_type must be omitted, not null: absent means a game from before RFC 0013"
            raise ValueError(msg)
        return value
