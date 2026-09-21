"""The one raw WebSocket between the game and the oracle (RFC 0001 C1, D-LINK).

World-scoped and tenant-exempt for the same reason the floor routes are: the
Godot client presents no user or tenant identity, so the shared secret in
``X-Isekai-Token`` stands in front of it instead
(``core.auth.require_isekai_token``, the same dependency both floor routes
use). None of the HTTP middleware runs here at all -- a ``BaseHTTPMiddleware``
passes a non-http scope straight through -- which is why the world check below
is written out rather than inherited from anywhere.

Twelve frame types and no more (``contract/schema/link_message.json``):
``hello``, ``event``, ``ack``, ``grant``, ``death``, ``meditate``,
``refresh``, ``offer_request``, ``offer``, ``offer_choice``, ``downed`` and
``panel_resolved``. A frame
outside that grammar closes the socket rather than being skipped: the game's own
``EventSink`` refuses an off-contract event at the moment it is submitted, and
the link answers drift just as loudly. Closing is cheap here because the game
already treats a lost socket as the ordinary case and reconnects with backoff.
"""

from __future__ import annotations

import logging
import time
from typing import Any

from fastapi import APIRouter, WebSocket, WebSocketDisconnect
from pydantic import ValidationError
from sqlalchemy.ext.asyncio import AsyncSession

from isekai_oracle.contract.link_message import (
    LINK_MESSAGE_ADAPTER,
    AckMessage,
    DeathMessage,
    DownedMessage,
    EventMessage,
    HelloMessage,
    LinkMessage,
    MeditateMessage,
    OfferChoiceMessage,
    OfferRequestMessage,
    PanelResolvedMessage,
)
from isekai_oracle.contract.skill import Skill
from isekai_oracle.core.auth import IsekaiTokenDep
from isekai_oracle.core.config import settings
from isekai_oracle.core.logging import get_logging_context
from isekai_oracle.core.metrics import link_event_roundtrip_ms, link_events_total
from isekai_oracle.db.session import SessionDep
from isekai_oracle.services import backfill_service, credit_service, link_service, offer_service, stream_service

LOGGER = logging.getLogger(__name__)

router = APIRouter(tags=["link"])

MALFORMED_FRAME_CLOSE_CODE = 1008
"""RFC 6455's policy violation. A frame off the contract is a policy problem, not a server error."""

UNKNOWN_WORLD_CLOSE_CODE = 1008
"""v0.1.0 serves exactly one world, so any other name is a client bug, not an empty result."""

MS_PER_SECOND = 1000.0


