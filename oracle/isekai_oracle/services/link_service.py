"""The link's ingest pipeline and its grant-delivery bookkeeping (RFC 0001 C1).

Two responsibilities, both of which exist because nothing else owns them.

``ingest_events`` is the one place credit, motifs and invention run in
sequence. Each of the three already existed; none of them had a caller that ran
all three, so the ordering was nowhere written down. It is written here: credit
commits first because a crossing attributed to proficiency the database does
not have yet is a crossing the invention prompt cannot rebuild, and the motif
engine runs before invention because a crossing is what invention is enqueued
*for*.

The delivery state below is in-memory and lives as long as the process, which
matches the operator's scoping of ``seq`` to a sender's process lifetime. On a
restart the counter and the delivery maps empty out together, so the next
``hello`` looks like "nothing has been sent yet" and every granted skill is
resent at fresh seq numbers. That is safe by construction rather than by luck:
the game applies a grant idempotently by skill id, so over-resending after a
restart costs exactly as little as resending after a reconnect.

A credited fire also decides whether its actor is owed a skills push
(``refresh.skills``, #784): when a skill's displayed percent moved or the skill
left zero, the actor is marked in ``pending_actor_skills``, and the reply drain
in ``api/link.py`` claims it for the actors its own socket hosts.
"""

from __future__ import annotations

import logging
from collections import Counter
from collections.abc import Iterable, Mapping, Sequence
from dataclasses import dataclass, field
from typing import NamedTuple

from sqlalchemy import select
from sqlalchemy.ext.asyncio import AsyncSession
from sqlmodel import col

from isekai_oracle.contract.event import Event
from isekai_oracle.contract.skill import Skill
from isekai_oracle.core.config import settings
from isekai_oracle.core.logging import get_logging_context
from isekai_oracle.domain.rounding import round_half_away_from_zero
from isekai_oracle.invention import service as invention_service
from isekai_oracle.models.skill import GrantedSkill
from isekai_oracle.motifs.compiler import AnyMotif, CompiledMotif
from isekai_oracle.motifs.engine import MotifEngine, SkillFire
from isekai_oracle.motifs.loader import resolve_mined_motifs
from isekai_oracle.motifs.tracker import MotifCrossing

# The modules, not their names, for mining_service in particular: it imports
# this module back (it calls add_mined_motif when a motif activates), so the two
# form a cycle. Importing the module and resolving the attribute at call time is
# what makes that safe -- the same shape motifs/engine.py keeps for
# motif_tracker_service -- and it is also what lets a suite monkeypatch
# mining_service.maybe_schedule and have this module see the replacement.
from isekai_oracle.services import credit_service, mining_service, run_service, skill_service, teaching_service

LOGGER = logging.getLogger(__name__)

LINK_CROSSING_SKIPPED_HELD = "link_crossing_skipped_held"
LINK_CROSSING_SKIP_REASON_HELD_MOTIF = "held_motif"

MAX_PENDING_OFFERS = 32
"""The most ready offers held for a connection that has not claimed them yet (#613).

A hello declares at most eight actors and the game keeps one live offer per
actor, so this is four times what a well-behaved game can have outstanding. It
exists because the owner of a held offer may never come back (a
``player:<peer_id>`` churns), and the oracle does not mint the ids it holds.
Eviction is oldest-first and logged, never silent.
"""


@dataclass(slots=True)
class ActorDelivery:
    """What one actor's grants are still owed, and what an ack has confirmed.

    ``pending`` is keyed by the outbound seq the grant was dispatched at, so a
    cumulative ack can settle several at once. A skill leaves ``pending`` for
    ``sent_skill_ids`` only when an ack covers that seq -- never at dispatch,
    which is the whole point: a grant written into a socket that then died was
    never delivered, and the oracle has to be able to tell the difference.
    """

    pending: dict[int, str] = field(default_factory=dict)
    sent_skill_ids: set[str] = field(default_factory=set)


class OwedGrant(NamedTuple):
    """One grant this link owes a game: the actor it belongs to, the skill, and its trigger's mined document.

    ``motif`` is set only when ``skill.trigger`` is a ``mined:`` id whose active
    ``mined_motif`` row resolved and compiled to a document of that same id
    (#781), so the game can evaluate a motif it has never seen; a shipped
    trigger carries none, and neither does a mined one that could not be
    resolved. The capability gate may still strip it (``filter_grants``). A
    NamedTuple, so index access and a two-field build keep working.
    """

    actor: str
    skill: Skill
    motif: AnyMotif | None = None


