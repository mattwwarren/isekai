"""Event ingest and proficiency persistence (RFC 0001 D-CREDIT, R9).

The math lives in :mod:`isekai_oracle.domain.credit`; this module owns only
the ordering, the idempotency ledger, the row locks, and the writes.

Ingest also advances each actor's recorded depth, which is what tells the
oracle to build the floor below (D-FLOOR). That generation runs *after* the
commit, in its own session, so a floor that fails to build cannot roll back
the credit the player already earned. Three tables are now locked in one
transaction, so ``db/LOCK_ORDER.md`` fixes the order between them.

Verb proficiency is not the only thing an event credits. A2 adds the two pools
a body grows by using it -- vitality from damage survived, resolve from will
traded -- read off successive events rather than off one, which is why
``actor_progress`` carries a snapshot of each and why a target that never acts
still gets its row locked.
"""

from __future__ import annotations

import logging
from collections import defaultdict
from collections.abc import Callable
from dataclasses import dataclass
from datetime import UTC, datetime
from typing import Any

from sqlalchemy import func, select, tuple_
from sqlalchemy.dialects.postgresql import insert as pg_insert
from sqlalchemy.ext.asyncio import AsyncSession
from sqlmodel import SQLModel, col

from isekai_oracle.contract.common import ATTRIBUTES, EffectOp, Verb
from isekai_oracle.contract.event import Event
from isekai_oracle.contract.link_growth import Attributes, VerbModifier, Vitals
from isekai_oracle.contract.link_placed import PLACED_CEILING, Placed
from isekai_oracle.contract.link_report import MeditatePayload
from isekai_oracle.core.config import settings
from isekai_oracle.core.logging import get_logging_context
from isekai_oracle.core.metrics import verb_proficiency_updates_total, vital_credit_updates_total
from isekai_oracle.db import session as db_session
from isekai_oracle.domain.credit import (
    base_curve_modifiers,
    proficiency_from_use_count,
    use_count_delta,
    use_count_from_proficiency,
    verb_modifier_delta,
)
from isekai_oracle.domain.placed import add_placed
from isekai_oracle.domain.vitals import (
    CALM_CREDIT_PER_MEDITATION,
    UNTRAINED_PROFICIENCY,
    body_credit_delta,
    body_max_bonus,
    bonus_step_moved,
    calm_bonus,
    full_attribute_profile,
    hp_max_bonus,
    luck_credit_delta,
    mana_max_bonus,
    mana_spend_credit_delta,
    vital_credit_delta,
    will_max_bonus,
)
from isekai_oracle.floors.service import on_floor_entered
from isekai_oracle.models.activity_log import ActivityAction, ActivityLog
from isekai_oracle.models.actor_progress import ActorProgress
from isekai_oracle.models.body import Body
from isekai_oracle.models.ingested_event import IngestedEvent
from isekai_oracle.models.placed_attribute import PlacedAttribute
from isekai_oracle.models.verb_proficiency import ProficiencyDelta, VerbProficiency
from isekai_oracle.models.vital_credit import VitalCredit, VitalCreditDelta, VitalKind
from isekai_oracle.services import body_service
from isekai_oracle.skills import clamps

LOGGER = logging.getLogger(__name__)

VITAL_DECAY_RESOURCE_TYPE = "vital_decay"
VITAL_DECAY_REASON_DEATH = "player_death"


def _group_by_actor(events: list[Event]) -> dict[str, list[Event]]:
    """Bucket events per actor, each bucket ordered by ``t_ticks``.

    Credit is order-sensitive only in what each event's snapshot reports, but
    R9 makes per-actor ``t_ticks`` order the contract, so a caller handing us a
    batch out of order still gets a coherent history back.
    """
    grouped: dict[str, list[Event]] = defaultdict(list)
    for event in events:
        grouped[event.actor].append(event)
    return {actor: sorted(actor_events, key=lambda event: event.t_ticks) for actor, actor_events in grouped.items()}