class _Connection:
    """One socket's inbound watermark, so the ack and the reply hello agree.

    The watermark advances on every accepted frame rather than only on events:
    it names how far the oracle has read this direction's stream, which is what
    lets the game prune a control frame it would otherwise buffer forever.
    """

    def __init__(self, websocket: WebSocket, world: str) -> None:
        self._websocket = websocket
        self._world = world
        self.inbound_watermark = 0

    async def send(self, message_type: str, payload: dict[str, Any]) -> int:
        seq = link_service.next_seq()
        await self._websocket.send_json({"type": message_type, "seq": seq, "payload": payload})
        return seq

    async def send_grants(self, grants: list[tuple[str, Skill]]) -> None:
        for actor, skill in grants:
            document = skill.model_dump(mode="json", by_alias=True)
            seq = await self.send("grant", {"actor": actor, "skill": document})
            link_service.record_dispatch(actor, seq, skill.id)
            # The tree viewer is told here rather than in record_dispatch,
            # which is handed a skill id and never the document a viewer has
            # to draw. Deliberately not gated on the game acking the frame:
            # the two consumers are independent, and a viewer waiting on the
            # game's ack would go blank whenever the game was offline.
            #
            # An evolution (non-empty lineage) is excluded: invention/service.py's
            # _grant already broadcasts it as "evolution" the moment it commits,
            # and this dispatch loop has no dispatched-once guard of its own for
            # that broadcast -- link_service._grants() carries no generation
            # filter, so a still-undelivered evolution reaches send_grants like
            # any other grant. Re-broadcasting it here would draw the same skill
            # twice under two different event names.
            if not skill.lineage:
                stream_service.broadcast(actor, "grant", {"actor": actor, "skill": document})

    async def send_refreshes(self, session: AsyncSession) -> None:
        """Hand over every floor whose document has moved, and every body that grew.

        Nothing on this link is ever pushed unsolicited -- ``_dispatch`` only
        ever replies -- so a refresh rides the next inbound frame's reply, the
        same way an undelivered grant does. Unlike a grant it is not tracked for
        acknowledgement: re-reading a floor is idempotent, so a refresh lost to
        a dying socket costs one stale floor until the next backfill, where
        keeping it would resend the same frame on every frame forever.

        The second loop is the live half of vitals delivery (A2). Read straight
        through rather than queued, the way ``send_grants`` reads a grant: the
        credit is already committed by the time the due-set names an actor, so
        there is nothing to wait for. Losing one of these to a dying socket
        costs nothing either -- vitals are an absolute value, so the next frame
        supersedes it and the next ``hello`` reconstructs it from Postgres.
        """
        for floor in link_service.take_refreshes():
            await self.send("refresh", {"floor": floor})
        for actor in link_service.take_actor_growth():
            await self._send_actor_growth(session, actor)

    async def send_hello_vitals(self, session: AsyncSession, actors: list[str]) -> None:
        """Resend persisted growth for exactly the bodies this client says it hosts.

        The durable half of vitals delivery, and the reason the in-memory
        due-set above is allowed to be disposable: a restart or a dropped socket
        loses the flag, not the growth, and the next reconnect reads the figure
        back out of Postgres.

        Scoped by the client's own ``hello.actors`` list and by nothing else --
        never a scan of every credited actor. Hostiles mint a fresh id per spawn
        and earn these rows on a trigger as ordinary as taking a hit, so a scan
        would grow without bound and resend every husk ever survived. An empty
        list is a no-op loop, which is exactly today's behaviour until #186
        teaches the game to populate it.
        """
        for actor in actors:
            await self._send_actor_growth(session, actor)

    async def _send_actor_growth(self, session: AsyncSession, actor: str) -> None:
        """One body's grown pools, verb modifiers and attributes, or nothing if it has grown none."""
        vitals = await credit_service.get_vitals(session, actor)
        verbs = await credit_service.get_verb_modifiers(session, actor)
        attributes = await credit_service.get_attributes(session, actor)
        if vitals is None and verbs is None and attributes is None:
            return
        floor = await credit_service.get_last_seen_floor(session, actor)
        payload: dict[str, Any] = {"floor": floor, "actor": actor}
        if vitals is not None:
            payload["vitals"] = vitals.model_dump(mode="json")
        if verbs is not None:
            payload["verbs"] = {verb.value: modifier.model_dump(mode="json") for verb, modifier in verbs.items()}
        if attributes is not None:
            payload["attributes"] = attributes.model_dump(mode="json")
        await self.send("refresh", payload)

    async def send_offers(self) -> None:
        """Hand over every level-up offer whose collection has finished (#141).

        Same shape as a refresh and for the same reason: collection ends in a
        background task, so the answer rides the next inbound frame's reply
        rather than being pushed. Untracked for acknowledgement too -- an offer
        the player never saw is one the game re-requests.
        """
        for ready in link_service.take_ready_offers():
            await self.send(
                "offer",
                {
                    "offer_id": ready.offer_id,
                    "candidates": [skill.model_dump(mode="json", by_alias=True) for skill in ready.candidates],
                    "exhausted": ready.exhausted,
                },
            )


@router.websocket("/worlds/{world}/link")
async def link(websocket: WebSocket, world: str, session: SessionDep, _token: IsekaiTokenDep) -> None:
    """Carry events up and grants back down for the lifetime of one connection."""
    if world != settings.world_id:
        LOGGER.warning("link_unknown_world", extra={**get_logging_context(), "world": world})
        await websocket.close(code=UNKNOWN_WORLD_CLOSE_CODE, reason="unknown world")
        return

    await websocket.accept()
    connection = _Connection(websocket, world)
    try:
        while True:
            raw = await websocket.receive_text()
            received_at = time.monotonic()
            try:
                message = LINK_MESSAGE_ADAPTER.validate_json(raw)
            except ValidationError as exc:
                LOGGER.warning(
                    "link_frame_rejected",
                    extra={**get_logging_context(), "world": world, "error": str(exc.errors()[0]["msg"])},
                )
                await websocket.close(code=MALFORMED_FRAME_CLOSE_CODE, reason="off-contract frame")
                return
            connection.inbound_watermark = max(connection.inbound_watermark, message.seq)
            await _dispatch(connection, session, world, message, received_at)
    except WebSocketDisconnect:
        LOGGER.info("link_disconnected", extra={**get_logging_context(), "world": world})


