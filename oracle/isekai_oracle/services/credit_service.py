"""Event ingest and proficiency persistence (RFC 0001 D-CREDIT, R9).

The math lives in :mod:`isekai_oracle.domain.credit`; this module owns only
the ordering, the idempotency ledger, the row locks, and the writes.

Ingest also advances each actor's recorded depth, which is what tells the
oracle to build the floor below (D-FLOOR). That generation runs *after* the
commit, in its own session, so a floor that fails to build cannot roll back
the credit the player already earned. Two tables are now locked in one
transaction, so ``db/LOCK_ORDER.md`` fixes the order between them.
"""

from __future__ import annotations

import logging
from collections import defaultdict

from sqlalchemy import select, tuple_
from sqlalchemy.dialects.postgresql import insert as pg_insert
from sqlalchemy.ext.asyncio import AsyncSession
from sqlmodel import col

from isekai_oracle.contract.common import Verb
from isekai_oracle.contract.event import Event
from isekai_oracle.core.config import settings
from isekai_oracle.core.logging import get_logging_context
from isekai_oracle.core.metrics import verb_proficiency_updates_total
from isekai_oracle.db import session as db_session
from isekai_oracle.domain.credit import proficiency_from_use_count, use_count_delta
from isekai_oracle.floors.service import on_floor_entered
from isekai_oracle.models.actor_progress import ActorProgress
from isekai_oracle.models.ingested_event import IngestedEvent
from isekai_oracle.models.verb_proficiency import ProficiencyDelta, VerbProficiency

LOGGER = logging.getLogger(__name__)


def _group_by_actor(events: list[Event]) -> dict[str, list[Event]]:
    """Bucket events per actor, each bucket ordered by ``t_ms``.

    Credit is order-sensitive only in what each event's snapshot reports, but
    R9 makes per-actor ``t_ms`` order the contract, so a caller handing us a
    batch out of order still gets a coherent history back.
    """
    grouped: dict[str, list[Event]] = defaultdict(list)
    for event in events:
        grouped[event.actor].append(event)
    return {actor: sorted(actor_events, key=lambda event: event.t_ms) for actor, actor_events in grouped.items()}


async def _lock_rows(session: AsyncSession, pairs: list[tuple[str, Verb]]) -> dict[tuple[str, Verb], VerbProficiency]:
    """Lock every ``(actor, verb)`` row in ``pairs``, sorted internally, in two statements.

    The insert is the same claim idiom as the ledger: it settles the first-write
    race so the following select is guaranteed a row to lock. Holding those
    locks for the read-modify-write is what keeps two ingest paths (a live
    stream and a backfill, say) from losing one another's ``use_count``
    increment.

    Sorting inside the function (mirroring ``_claim_events``) means any
    caller, present or future, gets the deadlock-safety guarantee regardless
    of what order it passes ``pairs`` in: two concurrent ``ingest`` batches
    that both lock through this function can never form the circular wait a
    Postgres deadlock needs. The order is now the select's ``ORDER BY``, which
    Postgres locks rows in, rather than a Python loop -- so the guarantee
    survives the batching that removed the per-pair round trip.
    """
    if not pairs:
        # values([]) compiles to INSERT ... DEFAULT VALUES, a real one-row
        # insert of column defaults, so an empty batch cannot be left to the
        # statement to no-op.
        return {}
    sorted_pairs = sorted(pairs, key=lambda pair: (pair[0], pair[1].value))
    await session.execute(
        pg_insert(VerbProficiency)
        .values(
            [
                {"actor": actor, "verb": verb, "use_count": 0.0, "proficiency": proficiency_from_use_count(0.0)}
                for actor, verb in sorted_pairs
            ]
        )
        .on_conflict_do_nothing(index_elements=["actor", "verb"])
    )
    result = await session.execute(
        select(VerbProficiency)
        .where(tuple_(col(VerbProficiency.actor), col(VerbProficiency.verb)).in_(sorted_pairs))
        .order_by(col(VerbProficiency.actor), col(VerbProficiency.verb))
        .with_for_update()
        .execution_options(populate_existing=True)
    )
    return {(row.actor, row.verb): row for row in result.scalars().all()}


async def _select_actor_progress_rows(
    session: AsyncSession, actors: set[str], *, for_update: bool
) -> dict[str, ActorProgress]:
    """Create and select actor progress rows, optionally holding their locks.

    The production ingest path asks for ``FOR UPDATE``; the concurrency test
    that isolates the following ``verb_proficiency`` lock uses the same query
    shape without that clause. Keeping the insert, sort, and refresh behavior
    here prevents the test double from drifting away from the code it models.
    """
    if not actors:
        return {}
    sorted_actors = sorted(actors)
    await session.execute(
        pg_insert(ActorProgress)
        .values([{"actor": actor} for actor in sorted_actors])
        .on_conflict_do_nothing(index_elements=["actor"])
    )
    statement = (
        select(ActorProgress).where(col(ActorProgress.actor).in_(sorted_actors)).order_by(col(ActorProgress.actor))
    )
    if for_update:
        statement = statement.with_for_update()
    result = await session.execute(statement.execution_options(populate_existing=True))
    return {row.actor: row for row in result.scalars().all()}


