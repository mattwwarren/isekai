"""The six frames the game and the oracle exchange over the link (RFC 0001 C1, C4).

One envelope shape, discriminated on ``type``, so a frame that does not name a
known type is refused before anything reads its payload. ``seq`` is monotonic
from 1 within its own direction and never restarts on reconnect: it is the
sender's own position in its own stream, which is what lets a cumulative ``ack``
prune a buffer without either side agreeing on a per-message id.

``death`` and ``refresh`` are C4's pair and travel in opposite directions: the
game reports a body that fell, and the oracle answers -- once it has written the
replacement -- by naming the floor whose document has moved.
"""

from __future__ import annotations

from typing import Annotated, Literal

from pydantic import Field, TypeAdapter

from isekai_oracle.contract.common import ContractModel, NonEmptyStr
from isekai_oracle.contract.event import Event
from isekai_oracle.contract.skill import Skill

Seq = Annotated[int, Field(ge=1)]


class HelloPayload(ContractModel):
    """``last_ack`` is the highest seq the sender has applied from the *other* direction."""

    world: NonEmptyStr
    last_ack: Annotated[int, Field(ge=0)]


class AckPayload(ContractModel):
    """A cumulative watermark, not a single message id: everything at or below ``seq`` is applied."""

    seq: Seq


class GrantPayload(ContractModel):
    """``Skill`` carries no actor of its own, so the envelope supplies it (A1)."""

    actor: NonEmptyStr
    skill: Skill


class DeathPayload(ContractModel):
    """A body on the floor fell (C4).

    ``actor`` is the dying body's own id. Only a persona-backed one is worth
    reporting -- an anonymous body has no persona for the oracle to replace --
    but the filter lives in ``domain.social.persona_id_from_actor`` rather than
    here, because a wire shape has no business knowing how an id is built.
    """

    actor: NonEmptyStr
    floor: Annotated[int, Field(ge=0)]
    killer: NonEmptyStr
    t_ms: Annotated[int, Field(ge=0)]


class RefreshPayload(ContractModel):
    """The named floor's document has moved; re-fetch it (C4).

    Carries no diff on purpose: the game already tracks which personas it has
    spawned, so a re-read is both simpler than a patch and idempotent under the
    link's at-least-once delivery.
    """

    floor: Annotated[int, Field(ge=0)]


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


class RefreshMessage(ContractModel):
    type: Literal["refresh"]
    seq: Seq
    payload: RefreshPayload


LinkMessage = Annotated[
    HelloMessage | EventMessage | AckMessage | GrantMessage | DeathMessage | RefreshMessage,
    Field(discriminator="type"),
]

LINK_MESSAGE_ADAPTER: TypeAdapter[LinkMessage] = TypeAdapter(LinkMessage)
