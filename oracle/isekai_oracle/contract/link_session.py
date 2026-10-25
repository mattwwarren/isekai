"""The link's handshake: ``hello``, ``ack`` and the per-stream ``seq`` (RFC 0001 C1)."""

from __future__ import annotations

from typing import Annotated

from pydantic import Field, field_validator

from isekai_oracle.contract.common import ContractModel, NonEmptyStr
from isekai_oracle.contract.floor import PERSONA_TEXT_MAX_LEN
from isekai_oracle.contract.link_capability import Capability, check_capabilities

Seq = Annotated[int, Field(ge=1)]


MAX_HELLO_ACTORS = 8
MAX_ACCOUNT_TEXT_LEN = 600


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
