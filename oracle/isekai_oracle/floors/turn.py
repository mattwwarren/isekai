"""The wheel: a world's rotation, the turn that raises it, and who may wait on it.

RFC 0010 D-WHEEL. A run that
closes with reason ``death`` turns its world's wheel: ``turn_world`` raises the
rotation in ``world_record`` by one inside ``run_service.close_run``'s own
transaction (it never commits), and floor generation keys the next rotation's
floors on the new ordinal and a seed turned by keyed RNG
(``floors.service.seed_for_rotation``). No stored floor is edited by a turn.

A world with no ``world_record`` row reads as rotation 0. The row is created
lazily by the first turn or reset, never by a read or a generation.

**The turning flag.** ``turn_world`` sets ``turning`` in the same UPDATE that
raises the rotation and clears it after the A4 hook (``enqueue_turn_work``)
returns, all in one transaction, so no writer lets a reader see it set. The
hook cannot commit, roll back or begin because it receives a restricted
statement-only view of the session. A flag found set in the database came from
a write outside that transaction (an operator); recovery is ``--reset`` or the
next turn, never a resend.

**The account from above** (RFC 0010 A4, D-ACCOUNT). The hook enqueues one
``generation_job`` of kind ``account`` in the turn's own transaction, behind a
savepoint of the hook's view, so the job is durable with the turn and a failed
enqueue costs the turn nothing; ``run_service.close_run`` starts it after the
commit through the registered scheduler, and a boot's redrive starts one a dead
process left. Only under the live-mode gate (``model_jobs_on``), the one the
persona and floor-name jobs use. The job writes the paragraph back through
``apply_account``, a compare-and-set that lands only while the world is still
at the job's rotation, and ``served_account`` serves it on ``hello`` as the
contract's ``Account``: its ``rotation`` is the turn the paragraph was written
at, and no row or no paragraph is the shipped one (``SHIPPED_ACCOUNT``,
rotation 0).

**The rotation grammar** (RFC 0010 A5, D-GROW). With ``ISEKAI_ROTATION_MOVES`` on, under the same
live-mode gate, the hook enqueues a second job, of kind ``rotation``, beside
the account: each behind a savepoint of its own and logged by its own event
(``_enqueue_turn_job``), so neither costs the other its job and neither blocks
the turn. The job writes the moves it was given back through ``apply_moves``,
the account's compare-and-set, tagged with the job's rotation, and
``stored_moves`` reads them for that rotation's floor generation. ``reset``
clears them with the account.

**The answer** (RFC 0013 A4, proposal D-ANSWER, not yet in ARCHITECTURE.md).
A turn with a run (a ``death`` close's) unconditionally settles the world's
answer. ``_settle_answer`` reads the run's record and the previous rotation's
stored answer, derives the new one (``floors.answer.next_answer``: a fresh
derivation whole, else the previous one step weaker) and writes it as the new
rotation's moves, all inside one savepoint with the catch outside it, so a
failed read or write logs ``world_answer_failed`` and the turn still commits.
The stored answer is logged as ``world_answer_stored`` by ``log_turned``, after
the commit, and its before/after payload is appended to ``activity_log`` in the
same transaction. ``apply_moves`` carries it beside the model's moves when the
rotation job lands. A command turn neither derives nor carries.

**The lost** (RFC 0019 A2, D-LOST as proposed, not yet in ARCHITECTURE.md).
A turn with a run also mints the lost persona, after the answer:
``_settle_lost`` reads the turning run's row (``_read_turning_run``), mints
the descriptor only when ``personas.admits`` the run (``floors.lost.mint``)
and stores it in ``world_record.lost`` with the moves' compare-and-set, inside
a savepoint of its own with the catch outside it, so a failed mint logs one
``world_lost_failed`` line and the turn still commits. No floor of the new
rotation exists yet, so she is placed when her floor is generated
(``stored_lost``); a stored floor is never edited. ``world_lost_minted`` is
logged by ``log_turned`` after the commit. ``reset`` clears her with the
moves.

**Who may wait.** Three readers, and only one of them waits:

* ``peek_rotation`` -- one SELECT; no row is ``(0, False)``.
* ``current_rotation`` -- the peek, serving the previous rotation while the
  flag is set. Never waits. Every ingest-path, death-path and best-effort
  reader uses it (``on_floor_entered``, ``generate_floor`` and ``read_floor``
  with no explicit rotation, fold naming, taunt, teaching).
* ``serving_rotation`` -- the bounded wait. Its one caller is the floor GET
  route, the read the player is blocked on: it ends the caller's transaction,
  polls the flag in short-lived sessions of its own for at most
  ``TURN_WAIT_BOUND_S``, and on timeout serves the previous rotation and logs
  ``floor_read_turn_timeout``. Dormant: no writer leaves the flag visible
  (A4 enqueues its account job inside the turn's transaction), so only a flag
  written from outside it is ever waited on.

**The previous run's record.** ``previous_run(session, world, rotation)`` reads
back the run that turned the wheel to ``rotation`` (RFC 0010 D-MEMORY). It finds the newest
``world_rotation`` audit row this module stages for a turn to ``rotation`` --
``run`` and ``rotation`` sit in its ``details`` -- and loads that run's record.
It never infers the run from ``Run.reason``: a command turn names no run and
reads as none, and a rotation's run is the one that turned the wheel to it,
not the newest to die. The audit row is therefore load-bearing: any archive or
retention job must keep ``world_rotation`` rows (``core/background_tasks.py``
archives nothing today). ``activity_log`` has no ``world`` column, so the world
and rotation are matched as ``details ->> 'world'`` and ``details ->>
'rotation'``, and the lookup is served by the partial expression index
``ix_activity_log_world_rotation`` declared on ``ActivityLog`` (#596). The
query builds those expressions with the model's ``details_text``, the builder
the index uses, with the key names and the resource type inlined as literals,
so the planner can match the index's text.

**The command.** ``python -m isekai_oracle.floors.turn <world> [--reset]`` is a
testing tool for disposable worlds. A turn builds no floor (this module cannot
import ``floors.service`` without a cycle); it prints the ``demo.seed_floor``
command that does. ``--reset`` returns the world to rotation 0 and keeps every
stored floor row, so a later turn REUSES the old rotation-1 floors and their
``persona:r1:...`` ids, which collide with that era's conversation history,
backfill jobs and run records.

Running it with ``python -m`` imports this module twice: ``floors/__init__``
imports ``floors.service``, which imports this module, so the package copy is
in ``sys.modules`` before ``runpy`` executes a second copy as ``__main__`` and
Python warns (``RuntimeWarning: ... found in sys.modules``). The warning is
harmless here and deliberately not suppressed: the command path uses only the
``__main__`` copy's own ``turn_world``, ``reset_world`` and ``main``, the
logger name below is literal, and ``floors.service`` reads the package copy's
constants.
"""

