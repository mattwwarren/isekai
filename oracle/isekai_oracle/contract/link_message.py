"""The seventeen frames the game and the oracle exchange over the link (RFC 0001 C1, C4).

One envelope shape, discriminated on ``type``, so a frame that does not name a
known type is refused before anything reads its payload. ``seq`` is monotonic
from 1 within its own direction and never restarts on reconnect: it is the
sender's own position in its own stream, which is what lets a cumulative ``ack``
prune a buffer without either side agreeing on a per-message id.

``death`` and ``refresh`` are C4's pair and travel in opposite directions: the
game reports a body that fell, and the oracle answers -- once it has written the
replacement -- by naming the floor whose document has moved.

``downed`` and ``panel_resolved`` are the downed state's pair (D-DOWNED): a body
whose HP reached zero, and each panel option it then took and what paid for it
(D-SACRIFICE, RFC 0007 S1). The death that ends
that state is the ordinary ``death`` frame -- D-DEATH moved its trigger, not its
shape, until RFC 0007 S2 gave it an optional kept skill and RFC 0011
made that ``kept_skills`` -- so the pair tells the oracle nothing ``death``
already told it, and carries no option of its own.

``death`` and ``panel_resolved`` are also the two frames the oracle dedups by a
replay key, so both may carry the sending game process's ``epoch`` (#335): the
game's ``seq`` restarts at 1 with its process, and the epoch is what keeps a
restarted process's frame from being mistaken for a resend.

``returned`` is a run's other ending (D-RETURN, RFC 0008): a body that walked
back up and ended its run alive. It is ``death`` without a ``killer``, and
carries the same optional ``epoch``.

``run_ended`` closes a run however it ends (RFC 0010): the run the
game named on its ``hello``, ``death`` or ``returned``, the deepest floor any
of its bodies reached, and the bodies it held. Its ``epoch`` is required, not
optional as on ``death``: the game buffers the frame and resends the identical
one. The oracle's own ``abandoned`` close never travels.

``offer_request``, ``offer`` and ``offer_choice`` are the level-up trio: the game
asks, the oracle answers with what it invented, and the game names what the
player took. The oracle's answer rides a later frame rather than the request's
own reply, because inventing a skill is a model call and nothing on this link
waits on one (D-SPLIT).

``offer_status`` rides the same level-up wait in the oracle-to-game direction only
(RFC 0012 S5): while the game waits on an offer it reports the stage that offer has
reached and, once a generation has finished, the oracle's rolling observed latency.
It is presentation only; nothing on this link waits on it, and a game that never
receives one behaves as it did before.

``world_shaped`` reports the cells one ``shape`` effect wrote on a floor (RFC 0012
proposal), game-to-oracle only. It is not an Event -- an Event is one resolved
verb use and carries a ``verb`` -- so it never reaches credit or motif
detection; the oracle folds it into the run's record as a bounded count (RFC 0012 proposal D-LEAN).
Only a ``shape`` effect emits it; ambient seeding does not. Nothing emits it
yet (B9 is the first emitter).

``hello`` may carry ``capabilities``, what its sender can read (RFC 0012
proposal): the game lists ``shape_effect``, ``mined_motif`` and
``skill_proficiency``, and the oracle ``world_shaped``. The game writes ``world_shaped`` only to an oracle that listed
it, and the oracle sends a ``grant`` or ``offer`` whose skill carries a
``shape`` only to a game that listed ``shape_effect``
(``api/link_capabilities.py``). A ``grant`` may carry ``motif``, the document of
a mined trigger, to a game that listed ``mined_motif``. A ``refresh`` may
carry ``skills``, the proficiency of the skills its ``actor`` holds (#784), to
a game that listed ``skill_proficiency``.

``grant_report`` says what the game did with one ``grant`` (#786),
game-to-oracle only: ``applied`` or ``refused``, with a closed ``reason``
exactly when refused. Only a game whose ``hello`` listed ``grant_report``
sends one, and for that game an ``ack`` never makes a grant delivered; only an
``applied`` report does (``services/link_service.py``).
"""

from __future__ import annotations

from typing import Annotated, Literal, get_args

from pydantic import Field, TypeAdapter, field_validator, model_validator
from pydantic_core import PydanticCustomError

from isekai_oracle.contract.backlash import Backlash
from isekai_oracle.contract.common import (
    ContractModel,
    DamageType,
    DownedOption,
    NonEmptyStr,
    Outcome,
    PaidWith,
    Percent,
    Verb,
)
from isekai_oracle.contract.event import Event
from isekai_oracle.contract.floor import PERSONA_TEXT_MAX_LEN
from isekai_oracle.contract.motif import Motif
from isekai_oracle.contract.skill import Skill