async def _claim_and_lock_rows[ModelT: SQLModel, KeyT](
    session: AsyncSession,
    model: type[ModelT],
    key_field: str,
    pairs: list[tuple[str, KeyT]],
    row_default: Callable[[str, KeyT], dict[str, Any]],
) -> dict[tuple[str, KeyT], ModelT]:
    """Claim-then-lock every ``(actor, <key_field>)`` row in ``pairs``, sorted internally, in two statements.

    Shared by ``_lock_rows`` (``verb_proficiency``) and ``_lock_vital_rows``
    (``vital_credit``) -- same model, same key column name, and same
    row-default dict, differing only by the actual model class. The same
    claim-then-lock idiom as ``db/locking.py``'s ``lock_or_create_rows``, but
    batched into one insert and one select per call instead of one per key --
    ``credit_service`` predates that module and keeps its own copy for that
    reason (see that module's docstring). Field names are read dynamically off
    ``model``/each row (mirroring ``lock_or_create_rows``'s own
    ``getattr(model, field)``) so the same helper works for both key columns
    without a literal attribute name baked in.

    The insert is the same claim idiom as the ledger: it settles the
    first-write race so the following select is guaranteed a row to lock.
    Holding those locks for the read-modify-write is what keeps two ingest
    paths (a live stream and a backfill, say) from losing one another's
    ``use_count`` increment.

    Sorting inside the function (mirroring ``_claim_events``) means any
    caller, present or future, gets the deadlock-safety guarantee regardless
    of what order it passes ``pairs`` in: two concurrent ``ingest`` batches
    that both lock through this function can never form the circular wait a
    Postgres deadlock needs. The order is the select's ``ORDER BY``, which
    Postgres locks rows in, rather than a Python loop -- so the guarantee
    survives the batching that removed the per-pair round trip.

    Deliberately not ``_lock_existing_vital_rows``: that one locks without
    claiming, which is right for decay and would be wrong here.
    """
    if not pairs:
        # values([]) compiles to INSERT ... DEFAULT VALUES, a real one-row
        # insert of column defaults, so an empty batch cannot be left to the
        # statement to no-op.
        return {}
    sorted_pairs = sorted(pairs, key=lambda pair: (pair[0], str(pair[1])))
    fields = ("actor", key_field)
    columns = [getattr(model, field) for field in fields]
    await session.execute(
        pg_insert(model)
        .values([row_default(actor, key) for actor, key in sorted_pairs])
        .on_conflict_do_nothing(index_elements=list(fields))
    )
    result = await session.execute(
        select(model)
        .where(tuple_(*columns).in_(sorted_pairs))
        .order_by(*columns)
        .with_for_update()
        .execution_options(populate_existing=True)
    )
    locked: dict[tuple[str, KeyT], ModelT] = {}
    for row in result.scalars().all():
        actor, key = (getattr(row, field) for field in fields)
        locked[(actor, key)] = row
    return locked


async def _lock_rows(session: AsyncSession, pairs: list[tuple[str, Verb]]) -> dict[tuple[str, Verb], VerbProficiency]:
    """Lock every ``(actor, verb)`` row in ``pairs``, via the shared claim-then-lock helper.

    See ``_claim_and_lock_rows`` for the idiom and the deadlock-safety
    reasoning; this only binds it to ``VerbProficiency``.
    """
    return await _claim_and_lock_rows(
        session,
        VerbProficiency,
        "verb",
        pairs,
        row_default=lambda actor, verb: {
            "actor": actor,
            "verb": verb,
            "use_count": 0.0,
            "proficiency": proficiency_from_use_count(0.0),
        },
    )


async def _lock_vital_rows(
    session: AsyncSession, pairs: list[tuple[str, VitalKind]]
) -> dict[tuple[str, VitalKind], VitalCredit]:
    """Lock every ``(actor, kind)`` row in ``pairs``, via the shared claim-then-lock helper.

    Taken after ``actor_progress`` and before ``verb_proficiency``, per
    ``db/LOCK_ORDER.md``. See ``_claim_and_lock_rows`` for the idiom.
    """
    return await _claim_and_lock_rows(
        session,
        VitalCredit,
        "kind",
        pairs,
        row_default=lambda actor, kind: {
            "actor": actor,
            "kind": kind,
            "use_count": 0.0,
            "proficiency": proficiency_from_use_count(0.0),
        },
    )


async def _lock_existing_vital_rows(session: AsyncSession, actor: str) -> dict[VitalKind, VitalCredit]:
    """Lock whatever vital rows ``actor`` already holds, creating none.

    Deliberately not ``_lock_vital_rows``: that one claims a row before locking
    it, which is right for crediting and wrong for decay. ``get_vitals`` decides
    an actor has growth worth sending by the *existence* of a row, so a decay
    that minted an empty one would start sending a zero-bonus refresh frame to a
    body that has never earned anything.
    """
    result = await session.execute(
        select(VitalCredit)
        .where(col(VitalCredit.actor) == actor)
        .order_by(col(VitalCredit.kind))
        .with_for_update()
        .execution_options(populate_existing=True)
    )
    return {row.kind: row for row in result.scalars().all()}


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


@dataclass(frozen=True, slots=True)
class _VitalCreditEntry:
    """One event's weighted contribution to one actor's pool, before the running total is known."""

    actor: str
    kind: VitalKind
    credit: float
    event_id: str