from __future__ import annotations

import argparse
import asyncio
import dataclasses
import enum
import logging
from collections.abc import AsyncIterator, Awaitable, Callable, Sequence
from contextlib import AbstractAsyncContextManager, asynccontextmanager
from dataclasses import dataclass
from datetime import UTC, datetime
from typing import Any, NoReturn
from uuid import UUID, uuid4

import sqlalchemy as sa
from pydantic import ValidationError
from sqlalchemy import select, update
from sqlalchemy.dialects.postgresql import insert as pg_insert
from sqlalchemy.engine import Result
from sqlalchemy.ext.asyncio import AsyncSession
from sqlalchemy.sql import Executable
from sqlmodel import col

from isekai_oracle.contract.link_session import Account
from isekai_oracle.contract.rotation import Answer, RotationMove
from isekai_oracle.core.config import settings
from isekai_oracle.core.logging import configure_logging, get_logging_context
from isekai_oracle.db import session as db_session
from isekai_oracle.domain import run_record
from isekai_oracle.floors import answer, rotation_moves
from isekai_oracle.floors import lost as lost_module
from isekai_oracle.models.activity_log import (
    DETAILS_OPERATION,
    DETAILS_ROTATION,
    DETAILS_RUN,
    DETAILS_WORLD,
    WORLD_ROTATION_RESOURCE_TYPE,
    ActivityAction,
    ActivityLog,
    details_text,
)
from isekai_oracle.models.generation_job import GenerationJob, GenerationJobKind
from isekai_oracle.models.invention_job import JobStatus
from isekai_oracle.models.run import Run
from isekai_oracle.models.world_record import WorldRecord

# Why: under ``python -m`` this module's ``__name__`` is ``"__main__"``, outside the
# ``isekai_oracle`` logger hierarchy ``configure_logging`` sets a level on, so its INFO records would be dropped.
LOGGER = logging.getLogger("isekai_oracle.floors.turn")

TURN_WAIT_BOUND_S = 3.0
"""The bounded wait of a floor read during a turn, on the wall clock (D-WALL).

Below ``game/floors/floor_loader.gd``'s ``ORACLE_LOAD_TIMEOUT_S`` (5.0 s),
leaving about two seconds for the read itself and a fallback generation.
"""

TURN_POLL_INTERVAL_S = 0.1
"""How often the bounded wait re-reads the flag."""

SLEEP = asyncio.sleep
"""The wait's one sleep, a module global so a test can observe it instead of sleeping."""

SOURCE_RUN_ENDED = "run_ended"
SOURCE_COMMAND = "command"
WORLD_ROTATION_RESOURCE = WORLD_ROTATION_RESOURCE_TYPE
"""The audit row's ``resource_type``, defined beside the index whose predicate names it."""
OPERATION_TURN = "turn"
"""The audit row's ``operation`` for a turn: written by ``turn_world``, read by ``previous_run``."""
ANSWER_SETTLEMENT_RESOURCE_TYPE = "world_answer"
"""The append-only activity-log resource type for an A4 answer settlement."""
OPERATION_ANSWER_SETTLEMENT = "answer_settlement"
"""The answer settlement operation stored beside the before/after payload."""
HOOK_TRANSACTION_ERROR = "enqueue_turn_work must not commit or roll back the session"

SHIPPED_ACCOUNT = (
    "But we are only delaying the inevitable. No one makes it past floor 5. And the monsters always come back."
)
"""The account from above served at rotation zero, before any account job lands (RFC 0010 A4).

Lore 0003's brief, its last three sentences verbatim. The offline game (B2,
#535) holds the identical string so the connected and offline screens agree.
"""

DESCRIPTION = (
    "TESTING TOOL for disposable worlds. Raises a world's rotation by one without a run (the wheel a death "
    "turns), or with --reset returns it to rotation 0. A turn builds no floor; run the seed command it prints."
)
WORLD_HELP = "the world whose rotation to change"
RESET_HELP = (
    "return the world to rotation 0. TESTING ONLY: this keeps every stored floor row, so a later turn REUSES the "
    "old rotation-1 floors and their persona:r1:... ids, which collide with that era's conversation history, "
    "backfill jobs and run records. Disposable worlds only."
)


@dataclass(frozen=True, slots=True)
class TurnOutcome:
    """One turn: the world, the rotation it left and the rotation it raised the wheel to.

    ``run`` is the run that turned it (``None`` for a command turn), and
    ``jobs`` the generation jobs the turn's hook enqueued in its transaction,
    for the caller to start once that transaction has committed. ``answer``
    is the answer the turn stored for the new rotation (RFC 0013 A4), and
    ``answer_carried`` whether it was the previous one decayed rather than
    freshly derived; ``log_turned`` reports both after the commit. ``lost``
    is the lost persona's descriptor the turn stored (RFC 0019 A2), reported
    by ``log_turned`` too.
    """

    world: str
    previous: int
    rotation: int
    run: str | None = None
    jobs: tuple[UUID, ...] = ()
    answer: Answer | None = None
    answer_carried: bool = False
    lost: lost_module.StoredLost | None = None


class WriteOutcome(enum.StrEnum):
    """What a compare-and-set write to the world did (``apply_account``, ``apply_moves``).

    Wrote it, or found the world at another rotation (or no row).
    """

    APPLIED = "applied"
    SUPERSEDED = "superseded"