async def _lock_actor_progress_rows(session: AsyncSession, actors: set[str]) -> dict[str, ActorProgress]:
    """Lock every actor's progress row, sorted by ``actor``, creating it first.

    Sorted internally for the same reason ``_lock_rows`` is, and taken before
    it: ``db/LOCK_ORDER.md`` ranks ``actor_progress`` ahead of
    ``verb_proficiency`` so two transactions touching both cannot form the
    circular wait a Postgres deadlock needs.
    """
    return await _select_actor_progress_rows(session, actors, for_update=True)


def _advance_progress(rows: dict[str, ActorProgress], events: list[Event]) -> list[int]:
    """Move each actor to the deepest floor in the batch, returning the floors reached.

    Depth only ever increases: a late event from a shallower floor is a
    reordering, not a retreat, and re-triggering generation for a floor the
    player has already left would be work with nothing waiting on it.
    """
    deepest: dict[str, int] = defaultdict(int)
    for event in events:
        deepest[event.actor] = max(deepest[event.actor], event.ctx.floor)

    reached: list[int] = []
    for actor, floor in deepest.items():
        row = rows[actor]
        if floor > row.last_seen_floor:
            row.last_seen_floor = floor
            reached.append(floor)
    return reached


async def _generate_floors_below(floors: list[int]) -> None:
    """Build the floor under each newly reached depth, in a session of our own.

    Opened after ``ingest``'s commit and never reusing its session: the whole
    point is that a floor failing to build cannot undo credit that has already
    landed. ``on_floor_entered`` swallows its own failures, so this returns
    normally even when nothing was generated.
    """
    if not floors:
        return
    async with db_session.async_session_maker() as fanout_session:
        for floor in sorted(set(floors)):
            await on_floor_entered(fanout_session, settings.world_id, floor)


async def _claim_events(session: AsyncSession, event_ids: set[str]) -> dict[str, bool]:
    """Claim every event id in ``event_ids`` in one statement, in canonical sorted order.

    ``ON CONFLICT DO NOTHING ... RETURNING`` makes the check and the claim
    atomic, so two concurrent ingest calls carrying the same event cannot both
    decide they are the first. Postgres inserts the rows in the order they are
    given, so sorting the values is what fixes the claim order.

    Callers are responsible for passing the full id set (not pre-sorted): this
    function sorts internally, so two concurrent ``ingest`` calls sharing
    overlapping ids always claim in the same global order and can never form
    the circular wait a Postgres deadlock needs — the same reasoning
    ``_lock_rows`` applies to ``verb_proficiency``.
    """
    if not event_ids:
        # See _lock_rows: values([]) is an insert, not a no-op.
        return {}
    sorted_ids = sorted(event_ids)
    result = await session.execute(
        pg_insert(IngestedEvent)
        .values([{"event_id": event_id} for event_id in sorted_ids])
        .on_conflict_do_nothing(index_elements=["event_id"])
        .returning(col(IngestedEvent.event_id))
    )
    won = set(result.scalars().all())
    return {event_id: event_id in won for event_id in sorted_ids}


def _credit_event(event: Event, use_count: float) -> ProficiencyDelta:
    """Snapshot one event's credit against the running total it applies to.

    Pure: the row's new value is carried in the returned delta and written by
    ``ingest``'s single bulk upsert, rather than mutated on an ORM instance for
    the unit of work to flush one statement per row.
    """
    credit = use_count_delta(event)
    total = use_count + credit
    return ProficiencyDelta(
        actor=event.actor,
        verb=event.verb,
        event_id=event.id,
        use_count=total,
        proficiency=proficiency_from_use_count(total),
        credit=credit,
    )


