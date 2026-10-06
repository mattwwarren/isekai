"""The oracle's run: bound on hello, closed once, and the record folded into it.

RFC 0010 D-RUN and D-MEMORY (proposed; ARCHITECTURE.md entry pending #538).
The game names a run on ``hello.run`` and ends it with ``run_ended``; between
the two, what happens on the stair is folded into the run's ``record``
(``domain/run_record.py``).

**Binding and closing** run on the host session the link hands over, and
commit before returning, so the host never holds a ``run`` row lock past the
call (``db/LOCK_ORDER.md``, rank 7). The rules, in one place:

* a hello with no ``run`` binds nothing (the caller never gets here);
* a hello naming a new run creates its row; if it names bodies, every other
  open run in the world holding one of them gets an ``abandoned`` candidate
  in the transition audit, but remains open until its trusted ``run_ended``;
* a hello naming no bodies creates the row if it is new, abandons nothing and
  unions nothing;
* a repeat hello naming an open run unions any new bodies in (R8), and creates
  and abandons nothing;
* a hello naming a closed run changes nothing;
* ``run_ended`` closes a run at most once, inserting it already closed if no
  hello ever named it. Every transition candidate is retained in the
  append-only ``run_transition`` audit table.

**Folding** takes no host session at all (R9). Each of the three entry points
-- ``fold_events`` from ``link_service.ingest_events``, ``fold_death`` from the
link's death frame, ``fold_rite`` from ``invention.service._grant`` -- hands
its facts to one seam, ``_fold``, which opens a short-lived session of its own,
commits, and swallows any failure into ``run_fold_failed``. A fold therefore
never fails the ingest, the death or the grant it rides on, and can neither
roll back nor expire anything the host holds.

A fold is **routed** by world and body, never by connection (R3): the newest
open run in the world whose bodies intersect the facts' bodies, else the
newest open run in the world, else nothing (``run_fold_skipped``). "Newest" is
``started_at`` descending with ``run_id`` as the tie-break (R10), so the run a
fold lands in -- and so the rendered record -- never depends on row order.

A frame that names no run -- ``meditate`` -- is placed by ``open_run_for_actor``,
which is ``_route`` plus one refusal: a newer open run naming no bodies makes
the actor's run ambiguous, and the caller keys on something else.

Player identity is not settled here (#503, #499): ``player:<peer_id>`` can
change across reconnects and a listen host is always ``player:1``. A frame
with no intersecting body therefore lands in the newest open run of the world
and can credit another party's run; a stale open run is outranked by
intersection and recency, turns nothing, and is closed by the next new-run
hello that intersects it.

Two known losses, both at-most-once and never double-counting: a frame that
arrives ahead of the very first hello of its run has no row to land on and is
dropped (the ledger has already claimed it), and a crash between
``credit_service.ingest``'s commit and the fold's commit loses that batch's
counts.
"""

from __future__ import annotations

import logging
from collections.abc import Callable, Iterable, Sequence
from collections.abc import Set as AbstractSet
from dataclasses import dataclass

import sqlalchemy as sa
from sqlalchemy import select
from sqlalchemy.dialects.postgresql import insert
from sqlalchemy.ext.asyncio import AsyncSession
from sqlmodel import col

from isekai_oracle.contract.event import Event
from isekai_oracle.contract.floor import Floor
from isekai_oracle.contract.link_message import DeathPayload, RunEndedPayload
from isekai_oracle.contract.skill import Skill
from isekai_oracle.core.logging import get_logging_context
from isekai_oracle.db import session as db_session
from isekai_oracle.domain import run_record, social
from isekai_oracle.domain.run_record import Fact, RiteGranted
from isekai_oracle.floors import service as floor_service
from isekai_oracle.models.run import Run, RunReason, RunTransition

LOGGER = logging.getLogger(__name__)

SKIPPED_NO_OPEN_RUN = "no_open_run"
SKIPPED_RUN_CLOSED = "run_closed"


@dataclass(frozen=True, slots=True)
class BindOutcome:
    """What one hello did to its run: created it, found it closed, joined bodies to it, abandoned others."""

    created: bool
    closed: bool
    joined: int
    abandoned: tuple[str, ...]


@dataclass(frozen=True, slots=True)
class CloseOutcome:
    """Whether this ``run_ended`` closed its run, inserted it closed, or found it already closed (and how)."""

    closed: bool
    inserted: bool
    prior_reason: RunReason | None