Seq = Annotated[int, Field(ge=1)]


MAX_HELLO_ACTORS = 8
MAX_KEPT_SKILLS = 5
MAX_ACCOUNT_TEXT_LEN = 600

KEPT_SKILLS_FIELD = "kept_skills"
BOUGHT_SLOT_FIELD = "bought_slot"
SLOTS_FIELD = "slots"
SLOTS_HELD_FIELD = "held"
SLOTS_UNLOCKED_FIELD = "unlocked"
SLOTS_NEXT_PRICE_FIELD = "next_price"
SKILLS_FIELD = "skills"
SKILLS_DUPLICATE_ID = "skills_duplicate_id"
"""The pydantic error type a ``refresh`` raises when its ``skills`` names one skill id twice (#784).

JSON Schema's ``uniqueItems`` compares whole objects, so it cannot say this;
the schema states the rule in its description and both validators enforce it.
"""

Capability = Literal["shape_effect", "world_shaped", "mined_motif", "skill_proficiency", "grant_report"]
"""One thing a side of the link can read, advertised on its ``hello`` (RFC 0012 proposal).

``shape_effect``: a ``grant`` or ``offer`` whose skill carries a ``shape``; the
game lists it. ``world_shaped``: the ``world_shaped`` frame; the oracle lists
it. ``mined_motif``: a ``grant`` carrying ``motif``, the document of a mined
trigger; the game lists it. ``skill_proficiency``: a ``refresh`` carrying
``skills``; the game lists it. ``grant_report``: the game will send a
``grant_report`` for every ``grant`` it is sent (#786); the game lists it, and
it names what a side sends rather than what it reads. Closed, so a new member
is itself a reader-first change.
"""
CAPABILITIES: tuple[Capability, ...] = get_args(Capability)
CAPABILITY_SHAPE_EFFECT: Capability = "shape_effect"
CAPABILITY_WORLD_SHAPED: Capability = "world_shaped"
CAPABILITY_MINED_MOTIF: Capability = "mined_motif"
CAPABILITY_SKILL_PROFICIENCY: Capability = "skill_proficiency"
CAPABILITY_GRANT_REPORT: Capability = "grant_report"

CAPABILITIES_NULL = "capabilities_null"
"""The pydantic error type an explicit ``capabilities: null`` raises."""
CAPABILITIES_NOT_A_LIST = "capabilities_not_a_list"
"""The pydantic error type a ``capabilities`` that is not an array raises."""
CAPABILITIES_EMPTY = "capabilities_empty"
"""The pydantic error type an empty ``capabilities`` raises: absent is the only way to advertise nothing."""
CAPABILITY_UNKNOWN = "capability_unknown"
"""The pydantic error type a member outside the closed enum raises, a non-string member included."""
CAPABILITY_DUPLICATE = "capability_duplicate"
"""The pydantic error type a repeated member raises."""
CAPABILITY_ERROR_TYPES: frozenset[str] = frozenset(
    {CAPABILITIES_NULL, CAPABILITIES_NOT_A_LIST, CAPABILITIES_EMPTY, CAPABILITY_UNKNOWN, CAPABILITY_DUPLICATE}
)
"""The pydantic error types a ``hello.capabilities`` raises, one per case.

Each message is a fixed sentence and never repeats the peer's value, since the
link logs the first error's message when it closes on a frame.
"""


def check_capabilities(value: object) -> object:
    """``hello.capabilities`` before it is typed: one distinct error type per way it can be wrong.

    Checked in order -- null, not a list, empty, a member outside the enum (a
    non-string included), a repeat -- so each refusal names one case. The
    list comes back unchanged, so the order the sender listed survives.
    """
    if value is None:
        raise PydanticCustomError(
            CAPABILITIES_NULL, "capabilities must be omitted, not null: absent advertises nothing"
        )
    if not isinstance(value, list):
        raise PydanticCustomError(CAPABILITIES_NOT_A_LIST, "capabilities must be a list of capability names")
    if not value:
        raise PydanticCustomError(
            CAPABILITIES_EMPTY, "capabilities must name at least one capability: omit it to advertise nothing"
        )
    if any(not isinstance(member, str) or member not in CAPABILITIES for member in value):
        raise PydanticCustomError(
            CAPABILITY_UNKNOWN,
            "capabilities may name only shape_effect, world_shaped, mined_motif, skill_proficiency and grant_report",
        )
    if len(set(value)) != len(value):
        raise PydanticCustomError(CAPABILITY_DUPLICATE, "capabilities must not repeat a capability")
    return value