def _grown_pool_entries(event: Event, prior_mana: float | None) -> list[_VitalCreditEntry]:
    """The body and mana credits one event earns; mana needs the actor's prior reading (RFC 0015 A2)."""
    entries: list[_VitalCreditEntry] = []
    body = body_credit_delta(event)
    if body > 0.0:
        entries.append(_VitalCreditEntry(event.actor, VitalKind.BODY, body, event.id))
    if prior_mana is not None:
        mana = mana_spend_credit_delta(prior_mana, event)
        if mana > 0.0:
            entries.append(_VitalCreditEntry(event.actor, VitalKind.MANA, mana, event.id))
    return entries


def _vital_credit_entries(progress_rows: dict[str, ActorProgress], events: list[Event]) -> list[_VitalCreditEntry]:
    """Read pool *movements* off successive events, advancing each actor's snapshots.

    Vitality and resolve are differences, not readings, so the first event an
    actor is ever credited for has nothing to subtract from and only records
    where the pools stood. That is why ``last_hp_pct`` and
    ``last_target_will_pct`` are nullable and why a ``None`` prior credits
    nothing rather than being read as a full pool.

    Resolve lands on both sides of one exchange -- the actor dealt the will
    damage and the target took it -- which is what puts targets in the locked
    actor set even when they never act. Vitality does not: only the acting body
    reports its own HP.

    Luck is the one kind that is not a difference at all: the event carries the
    red roll it took, so the first event an actor is ever credited for can
    already credit it. Like vitality it lands on the acting body alone -- the
    gamble was its own.

    Body and mana are the two pools grown by spending them (RFC 0015 A2). Body
    is credited per dex-governing verb use, on any event, from the event
    itself. Mana is the drop between two ``mana_pct`` readings: the reading
    event N+1 carries the cost event N paid. The credit is priced with event
    N+1's outcome, id and survival gate, an accepted approximation shared with
    the vitality shape; a mana snapshot is only recorded, never credited, on an
    actor's first reading.

    The snapshots move through local dicts and are written back at the end, so
    the walk is a pure function of what the locked rows said when it started.
    """
    last_hp = {actor: row.last_hp_pct for actor, row in progress_rows.items()}
    last_will = {actor: row.last_target_will_pct for actor, row in progress_rows.items()}
    last_mana = {actor: row.last_mana_pct for actor, row in progress_rows.items()}
    entries: list[_VitalCreditEntry] = []

    for event in events:
        prior_hp = last_hp.get(event.actor)
        if prior_hp is not None:
            credit = vital_credit_delta(prior_hp, event.ctx.hp_pct, event.outcome, require_survival=True)
            if credit > 0.0:
                entries.append(_VitalCreditEntry(event.actor, VitalKind.VITALITY, credit, event.id))
        last_hp[event.actor] = event.ctx.hp_pct

        luck = luck_credit_delta(event.ctx.red)
        if luck > 0.0:
            entries.append(_VitalCreditEntry(event.actor, VitalKind.LUCK, luck, event.id))

        entries.extend(_grown_pool_entries(event, last_mana.get(event.actor)))
        last_mana[event.actor] = event.ctx.mana_pct

        will = event.ctx.target_will_pct
        if will is None:
            continue
        prior_will = last_will.get(event.actor)
        if prior_will is not None:
            credit = vital_credit_delta(prior_will, will, event.outcome, require_survival=False)
            if credit > 0.0:
                entries.append(_VitalCreditEntry(event.actor, VitalKind.RESOLVE, credit, event.id))
                if event.target is not None:
                    entries.append(_VitalCreditEntry(event.target, VitalKind.RESOLVE, credit, event.id))
        last_will[event.actor] = will

    for actor, row in progress_rows.items():
        row.last_hp_pct = last_hp[actor]
        row.last_target_will_pct = last_will[actor]
        row.last_mana_pct = last_mana[actor]
    return entries


def _credit_vital_event(entry: _VitalCreditEntry, use_count: float) -> VitalCreditDelta:
    """Snapshot one entry against the running total it applies to, mirroring ``_credit_event``."""
    total = use_count + entry.credit
    return VitalCreditDelta(
        actor=entry.actor,
        kind=entry.kind,
        event_id=entry.event_id,
        use_count=total,
        proficiency=proficiency_from_use_count(total),
        credit=entry.credit,
    )