class UnreadableRunRecordError(RuntimeError):
    """The run record could not safely participate in answer settlement or the lost's mint."""


@dataclass(frozen=True, slots=True)
class RotationPeek:
    """A world's stored rotation and turning flag, as one read saw them."""

    rotation: int
    turning: bool


class TurnWorkSession:
    """Statement-only view of the turn transaction offered to the A4 hook.

    It can execute a statement and take a savepoint, and nothing else: no
    handle on the session, its connection or the transaction ever reaches the
    hook. A savepoint can only undo itself; it cannot commit, roll back or
    begin the host transaction, which is what the three refusals guard.
    """

    __slots__ = ("__begin_nested", "__execute")

    def __init__(
        self,
        execute: Callable[[Executable], Awaitable[Result[Any]]],
        begin_nested: Callable[[], AbstractAsyncContextManager[object]],
    ) -> None:
        self.__execute = execute
        self.__begin_nested = begin_nested

    async def execute(self, statement: Executable) -> Result[Any]:
        """Execute a statement without exposing transaction lifecycle methods."""
        return await self.__execute(statement)

    @asynccontextmanager
    async def savepoint(self) -> AsyncIterator[None]:
        """Run the block inside a savepoint that rolls back alone if the block raises.

        Yields ``None`` on purpose: the transaction object a savepoint opens
        carries ``.session``, which would hand the hook the whole session.
        ``txid_current()`` is the top-level transaction's id, so the turn's
        guard reads the same value inside a savepoint and after one.
        """
        async with self.__begin_nested():
            yield

    async def commit(self) -> NoReturn:
        """Reject a hook attempt before it can commit the host transaction."""
        raise RuntimeError(HOOK_TRANSACTION_ERROR)

    async def rollback(self) -> NoReturn:
        """Reject a hook attempt before it can roll back the host transaction."""
        raise RuntimeError(HOOK_TRANSACTION_ERROR)

    async def begin(self) -> NoReturn:
        """Reject a hook attempt before it can start a new transaction."""
        raise RuntimeError(HOOK_TRANSACTION_ERROR)


async def peek_rotation(session: AsyncSession, world: str) -> RotationPeek:
    """One SELECT of ``world``'s wheel. No row is rotation 0, not turning. Takes no lock, never commits."""
    result = await session.execute(
        select(col(WorldRecord.rotation), col(WorldRecord.turning)).where(col(WorldRecord.world) == world)
    )
    row = result.first()
    if row is None:
        return RotationPeek(rotation=0, turning=False)
    return RotationPeek(rotation=int(row.rotation), turning=bool(row.turning))


def _settled(peek: RotationPeek) -> int:
    """The rotation to serve: the stored one, or the one before it while a turn is under way.

    The turn raises the rotation and sets the flag in one UPDATE, so while the
    flag is set the stored rotation is already the new one, and the previous
    rotation is the only one guaranteed to be generated in full.
    """
    return max(peek.rotation - 1, 0) if peek.turning else peek.rotation


async def current_rotation(session: AsyncSession, world: str) -> int:
    """The rotation to serve now, without waiting: the previous one while the flag is set."""
    return _settled(await peek_rotation(session, world))


async def serving_rotation(session: AsyncSession, world: str) -> int:
    """The rotation a blocked floor read serves: wait a bounded time for a turn to finish, then fall back.

    The one caller is the floor GET route. On the fast path (no turn under
    way) this is one SELECT. Otherwise the caller's transaction is rolled back
    first -- the peek was a pure read and the route holds no other work on its
    session -- so the request holds no connection while it sleeps, and each
    poll borrows one pooled connection for one SELECT in a session of its own.
    """
    peek = await peek_rotation(session, world)
    if not peek.turning:
        return peek.rotation
    await session.rollback()

    loop = asyncio.get_running_loop()
    # wall-clock: a bounded wait on a downstream round-trip (D-WALL); the run clock
    # does not advance while the player waits on this read.
    started = loop.time()
    while loop.time() - started < TURN_WAIT_BOUND_S:
        await SLEEP(TURN_POLL_INTERVAL_S)
        async with db_session.async_session_maker() as poll_session:
            peek = await peek_rotation(poll_session, world)
        if not peek.turning:
            return peek.rotation

    served = _settled(peek)
    LOGGER.warning(
        "floor_read_turn_timeout",
        extra={
            **get_logging_context(),
            "world": world,
            "rotation": peek.rotation,
            "served_rotation": served,
            "waited_s": loop.time() - started,
            "bound_s": TURN_WAIT_BOUND_S,
        },
    )
    return served


async def previous_run(session: AsyncSession, world: str, rotation: int) -> run_record.PreviousRun | None:
    """The run that turned ``world``'s wheel to ``rotation``, with its record, or ``None``. No lock, no commit.

    RFC 0010 D-MEMORY. Read from
    the newest ``world_rotation`` audit row whose ``operation`` is a turn to
    ``rotation`` (A1's row, staged in the close's own transaction, so it is
    visible once the close commits) -- never inferred from the newest run with
    reason ``death``. Relies on that row being retained: an archive or
    retention job that removed ``world_rotation`` rows would make this return
    ``None``. Served by the partial expression index
    ``ix_activity_log_world_rotation`` (#596): ``details``' keys are read with
    ``->>`` through ``details_text``, the builder the index is declared with,
    and the keys and resource type are SQL literals rather than bound
    parameters, so the planner matches the index on every plan.

    ``None`` at rotation 0 (without a query), for a command turn (no run), when
    the run's row is gone, or when its stored record cannot be read: a broken
    record logs ``previous_run_unreadable`` and degrades to no record, because
    raising would block every floor of the rotation. An empty record is
    returned as it is; whether it says anything is ``PreviousRun.has_facts``.
    """
    if rotation <= 0:
        return None
    details = col(ActivityLog.details)
    found = await session.execute(
        select(details_text(details, DETAILS_RUN))
        .where(
            col(ActivityLog.resource_type) == sa.literal_column(f"'{WORLD_ROTATION_RESOURCE}'"),
            details_text(details, DETAILS_OPERATION) == OPERATION_TURN,
            details_text(details, DETAILS_WORLD) == world,
            details_text(details, DETAILS_ROTATION) == str(rotation),
        )
        .order_by(col(ActivityLog.created_at).desc(), col(ActivityLog.id))
        .limit(1)
    )
    run_id: str | None = found.scalar_one_or_none()
    if run_id is None:
        return None
    row = (
        await session.execute(
            select(col(Run.record), col(Run.deepest_floor)).where(col(Run.world) == world, col(Run.run_id) == run_id)
        )
    ).first()
    if row is None:
        return None
    try:
        record = run_record.load(row.record)
    except ValidationError as exc:
        # Counts only: ``str(exc)`` and ``exc.errors()`` echo the stored record back.
        LOGGER.warning(
            "previous_run_unreadable",
            extra={
                **get_logging_context(),
                "world": world,
                "rotation": rotation,
                "run": run_id,
                "error_count": exc.error_count(),
            },
        )
        return None
    return run_record.PreviousRun(run_id=run_id, deepest_floor=int(row.deepest_floor), record=record)