class Taunt(ContractModel):
    """One model-written line from the boss below (D-TAUNT, RFC 0008).

    Fired once per body per run, when floor five's bravest are bested.
    ``actor`` is the body it belongs to; ``floor`` is the floor the taunt fired
    on, always 5; ``boss_name`` is the speaking boss's name, a pure function of
    ``(seed, floor)``; ``text`` is the recorded line itself, bounded the way a
    persona's own text is.

    Fired state is tracked against the actor rather than the run -- the taunt
    re-arms when the body's run ends by ``death`` or ``returned``. A run is
    named on the wire by ``hello.run`` and closed by ``run_ended`` (RFC 0010);
    which record the taunt's fired state keys on is unchanged by that.
    """

    actor: NonEmptyStr
    floor: Annotated[int, Field(ge=0)]
    boss_name: NonEmptyStr
    text: Annotated[str, Field(min_length=1, max_length=PERSONA_TEXT_MAX_LEN)]


class Account(ContractModel):
    """The account of the stair above, one paragraph (RFC 0010).

    ``rotation`` is the turn of the wheel it was written at; 0 is the shipped
    paragraph, written before any turn. ``text`` is the paragraph itself. It is
    never a card and it gates nothing.
    """

    rotation: Annotated[int, Field(ge=0)]
    text: Annotated[str, Field(min_length=1, max_length=MAX_ACCOUNT_TEXT_LEN)]


class HelloPayload(ContractModel):
    """``last_ack`` is the highest seq the sender has applied from the *other* direction.

    ``actors`` names the bodies the connecting client hosts, which is what
    scopes the oracle's resend of persisted growth on a reconnect. Absent and
    empty are one answer -- "send me no growth" -- so they collapse to one
    Python value here, the way ``Event.skills_fired`` already does. A listen
    server naming three bodies gets three bodies' growth and nothing else; the
    oracle never scans for who might be interested. Capped at
    ``MAX_HELLO_ACTORS``, a listen server's practical body count -- each named
    actor costs about 3 queries on hello, so the worst case stays around 24.

    ``actors`` also scopes the resend of undelivered grants on a hello, and
    which actors a ``last_ack`` (or an ``ack`` frame) can release; the outbound
    seq is one counter shared by every socket, so a watermark settles only the
    bodies its sender hosts (#849). That rule is not in the wire shape. A hello
    that names no actors resends no grants. A grant that was never dispatched
    also rides its body's next event reply; one that was dispatched and not
    acked is not resent by an event reply, so it waits for the next hello that
    names the body.

    ``taunts`` carries the taunt fired for each actor this run (D-TAUNT). It
    collapses absent and empty into one value for ``actors``'s reason: both
    mean no taunt has fired.

    ``run`` names the run the connecting game is in (RFC 0010), a
    non-empty id the contract promises nothing more about; ``account`` is the
    world's one paragraph, served to the game on hello. Unlike ``actors`` and
    ``taunts``, neither collapses to a value: both are optional and never
    null, and absent means a game from before the field, or an oracle that sent
    none.

    ``capabilities`` lists what the sender can read (RFC 0012 proposal): the
    game lists ``shape_effect`` and ``mined_motif``, the oracle ``world_shaped``. Optional and never
    null like ``run``, and it does not collapse either: absent advertises
    nothing and an empty list is refused, so there is one spelling of "none".
    Each refusal draws its own error type (``CAPABILITY_ERROR_TYPES``). The
    oracle answers with its own only when the game's hello carried the field
    (``api/link_capabilities.py``).
    """

    world: NonEmptyStr
    last_ack: Annotated[int, Field(ge=0)]
    actors: Annotated[list[NonEmptyStr], Field(max_length=MAX_HELLO_ACTORS)] = Field(default_factory=list)
    taunts: list[Taunt] = Field(default_factory=list)
    run: NonEmptyStr | None = None
    account: Account | None = None
    capabilities: list[Capability] | None = None

    @field_validator("capabilities", mode="before")
    @classmethod
    def _capabilities_are_well_formed(cls, value: object) -> object:
        """The schema's null, type, ``minItems``, enum and ``uniqueItems`` rules, each with its own code."""
        return check_capabilities(value)

    @field_validator("run", "account", mode="before")
    @classmethod
    def _run_or_account_is_absent_not_null(cls, value: object) -> object:
        """The schema has no null branch for either; ``Vitals.calm_bonus``'s reason, and its fix."""
        if value is None:
            msg = "run and account must be omitted, not null: absent means none was sent"
            raise ValueError(msg)
        return value


class AckPayload(ContractModel):
    """A cumulative watermark, not a single message id: everything at or below ``seq`` has been received,
    not necessarily applied. A frame the receiver refused is covered by a later ack too; a game that
    declared ``grant_report`` says per grant whether it applied it (#786).
    """

    seq: Seq


GRANT_MOTIF_ID_MISMATCH = "grant_motif_id_mismatch"
"""The pydantic error type a ``grant`` raises when its ``motif.id`` is not its ``skill.trigger``."""


