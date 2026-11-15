"""The oracle's run: bound on hello, closed once, and the record folded into it.

RFC 0010 D-RUN and D-MEMORY.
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

**A death close turns the wheel** (RFC 0010 D-WHEEL). The first close with reason ``death`` -- whatever
candidate rows exist, since the game's ``death`` frame is the trusted wipe
signal -- raises the world's rotation by one through ``floors.turn.turn_world``
in the close's own transaction, taking ``world_record`` (rank 8) after ``run``
(rank 7). A ``returned`` close, a replay and a hello that records an abandoned
candidate raise none. A failure in the turn rolls the close back with it, so
the game's resend retries both. Under the live-mode gate the turn also
enqueues one ``account`` generation job in that transaction (RFC 0010 A4),
behind a savepoint, so a failed enqueue never rolls the close back. The turn
also unconditionally derives the world's answer from this run's record and
stores it for the new rotation (RFC 0013 A4, ``floors.turn._settle_answer``),
behind a savepoint of its own; an unreadable record is a non-fatal derivation
miss and decays the previous answer. A ``returned`` close and a replay never
reach the turn, so they store none, and ``world_answer_stored`` is logged after
the commit. After the
commit, the turn's jobs are handed to the registered scheduler
(``floors.service.schedule_turn_jobs``), so the account's model call is
detached and never holds the close, and then the new rotation's floor 0
is built in a short-lived session of its own (``_open_floor_zero``), never the
host's, so the next run's ``GET floors/0`` finds it; a failure there is logged
(``world_floor_zero_failed``) and never fails the close. A replay of a death
close re-checks floor 0 the same way, which heals a close cut off between its
commit and that build; a swallowed build failure is acked and never resent,
and only ``demo.seed_floor`` recovers it.

**Folding** takes no host session at all (R9). Each of the five entry points
-- ``fold_events`` from ``link_service.ingest_events``, ``fold_death`` and
``fold_kill`` from the link's death frame, ``fold_rite`` from
``invention.service._grant``, ``fold_shaped`` from the link's ``world_shaped``
frame -- hands its facts to one seam, ``_fold``, which opens a short-lived
session of its own, commits, and swallows any failure into
``run_fold_failed``. A fold therefore never fails the ingest, the death, the
grant or the frame it rides on, and can neither roll back nor expire anything
the host holds.

**A shaping is claimed in the fold's own transaction** (RFC 0012 proposal A8,
D-LEAN). A ``world_shaped`` frame is no Event, so no ingest has claimed it,
and its count is the record's second counted fact. ``fold_shaped`` passes
the frame's replay key to ``_fold`` as ``claim``: ``_apply`` locks the open
run's row first, then inserts the key into ``ingested_event`` (an unranked row
taken after ``run``, ``db/LOCK_ORDER.md``), and only on a won claim folds and
commits the record and the ledger row together. A lost claim -- a resend on
the same socket or after a reconnect, or a racing twin of the frame, which
serializes on the run row -- rolls the transaction back, counts nothing and
logs ``run_shaped_replayed``. No open run, a run closed under the lock, a
zero-cell or non-player frame claim nothing; a failure rolls the claim back
with the session, so the game's resend retries it.

**A kill's weight is claimed the same way** (RFC 0013 A3, D-KILLS). A
``death`` frame's persona and bravest facts are set-valued and folded
unclaimed by ``fold_death``, but its weight -- the player's capped overkill --
is the record's third counted fact. ``fold_kill`` folds it in a second fold of
its own under the frame's ``"death_kill"`` replay key, claimed after the run
lock exactly as ``fold_shaped``'s is, and a lost claim logs
``run_kill_replayed``. Only a player's kill of a non-player body with both
figures present (``run_record.kill_facts``) opens a session or claims anything.

A fold is **routed** by world and body, never by connection (R3): the newest
open run in the world whose bodies intersect the facts' bodies, else the
newest open run in the world, else nothing (``run_fold_skipped``). "Newest" is
``started_at`` descending with ``run_id`` as the tie-break (R10), so the run a
fold lands in -- and so the rendered record -- never depends on row order.

**Skill XP** (RFC 0017 A2, proposal D-SKILLXP, not yet in ARCHITECTURE.md) is
stored on the run row (``Run.skill_xp``) but not folded here: ``skill_xp_service``
writes it, after the crossing bank's commit, through ``lock_open_run`` (the same
lock ``_apply`` takes), and reads it through ``skill_xp_view``, a plain-column
select that does not widen ``get_run``'s entity-reader rule.

A frame that names no run -- ``meditate`` -- is placed by ``open_run_for_actor``,
which is ``_route`` plus one refusal: a newer open run naming no bodies makes
the actor's run ambiguous, and the caller keys on something else.

Player identity is not settled here (#503, #499): ``player:<peer_id>`` can
change across reconnects and a listen host is always ``player:1``. A frame
with no intersecting body therefore lands in the newest open run of the world
and can credit another party's run; a stale open run is outranked by
intersection and recency, turns nothing, and stays open until its trusted
``run_ended``: the next new-run hello that intersects it only records an
``abandoned`` candidate in ``run_transition``, and ``Run.ended_at`` and
``Run.reason`` stay unset, so the run keeps folding.

Two known losses, both at-most-once and never double-counting: a frame that
arrives ahead of the very first hello of its run has no row to land on and is
dropped (the ledger has already claimed it), and a crash between
``credit_service.ingest``'s commit and the fold's commit loses that batch's
counts.
"""