async def served_account(session: AsyncSession, world: str) -> Account:
    """The account ``hello`` serves: the stored paragraph as written, or the shipped one. No lock, never commits.

    One SELECT of ``account``. The stored value is the contract's ``Account``
    as JSON, so its ``rotation`` is the turn it was written at, which trails
    the world's while the job for the newest turn is pending; the turning flag
    changes nothing here. No row, or no paragraph yet, is
    ``Account(rotation=0, text=SHIPPED_ACCOUNT)``. A value that will not read
    back as an ``Account`` logs ``account_unreadable`` (counts only, never the
    stored text) and serves the shipped paragraph, because ``hello`` must not
    fail over it.
    """
    shipped = Account(rotation=0, text=SHIPPED_ACCOUNT)
    stored: str | None = (
        await session.execute(select(col(WorldRecord.account)).where(col(WorldRecord.world) == world))
    ).scalar_one_or_none()
    if stored is None:
        return shipped
    try:
        return Account.model_validate_json(stored)
    except ValidationError as exc:
        # Counts only: ``str(exc)`` and ``exc.errors()`` echo the stored text back.
        LOGGER.warning(
            "account_unreadable",
            extra={**get_logging_context(), "world": world, "error_count": exc.error_count()},
        )
        return shipped


async def apply_account(session: AsyncSession, world: str, rotation: int, text: str) -> WriteOutcome:
    """Write ``text`` as ``world``'s account for ``rotation``, only while the world is still at it. Commits.

    One ``UPDATE ... WHERE rotation = :rotation RETURNING``: the row lock and
    the compare-and-set in one statement, as ``turn_world``'s raise is, so a
    late job for an earlier turn can never overwrite a later one. No row back
    is ``SUPERSEDED`` (the wheel moved on, or the world has no row) and nothing
    is written. Only ``account`` moves; no ``activity_log`` row is written: the
    paragraph is replaced whole, and its provenance is the job row's ``text``
    and ``response_json`` and its ``model_call`` row. ``text`` must already be
    a valid ``Account`` text (the job validates it first).
    """
    stored = Account(rotation=rotation, text=text).model_dump_json()
    landed = await session.execute(
        update(WorldRecord)
        .where(col(WorldRecord.world) == world, col(WorldRecord.rotation) == rotation)
        .values(account=stored)
        .returning(col(WorldRecord.world))
        .execution_options(synchronize_session=False)
    )
    applied = landed.first() is not None
    await session.commit()
    if not applied:
        return WriteOutcome.SUPERSEDED
    LOGGER.info(
        "account_applied",
        extra={**get_logging_context(), "world": world, "rotation": rotation, "length": len(text)},
    )
    return WriteOutcome.APPLIED


async def stored_moves(session: AsyncSession, world: str, rotation: int) -> tuple[RotationMove, ...] | None:
    """The rotation grammar's moves stored for ``rotation`` (RFC 0010 A5), or ``None``. No lock, never commits.

    One SELECT of ``moves``. No row, no moves, or moves tagged with another
    rotation (a stale write for an earlier turn, or a world reset under them)
    is ``None``, silently. ``()`` is a real answer: the model said the stair
    grew nothing. A value that will not read back logs
    ``rotation_moves_unreadable`` (counts only, never the stored text) and is
    ``None``, because a floor read must not fail over it. A SQL error is not
    caught: it propagates like ``previous_run``'s, which is why the turn's
    answer step reads it inside its savepoint (``_settle_answer``).
    """
    stored: str | None = (
        await session.execute(select(col(WorldRecord.moves)).where(col(WorldRecord.world) == world))
    ).scalar_one_or_none()
    if stored is None:
        return None
    try:
        loaded = rotation_moves.load_moves(stored)
    except ValidationError as exc:
        # Counts only: ``str(exc)`` and ``exc.errors()`` echo the stored text back.
        LOGGER.warning(
            "rotation_moves_unreadable",
            extra={**get_logging_context(), "world": world, "rotation": rotation, "error_count": exc.error_count()},
        )
        return None
    if loaded.rotation != rotation:
        return None
    return tuple(loaded.moves)


async def apply_moves(session: AsyncSession, world: str, rotation: int, moves: Sequence[RotationMove]) -> WriteOutcome:
    """Write ``moves`` as ``world``'s moves for ``rotation``, only while the world is still at it. Commits.

    ``apply_account``'s compare-and-set (RFC 0010 A5), through ``_store_moves``:
    one ``UPDATE ... WHERE rotation = :rotation RETURNING``, so a late job for
    an earlier turn never writes over a later one, and no row back is
    ``SUPERSEDED`` with nothing written. Only ``moves`` moves. ``moves`` must
    already have passed ``rotation_moves.validate_reply`` (the job validates it
    first); the stored value is tagged with ``rotation`` so a floor of a later
    rotation never reads it. Logs ``rotation_moves_stored`` once it lands, with
    ``move_count`` the offered moves.

    The wipe stores the rotation's answer before this job runs (RFC 0013 A4),
    so the write keeps it: the world row is locked first (``SELECT ... FOR
    UPDATE``, rank 8 of ``db/LOCK_ORDER.md``, the only lock this transaction
    takes), the stored value read back through ``stored_moves``, and an answer
    tagged with ``rotation`` written after ``moves`` -- unless ``moves`` already
    carry one, which are written as given.
    """
    await session.execute(select(col(WorldRecord.rotation)).where(col(WorldRecord.world) == world).with_for_update())
    stored = await stored_moves(session, world, rotation)
    kept = None
    if stored is not None and rotation_moves.stored_answer(moves) is None:
        kept = rotation_moves.stored_answer(stored)
    applied = await _store_moves(session, world, rotation, [*moves] if kept is None else [*moves, kept])
    await session.commit()
    if not applied:
        return WriteOutcome.SUPERSEDED
    LOGGER.info(
        "rotation_moves_stored",
        extra={**get_logging_context(), "world": world, "rotation": rotation, "move_count": len(moves)},
    )
    return WriteOutcome.APPLIED