@dataclass(frozen=True, slots=True)
class OfferReady:
    """One level-up offer the oracle has finished collecting and nothing has carried yet.

    Owned by ``actor``, the one whose ``offer_request`` asked for it: only a
    connection that hosts that actor may carry it (#613).
    """

    offer_id: str
    actor: str
    candidates: tuple[Skill, ...]
    exhausted: bool


@dataclass(slots=True)
class _LinkState:
    """Process-lifetime link state, gathered so mutating it needs no ``global``."""

    engine: MotifEngine | None = None
    outbound_seq: int = 0
    delivery: dict[str, ActorDelivery] = field(default_factory=dict)
    pending_refresh: set[int] = field(default_factory=set)
    """Floors whose stored document has moved and whose refresh no connection has
    carried yet (C4). A set of floors rather than a per-actor map: a floor is a
    place, not a possession, and everyone standing on it needs the same news.
    """
    pending_offers: dict[str, OfferReady] = field(default_factory=dict)
    """Level-up offers collected but not yet carried (#141), by ``offer_id`` and
    oldest first. The ``offer`` frame still names no actor, only the ``offer_id``
    the game minted, but an offer is owned by the actor that requested it and is
    claimed only by a connection hosting that actor (#613): unlike a floor, a
    level-up is a possession. Bounded by ``MAX_PENDING_OFFERS``.
    """
    pending_actor_growth: set[str] = field(default_factory=set)
    """Actors whose vitals moved and whose growth frame no connection has carried
    yet (A2). Keyed by actor rather than by floor, unlike ``pending_refresh``:
    growth is a possession, not a place. This is the *live* path only -- losing
    it to a restart costs nothing now that ``hello`` reconstructs persisted
    growth for the actors the connecting client names.
    """
    pending_actor_taunts: set[str] = field(default_factory=set)
    """Actors whose taunt was just stored and whose live push no connection has
    carried yet (D-TAUNT). A set of its own rather than a reuse of
    ``pending_actor_growth``: a taunt is sent once, never with the growth, and
    losing it to a restart costs only the live push -- ``hello`` resends the
    stored row.
    """
    pending_actor_skills: set[str] = field(default_factory=set)
    """Actors whose skills' proficiency moved enough to push and whose
    ``refresh.skills`` no connection has carried yet (#784). Claimed per socket,
    like the taunts, by the actors that socket hosts. Losing it to a restart
    costs only the live push: the next ``hello`` sends every hello actor's
    figures from Postgres.
    """


_STATE = _LinkState()


def configure(engine: MotifEngine) -> None:
    """Hand the link the same engine the lifespan seeded from Postgres.

    The engine holds every actor's sliding window in memory, so the link must
    use the one the lifespan restored rather than build a second, empty one --
    a fresh engine would silently reset every actor's progress toward a
    crossing on the first connection after a restart.
    """
    _STATE.engine = engine


def reset() -> None:
    """Drop every actor's delivery state, the pending refreshes and the outbound counter.

    Process-lifetime state has no other owner, so a test that needs a clean one
    has nowhere else to ask.
    """
    _STATE.delivery.clear()
    _STATE.pending_refresh.clear()
    _STATE.pending_offers.clear()
    _STATE.pending_actor_growth.clear()
    _STATE.pending_actor_taunts.clear()
    _STATE.pending_actor_skills.clear()
    _STATE.outbound_seq = 0


def next_seq() -> int:
    """The next position in the oracle-to-game stream: monotonic, never restarted."""
    _STATE.outbound_seq += 1
    return _STATE.outbound_seq


def mark_refresh_due(floor: int) -> None:
    """Note that ``floor``'s stored document has moved and the game should re-read it.

    Recorded rather than pushed, because nothing pushes: the link only ever
    replies to an inbound frame (``api/link.py::_dispatch``), so delivery rides
    the next one -- the same shape ``_grants`` already uses for a grant nothing
    has carried yet. A backfill that lands while nobody is connected is
    therefore delivered on the next connection rather than lost.
    """
    _STATE.pending_refresh.add(floor)