from __future__ import annotations

import enum
import logging
from collections.abc import Callable, Iterable, Sequence
from collections.abc import Set as AbstractSet
from dataclasses import dataclass
from typing import NamedTuple

import sqlalchemy as sa
from sqlalchemy import select
from sqlalchemy.dialects.postgresql import insert
from sqlalchemy.ext.asyncio import AsyncSession
from sqlmodel import col

from isekai_oracle.contract.event import Event
from isekai_oracle.contract.floor import Floor
from isekai_oracle.contract.link_death import DeathPayload
from isekai_oracle.contract.link_report import RunEndedPayload, WorldShapedPayload
from isekai_oracle.contract.skill import Skill
from isekai_oracle.core.logging import get_logging_context
from isekai_oracle.db import session as db_session
from isekai_oracle.domain import run_record, social
from isekai_oracle.domain.run_record import BravestBested, Fact, PersonaKilled, RiteGranted
from isekai_oracle.floors import fill as floor_fill
from isekai_oracle.floors import personas as floor_personas
from isekai_oracle.floors import service as floor_service
from isekai_oracle.floors import turn
from isekai_oracle.models.run import Run, RunReason, RunTransition
from isekai_oracle.services import ingested_event_service

LOGGER = logging.getLogger(__name__)

SKIPPED_NO_OPEN_RUN = "no_open_run"
SKIPPED_RUN_CLOSED = "run_closed"


class _Outcome(enum.Enum):
    """What ``_apply`` did with a fold: folded and committed it, found the run closed, or lost its claim."""

    APPLIED = enum.auto()
    CLOSED = enum.auto()
    REPLAYED = enum.auto()


@dataclass(frozen=True, slots=True)
class BindOutcome:
    """What one hello did to its run: created it, found it closed, joined bodies to it, abandoned others."""

    created: bool
    closed: bool
    joined: int
    abandoned: tuple[str, ...]


@dataclass(frozen=True, slots=True)
class CloseOutcome:
    """Whether this ``run_ended`` closed its run, inserted it closed, or found it already closed (and how).

    ``rotation`` is the rotation a ``death`` close raised the world's wheel to,
    ``None`` when the close turned nothing.
    """

    closed: bool
    inserted: bool
    prior_reason: RunReason | None
    rotation: int | None = None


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

    A ``death`` close turns the world's wheel before the commit and builds the
    new rotation's floor 0 after it, in a session of its own; see the module
    docstring. The host session is committed and never rolled back here.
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
    turned: turn.TurnOutcome | None = None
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
        turned = await _turn_on_death(session, world, payload)
    await session.commit()

    fields = {**get_logging_context(), "world": world, "run": payload.run, "reason": payload.reason}
    if closing is None:
        LOGGER.info("link_run_ended_ignored", extra={**fields, "prior_reason": None if prior is None else prior.value})
        if payload.reason == RunReason.DEATH.value and prior == RunReason.DEATH:
            await _open_floor_zero(world, payload.run, None)
        return CloseOutcome(closed=False, inserted=False, prior_reason=prior)
    inserted = bool(closing.inserted)
    LOGGER.info(
        "link_run_ended", extra={**fields, "deepest_floor": payload.deepest_floor, "inserted_closed": inserted}
    )
    if turned is None:
        return CloseOutcome(closed=True, inserted=inserted, prior_reason=None)
    turn.log_turned(turned, source=turn.SOURCE_RUN_ENDED, run=payload.run)
    floor_service.schedule_turn_jobs(turned.jobs, world=world, rotation=turned.rotation)
    await _open_floor_zero(world, payload.run, turned.rotation)
    return CloseOutcome(closed=True, inserted=inserted, prior_reason=None, rotation=turned.rotation)