async def _store_moves(session: AsyncSession, world: str, rotation: int, moves: Sequence[RotationMove]) -> bool:
    """Write ``moves`` tagged with ``rotation`` while the world is still at it; whether a row came back. No commit.

    The compare-and-set both ``apply_moves`` and the turn's answer step
    (``_settle_answer``) write through: the row lock and the check in one
    ``UPDATE ... WHERE rotation = :rotation RETURNING``.
    """
    landed = await session.execute(
        update(WorldRecord)
        .where(col(WorldRecord.world) == world, col(WorldRecord.rotation) == rotation)
        .values(moves=rotation_moves.dump_moves(rotation, moves))
        .returning(col(WorldRecord.world))
        .execution_options(synchronize_session=False)
    )
    return landed.first() is not None


async def _read_run_record(session: AsyncSession, outcome: TurnOutcome) -> run_record.RunRecord | None:
    """The turning run's record, or ``None`` with no row (or no run). No lock.

    One SELECT of ``Run.record``; ``close_run`` already holds the run's row
    lock, so the record is the one every fold before the close committed. A
    broken record logs ``world_answer_record_unreadable`` (counts only,
    never the stored text) and raises ``UnreadableRunRecordError`` so answer
    settlement fails without writing a new rotation value; the name is not
    ``previous_run``'s ``previous_run_unreadable``.
    """
    raw: dict[str, object] | None = (
        await session.execute(
            select(col(Run.record)).where(col(Run.world) == outcome.world, col(Run.run_id) == outcome.run)
        )
    ).scalar_one_or_none()
    if raw is None:
        return None
    try:
        return run_record.load(raw)
    except ValidationError as exc:
        # Counts only: ``str(exc)`` and ``exc.errors()`` echo the stored record back.
        LOGGER.warning(
            "world_answer_record_unreadable",
            extra={
                **get_logging_context(),
                "world": outcome.world,
                "rotation": outcome.rotation,
                "run": outcome.run,
                "error_count": exc.error_count(),
            },
        )
        raise UnreadableRunRecordError from None


async def _settle_answer(session: AsyncSession, outcome: TurnOutcome) -> answer.SettledAnswer | None:
    """Derive the new rotation's answer and store it as the rotation's moves (RFC 0013 A4). No commit.

    ``_enqueue_turn_job``'s shape on the host session: every statement --
    the record's SELECT, the previous answer's SELECT (``stored_moves`` lets a
    SQL error propagate) and the write -- runs inside one savepoint, with the
    ``try`` outside it. Postgres aborts a transaction after a failed statement,
    so a Python ``try`` alone would not do. Ordinary failures roll back to the
    savepoint, log ``world_answer_failed`` and cost at most this one answer.
    Nothing is stored when nothing derives or carries: the column keeps a
    value tagged with an older rotation, which no reader of the new one sees.
    An unreadable record is a settlement failure rather than a derivation
    miss: the previous answer is left untouched and an audit records the
    absent after-state. A previous answer that decays below the minimum is
    likewise audited with an explicit null after-state.
    The world row is already locked by ``turn_world``'s UPDATE, so the
    compare-and-set always lands. A successful settlement also stages its
    append-only before/after audit row in this transaction.
    """
    previous: Answer | None = None
    try:
        async with session.begin_nested():
            previous = rotation_moves.stored_answer(await stored_moves(session, outcome.world, outcome.previous) or ())
            record = await _read_run_record(session, outcome)
            settled = answer.next_answer(record, previous)
            if settled is not None and not await _store_moves(
                session, outcome.world, outcome.rotation, [settled.answer]
            ):
                settled = None
            if previous is not None or settled is not None:
                _add_answer_settlement_audit(
                    session,
                    outcome,
                    previous=previous,
                    settled=settled,
                    reason="strength_exhaustion" if settled is None else ("decay" if settled.carried else "derived"),
                )
    except UnreadableRunRecordError:
        LOGGER.exception(
            "world_answer_failed",
            extra={
                **get_logging_context(),
                "world": outcome.world,
                "rotation": outcome.rotation,
                "run": outcome.run,
                "error_type": UnreadableRunRecordError.__name__,
            },
        )
        if previous is not None:
            _add_answer_settlement_audit(
                session,
                outcome,
                previous=previous,
                settled=None,
                reason="unreadable_record",
            )
        return None
    except Exception as exc:
        LOGGER.exception(
            "world_answer_failed",
            extra={
                **get_logging_context(),
                "world": outcome.world,
                "rotation": outcome.rotation,
                "run": outcome.run,
                "error_type": type(exc).__name__,
            },
        )
        return None
    else:
        return settled


async def _read_turning_run(session: AsyncSession, outcome: TurnOutcome) -> run_record.PreviousRun | None:
    """The turning run as the next rotation will read it, or ``None`` with no run or no row. No lock, logs nothing.

    The same two columns ``previous_run`` reads, so the turn's admission and
    generation's agree. A broken record raises ``UnreadableRunRecordError``
    ``from None`` and logs nothing here, so the lost's one failure line is
    ``_settle_lost``'s and its traceback never carries the validation error:
    ``str(exc)`` would echo the stored record. It is read before any depth
    decision because ``PreviousRun.deepest`` may need the record to prove the
    depth, so an unreadable record is a logged failure at any depth.
    """
    if outcome.run is None:
        return None
    row = (
        await session.execute(
            select(col(Run.record), col(Run.deepest_floor)).where(
                col(Run.world) == outcome.world, col(Run.run_id) == outcome.run
            )
        )
    ).first()
    if row is None:
        return None
    try:
        record = run_record.load(row.record)
    except ValidationError:
        raise UnreadableRunRecordError from None
    return run_record.PreviousRun(run_id=outcome.run, deepest_floor=int(row.deepest_floor), record=record)


