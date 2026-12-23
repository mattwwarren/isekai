"""The one raw WebSocket between the game and the oracle (RFC 0001 C1, D-LINK).

World-scoped and tenant-exempt for the same reason the floor routes are: the
Godot client presents no user or tenant identity, so the shared secret in
``X-Isekai-Token`` stands in front of it instead
(``core.auth.require_isekai_token``, the same dependency both floor routes
use). None of the HTTP middleware runs here at all -- a ``BaseHTTPMiddleware``
passes a non-http scope straight through -- which is why the world check below
is written out rather than inherited from anywhere.

Eighteen frame types and no more (``contract/schema/link_message.json``):
``hello``, ``event``, ``ack``, ``grant``, ``death``, ``meditate``,
``refresh``, ``offer_request``, ``offer``, ``offer_choice``, ``offer_status``,
``downed``, ``panel_resolved``, ``returned``, ``run_ended``,
``world_shaped``, ``grant_report`` and ``placement``. A frame
outside that grammar closes the socket rather than being skipped: the game's own
``EventSink`` refuses an off-contract event at the moment it is submitted, and
the link answers drift just as loudly. Closing is cheap here because the game
already treats a lost socket as the ordinary case and reconnects with backoff.

Nothing is pushed unsolicited: whatever the oracle owes rides the reply to an
inbound frame. A taunt (D-TAUNT) rides the reply to the ``death`` or ``event``
that earned it when its line was written beforehand (#1256), else the next
``event`` or ``hello``.
"""

from __future__ import annotations

import logging
import time
from typing import Any

from fastapi import APIRouter, WebSocket, WebSocketDisconnect
from pydantic import ValidationError

from isekai_oracle.api import link_replay
from isekai_oracle.api.link_connection import LinkConnection
from isekai_oracle.contract.link_death import KEPT_SKILLS_FIELD
from isekai_oracle.contract.link_message import (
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
    PlacementMessage,
    ReturnedMessage,
    RunEndedMessage,
    WorldShapedMessage,
)
from isekai_oracle.core.auth import IsekaiTokenDep
from isekai_oracle.core.config import settings
from isekai_oracle.core.logging import get_logging_context
from isekai_oracle.core.metrics import link_event_roundtrip_ms, link_events_total
from isekai_oracle.db.session import SessionDep
from isekai_oracle.domain import social
from isekai_oracle.floors import turn
from isekai_oracle.services import (
    backfill_service,
    body_service,
    credit_service,
    link_service,
    offer_service,
    placed_service,
    run_service,
    skill_service,
    taunt_service,
    teaching_service,
)

LOGGER = logging.getLogger(__name__)

router = APIRouter(tags=["link"])

MALFORMED_FRAME_CLOSE_CODE = 1008
"""RFC 6455's policy violation. A frame off the contract is a policy problem, not a server error."""

UNKNOWN_WORLD_CLOSE_CODE = 1008
"""v0.1.0 serves exactly one world, so any other name is a client bug, not an empty result."""

MS_PER_SECOND = 1000.0


@router.websocket("/worlds/{world}/link")
async def link(websocket: WebSocket, world: str, session: SessionDep, _token: IsekaiTokenDep) -> None:
    """Carry events up and grants back down for the lifetime of one connection."""
    if world != settings.world_id:
        LOGGER.warning("link_unknown_world", extra={**get_logging_context(), "world": world})
        await websocket.close(code=UNKNOWN_WORLD_CLOSE_CODE, reason="unknown world")
        return

    await websocket.accept()
    connection = LinkConnection(websocket, world)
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