async def _turn_on_death(session: AsyncSession, world: str, payload: RunEndedPayload) -> turn.TurnOutcome | None:
    """Turn the world's wheel if this close is a ``death``, in the close's own transaction. Does not commit.

    Called only for a close that actually closed the run, so a replay turns
    nothing. Nothing in ``run_transition`` is consulted: a run with an
    abandoned candidate that closes by ``death`` still turns.
    """
    if payload.reason != RunReason.DEATH.value:
        return None
    return await turn.turn_world(session, world, source=turn.SOURCE_RUN_ENDED, run=payload.run)


async def _open_floor_zero(world: str, run: str, rotation: int | None) -> None:
    """Build ``rotation``'s floor 0 in a session of its own, after the close committed. Never raises.

    Takes values, never the host session: ``generate_floor`` commits and reads
    again, which would leave the link session idle in a transaction, and the
    one thing that would close it -- a ``rollback()`` -- would expire every
    instance the host holds and discard its uncommitted work. The ``async
    with`` sits inside the ``try`` (the ``_fold`` shape), so even opening or
    closing the session on a dead connection is logged and swallowed. The close
    and the turn are already durable; a missing floor 0 blocks the next run
    until a resend heals it or ``demo.seed_floor`` rebuilds it, so the failure
    is logged at ERROR.

    ``rotation`` of ``None`` (the replay heal) is the world's current rotation,
    read without waiting. Idempotent: a floor 0 already stored is one SELECT.
    """
    try:
        async with db_session.async_session_maker() as floor_session:
            await floor_service.generate_floor(
                floor_session,
                world,
                0,
                floor_service.seed_for_world(world),
                floor_service.GenerationOptions(rotation=rotation),
            )
    except Exception:
        LOGGER.exception(
            "world_floor_zero_failed",
            extra={**get_logging_context(), "world": world, "run": run, "rotation": rotation},
        )


async def fold_events(world: str, events: Sequence[Event]) -> None:
    """Fold the events ``credit_service.ingest`` newly claimed. Never raises; takes no host session.

    Only newly claimed events may be passed: verb counts are the record's one
    counted fact, and the ledger is what keeps a replay from counting twice.
    """
    bodies = {event.actor for event in events if social.is_player_actor(event.actor)}
    await _fold(world, bodies, lambda: [fact for event in events for fact in run_record.event_facts(event)])


async def fold_death(world: str, death: DeathPayload) -> None:
    """Fold a persona's or a bravest's death, routed by its killer. Never raises; takes no host session.

    The killer is the body to route by: the victim's ``npc:`` or
    ``enemy:miniboss:`` id is never one of a run's bodies. It folds only the
    death's set-valued facts: a replayed death re-applies identical values, so
    it needs no ledger. The kill's counted weight is :func:`fold_kill`'s.
    """
    await _fold(world, {death.killer}, lambda: run_record.death_facts(death))


async def fold_kill(world: str, death: DeathPayload, replay_key: str) -> None:
    """Weigh one player's kill into the killer's run, once per ``replay_key``. Never raises; no host session.

    RFC 0013 A3 (D-KILLS). Routed by the killer, like :func:`fold_death`, and
    claimed like :func:`fold_shaped` (see the module docstring); a death
    ``run_record.kill_facts`` makes nothing of -- not a player's kill, a
    player's own death, a frame without its figures -- opens no session and
    claims nothing. ``death.actor`` is the victim, so the replay log names the
    killer as its ``actor``.
    """
    outcome = await _fold(world, {death.killer}, lambda: run_record.kill_facts(death), claim=replay_key)
    if outcome is _Outcome.REPLAYED:
        LOGGER.info(
            "run_kill_replayed",
            extra={
                **get_logging_context(),
                "world": world,
                "actor": death.killer,
                "replay_key": replay_key,
                "victim": death.actor,
            },
        )


async def fold_rite(world: str, actor: str, skill: Skill, motif_id: str) -> None:
    """Fold a granted skill -- a first grant or an evolution -- into its player's run. Never raises.

    Only a player's grant is a Rite of the run: an NPC accrues skills too
    (D-NPC), and with no body of its own in any run it would only land in the
    newest one by the fallback. A grant completing after its run closed finds
    no open run of its own and folds nowhere it belongs.
    """
    if not social.is_player_actor(actor):
        return
    await _fold(world, {actor}, lambda: [RiteGranted(skill_id=skill.id, name=skill.name, motif=motif_id)])