def refreshes_due() -> list[int]:
    """Every floor still owed a refresh, shallowest first. Read-only; ``take_refreshes`` clears."""
    return sorted(_STATE.pending_refresh)


def take_refreshes() -> list[int]:
    """Every floor owed a refresh, claimed by the caller about to send them.

    Cleared on read rather than on acknowledgement, unlike a grant: re-reading a
    floor is idempotent and cheap, so a refresh lost to a dying socket costs one
    stale floor until the next backfill, while keeping them would resend the
    same refresh on every subsequent frame forever.
    """
    due = sorted(_STATE.pending_refresh)
    _STATE.pending_refresh.clear()
    return due


def mark_actor_growth_due(actor: str) -> None:
    """Note that ``actor``'s vitals moved and the game should be told (A2).

    Recorded rather than pushed, the same way a floor refresh is: the link only
    ever replies to an inbound frame, so the growth frame rides the next one.
    """
    _STATE.pending_actor_growth.add(actor)


def actor_growth_due() -> list[str]:
    """Every actor still owed a growth frame, in id order. Read-only; ``take_actor_growth`` clears."""
    return sorted(_STATE.pending_actor_growth)


def take_actor_growth() -> list[str]:
    """Every actor owed a growth frame, claimed by the caller about to send them.

    Cleared on read rather than on acknowledgement, like a refresh: vitals are
    an absolute value, so a frame lost to a dying socket is superseded by the
    next one rather than missed, and the following ``hello`` reconstructs the
    persisted figure regardless.
    """
    due = sorted(_STATE.pending_actor_growth)
    _STATE.pending_actor_growth.clear()
    return due


def mark_actor_taunt_due(actor: str) -> None:
    """Note that ``actor``'s taunt was just stored and a connected game should see it (D-TAUNT).

    Called from the taunt job's own background task, the way a backfill marks
    its floor due: the link only ever replies to an inbound frame, so the push
    rides the next one.
    """
    _STATE.pending_actor_taunts.add(actor)


def actor_taunt_due() -> list[str]:
    """Every actor still owed a taunt push, in id order. Read-only; ``take_actor_taunt_due`` clears."""
    return sorted(_STATE.pending_actor_taunts)


def take_actor_taunt_due(actors: Iterable[str] | None = None) -> list[str]:
    """Every actor owed a taunt push, claimed by the caller about to send them.

    When ``actors`` is supplied, only the matching actors are claimed. This is
    important because pending taunts belong to the connection that declared
    those actors in ``hello``, not to whichever socket happens to send the
    next frame. A push lost to a dying socket is not re-queued: ``hello``
    resends the stored taunt on the next connection, which is the only resend
    path.
    """
    due = sorted(_STATE.pending_actor_taunts if actors is None else _STATE.pending_actor_taunts.intersection(actors))
    _STATE.pending_actor_taunts.difference_update(due)
    return due


def mark_actor_skills_due(actor: str) -> None:
    """Note that ``actor``'s skills' proficiency should be pushed to a connected game (#784).

    Marked by a credited fire that moved a skill's displayed percent or took it
    off zero (``_mark_skills_due``), and by the post-ack sacrifice push when its
    send failed, so the next reply retries it.
    """
    _STATE.pending_actor_skills.add(actor)


def actor_skills_due() -> list[str]:
    """Every actor still owed a skills push, in id order. Read-only; ``take_actor_skills_due`` clears."""
    return sorted(_STATE.pending_actor_skills)


def take_actor_skills_due(actors: Iterable[str] | None = None) -> list[str]:
    """Every actor owed a skills push, claimed by the caller about to send them.

    Scoped by ``actors`` the way ``take_actor_taunt_due`` is: a skills push
    belongs to the connection that hosts the body, not to whichever socket
    sends the next frame. A push lost to a dying socket is not re-queued: the
    figures are absolute, so the next push or the next ``hello`` heals it.
    """
    due = sorted(_STATE.pending_actor_skills if actors is None else _STATE.pending_actor_skills.intersection(actors))
    _STATE.pending_actor_skills.difference_update(due)
    return due