async def ingest(session: AsyncSession, events: list[Event]) -> list[ProficiencyDelta]:
    """Credit a batch of events to per-actor, per-verb proficiency.

    Idempotent on ``event.id``: a replayed event is skipped entirely, credits
    nothing, and increments no metric. Returns one delta per *credited* event,
    in per-actor ``t_ms`` order -- each delta's ``event_id`` is what lets a
    caller recover exactly which input events were newly credited (as opposed
    to a within-batch or cross-call duplicate), for folding into a downstream
    consumer that has no idempotency guarantee of its own.

    Ledger claims happen first, in a canonical ``event.id`` sort — independent
    of the per-actor ``t_ms`` order used below to build ``surviving`` — so two
    concurrent ``ingest`` calls sharing overlapping event ids always claim
    them in the same global order and can never form the circular wait a
    Postgres deadlock needs on ``ingested_event``, the same reasoning
    ``_lock_rows`` applies to ``verb_proficiency``.

    Row locks for every distinct ``(actor, verb)`` pair among the *surviving*
    (non-duplicate) events are acquired up front, sorted, before any credit is
    applied — independent of the per-actor ``t_ms`` order used below to apply
    them. See ``_lock_rows``. Duplicate detection runs first so an
    all-duplicate batch (a pure backfill replay) takes zero row locks, instead
    of locking every pair in the input only to credit none of them.

    Each surviving actor's ``actor_progress`` row is locked first, ahead of
    ``verb_proficiency``, per ``db/LOCK_ORDER.md``. Any actor whose depth
    increased triggers generation of the floor below — after the commit, in a
    separate session, and never raising into this function's return.
    """
    deltas: list[ProficiencyDelta] = []
    skipped_duplicates = 0
    surviving: list[Event] = []

    claimed = await _claim_events(session, {event.id for event in events})

    seen_ids: set[str] = set()
    for actor_events in _group_by_actor(events).values():
        for event in actor_events:
            if event.id in seen_ids or not claimed[event.id]:
                skipped_duplicates += 1
                continue
            seen_ids.add(event.id)
            surviving.append(event)

    progress_rows = await _lock_actor_progress_rows(session, {event.actor for event in surviving})
    pairs = list({(event.actor, event.verb) for event in surviving})
    locked_rows = await _lock_rows(session, pairs)

    running = {key: row.use_count for key, row in locked_rows.items()}
    for event in surviving:
        key = (event.actor, event.verb)
        delta = _credit_event(event, running[key])
        running[key] = delta.use_count
        deltas.append(delta)

    reached = _advance_progress(progress_rows, surviving)

    if pairs:
        upsert = pg_insert(VerbProficiency).values(
            [
                {
                    "actor": actor,
                    "verb": verb,
                    "use_count": running[(actor, verb)],
                    "proficiency": proficiency_from_use_count(running[(actor, verb)]),
                }
                for actor, verb in pairs
            ]
        )
        await session.execute(
            upsert.on_conflict_do_update(
                index_elements=["actor", "verb"],
                set_={"use_count": upsert.excluded.use_count, "proficiency": upsert.excluded.proficiency},
            )
        )
        # Only the rows this statement wrote. expire_all() would also expire the
        # ActorProgress instances in progress_rows, and a later same-session
        # touch of one of those would need a lazy refresh AsyncSession cannot
        # service synchronously.
        for row in locked_rows.values():
            session.expire(row)

    await session.commit()

    await _generate_floors_below(reached)

    # Metrics after the commit succeeds, per core/metrics.py's usage guidelines:
    # a counter incremented for a write that then rolls back is a lie.
    for event in surviving:
        verb_proficiency_updates_total.labels(verb=event.verb.value, outcome=event.outcome.value).inc()

    LOGGER.info(
        "proficiency_ingested",
        extra={
            **get_logging_context(),
            "actor": sorted({event.actor for event in events}),
            "events": len(events),
            "updated_rows": len(deltas),
            "skipped_duplicates": skipped_duplicates,
        },
    )

    return deltas


async def get_verb_proficiencies(session: AsyncSession, actor: str) -> dict[Verb, float]:
    """Persisted proficiencies for one actor, keyed by verb.

    Only verbs the actor has actually used appear; callers wanting the
    untrained baseline for the rest get it from ``credit.attribute_means``.
    """
    result = await session.execute(select(VerbProficiency).where(col(VerbProficiency.actor) == actor))
    return {row.verb: row.proficiency for row in result.scalars().all()}


async def top_verbs_by_use_count(session: AsyncSession, actor: str, limit: int) -> list[Verb]:
    """The verbs the actor has been credited for most, most-used first (#141).

    Ordered by raw credited use rather than by ``proficiency``: the proficiency
    column is a logistic curve read off ``use_count`` and saturates, so two
    verbs a long way apart in actual play can sit a hair apart on the curve.
    "Most credited" is a question about the use, not about the curve.

    Tie-broken on the verb id so a level-up offer picks the same motifs twice
    running, the way ``motif_tracker_service.top_scored`` does.
    """
    result = await session.execute(
        select(VerbProficiency.verb)
        .where(col(VerbProficiency.actor) == actor)
        .order_by(col(VerbProficiency.use_count).desc(), col(VerbProficiency.verb))
        .limit(limit)
    )
    return list(result.scalars().all())
