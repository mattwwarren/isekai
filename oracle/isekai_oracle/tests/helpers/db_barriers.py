"""Deterministic barriers between two live database sessions in tests.

A test that means to prove two transactions genuinely contend cannot rely on
``asyncio.gather`` to interleave them: whether the two statements overlap is up
to the event loop, so such a test passes just as happily when they never
overlap at all. ``StatementGate`` turns "the other session's statement is in
flight" into an ``asyncio.Event`` the session under test can await.

The gate keys on **connection identity**, never on SQL text alone. Two sessions
running the same code path issue byte-identical compiled SQL -- bind-parameter
placeholders, no literal values -- so a text-only gate cannot tell "my own
statement" from "the other session's" and sets itself. ``statement_contains``
narrows *which* of the watched connection's statements counts; it never
substitutes for the connection check.
"""

from __future__ import annotations

import asyncio
from collections.abc import Callable

from sqlalchemy import event
from sqlalchemy.engine import Connection
from sqlalchemy.ext.asyncio import AsyncConnection, AsyncEngine


class StatementGate:
    """Signals when a specific connection is about to execute a statement.

    Deliberately generic: the caller supplies the engine, the connection to
    watch, and optionally a substring the statement must contain, so any suite
    proving two sessions contend at some SQL boundary can use it without
    inventing its own listener.
    """

    def __init__(self, engine: AsyncEngine) -> None:
        self._engine = engine
        self._listeners: list[Callable[..., None]] = []

    def event_for(self, connection: AsyncConnection, statement_contains: str | None = None) -> asyncio.Event:
        """An event set the first time ``connection`` is about to run a matching statement."""
        target = connection.sync_connection
        gate = asyncio.Event()

        def _on_execute(
            conn: Connection,
            _cursor: object,
            statement: str,
            _parameters: object,
            _context: object,
            _executemany: bool,
        ) -> None:
            if conn is not target:
                return
            if statement_contains is not None and statement_contains not in statement:
                return
            gate.set()

        event.listen(self._engine.sync_engine, "before_cursor_execute", _on_execute)
        self._listeners.append(_on_execute)
        return gate

    def remove_all(self) -> None:
        """Detach every listener registered through :meth:`event_for`.

        The ``engine`` fixture is session-scoped, so a listener left attached
        leaks into every later test sharing that engine.
        """
        for listener in self._listeners:
            event.remove(self._engine.sync_engine, "before_cursor_execute", listener)
        self._listeners.clear()