def _proficiency_push_due(delta: skill_service.SkillProficiencyDelta) -> bool:
    """Whether one credited fire owes its actor a skills push (#784).

    Pushed when the displayed percent (``round_half_away_from_zero``, the
    game's ``roundi``) moved, or when the skill left zero. The second clause is
    D-SACRIFICE's: any skill above zero can pay, and the game gates on
    ``proficiency > 0.0`` with no tolerance, so its ledger must never read 0.0
    for a skill the oracle holds above zero. A drained row re-earns 0.5 only
    after dozens of fires, and the percent rule alone would push none of them.
    """
    before, after = delta.proficiency_before, delta.proficiency
    return round_half_away_from_zero(before) != round_half_away_from_zero(after) or before <= 0.0 < after


def _mark_skills_due(deltas: Sequence[skill_service.SkillProficiencyDelta]) -> None:
    """Mark each actor one of ``deltas`` owes a skills push (#784)."""
    for delta in deltas:
        if _proficiency_push_due(delta):
            mark_actor_skills_due(delta.actor)


def mark_offer_ready(offer_id: str, candidates: Sequence[Skill], *, actor: str, exhausted: bool) -> None:
    """Note that ``offer_id``'s collection finished and ``actor``'s game should be told (#141).

    Recorded rather than pushed, the same way a refresh is: collection ends in a
    background task, and the link only ever replies to an inbound frame. An
    offer whose candidates landed while nobody was connected therefore reaches
    the next connection that hosts ``actor`` instead of being lost. While a game
    idles in a level-up menu the frame it replies to is the ``ack`` the game
    polls with (#609).

    Marking an id again replaces the held offer, since a replayed request
    re-collects the same rows; the newer answer wins and goes to the back.
    """
    _STATE.pending_offers.pop(offer_id, None)
    _STATE.pending_offers[offer_id] = OfferReady(
        offer_id=offer_id, actor=actor, candidates=tuple(candidates), exhausted=exhausted
    )
    while len(_STATE.pending_offers) > MAX_PENDING_OFFERS:
        evicted = _STATE.pending_offers.pop(next(iter(_STATE.pending_offers)))
        LOGGER.warning(
            "link_offer_dropped",
            extra={
                **get_logging_context(),
                "actor": evicted.actor,
                "offer_id": evicted.offer_id,
                "reason": "capacity",
                "held": len(_STATE.pending_offers),
            },
        )


def take_ready_offers(actors: Iterable[str]) -> list[OfferReady]:
    """The collected offers owned by ``actors``, claimed by the caller about to send them.

    Only the offers whose requester the caller hosts are claimed; the rest wait
    for their own connection rather than riding whichever socket spoke next
    (#613). ``actors`` is required: an unscoped drain is the bug this replaced.

    Cleared on read rather than on acknowledgement, like a refresh and unlike a
    grant: an offer the player never saw is one they re-request, and the
    candidate rows it names are still there to re-collect from. Read by the
    reply to an event, a hello, an offer frame or a polling ``ack`` (#609).
    """
    owned = frozenset(actors)
    ready = [offer for offer in _STATE.pending_offers.values() if offer.actor in owned]
    for offer in ready:
        del _STATE.pending_offers[offer.offer_id]
    return ready


async def actors_with_undelivered_grants(session: AsyncSession) -> list[str]:
    """Every actor holding at least one granted skill, read straight from Postgres.

    The process-local ``_STATE.delivery`` map only knows actors *this* process
    has ingested an event for since it last started -- on a restart, or a hello
    landing on a different worker, that map is empty even though a
    ``GrantedSkill`` row is sitting in the database. Reserving ``_STATE.delivery``
    for dispatched/acked bookkeeping and discovering actors here instead is what
    makes "the very next hello resends every undelivered grant" true regardless
    of process history. Implicitly scoped to the single world this oracle
    instance serves (``core/config.py``) -- ``GrantedSkill`` carries no world
    column of its own because none is needed at v0.1.0.
    """
    result = await session.execute(select(col(GrantedSkill.actor)).distinct())
    return sorted(result.scalars().all())


def record_dispatch(actor: str, seq: int, skill_id: str) -> None:
    """Note that ``skill_id`` went out at ``seq``, still unconfirmed.

    A resend supersedes its own earlier dispatch: the old seq is dropped, so a
    late ack covering it cannot mark delivered a skill whose newer frame is
    still waiting to be confirmed.
    """
    delivery = _delivery_for(actor)
    for existing, existing_id in list(delivery.pending.items()):
        if existing_id == skill_id:
            del delivery.pending[existing]
    delivery.pending[seq] = skill_id
    LOGGER.info(
        "link_grant_dispatched",
        extra={**get_logging_context(), "actor": actor, "skill_id": skill_id, "seq": seq},
    )