async def bind_run(session: AsyncSession, world: str, run_id: str, actors: Sequence[str]) -> BindOutcome:
    """Bind a hello to the run it names, by the rules in the module docstring. Commits."""
    await _lock_world(session, world)
    incoming = run_record.merge_actors([], actors)
    created = await _insert_open(session, world, run_id, incoming)
    closed = False
    joined = 0
    abandoned: tuple[str, ...] = ()
    if not created:
        closed, joined = await _join(session, world, run_id, incoming)
    elif incoming:
        abandoned = await _abandon_overlapping(session, world, run_id, incoming)
    await session.commit()

    context = get_logging_context()
    LOGGER.info(
        "link_run_bound",
        extra={
            **context,
            "world": world,
            "run": run_id,
            # Not "created": that name is LogRecord's own timestamp, and logging refuses to overwrite it.
            "run_created": created,
            "closed": closed,
            "actors_joined": joined,
            "actor_count": len(actors),
            "abandoned": len(abandoned),
        },
    )
    for other in abandoned:
        LOGGER.info("link_run_abandoned", extra={**context, "world": world, "run": other, "by_run": run_id})
    return BindOutcome(created=created, closed=closed, joined=joined, abandoned=abandoned)


async def close_run(session: AsyncSession, world: str, payload: RunEndedPayload) -> CloseOutcome:
    """Close ``payload.run`` at most once, inserting it closed if no hello named it. Commits.

    One statement: an insert that, on conflict, updates only the requested
    ``world`` and an open row. Postgres re-evaluates
    that predicate against the row it waited on, so two racing closers cannot
    both close, and no row comes back when a trusted close already settled the
    run. ``xmax = 0`` on the returned row tells an insert from an update.
    ``actors`` becomes the frame's own sorted list -- the game's authoritative
    account of the run's bodies.
    """
    prior_result = await session.execute(
        select(col(Run.reason)).where(col(Run.world) == world, col(Run.run_id) == payload.run).with_for_update()
    )
    prior = prior_result.scalar_one_or_none()
    values = insert(Run).values(
        run_id=payload.run,
        world=world,
        actors=run_record.merge_actors([], payload.actors),
        ended_at=sa.func.now(),
        reason=RunReason(payload.reason),
        deepest_floor=payload.deepest_floor,
    )
    statement = values.on_conflict_do_update(
        index_elements=[col(Run.run_id)],
        set_={
            "ended_at": sa.func.now(),
            "reason": values.excluded.reason,
            "deepest_floor": values.excluded.deepest_floor,
            "actors": values.excluded.actors,
        },
        where=sa.and_(col(Run.world) == world, col(Run.ended_at).is_(None)),
    ).returning(sa.literal_column("xmax = 0", type_=sa.Boolean).label("inserted"))
    closing = (await session.execute(statement)).first()
    if closing is None:
        prior = (
            await session.execute(
                select(col(Run.reason)).where(col(Run.world) == world, col(Run.run_id) == payload.run)
            )
        ).scalar_one_or_none()
    else:
        session.add(
            RunTransition(
                world=world,
                run_id=payload.run,
                triggering_run_id=payload.run,
                source_frame=payload.epoch,
                prior_reason=None if prior is None else prior.value,
                new_reason=payload.reason,
                actor_match_basis=None,
            )
        )
    await session.commit()

    fields = {**get_logging_context(), "world": world, "run": payload.run, "reason": payload.reason}
    if closing is None:
        LOGGER.info("link_run_ended_ignored", extra={**fields, "prior_reason": None if prior is None else prior.value})
        return CloseOutcome(closed=False, inserted=False, prior_reason=prior)
    inserted = bool(closing.inserted)
    LOGGER.info(
        "link_run_ended", extra={**fields, "deepest_floor": payload.deepest_floor, "inserted_closed": inserted}
    )
    return CloseOutcome(closed=True, inserted=inserted, prior_reason=None)


async def fold_events(world: str, events: Sequence[Event]) -> None:
    """Fold the events ``credit_service.ingest`` newly claimed. Never raises; takes no host session.

    Only newly claimed events may be passed: verb counts are the record's one
    counted fact, and the ledger is what keeps a replay from counting twice.
    """
    bodies = {event.actor for event in events if event.actor.startswith(social.PLAYER_ACTOR_PREFIX)}
    await _fold(world, bodies, lambda: [fact for event in events for fact in run_record.event_facts(event)])


async def fold_death(world: str, death: DeathPayload) -> None:
    """Fold a persona's or a bravest's death, routed by its killer. Never raises; takes no host session.

    The killer is the body to route by: the victim's ``npc:`` or
    ``enemy:miniboss:`` id is never one of a run's bodies. A replayed death
    re-applies identical values, so it needs no ledger.
    """
    await _fold(world, {death.killer}, lambda: run_record.death_facts(death))


