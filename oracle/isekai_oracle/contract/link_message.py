"""The four frames the game and the oracle exchange over the link (RFC 0001 C1).

One envelope shape, discriminated on ``type``, so a frame that does not name a
known type is refused before anything reads its payload. ``seq`` is monotonic
from 1 within its own direction and never restarts on reconnect: it is the
sender's own position in its own stream, which is what lets a cumulative ``ack``
prune a buffer without either side agreeing on a per-message id.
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


LinkMessage = Annotated[
    HelloMessage | EventMessage | AckMessage | GrantMessage,
    Field(discriminator="type"),
]

LINK_MESSAGE_ADAPTER: TypeAdapter[LinkMessage] = TypeAdapter(LinkMessage)