def apply_ack(watermark: int) -> None:
    """Settle every dispatched grant at or below ``watermark``.

    Cumulative, and swept across every actor rather than one: the outbound seq
    is a property of the direction, not of an actor, so one watermark covers
    whatever it reaches.
    """
    for actor, delivery in _STATE.delivery.items():
        for seq in sorted(seq for seq in delivery.pending if seq <= watermark):
            skill_id = delivery.pending.pop(seq)
            delivery.sent_skill_ids.add(skill_id)
            LOGGER.info(
                "link_grant_confirmed",
                extra={**get_logging_context(), "actor": actor, "skill_id": skill_id, "watermark": watermark},
            )


async def ingest_events(session: AsyncSession, events: Sequence[Event]) -> list[OwedGrant]:
    """Credit, detect, enqueue -- then report the grants this link has yet to dispatch.

    The returned grants are the ones no frame has carried yet, so a caller can
    write each one straight out. Grants a frame already carried but no ack has
    covered are deliberately *not* returned here: resending those is ``hello``'s
    job, on a connection that can actually be believed.
    """
    if not events:
        return []

    deltas, vital_credited_actors = await credit_service.ingest(session, list(events))
    for grown in vital_credited_actors:
        mark_actor_growth_due(grown)
    # MotifEngine.ingest_batch has no event-id idempotency of its own -- it
    # unconditionally folds every event it's given into the sliding window and
    # the tracker score. The link buffer guarantees at-least-once delivery, so
    # an ordinary reconnect replays an event credit_service.ingest already
    # claimed; feeding it to the engine again would double-count it into a
    # crossing. Restrict to the events credit_service actually credited,
    # matching by consumed count rather than set membership -- a set test
    # would let both halves of a within-batch duplicate id through even
    # though credit_service.ingest only credited one of them.
    credited_id_counts = Counter(delta.event_id for delta in deltas)
    credited_events = []
    for event in events:
        if credited_id_counts.get(event.id, 0) > 0:
            credited_events.append(event)
            credited_id_counts[event.id] -= 1
    # The run's record (RFC 0010 D-MEMORY), folded from exactly the
    # events this call newly claimed -- the ledger is what keeps a replay from
    # counting twice. Here, before the engine, teaching and fires, because the
    # claim is already committed: a later step failing must not lose a fold
    # the replay can never redo. It takes no session of ours and never raises.
    await run_service.fold_events(settings.world_id, credited_events)
    # Sorted here too, not just inside ingest_batch (engine.py:231): a reconnect can replay a
    # buffered batch whose t_ticks values are older than what a prior call already folded (#105), and
    # ingest_batch's own sort only orders *this* batch -- it cannot fix disorder across separate
    # calls. Making the ordering contract explicit at the ingestion boundary, even though it is
    # redundant with ingest_batch's sort for a single call. Sorted into a copy, not in place --
    # the teaching and skill-fire loops below reuse credited_events and are order-sensitive
    # themselves (credit_fires' dormancy multiplier and evolution-attribution rely on this
    # batch's original arrival order, not t_ticks order).
    crossings = await _require_engine().ingest_batch(session, sorted(credited_events, key=lambda event: event.t_ticks))
    # RFC 0013 D-GRANT: a crossing on a motif its actor already holds a skill from grants nothing
    # new. The filter sits here and not inside ``invention_service.enqueue`` because the level-up
    # offer path shares that function and applies its own exclusion (``offer_service``).
    to_invent, skipped = await _partition_held_crossings(session, crossings)
    for crossing in to_invent:
        await invention_service.enqueue(session, crossing)
    # A fourth step on the same events, after the crossings rather than among
    # them: a social break is not a motif crossing, it is a body giving in, and
    # only the credited events are considered so a replayed frame cannot teach
    # the same skill twice.
    for event in credited_events:
        await teaching_service.maybe_enqueue_teaching(session, event)
    # A fifth step, on the same credited events and for the same replay reason:
    # the authority ran its own approximation of trigger matching (D-PREDICT)
    # and named the skills it fired. Credit is still computed here, by the
    # oracle, through the same path a natively-detected crossing takes.
    fires = await _skill_fires_for(session, credited_events)
    if fires:
        skill_deltas = await skill_service.credit_fires(session, fires)
        _mark_skills_due(skill_deltas)

    actors = {event.actor for event in events}
    for actor in actors:
        _delivery_for(actor)

    # A fifth step, on the windows rather than the events: mining asks what an
    # actor keeps doing, which is a question about the accumulated window the
    # engine already holds, not about this batch. Read from the engine rather
    # than re-queried, because the engine's copy is the one every crossing was
    # just judged against.
    await _offer_windows_to_the_miner(session, actors)

    LOGGER.info(
        "link_events_ingested",
        extra={
            **get_logging_context(),
            "events": len(events),
            "crossings": len(crossings),
            "crossings_skipped": len(skipped),
        },
    )
    return await undispatched_grants(session, actors)