async def _store_lost(session: AsyncSession, world: str, rotation: int, lost: lost_module.StoredLost) -> bool:
    """Write ``lost`` while the world is still at ``rotation``; whether a row came back. No commit.

    ``_store_moves``' compare-and-set on its own column, so it never touches
    ``moves`` and no moves writer touches it.
    """
    landed = await session.execute(
        update(WorldRecord)
        .where(col(WorldRecord.world) == world, col(WorldRecord.rotation) == rotation)
        .values(lost=lost_module.dump_lost(lost))
        .returning(col(WorldRecord.world))
        .execution_options(synchronize_session=False)
    )
    return landed.first() is not None


async def _settle_lost(session: AsyncSession, outcome: TurnOutcome) -> lost_module.StoredLost | None:
    """Mint the lost persona's descriptor for the new rotation and store it (RFC 0019 A2). No commit.

    ``_settle_answer``'s shape: the run's read and the write run inside one
    savepoint with the ``try`` outside it, so a failure (an unreadable record
    included) rolls back to the savepoint, logs ``world_lost_failed`` once and
    costs only her. A run ``personas.admits`` does not admit mints nothing. The
    world row is already locked by ``turn_world``'s UPDATE, so the
    compare-and-set always lands.
    """
    try:
        async with session.begin_nested():
            minted = lost_module.mint(await _read_turning_run(session, outcome), outcome.rotation)
            if minted is not None and not await _store_lost(session, outcome.world, outcome.rotation, minted):
                minted = None
    except Exception as exc:
        LOGGER.exception(
            "world_lost_failed",
            extra={
                **get_logging_context(),
                "world": outcome.world,
                "rotation": outcome.rotation,
                "run": outcome.run,
                "error_type": type(exc).__name__,
            },
        )
        return None
    else:
        return minted


async def stored_lost(session: AsyncSession, world: str, rotation: int, floor: int) -> lost_module.StoredLost | None:
    """The lost persona stored for ``rotation``'s ``floor`` (RFC 0019 A2), or ``None``. No lock, never commits.

    ``None`` at rotation 0 (without a query), with no row or no descriptor,
    and for a descriptor tagged with another rotation or floor. A value that
    will not read back logs ``world_lost_unreadable`` (counts only, never the
    stored text) and is ``None``, so a floor serve never fails over it.
    """
    if rotation <= 0:
        return None
    stored: str | None = (
        await session.execute(select(col(WorldRecord.lost)).where(col(WorldRecord.world) == world))
    ).scalar_one_or_none()
    if stored is None:
        return None
    try:
        loaded = lost_module.load_lost(stored)
    except ValidationError as exc:
        # Counts only: ``str(exc)`` and ``exc.errors()`` echo the stored text back.
        LOGGER.warning(
            "world_lost_unreadable",
            extra={
                **get_logging_context(),
                "world": world,
                "rotation": rotation,
                "floor": floor,
                "error_count": exc.error_count(),
            },
        )
        return None
    if loaded.rotation != rotation or loaded.floor != floor:
        return None
    return loaded


def model_jobs_on() -> bool:
    """The live-mode gate every generation job's producer shares (RFC 0010 S3, A3, A4, A5).

    Off in ``recorded`` mode, where every job would fail on a missing capture
    and leave nothing but failed rows behind it.
    """
    return settings.oracle_model_mode == "live"


def rotation_moves_on() -> bool:
    """The rotation job's gate (RFC 0010 A5): ``ISEKAI_ROTATION_MOVES`` and the live-mode gate.

    The setting is read first, so with it off a gate that raises is reached
    (and logged) once, by the account producer, not twice.
    """
    return settings.rotation_moves and model_jobs_on()


async def enqueue_turn_work(session: TurnWorkSession, outcome: TurnOutcome) -> tuple[UUID, ...]:
    """The turn's own work: enqueue its account job (RFC 0010 A4) and its rotation job (A5). Never raises.

    Returns the ids enqueued, the account's first. Called by ``turn_world``
    inside the close's single transaction, holding ``run`` (rank 7) and
    ``world_record`` (rank 8) of ``db/LOCK_ORDER.md``. It may execute
    statements on the view it is handed and take a savepoint of it, and
    nothing else: transaction lifecycle methods are deliberately unavailable,
    and it takes no lock on a ranked table -- every other rank is lower, and
    taking one now would invert the order. ``generation_job`` is unranked.

    Each job is its own producer through ``_enqueue_turn_job``: its own gate,
    its own savepoint and its own failure event (``account_job_enqueue_failed``,
    ``rotation_job_enqueue_failed``), so one failing never costs the other its
    job and neither ever blocks the turn. ``turn_world``'s txid check still
    refuses a hook that committed.

    The account job is under the live-mode gate (``model_jobs_on``); the
    rotation job also needs ``ISEKAI_ROTATION_MOVES`` (``rotation_moves_on``).
    One job of each kind per turn, keyed ``<kind>:<world>:r<rotation>:<run or
    "command">`` with ``ON CONFLICT DO NOTHING``, so a second call for the same
    turn enqueues none. The gates and inserts are looked up when the hook runs,
    so a test that replaces one by name reaches this path.
    """
    account = await _enqueue_turn_job(
        session,
        outcome,
        enabled=model_jobs_on,
        insert=_insert_account_job,
        failed_event="account_job_enqueue_failed",
    )
    rotation = await _enqueue_turn_job(
        session,
        outcome,
        enabled=rotation_moves_on,
        insert=_insert_rotation_job,
        failed_event="rotation_job_enqueue_failed",
    )
    return account + rotation


