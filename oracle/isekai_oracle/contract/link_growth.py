"""What the oracle grows on a body and sends down: ``grant`` and ``refresh`` (C4, D-VITALS)."""

from __future__ import annotations

from typing import Annotated

from pydantic import Field, field_validator, model_validator
from pydantic_core import PydanticCustomError

from isekai_oracle.contract.backlash import Backlash
from isekai_oracle.contract.common import ContractModel, NonEmptyStr, Percent, Verb
from isekai_oracle.contract.link_placed import Placed
from isekai_oracle.contract.link_session import Taunt
from isekai_oracle.contract.motif import Motif
from isekai_oracle.contract.skill import Skill

SLOTS_FIELD = "slots"
SLOTS_HELD_FIELD = "held"
SLOTS_UNLOCKED_FIELD = "unlocked"
SLOTS_NEXT_PRICE_FIELD = "next_price"
SKILLS_FIELD = "skills"
SKILL_XP_FIELD = "skill_xp"
SKILLS_DUPLICATE_ID = "skills_duplicate_id"
"""The pydantic error type a ``refresh`` raises when its ``skills`` names one skill id twice (#784).

JSON Schema's ``uniqueItems`` compares whole objects, so it cannot say this;
the schema states the rule in its description and both validators enforce it.
"""


GRANT_MOTIF_ID_MISMATCH = "grant_motif_id_mismatch"
"""The pydantic error type a ``grant`` raises when its ``motif.id`` is not its ``skill.trigger``."""
GRANT_RETIRES_SELF = "grant_retires_self"
"""The pydantic error type a ``grant`` raises when ``retires`` names the granted ``skill.id`` (RFC 0015 S4)."""
GRANT_RETIRES_DUPLICATE = "grant_retires_duplicate"
"""The pydantic error type a ``grant`` raises when ``retires`` names one id twice (RFC 0015 S4)."""
MAX_GRANT_RETIRES = 2
"""The most skills one grant retires: the two parents of a fusion, or the one parent of an evolved skill.

The one-parent case answers the pick of an evolve upgrade candidate (RFC 0017 S1).
"""


class GrantPayload(ContractModel):
    """``Skill`` carries no actor of its own, so the envelope supplies it (A1).

    ``motif`` is the document of the skill's trigger when that trigger is a
    model-mined motif (an id beginning ``mined:``), so a game that has never
    seen the motif can evaluate it (D-PREDICT). Optional, and never null: absent
    means the trigger is a shipped motif, or the oracle could not resolve the
    mined one, or the game did not list ``mined_motif`` on its ``hello``. Its
    ``id`` equals ``skill.trigger``, which JSON Schema cannot say, so the model
    refuses a mismatch (``GRANT_MOTIF_ID_MISMATCH``).

    ``retires`` (RFC 0015 S4, proposal D-FUSE, not yet in ARCHITECTURE.md) is the
    skill ids the game removes from ``actor``'s ledger with this grant: the two
    parents of a fused skill, or the one parent of an evolved skill when the
    grant answers the pick of an ``upgrade`` candidate of kind ``evolve`` (RFC
    0017 S1, proposal D-OFFERGEN; the passive mid-fight evolution route carries
    none). Optional and never null, one or two unique ids,
    and never the granted ``skill.id`` itself (``GRANT_RETIRES_SELF``, a
    cross-field rule the schema cannot say). Sent only to a game that listed
    ``offer_entries``.
    """

    actor: NonEmptyStr
    skill: Skill
    motif: Motif | None = None
    retires: Annotated[list[NonEmptyStr], Field(min_length=1, max_length=MAX_GRANT_RETIRES)] | None = None

    @field_validator("retires", mode="before")
    @classmethod
    def _retires_is_absent_not_null(cls, value: object) -> object:
        """The schema has no null branch; ``Vitals.calm_bonus``'s reason, and its fix."""
        if value is None:
            msg = "retires must be omitted, not null: absent means the grant retires nothing"
            raise ValueError(msg)
        return value

    @field_validator("retires", mode="after")
    @classmethod
    def _retires_names_each_skill_once(cls, value: list[str] | None) -> list[str] | None:
        if value is not None and len(set(value)) != len(value):
            raise PydanticCustomError(GRANT_RETIRES_DUPLICATE, "retires must not repeat a skill id")
        return value

    @field_validator("motif", mode="before")
    @classmethod
    def _motif_is_absent_not_null(cls, value: object) -> object:
        """The schema has no null branch; ``Vitals.calm_bonus``'s reason, and its fix."""
        if value is None:
            msg = "motif must be omitted, not null: absent means the grant carries no document"
            raise ValueError(msg)
        return value

    @model_validator(mode="after")
    def _motif_is_the_trigger(self) -> GrantPayload:
        if self.motif is not None and self.motif.id != self.skill.trigger:
            raise PydanticCustomError(GRANT_MOTIF_ID_MISMATCH, "motif.id must equal skill.trigger")
        if self.retires is not None and self.skill.id in self.retires:
            raise PydanticCustomError(GRANT_RETIRES_SELF, "retires must not name the granted skill")
        return self