async def fold_shaped(world: str, shaped: WorldShapedPayload, replay_key: str) -> None:
    """Count one ``world_shaped`` frame into its actor's run, once per ``replay_key``. Never raises; no host session.

    RFC 0012 proposal A8. The claim is ``_apply``'s, after the run row's lock
    (see the module docstring); a frame ``run_record.shaped_facts`` makes
    nothing of -- a non-player's, a zero-cell one -- opens no session and
    claims nothing.
    """
    outcome = await _fold(world, {shaped.actor}, lambda: run_record.shaped_facts(shaped), claim=replay_key)
    if outcome is _Outcome.REPLAYED:
        LOGGER.info(
            "run_shaped_replayed",
            extra={**get_logging_context(), "world": world, "actor": shaped.actor, "replay_key": replay_key},
        )


class SkillXpView(NamedTuple):
    """The two plain columns the skill XP report reads off one open run (RFC 0017 A2)."""

    deepest_floor: int
    skill_xp: object


async def get_run(session: AsyncSession, world: str, run_id: str) -> Run | None:
    """One run's row, or ``None``. The only entity reader of the table outside this module's own writes.

    ``skill_xp_view`` is a second reader, of plain columns only, and does not widen this rule.
    """
    result = await session.execute(select(Run).where(col(Run.world) == world, col(Run.run_id) == run_id))
    row: Run | None = result.scalar_one_or_none()
    return row


async def deepest_floor_for_actor(session: AsyncSession, world: str, actor: str) -> int:
    """The deepest floor of the open run ``actor``'s body is in, for the held cap (RFC 0017 A4).

    ``Run.deepest_floor`` of ``open_run_for_actor``'s run; 0 when no open run can be named
    (none, or an ambiguous answer), which gives the conservative base cap.
    """
    run_id = await open_run_for_actor(session, world, actor)
    if run_id is None:
        return 0
    run = await get_run(session, world, run_id)
    return 0 if run is None else run.deepest_floor


async def open_run_for_actor(session: AsyncSession, world: str, actor: str) -> str | None:
    """The open run ``actor``'s body is in, or ``None`` when that cannot be said (#283).

    RFC 0010 D-RUN. For a frame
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
    rows = await _open_run_rows(session, world)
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


async def _fold(
    world: str, bodies: AbstractSet[str], build: Callable[[], Iterable[Fact]], claim: str | None = None
) -> _Outcome | None:
    """The one fold seam: name the facts, route them, apply them, commit -- in a session of its own.

    ``build`` is called inside the guard, so even translating a frame into facts
    cannot fail the caller. No facts, no session: a batch of nobody's events
    costs nothing. Names are read from the floor documents before any lock, and
    the only lock taken is the target run's row, so this transaction never
    waits while holding anything else. ``claim``, when set, is a replay key
    ``_apply`` claims under that lock (``fold_shaped``, ``fold_kill``).

    Returns what ``_apply`` did, or ``None`` when nothing reached it: no facts,
    no open run, or a failure.
    """
    facts: list[Fact] = []
    target: str | None = None
    try:
        facts = list(build())
        if not facts:
            return None
        async with db_session.async_session_maker() as session:
            named = await _named(session, world, facts)
            target = await _route(session, world, bodies)
            if target is None:
                _log_skipped(world, facts, SKIPPED_NO_OPEN_RUN)
                return None
            outcome = await _apply(session, world, target, named, claim)
            if outcome is _Outcome.CLOSED:
                _log_skipped(world, facts, SKIPPED_RUN_CLOSED)
            return outcome
    except Exception:
        LOGGER.exception(
            "run_fold_failed", extra={**get_logging_context(), "world": world, "facts": len(facts), "run": target}
        )
        return None


async def _named(session: AsyncSession, world: str, facts: list[Fact]) -> list[Fact]:
    """``facts`` with every name their floors' documents supply, each ``(floor, rotation)`` document read once.

    A persona's fact names from the document of the rotation its id carries;
    a bravest, found by event id, names from the world's current rotation, read
    once and never waited on -- a fold rides the ingest and death path (R18).
    """
    current = 0
    if any(isinstance(fact, BravestBested) and run_record.name_floor(fact) is not None for fact in facts):
        current = await turn.current_rotation(session, world)
    keyed = [(fact, _name_key(fact, current)) for fact in facts]
    wanted = sorted({key for _, key in keyed if key is not None})
    documents = {key: await _read_floor(session, world, *key) for key in wanted}
    return [fact if key is None else run_record.resolve_names(fact, documents[key]) for fact, key in keyed]


def _name_key(fact: Fact, current: int) -> tuple[int, int] | None:
    """The ``(floor, rotation)`` whose document names something in ``fact``, or ``None``."""
    floor = run_record.name_floor(fact)
    if floor is None:
        return None
    if isinstance(fact, PersonaKilled):
        return floor, floor_personas.persona_rotation(fact.persona_id)
    return floor, current


async def _read_floor(session: AsyncSession, world: str, floor: int, rotation: int) -> Floor | None:
    """A floor's document for naming only: one that needs migrating names nothing, rather than failing the fold."""
    try:
        return await floor_fill.read_floor(session, world, floor, rotation=rotation)
    except floor_fill.FloorMigrationRequiredError:
        return None