async def fold_rite(world: str, actor: str, skill: Skill, motif_id: str) -> None:
    """Fold a granted skill -- a first grant or an evolution -- into its player's run. Never raises.

    Only a player's grant is a Rite of the run: an NPC accrues skills too
    (D-NPC), and with no body of its own in any run it would only land in the
    newest one by the fallback. A grant completing after its run closed finds
    no open run of its own and folds nowhere it belongs.
    """
    if not actor.startswith(social.PLAYER_ACTOR_PREFIX):
        return
    await _fold(world, {actor}, lambda: [RiteGranted(skill_id=skill.id, name=skill.name, motif=motif_id)])


async def get_run(session: AsyncSession, world: str, run_id: str) -> Run | None:
    """One run's row, or ``None``. The only reader of the table outside this module's own writes."""
    result = await session.execute(select(Run).where(col(Run.world) == world, col(Run.run_id) == run_id))
    row: Run | None = result.scalar_one_or_none()
    return row


async def open_run_for_actor(session: AsyncSession, world: str, actor: str) -> str | None:
    """The open run ``actor``'s body is in, or ``None`` when that cannot be said (#283).

    RFC 0010 D-RUN (proposed; ARCHITECTURE.md entry pending #538). For a frame
    that names no run -- ``meditate`` carries none -- so the caller can key
    something on one. Found by world and actor only, never by connection: a
    replayed frame lands ahead of its reconnect's hello, when a connection
    names no run or a stale one.

    It is ``_route`` over ``{actor}``, with one refusal (R4). A stale open run
    can hold the body while a newer open run, bound by a hello that named no
    bodies, is the descent the body is really in, and ``_route`` alone would
    answer the stale one. So when a run naming no bodies sits ahead of the
    routed run in ``_route``'s own order (``started_at`` descending, ``run_id``
    ascending), the answer is ambiguous and is ``None``. A bodyless run older
    than the routed one is ignored. A routed run that closed between the two
    reads is ``None`` too, and a closed run is never returned.

    Player identity is not settled (#503, #499; R5): ``player:<peer_id>`` can
    change across a reconnect and a listen host is always ``player:1``. With no
    body intersecting, ``_route`` falls to the newest open run and so does this
    -- best-effort, never a refusal to answer. A caller treats ``None`` as
    "key on something else", never as an error.

    Takes no lock and does not commit: two plain reads, so the caller's session
    keeps whatever transaction state it had.
    """
    routed = await _route(session, world, {actor})
    if routed is None:
        return None
    result = await session.execute(
        select(col(Run.run_id), col(Run.actors))
        .where(col(Run.world) == world, col(Run.ended_at).is_(None))
        .order_by(col(Run.started_at).desc(), col(Run.run_id))
    )
    rows: list[tuple[str, list[str]]] = [(run_id, held) for run_id, held in result.all()]
    for run_id, held in rows:
        if run_id == routed:
            return run_id
        if not held:
            return None
    return None


async def _lock_world(session: AsyncSession, world: str) -> None:
    """Serialize binding's insert-and-abandon decision for one world."""
    await session.execute(select(sa.func.pg_advisory_xact_lock(sa.func.hashtextextended(world, 0))))


async def _insert_open(session: AsyncSession, world: str, run_id: str, actors: list[str]) -> bool:
    """Insert ``run_id`` open, or nothing if it exists. Whether this call created it."""
    result = await session.execute(
        insert(Run)
        .values(run_id=run_id, world=world, actors=actors)
        .on_conflict_do_nothing(index_elements=[col(Run.run_id)])
        .returning(col(Run.run_id))
    )
    return result.scalar_one_or_none() is not None


async def _join(session: AsyncSession, world: str, run_id: str, incoming: list[str]) -> tuple[bool, int]:
    """Union ``incoming`` into an existing open run. ``(closed, joined)``; a closed run is never touched."""
    result = await session.execute(
        select(Run)
        .where(col(Run.world) == world, col(Run.run_id) == run_id)
        .with_for_update()
        .execution_options(populate_existing=True)
    )
    row: Run | None = result.scalar_one_or_none()
    if row is None:
        return True, 0
    if row.ended_at is not None:
        return True, 0
    merged = run_record.merge_actors(row.actors, incoming)
    if merged == row.actors:
        return False, 0
    joined = len(set(merged) - set(row.actors))
    row.actors = merged
    return False, joined