async def _upsert_and_expire[ModelT: SQLModel, KeyT](
    session: AsyncSession,
    model: type[ModelT],
    key_field: str,
    running: dict[tuple[str, KeyT], float],
    locked_rows: dict[tuple[str, KeyT], ModelT],
) -> None:
    """Bulk-upsert every ``(actor, <key_field>)`` running total and expire the rows it wrote.

    Shared by the ``verb_proficiency`` write in ``ingest`` and
    ``_write_vital_credit``: the running totals live in a dict rather than on
    the ORM instances, so one bulk ``on_conflict_do_update`` statement lands
    instead of one write per row. Only the locked rows this statement actually
    wrote are expired -- ``session.expire_all()`` would also stale the
    ``ActorProgress`` instances a caller still holds, and a later same-session
    touch of one of those would need a lazy refresh an ``AsyncSession`` cannot
    service synchronously.

    The conflict branch restamps ``updated_at``: ``TimestampedTable`` has no
    ``onupdate``, and that timestamp is the idle signal the retention command
    (``services/retention_service.py``, #210) reads for both tables.
    """
    if not running:
        return
    upsert = pg_insert(model).values(
        [
            {
                "actor": actor,
                key_field: key,
                "use_count": use_count,
                "proficiency": proficiency_from_use_count(use_count),
            }
            for (actor, key), use_count in running.items()
        ]
    )
    await session.execute(
        upsert.on_conflict_do_update(
            index_elements=["actor", key_field],
            set_={
                "use_count": upsert.excluded.use_count,
                "proficiency": upsert.excluded.proficiency,
                "updated_at": func.now(),
            },
        )
    )
    for row in locked_rows.values():
        session.expire(row)


async def _write_vital_credit(
    session: AsyncSession,
    locked_rows: dict[tuple[str, VitalKind], VitalCredit],
    entries: list[_VitalCreditEntry],
) -> list[VitalCreditDelta]:
    """Fold every entry into its row's running total and write the lot in one upsert.

    The same shape ``ingest`` uses for ``verb_proficiency``, via
    ``_upsert_and_expire``: the running totals live in a dict rather than on
    the ORM instances, so one bulk statement lands instead of one per row.
    """
    running = {key: row.use_count for key, row in locked_rows.items()}
    deltas: list[VitalCreditDelta] = []
    for entry in entries:
        key = (entry.actor, entry.kind)
        delta = _credit_vital_event(entry, running[key])
        running[key] = delta.use_count
        deltas.append(delta)

    await _upsert_and_expire(session, VitalCredit, "kind", running, locked_rows)
    return deltas


async def credit_meditation(session: AsyncSession, payload: MeditatePayload) -> VitalCreditDelta:
    """Credit one meditation to the actor's calm (D-CALM, RFC 0006 A1).

    **Not idempotent, by design.** A meditation carries no event id and claims
    nothing in ``ingested_event``, so calling this twice credits twice. The
    once-per-``(actor, floor)`` bound belongs to the link: ``api/link_connection.py``'s
    ``LinkConnection.claim_meditation`` holds it per run through the ledger
    (RFC 0010 D-RUN), and per
    socket when no run is open. This function itself still claims nothing and
    is still not idempotent; any other caller -- a backfill, a bot harness --
    has to bound itself.

    A single-table transaction: only ``vital_credit`` (rank 2 in
    ``db/LOCK_ORDER.md``) is touched, so it cannot be half of a cycle against
    the decay path or against ``ingest``. Deliberately no ``actor_progress``
    write either -- advancing recorded depth is what triggers generation of the
    floor below, and a body sitting still on neutral ground has reached nothing
    new. Only the actor the frame names is credited.

    Commits, for the reason ``link_service``'s grant path commits: the link
    session is connection-lived, so leaving this write in an open transaction
    would hold one idle for as long as the player stayed connected.
    """
    locked = await _lock_vital_rows(session, [(payload.actor, VitalKind.CALM)])
    deltas = await _write_vital_credit(
        session,
        locked,
        [
            _VitalCreditEntry(
                payload.actor,
                VitalKind.CALM,
                CALM_CREDIT_PER_MEDITATION,
                # A descriptive label, not a claim: this function writes nothing
                # to the ledger (the link's per-run key is a different string,
                # ``link_replay.replay_key``) and nothing reads this back.
                f"meditate|{payload.actor}|{payload.floor}",
            )
        ],
    )
    await session.commit()

    # After the commit, per core/metrics.py: a counter incremented for a write
    # that then rolls back is a lie.
    vital_credit_updates_total.labels(kind=VitalKind.CALM.value).inc()
    LOGGER.info(
        "meditation_credited",
        extra={**get_logging_context(), "actor": payload.actor, "floor": payload.floor},
    )
    return deltas[0]