TurnJobInsert = Callable[[TurnWorkSession, TurnOutcome], Awaitable[tuple[UUID, ...]]]


async def _enqueue_turn_job(
    session: TurnWorkSession,
    outcome: TurnOutcome,
    *,
    enabled: Callable[[], bool],
    insert: TurnJobInsert,
    failed_event: str,
) -> tuple[UUID, ...]:
    """One producer of the turn's hook: its gate and its insert in one ``try``, the insert in a savepoint.

    ``floors.service._enqueue_in_savepoint``'s shape over the restricted view:
    a failed statement has already been rolled back to the savepoint by the
    time it is logged as ``failed_event``, so the turn's transaction is still
    usable and the rotation commits without the job. A Python ``try`` alone
    would not do: Postgres aborts the transaction after a failed statement.
    The gate is read inside the ``try``, so a gate that raises is absorbed too.
    """
    try:
        if not enabled():
            return ()
        async with session.savepoint():
            return await insert(session, outcome)
    except Exception as exc:
        LOGGER.exception(
            failed_event,
            extra={
                **get_logging_context(),
                "world": outcome.world,
                "rotation": outcome.rotation,
                "run": outcome.run,
                "error_type": type(exc).__name__,
            },
        )
        return ()


async def _insert_account_job(work: TurnWorkSession, outcome: TurnOutcome) -> tuple[UUID, ...]:
    """One ``queued`` account job for the turn, a no-op if the same turn already queued one."""
    return await _insert_turn_job(work, outcome, GenerationJobKind.ACCOUNT, "account")


async def _insert_rotation_job(work: TurnWorkSession, outcome: TurnOutcome) -> tuple[UUID, ...]:
    """One ``queued`` rotation job for the turn (RFC 0010 A5), a no-op if the same turn already queued one."""
    return await _insert_turn_job(work, outcome, GenerationJobKind.ROTATION, "rotation")


async def _insert_turn_job(
    work: TurnWorkSession, outcome: TurnOutcome, kind: GenerationJobKind, prefix: str
) -> tuple[UUID, ...]:
    """One ``queued`` job of ``kind`` for the turn, keyed ``<prefix>:<world>:r<rotation>:<run or "command">``."""
    inserted = await work.execute(
        pg_insert(GenerationJob)
        .values(
            kind=kind,
            world=outcome.world,
            rotation=outcome.rotation,
            floor=None,
            subject=f"{prefix}:{outcome.world}:r{outcome.rotation}:{outcome.run or SOURCE_COMMAND}",
            status=JobStatus.QUEUED,
            attempts=0,
        )
        .on_conflict_do_nothing(index_elements=["world", "rotation", "kind", "subject"])
        .returning(col(GenerationJob.id))
    )
    return tuple(inserted.scalars().all())


async def _txid(session: AsyncSession) -> int:
    """Read the current database transaction identity."""
    return int((await session.execute(select(sa.func.txid_current()))).scalar_one())


async def _ensure_row(session: AsyncSession, world: str) -> None:
    """Create ``world``'s row lazily, at rotation 0, if it has none."""
    await session.execute(pg_insert(WorldRecord).values(world=world).on_conflict_do_nothing(index_elements=["world"]))


async def turn_world(
    session: AsyncSession,
    world: str,
    *,
    source: str = SOURCE_COMMAND,
    run: str | None = None,
) -> TurnOutcome:
    """Raise ``world``'s rotation by one in the caller's transaction. Does not commit.

    The UPDATE is the row lock and the atomic raise in one statement, so two
    concurrent turns serialize on the row and each adds exactly one: the
    second waits for the first's transaction, then re-reads the raised value.

    The returned outcome carries the ids of the jobs the hook enqueued
    (``jobs``); the caller starts them only after its own commit. A hook that
    raised would roll back the close, the rotation raise and the flag together;
    neither hook (the account's, the rotation grammar's) raises.

    A turn with a ``run`` unconditionally settles the world's answer (RFC 0013
    A4, ``_settle_answer``) before the audit row is staged, behind its own
    savepoint. An unreadable record is a settlement failure: it leaves the
    previous answer untouched and the close still commits. The outcome carries
    what was stored (``answer``, ``answer_carried``). The run's death close is
    the only production caller with a run; a command turn (``run=None``)
    neither derives nor carries.

    The same turn then mints the lost persona (RFC 0019 A2, ``_settle_lost``),
    behind a savepoint of its own, only when ``personas.admits`` the run; a
    failed mint costs her alone. The outcome carries what was stored
    (``lost``).
    """
    await _ensure_row(session, world)
    raised = await session.execute(
        update(WorldRecord)
        .where(col(WorldRecord.world) == world)
        .values(rotation=col(WorldRecord.rotation) + 1, turning=True)
        .returning(col(WorldRecord.rotation))
        .execution_options(synchronize_session=False)
    )
    rotation = int(raised.scalar_one())
    outcome = TurnOutcome(world=world, previous=rotation - 1, rotation=rotation, run=run)

    before = await _txid(session)
    jobs = await enqueue_turn_work(TurnWorkSession(session.execute, session.begin_nested), outcome)
    if await _txid(session) != before:
        raise RuntimeError(HOOK_TRANSACTION_ERROR)
    outcome = dataclasses.replace(outcome, jobs=jobs)

    await session.execute(
        update(WorldRecord)
        .where(col(WorldRecord.world) == world)
        .values(turning=False)
        .execution_options(synchronize_session=False)
    )
    if run is not None:
        settled = await _settle_answer(session, outcome)
        if settled is not None:
            outcome = dataclasses.replace(outcome, answer=settled.answer, answer_carried=settled.carried)
        outcome = dataclasses.replace(outcome, lost=await _settle_lost(session, outcome))
    _add_rotation_audit(
        session,
        operation=OPERATION_TURN,
        outcome=outcome,
        source=source,
        run=run,
    )
    return outcome


