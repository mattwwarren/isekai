"""One link socket's state and its outbound sends (RFC 0001 C1, D-LINK).

``LinkConnection`` is what ``api/link.py``'s route holds for the lifetime of one
socket: the inbound watermark, the actors it hosts, what its game declared on
its latest hello, and every frame the oracle sends back down. The
dispatchers in ``api/link.py`` call it; it never calls them.
"""

from __future__ import annotations

import logging
from collections.abc import Sequence
from typing import Any, NamedTuple

from fastapi import WebSocket, WebSocketDisconnect
from sqlalchemy.ext.asyncio import AsyncSession

from isekai_oracle.api import link_replay
from isekai_oracle.api.link_capabilities import GameCapabilities
from isekai_oracle.contract.common import Verb
from isekai_oracle.contract.link_growth import Attributes, SkillXp, Slots, VerbModifier, Vitals
from isekai_oracle.contract.link_placed import Placed
from isekai_oracle.core.logging import get_logging_context
from isekai_oracle.domain.skill_progress import SLOT_MAX, slot_price
from isekai_oracle.motifs.export import motif_document
from isekai_oracle.services import (
    body_service,
    credit_service,
    ingested_event_service,
    link_service,
    offer_service,
    run_service,
    skill_service,
    skill_xp_service,
    stream_service,
    taunt_service,
)
from isekai_oracle.services.link_service import DispatchInfo, OwedGrant

# The link's one logger name: a record from a socket's sends is logged under
# ``isekai_oracle.api.link`` exactly as when this class lived there, so
# ``__name__`` (``isekai_oracle.api.link_connection``) is deliberately not used.
LOGGER = logging.getLogger("isekai_oracle.api.link")