async def _dispatch(
    connection: LinkConnection, session: SessionDep, world: str, message: LinkMessage, received_at: float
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
        link_service.apply_ack(message.payload.seq, connection.actors)
        # A game with a level-up menu listening sends nothing else, so the ack is
        # its poll for a ready offer (#609), for where an unanswered one stands
        # (#687), and for the owed grant of an evolve or fuse pick the menu is
        # waiting on (#1014, RFC 0015 A4/A5, B6). apply_ack runs first so the
        # watermark cannot settle the grant the drain is about to dispatch. A
        # refresh stays undrained: it waits for the next event.
        await connection.send_offers()
        await connection.send_offer_statuses()
        await connection.send_undispatched_grants(session)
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
        | GrantReportMessage
        | PlacementMessage,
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


async def _dispatch_hello(connection: LinkConnection, session: SessionDep, world: str, message: HelloMessage) -> None:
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
    link_service.apply_ack(message.payload.last_ack, connection.actors)
    connection.capabilities.declare(message.payload.capabilities)
    await _bind_run(connection, session, world, message)
    hello: dict[str, Any] = {"world": world, "last_ack": connection.inbound_watermark}
    # The resend path for a taunt (D-TAUNT), scoped to the bodies this
    # client names; absent rather than empty when none has fired.
    # Claim a pending live push for this matching connection so the same
    # row is not sent once in hello and once again in refresh.
    link_service.take_actor_taunt_due(connection.actors)
    # The same claim for a pending skills push (#784): the snapshot below sends
    # these actors' current figures, so the drain must not send them again.
    link_service.take_actor_skills_due(connection.hello_actors)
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
    await connection.log_hello_taunts(session, [taunt.actor for taunt in taunts])
    await connection.send_undelivered_grants(session)
    await connection.send_hello_vitals(session, message.payload.actors)
    await connection.send_refreshes(session)
    await connection.send_offers()


async def _refresh_after_bravest_besting(
    connection: LinkConnection, session: SessionDep, message: EventMessage, refreshed: list[str]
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


async def _dispatch_death(connection: LinkConnection, session: SessionDep, world: str, message: DeathMessage) -> None:
    """A body fell: replace it, strip it, or reward its killer -- and taunt either way.

    Floor five's bravest is neither a persona to replace nor a player to strip:
    its death is a reward for a player killer instead (RFC 0008 A3), taught in the
    Chorus's name -- D-CHORUS's one exception, recorded in ARCHITECTURE.md on
    2026-09-28 and carried by D-BRAVEST. The taunt (D-TAUNT) is scheduled
    alongside that reward, not instead of it: a kill both taunts and rewards
    (operator, 2026-09-28).

    A player's death is followed by its own slots refresh, and a bravest's kill
    by its killer's: the unlock the reward commits has no other carrier in this
    reply (#633). A taunt whose line was already written goes last on the same
    reply (#1256): a killer that walks straight to the stairs sends nothing
    else until the next floor. One still to be asked for waits for the next
    event or hello, as it always has.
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
        *link_replay.epoch_parts(message.payload.epoch),
    )
    death_replay_key = link_replay.replay_key("death", world, *death_key_parts)
    await taunt_service.schedule_taunt_for_death(session, world, message.payload)
    # Read before the next await, while a job just scheduled cannot have run: true only for a line
    # that was already ready, so whether this reply carries one never depends on how fast a model is.
    taunt_ready = message.payload.killer in link_service.actor_taunt_due()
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
    await run_service.fold_kill(world, message.payload, link_replay.replay_key("death_kill", world, *death_key_parts))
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
    if taunt_ready:
        await connection.send_due_taunts(session)


async def _dispatch_report(
    connection: LinkConnection,
    session: SessionDep,
    world: str,
    message: MeditateMessage
    | DownedMessage
    | PanelResolvedMessage
    | ReturnedMessage
    | RunEndedMessage
    | WorldShapedMessage
    | GrantReportMessage
    | PlacementMessage,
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

    A placement (RFC 0017 A3) is handed straight on to
    :func:`_dispatch_placement`, for the same return-count reason a
    meditation is.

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

    if isinstance(message, PlacementMessage):
        await _dispatch_placement(connection, session, world, message)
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
            source_frame_identity=link_replay.replay_key(
                "returned",
                world,
                message.payload.actor,
                message.payload.deepest_floor,
                message.seq,
                *link_replay.epoch_parts(message.payload.epoch),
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
                replay_key=link_replay.replay_key(
                    "panel_resolved",
                    world,
                    message.payload.actor,
                    message.payload.floor,
                    message.payload.option.value,
                    message.payload.t_ms,
                    message.seq,
                    *link_replay.epoch_parts(message.payload.epoch),
                ),
            )
    LOGGER.info(event_name, extra={**get_logging_context(), "world": world, **fields})
    await connection.send("ack", {"seq": connection.inbound_watermark})
    await _push_sacrificed_skills(connection, session, world, message)


async def _push_sacrificed_skills(
    connection: LinkConnection,
    session: SessionDep,
    world: str,
    message: DownedMessage | PanelResolvedMessage | ReturnedMessage,
) -> None:
    """After a skill payment's ack, push the paying body's skills' proficiency (#784).

    Only for a ``panel_resolved`` that names a ``skill_id``, and only for a body
    this socket declared on its latest hello (``connection.hello_actors``).
    Absolute, so a replayed frame pushes the same figures again.

    Never raises past a disconnect: the sacrifice is already committed and
    acked, so a failed read or send must not close the socket after the fact.
    It rolls the session back, logs ``link_skills_push_skipped`` and marks the
    actor due, so the next event, hello or offer reply retries it.
    """
    if not isinstance(message, PanelResolvedMessage) or message.payload.skill_id is None:
        return
    actor = message.payload.actor
    if actor not in connection.hello_actors:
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


async def _dispatch_world_shaped(connection: LinkConnection, world: str, message: WorldShapedMessage) -> None:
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
    replay_key = link_replay.replay_key(
        "world_shaped",
        world,
        message.payload.actor,
        message.payload.floor,
        message.payload.damage_type.value,
        message.payload.cell_count,
        message.payload.t_ticks,
        message.seq,
        *link_replay.epoch_parts(message.payload.epoch),
    )
    await run_service.fold_shaped(world, message.payload, replay_key)
    await connection.send("ack", {"seq": connection.inbound_watermark})


async def _dispatch_grant_report(connection: LinkConnection, message: GrantReportMessage) -> None:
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


async def _bind_run(connection: LinkConnection, session: SessionDep, world: str, message: HelloMessage) -> None:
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
    connection: LinkConnection, session: SessionDep, world: str, message: RunEndedMessage
) -> None:
    """Close the run once, then ack (RFC 0010 D-RUN).

    Acked whether or not this frame was the one that closed it: the game
    buffers ``run_ended`` and resends the identical frame until acked, and a
    resend finding its run already closed is the expected case, not an error.
    The close is committed before the ack, so an acked run is a closed run.
    """
    await run_service.close_run(session, world, message.payload)
    await connection.send("ack", {"seq": connection.inbound_watermark})


async def _dispatch_placement(
    connection: LinkConnection, session: SessionDep, world: str, message: PlacementMessage
) -> None:
    """Apply a placement, ack it, and push the body's absolute growth refresh (RFC 0017 A3, D-PLACED).

    ``placed_service.apply_placement`` logs its own outcome. The push follows
    the ack whether the placement was applied, refused (``body_moved``
    included) or replayed: it is read-only, and a refused placement needs the
    game's stat screen to snap back to the oracle's layer. Sent directly, as
    ``_dispatch_meditate`` sends its refresh, with ``floor=None`` (the
    deepest-ever floor the growth getters name).
    """
    await placed_service.apply_placement(session, world, message.payload, seq=message.seq)
    await connection.send("ack", {"seq": connection.inbound_watermark})
    await connection.send_actor_growth(session, message.payload.actor, None)


async def _dispatch_meditate(
    connection: LinkConnection, session: SessionDep, world: str, message: MeditateMessage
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
    connection: LinkConnection, session: SessionDep, message: OfferRequestMessage | OfferChoiceMessage
) -> None:
    """The level-up pair (#141). Split off ``_dispatch`` only to keep its branch count under the gate."""
    if isinstance(message, OfferRequestMessage):
        # The requester can always claim its own answer, even when its hello
        # named no actors: the offer is owned by the actor the request names.
        connection.observe_actor(message.payload.actor)
        # Acked before the candidates exist, and deliberately: inventing three
        # skills is three model calls, and this socket carries the whole fight.
        # `ask_offer` only enqueues and starts a watcher; the answer rides a
        # later frame through `send_offers`, the way a refresh does.
        await connection.send("ack", {"seq": connection.inbound_watermark})
        await offer_service.ask_offer(
            session,
            offer_service.OfferAsk(
                actor=message.payload.actor,
                level=message.payload.level,
                offer_id=message.payload.offer_id,
                prefetch=message.payload.prefetch,
                reads_upgrades=connection.capabilities.reads_upgrades(),
            ),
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
            entry=offer_service.EntryPick(
                hosted_actors=frozenset(connection.actors),
                evolve_id=message.payload.evolve_id,
                fuse_ids=None if message.payload.fuse_ids is None else tuple(message.payload.fuse_ids),
                reads_offer_entries=connection.declared_offer_entries(
                    message.payload.offer_id, message.payload.fuse_ids
                ),
                reads_upgrades=connection.capabilities.reads_upgrades(),
            ),
        )
        await connection.send_undispatched_grants(session)
    await connection.send_refreshes(session)
    await connection.send_offers()