async def _partition_held_crossings(
    session: AsyncSession, crossings: Sequence[MotifCrossing]
) -> tuple[list[MotifCrossing], list[MotifCrossing]]:
    """Split ``crossings`` into those to invent from and those whose actor already holds the motif (#783).

    Held is ``skill_service.held_motif_ids``, the level-up path's own definition, read once per
    distinct crossing actor (none when there are no crossings), so a held set is up front and a
    crossing enqueued earlier in the batch does not count for a later one. Order is preserved. A
    skipped crossing is already latched and persisted by the engine, so it does not fire again
    until its score decays and re-arms.
    """
    if not crossings:
        return list(crossings), []
    held = {
        actor: await skill_service.held_motif_ids(session, actor) for actor in sorted({c.actor for c in crossings})
    }
    to_invent: list[MotifCrossing] = []
    skipped: list[MotifCrossing] = []
    for crossing in crossings:
        if crossing.motif_id in held[crossing.actor]:
            skipped.append(crossing)
            LOGGER.info(
                LINK_CROSSING_SKIPPED_HELD,
                extra={
                    **get_logging_context(),
                    "actor": crossing.actor,
                    "motif_id": crossing.motif_id,
                    "score": crossing.score,
                    "reason": LINK_CROSSING_SKIP_REASON_HELD_MOTIF,
                },
            )
        else:
            to_invent.append(crossing)
    return to_invent, skipped


async def _skill_fires_for(session: AsyncSession, events: Sequence[Event]) -> list[SkillFire]:
    """Turn the skill ids an event names into the fires ``credit_fires`` credits.

    ``credit_fires`` is keyed on ``(actor, motif_id)`` rather than on a skill id,
    so each named skill is resolved back to the ``GrantedSkill.motif_id`` it was
    granted under -- which is what makes an authority-reported fire and an
    oracle-detected crossing credit identically.

    Two ids are dropped rather than raised on: one this world never granted, and
    one granted to somebody else. Both are the authority naming something whose
    fire the oracle cannot vouch for, and neither is worth failing a whole ingest
    batch over. Skipping the second matters more than it looks -- without it, an
    id belonging to another actor would still resolve to a motif this actor owns
    a skill on, and credit a fire that never happened.
    """
    skill_ids = {skill_id for event in events for skill_id in event.skills_fired}
    if not skill_ids:
        return []
    result = await session.execute(select(GrantedSkill).where(col(GrantedSkill.id).in_(skill_ids)))
    rows = {row.id: row for row in result.scalars().all()}
    fires: list[SkillFire] = []
    for event in events:
        for skill_id in event.skills_fired:
            row = rows.get(skill_id)
            if row is None or row.actor != event.actor:
                continue
            fires.append(
                SkillFire(
                    actor=event.actor,
                    motif_id=row.motif_id,
                    event_ids=(event.id,),
                    t_ticks=event.t_ticks,
                    event=event,
                )
            )
    return fires


async def undelivered_grants(session: AsyncSession, actors: Iterable[str]) -> list[OwedGrant]:
    """Every granted skill no ack has confirmed, dispatched or not -- what a ``hello`` resends."""
    return await _grants(session, actors, include_dispatched=True)