class LinkConnection:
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
    ``skills`` (#784) only a game that declared ``skill_proficiency``, and a
    refresh's ``skill_xp`` only a game that declared ``skill_xp``.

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
        self.actors: set[str] = set()
        self.hello_actors: frozenset[str] = frozenset()
        # The last (state, latency_ms) each in-flight offer's status carried on this socket (#687).
        self._status_sent: dict[str, tuple[str, int | None]] = {}
        self.run_id: str | None = None

    def declare_actors(self, actors: list[str]) -> None:
        """Record the actors this socket hosts, as declared by its latest hello."""
        self.actors = set(actors)
        self.hello_actors = frozenset(actors)

    def observe_actor(self, actor: str) -> None:
        """Associate a reported actor until hello supplies the client's durable list."""
        self.actors.add(actor)

    def hosts(self, actor: str) -> bool:
        """Whether this socket hosts ``actor``: named by its latest hello, or observed sending since."""
        return actor in self.actors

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
            key = link_replay.replay_key("meditate", self._world, run, actor, floor)
            claimed = await ingested_event_service.claim_events(session, {key})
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
            if grant.actor in self.actors:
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
            # A grant that retired parents (a fusion, RFC 0015 A5; an upgrade pick or the passive
            # evolution, RFC 0017 A4) is withheld, never stripped, from a game that did not declare
            # ``offer_entries``: the oracle has already deleted the parents, and a game sent the
            # child without ``retires`` would hold them all. It is not recorded as
            # dispatched, so it stays owed until a build that declares the capability connects. The
            # capability filter logs the withhold itself (``link_capability_withheld``).
            if grant.retires and not self._declares_offer_entries(actor, grant.retires):
                continue
            # After both gates and right before the send, because the check has
            # side effects (#786): it can flag the item unreported, or mark it
            # undeliverable, log and count, which only a grant about to go out may.
            if not link_service.grant_send_allowed(actor, skill.id, grant.degraded):
                continue
            document = skill.model_dump(mode="json", by_alias=True)
            payload: dict[str, Any] = {"actor": actor, "skill": document}
            if grant.retires:
                payload["retires"] = list(grant.retires)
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

    def _declares_offer_entries(self, actor: str, retires: Sequence[str]) -> bool:
        """Whether this socket's game declared ``offer_entries``, asked through the capability filter.

        The existing public ``filter_candidates`` with the real ids, so no capability code is
        edited (RFC 0015 A5). Two ids ask as a fuse pair, one id (an upgrade evolve or the passive
        evolution, RFC 0017 A4) as an evolve entry. Its one side effect is the once-per-socket
        ``link_capability_withheld`` log (under ``"elder+younger"`` for a pair) when the answer is no.
        """
        if len(retires) == 1:
            return bool(self.capabilities.filter_candidates(actor, (), evolve=[retires[0]]).evolve)
        return bool(self.capabilities.filter_candidates(actor, (), fuse=[(retires[0], retires[1])]).fuse)

    def declared_offer_entries(self, offer_id: str, fuse_ids: Sequence[str] | None) -> bool:
        """Whether a pick may proceed on this socket's declared ``offer_entries``: the pick-time form.

        ``True`` without any capability call for a plain or evolve pick (``fuse_ids`` is ``None``),
        and for a pick whose offer has no issued record: the claim then refuses it as
        ``not_issued``, so no capability read (and no withhold log) is made. Otherwise asked
        for the issued record's actor (set from ``mark_offer_ready``, never blank) and the pair as sent.
        A game that did not declare the member must not be picked into a fusion, because the
        oracle would delete the parents and the withheld grant would never reach the game.
        """
        if fuse_ids is None:
            return True
        actor = link_service.issued_entry_actor(offer_id)
        if actor is None:
            return True
        return self._declares_offer_entries(actor, fuse_ids)

    async def send_undispatched_grants(self, session: AsyncSession) -> None:
        """Hand over the grants no frame has carried yet, for the actors this socket hosts (#614).

        Why it exists: a level-up pick's ``GrantedSkill`` is committed inside
        the ``offer_choice`` dispatch itself, and the menu waits on it while the
        game sends nothing, so the reply to the pick is the only frame the grant
        can ride before ``GRANT_TIMEOUT_MS`` runs out. A fused or evolved job
        can also commit its grant after the pick reply has gone, so the poll
        ``ack`` is a second caller (#1014): the game's menu polls with an ``ack``
        while it waits, and that is the frame the late grant rides. Scoped by this socket's
        hosted actors the way ``send_offers`` is (#613): an ``offer_choice`` names
        no actor, and another socket's grant is left for that socket's ``hello``.
        Goes through ``send_grants``, so it is dispatched once and confirmed only
        by an ack, exactly like every other grant.
        """
        await self.send_grants(await link_service.undispatched_grants(session, self.actors))

    async def send_undelivered_grants(self, session: AsyncSession) -> None:
        """Resend every grant no ack has covered, for the actors this socket hosts (#849).

        The ``hello`` twin of ``send_undispatched_grants``: it also resends a grant
        that was dispatched and never acked, which is what a reconnect needs. Scoped
        by hosting, so a ``hello`` naming no actors resends nothing. The one caller
        that passes ``at_hello``, so these are the dispatches the per-item cap
        counts (#786).
        """
        await self.send_grants(await link_service.undelivered_grants(session, self.actors), at_hello=True)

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
        for actor in set(link_service.actor_skills_due()).intersection(self.actors - self.hello_actors):
            await self._skills_payload(session, actor)
        skills_due = link_service.take_actor_skills_due(self.hello_actors)
        for actor in growth:
            await self.send_actor_growth(session, actor, None, skills=actor in skills_due)
        for actor in skills_due:
            if actor not in growth:
                await self.send_actor_skills(session, actor)
        await self.send_due_taunts(session)
        return growth

    async def send_due_taunts(self, session: AsyncSession) -> None:
        """Push every taunt owed to a body this socket hosts, and nothing else that is due (D-TAUNT).

        Apart from ``send_refreshes`` for the death reply (#1256), which
        carries a taunt that was ready at the kill but drains no other refresh.
        """
        for actor in link_service.take_actor_taunt_due(self.actors):
            await self.send_actor_taunt(session, actor)

    async def send_actor_skills(self, session: AsyncSession, actor: str) -> None:
        """``actor``'s skills' proficiency on a refresh of its own, or nothing (#784).

        Nothing when the actor holds no skills or this socket's game did not
        declare ``skill_proficiency``. The actor must also be one declared by
        the latest hello, so an observed inbound frame cannot widen delivery.
        """
        if actor not in self.hello_actors:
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
            LOGGER.info(
                "link_taunt_dropped",
                extra={**get_logging_context(), "world": self._world, "actor": actor, "reason": "rearmed"},
            )
            return
        floor = await credit_service.get_last_seen_floor(session, actor)
        await self.send("refresh", {"floor": floor, "taunts": [taunt.model_dump(mode="json") for taunt in taunts]})
        self._log_taunt_sent(actor, floor, "refresh")

    async def log_hello_taunts(self, session: AsyncSession, actors: Sequence[str]) -> None:
        """Log the taunts the reply hello just resent, one line per body, as a live push logs its own."""
        for actor in actors:
            self._log_taunt_sent(actor, await credit_service.get_last_seen_floor(session, actor), "hello")

    def _log_taunt_sent(self, actor: str, floor: int, via: str) -> None:
        """``floor`` is how deep the body had been when its line left, not the taunt's own floor, which is always 5."""
        LOGGER.info(
            "link_taunt_sent",
            extra={**get_logging_context(), "world": self._world, "actor": actor, "floor": floor, "via": via},
        )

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
        """One body's grown pools, verb modifiers, attributes, placed layer and slots, or nothing to say.

        ``attributes`` carry the placed layer summed in, and ``placed`` is that
        layer alone (RFC 0017 A3), present from the body's first accepted
        placement on, so a body with only a placed layer still has something to
        say. Absent ``placed`` is "no placed layer", never six zeros.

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

        A player's refresh also carries ``skill_xp`` (RFC 0017 A2), the body's
        ``{earned, required}`` in its open run, read by
        ``skill_xp_service.report`` and passed through ``filter_skill_xp``, so
        only a game that declared ``skill_xp`` gets it. A growth refresh always
        carries it when the body has an open run; with nothing else to send it
        goes alone only when ``earned`` is above zero. Absent means no open run.
        """
        placed = await credit_service.get_placed(session, actor)
        growth = _Growth(
            vitals=await credit_service.get_vitals(session, actor),
            verbs=await credit_service.get_verb_modifiers(session, actor),
            attributes=await credit_service.get_attributes(session, actor, placed),
            placed=placed,
            slots=await _body_slots(session, actor),
            skills=await self._skills_payload(session, actor) if skills and actor in self.hello_actors else [],
            skill_xp=self.capabilities.filter_skill_xp(actor, await skill_xp_service.report(session, actor)),
        )
        # A placed layer opens ``get_attributes``'s gate, so ``attributes`` already counts it as growth.
        grown = growth.vitals is not None or growth.verbs is not None or growth.attributes is not None
        earned_xp = growth.skill_xp is not None and growth.skill_xp.earned > 0
        alone = _slots_worth_sending(growth.slots, after_death=after_death) or bool(growth.skills) or earned_xp
        if not grown and not alone:
            return
        if floor is None:
            floor = await credit_service.get_last_seen_floor(session, actor)
        await self.send("refresh", _growth_payload(floor, actor, growth))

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
        (RFC 0012 proposal), and so are ``evolve`` and ``fuse`` for a game that
        did not list ``offer_entries`` (RFC 0015 S4); ``exhausted`` follows what
        is left: an offer with none left still goes out, exhausted, rather than
        hanging the menu. An entry list that is empty is left out of the frame,
        never sent as ``[]`` or null.
        """
        for ready in link_service.take_ready_offers(self.actors):
            # Collection can finish before the socket that carries the offer is known.
            # Apply the reader decision at delivery, so a stored legacy offer can be
            # carried by an upgrade-capable socket (and the reverse) safely.
            entries = () if self.capabilities.reads_upgrades() else ready.evolve
            fuses = () if self.capabilities.reads_upgrades() else ready.fuse
            offer = self.capabilities.filter_candidates(ready.actor, ready.candidates, evolve=entries, fuse=fuses)
            payload: dict[str, object] = {
                "offer_id": ready.offer_id,
                "candidates": [skill.model_dump(mode="json", by_alias=True) for skill in offer.candidates],
                "exhausted": offer.exhausted,
            }
            if offer.evolve:
                payload["evolve"] = list(offer.evolve)
            if offer.fuse:
                payload["fuse"] = [list(pair) for pair in offer.fuse]
            await self.send("offer", payload)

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
            reports = await offer_service.offer_statuses(self.actors)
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


class _Growth(NamedTuple):
    """What one body's growth refresh can carry, each ``None`` (or empty) when it carries none of it."""

    vitals: Vitals | None
    verbs: dict[Verb, VerbModifier] | None
    attributes: Attributes | None
    placed: Placed | None
    slots: Slots | None
    skills: list[dict[str, Any]]
    skill_xp: SkillXp | None


def _growth_payload(floor: int, actor: str, growth: _Growth) -> dict[str, Any]:
    """The refresh payload for ``growth``: every present part, and nothing absent sent as null."""
    payload: dict[str, Any] = {"floor": floor, "actor": actor}
    if growth.vitals is not None:
        payload["vitals"] = growth.vitals.model_dump(mode="json")
    if growth.verbs is not None:
        payload["verbs"] = {verb.value: modifier.model_dump(mode="json") for verb, modifier in growth.verbs.items()}
    if growth.attributes is not None:
        payload["attributes"] = growth.attributes.model_dump(mode="json")
    if growth.placed is not None:
        payload["placed"] = growth.placed.model_dump(mode="json")
    if growth.slots is not None:
        payload["slots"] = growth.slots.model_dump(mode="json")
    if growth.skills:
        payload["skills"] = growth.skills
    if growth.skill_xp is not None:
        payload["skill_xp"] = growth.skill_xp.model_dump(mode="json")
    return payload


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