async def ingest(session: AsyncSession, events: list[Event]) -> tuple[list[ProficiencyDelta], set[str]]:
    """Credit a batch of events to per-actor, per-verb proficiency.

    Idempotent on ``event.id``: a replayed event is skipped entirely, credits
    nothing, and increments no metric. Returns one delta per *credited* event,
    in per-actor ``t_ticks`` order -- each delta's ``event_id`` is what lets a
    caller recover exactly which input events were newly credited (as opposed
    to a within-batch or cross-call duplicate), for folding into a downstream
    consumer that has no idempotency guarantee of its own.

    Ledger claims happen first, in a canonical ``event.id`` sort — independent
    of the per-actor ``t_ticks`` order used below to build ``surviving`` — so two
    concurrent ``ingest`` calls sharing overlapping event ids always claim
    them in the same global order and can never form the circular wait a
    Postgres deadlock needs on ``ingested_event``, the same reasoning
    ``_lock_rows`` applies to ``verb_proficiency``.

    Row locks for every distinct ``(actor, verb)`` pair among the *surviving*
    (non-duplicate) events are acquired up front, sorted, before any credit is
    applied — independent of the per-actor ``t_ticks`` order used below to apply
    them. See ``_lock_rows``. Duplicate detection runs first so an
    all-duplicate batch (a pure backfill replay) takes zero row locks, instead
    of locking every pair in the input only to credit none of them.

    Each surviving actor's ``actor_progress`` row is locked first, then
    ``vital_credit``, then ``verb_proficiency``, per ``db/LOCK_ORDER.md``. The
    progress lock covers every event *target* as well as every actor: resolve
    credits both sides of one exchange, and a target that never acts would
    otherwise have its row written unlocked. Any actor whose depth increased
    triggers generation of the floor below — after the commit, in a separate
    session, and never raising into this function's return.

    The second element of the return names every actor whose ``vital_credit``
    row this call moved, which is what lets the link owe that body a growth
    frame. Deliberately narrower than the set of credited actors: verb credit
    fires on every event, so keying delivery off it would defeat "growth since
    the last frame" entirely.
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

    touched_actors = {event.actor for event in surviving} | {
        event.target for event in surviving if event.target is not None
    }
    progress_rows = await _lock_actor_progress_rows(session, touched_actors)
    vital_entries = _vital_credit_entries(progress_rows, surviving)
    vital_pairs = list({(entry.actor, entry.kind) for entry in vital_entries})
    locked_vital_rows = await _lock_vital_rows(session, vital_pairs)
    # Read before the write: _write_vital_credit expires these rows.
    vital_before = {key: row.proficiency for key, row in locked_vital_rows.items()}
    pairs = list({(event.actor, event.verb) for event in surviving})
    locked_rows = await _lock_rows(session, pairs)

    running = {key: row.use_count for key, row in locked_rows.items()}
    for event in surviving:
        key = (event.actor, event.verb)
        delta = _credit_event(event, running[key])
        running[key] = delta.use_count
        deltas.append(delta)

    vital_deltas = await _write_vital_credit(session, locked_vital_rows, vital_entries)

    reached = _advance_progress(progress_rows, surviving)

    await _upsert_and_expire(session, VerbProficiency, "verb", running, locked_rows)

    await session.commit()

    await _generate_floors_below(reached)

    # Metrics after the commit succeeds, per core/metrics.py's usage guidelines:
    # a counter incremented for a write that then rolls back is a lie.
    for event in surviving:
        verb_proficiency_updates_total.labels(verb=event.verb.value, outcome=event.outcome.value).inc()
    for vital_delta in vital_deltas:
        vital_credit_updates_total.labels(kind=vital_delta.kind.value).inc()

    LOGGER.info(
        "proficiency_ingested",
        extra={
            **get_logging_context(),
            "actor": sorted({event.actor for event in events}),
            "events": len(events),
            "updated_rows": len(deltas),
            "vital_updated_rows": len(vital_deltas),
            "skipped_duplicates": skipped_duplicates,
        },
    )

    return deltas, _actors_owed_growth(vital_deltas, vital_before)


_STEPPED_FIGURES: dict[VitalKind, Callable[[float], float]] = {
    VitalKind.BODY: body_max_bonus,
    VitalKind.MANA: mana_max_bonus,
}
"""The reported figure a pool's growth frame carries, for the kinds grown by spending (RFC 0015 A2).