class GrantPayload(ContractModel):
    """``Skill`` carries no actor of its own, so the envelope supplies it (A1).

    ``motif`` is the document of the skill's trigger when that trigger is a
    model-mined motif (an id beginning ``mined:``), so a game that has never
    seen the motif can evaluate it (D-PREDICT). Optional, and never null: absent
    means the trigger is a shipped motif, or the oracle could not resolve the
    mined one, or the game did not list ``mined_motif`` on its ``hello``. Its
    ``id`` equals ``skill.trigger``, which JSON Schema cannot say, so the model
    refuses a mismatch (``GRANT_MOTIF_ID_MISMATCH``).
    """

    actor: NonEmptyStr
    skill: Skill
    motif: Motif | None = None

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
        return self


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


class MeditatePayload(ContractModel):
    """A player meditated at a checkpoint they had already recorded (#143, D-MEDITATE).

    Their exhaustion is cleared to a depth: ``exhaustion_cleared`` reports how
    much, ``exhaustion_residue`` what remained -- today that depth is always a
    full clear, but this shape does not assume so.

    Narrower than a death on purpose: nothing is attributed, so there is no
    counterpart to ``killer``. Reported so the oracle can credit calm from it
    (D-CALM); it feeds no motif.
    """

    actor: NonEmptyStr
    floor: Annotated[int, Field(ge=0)]
    t_ms: Annotated[int, Field(ge=0)]
    exhaustion_cleared: Percent
    exhaustion_residue: Percent


class DownedPayload(ContractModel):
    """A body's HP reached zero and it is downed rather than dead (D-DOWNED, RFC 0006 S2).

    ``downed_by`` is whoever emptied its HP, or the body's own id when the harm
    was its own -- a bodily-harm bleed, whose killer D-BLEED already records as
    self. There is no ``killer`` here, because a downed body has not been
    killed; the death that may end this state is the ordinary ``DeathMessage``
    (which may name ``kept_skills``, RFC 0011, but nothing about
    this state), and its ``killer`` is this frame's ``downed_by``. Nothing on the
    wire enforces that pairing -- a contract judges one frame at a time -- so
    the linkage is stream order plus ``actor``, kept by the game.

    ``hp_max`` is the ceiling at the moment of entry, in HP points, before any
    panel option has spent from it. Zero is legal: a body may enter downed with
    no ceiling left, and what is then payable belongs to the game's rules, not
    to this shape.

    ``downing_ordinal`` is which of this body's downings in the current run this
    one is, counting from 1 (D-RATCHET, RFC 0007 S1). It is optional: absent
    means the game did not count, as one from before RFC 0007 does not, so its
    frames keep validating.
    """

    actor: NonEmptyStr
    floor: Annotated[int, Field(ge=0)]
    downed_by: NonEmptyStr
    hp_max: Annotated[float, Field(ge=0)]
    t_ms: Annotated[int, Field(ge=0)]
    downing_ordinal: Annotated[int, Field(ge=1)] | None = None

    @field_validator("downing_ordinal", mode="before")
    @classmethod
    def _ordinal_is_absent_not_null(cls, value: object) -> object:
        """The schema has no null branch; ``Vitals.calm_bonus``'s reason, and its fix."""
        if value is None:
            msg = "downing_ordinal must be omitted, not null: absent means the game did not count"
            raise ValueError(msg)
        return value