async def undispatched_grants(session: AsyncSession, actors: Iterable[str]) -> list[OwedGrant]:
    """Grants no frame has carried yet; what the reply to an ``offer_choice`` and an ``event`` send."""
    return await _grants(session, actors, include_dispatched=False)


async def _grants(session: AsyncSession, actors: Iterable[str], *, include_dispatched: bool) -> list[OwedGrant]:
    names = sorted(set(actors))
    owed: list[tuple[str, Skill]] = []
    if names:
        result = await session.execute(
            select(GrantedSkill).where(col(GrantedSkill.actor).in_(names)).order_by(col(GrantedSkill.id))
        )
        for row in result.scalars().all():
            delivery = _delivery_for(row.actor)
            if row.id in delivery.sent_skill_ids:
                continue
            if not include_dispatched and row.id in delivery.pending.values():
                continue
            owed.append((row.actor, Skill.model_validate(row.skill_json)))
    # Resolved here, before `send_grants`' capability filter, because only this
    # function holds the session: a grant that stays owed (held for a hello, or a
    # shape the game cannot read) is resolved, and may warn, again on each send.
    mined = {skill.trigger for _, skill in owed if skill.trigger.startswith(mining_service.MINED_ID_PREFIX)}
    documents = await resolve_mined_motifs(session, mined)
    grants = [OwedGrant(actor, skill, _mined_document(actor, skill, documents)) for actor, skill in owed]
    # The link's websocket route injects one session for the connection's
    # whole lifetime and then sits idle in `receive_text()` between frames, so
    # a read with no explicit commit leaves that session idle-in-transaction
    # for as long as the socket then sits idle. Committed unconditionally --
    # not just when `names` produced a select above -- because
    # `actors_with_undelivered_grants`'s own select on this same session runs
    # immediately before this function on the `hello` path and needs the same
    # close. Both are read-only, so a commit and a rollback are equally
    # correct; commit matches the rest of the module's convention.
    await session.commit()
    return grants


def _mined_document(actor: str, skill: Skill, documents: Mapping[str, AnyMotif]) -> AnyMotif | None:
    """The document a grant of ``skill`` carries: its ``mined:`` trigger's, or ``None``.

    A shipped trigger needs none (the game ships it). A ``mined:`` trigger with
    no usable document -- no active row, a row that no longer compiles, or one
    whose document names another id -- is sent without one rather than held, so
    the skill still applies and only its trigger stays unresolved on the game;
    that is logged ``link_grant_motif_unresolved``, never with model text.
    """
    if not skill.trigger.startswith(mining_service.MINED_ID_PREFIX):
        return None
    motif = documents.get(skill.trigger)
    if motif is not None and motif.id == skill.trigger:
        return motif
    LOGGER.warning(
        "link_grant_motif_unresolved",
        extra={**get_logging_context(), "motif_id": skill.trigger, "actor": actor, "skill_id": skill.id},
    )
    return None


async def _offer_windows_to_the_miner(session: AsyncSession, actors: Iterable[str]) -> None:
    """Hand each touched actor's window to ``mining_service``, and never fail the batch for it.

    Mining is opportunistic; ingest is not. The frame this runs inside owes the
    game its crossings and its grants, and a miner that fell over -- a model
    that is down, a window that will not summarise -- must not cost the batch
    either. Logged and swallowed per actor, so one bad window does not stop the
    others being offered.
    """
    windows = _require_engine().actor_windows(actors)
    for actor, events in windows.items():
        try:
            await mining_service.maybe_schedule(session, actor, events)
        except Exception:
            LOGGER.exception("mining_schedule_failed", extra={**get_logging_context(), "actor": actor})


def _delivery_for(actor: str) -> ActorDelivery:
    return _STATE.delivery.setdefault(actor, ActorDelivery())


def add_mined_motif(compiled: CompiledMotif) -> None:
    """Start scoring a motif the miner just activated, on the engine the lifespan configured.

    A pass-through, but not a pointless one: ``mining_service`` must not hold
    the engine itself. The link owns the process-lifetime engine reference
    (``configure``), and a second module reaching for it would be a second
    place that could end up holding a different one.
    """
    _require_engine().add_motifs([compiled])


def _require_engine() -> MotifEngine:
    if _STATE.engine is None:
        msg = "link_service.configure was never called; the lifespan owns that"
        raise RuntimeError(msg)
    return _STATE.engine
