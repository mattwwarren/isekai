"""The wheel: a world's rotation, the turn that raises it, and who may wait on it.

RFC 0010 D-WHEEL (proposed; ARCHITECTURE.md entry pending #538). A run that
closes with reason ``death`` turns its world's wheel: ``turn_world`` raises the
rotation in ``world_record`` by one inside ``run_service.close_run``'s own
transaction (it never commits), and floor generation keys the next rotation's
floors on the new ordinal and a seed turned by keyed RNG
(``floors.service.seed_for_rotation``). No stored floor is edited by a turn.

A world with no ``world_record`` row reads as rotation 0. The row is created
lazily by the first turn or reset, never by a read or a generation.

**The turning flag.** ``turn_world`` sets ``turning`` in the same UPDATE that
raises the rotation and clears it after the A4 hook (``enqueue_turn_work``)
returns, all in one transaction, so A1's own writers never let a reader see it
set. The hook cannot commit, roll back or begin because it receives a restricted
statement-only view of the session. A flag found set in the database came from a write
outside that transaction (A4, an operator); recovery is ``--reset`` or the next
turn, never a resend.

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
  ``floor_read_turn_timeout``. Dormant in A1 (no A1 writer leaves the flag
  visible); live once A4 does.

**The previous run's record.** ``previous_run(session, world, rotation)`` reads
back the run that turned the wheel to ``rotation`` (RFC 0010 D-MEMORY
(proposed; ARCHITECTURE.md entry pending #538)). It finds the newest
``world_rotation`` audit row this module stages for a turn to ``rotation`` --
``run`` and ``rotation`` sit in its ``details`` -- and loads that run's record.
It never infers the run from ``Run.reason``: a command turn names no run and
reads as none, and a rotation's run is the one that turned the wheel to it,
not the newest to die. The audit row is therefore load-bearing: any archive or
retention job must keep ``world_rotation`` rows (``core/background_tasks.py``
archives nothing today). ``activity_log`` has no ``world`` column, so the world
is matched as ``jsonb_extract_path_text(details, 'world')``; only
``ix_activity_log_created_at`` supports the scan.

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
import logging
from collections.abc import Awaitable, Callable
from dataclasses import dataclass
from datetime import UTC, datetime
from typing import NoReturn
from uuid import uuid4

import sqlalchemy as sa
from pydantic import ValidationError
from sqlalchemy import select, update
from sqlalchemy.dialects.postgresql import insert as pg_insert
from sqlalchemy.ext.asyncio import AsyncSession
from sqlalchemy.sql import Executable
from sqlmodel import col

from isekai_oracle.core.config import settings
from isekai_oracle.core.logging import configure_logging, get_logging_context
from isekai_oracle.db import session as db_session
from isekai_oracle.domain import run_record
from isekai_oracle.models.activity_log import ActivityAction, ActivityLog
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
WORLD_ROTATION_RESOURCE = "world_rotation"
OPERATION_TURN = "turn"
"""The audit row's ``operation`` for a turn: written by ``turn_world``, read by ``previous_run``."""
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
    """One turn: the world, the rotation it left and the rotation it raised the wheel to."""

    world: str
    previous: int
    rotation: int


@dataclass(frozen=True, slots=True)
class RotationPeek:
    """A world's stored rotation and turning flag, as one read saw them."""

    rotation: int
    turning: bool


class TurnWorkSession:
    """Statement-only view of the turn transaction offered to the A4 hook."""

    __slots__ = ("__execute",)

    def __init__(self, execute: Callable[[Executable], Awaitable[object]]) -> None:
        self.__execute = execute

    async def execute(self, statement: Executable) -> object:
        """Execute a statement without exposing transaction lifecycle methods."""
        return await self.__execute(statement)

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

    RFC 0010 D-MEMORY (proposed; ARCHITECTURE.md entry pending #538). Read from
    the newest ``world_rotation`` audit row whose ``operation`` is a turn to
    ``rotation`` (A1's row, staged in the close's own transaction, so it is
    visible once the close commits) -- never inferred from the newest run with
    reason ``death``. Relies on that row being retained: an archive or
    retention job that removed ``world_rotation`` rows would make this return
    ``None``. ``activity_log`` has no ``world`` column, so ``details``' keys
    are compared as text.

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
        select(sa.func.jsonb_extract_path_text(details, "run", type_=sa.String))
        .where(
            col(ActivityLog.resource_type) == WORLD_ROTATION_RESOURCE,
            sa.func.jsonb_extract_path_text(details, "operation", type_=sa.String) == OPERATION_TURN,
            sa.func.jsonb_extract_path_text(details, "world", type_=sa.String) == world,
            sa.func.jsonb_extract_path_text(details, "rotation", type_=sa.String) == str(rotation),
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


async def enqueue_turn_work(_session: TurnWorkSession, _outcome: TurnOutcome) -> None:
    """Where A4 (#532) plugs the turn's own work in. A no-op in A1.

    Called by ``turn_world`` inside the close's single transaction, holding
    ``run`` (rank 7) and ``world_record`` (rank 8) of ``db/LOCK_ORDER.md``. A
    hook may execute statements on the view it is handed and nothing else:
    transaction lifecycle methods are deliberately unavailable, and it takes no
    lock on a ranked table -- every other rank is lower, and taking one now
    would invert the order. A hook that
    raises rolls back the close, the transition, the rotation raise and the
    flag together, so the game's resend retries the whole close.
    """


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
    outcome = TurnOutcome(world=world, previous=rotation - 1, rotation=rotation)

    before = await _txid(session)
    await enqueue_turn_work(TurnWorkSession(session.execute), outcome)
    if await _txid(session) != before:
        raise RuntimeError(HOOK_TRANSACTION_ERROR)

    await session.execute(
        update(WorldRecord)
        .where(col(WorldRecord.world) == world)
        .values(turning=False)
        .execution_options(synchronize_session=False)
    )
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
    """Return ``world`` to rotation 0, clearing the flag and the account. Keeps every floor row. Does not commit.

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
        .values(rotation=0, turning=False, account=None)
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


def log_turned(outcome: TurnOutcome, *, source: str, run: str | None = None) -> None:
    """``world_turned``, after the turn's transaction has committed."""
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
