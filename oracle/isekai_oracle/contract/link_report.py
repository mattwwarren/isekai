"""What the game reports beyond events: meditations, the downed state, a run's endings, shaping and grant reports.

``downed`` and ``panel_resolved`` are the downed state's pair (D-DOWNED): a body
whose HP reached zero, and each panel option it then took and what paid for it
(D-SACRIFICE, RFC 0007 S1). The death that ends
that state is the ordinary ``death`` frame -- D-DEATH moved its trigger, not its
shape, until RFC 0007 S2 gave it an optional kept skill and RFC 0011
made that ``kept_skills`` -- so the pair tells the oracle nothing ``death``
already told it, and carries no option of its own.

``returned`` is a run's other ending (D-RETURN, RFC 0008): a body that walked
back up and ended its run alive. It is ``death`` without a ``killer``, and
carries the same optional ``epoch``.

``run_ended`` closes a run however it ends (RFC 0010): the run the
game named on its ``hello``, ``death`` or ``returned``, the deepest floor any
of its bodies reached, and the bodies it held. Its ``epoch`` is required, not
optional as on ``death``: the game buffers the frame and resends the identical
one. The oracle's own ``abandoned`` close never travels.

``world_shaped`` reports the cells one ``shape`` effect wrote on a floor (RFC 0012
proposal), game-to-oracle only. It is not an Event -- an Event is one resolved
verb use and carries a ``verb`` -- so it never reaches credit or motif
detection; the oracle folds it into the run's record as a bounded count (RFC 0012 proposal D-LEAN).
Only a ``shape`` effect emits it; ambient seeding does not. Nothing emits it
yet (B9 is the first emitter).

``grant_report`` says what the game did with one ``grant`` (#786),
game-to-oracle only: ``applied`` or ``refused``, with a closed ``reason``
exactly when refused. Only a game whose ``hello`` listed ``grant_report``
sends one, and for that game an ``ack`` never makes a grant delivered; only an
``applied`` report does (``services/link_service.py``).
"""

from __future__ import annotations

from typing import Annotated, Literal, get_args

from pydantic import Field, field_validator, model_validator
from pydantic_core import PydanticCustomError

from isekai_oracle.contract.common import (
    ContractModel,
    DamageType,
    DownedOption,
    NonEmptyStr,
    Outcome,
    PaidWith,
    Percent,
)
from isekai_oracle.contract.link_session import MAX_HELLO_ACTORS, Seq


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
