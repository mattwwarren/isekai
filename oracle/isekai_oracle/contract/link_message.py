"""The eighteen frames the game and the oracle exchange over the link (RFC 0001 C1, C4).

One envelope shape, discriminated on ``type``, so a frame that does not name a
known type is refused before anything reads its payload. ``seq`` is monotonic
from 1 within its own direction and never restarts on reconnect: it is the
sender's own position in its own stream, which is what lets a cumulative ``ack``
prune a buffer without either side agreeing on a per-message id.

``death`` and ``refresh`` are C4's pair and travel in opposite directions: the
game reports a body that fell, and the oracle answers -- once it has written the
replacement -- by naming the floor whose document has moved.

Each frame's payload lives in its family's module: ``link_session`` (``hello``,
``ack``), ``link_death``, ``link_report`` (what the game reports), ``link_growth``
(``grant``, ``refresh``) and ``link_offer``; ``link_capability`` holds what a
``hello`` may advertise. This module keeps only the envelope and the union, one
to one with ``contract/schema/link_message.json``.
"""

from __future__ import annotations

from typing import Annotated, Literal

from pydantic import Field, TypeAdapter

from isekai_oracle.contract.common import ContractModel
from isekai_oracle.contract.event import Event
from isekai_oracle.contract.link_death import DeathPayload
from isekai_oracle.contract.link_growth import GrantPayload, RefreshPayload
from isekai_oracle.contract.link_offer import OfferChoicePayload, OfferPayload, OfferRequestPayload, OfferStatusPayload
from isekai_oracle.contract.link_placed import PlacementPayload
from isekai_oracle.contract.link_report import (
    DownedPayload,
    GrantReportPayload,
    MeditatePayload,
    PanelResolvedPayload,
    ReturnedPayload,
    RunEndedPayload,
    WorldShapedPayload,
)
from isekai_oracle.contract.link_session import AckPayload, HelloPayload, Seq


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


class PlacementMessage(ContractModel):
    type: Literal["placement"]
    seq: Seq
    payload: PlacementPayload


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
    | GrantReportMessage
    | PlacementMessage,
    Field(discriminator="type"),
]

LINK_MESSAGE_ADAPTER: TypeAdapter[LinkMessage] = TypeAdapter(LinkMessage)