A dex or mana credit moves its row on almost every event, so a frame owed per
moved row would owe one on nearly every dodge. These kinds owe a frame only
when the figure the game displays crosses a whole point (D8).
"""


def _actors_owed_growth(
    vital_deltas: list[VitalCreditDelta],
    before: dict[tuple[str, VitalKind], float],
) -> set[str]:
    """The actors whose vitals this call moved enough to owe a growth frame.

    Every kind the link has always pushed on still owes a frame whenever its row
    moved. A ``_STEPPED_FIGURES`` kind owes one only when its reported figure
    changed by a whole point across this call. A row that never existed before
    this call reads the untrained baseline, so its before-figure is 0.0.
    """
    after: dict[tuple[str, VitalKind], float] = {}
    for vital_delta in vital_deltas:
        after[(vital_delta.actor, vital_delta.kind)] = vital_delta.proficiency
    owed: set[str] = set()
    for (actor, kind), proficiency_after in after.items():
        figure = _STEPPED_FIGURES.get(kind)
        if figure is None:
            owed.add(actor)
            continue
        proficiency_before = before.get((actor, kind), UNTRAINED_PROFICIENCY)
        if bonus_step_moved(figure(proficiency_before), figure(proficiency_after)):
            owed.add(actor)
    return owed


async def get_verb_proficiencies(session: AsyncSession, actor: str) -> dict[Verb, float]:
    """Persisted proficiencies for one actor, keyed by verb.

    Only verbs the actor has actually used appear; callers wanting the
    untrained baseline for the rest get it from ``credit.attribute_means``.
    """
    result = await session.execute(select(VerbProficiency).where(col(VerbProficiency.actor) == actor))
    return {row.verb: row.proficiency for row in result.scalars().all()}


def _pool_feeding(vitals: dict[VitalKind, float]) -> dict[VitalKind, float]:
    """The vital rows that feed a pool or an attribute -- everything except calm.

    Calm is credited by a meditation rather than by a pool movement and sets
    only how deep the next one reaches (D-CALM), so a body whose sole credit is
    calm has grown no pool and earned no attribute. Stated once here because
    both read-back gates need the same exclusion.
    """
    return {kind: proficiency for kind, proficiency in vitals.items() if kind is not VitalKind.CALM}


async def get_vitals(session: AsyncSession, actor: str) -> Vitals | None:
    """The grown pools and the meditation depth for one actor, or ``None`` with no growth at all.

    ``None`` means the actor holds no ``vital_credit`` row at all, which is the
    one gate deciding whether a refresh frame carries ``vitals``. A zero bonus
    and an unreported one are different answers on this contract, and this is
    where the difference is decided -- once, for both the in-session path and
    the reconnect resend, so the two cannot disagree about what "has growth"
    means.

    The three pool figures open on a narrower gate than the object does: a body
    whose only credit is calm reports 0.0 for all three, which is what it was
    being sent before its first meditation (namely nothing) rather than a bonus
    it has not earned. ``mana_max_bonus`` is read off the derived ``dex``
    attribute rather than a stored pool, so it rides that same gate rather than
    justifying a row of its own, and the verb read behind it is skipped
    entirely for a calm-only body.

    ``calm_bonus`` is present exactly when a CALM row exists. Absent is what S1
    defines as the base depth, so a body with no meditation history is sent no
    key at all -- never an explicit null, which ``Vitals`` refuses outright.
    """
    rows = await get_vital_proficiencies(session, actor)
    if not rows:
        return None
    figures: dict[str, float] = {"hp_max_bonus": 0.0, "will_max_bonus": 0.0, "mana_max_bonus": 0.0}
    if _pool_feeding(rows):
        figures["hp_max_bonus"] = hp_max_bonus(rows.get(VitalKind.VITALITY, 0.0))
        figures["will_max_bonus"] = will_max_bonus(rows.get(VitalKind.RESOLVE, 0.0))
        figures["mana_max_bonus"] = mana_max_bonus(rows.get(VitalKind.MANA, UNTRAINED_PROFICIENCY))
        if VitalKind.BODY in rows:
            figures["body_max_bonus"] = body_max_bonus(rows[VitalKind.BODY])
    calm = rows.get(VitalKind.CALM)
    if calm is not None:
        figures["calm_bonus"] = calm_bonus(calm)
    return Vitals(**figures)


async def get_vital_proficiencies(session: AsyncSession, actor: str) -> dict[VitalKind, float]:
    """Persisted vital proficiencies for one actor, keyed by kind.

    Only kinds the actor has actually earned appear -- an absent key is what
    ``get_vitals`` reads as "no growth to report" and what
    ``vitals.full_attribute_profile`` fills with the untrained baseline.
    """
    result = await session.execute(select(VitalCredit).where(col(VitalCredit.actor) == actor))
    return {row.kind: row.proficiency for row in result.scalars().all()}


async def get_placed(session: AsyncSession, actor: str) -> Placed | None:
    """The open body's placed layer (RFC 0017 A3), or ``None`` when that body has none. Takes no lock.

    ``None`` is the contract's "no placed layer", not six zeros: rows exist
    from the body's first accepted placement on, and a death decays them to
    zero without deleting them. Joined on the open body, so a closed body's
    rows are never read. A non-player has no body and issues no statement.
    Each value is clamped to ``PLACED_CEILING`` on read, so a retune that
    lowers the ceiling never makes a stored layer unsendable.
    """
    if not body_service.has_body(actor):
        return None
    result = await session.execute(
        select(col(PlacedAttribute.attribute), col(PlacedAttribute.points))
        .join(
            Body,
            (col(Body.actor) == col(PlacedAttribute.actor)) & (col(Body.ordinal) == col(PlacedAttribute.body_ordinal)),
        )
        .where(col(PlacedAttribute.actor) == actor, col(Body.ended_at).is_(None))
    )
    points = {str(attribute): min(int(value), PLACED_CEILING) for attribute, value in result.all()}
    if not points:
        return None
    return Placed(**{attribute: points.get(attribute, 0) for attribute in ATTRIBUTES})


async def get_attribute_profile(session: AsyncSession, actor: str) -> dict[str, float]:
    """All six of D-ATTR's attributes for one actor, always complete, the placed layer summed in.

    The invention prompt's own view, and ungated on purpose where
    ``get_attributes`` below is gated: a prompt conditions on every attribute
    or its hash changes, so an actor with no credit at all still gets six
    baseline figures rather than an empty dict. The placed layer is added the
    way ``get_attributes`` adds it (``placed.add_placed``), so the prompt and
    the refresh agree; a body with no layer is byte-identical to before.
    """
    profile = full_attribute_profile(
        await get_verb_proficiencies(session, actor),
        *_con_and_luck(await get_vital_proficiencies(session, actor)),
    )
    return add_placed(profile, _placed_points(await get_placed(session, actor)))


async def get_attributes(session: AsyncSession, actor: str, placed: Placed | None) -> Attributes | None:
    """The six attributes as the refresh frame carries them, or ``None`` for an untouched body.

    The same "no row, no object" gate ``get_vitals`` and ``get_verb_modifiers``
    apply, but over the union of their sources: an attribute is the mean of
    governing verbs *or* a read off a vital row, plus the body's placed layer
    (RFC 0017 A3), so credit of either kind or a placed layer is enough to
    have something to say. Sending six baselines to a body that has never
    acted would be the game applying a figure it could have assumed -- which
    is why calm is excluded from the gate: it feeds no attribute, so a body
    that has only meditated still has nothing to say here.

    ``placed`` is the caller's ``get_placed`` read, passed in so one refresh
    reads the layer once for both ``attributes`` and ``placed``; it has no
    default, so no caller can silently leave the layer out.
    """
    proficiencies = await get_verb_proficiencies(session, actor)
    vitals = await get_vital_proficiencies(session, actor)
    if not proficiencies and not _pool_feeding(vitals) and placed is None:
        return None
    return Attributes(
        **add_placed(full_attribute_profile(proficiencies, *_con_and_luck(vitals)), _placed_points(placed))
    )


def _placed_points(placed: Placed | None) -> dict[str, int]:
    """A layer as ``add_placed`` reads it; no layer adds nothing."""
    return {} if placed is None else placed.model_dump()


def _con_and_luck(vitals: dict[VitalKind, float]) -> tuple[float | None, float | None]:
    """The two vital proficiencies ``full_attribute_profile`` reads ``con`` and ``lck`` off."""
    return vitals.get(VitalKind.VITALITY), vitals.get(VitalKind.LUCK)


async def get_verb_modifiers(session: AsyncSession, actor: str) -> dict[Verb, VerbModifier] | None:
    """Per-verb parameter modifiers proficiency implies, clamped like a skill effect (D-VERBMOD).

    ``None`` when the actor has never used a verb -- the same "no row, no
    object" gate ``get_vitals`` applies to vitals credit.
    """
    proficiencies = await get_verb_proficiencies(session, actor)
    if not proficiencies:
        return None
    modifiers: dict[Verb, VerbModifier] = {}
    for verb, proficiency in proficiencies.items():
        params: dict[str, float] = {}
        for target, multiplier in base_curve_modifiers(verb, proficiency).items():
            bounds = clamps.allowed_range(target, EffectOp.MUL)
            if bounds is None:
                msg = f"{target} has no clamp -- every verb param defines one"
                raise AssertionError(msg)
            clamped = min(max(multiplier, bounds[0]), bounds[1])
            param = target.rsplit(".", 1)[-1]
            params[param] = verb_modifier_delta(verb, param, clamped)
        modifiers[verb] = VerbModifier(**params)
    return modifiers


async def get_last_seen_floor(session: AsyncSession, actor: str) -> int:
    """How deep the actor has been, or 0 for one the oracle has never credited.

    The floor any actor-scoped growth frame carries. In a descent-only game
    "deepest ever" and "where the last credited event happened" are the same
    value, so this needs no column of its own.
    """
    result = await session.execute(select(ActorProgress.last_seen_floor).where(col(ActorProgress.actor) == actor))
    floor = result.scalar_one_or_none()
    return 0 if floor is None else int(floor)


_FLOORED_VITAL_KINDS = frozenset({VitalKind.BODY, VitalKind.MANA})
"""Pools that a death returns to the untrained baseline and no lower (RFC 0015 A2).

