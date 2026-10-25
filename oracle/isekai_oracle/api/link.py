"""The one raw WebSocket between the game and the oracle (RFC 0001 C1, D-LINK).

World-scoped and tenant-exempt for the same reason the floor routes are: the
Godot client presents no user or tenant identity, so the shared secret in
``X-Isekai-Token`` stands in front of it instead
(``core.auth.require_isekai_token``, the same dependency both floor routes
use). None of the HTTP middleware runs here at all -- a ``BaseHTTPMiddleware``
passes a non-http scope straight through -- which is why the world check below
is written out rather than inherited from anywhere.

Seventeen frame types and no more (``contract/schema/link_message.json``):
``hello``, ``event``, ``ack``, ``grant``, ``death``, ``meditate``,
``refresh``, ``offer_request``, ``offer``, ``offer_choice``, ``offer_status``,
``downed``, ``panel_resolved``, ``returned``, ``run_ended``,
``world_shaped`` and ``grant_report``. A frame
outside that grammar closes the socket rather than being skipped: the game's own
``EventSink`` refuses an off-contract event at the moment it is submitted, and
the link answers drift just as loudly. Closing is cheap here because the game
already treats a lost socket as the ordinary case and reconnects with backoff.
"""

from __future__ import annotations

import json
import logging
import time
from collections.abc import Sequence
from typing import Any

from fastapi import APIRouter, WebSocket, WebSocketDisconnect
from pydantic import ValidationError
from sqlalchemy.ext.asyncio import AsyncSession