class PanelResolvedPayload(ContractModel):
    """One panel option a downed body took, what paid for it, and what it cost (D-DOWNED, D-SACRIFICE).

    ``outcome`` is the resolver's verdict on that one option and nothing more:
    it makes no claim about whether the body stays downed or leaves downed, and
    it is neither a recovery signal nor a credit.

    ``paid_with`` names what paid (RFC 0007 S1): absent means the ceiling, the
    only payer a game from before RFC 0007 has, so its frames keep validating.
    ``skill_id`` names the skill that gave up proficiency, and is present
    exactly when ``paid_with`` is ``skill`` -- the same "one implies the other"
    shape ``OfferChoicePayload`` holds, refused either way round.

    ``cost`` is the amount paid in the payer's own units: HP points off the
    ``hp_max`` ceiling (never off the current pool, which is already 0),
    proficiency points off the named skill, or a count of scars, one per
    option. It may be 0 -- ``let_go`` pays nothing -- and it is tied to no
    particular ``outcome``: a failed option is paid for like any other.
    ``hp_max`` is the ceiling *after* that spend, where ``DownedPayload``'s is
    the ceiling at entry. Neither the prices nor the ceiling at which nothing is
    payable is fixed here, and nothing can check that ``hp_max`` fell by
    ``cost`` from the frame before, because that is a claim about two frames.

    When no option is payable no panel opens and no frame of this kind is sent:
    the next frame is a ``death`` (D-DEATH), not another option.

    ``epoch`` names the sending game process's own link epoch, for
    ``DeathPayload.epoch``'s reason (#335). It is independent of who paid, so
    it has its own validator rather than joining the payer's.
    """

    actor: NonEmptyStr
    floor: Annotated[int, Field(ge=0)]
    option: DownedOption
    outcome: Outcome
    cost: Annotated[float, Field(ge=0)]
    hp_max: Annotated[float, Field(ge=0)]
    t_ms: Annotated[int, Field(ge=0)]
    paid_with: PaidWith | None = None
    skill_id: NonEmptyStr | None = None
    epoch: NonEmptyStr | None = None

    @field_validator("paid_with", "skill_id", mode="before")
    @classmethod
    def _payer_is_absent_not_null(cls, value: object) -> object:
        """The schema has no null branch for either; ``Vitals.calm_bonus``'s reason, and its fix."""
        if value is None:
            msg = "paid_with and skill_id must be omitted, not null: absent means the ceiling paid"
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

    @model_validator(mode="after")
    def _skill_id_rides_a_skill_payment(self) -> PanelResolvedPayload:
        if (self.paid_with is PaidWith.SKILL) != (self.skill_id is not None):
            msg = "skill_id names the skill that paid, exactly when paid_with is skill"
            raise ValueError(msg)
        return self


class ReturnedPayload(ContractModel):
    """A body walked back up out of the Descent and ended its run alive (D-RETURN, RFC 0008).

    A return is a death without the ledger prune: everything the oracle owns
    for the body survives, and everything the run owns resets with the next
    start. ``actor`` is the returning body's own id. ``deepest_floor`` is the deepest
    floor this body reached before turning back -- the surface's per-body
    record (D-SCOPE) that the rumor pool reads. ``epoch`` names the sending
    game process's own link epoch (#335), identical in purpose and
    null-handling to ``DeathPayload.epoch``: absent means a game from before
    #335, and it is never null.
    """

    actor: NonEmptyStr
    deepest_floor: Annotated[int, Field(ge=0)]
    epoch: NonEmptyStr | None = None

    @field_validator("epoch", mode="before")
    @classmethod
    def _epoch_is_absent_not_null(cls, value: object) -> object:
        """The schema has no null branch; ``Vitals.calm_bonus``'s reason, and its fix."""
        if value is None:
            msg = "epoch must be omitted, not null: absent means a game from before #335"
            raise ValueError(msg)
        return value


RunEndReason = Literal["death", "returned"]
"""How a run ended on the wire. The oracle's own ``abandoned`` close never travels."""

OfferStatusState = Literal["queued", "thinking", "validating"]
"""The stage an in-flight offer's generation has reached. An answered offer has none."""


class RunEndedPayload(ContractModel):
    """A run is over (RFC 0010).

    ``run`` is the id the game named on its ``hello``. ``reason`` is ``death``
    -- every body dead and none returned -- or ``returned``: a run must close
    however it ends, so both travel, and only ``death`` turns the wheel.
    ``deepest_floor`` is the deepest floor any of the run's bodies reached, and
    ``actors`` names the bodies the run held, at most ``MAX_HELLO_ACTORS`` as on
    ``hello``. ``epoch`` names the sending game process's own link epoch (#335)
    and, unlike ``DeathPayload.epoch``, is required: the game buffers this frame
    and resends the identical one.
    """

    run: NonEmptyStr
    reason: RunEndReason
    deepest_floor: Annotated[int, Field(ge=0)]
    actors: Annotated[list[NonEmptyStr], Field(min_length=1, max_length=MAX_HELLO_ACTORS)]
    epoch: NonEmptyStr


class WorldShapedPayload(ContractModel):
    """A ``shape`` effect wrote cells on a floor (RFC 0012 proposal). Game-to-oracle only, and not an Event.

    ``actor`` is the body whose effect it was. ``floor`` is the floor index the
    caster stands on, as the other floor-scoped frames use it. ``damage_type`` is
    the type the effect carried. ``cell_count`` is the count of cells actually
    written, after any cap and after a failed roll, 0 legal, and not an attempted
    or requested count; it has no maximum. ``t_ticks`` is in the same unit as an
    Event's ``t_ticks``. ``epoch`` names the sending game process's own link epoch
    (#335), identical in purpose and null-handling to ``DeathPayload.epoch``:
    absent means a game from before #335, and it is never null.

    The integers are lax on purpose, unlike the oracle-written shape effect's:
    the game's ``ContractChecks.is_integer`` accepts ``5.0``, and a strict field
    here would turn a game-side float into a 1008 close and a replay loop.
    """

    actor: NonEmptyStr
    floor: Annotated[int, Field(ge=0)]
    damage_type: DamageType
    cell_count: Annotated[int, Field(ge=0)]
    t_ticks: Annotated[int, Field(ge=0)]
    epoch: NonEmptyStr | None = None

    @field_validator("epoch", mode="before")
    @classmethod
    def _epoch_is_absent_not_null(cls, value: object) -> object:
        """The schema has no null branch; ``Vitals.calm_bonus``'s reason, and its fix."""
        if value is None:
            msg = "epoch must be omitted, not null: absent means a game from before #335"
            raise ValueError(msg)
        return value