async def reset_world(
    session: AsyncSession,
    world: str,
    *,
    source: str = SOURCE_COMMAND,
) -> int:
    """Return ``world`` to rotation 0, clearing the flag, account, moves and lost. Keeps every floor row. No commit.

    Returns the rotation it left. Takes the same rank-8 row lock a turn does,
    so a reset racing a turn serializes with it.
    """
    await _ensure_row(session, world)
    previous = await session.execute(
        select(col(WorldRecord.rotation)).where(col(WorldRecord.world) == world).with_for_update()
    )
    left = int(previous.scalar_one())
    await session.execute(
        update(WorldRecord)
        .where(col(WorldRecord.world) == world)
        .values(rotation=0, turning=False, account=None, moves=None, lost=None)
        .execution_options(synchronize_session=False)
    )
    _add_rotation_audit(
        session,
        operation="reset",
        outcome=TurnOutcome(world=world, previous=left, rotation=0),
        source=source,
        run=None,
    )
    return left


def _add_rotation_audit(
    session: AsyncSession,
    *,
    operation: str,
    outcome: TurnOutcome,
    source: str,
    run: str | None,
) -> None:
    """Stage the immutable rotation audit row in the caller's transaction."""
    context = get_logging_context()
    session.add(
        ActivityLog(
            id=uuid4(),
            action=ActivityAction.UPDATE,
            resource_type=WORLD_ROTATION_RESOURCE,
            details={
                "operation": operation,
                "world": outcome.world,
                "previous_rotation": outcome.previous,
                "rotation": outcome.rotation,
                "source": source,
                "run": run,
                "operator": context.get("user_id") or ("operator" if run is None else None),
                "timestamp": datetime.now(UTC).isoformat(),
            },
        )
    )


def _add_answer_settlement_audit(
    session: AsyncSession,
    outcome: TurnOutcome,
    *,
    previous: Answer | None,
    settled: answer.SettledAnswer | None,
    reason: str,
) -> None:
    """Stage the append-only answer before/after audit in the close transaction."""
    session.add(
        ActivityLog(
            id=uuid4(),
            action=ActivityAction.UPDATE,
            resource_type=ANSWER_SETTLEMENT_RESOURCE_TYPE,
            details={
                "operation": OPERATION_ANSWER_SETTLEMENT,
                "world": outcome.world,
                "rotation": outcome.rotation,
                "run": outcome.run,
                "carried": False if settled is None else settled.carried,
                "reason": reason,
                "before": None if previous is None else previous.model_dump(mode="json"),
                "after": None if settled is None else settled.answer.model_dump(mode="json"),
                "timestamp": datetime.now(UTC).isoformat(),
            },
        )
    )


def log_turned(outcome: TurnOutcome, *, source: str, run: str | None = None) -> None:
    """``world_turned``, after the turn's transaction has committed, then the lost and the answer if it stored them.

    ``world_lost_minted`` (RFC 0019 A2; ints and text, never her name) comes
    before the answer's early return. The answer is logged here, not where it is written, so the event never
    claims an answer the close's commit did not make durable (RFC 0013 A4).
    Enums, ints and a bool only.
    """
    LOGGER.info(
        "world_turned",
        extra={
            **get_logging_context(),
            "world": outcome.world,
            "source": source,
            "run": run,
            "previous_rotation": outcome.previous,
            "rotation": outcome.rotation,
        },
    )
    if outcome.lost is not None:
        LOGGER.info(
            "world_lost_minted",
            extra={
                **get_logging_context(),
                "world": outcome.world,
                "run": outcome.run,
                "rotation": outcome.rotation,
                "floor": outcome.lost.floor,
                "facts": outcome.lost.facts,
            },
        )
    stored = outcome.answer
    if stored is None:
        return
    LOGGER.info(
        "world_answer_stored",
        extra={
            **get_logging_context(),
            "verb": stored.verb.value,
            "attribute": stored.attribute,
            "strength": stored.strength,
            "damage_type": None if stored.damage_type is None else stored.damage_type.value,
            "carried": outcome.answer_carried,
            "rotation": outcome.rotation,
            "world": outcome.world,
            "run": outcome.run,
        },
    )


def log_reset(world: str, previous: int) -> None:
    """``world_reset``, after the reset has committed."""
    LOGGER.info(
        "world_reset",
        extra={
            **get_logging_context(),
            "world": world,
            "source": SOURCE_COMMAND,
            "previous_rotation": previous,
            "rotation": 0,
        },
    )


def turned_lines(outcome: TurnOutcome) -> tuple[str, str]:
    """The command's two lines after a turn: what moved, and how to build the new rotation's floor 0."""
    return (
        f"world {outcome.world}: rotation {outcome.previous} -> {outcome.rotation}",
        f"to build floor 0 of rotation {outcome.rotation} if it is missing, run: "
        f"python -m isekai_oracle.demo.seed_floor --world {outcome.world}",
    )


def reset_line(world: str, previous: int) -> str:
    """The command's one line after a reset, printed even when the world was already at 0."""
    return f"world {world}: rotation {previous} -> 0 (floor rows kept)"


def _parse_args(argv: list[str] | None = None) -> argparse.Namespace:
    parser = argparse.ArgumentParser(prog="python -m isekai_oracle.floors.turn", description=DESCRIPTION)
    parser.add_argument("world", help=WORLD_HELP)
    parser.add_argument("--reset", action="store_true", help=RESET_HELP)
    return parser.parse_args(argv)


async def _run(args: argparse.Namespace) -> list[str]:
    world: str = args.world
    try:
        async with db_session.async_session_maker() as session:
            if args.reset:
                previous = await reset_world(session, world, source=SOURCE_COMMAND)
                await session.commit()
                log_reset(world, previous)
                return [reset_line(world, previous)]
            outcome = await turn_world(session, world, source=SOURCE_COMMAND)
            await session.commit()
            log_turned(outcome, source=SOURCE_COMMAND)
            return list(turned_lines(outcome))
    finally:
        await db_session.engine.dispose()


def main(argv: list[str] | None = None) -> int:
    # Logging first, as ``services/retention_cli.py`` does: a plain ``python -m`` run has
    # no root handler and would drop ``world_turned``. A no-op when something owns logging.
    configure_logging(settings.log_level)
    for line in asyncio.run(_run(_parse_args(argv))):
        print(line)
    return 0


if __name__ == "__main__":  # pragma: no cover
    raise SystemExit(main())
