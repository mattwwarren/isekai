"""Listeners that count or record the SQL statements a test issued on its engine."""

from collections.abc import Generator, Iterator
from contextlib import contextmanager
from dataclasses import dataclass, field

import pytest
from sqlalchemy import event
from sqlalchemy.engine import Connection
from sqlalchemy.ext.asyncio import AsyncEngine

FOR_UPDATE_MARKER = "FOR UPDATE"


@dataclass(slots=True)
class ForUpdateCounter:
    """How many ``SELECT ... FOR UPDATE`` statements ran while the fixture was live."""

    count: int = 0


def _for_update_counter(engine: AsyncEngine, table: str | None) -> Generator[ForUpdateCounter]:
    """Shared listener body: count ``FOR UPDATE`` statements, optionally scoped to one table.

    ``table=None`` counts every ``FOR UPDATE`` on the engine, regardless of
    which table it locked; naming a table narrows the count to statements
    that also mention it, for a suite that needs to tell two locked tables
    apart in the same batch.
    """
    counter = ForUpdateCounter()

    def _on_execute(
        _conn: Connection,
        _cursor: object,
        statement: str,
        _parameters: object,
        _context: object,
        _executemany: bool,
    ) -> None:
        upper = statement.upper()
        if FOR_UPDATE_MARKER in upper and (table is None or table.upper() in upper):
            counter.count += 1

    event.listen(engine.sync_engine, "before_cursor_execute", _on_execute)
    yield counter
    event.remove(engine.sync_engine, "before_cursor_execute", _on_execute)


@dataclass(slots=True)
class _StatementLog:
    """Every statement issued on the test engine while the capture was live, with its parameters.

    ``parameters[i]`` is what the driver received alongside ``statements[i]``.
    """

    statements: list[str] = field(default_factory=list)
    parameters: list[object] = field(default_factory=list)

    def matching(self, marker: str) -> list[str]:
        return [statement for statement in self.statements if marker in statement]


@contextmanager
def _capture_statements(engine: AsyncEngine) -> Iterator[_StatementLog]:
    """Record statement text, where ``count_for_update_statements`` records only lock counts.

    An N+1 in the ledger claim is an ordinary ``INSERT``, so counting
    ``FOR UPDATE`` alone cannot see it.
    """
    log = _StatementLog()

    def _on_execute(
        _conn: Connection,
        _cursor: object,
        statement: str,
        parameters: object,
        _context: object,
        _executemany: bool,
    ) -> None:
        log.statements.append(statement)
        log.parameters.append(parameters)

    event.listen(engine.sync_engine, "before_cursor_execute", _on_execute)
    try:
        yield log
    finally:
        event.remove(engine.sync_engine, "before_cursor_execute", _on_execute)


@pytest.fixture
def count_for_update_statements(engine: AsyncEngine) -> Generator[ForUpdateCounter]:
    """Count row-lock statements issued on the test engine.

    Deliberately generic (not scoped to one table) so any suite proving a
    ``FOR UPDATE`` discipline -- one lock per distinct key per batch, no N+1 --
    can assert on the count without inventing its own listener.
    """
    yield from _for_update_counter(engine, table=None)


@pytest.fixture
def count_actor_event_window_locks(engine: AsyncEngine) -> Generator[ForUpdateCounter]:
    """Table-scoped, unlike ``count_for_update_statements``.

    The shared counter counts every ``FOR UPDATE`` on the engine, which in a
    batch that also writes ``motif_tracker_state`` cannot tell the two tables
    apart. "One write per actor per batch" is a claim about this table alone.
    """
    yield from _for_update_counter(engine, table="actor_event_window")


@pytest.fixture
def count_placed_attribute_locks(engine: AsyncEngine) -> Generator[ForUpdateCounter]:
    """Table-scoped, for ``count_actor_event_window_locks``'s reason (RFC 0017 A3).

    A placement also claims the unranked ledger and re-reads the open body
    under ``FOR SHARE``, and a death also locks ``vital_credit`` and
    ``skills``. "Six keys per placement" and "one bulk lock per death" are
    claims about ``placed_attribute`` alone.
    """
    yield from _for_update_counter(engine, table="placed_attribute")


def _update_statement_counter(engine: AsyncEngine, table: str) -> Generator[ForUpdateCounter]:
    """Same listener shape as ``_for_update_counter``, but for plain ``UPDATE`` statements.

    Scoped to one table for the same reason ``count_actor_event_window_locks``
    is: a batch that touches more than one table needs to tell them apart.
    """
    counter = ForUpdateCounter()

    def _on_execute(
        _conn: Connection,
        _cursor: object,
        statement: str,
        _parameters: object,
        _context: object,
        _executemany: bool,
    ) -> None:
        upper = statement.upper()
        if upper.startswith("UPDATE") and table.upper() in upper:
            counter.count += 1

    event.listen(engine.sync_engine, "before_cursor_execute", _on_execute)
    yield counter
    event.remove(engine.sync_engine, "before_cursor_execute", _on_execute)


@pytest.fixture
def count_floor_record_updates(engine: AsyncEngine) -> Generator[ForUpdateCounter]:
    """Count ``UPDATE floor_record`` statements issued on the test engine.

    Independent of any log assertion: proves the fill-on-read write itself
    happens once across repeated reads, not just that the log line does.
    """
    yield from _update_statement_counter(engine, table="floor_record")
