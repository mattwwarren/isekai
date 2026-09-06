"""The barrier helper's own kill-check: does it discriminate by connection?

``StatementGate`` exists so a concurrency test can wait on *the other session's*
statement. Every test that relies on it inherits this property, so it is proven
here once, against a statement both sessions issue identically -- the exact
condition under which a text-matching gate would set itself and silently turn
its consumers into vacuous passes.
"""

from __future__ import annotations

import pytest
from sqlalchemy import text
from sqlalchemy.ext.asyncio import AsyncEngine, AsyncSession, async_sessionmaker

from isekai_oracle.tests.helpers import StatementGate


class TestStatementGateDiscriminatesByConnection:
    @pytest.mark.asyncio
    async def test_only_the_watched_connections_statement_sets_the_event(
        self,
        engine: AsyncEngine,
        session_maker: async_sessionmaker[AsyncSession],
    ) -> None:
        gate = StatementGate(engine)

        async with session_maker() as watched_session, session_maker() as other_session:
            # Registered after the connection is live, so the transaction's own
            # setup cannot pre-fire the gate.
            watched_connection = await watched_session.connection()
            fired = gate.event_for(watched_connection)
            try:
                await other_session.execute(text("SELECT 1"))
                assert not fired.is_set()

                await watched_session.execute(text("SELECT 1"))
                assert fired.is_set()
            finally:
                gate.remove_all()

    @pytest.mark.asyncio
    async def test_statement_contains_narrows_within_the_watched_connection(
        self,
        engine: AsyncEngine,
        session_maker: async_sessionmaker[AsyncSession],
    ) -> None:
        gate = StatementGate(engine)

        async with session_maker() as watched_session:
            watched_connection = await watched_session.connection()
            fired = gate.event_for(watched_connection, statement_contains="pg_backend_pid")
            try:
                await watched_session.execute(text("SELECT 1"))
                assert not fired.is_set()

                await watched_session.execute(text("SELECT pg_backend_pid()"))
                assert fired.is_set()
            finally:
                gate.remove_all()

    @pytest.mark.asyncio
    async def test_remove_all_detaches_the_listener(
        self,
        engine: AsyncEngine,
        session_maker: async_sessionmaker[AsyncSession],
    ) -> None:
        """A leaked listener would fire in every later test sharing the session-scoped engine."""
        gate = StatementGate(engine)

        async with session_maker() as watched_session:
            watched_connection = await watched_session.connection()
            fired = gate.event_for(watched_connection)
            gate.remove_all()

            await watched_session.execute(text("SELECT 1"))

        assert not fired.is_set()
