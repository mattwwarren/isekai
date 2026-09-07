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
"""

from __future__ import annotations

import logging
from collections import Counter
from collections.abc import Iterable, Sequence
from dataclasses import dataclass, field

from sqlalchemy import select
from sqlalchemy.ext.asyncio import AsyncSession
from sqlmodel import col

from isekai_oracle.contract.event import Event
from isekai_oracle.contract.skill import Skill
from isekai_oracle.core.logging import get_logging_context
from isekai_oracle.invention import service as invention_service
from isekai_oracle.models.skill import GrantedSkill
from isekai_oracle.motifs.engine import MotifEngine
from isekai_oracle.services import credit_service

LOGGER = logging.getLogger(__name__)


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


@dataclass(slots=True)
class _LinkState:
    """Process-lifetime link state, gathered so mutating it needs no ``global``."""

    engine: MotifEngine | None = None
    outbound_seq: int = 0
    delivery: dict[str, ActorDelivery] = field(default_factory=dict)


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
    """Drop every actor's delivery state and the outbound counter.

    Process-lifetime state has no other owner, so a test that needs a clean one
    has nowhere else to ask.
    """
    _STATE.delivery.clear()
    _STATE.outbound_seq = 0


def next_seq() -> int:
    """The next position in the oracle-to-game stream: monotonic, never restarted."""
    _STATE.outbound_seq += 1
    return _STATE.outbound_seq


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


async def ingest_events(session: AsyncSession, events: Sequence[Event]) -> list[tuple[str, Skill]]:
    """Credit, detect, enqueue -- then report the grants this link has yet to dispatch.

    The returned grants are the ones no frame has carried yet, so a caller can
    write each one straight out. Grants a frame already carried but no ack has
    covered are deliberately *not* returned here: resending those is ``hello``'s
    job, on a connection that can actually be believed.
    """
    if not events:
        return []

    deltas = await credit_service.ingest(session, list(events))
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
    crossings = await _require_engine().ingest_batch(session, credited_events)
    for crossing in crossings:
        await invention_service.enqueue(session, crossing)

    actors = {event.actor for event in events}
    for actor in actors:
        _delivery_for(actor)

    LOGGER.info(
        "link_events_ingested",
        extra={**get_logging_context(), "events": len(events), "crossings": len(crossings)},
    )
    return await _grants(session, actors, include_dispatched=False)


async def undelivered_grants(session: AsyncSession, actors: Iterable[str]) -> list[tuple[str, Skill]]:
    """Every granted skill no ack has confirmed, dispatched or not -- what a ``hello`` resends."""
    return await _grants(session, actors, include_dispatched=True)


async def _grants(
    session: AsyncSession, actors: Iterable[str], *, include_dispatched: bool
) -> list[tuple[str, Skill]]:
    names = sorted(set(actors))
    grants: list[tuple[str, Skill]] = []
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
            grants.append((row.actor, Skill.model_validate(row.skill_json)))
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


def _delivery_for(actor: str) -> ActorDelivery:
    return _STATE.delivery.setdefault(actor, ActorDelivery())


def _require_engine() -> MotifEngine:
    if _STATE.engine is None:
        msg = "link_service.configure was never called; the lifespan owns that"
        raise RuntimeError(msg)
    return _STATE.engine