async def _route(session: AsyncSession, world: str, bodies: AbstractSet[str]) -> str | None:
    """The open run a fold lands in: newest with an intersecting body, else newest, else ``None``."""
    rows = await _open_run_rows(session, world)
    for run_id, held in rows:
        if not bodies.isdisjoint(held):
            return run_id
    return rows[0][0] if rows else None


async def lock_open_run(session: AsyncSession, world: str, run_id: str) -> Run | None:
    """Lock ``run_id``'s row if it is still open, refreshed from the database, or ``None`` if it closed.

    ``FOR UPDATE`` on ``run`` (``db/LOCK_ORDER.md``, rank 7), with
    ``populate_existing`` because the link's session keeps instances across
    commits (``expire_on_commit=False``), so a row it already holds would
    otherwise be served stale. Does not commit: the caller holds the lock until
    its own commit or rollback. ``_apply`` and ``skill_xp_service`` share it.
    """
    result = await session.execute(
        select(Run)
        .where(col(Run.world) == world, col(Run.run_id) == run_id, col(Run.ended_at).is_(None))
        .with_for_update()
        .execution_options(populate_existing=True)
    )
    row: Run | None = result.scalar_one_or_none()
    return row


async def skill_xp_view(session: AsyncSession, world: str, run_id: str) -> SkillXpView | None:
    """``run_id``'s deepest floor and stored skill XP if it is open, else ``None`` (RFC 0017 A2).

    A plain-column select with no lock and no entity, as ``body_service`` reads a
    body, so a connection-long session never reads a stale row from its identity
    map. It does not widen ``get_run``'s rule: it returns no ``Run``.
    """
    result = await session.execute(
        select(col(Run.deepest_floor), col(Run.skill_xp)).where(
            col(Run.world) == world, col(Run.run_id) == run_id, col(Run.ended_at).is_(None)
        )
    )
    found = result.one_or_none()
    if found is None:
        return None
    deepest_floor, skill_xp = found
    return SkillXpView(deepest_floor=deepest_floor, skill_xp=skill_xp)


async def _open_run_rows(session: AsyncSession, world: str) -> list[tuple[str, list[str]]]:
    """Open runs in routing order, with their body lists."""
    result = await session.execute(
        select(col(Run.run_id), col(Run.actors))
        .where(col(Run.world) == world, col(Run.ended_at).is_(None))
        .order_by(col(Run.started_at).desc(), col(Run.run_id))
    )
    return [(run_id, held) for run_id, held in result.all()]


async def _apply(
    session: AsyncSession, world: str, run_id: str, facts: list[Fact], claim: str | None = None
) -> _Outcome:
    """Lock ``run_id`` if it is still open, claim ``claim`` if given, fold ``facts`` into it, commit.

    ``CLOSED`` when the run closed meanwhile, with nothing claimed; ``REPLAYED``
    when the claim was already taken, rolled back so the run row's lock is
    released and nothing is folded. Otherwise the record and the claim commit
    together in one transaction.
    """
    row = await lock_open_run(session, world, run_id)
    if row is None:
        return _Outcome.CLOSED
    if claim is not None:
        claimed = await ingested_event_service.claim_events(session, {claim})
        if not claimed[claim]:
            await session.rollback()
            return _Outcome.REPLAYED
    record = run_record.load(row.record)
    for fact in facts:
        run_record.apply(record, fact)
    # A new dict, assigned: JSONB has no in-place change tracking.
    row.record = dict(record)
    deepest = run_record.aggregate(record).deepest
    if deepest is not None and deepest > row.deepest_floor:
        row.deepest_floor = deepest
    await session.commit()
    return _Outcome.APPLIED


def _log_skipped(world: str, facts: list[Fact], why: str) -> None:
    LOGGER.info("run_fold_skipped", extra={**get_logging_context(), "world": world, "facts": len(facts), "why": why})