The other kinds keep their historical decay, which can take ``use_count`` below
the untrained one (Non-Goal of RFC 0015 A2).
"""


def _decay_floored_row(row: VitalCredit, amount: float) -> float:
    """Decay a body or mana row, floored at the untrained baseline, returning what was taken.

    The floored row is set to ``use_count`` 0.0 exactly, so it is
    indistinguishable from a freshly claimed one and regrows from the same
    point. The taken figure is clamped to the proficiency above the baseline.
    """
    after = max(row.proficiency - amount, UNTRAINED_PROFICIENCY)
    taken = min(amount, max(row.proficiency - UNTRAINED_PROFICIENCY, 0.0))
    row.proficiency = after
    row.use_count = 0.0 if after <= UNTRAINED_PROFICIENCY else max(use_count_from_proficiency(after), 0.0)
    return taken


async def decay_vitals_by(
    session: AsyncSession, actor: str, amount: float, *, death_replay_key: str
) -> dict[VitalKind, float]:
    """Take ``amount`` off each vital pool the actor holds, reporting what was actually taken.

    Neither commits nor rolls back: this runs inside ``skill_service``'s decay
    transaction so the body and the tree settle one death together, and it takes
    its rank-2 lock before that caller reaches ``skills`` at rank 6.

    The returned figure is the real subtraction, floor-clamped -- a pool with
    five points left absorbs five of a twenty-point debt, not twenty -- which is
    what the caller's log line reports. A kind the actor has never earned reads
    0.0 and gains no row. Body and mana stop at the untrained baseline
    (``_decay_floored_row``); the other kinds may go lower, as before.

    ``death_replay_key`` is mandatory and is passed explicitly by the death path
    (``skill_service.apply_player_death``). Every pool the decay actually moves
    writes a ``vital_decay`` audit row carrying that key. It is never inferred
    from the claim, so an audit context cannot be accidentally omitted at this
    mutation boundary.
    """
    audit_timestamp = datetime.now(UTC).isoformat()
    rows = await _lock_existing_vital_rows(session, actor)
    taken: dict[VitalKind, float] = {}
    for kind in VitalKind:
        row = rows.get(kind)
        if row is None:
            taken[kind] = 0.0
            continue
        before = {"proficiency": row.proficiency, "use_count": row.use_count}
        if kind in _FLOORED_VITAL_KINDS:
            taken[kind] = _decay_floored_row(row, amount)
        else:
            taken[kind] = min(amount, row.proficiency)
            row.proficiency = max(row.proficiency - amount, 0.0)
            # The inverse curve, not a matching subtraction from use_count: the two
            # fields are one point on one curve, the way skill_service keeps them.
            row.use_count = use_count_from_proficiency(row.proficiency)
        if before["proficiency"] != row.proficiency or before["use_count"] != row.use_count:
            session.add(
                ActivityLog(
                    action=ActivityAction.UPDATE,
                    resource_type=VITAL_DECAY_RESOURCE_TYPE,
                    details={
                        "actor": actor,
                        "replay_key": death_replay_key,
                        "kind": kind.value,
                        "before": before,
                        "after": {"proficiency": row.proficiency, "use_count": row.use_count},
                        "amount_taken": taken[kind],
                        "timestamp": audit_timestamp,
                        "reason": VITAL_DECAY_REASON_DEATH,
                    },
                )
            )
    return taken


async def top_verbs_by_use_count(session: AsyncSession, actor: str, limit: int) -> list[Verb]:
    """The verbs the actor has been credited for most, most-used first (#141).

    Ordered by raw credited use rather than by ``proficiency``: the proficiency
    column is a logistic curve read off ``use_count`` and saturates, so two
    verbs a long way apart in actual play can sit a hair apart on the curve.
    "Most credited" is a question about the use, not about the curve.

    Tie-broken on the verb id so a level-up offer picks the same motifs twice
    running, the way ``motifs.selection.select_candidates`` ties on motif id.
    """
    result = await session.execute(
        select(VerbProficiency.verb)
        .where(col(VerbProficiency.actor) == actor)
        .order_by(col(VerbProficiency.use_count).desc(), col(VerbProficiency.verb))
        .limit(limit)
    )
    return list(result.scalars().all())