from isekai_oracle.api.link_capabilities import GameCapabilities
from isekai_oracle.contract.link_message import (
    KEPT_SKILLS_FIELD,
    LINK_MESSAGE_ADAPTER,
    AckMessage,
    DeathMessage,
    DownedMessage,
    EventMessage,
    GrantReportMessage,
    HelloMessage,
    LinkMessage,
    MeditateMessage,
    OfferChoiceMessage,
    OfferRequestMessage,
    PanelResolvedMessage,
    ReturnedMessage,
    RunEndedMessage,
    Slots,
    WorldShapedMessage,
)
from isekai_oracle.core.auth import IsekaiTokenDep
from isekai_oracle.core.config import settings
from isekai_oracle.core.logging import get_logging_context
from isekai_oracle.core.metrics import link_event_roundtrip_ms, link_events_total
from isekai_oracle.db.session import SessionDep
from isekai_oracle.domain import social
from isekai_oracle.domain.skill_progress import SLOT_MAX, slot_price
from isekai_oracle.floors import turn
from isekai_oracle.motifs.export import motif_document
from isekai_oracle.services import (
    backfill_service,
    body_service,
    credit_service,
    link_service,
    offer_service,
    run_service,
    skill_service,
    stream_service,
    taunt_service,
    teaching_service,
)
from isekai_oracle.services.link_service import DispatchInfo, OwedGrant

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

    It also holds the ``(actor, floor)`` pairs this socket has already spent a
    meditation on, the fallback bound when no run is open -- see
    :meth:`claim_meditation`.

    ``run_id`` is the run the latest hello named, kept for the disconnect log
    and nothing else: a run is found by world and body, never by connection
    (``run_service``'s routing), so nothing reads this for correctness.

    It also remembers the last ``offer_status`` it sent per in-flight offer, so
    a status goes out once per change rather than once per poll -- see
    :meth:`send_offer_statuses`.

    ``capabilities`` is what this socket's game declared it can read on its
    latest hello (RFC 0012 proposal): every grant and offer it is sent passes
    through it, so a skill carrying a ``shape`` reaches only a game that
    declared ``shape_effect`` (``api/link_capabilities.py``), and a refresh's
    ``skills`` (#784) only a game that declared ``skill_proficiency``.

    The actors it hosts also scope grants (#849): a grant is dispatched only for
    a hosted actor, the ``hello`` resend covers only them, and an ack or a
    ``hello``'s ``last_ack`` settles only them.
    """

    def __init__(self, websocket: WebSocket, world: str) -> None:
        self._websocket = websocket
        self._world = world
        self.capabilities = GameCapabilities(world)
        self.inbound_watermark = 0
        # The fail-open fallback bound, consulted only when no run can be named.
        self._meditated: set[tuple[str, int]] = set()
        self._actors: set[str] = set()
        self._hello_actors: frozenset[str] = frozenset()
        # The last (state, latency_ms) each in-flight offer's status carried on this socket (#687).
        self._status_sent: dict[str, tuple[str, int | None]] = {}
        self.run_id: str | None = None

    def declare_actors(self, actors: list[str]) -> None:
        """Record the actors this socket hosts, as declared by its latest hello."""
        self._actors = set(actors)
        self._hello_actors = frozenset(actors)

    def observe_actor(self, actor: str) -> None:
        """Associate a reported actor until hello supplies the client's durable list."""
        self._actors.add(actor)

    def hosts(self, actor: str) -> bool:
        """Whether this socket hosts ``actor``: named by its latest hello, or observed sending since."""
        return actor in self._actors

    async def claim_meditation(self, session: AsyncSession, actor: str, floor: int) -> bool:
        """Whether this is the first meditation for ``(actor, floor)`` in the actor's run.

        The whole of RFC 0006 A1's throttle, and the only idempotency a
        ``meditate`` frame has: the frame carries no event id. It bounds calm
        credit to once per body per floor per run, the way
        ``RunState.record_defeat`` bounds defeat XP.

        Keyed on ``(world, run, actor, floor)`` in the ``ingested_event``
        ledger, so the bound survives a reconnect (#283; RFC 0010 D-RUN). The ``meditate`` frame
        names no run and the game's ``LinkBuffer`` replays an unacked frame
        ahead of the reconnect's own hello, so the run is found by actor
        (``run_service.open_run_for_actor``), never from this connection. A new
        descent is a different run id and credits again. The claim is one
        ``INSERT ... ON CONFLICT DO NOTHING``, so two sockets racing one key
        cannot both win, and it is committed before this returns: the link
        session is connection-lived and must not idle in a transaction.

        With no run to key on -- none open, or the answer ambiguous because a
        newer open run names no bodies (R4) -- the bound falls back to the
        per-socket ``(actor, floor)`` set, exactly as it was before this
        existed, and claims nothing in the ledger. That set is consulted only
        on the fallback branch: a socket can span runs (the game names a new run
        on a reused socket), so asking it first would refuse a new descent.

        Best-effort in both directions, and fail-open where it can be. A player
        id can change across reconnects (``player:<peer_id>``; a listen host is
        always ``player:1``; #503, #499; R5), so a changed id is a different key
        and credits once; it can never refuse a first credit. A new run's
        ``meditate`` frame landing ahead of that run's own hello would key to the
        stale open run and be refused; the game sends its hello first, so that is
        not expected. If the answer flips from ambiguous to a run after a hello
        names the actor, that one pair can credit once more under the new key.

        The claim commits ahead of ``credit_service.credit_meditation``, which
        commits separately. If that credit raises, the credit is lost and the
        claim stays: fail-closed, one credit lost and never doubled (R3).
        """
        run = await run_service.open_run_for_actor(session, self._world, actor)
        if run is None:
            pair = (actor, floor)
            first = pair not in self._meditated
            self._meditated.add(pair)
        else:
            key = _replay_key("meditate", self._world, run, actor, floor)
            claimed = await credit_service._claim_events(session, {key})
            first = claimed[key]
        await session.commit()
        return first

    async def send(self, message_type: str, payload: dict[str, Any]) -> int:
        seq = link_service.next_seq()
        await self._websocket.send_json({"type": message_type, "seq": seq, "payload": payload})
        return seq

    async def send_grants(self, grants: Sequence[OwedGrant], *, at_hello: bool = False) -> None:
        # A grant for an actor this socket does not host is never dispatched: the
        # outbound seq is shared by every socket, so it would be recorded as
        # pending against a connection that cannot ack it (#849). Every caller
        # already scopes by hosting; this is the choke point that keeps it so.
        hosted: list[OwedGrant] = []
        for grant in grants:
            if grant.actor in self._actors:
                hosted.append(grant)
                continue
            LOGGER.warning(
                "link_grant_unhosted_withheld",
                extra={
                    **get_logging_context(),
                    "world": self._world,
                    "actor": grant.actor,
                    "skill_id": grant.skill.id,
                },
            )
        # A grant this game cannot read is withheld before it is dispatched, so
        # it is never recorded as pending and the next send re-evaluates it.
        for grant in self.capabilities.filter_grants(hosted):
            actor, skill = grant.actor, grant.skill
            # After both gates and right before the send, because the check has
            # side effects (#786): it can flag the item unreported, or mark it
            # undeliverable, log and count, which only a grant about to go out may.
            if not link_service.grant_send_allowed(actor, skill.id, grant.degraded):
                continue
            document = skill.model_dump(mode="json", by_alias=True)
            payload: dict[str, Any] = {"actor": actor, "skill": document}
            # Only a grant the filter left its document carries the key (#781):
            # absent, never null, for a shipped trigger or a game that cannot read it.
            if grant.motif is not None:
                payload["motif"] = motif_document(grant.motif)
            seq = await self.send("grant", payload)
            # Counted only after the frame was written. ``hosts`` is redundant
            # after the hosted filter above (#849) and stays as a cheap guard, so
            # the cap counts only dispatches to a socket that can answer (#786).
            link_service.record_dispatch(
                actor,
                seq,
                skill.id,
                DispatchInfo(
                    degraded=grant.degraded,
                    awaiting_report=self.capabilities.reports_grants(),
                    hello_attempt=at_hello and self.hosts(actor),
                ),
            )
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

    async def send_undispatched_grants(self, session: AsyncSession) -> None:
        """Hand over the grants no frame has carried yet, for the actors this socket hosts (#614).

        Why it exists: a level-up pick's ``GrantedSkill`` is committed inside
        the ``offer_choice`` dispatch itself, and the menu waits on it while the
        game sends nothing, so the reply to the pick is the only frame the grant
        can ride before ``GRANT_TIMEOUT_MS`` runs out. Scoped by this socket's
        hosted actors the way ``send_offers`` is (#613): an ``offer_choice`` names
        no actor, and another socket's grant is left for that socket's ``hello``.
        Goes through ``send_grants``, so it is dispatched once and confirmed only
        by an ack, exactly like every other grant.
        """
        await self.send_grants(await link_service.undispatched_grants(session, self._actors))

    async def send_undelivered_grants(self, session: AsyncSession) -> None:
        """Resend every grant no ack has covered, for the actors this socket hosts (#849).

        The ``hello`` twin of ``send_undispatched_grants``: it also resends a grant
        that was dispatched and never acked, which is what a reconnect needs. Scoped
        by hosting, so a ``hello`` naming no actors resends nothing. The one caller
        that passes ``at_hello``, so these are the dispatches the per-item cap
        counts (#786).
        """
        await self.send_grants(await link_service.undelivered_grants(session, self._actors), at_hello=True)

    async def send_refreshes(self, session: AsyncSession) -> list[str]:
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

        The skills push (#784) is claimed alongside, scoped to this socket's
        hosted actors like the taunts, never drained for everyone the way
        growth is. A growth actor also owed a skills push gets one merged
        frame; every other one owed a push gets a skills-only frame.

        Returns the actors whose growth refresh the drain handed over, so a
        caller that also sends a direct refresh can skip a repeat of one.
        """
        for floor in link_service.take_refreshes():
            await self.send("refresh", {"floor": floor})
        growth = link_service.take_actor_growth()
        # An event can observe an actor before this socket has received a
        # hello. Read those owed rows only to emit the capability-withheld
        # lines; the immutable hello set below is the only delivery scope.
        for actor in set(link_service.actor_skills_due()).intersection(self._actors - self._hello_actors):
            await self._skills_payload(session, actor)
        skills_due = link_service.take_actor_skills_due(self._hello_actors)
        for actor in growth:
            await self.send_actor_growth(session, actor, None, skills=actor in skills_due)
        for actor in skills_due:
            if actor not in growth:
                await self.send_actor_skills(session, actor)
        for actor in link_service.take_actor_taunt_due(self._actors):
            await self.send_actor_taunt(session, actor)
        return growth

    async def send_actor_skills(self, session: AsyncSession, actor: str) -> None:
        """``actor``'s skills' proficiency on a refresh of its own, or nothing (#784).

        Nothing when the actor holds no skills or this socket's game did not
        declare ``skill_proficiency``. The actor must also be one declared by
        the latest hello, so an observed inbound frame cannot widen delivery.
        """
        if actor not in self._hello_actors:
            return
        skills = await self._skills_payload(session, actor)
        if not skills:
            return
        floor = await credit_service.get_last_seen_floor(session, actor)
        await self.send("refresh", {"floor": floor, "actor": actor, "skills": skills})

    async def _skills_payload(self, session: AsyncSession, actor: str) -> list[dict[str, Any]]:
        """``actor``'s skills as ``refresh.skills`` carries them, filtered by what this game declared (#784).

        The rows are read before the filter, so each skill withheld from a game
        that did not declare ``skill_proficiency`` is logged by id.
        """
        rows = await skill_service.proficiencies_for(session, actor)
        return [
            {"id": skill_id, "proficiency": proficiency}
            for skill_id, proficiency in self.capabilities.filter_proficiencies(actor, rows)
        ]

    async def send_actor_taunt(self, session: AsyncSession, actor: str) -> None:
        """The one live push of a taunt just stored for ``actor`` (D-TAUNT), or nothing.

        Read back off the row rather than carried in the due-set, so a taunt
        re-armed between being stored and being pushed -- the body's run ended
        in the meantime -- is not sent at all. Never resent from here: ``hello``
        is the only path that sends a stored taunt twice.
        """
        taunts = await taunt_service.stored_taunts(session, [actor])
        if not taunts:
            return
        floor = await credit_service.get_last_seen_floor(session, actor)
        await self.send("refresh", {"floor": floor, "taunts": [taunt.model_dump(mode="json") for taunt in taunts]})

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

        It is also the skills snapshot (#784): each named actor's current
        figures, for a game that declared ``skill_proficiency``.
        """
        for actor in actors:
            await self.send_actor_growth(session, actor, None, skills=True)

    async def send_actor_growth(
        self, session: AsyncSession, actor: str, floor: int | None, *, after_death: bool = False, skills: bool = False
    ) -> None:
        """One body's grown pools, verb modifiers, attributes and slots, or nothing if there is nothing to say.

        ``floor`` is what the frame names, for a caller that already knows which
        floor the growth happened on -- a meditation names its own, because the
        game acts on a refresh only when its floor is the one being played and
        D-ASCENT means deepest-ever is no longer that floor. ``None`` looks up
        the deepest-ever floor instead, which is what every event-driven,
        hello-driven, post-death, bravest-kill and talked-down-bravest frame wants. The lookup stays behind the
        early return, so a body with nothing to send still costs no extra floor
        query.

        A player's refresh also carries ``slots`` (RFC 0011 A2), read
        by ``body_service.peek_body``, which never inserts or commits. A growth
        refresh always carries it; with no growth it is sent alone only when it
        is not the default -- more than one slot held, or unlocked -- or when
        ``after_death`` says a player death just settled, which is how the game
        learns whether a purchase landed (#567): a refused one leaves ``held``
        where it was. A non-player never carries ``slots``.

        ``skills`` asks for the actor's skills' proficiency too (#784), only
        from the hello snapshot and a drain that owes the actor a skills push;
        no other caller reads the skill rows. It is sent even with nothing
        else grown, unless this game did not declare ``skill_proficiency``.
        """
        vitals = await credit_service.get_vitals(session, actor)
        verbs = await credit_service.get_verb_modifiers(session, actor)
        attributes = await credit_service.get_attributes(session, actor)
        slots = await _body_slots(session, actor)
        rows = await self._skills_payload(session, actor) if skills and actor in self._hello_actors else []
        grown = vitals is not None or verbs is not None or attributes is not None
        if not grown and not _slots_worth_sending(slots, after_death=after_death) and not rows:
            return
        if floor is None:
            floor = await credit_service.get_last_seen_floor(session, actor)
        payload: dict[str, Any] = {"floor": floor, "actor": actor}
        if vitals is not None:
            payload["vitals"] = vitals.model_dump(mode="json")
        if verbs is not None:
            payload["verbs"] = {verb.value: modifier.model_dump(mode="json") for verb, modifier in verbs.items()}
        if attributes is not None:
            payload["attributes"] = attributes.model_dump(mode="json")
        if slots is not None:
            payload["slots"] = slots.model_dump(mode="json")
        if rows:
            payload["skills"] = rows
        await self.send("refresh", payload)

    async def send_offers(self) -> None:
        """Hand over the finished level-up offers of the actors this socket hosts (#141).

        Same shape as a refresh and for the same reason: collection ends in a
        background task, so the answer rides the next inbound frame's reply
        rather than being pushed. A game waiting on an offer sends no event, so
        it polls with an ``ack`` and that ack is the frame the offer rides
        (#609). Untracked for acknowledgement too -- an offer the player never
        saw is one the game re-requests. An offer for an actor some other socket
        hosts is left where it is for that socket (#613).

        A candidate this socket's game cannot read is dropped from the frame
        (RFC 0012 proposal), and ``exhausted`` follows what is left: an offer
        with none left still goes out, exhausted, rather than hanging the menu.
        """
        for ready in link_service.take_ready_offers(self._actors):
            candidates, exhausted = self.capabilities.filter_candidates(ready.actor, ready.candidates)
            await self.send(
                "offer",
                {
                    "offer_id": ready.offer_id,
                    "candidates": [skill.model_dump(mode="json", by_alias=True) for skill in candidates],
                    "exhausted": exhausted,
                },
            )

    async def send_offer_statuses(self) -> None:
        """Tell the game where each offer it is still waiting on stands (#687, RFC 0012 A10).

        Rides the same poll ``ack`` an offer does, after the offer drain, so an
        offer just answered sends its ``offer`` and no status. Scoped by this
        socket's hosted actors the way ``send_offers`` is (#613).

        Sent only when an offer's ``(state, latency_ms)`` differs from the last
        one this socket sent for it. The game acks every frame that is not an
        ``ack``, and that ack is a poll too, so answering every poll would
        bounce a status and its ack back and forth at round-trip speed.

        Presentation only, so it can never cost the link: a failure reading or
        sending skips the frame with one warning and the connection carries on.
        A disconnect is still a disconnect.
        """
        try:
            reports = await offer_service.offer_statuses(self._actors)
            reported = {report.offer_id for report in reports}
            self._status_sent = {
                offer_id: sent for offer_id, sent in self._status_sent.items() if offer_id in reported
            }
            for report in reports:
                sent = (report.state, report.latency_ms)
                if self._status_sent.get(report.offer_id) == sent:
                    continue
                payload: dict[str, Any] = {"offer_id": report.offer_id, "state": report.state}
                # Absent until a generation has finished, never null (the contract has no null branch).
                if report.latency_ms is not None:
                    payload["latency_ms"] = report.latency_ms
                await self.send("offer_status", payload)
                self._status_sent[report.offer_id] = sent
        except WebSocketDisconnect:
            raise
        except Exception:
            LOGGER.warning(
                "link_offer_status_skipped", exc_info=True, extra={**get_logging_context(), "world": self._world}
            )


async def _body_slots(session: AsyncSession, actor: str) -> Slots | None:
    """A player's slots as the refresh carries them, or ``None`` for an actor with no body.

    ``next_price`` is ``slot_price(held)`` whether or not the body is unlocked
    (the contract calls it meaningful only once it is), and ``0.0`` once the
    body holds ``SLOT_MAX``: there is nothing left to buy.
    """
    if not body_service.has_body(actor):
        return None
    body = await body_service.peek_body(session, actor)
    next_price = slot_price(body.slots) if body.slots < SLOT_MAX else 0.0
    return Slots(held=body.slots, unlocked=body.bested_bravest, next_price=next_price)


def _slots_worth_sending(slots: Slots | None, *, after_death: bool) -> bool:
    """Whether ``slots`` goes out on a refresh with no growth: after a death, or when it is not the default."""
    if slots is None:
        return False
    return after_death or slots.held > body_service.DEFAULT_SLOTS or slots.unlocked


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
        bound = {} if connection.run_id is None else {"run": connection.run_id}
        LOGGER.info("link_disconnected", extra={**get_logging_context(), "world": world, **bound})


def _replay_key(kind: str, world: str, *parts: object) -> str:
    """Build a replay key that can't alias across fields.

    A colon-joined key is ambiguous: actor ids themselves carry colons
    (``player:...``, ``persona:...``), so two different frames can join into
    the same string. ``json.dumps`` of the field list has no such collision --
    each field stays a distinct array element (codex review #319 round 2).
    """
    return json.dumps([kind, world, *parts])


def _epoch_parts(epoch: str | None) -> tuple[str, ...]:
    """The frame's own game-process epoch as trailing replay-key parts, or none at all (#335).

    Absent adds nothing, so a frame from a game before #335 keeps the exact key
    it always had. Read off the frame's payload and nothing else: never off the
    connection or a hello, because the game's ``LinkBuffer`` replays an unacked
    frame ahead of the reconnect's own hello, and a key that depended on which
    of the two landed first would not match its own resend.
    """
    return () if epoch is None else (epoch,)


async def _dispatch(
    connection: _Connection, session: SessionDep, world: str, message: LinkMessage, received_at: float
) -> None:
    """Route one accepted frame. Every branch is a whole exchange, not a step of one."""
    if isinstance(message, EventMessage):
        connection.observe_actor(message.payload.actor)
        grants = await link_service.ingest_events(session, [message.payload])
        await taunt_service.schedule_taunt_for_besting(session, world, message.payload)
        link_events_total.labels(world=world).inc()
        link_event_roundtrip_ms.labels(world=world).observe((time.monotonic() - received_at) * MS_PER_SECOND)
        await connection.send("ack", {"seq": connection.inbound_watermark})
        await connection.send_grants(grants)
        refreshed = await connection.send_refreshes(session)
        await _refresh_after_bravest_besting(connection, session, message, refreshed)
        await connection.send_offers()
        return

    if isinstance(message, DeathMessage):
        await _dispatch_death(connection, session, world, message)
        return

    if isinstance(message, HelloMessage):
        await _dispatch_hello(connection, session, world, message)
        return

    if isinstance(message, AckMessage):
        link_service.apply_ack(message.payload.seq, connection._actors)
        # A game with a level-up menu listening sends nothing else, so the ack is
        # its poll for a ready offer (#609), and for where an unanswered one
        # stands (#687). Only offers and their statuses are drained here.
        await connection.send_offers()
        await connection.send_offer_statuses()
        return

    if isinstance(message, OfferRequestMessage | OfferChoiceMessage):
        await _dispatch_offer(connection, session, message)
        return

    if isinstance(
        message,
        MeditateMessage
        | DownedMessage
        | PanelResolvedMessage
        | ReturnedMessage
        | RunEndedMessage
        | WorldShapedMessage
        | GrantReportMessage,
    ):
        await _dispatch_report(connection, session, world, message)
        return

    # A grant, a refresh, an offer and an offer_status only ever flow oracle-to-game. A
    # game that sends one is confused rather than hostile, and dropping it costs the
    # connection nothing -- closing would take the fight down over a frame nobody needed.
    LOGGER.warning(
        "link_unexpected_frame",
        extra={**get_logging_context(), "world": world, "frame_type": message.type},
    )


async def _dispatch_hello(connection: _Connection, session: SessionDep, world: str, message: HelloMessage) -> None:
    """A hello opens or re-greets a connection: answer with the oracle's own, then resend what is owed.

    Split off ``_dispatch`` the way ``_dispatch_offer`` was, to keep its branch
    count under the gate.

    What the game can read (``capabilities``, RFC 0012 proposal) is declared
    before anything is sent, so the reply hello and the grant resend behind it
    both see this hello's answer. The reply lists the oracle's own
    capabilities only when this hello carried the field, so a game from before
    it gets the hello it always got.
    """
    # The game's own receive_frame() treats hello/ack symmetrically as an
    # ack; the oracle must too, or a grant dispatched between hellos never
    # leaves `pending` until the connection drops and reopens (Risk-1). The ack
    # is scoped to the actors this hello declares, so they are declared first.
    connection.declare_actors(message.payload.actors)
    link_service.apply_ack(message.payload.last_ack, connection._actors)
    connection.capabilities.declare(message.payload.capabilities)
    await _bind_run(connection, session, world, message)
    hello: dict[str, Any] = {"world": world, "last_ack": connection.inbound_watermark}
    # The resend path for a taunt (D-TAUNT), scoped to the bodies this
    # client names; absent rather than empty when none has fired.
    # Claim a pending live push for this matching connection so the same
    # row is not sent once in hello and once again in refresh.
    link_service.take_actor_taunt_due(connection._actors)
    # The same claim for a pending skills push (#784): the snapshot below sends
    # these actors' current figures, so the drain must not send them again.
    link_service.take_actor_skills_due(connection._hello_actors)
    taunts = await taunt_service.stored_taunts(session, message.payload.actors)
    if taunts:
        hello["taunts"] = [taunt.model_dump(mode="json") for taunt in taunts]
    # The account from above (RFC 0010 A4), always sent: its rotation is the
    # turn it was written at, 0 for the shipped paragraph, and a job still
    # asking shows as an older rotation rather than holding the hello.
    hello["account"] = (await turn.served_account(session, world)).model_dump(mode="json")
    # Absent rather than empty or null when the game sent none: absent advertises nothing.
    reply = connection.capabilities.reply()
    if reply is not None:
        hello["capabilities"] = reply
    await connection.send("hello", hello)
    await connection.send_undelivered_grants(session)
    await connection.send_hello_vitals(session, message.payload.actors)
    await connection.send_refreshes(session)
    await connection.send_offers()


async def _refresh_after_bravest_besting(
    connection: _Connection, session: SessionDep, message: EventMessage, refreshed: list[str]
) -> None:
    """Push the speaker's growth refresh when a bravest talked down has just unlocked its slots (#650).

    A bravest talked down (yield or follow) commits the speaker's slot unlock
    during ingest (D-BRAVEST, D-KEEP), but the reply carries the speaker's
    refresh only when the vital-credit due-set happens to name them. Sent
    directly, the way #649's killer push and ``_dispatch_meditate`` are: the
    speaker is named explicitly, so no due-set round trip is needed, and the
    due-set is process-global, so another socket's reply may have drained a
    mark made for this one.

    The gate is "the body is unlocked now", not "this event unlocked it": a
    later floor-5 bravest besting by the same body, or a replayed one, sends
    the refresh again. It is an absolute value, so the resend is harmless and
    heals a refresh a dropped socket lost. Skipped when ``refreshed`` shows the
    drain already sent the speaker's growth in this reply, whose ``slots`` is
    the same figure.
    """
    event = message.payload
    if not social.social_bests_miniboss(event) or event.ctx.floor != teaching_service.BRAVEST_FLOOR:
        return
    if event.actor in refreshed:
        return
    if not await teaching_service.peek_body_has_bested_bravest(session, event.actor):
        return
    await connection.send_actor_growth(session, event.actor, None)


async def _dispatch_death(connection: _Connection, session: SessionDep, world: str, message: DeathMessage) -> None:
    """A body fell: replace it, strip it, or reward its killer -- and taunt either way.

    Floor five's bravest is neither a persona to replace nor a player to strip:
    its death is a reward for a player killer instead (RFC 0008 A3), taught in the
    Chorus's name -- D-CHORUS's one exception, recorded in ARCHITECTURE.md on
    2026-09-28 and carried by D-BRAVEST. The taunt (D-TAUNT) is scheduled
    alongside that reward, not instead of it: a kill both taunts and rewards
    (operator, 2026-09-28).

    A player's death is followed by its own slots refresh, and a bravest's kill
    by its killer's: the unlock the reward commits has no other carrier in this
    reply (#633).
    """
    connection.observe_actor(message.payload.killer)
    bravest_event_id = social.miniboss_event_id_from_actor(message.payload.actor)
    # What happened to the job this schedules is `backfill_service`'s own
    # accounting, the same division `invention/service.py` keeps between
    # `enqueue` and `_work`; the frame itself is logged the same way a
    # downed or panel_resolved report is (`_dispatch_report`).
    if bravest_event_id is None:
        await backfill_service.schedule_backfill(session, world, message.payload)
    # Scheduled before the re-arm, which names a different body: the
    # killer's taunt fires, and the one who died has its own re-armed.
    death_key_parts = (
        message.payload.actor,
        message.payload.floor,
        message.payload.killer,
        message.payload.t_ms,
        message.seq,
        *_epoch_parts(message.payload.epoch),
    )
    death_replay_key = _replay_key("death", world, *death_key_parts)
    await taunt_service.schedule_taunt_for_death(session, world, message.payload)
    await taunt_service.rearm_taunt(
        session,
        message.payload.actor,
        source_frame_type=message.type,
        source_frame_identity=death_replay_key,
    )
    if bravest_event_id is None:
        await skill_service.apply_player_death(
            session,
            message.payload,
            # Content-based, not seq-alone: seq is monotonic only within its own
            # stream (contract/link_message.py's own guarantee), but
            # game/net/link_buffer.gd keeps it in memory only, so it restarts at
            # 1 with the game process. The frame's own epoch names that process
            # (#335), so a restarted one's death is never taken for a resend --
            # the same reasoning panel_resolved's own replay_key comment gives.
            replay_key=death_replay_key,
        )
    else:
        await teaching_service.maybe_enqueue_chorus_reward(session, world, message.payload)
    # The run's record: a persona killed, or a bravest bested by death. In a
    # session of its own, so nothing above is touched, and it never raises.
    await run_service.fold_death(world, message.payload)
    await run_service.fold_kill(world, message.payload, _replay_key("death_kill", world, *death_key_parts))
    fields: dict[str, Any] = {
        "actor": message.payload.actor,
        "floor": message.payload.floor,
        "killer": message.payload.killer,
    }
    if message.payload.kept_skills:
        fields[KEPT_SKILLS_FIELD] = list(message.payload.kept_skills)
    LOGGER.info("link_death_reported", extra={**get_logging_context(), "world": world, **fields})
    await connection.send("ack", {"seq": connection.inbound_watermark})
    if body_service.has_body(message.payload.actor):
        # After every player death, replays included and after the ack: the
        # body's slots are how the game learns what the death kept and whether
        # a purchase landed (RFC 0011 A2, #567). floor=None, because
        # the death floor would make the game re-fetch a floor it is not on.
        await connection.send_actor_growth(session, message.payload.actor, None, after_death=True)
    elif bravest_event_id is not None and body_service.has_body(message.payload.killer):
        # A bravest's kill unlocks slots for its killer (D-BRAVEST, D-KEEP), and the
        # unlock committed above in maybe_enqueue_chorus_reward. Nothing else
        # carries it in this reply: the dying actor has no body and the due-set
        # drains only on an event or hello (#633). Sent directly, as
        # _dispatch_meditate does: the killer is named explicitly, so no due-set
        # round trip is needed. floor=None and no after_death: the killer lives
        # and is still on its floor.
        await connection.send_actor_growth(session, message.payload.killer, None)


async def _dispatch_report(
    connection: _Connection,
    session: SessionDep,
    world: str,
    message: MeditateMessage
    | DownedMessage
    | PanelResolvedMessage
    | ReturnedMessage
    | RunEndedMessage
    | WorldShapedMessage
    | GrantReportMessage,
) -> None:
    """The frames the game reports, not asks about: meditation, downing, panel resolution, return, run's end.

    A grant report (#786) is handed straight on to
    :func:`_dispatch_grant_report`, which applies it to the delivery
    bookkeeping and acks, for the same return-count reason a meditation is.

    A world shaping (RFC 0012 proposal) is handed straight on to
    :func:`_dispatch_world_shaped`, which logs it, folds it into the run's record
    as a bounded count (A8) and acks: it is not an Event, so it never reaches
    ingest, credit or motif detection. It is an early return because the
    trailing branch below assumes a panel resolution.

    A return (D-RETURN, RFC 0008) ends the body's run alive, and all this link
    does with it is what D-TAUNT asks: re-arm that body's taunt, log the frame
    and ack. The surface record its ``deepest_floor`` names is a later
    ticket's to keep.

    A run's end (RFC 0010 D-RUN) is handed straight on to :func:`_dispatch_run_ended`, which closes
    the run once and acks, for the same return-count reason a meditation is.

    A downing and a panel resolution are still baseline world events (RFC 0006
    S2): the oracle is told they happened so a later ticket can read them -- the
    same division death and backfill keep between "the frame landed" and "what
    happens next". A downing alone is still log-only. A panel resolution paid
    for with a skill is not (RFC 0007 A1, D-SACRIFICE): it is applied through
    ``skill_service.apply_panel_sacrifice`` before the ack, keyed on the
    frame's own content (world, actor, floor, option, ``t_ms``, ``seq`` and,
    when the game sent one, its process ``epoch``) so a resend after a
    reconnect drains the skill once rather than once per delivery, and a
    ``seq`` that collides with an earlier payment after a game process restart
    (``seq`` resets to 1 with the process, RFC 0007 review #4, #335) is not
    mistaken for that earlier payment. Every other payer (the ceiling,
    a scar, letting go) still persists and broadcasts nothing.

    A meditation is no longer one of them (RFC 0006 A1) and is handed straight
    on to :func:`_dispatch_meditate`. It is routed from here rather than from
    ``_dispatch`` because that function already sits at the return-count gate.

    Split off ``_dispatch`` the way ``_dispatch_offer`` was, for that same
    reason.
    """
    if isinstance(message, RunEndedMessage):
        await _dispatch_run_ended(connection, session, world, message)
        return

    if isinstance(message, WorldShapedMessage):
        await _dispatch_world_shaped(connection, world, message)
        return

    if isinstance(message, GrantReportMessage):
        await _dispatch_grant_report(connection, message)
        return

    if isinstance(message, MeditateMessage):
        await _dispatch_meditate(connection, session, world, message)
        return

    event_name: str
    fields: dict[str, Any]
    if isinstance(message, DownedMessage):
        event_name = "link_downed_reported"
        fields = {
            "actor": message.payload.actor,
            "floor": message.payload.floor,
            "downed_by": message.payload.downed_by,
            "hp_max": message.payload.hp_max,
            "downing_ordinal": message.payload.downing_ordinal,
        }
    elif isinstance(message, ReturnedMessage):
        event_name = "link_returned_reported"
        fields = {"actor": message.payload.actor, "deepest_floor": message.payload.deepest_floor}
        if message.payload.epoch is not None:
            fields["epoch"] = message.payload.epoch
        await taunt_service.rearm_taunt(
            session,
            message.payload.actor,
            source_frame_type=message.type,
            source_frame_identity=_replay_key(
                "returned",
                world,
                message.payload.actor,
                message.payload.deepest_floor,
                message.seq,
                *_epoch_parts(message.payload.epoch),
            ),
        )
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
            "paid_with": message.payload.paid_with.value if message.payload.paid_with is not None else None,
        }
        if message.payload.skill_id is not None:
            fields["skill_id"] = message.payload.skill_id
            await skill_service.apply_panel_sacrifice(
                session,
                actor=message.payload.actor,
                skill_id=message.payload.skill_id,
                amount=message.payload.cost,
                # Content-based, not seq-alone: seq is monotonic only within
                # its own stream (contract/link_message.py's own guarantee),
                # but game/net/link_buffer.gd keeps it in memory only, so it
                # restarts at 1 with the game process and 'world' alone
                # doesn't scope that away. A true replay carries an identical
                # payload, so folding in the payload's own actor/floor/option
                # and t_ms means a post-restart seq collision needs the same
                # seq in the same millisecond for the same actor, floor and
                # option to be mistaken for a replay (RFC 0007 review #4). A
                # game that stamps its process epoch on the frame closes even
                # that: two processes are two epochs, so two keys (#335).
                replay_key=_replay_key(
                    "panel_resolved",
                    world,
                    message.payload.actor,
                    message.payload.floor,
                    message.payload.option.value,
                    message.payload.t_ms,
                    message.seq,
                    *_epoch_parts(message.payload.epoch),
                ),
            )
    LOGGER.info(event_name, extra={**get_logging_context(), "world": world, **fields})
    await connection.send("ack", {"seq": connection.inbound_watermark})
    await _push_sacrificed_skills(connection, session, world, message)


async def _push_sacrificed_skills(
    connection: _Connection,
    session: SessionDep,
    world: str,
    message: DownedMessage | PanelResolvedMessage | ReturnedMessage,
) -> None:
    """After a skill payment's ack, push the paying body's skills' proficiency (#784).

    Only for a ``panel_resolved`` that names a ``skill_id``, and only for a body
    this socket declared on its latest hello (``connection._hello_actors``).
    Absolute, so a replayed frame pushes the same figures again.

    Never raises past a disconnect: the sacrifice is already committed and
    acked, so a failed read or send must not close the socket after the fact.
    It rolls the session back, logs ``link_skills_push_skipped`` and marks the
    actor due, so the next event, hello or offer reply retries it.
    """
    if not isinstance(message, PanelResolvedMessage) or message.payload.skill_id is None:
        return
    actor = message.payload.actor
    if actor not in connection._hello_actors:
        return
    try:
        await connection.send_actor_skills(session, actor)
    except WebSocketDisconnect:
        raise
    except Exception:
        await session.rollback()
        LOGGER.warning(
            "link_skills_push_skipped",
            exc_info=True,
            extra={**get_logging_context(), "world": world, "actor": actor, "skill_id": message.payload.skill_id},
        )
        link_service.mark_actor_skills_due(actor)


async def _dispatch_world_shaped(connection: _Connection, world: str, message: WorldShapedMessage) -> None:
    """Log the cells one ``shape`` effect wrote, fold them into the run's record, and ack (RFC 0012 proposal).

    Not an Event, so no session: nothing is ingested, credited or seen by motif
    detection. ``run_service.fold_shaped`` folds it into the run's record as a
    bounded count (A8, D-LEAN), in a session of its own, keyed on the frame's
    own content so a resend counts once; it never raises.
    """
    fields: dict[str, Any] = {
        "actor": message.payload.actor,
        "floor": message.payload.floor,
        # The plain string, not the StrEnum member a log consumer would read as Python.
        "damage_type": message.payload.damage_type.value,
        "cell_count": message.payload.cell_count,
        "t_ticks": message.payload.t_ticks,
    }
    if message.payload.epoch is not None:
        fields["epoch"] = message.payload.epoch
    LOGGER.info("link_world_shaped_reported", extra={**get_logging_context(), "world": world, **fields})
    replay_key = _replay_key(
        "world_shaped",
        world,
        message.payload.actor,
        message.payload.floor,
        message.payload.damage_type.value,
        message.payload.cell_count,
        message.payload.t_ticks,
        message.seq,
        *_epoch_parts(message.payload.epoch),
    )
    await run_service.fold_shaped(world, message.payload, replay_key)
    await connection.send("ack", {"seq": connection.inbound_watermark})


async def _dispatch_grant_report(connection: _Connection, message: GrantReportMessage) -> None:
    """Apply one ``grant_report`` to the delivery bookkeeping, then ack it so the game prunes it (#786).

    Not an Event, so no session: it never reaches ingest, credit or motif
    detection. It settles or keeps owed only when this socket's latest hello
    declared ``grant_report`` and this connection hosts the report's actor;
    ``link_service.apply_grant_report`` logs and counts every disposition.
    """
    link_service.apply_grant_report(
        message.payload,
        hosted=connection.hosts(message.payload.actor),
        declared=connection.capabilities.reports_grants(),
    )
    await connection.send("ack", {"seq": connection.inbound_watermark})


async def _bind_run(connection: _Connection, session: SessionDep, world: str, message: HelloMessage) -> None:
    """Bind the run a hello names (RFC 0010 D-RUN), or nothing.

    A hello with no ``run`` -- every game before the field -- binds nothing,
    and every fold then finds no open run and is skipped. ``run_service``
    commits before returning and logs the binding; the connection keeps the
    id for its disconnect log only.
    """
    if message.payload.run is None:
        return
    await run_service.bind_run(session, world, message.payload.run, message.payload.actors)
    connection.run_id = message.payload.run


async def _dispatch_run_ended(
    connection: _Connection, session: SessionDep, world: str, message: RunEndedMessage
) -> None:
    """Close the run once, then ack (RFC 0010 D-RUN).

    Acked whether or not this frame was the one that closed it: the game
    buffers ``run_ended`` and resends the identical frame until acked, and a
    resend finding its run already closed is the expected case, not an error.
    The close is committed before the ack, so an acked run is a closed run.
    """
    await run_service.close_run(session, world, message.payload)
    await connection.send("ack", {"seq": connection.inbound_watermark})


async def _dispatch_meditate(
    connection: _Connection, session: SessionDep, world: str, message: MeditateMessage
) -> None:
    """Credit the meditation's calm and answer with the depth it bought (D-CALM, RFC 0006 A1).

    The bound is a run lookup and a ledger claim (``claim_meditation``), so a
    frame it stops costs those two reads and a write, one log line and an ack.
    The ack goes out either way and ahead of any refresh, the shape the event
    branch already uses.

    The growth frame is sent from here rather than through
    ``link_service.mark_actor_growth_due``: a meditation's reply is immediate
    and knows its own floor, while the owed-actor set carries no floor and would
    have to grow one. It names the floor the player is standing on, which is the
    only floor the game acts on a refresh for.
    """
    payload = message.payload
    first = await connection.claim_meditation(session, payload.actor, payload.floor)
    LOGGER.info(
        "link_meditate_reported",
        extra={
            **get_logging_context(),
            "world": world,
            "actor": payload.actor,
            "floor": payload.floor,
            "exhaustion_cleared": payload.exhaustion_cleared,
            "exhaustion_residue": payload.exhaustion_residue,
            "credited": first,
        },
    )
    if first:
        await credit_service.credit_meditation(session, payload)
    await connection.send("ack", {"seq": connection.inbound_watermark})
    if first:
        await connection.send_actor_growth(session, payload.actor, payload.floor)
    await connection.send_refreshes(session)


async def _dispatch_offer(
    connection: _Connection, session: SessionDep, message: OfferRequestMessage | OfferChoiceMessage
) -> None:
    """The level-up pair (#141). Split off ``_dispatch`` only to keep its branch count under the gate."""
    if isinstance(message, OfferRequestMessage):
        # The requester can always claim its own answer, even when its hello
        # named no actors: the offer is owned by the actor the request names.
        connection.observe_actor(message.payload.actor)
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
        # The chosen skill is an ordinary `GrantedSkill` row, committed by the
        # time `resolve_offer_choice` returns, and this reply carries it through
        # the same `send_grants` and `record_dispatch` path every other grant
        # takes, so there is still one dispatch route for a skill and one place
        # the ack bookkeeping reads. It is carried here and not left for the
        # next `event` or `hello` because the menu waits on this grant while
        # the game sends nothing (#614). The drain follows the resolve whatever
        # it did: a decline or a replay just finds nothing owed.
        await connection.send("ack", {"seq": connection.inbound_watermark})
        await offer_service.resolve_offer_choice(
            session,
            offer_id=message.payload.offer_id,
            skill_id=message.payload.skill_id,
            declined=message.payload.declined,
        )
        await connection.send_undispatched_grants(session)
    await connection.send_refreshes(session)
    await connection.send_offers()