class Vitals(ContractModel):
    """What the credit engine has grown the player's pools to (D-VITALS).

    Bonuses over the starting numbers rather than totals: the game owns the
    base, so a total would be the oracle's opinion of a number it does not
    hold. The three pool bonuses travel together even when only one moved -- a
    payload that reported only the changed pool would leave the game unable to
    tell a zero bonus from an unreported one. ``calm_bonus`` (D-CALM) and
    ``body_max_bonus`` (D-POOLS) are the two optional figures. ``calm_bonus`` is
    a bonus over the base meditation depth, so absent and 0.0 both mean the base
    depth and never zero depth; an absent ``body_max_bonus`` means 0.
    """

    hp_max_bonus: Annotated[float, Field(ge=0)]
    will_max_bonus: Annotated[float, Field(ge=0)]
    mana_max_bonus: Annotated[float, Field(ge=0)]
    calm_bonus: Annotated[float, Field(ge=0)] | None = None
    body_max_bonus: Annotated[float, Field(ge=0)] | None = None
    """A bonus over the base body pool (D-POOLS, proposal RFC 0015); absent is 0."""

    @field_validator("calm_bonus", mode="before")
    @classmethod
    def _calm_is_absent_not_null(cls, value: object) -> object:
        """``float | None`` would accept a null the schema rejects; this closes that drift.

        An omitted field never reaches a before-validator, so the default path
        is untouched -- only a frame that spelled the key out as ``null`` is
        refused.
        """
        if value is None:
            msg = "calm_bonus must be omitted, not null: absent means the base depth (D-CALM)"
            raise ValueError(msg)
        return value

    @field_validator("body_max_bonus", mode="before")
    @classmethod
    def _body_max_bonus_is_absent_not_null(cls, value: object) -> object:
        """The calm validator's reason, for the body bonus (RFC 0015 S1): absent is 0, never null."""
        if value is None:
            msg = "body_max_bonus must be omitted, not null: absent means no body bonus (D-POOLS)"
            raise ValueError(msg)
        return value


class Attributes(ContractModel):
    """The credit engine's six attributes (D-ATTR), as absolute values.

    Absolute rather than bonuses over a base, unlike ``Vitals``: an attribute
    has no starting number the game owns, so the oracle's figure is the whole
    figure. All six travel together for ``Vitals``'s reason -- a payload naming
    only what moved could not be told apart from one reporting a zero.
    """

    dex: Annotated[float, Field(ge=0)]
    str: Annotated[float, Field(ge=0)]
    wis: Annotated[float, Field(ge=0)]
    cha: Annotated[float, Field(ge=0)]
    con: Annotated[float, Field(ge=0)]
    lck: Annotated[float, Field(ge=0)]