async def _dispatch(
    connection: _Connection, session: SessionDep, world: str, message: LinkMessage, received_at: float
) -> None:
    """Route one accepted frame. Every branch is a whole exchange, not a step of one."""
    if isinstance(message, EventMessage):
        grants = await link_service.ingest_events(session, [message.payload])
        link_events_total.labels(world=world).inc()
        link_event_roundtrip_ms.labels(world=world).observe((time.monotonic() - received_at) * MS_PER_SECOND)
        await connection.send("ack", {"seq": connection.inbound_watermark})
        await connection.send_grants(grants)
        await connection.send_refreshes(session)
        await connection.send_offers()
        return

    if isinstance(message, DeathMessage):
        # Acked like an event and logged nowhere here: what happened to the job
        # this schedules is `backfill_service`'s own accounting, the same
        # division `invention/service.py` keeps between `enqueue` and `_work`.
        await backfill_service.schedule_backfill(session, world, message.payload)
        await connection.send("ack", {"seq": connection.inbound_watermark})
        return

    if isinstance(message, HelloMessage):
        # The game's own receive_frame() treats hello/ack symmetrically as an
        # ack; the oracle must too, or a grant dispatched between hellos never
        # leaves `pending` until the connection drops and reopens (Risk-1).
        link_service.apply_ack(message.payload.last_ack)
        await connection.send("hello", {"world": world, "last_ack": connection.inbound_watermark})
        actors = await link_service.actors_with_undelivered_grants(session)
        await connection.send_grants(await link_service.undelivered_grants(session, actors))
        await connection.send_hello_vitals(session, message.payload.actors)
        await connection.send_refreshes(session)
        await connection.send_offers()
        return

    if isinstance(message, AckMessage):
        link_service.apply_ack(message.payload.seq)
        return

    if isinstance(message, OfferRequestMessage | OfferChoiceMessage):
        await _dispatch_offer(connection, session, message)
        return

    if isinstance(message, MeditateMessage | DownedMessage | PanelResolvedMessage):
        await _dispatch_report(connection, world, message)
        return

    # A grant, a refresh and an offer only ever flow oracle-to-game. A game that sends one
    # is confused rather than hostile, and dropping it costs the connection
    # nothing -- closing would take the fight down over a frame nobody needed.
    LOGGER.warning(
        "link_unexpected_frame",
        extra={**get_logging_context(), "world": world, "frame_type": message.type},
    )


async def _dispatch_report(
    connection: _Connection, world: str, message: MeditateMessage | DownedMessage | PanelResolvedMessage
) -> None:
    """The three frames the oracle is merely told about: a meditation, a downing, a panel resolution.

    Baseline world events only (#143, RFC 0006 S2). The oracle is told they
    happened so a later ticket can read them -- the same division death and
    backfill keep between "the frame landed" and "what happens next" -- and
    acts on none of them here. Nothing is persisted and nothing is broadcast;
    credit and persistence for the downed state belong to a later oracle
    ticket, and healing-as-skill was never this route's business.

    Split off ``_dispatch`` the way ``_dispatch_offer`` was, and for the same
    reason: six branches there already sit at the return-count gate, so a
    seventh would have to be paid for somewhere.
    """
    event_name: str
    fields: dict[str, Any]
    if isinstance(message, MeditateMessage):
        event_name = "link_meditate_reported"
        fields = {"actor": message.payload.actor, "floor": message.payload.floor}
    elif isinstance(message, DownedMessage):
        event_name = "link_downed_reported"
        fields = {
            "actor": message.payload.actor,
            "floor": message.payload.floor,
            "downed_by": message.payload.downed_by,
            "hp_max": message.payload.hp_max,
        }
    else:
        event_name = "link_panel_resolved_reported"
        fields = {
            "actor": message.payload.actor,
            "floor": message.payload.floor,
            # The plain string, not the StrEnum member: a log consumer reading
            # `DownedOption.STRUGGLE` off this record would be reading Python.
            "option": message.payload.option.value,
            "outcome": message.payload.outcome.value,
            "cost": message.payload.cost,
            "hp_max": message.payload.hp_max,
        }
    LOGGER.info(event_name, extra={**get_logging_context(), "world": world, **fields})
    await connection.send("ack", {"seq": connection.inbound_watermark})


async def _dispatch_offer(
    connection: _Connection, session: SessionDep, message: OfferRequestMessage | OfferChoiceMessage
) -> None:
    """The level-up pair (#141). Split off ``_dispatch`` only to keep its branch count under the gate."""
    if isinstance(message, OfferRequestMessage):
        # Acked before the candidates exist, and deliberately: inventing three
        # skills is three model calls, and this socket carries the whole fight.
        # `request_offer` only enqueues and starts a watcher; the answer rides a
        # later frame through `send_offers`, the way a refresh does.
        await connection.send("ack", {"seq": connection.inbound_watermark})
        await offer_service.request_offer(
            session,
            actor=message.payload.actor,
            level=message.payload.level,
            offer_id=message.payload.offer_id,
            prefetch=message.payload.prefetch,
        )
    else:
        # The chosen skill is not dispatched here: it is an ordinary
        # `GrantedSkill` row from the moment it commits, so the next `event` or
        # `hello` carries it through the same undelivered-grant path every other
        # grant takes. A second dispatch route for one skill is a second place
        # the ack bookkeeping could disagree with itself.
        await connection.send("ack", {"seq": connection.inbound_watermark})
        await offer_service.resolve_offer_choice(
            session,
            offer_id=message.payload.offer_id,
            skill_id=message.payload.skill_id,
            declined=message.payload.declined,
        )
    await connection.send_refreshes(session)
    await connection.send_offers()