GrantReportOutcome = Literal["applied", "refused"]
"""What the game did with one ``grant`` (#786): it holds the skill, or it does not."""
GRANT_REPORT_OUTCOMES: tuple[GrantReportOutcome, ...] = get_args(GrantReportOutcome)
GRANT_REPORT_APPLIED: GrantReportOutcome = "applied"
GRANT_REPORT_REFUSED: GrantReportOutcome = "refused"
GrantReportReason = Literal["frame_invalid", "apply_failed", "motif_refused"]
"""Why the game refused one ``grant`` (#786): the frame, the apply, or the grant's mined motif document."""
GRANT_REPORT_REASONS: tuple[GrantReportReason, ...] = get_args(GrantReportReason)
GRANT_REPORT_REASON_MISSING = "grant_report_reason_missing"
"""The pydantic error type a ``refused`` ``grant_report`` without a ``reason`` raises."""
GRANT_REPORT_REASON_UNEXPECTED = "grant_report_reason_unexpected"
"""The pydantic error type an ``applied`` ``grant_report`` carrying a ``reason`` raises."""


class GrantReportPayload(ContractModel):
    """A game's report of what it did with one ``grant`` frame (#786). Game-to-oracle only, and not an Event.

    ``actor``, ``skill_id`` and ``grant_seq`` name the grant: its actor, its
    ``payload.skill.id`` and the oracle's own outbound ``seq`` of the grant
    frame, named ``grant_seq`` because ``ack.payload.seq`` already means a
    cumulative watermark. ``outcome`` is ``applied`` when the game holds the
    skill after the call (a resend of a held skill included) and ``refused``
    otherwise. ``reason`` is present exactly when ``outcome`` is ``refused``,
    and never null: ``frame_invalid`` (the frame failed the game's validation),
    ``apply_failed`` (defensive: the frame validated but the skill is not held)
    or ``motif_refused`` (the skill applied but the game refused its mined motif
    document). JSON Schema states the rule with ``if``/``then``/``else``; this
    model raises ``GRANT_REPORT_REASON_MISSING`` and
    ``GRANT_REPORT_REASON_UNEXPECTED``.

    ``grant_seq`` is lax on purpose, as ``WorldShapedPayload``'s integers are:
    the game's ``ContractChecks.is_integer`` accepts ``5.0``.
    """

    actor: NonEmptyStr
    skill_id: NonEmptyStr
    grant_seq: Seq
    outcome: GrantReportOutcome
    reason: GrantReportReason | None = None

    @field_validator("reason", mode="before")
    @classmethod
    def _reason_is_absent_not_null(cls, value: object) -> object:
        """The schema has no null branch; ``Vitals.calm_bonus``'s reason, and its fix."""
        if value is None:
            msg = "reason must be omitted, not null: absent means the grant applied"
            raise ValueError(msg)
        return value

    @model_validator(mode="after")
    def _reason_is_exactly_on_a_refusal(self) -> GrantReportPayload:
        if self.outcome == GRANT_REPORT_REFUSED and self.reason is None:
            raise PydanticCustomError(GRANT_REPORT_REASON_MISSING, "a refused grant_report must carry a reason")
        if self.outcome == GRANT_REPORT_APPLIED and self.reason is not None:
            raise PydanticCustomError(GRANT_REPORT_REASON_UNEXPECTED, "an applied grant_report carries no reason")
        return self


class Vitals(ContractModel):
    """What the credit engine has grown the player's pools to (D-VITALS).

    Bonuses over the starting numbers rather than totals: the game owns the
    base, so a total would be the oracle's opinion of a number it does not
    hold. The three pool bonuses travel together even when only one moved -- a
    payload that reported only the changed pool would leave the game unable to
    tell a zero bonus from an unreported one. ``calm_bonus`` (D-CALM) is the one
    optional figure: a bonus over the base meditation depth, so absent and 0.0
    both mean the base depth and never zero depth.
    """

    hp_max_bonus: Annotated[float, Field(ge=0)]
    will_max_bonus: Annotated[float, Field(ge=0)]
    mana_max_bonus: Annotated[float, Field(ge=0)]
    calm_bonus: Annotated[float, Field(ge=0)] | None = None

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