class VerbModifier(ContractModel):
    """An offset onto one verb's four columns, layered the way a skill effect is.

    Every column is optional -- a modifier names only what it moves -- and none
    is bounded, because lowering a verb's cost or cooldown is as legitimate a
    thing for growth to do as raising its power.
    """

    cost: float | None = None
    range: float | None = None
    cooldown_turns: float | None = None
    power: float | None = None

    @field_validator("cost", "range", "cooldown_turns", "power", mode="before")
    @classmethod
    def _column_is_absent_not_null(cls, value: object) -> object:
        """The schema has no null branch for any column; ``Vitals.calm_bonus``'s reason, and its fix."""
        if value is None:
            msg = "a verb modifier column must be omitted, not null: absent means it moves nothing"
            raise ValueError(msg)
        return value


class Slots(ContractModel):
    """A body's slots (RFC 0011): how many skills it keeps through a death, and what one more costs.

    ``held``, ``unlocked`` and ``next_price`` travel together, for ``Vitals``'s
    reason: an object naming only what moved could not be told apart from one
    reporting a default. ``held`` counts the slots the body holds (at least 1,
    no maximum here); ``unlocked`` is true once the body has bested floor
    five's bravest (D-BRAVEST); ``next_price`` is the next slot's price in
    proficiency points, paid out of the summed proficiency of the skills a
    death prunes, and is meaningful only when ``unlocked`` is true and ``held``
    is below 5.
    """

    held: Annotated[int, Field(ge=1)]
    unlocked: bool
    next_price: Annotated[float, Field(ge=0)]


class SkillProficiency(ContractModel):
    """One held skill's proficiency, as the oracle has it (#784).

    ``id`` is the skill's id; ``proficiency`` is a percent in [0, 100], the
    figure the game's Build screen shows and ``effect_scale_for_proficiency``
    reads (D-CREDIT). Both keys are required, and no other key is legal.
    """

    id: NonEmptyStr
    proficiency: Percent


class SkillXp(ContractModel):
    """A body's skill XP toward its next offer (RFC 0017 A2, proposal D-SKILLXP, not yet in ARCHITECTURE.md).

    ``earned`` is the skill XP the body has accrued in its open run, whole and at
    least 0. It is not capped at ``required`` and can exceed it while no resolved
    offer has consumed it; the oracle never resets it (a resolved offer, picked or
    declined, consumes the ``required`` in force when it opened), and the contract
    states no maximum. ``required`` is what the body's next offer costs, whole and
    at least 1: ``skill_xp_required`` at the body's stored offer ordinal (a resolved
    offer advances it by one), the run's deepest floor and the
    world seed, so it can differ between two frames of one run. A game opens an
    offer when ``earned`` is at least ``required`` (B1). Both keys are required and
    no other key is legal.
    """

    earned: Annotated[int, Field(ge=0)]
    """The skill XP accrued in the open run, never capped at ``required``; a resolved offer takes ``required``."""
    required: Annotated[int, Field(ge=1)]
    """What the next offer costs, from the stored ordinal (a resolved offer advances it), the floor and seed."""