async def _abandon_overlapping(session: AsyncSession, world: str, run_id: str, actors: list[str]) -> tuple[str, ...]:
    """Record an ``abandoned`` candidate for every overlapping open run.

    The candidate is deliberately not written to ``Run``: a live run must keep
    folding until its trusted ``run_ended`` arrives. Rows are locked in
    ``run_id`` order, the rank's own internal sort (``db/LOCK_ORDER.md``).
    """
    result = await session.execute(
        select(col(Run.run_id), col(Run.actors))
        .where(col(Run.world) == world, col(Run.ended_at).is_(None), col(Run.run_id) != run_id)
        .order_by(col(Run.run_id))
        .with_for_update()
    )
    bodies = set(actors)
    abandoned: tuple[str, ...] = tuple(other for other, held in result.all() if not bodies.isdisjoint(held))
    if abandoned:
        for other in abandoned:
            session.add(
                RunTransition(
                    world=world,
                    run_id=other,
                    triggering_run_id=run_id,
                    source_frame="hello",
                    prior_reason=None,
                    new_reason=RunReason.ABANDONED.value,
                    actor_match_basis="actor_intersection",
                )
            )
    return abandoned


async def _fold(world: str, bodies: AbstractSet[str], build: Callable[[], Iterable[Fact]]) -> None:
    """The one fold seam: name the facts, route them, apply them, commit -- in a session of its own.

    ``build`` is called inside the guard, so even translating a frame into facts
    cannot fail the caller. No facts, no session: a batch of nobody's events
    costs nothing. Names are read from the floor documents before any lock, and
    the only lock taken is the target run's row, so this transaction never
    waits while holding anything else.
    """
    facts: list[Fact] = []
    target: str | None = None
    try:
        facts = list(build())
        if not facts:
            return
        async with db_session.async_session_maker() as session:
            named = await _named(session, world, facts)
            target = await _route(session, world, bodies)
            if target is None:
                _log_skipped(world, facts, SKIPPED_NO_OPEN_RUN)
                return
            if not await _apply(session, world, target, named):
                _log_skipped(world, facts, SKIPPED_RUN_CLOSED)
    except Exception:
        LOGGER.exception(
            "run_fold_failed", extra={**get_logging_context(), "world": world, "facts": len(facts), "run": target}
        )


async def _named(session: AsyncSession, world: str, facts: list[Fact]) -> list[Fact]:
    """``facts`` with every name their floors' documents supply, each document read once."""
    floors = sorted({floor for fact in facts if (floor := run_record.name_floor(fact)) is not None})
    documents = {floor: await _read_floor(session, world, floor) for floor in floors}
    named: list[Fact] = []
    for fact in facts:
        floor = run_record.name_floor(fact)
        named.append(fact if floor is None else run_record.resolve_names(fact, documents[floor]))
    return named


async def _read_floor(session: AsyncSession, world: str, floor: int) -> Floor | None:
    """A floor's document for naming only: one that needs migrating names nothing, rather than failing the fold."""
    try:
        return await floor_service.read_floor(session, world, floor)
    except floor_service.FloorMigrationRequiredError:
        return None


async def _route(session: AsyncSession, world: str, bodies: AbstractSet[str]) -> str | None:
    """The open run a fold lands in: newest with an intersecting body, else newest, else ``None``."""
    result = await session.execute(
        select(col(Run.run_id), col(Run.actors))
        .where(col(Run.world) == world, col(Run.ended_at).is_(None))
        .order_by(col(Run.started_at).desc(), col(Run.run_id))
    )
    rows: list[tuple[str, list[str]]] = [(run_id, held) for run_id, held in result.all()]
    for run_id, held in rows:
        if not bodies.isdisjoint(held):
            return run_id
    return rows[0][0] if rows else None


async def _apply(session: AsyncSession, world: str, run_id: str, facts: list[Fact]) -> bool:
    """Lock ``run_id`` if it is still open, fold ``facts`` into it, commit. False when it closed meanwhile."""
    result = await session.execute(
        select(Run)
        .where(col(Run.world) == world, col(Run.run_id) == run_id, col(Run.ended_at).is_(None))
        .with_for_update()
        .execution_options(populate_existing=True)
    )
    row: Run | None = result.scalar_one_or_none()
    if row is None:
        return False
    record = run_record.load(row.record)
    for fact in facts:
        run_record.apply(record, fact)
    # A new dict, assigned: JSONB has no in-place change tracking.
    row.record = dict(record)
    deepest = run_record.aggregate(record).deepest
    if deepest is not None and deepest > row.deepest_floor:
        row.deepest_floor = deepest
    await session.commit()
    return True


def _log_skipped(world: str, facts: list[Fact], why: str) -> None:
    LOGGER.info("run_fold_skipped", extra={**get_logging_context(), "world": world, "facts": len(facts), "why": why})