class RefreshPayload(ContractModel):
    """The named floor's document has moved; re-fetch it (C4).

    Carries no diff about the floor on purpose: the game already tracks which
    personas it has spawned, so a re-read is both simpler than a patch and
    idempotent under the link's at-least-once delivery.

    ``vitals``, ``verbs``, ``attributes``, ``backlashes``, ``slots`` and
    ``skills`` are not floor state and so are not re-fetchable: they are what
    the credit engine has grown on the player, a backlash that has befallen
    them, the slots they hold (RFC 0011), or the proficiency of the skills they
    hold (#784), which no document the game could ask for would carry. All six
    are absent on a refresh that carries no growth, which is every refresh the
    floor path sends.

    ``actor`` says whose growth it is, and is required whenever any of those
    six is present -- the same reason ``grant`` carries one. A floor is a
    place and needs no owner, but a listen server can hold several player
    bodies, so growth that named none would be applied to a guess.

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
    backlashes: list[Backlash] | None = None
    taunts: list[Taunt] | None = None
    slots: Slots | None = None
    skills: Annotated[list[SkillProficiency], Field(min_length=1)] | None = None

    @field_validator("actor", mode="before")
    @classmethod
    def _actor_is_absent_not_null(cls, value: object) -> object:
        """The schema has no null branch; ``Vitals.calm_bonus``'s reason, and its fix."""
        if value is None:
            msg = "actor must be omitted, not null: absent means a refresh carrying no growth"
            raise ValueError(msg)
        return value

    @field_validator("vitals", "verbs", "attributes", "backlashes", SLOTS_FIELD, SKILLS_FIELD, "taunts", mode="before")
    @classmethod
    def _growth_is_absent_not_null(cls, value: object) -> object:
        """The schema has no null branch for any of the seven; ``Vitals.calm_bonus``'s reason, and its fix.

        ``taunts`` shares the refusal but not ``_growth_requires_actor`` below:
        a taunt names its own body.
        """
        if value is None:
            msg = (
                "vitals, verbs, attributes, backlashes, slots, skills and taunts must be omitted, not null: "
                "absent means this refresh carries none of them"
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
        growth = (self.vitals, self.verbs, self.attributes, self.backlashes, self.slots, self.skills)
        if any(field is not None for field in growth) and self.actor is None:
            msg = (
                "a refresh carrying vitals, verbs, attributes, backlashes, slots or skills "
                "names the actor they grew on"
            )
            raise ValueError(msg)
        return self


MAX_OFFER_CANDIDATES = 3
MAX_OFFER_STATUS_LATENCY_MS = 600_000
"""The ceiling on ``offer_status.latency_ms``: the game's ``MAX_LISTENING_WAIT_S`` (600 s), in milliseconds."""


class OfferRequestPayload(ContractModel):
    """The actor reached ``level`` and wants candidates to pick from.

    ``offer_id`` is the game's own id for this level-up rather than one the
    oracle mints: the game has to be able to name the request again in an
    ``offer_choice`` sent over a connection that may not be the one that asked.
    ``prefetch`` says the ask went out ahead of the menu opening, so a slow
    answer costs the player no waiting.
    """

    actor: NonEmptyStr
    level: Annotated[int, Field(ge=1)]
    offer_id: NonEmptyStr
    prefetch: bool


class OfferPayload(ContractModel):
    """What one ``offer_request`` produced, at most three candidates.

    ``exhausted`` is true exactly when there are none. An empty offer is a real
    answer -- the oracle looked and had nothing to invent from, or the deadline
    passed with nothing validated -- and the game's own canned fallback owns
    that case, so it must be distinguishable from a frame that never arrived.
    """

    offer_id: NonEmptyStr
    candidates: Annotated[list[Skill], Field(max_length=MAX_OFFER_CANDIDATES)]
    exhausted: bool

    @model_validator(mode="after")
    def _exhausted_means_empty(self) -> OfferPayload:
        if self.exhausted != (not self.candidates):
            msg = "exhausted is true exactly when candidates is empty"
            raise ValueError(msg)
        return self


class OfferChoicePayload(ContractModel):
    """Exactly one outcome for an offer: the skill taken, or a decline.

    Both set, or neither, leaves no way to say whether the ledger should gain a
    skill -- the same "exactly one" shape ``CallProvenance`` holds over its
    provenance parents, and for the same reason: the ambiguity is unresolvable
    downstream, so it is refused at the boundary.
    """

    offer_id: NonEmptyStr
    skill_id: NonEmptyStr | None = None
    declined: bool = False

    @field_validator("skill_id", mode="before")
    @classmethod
    def _skill_id_is_absent_not_null(cls, value: object) -> object:
        """The schema has no null branch; ``Vitals.calm_bonus``'s reason, and its fix."""
        if value is None:
            msg = "skill_id must be omitted, not null: name it or set declined"
            raise ValueError(msg)
        return value

    @model_validator(mode="after")
    def _exactly_one_outcome(self) -> OfferChoicePayload:
        if (self.skill_id is not None) == self.declined:
            msg = "an offer_choice names either skill_id or declined, never both and never neither"
            raise ValueError(msg)
        return self


class OfferStatusPayload(ContractModel):
    """Where one offer stands while the game waits for it (RFC 0012 S5).

    ``offer_id`` names the offer the game asked for with ``offer_request``, and
    ``state`` is ``queued``, ``thinking`` or ``validating``; there is no terminal
    state, because the answer is the ``offer`` frame itself. ``latency_ms`` is the
    oracle's bounded, rolling observed latency of finished generations, in whole
    milliseconds: a world-level figure, not this offer's own elapsed time, so it may
    ride any state. It is at most ``MAX_OFFER_STATUS_LATENCY_MS``, the game's own cap
    on how long a menu listens in milliseconds, and a figure beyond it carries no
    meaning to the game. It is absent until a generation has finished, and never null.
    It is presentation only: no gameplay decision reads it (D-WALL). Oracle-to-game only.
    """

    offer_id: NonEmptyStr
    state: OfferStatusState
    latency_ms: Annotated[int, Field(strict=True, ge=0, le=MAX_OFFER_STATUS_LATENCY_MS)] | None = None

    @field_validator("latency_ms", mode="before")
    @classmethod
    def _latency_is_absent_not_null(cls, value: object) -> object:
        """The schema has no null branch; ``Vitals.calm_bonus``'s reason, and its fix."""
        if value is None:
            msg = "latency_ms must be omitted, not null: absent means no generation has finished yet"
            raise ValueError(msg)
        return value


class HelloMessage(ContractModel):
    type: Literal["hello"]
    seq: Seq
    payload: HelloPayload


class EventMessage(ContractModel):
    type: Literal["event"]
    seq: Seq
    payload: Event


class AckMessage(ContractModel):
    type: Literal["ack"]
    seq: Seq
    payload: AckPayload


class GrantMessage(ContractModel):
    type: Literal["grant"]
    seq: Seq
    payload: GrantPayload


class DeathMessage(ContractModel):
    type: Literal["death"]
    seq: Seq
    payload: DeathPayload


class MeditateMessage(ContractModel):
    type: Literal["meditate"]
    seq: Seq
    payload: MeditatePayload


class RefreshMessage(ContractModel):
    type: Literal["refresh"]
    seq: Seq
    payload: RefreshPayload


class OfferRequestMessage(ContractModel):
    type: Literal["offer_request"]
    seq: Seq
    payload: OfferRequestPayload


class OfferMessage(ContractModel):
    type: Literal["offer"]
    seq: Seq
    payload: OfferPayload


class OfferChoiceMessage(ContractModel):
    type: Literal["offer_choice"]
    seq: Seq
    payload: OfferChoicePayload


class OfferStatusMessage(ContractModel):
    type: Literal["offer_status"]
    seq: Seq
    payload: OfferStatusPayload


class DownedMessage(ContractModel):
    type: Literal["downed"]
    seq: Seq
    payload: DownedPayload


class PanelResolvedMessage(ContractModel):
    type: Literal["panel_resolved"]
    seq: Seq
    payload: PanelResolvedPayload


class ReturnedMessage(ContractModel):
    type: Literal["returned"]
    seq: Seq
    payload: ReturnedPayload


class RunEndedMessage(ContractModel):
    type: Literal["run_ended"]
    seq: Seq
    payload: RunEndedPayload


class WorldShapedMessage(ContractModel):
    type: Literal["world_shaped"]
    seq: Seq
    payload: WorldShapedPayload


class GrantReportMessage(ContractModel):
    type: Literal["grant_report"]
    seq: Seq
    payload: GrantReportPayload


LinkMessage = Annotated[
    HelloMessage
    | EventMessage
    | AckMessage
    | GrantMessage
    | DeathMessage
    | MeditateMessage
    | RefreshMessage
    | OfferRequestMessage
    | OfferMessage
    | OfferChoiceMessage
    | OfferStatusMessage
    | DownedMessage
    | PanelResolvedMessage
    | ReturnedMessage
    | RunEndedMessage
    | WorldShapedMessage
    | GrantReportMessage,
    Field(discriminator="type"),
]

LINK_MESSAGE_ADAPTER: TypeAdapter[LinkMessage] = TypeAdapter(LinkMessage)