class RefreshPayload(ContractModel):
    """The named floor's document has moved; re-fetch it (C4).

    Carries no diff about the floor on purpose: the game already tracks which
    personas it has spawned, so a re-read is both simpler than a patch and
    idempotent under the link's at-least-once delivery.

    ``vitals``, ``verbs``, ``attributes``, ``backlashes``, ``slots``,
    ``skills``, ``placed`` and ``skill_xp`` are not floor state and so are not
    re-fetchable: they are what the credit engine has grown on the player, a
    backlash that has befallen them, the slots they hold (RFC 0011), the
    proficiency of the skills they hold (#784), the placed attribute layer (RFC
    0017 S3), or the skill XP it has earned toward its next offer (RFC 0017 A2),
    which no document the game could ask for would carry. All eight are absent
    on a refresh that carries no growth, which is every refresh the floor path
    sends. ``placed`` reports the placed layer alone, beside ``attributes``.

    ``actor`` says whose growth it is, and is required whenever any of those
    eight is present -- the same reason ``grant`` carries one. A floor is a
    place and needs no owner, but a listen server can hold several player
    bodies, so growth that named none would be applied to a guess.

    ``skill_xp`` is the body's ``{earned, required}`` (RFC 0017 A2), absolute and
    never a delta, sent only to a game that listed ``skill_xp``
    (``api/link_capabilities.py``). Absent means the body has no open run, not
    zero.

    ``taunts`` is not floor state either, and it is not ``hello``'s resend: it
    carries the one taunt just written for the actor it names, pushed once, at
    the moment the taunt is stored, through the same pending-set mechanism
    ``vitals``/``verbs``/``attributes``/``backlashes`` use for growth. It is
    never re-populated on a later refresh -- a game that missed the live push
    (not connected at the moment it fired) sees the taunt on its next
    ``hello`` instead, from the stored row, not from here.

    ``skills`` is the complete absolute set of ``SkillProficiency`` for
    ``actor`` (#784), never a delta, so a re-send is harmless and a lost frame
    is healed by the next one or the next ``hello``. The game applies it
    update-only: it sets each listed skill it holds, leaves a held skill whose
    id is absent as it is, and ignores an id it does not hold. It has at least
    one entry (absent is how a refresh carries none), and each id appears at
    most once (``SKILLS_DUPLICATE_ID``).
    """

    floor: Annotated[int, Field(ge=0)]
    actor: NonEmptyStr | None = None
    vitals: Vitals | None = None
    verbs: dict[Verb, VerbModifier] | None = None
    attributes: Attributes | None = None
    placed: Placed | None = None
    backlashes: list[Backlash] | None = None
    taunts: list[Taunt] | None = None
    slots: Slots | None = None
    skills: Annotated[list[SkillProficiency], Field(min_length=1)] | None = None
    skill_xp: SkillXp | None = None

    @field_validator("actor", mode="before")
    @classmethod
    def _actor_is_absent_not_null(cls, value: object) -> object:
        """The schema has no null branch; ``Vitals.calm_bonus``'s reason, and its fix."""
        if value is None:
            msg = "actor must be omitted, not null: absent means a refresh carrying no growth"
            raise ValueError(msg)
        return value

    @field_validator(
        "vitals",
        "verbs",
        "attributes",
        "placed",
        "backlashes",
        SLOTS_FIELD,
        SKILLS_FIELD,
        SKILL_XP_FIELD,
        "taunts",
        mode="before",
    )
    @classmethod
    def _growth_is_absent_not_null(cls, value: object) -> object:
        """The schema has no null branch for any of the nine; ``Vitals.calm_bonus``'s reason, and its fix.

        ``taunts`` shares the refusal but not ``_growth_requires_actor`` below:
        a taunt names its own body.
        """
        if value is None:
            msg = (
                "vitals, verbs, attributes, placed, backlashes, slots, skills, skill_xp and taunts must be omitted, "
                "not null: absent means this refresh carries none of them"
            )
            raise ValueError(msg)
        return value

    @field_validator(SKILLS_FIELD, mode="after")
    @classmethod
    def _skills_name_each_skill_once(cls, value: list[SkillProficiency] | None) -> list[SkillProficiency] | None:
        """Each id at most once: a rule ``uniqueItems`` cannot say, since it compares whole objects."""
        if value is not None and len({entry.id for entry in value}) != len(value):
            raise PydanticCustomError(SKILLS_DUPLICATE_ID, "skills must not repeat a skill id")
        return value

    @model_validator(mode="after")
    def _growth_requires_actor(self) -> RefreshPayload:
        growth = (
            self.vitals,
            self.verbs,
            self.attributes,
            self.placed,
            self.backlashes,
            self.slots,
            self.skills,
            self.skill_xp,
        )
        if any(field is not None for field in growth) and self.actor is None:
            msg = (
                "a refresh carrying vitals, verbs, attributes, placed, backlashes, slots, skills or skill_xp "
                "names the actor they grew on"
            )
            raise ValueError(msg)
        return self
