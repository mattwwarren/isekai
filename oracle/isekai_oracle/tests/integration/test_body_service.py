"""The body against real Postgres (RFC 0011 A1, #545).

A body is a player's run of lives between two keep-nothing deaths: ordinal 0
lazily on first read, ended (and ordinal + 1 opened) by a death that keeps
nothing, and marked once it bests floor five's bravest. What is pinned here is
everything the pure half cannot decide: the lazy row, the end's compare-and-set
and its bounded retry under a real race, the rank-9 lock's tenure around
``enqueue_taught``'s commit (operator option (c)), the bested mark surviving a
wheel turn, and the run and turn paths never touching the table.

Two tests wait on a real lock. ``StatementGate`` fires on
``before_cursor_execute``, so it shows only that the other session is about to
send its statement, never that the statement is blocked; the blocking itself
is observed by polling ``pg_stat_activity`` for ``wait_event_type = 'Lock'`` on
that session's backend. Every wait is bounded by ``asyncio.wait_for``.
"""

from __future__ import annotations

import asyncio
import contextlib
import logging
import re
from collections.abc import Callable
from datetime import datetime
from types import ModuleType

import pytest
from sqlalchemy import select, text
from sqlalchemy.dialects.postgresql import insert as pg_insert
from sqlalchemy.ext.asyncio import AsyncEngine, AsyncSession, async_sessionmaker

from isekai_oracle.contract.common import Outcome, SocialBreakState, Verb
from isekai_oracle.contract.event import Event
from isekai_oracle.contract.link_death import DeathPayload
from isekai_oracle.core.config import settings
from isekai_oracle.db import session as db_session
from isekai_oracle.floors import turn
from isekai_oracle.invention import service as invention_service
from isekai_oracle.invention.service import Teaching
from isekai_oracle.models import body as body_model
from isekai_oracle.models.activity_log import ActivityLog
from isekai_oracle.models.body import Body
from isekai_oracle.models.ingested_event import IngestedEvent
from isekai_oracle.models.vital_credit import VitalKind
from isekai_oracle.services import (
    body_service,
    ingested_event_service,
    rite_bank_service,
    run_service,
    skill_service,
    teaching_service,
)
from isekai_oracle.services.body_service import BodyEnded, BodyState
from isekai_oracle.tests.helpers.db_barriers import StatementGate
from isekai_oracle.tests.helpers.events import make_ctx, make_event
from isekai_oracle.tests.helpers.logs import (
    capture_logs,
    logged_extra_fields,
    logged_named,
    logged_number,
    logged_text,
)
from isekai_oracle.tests.integration.support.bodies import (
    BESTED,
    ENDED,
    ENDED_AND_BESTED,
    body_row_is_locked,
    body_rows,
    seed_body,
)
from isekai_oracle.tests.integration.support.credit import _seed_vitals, _vital, committed_claim
from isekai_oracle.tests.integration.support.floors import (
    BRAVEST_ACTOR,
    BRAVEST_EVENT_ID,
    BRAVEST_FLOOR,
    floor_with_bravest,
)
from isekai_oracle.tests.integration.support.invention import _job_count, _taught_jobs
from isekai_oracle.tests.integration.support.runs import T_MS, death, run_ended_payload, seed_run
from isekai_oracle.tests.integration.support.skills import GrantSkillFactory
from isekai_oracle.tests.integration.support.statements import _capture_statements
from isekai_oracle.tests.integration.support.wheel import turn_and_commit

pytestmark = pytest.mark.usefixtures("parked_invention_jobs")

WORLD = settings.world_id

LOCK_WAIT_TIMEOUT_SECONDS = 10.0
"""Every wait in this file is bounded by this, after ``test_credit_service``'s ``GATE_TIMEOUT_SECONDS``."""

LOCK_POLL_INTERVAL_SECONDS = 0.02

RETRY_LOG = "body_end_retry"
BODY_WORD = re.compile(r"\bbody\b")
LOCK_WAIT_EVENT = "Lock"

ActorFactory = Callable[[], str]


async def _backend_pid(session: AsyncSession) -> int:
    """The Postgres backend serving ``session``'s own connection."""
    return int((await session.execute(text("SELECT pg_backend_pid()"))).scalar_one())


async def _wait_until_blocked_on_lock(session_maker: async_sessionmaker[AsyncSession], pid: int) -> None:
    """Poll ``pg_stat_activity`` from a session of its own until ``pid`` waits on a heavyweight lock.

    No deadline of its own: every caller wraps it in ``asyncio.wait_for``.
    """
    while True:
        async with session_maker() as watcher:
            wait_event_type = (
                await watcher.execute(
                    text("SELECT wait_event_type FROM pg_stat_activity WHERE pid = :pid"), {"pid": pid}
                )
            ).scalar_one_or_none()
        if wait_event_type == LOCK_WAIT_EVENT:
            return
        await asyncio.sleep(LOCK_POLL_INTERVAL_SECONDS)


async def _settle(task: asyncio.Task[object]) -> None:
    """Cancel an unfinished task and wait for it, so a failed test leaves nothing running."""
    if task.done():
        return
    task.cancel()
    with contextlib.suppress(BaseException):
        await task


def _bravest_death(killer: str, t_ms: int = T_MS) -> DeathPayload:
    """Floor five's bravest killed by ``killer``: the chorus path's frame."""
    return death(BRAVEST_ACTOR, BRAVEST_FLOOR).model_copy(update={"killer": killer, "t_ms": t_ms})


def _talked_down(actor: str) -> Event:
    """Floor five's bravest yielding to ``actor``: the teaching path's event."""
    return make_event(
        actor=actor,
        verb=Verb.PERSUADE,
        outcome=Outcome.SUCCESS,
        target=BRAVEST_ACTOR,
        ctx=make_ctx(floor=BRAVEST_FLOOR, social_break=SocialBreakState.YIELD),
    )


def _key(actor: str, ordinal: int) -> str:
    return teaching_service._bravest_bested_key(WORLD, actor, BRAVEST_EVENT_ID, ordinal)


async def _jobs(session_maker: async_sessionmaker[AsyncSession], actor: str) -> int:
    async with session_maker() as observer:
        return await _job_count(observer, actor)


async def _bested(session_maker: async_sessionmaker[AsyncSession], actor: str) -> list[datetime | None]:
    """Every body's ``bested_bravest_at``, in ordinal order, as committed."""
    return [row.bested_bravest_at for row in await body_rows(session_maker, actor)]


def _snapshot(rows: list[Body]) -> list[tuple[int, int, datetime, datetime | None, datetime | None]]:
    return [(row.ordinal, row.slots, row.started_at, row.ended_at, row.bested_bravest_at) for row in rows]


async def _end_and_commit(session_maker: async_sessionmaker[AsyncSession], actor: str) -> BodyEnded:
    async with session_maker() as ender:
        ended = await body_service.end_current_body(ender, actor)
        await ender.commit()
    return ended


class TestLazyRead:
    async def test_a_player_with_no_row_reads_body_zero_and_gains_exactly_one_row(
        self, session: AsyncSession, session_maker: async_sessionmaker[AsyncSession], actor_factory: ActorFactory
    ) -> None:
        actor = actor_factory()

        state = await body_service.current_body(session, actor)

        assert state == BodyState(ordinal=0, slots=1, bested_bravest=False)
        [row] = await body_rows(session_maker, actor)
        assert (row.ordinal, row.slots, row.ended_at, row.bested_bravest_at) == (0, 1, None, None)

    async def test_a_second_read_creates_nothing(
        self, session: AsyncSession, session_maker: async_sessionmaker[AsyncSession], actor_factory: ActorFactory
    ) -> None:
        actor = actor_factory()
        await body_service.current_body(session, actor)
        before = _snapshot(await body_rows(session_maker, actor))

        assert await body_service.current_body(session, actor) == BodyState(0, 1, False)

        assert _snapshot(await body_rows(session_maker, actor)) == before

    async def test_a_non_player_reads_the_default_and_creates_no_row(
        self, session: AsyncSession, session_maker: async_sessionmaker[AsyncSession]
    ) -> None:
        for actor in ("npc:persona:x:0", "enemy:husk", BRAVEST_ACTOR):
            assert await body_service.current_body(session, actor) == BodyState(0, 1, False)
            assert await body_rows(session_maker, actor) == []

    async def test_a_racing_first_read_waits_on_the_winners_insert_and_then_finds_its_row(
        self, engine: AsyncEngine, session_maker: async_sessionmaker[AsyncSession], actor_factory: ActorFactory
    ) -> None:
        """Gated: A holds the lazy insert uncommitted; B's own insert waits on it, then does nothing.

        What is observed: B's backend reports a heavyweight-lock wait while A's
        insert is uncommitted and B has not finished. A is the only other
        writer of this actor's rows, which is what makes A the blocker; no
        ``pg_locks`` read is made.
        """
        actor = actor_factory()
        gate = StatementGate(engine)
        async with session_maker() as session_a, session_maker() as session_b:
            await session_a.execute(pg_insert(Body).values(actor=actor, ordinal=0).on_conflict_do_nothing())
            pid_b = await _backend_pid(session_b)
            fired = gate.event_for(await session_b.connection(), statement_contains="INSERT INTO body")
            task_b = asyncio.create_task(body_service.current_body(session_b, actor))
            try:
                await asyncio.wait_for(fired.wait(), timeout=LOCK_WAIT_TIMEOUT_SECONDS)
                await asyncio.wait_for(
                    _wait_until_blocked_on_lock(session_maker, pid_b), timeout=LOCK_WAIT_TIMEOUT_SECONDS
                )
                assert not task_b.done()

                await session_a.commit()
                state = await asyncio.wait_for(task_b, timeout=LOCK_WAIT_TIMEOUT_SECONDS)
            finally:
                gate.remove_all()
                await _settle(task_b)

        assert state == BodyState(0, 1, False)
        assert [row.ordinal for row in await body_rows(session_maker, actor)] == [0]

    async def test_two_first_reads_at_once_leave_one_row(
        self, session_maker: async_sessionmaker[AsyncSession], actor_factory: ActorFactory
    ) -> None:
        """A smoke check only: whether the two overlap is the event loop's call, so this proves no contention."""
        actor = actor_factory()
        async with session_maker() as first, session_maker() as second:
            states = await asyncio.wait_for(
                asyncio.gather(body_service.current_body(first, actor), body_service.current_body(second, actor)),
                timeout=LOCK_WAIT_TIMEOUT_SECONDS,
            )

        assert list(states) == [BodyState(0, 1, False), BodyState(0, 1, False)]
        assert [row.ordinal for row in await body_rows(session_maker, actor)] == [0]


class TestEndCurrentBody:
    async def test_ending_an_actor_never_read_closes_body_zero_and_opens_body_one(
        self, session: AsyncSession, session_maker: async_sessionmaker[AsyncSession], actor_factory: ActorFactory
    ) -> None:
        actor = actor_factory()

        ended = await body_service.end_current_body(session, actor)
        await session.commit()

        assert ended == BodyEnded(ended_ordinal=0, slots_lost=1, next_ordinal=1)
        zero, one = await body_rows(session_maker, actor)
        assert zero.ended_at is not None
        assert one.ended_at is None
        assert one.slots == 1
        assert one.bested_bravest_at is None
        assert zero.ended_at == one.started_at

    async def test_a_racing_end_waits_retries_once_and_ends_the_body_the_winner_opened(
        self,
        engine: AsyncEngine,
        session: AsyncSession,
        session_maker: async_sessionmaker[AsyncSession],
        actor_factory: ActorFactory,
    ) -> None:
        """Gated: the real zero-row race the bounded retry exists for.

        Seeded ``(0 ended, 1 open)`` so B's opening ``INSERT (actor, 0)``
        conflicts with a committed, ended row and does not wait on A; an open
        ordinal 0 would leave B waiting there for ever, and ``fired`` timing out
        is the tripwire for that. B's compare-and-set then waits on A's row
        lock; once A commits it re-checks ``ended_at IS NULL`` against A's new
        row version, skips it and returns nothing, so B logs exactly one retry
        and its second statement closes the body A opened.

        What is observed: B's backend waits on a heavyweight lock while A is
        uncommitted and B has not finished; A is the only other writer of this
        actor's rows. No ``pg_locks`` read is made.
        """
        actor = actor_factory()
        await seed_body(session, actor, ordinal=0, stamps=ENDED)
        await seed_body(session, actor, ordinal=1)
        gate = StatementGate(engine)

        with capture_logs(body_service.LOGGER, level=logging.INFO) as records:
            async with session_maker() as session_a, session_maker() as session_b:
                pid_b = await _backend_pid(session_b)
                fired = gate.event_for(await session_b.connection(), statement_contains="UPDATE body SET ended_at")
                ended_a = await body_service.end_current_body(session_a, actor)
                task_b = asyncio.create_task(body_service.end_current_body(session_b, actor))
                try:
                    await asyncio.wait_for(fired.wait(), timeout=LOCK_WAIT_TIMEOUT_SECONDS)
                    await asyncio.wait_for(
                        _wait_until_blocked_on_lock(session_maker, pid_b), timeout=LOCK_WAIT_TIMEOUT_SECONDS
                    )
                    assert not task_b.done()

                    await session_a.commit()
                    ended_b = await asyncio.wait_for(task_b, timeout=LOCK_WAIT_TIMEOUT_SECONDS)
                    await session_b.commit()
                finally:
                    gate.remove_all()
                    await _settle(task_b)

        assert ended_a == BodyEnded(ended_ordinal=1, slots_lost=1, next_ordinal=2)
        assert ended_b == BodyEnded(ended_ordinal=2, slots_lost=1, next_ordinal=3)
        [retry] = logged_named(records, RETRY_LOG)
        assert logged_number(retry, "attempt") == 1
        assert logged_number(retry, "max_attempts") == body_service.END_BODY_MAX_ATTEMPTS
        rows = await body_rows(session_maker, actor)
        assert [(row.ordinal, row.ended_at is None) for row in rows] == [(0, False), (1, False), (2, False), (3, True)]

    async def test_four_ends_at_once_end_four_bodies(
        self, session_maker: async_sessionmaker[AsyncSession], actor_factory: ActorFactory
    ) -> None:
        """A stress case, not a proof of overlap: whatever the interleaving, four ends end four bodies."""
        actor = actor_factory()

        ended = await asyncio.wait_for(
            asyncio.gather(*(_end_and_commit(session_maker, actor) for _ in range(4))),
            timeout=LOCK_WAIT_TIMEOUT_SECONDS,
        )

        assert sorted(item.ended_ordinal for item in ended) == [0, 1, 2, 3]
        rows = await body_rows(session_maker, actor)
        assert [row.ordinal for row in rows] == [0, 1, 2, 3, 4]
        assert [row.ordinal for row in rows if row.ended_at is None] == [4]

    async def test_a_close_that_finds_nothing_is_retried_and_logged(
        self,
        session: AsyncSession,
        session_maker: async_sessionmaker[AsyncSession],
        actor_factory: ActorFactory,
        monkeypatch: pytest.MonkeyPatch,
    ) -> None:
        """The bound alone (R11); the real race is the gated test above."""
        actor = actor_factory()
        real_close = body_service._close_open_body
        misses = 0

        async def miss_twice(own: AsyncSession, owner: str) -> tuple[int, int, bool] | None:
            nonlocal misses
            if misses < 2:
                misses += 1
                return None
            return await real_close(own, owner)

        monkeypatch.setattr(body_service, "_close_open_body", miss_twice)

        with capture_logs(body_service.LOGGER, level=logging.INFO) as records:
            ended = await body_service.end_current_body(session, actor)
            await session.commit()

        assert ended == BodyEnded(ended_ordinal=0, slots_lost=1, next_ordinal=1)
        retries = logged_named(records, RETRY_LOG)
        assert [logged_number(record, "attempt") for record in retries] == [1, 2]
        for record in retries:
            assert logged_extra_fields(record) == {"actor_ref", "attempt", "max_attempts"}
            assert logged_text(record, "actor_ref") == body_service.actor_ref(actor)
            assert logged_number(record, "max_attempts") == body_service.END_BODY_MAX_ATTEMPTS
            assert all("player:" not in str(value) for value in record.__dict__.values())

    async def test_an_exhausted_retry_raises_without_the_raw_actor_and_changes_nothing(
        self,
        session: AsyncSession,
        session_maker: async_sessionmaker[AsyncSession],
        actor_factory: ActorFactory,
        monkeypatch: pytest.MonkeyPatch,
    ) -> None:
        actor = actor_factory()
        await seed_body(session, actor)
        before = _snapshot(await body_rows(session_maker, actor))

        async def never(_own: AsyncSession, _owner: str) -> tuple[int, int] | None:
            return None

        monkeypatch.setattr(body_service, "END_BODY_MAX_ATTEMPTS", 3)
        monkeypatch.setattr(body_service, "_close_open_body", never)

        with capture_logs(body_service.LOGGER, level=logging.INFO) as records, pytest.raises(RuntimeError) as raised:
            await body_service.end_current_body(session, actor)
        await session.rollback()

        assert body_service.actor_ref(actor) in str(raised.value)
        assert actor not in str(raised.value)
        assert [logged_number(record, "attempt") for record in logged_named(records, RETRY_LOG)] == [1, 2]
        assert _snapshot(await body_rows(session_maker, actor)) == before

    async def test_an_exhausted_retry_inside_a_death_rolls_the_whole_settlement_back(
        self,
        session: AsyncSession,
        session_maker: async_sessionmaker[AsyncSession],
        actor_factory: ActorFactory,
        grant_skill: GrantSkillFactory,
        monkeypatch: pytest.MonkeyPatch,
    ) -> None:
        """The accepted fail-closed outcome (Design 4): nothing half-applied, so the resend retries everything."""
        actor = actor_factory()
        held = await grant_skill(actor, proficiency=40.0)
        held_id = held.id
        await _seed_vitals(session, actor, proficiency=40.0)
        replay_key = f"replay:{actor}:exhausted"

        async def never(_own: AsyncSession, _owner: str) -> tuple[int, int] | None:
            return None

        monkeypatch.setattr(body_service, "END_BODY_MAX_ATTEMPTS", 3)
        monkeypatch.setattr(body_service, "_close_open_body", never)

        with pytest.raises(RuntimeError):
            await skill_service.apply_player_death(session, death(actor), replay_key=replay_key)
        await session.rollback()

        assert await committed_claim(session_maker, replay_key) is False
        async with session_maker() as observer:
            assert [skill.id for skill in await skill_service.skills_for(observer, actor)] == [held_id]
            for kind in VitalKind:
                row = await _vital(observer, actor, kind)
                assert row is not None
                assert row.proficiency == pytest.approx(40.0)
        assert await body_rows(session_maker, actor) == []

    async def test_a_death_locks_vitals_then_skills_before_it_touches_the_body(
        self, engine: AsyncEngine, session: AsyncSession, actor_factory: ActorFactory, grant_skill: GrantSkillFactory
    ) -> None:
        """``db/LOCK_ORDER.md``: ``vital_credit`` (2), ``placed_attribute`` (2a), ``skills`` (6), then ``body`` (9)."""
        actor = actor_factory()
        await grant_skill(actor, proficiency=40.0)
        await _seed_vitals(session, actor, proficiency=40.0)

        with _capture_statements(engine) as log:
            await skill_service.apply_player_death(session, death(actor), replay_key=f"replay:{actor}:order")

        statements = log.statements
        vitals = next(i for i, sql in enumerate(statements) if "FOR UPDATE" in sql and "vital_credit" in sql)
        placed = next(i for i, sql in enumerate(statements) if "FOR UPDATE OF placed_attribute" in sql)
        skills = next(i for i, sql in enumerate(statements) if "FOR UPDATE" in sql and "FROM skills" in sql)
        # The placed decay joins ``body`` read-only and locks ``placed_attribute``, so it is not a rank-9 touch.
        first_body = next(
            i for i, sql in enumerate(statements) if BODY_WORD.search(sql) and "placed_attribute" not in sql
        )
        assert vitals < skills < first_body
        assert vitals < placed < skills


class TestTheRunAndTheWheelNeverTouchTheBody:
    """R10: ``bind_run``, ``close_run``, ``turn_world`` and the folds take no ``body`` lock and issue no statement."""

    async def test_no_run_or_turn_statement_names_the_body(
        self,
        engine: AsyncEngine,
        session: AsyncSession,
        session_maker: async_sessionmaker[AsyncSession],
        actor_factory: ActorFactory,
    ) -> None:
        player = actor_factory()
        await body_service.current_body(session, player)

        with _capture_statements(engine) as host, _capture_statements(db_session.engine) as folds:
            await run_service.bind_run(session, WORLD, "run:body-death", [player])
            await run_service.close_run(session, WORLD, run_ended_payload("run:body-death", actors=[player]))
            await run_service.bind_run(session, WORLD, "run:body-returned", [player])
            await run_service.close_run(
                session, WORLD, run_ended_payload("run:body-returned", reason="returned", actors=[player])
            )
            async with session_maker() as turner:
                await turn.turn_world(turner, WORLD)
                await turner.commit()
            await run_service.bind_run(session, WORLD, "run:body-open", [player])
            await run_service.fold_death(WORLD, death("npc:persona:x:0").model_copy(update={"killer": player}))
            await run_service.fold_events(WORLD, [make_event(actor=player, verb=Verb.STRIKE)])

        assert host.statements
        assert folds.statements
        assert [sql for sql in [*host.statements, *folds.statements] if BODY_WORD.search(sql)] == []

    @pytest.mark.parametrize("module", [run_service, turn])
    def test_neither_module_imports_the_body(self, module: ModuleType) -> None:
        names = vars(module)
        assert "body_service" not in names
        assert all(value not in (body_service, body_model, Body) for value in names.values())


class TestClaimAndMarkCommitTogether:
    """Operator option (c): a won claim, its ``bested_bravest_at`` mark and its job commit in one transaction.

    That transaction is ``enqueue_taught``'s own (``invention/service.py``'s
    ``_enqueue_and_schedule``). The rank-9 lock the mark takes lives from the
    mark to that commit and no further.
    """

    async def test_a_won_claim_mark_and_job_are_all_pending_until_enqueue_taught_commits_them(
        self,
        session: AsyncSession,
        session_maker: async_sessionmaker[AsyncSession],
        actor_factory: ActorFactory,
        monkeypatch: pytest.MonkeyPatch,
    ) -> None:
        killer = actor_factory()
        await floor_with_bravest(session, WORLD)
        real_enqueue = invention_service.enqueue_taught
        seen_on_entry: list[tuple[bool, list[datetime | None], int, bool]] = []

        async def probe_then_enqueue(own: AsyncSession, teaching: Teaching) -> object:
            seen_on_entry.append(
                (
                    await committed_claim(session_maker, _key(killer, 0)),
                    await _bested(session_maker, killer),
                    await _jobs(session_maker, killer),
                    await body_row_is_locked(session_maker, killer),
                )
            )
            return await real_enqueue(own, teaching)

        monkeypatch.setattr(invention_service, "enqueue_taught", probe_then_enqueue)

        job_id = await teaching_service.maybe_enqueue_chorus_reward(session, WORLD, _bravest_death(killer))

        assert job_id is not None
        assert seen_on_entry == [(False, [None], 0, True)]
        assert await committed_claim(session_maker, _key(killer, 0)) is True
        [bested_at] = await _bested(session_maker, killer)
        assert bested_at is not None
        assert await _jobs(session_maker, killer) == 1
        assert await body_row_is_locked(session_maker, killer) is False

    async def test_a_failure_inside_enqueue_taught_commits_neither_the_claim_nor_the_mark(
        self,
        session: AsyncSession,
        session_maker: async_sessionmaker[AsyncSession],
        actor_factory: ActorFactory,
        monkeypatch: pytest.MonkeyPatch,
    ) -> None:
        killer = actor_factory()
        await floor_with_bravest(session, WORLD)
        real_enqueue_and_schedule = invention_service._enqueue_and_schedule

        async def explode(*_args: object, **_kwargs: object) -> object:
            message = "the job could not be queued"
            raise RuntimeError(message)

        monkeypatch.setattr(invention_service, "_enqueue_and_schedule", explode)

        with pytest.raises(RuntimeError):
            await teaching_service.maybe_enqueue_chorus_reward(session, WORLD, _bravest_death(killer))

        assert await committed_claim(session_maker, _key(killer, 0)) is False
        assert await _bested(session_maker, killer) == [None]
        assert await body_row_is_locked(session_maker, killer) is True
        await session.rollback()
        assert await body_row_is_locked(session_maker, killer) is False

        monkeypatch.setattr(invention_service, "_enqueue_and_schedule", real_enqueue_and_schedule)
        assert await teaching_service.maybe_enqueue_chorus_reward(session, WORLD, _bravest_death(killer)) is not None
        assert (
            await teaching_service.maybe_enqueue_chorus_reward(session, WORLD, _bravest_death(killer, T_MS + 1))
            is None
        )
        assert await _jobs(session_maker, killer) == 1
        [bested_at] = await _bested(session_maker, killer)
        assert bested_at is not None

    async def test_a_won_claim_that_enqueues_nothing_is_committed_by_the_caller(
        self,
        session: AsyncSession,
        session_maker: async_sessionmaker[AsyncSession],
        actor_factory: ActorFactory,
        monkeypatch: pytest.MonkeyPatch,
    ) -> None:
        """Unreachable today: a bravest with a motif always enqueues or raises.

        The defensive commit guards a future change to ``enqueue_taught``.
        """
        killer = actor_factory()
        await floor_with_bravest(session, WORLD)

        async def enqueue_nothing(*_args: object, **_kwargs: object) -> None:
            return None

        monkeypatch.setattr(invention_service, "enqueue_taught", enqueue_nothing)

        assert await teaching_service.maybe_enqueue_chorus_reward(session, WORLD, _bravest_death(killer)) is None

        assert await committed_claim(session_maker, _key(killer, 0)) is True
        [bested_at] = await _bested(session_maker, killer)
        assert bested_at is not None
        assert await _jobs(session_maker, killer) == 0
        assert await body_row_is_locked(session_maker, killer) is False

    async def test_a_lost_claim_on_an_unmarked_body_heals_the_column_and_commits_it_itself(
        self,
        engine: AsyncEngine,
        session: AsyncSession,
        session_maker: async_sessionmaker[AsyncSession],
        actor_factory: ActorFactory,
    ) -> None:
        killer = actor_factory()
        await floor_with_bravest(session, WORLD)
        session.add(IngestedEvent(event_id=_key(killer, 0)))
        await session.commit()

        assert await teaching_service.maybe_enqueue_chorus_reward(session, WORLD, _bravest_death(killer)) is None

        [bested_at] = await _bested(session_maker, killer)
        assert bested_at is not None
        assert await _jobs(session_maker, killer) == 0
        assert await body_row_is_locked(session_maker, killer) is False

        with _capture_statements(engine) as log:
            assert (
                await teaching_service.maybe_enqueue_chorus_reward(session, WORLD, _bravest_death(killer, T_MS + 1))
                is None
            )
        assert log.matching("UPDATE body") == []
        assert await _bested(session_maker, killer) == [bested_at]


class TestACommitPersistsWhatTheCallerLeftPending:
    async def test_a_lazy_insert_commits_a_claim_the_caller_had_not_committed(
        self, session: AsyncSession, session_maker: async_sessionmaker[AsyncSession], actor_factory: ActorFactory
    ) -> None:
        """R9, generic: why ``current_body`` warns that it may commit, and why A2 calls it first."""
        pending = f"pending:{actor_factory()}"
        await ingested_event_service.claim_events(session, {pending})

        await body_service.current_body(session, actor_factory())

        assert await committed_claim(session_maker, pending) is True


class TestTheClaimIsOncePerBody:
    async def test_a_claim_from_before_bodies_still_counts_for_body_zero_and_body_one_pays_once(
        self, session: AsyncSession, session_maker: async_sessionmaker[AsyncSession], actor_factory: ActorFactory
    ) -> None:
        killer = actor_factory()
        await floor_with_bravest(session, WORLD)
        session.add(IngestedEvent(event_id='["bravest_bested", "' + WORLD + '", "' + killer + '", "event:5:0"]'))
        await session.commit()

        assert await teaching_service.maybe_enqueue_chorus_reward(session, WORLD, _bravest_death(killer)) is None
        assert await _jobs(session_maker, killer) == 0

        await body_service.end_current_body(session, killer)
        await session.commit()
        assert (
            await teaching_service.maybe_enqueue_chorus_reward(session, WORLD, _bravest_death(killer, T_MS + 1))
            is not None
        )
        assert (
            await teaching_service.maybe_enqueue_chorus_reward(session, WORLD, _bravest_death(killer, T_MS + 2))
            is None
        )

        assert await _jobs(session_maker, killer) == 1
        assert await committed_claim(session_maker, _key(killer, 0)) is True
        assert await committed_claim(session_maker, _key(killer, 1)) is True


class TestTheBestedMark:
    async def test_unlock_mutations_append_audit_rows_for_wins_and_legacy_heals(
        self, session: AsyncSession, session_maker: async_sessionmaker[AsyncSession], actor_factory: ActorFactory
    ) -> None:
        await floor_with_bravest(session, WORLD)
        won_actor = actor_factory()
        healed_actor = actor_factory()
        session.add(IngestedEvent(event_id=_key(healed_actor, 0)))
        await session.commit()

        assert (
            await teaching_service.maybe_enqueue_chorus_reward(session, WORLD, _bravest_death(won_actor)) is not None
        )
        assert await teaching_service.maybe_enqueue_chorus_reward(session, WORLD, _bravest_death(healed_actor)) is None

        async with session_maker() as observer:
            entries = (
                (
                    await observer.execute(
                        select(ActivityLog)
                        .where(ActivityLog.resource_type == body_service.BODY_BRAVEST_UNLOCK_RESOURCE_TYPE)
                        .order_by(ActivityLog.created_at)
                    )
                )
                .scalars()
                .all()
            )

        assert [entry.details["reason"] for entry in entries] == [
            body_service.BODY_BRAVEST_UNLOCK_REASON_WON_CLAIM,
            body_service.BODY_BRAVEST_UNLOCK_REASON_LEGACY_HEAL,
        ]
        assert [entry.details["body_ordinal"] for entry in entries] == [0, 0]
        assert all(entry.details["before"] == {"bested_bravest": False} for entry in entries)
        assert all(entry.details["after"] == {"bested_bravest": True} for entry in entries)
        assert [entry.details["claim_source"] for entry in entries] == [
            {"world": WORLD, "event_id": BRAVEST_EVENT_ID},
            {"world": WORLD, "event_id": BRAVEST_EVENT_ID},
        ]
        assert {entry.details["actor_ref"] for entry in entries} == {
            body_service.actor_ref(won_actor),
            body_service.actor_ref(healed_actor),
        }
        assert all(isinstance(entry.details["timestamp"], str) for entry in entries)

    async def test_a_won_claim_marks_the_open_body_and_no_other(
        self, session: AsyncSession, session_maker: async_sessionmaker[AsyncSession], actor_factory: ActorFactory
    ) -> None:
        killer = actor_factory()
        await floor_with_bravest(session, WORLD)
        await seed_body(session, killer, ordinal=0, stamps=ENDED)
        await seed_body(session, killer, ordinal=1)

        assert await teaching_service.maybe_enqueue_chorus_reward(session, WORLD, _bravest_death(killer)) is not None

        zero, one = await _bested(session_maker, killer)
        assert zero is None
        assert one is not None
        assert await committed_claim(session_maker, _key(killer, 1)) is True

    async def test_besting_it_again_never_rewrites_the_mark(
        self, session: AsyncSession, session_maker: async_sessionmaker[AsyncSession], actor_factory: ActorFactory
    ) -> None:
        """Talked down, then killed: the second claim loses, and the timestamp is the first one's."""
        actor = actor_factory()
        await floor_with_bravest(session, WORLD)

        assert await teaching_service.maybe_enqueue_teaching(session, _talked_down(actor)) is not None
        [first] = await _bested(session_maker, actor)
        assert first is not None

        assert await teaching_service.maybe_enqueue_chorus_reward(session, WORLD, _bravest_death(actor)) is None

        assert await _bested(session_maker, actor) == [first]
        assert await _jobs(session_maker, actor) == 1

    async def test_a_non_player_killer_marks_nothing_and_gains_no_body(
        self, session: AsyncSession, session_maker: async_sessionmaker[AsyncSession]
    ) -> None:
        killer = "npc:anonymous"
        await floor_with_bravest(session, WORLD)

        await teaching_service.maybe_enqueue_chorus_reward(session, WORLD, _bravest_death(killer))

        assert await body_rows(session_maker, killer) == []
        assert await teaching_service.peek_body_has_bested_bravest(session, killer) is False


class TestOnlyAPlayerBodyBestsTheBravest:
    """D-BRAVEST: the rite goes to the body that bested it, and only a player has one."""

    @pytest.mark.parametrize(
        "killer",
        ["hazard:lava", "enemy:grunt-1", "npc:persona:5:0", BRAVEST_ACTOR],
        ids=["hazard", "enemy", "npc", "the_bravest_itself"],
    )
    async def test_a_killer_that_is_no_player_body_bests_nothing(
        self,
        engine: AsyncEngine,
        session: AsyncSession,
        session_maker: async_sessionmaker[AsyncSession],
        killer: str,
    ) -> None:
        await floor_with_bravest(session, WORLD)

        with (
            capture_logs(teaching_service.LOGGER, level=logging.DEBUG) as records,
            _capture_statements(engine) as log,
        ):
            assert await teaching_service.maybe_enqueue_chorus_reward(session, WORLD, _bravest_death(killer)) is None

        assert log.statements == []
        assert await committed_claim(session_maker, _key(killer, 0)) is False
        assert await _jobs(session_maker, killer) == 0
        assert await body_rows(session_maker, killer) == []
        [skipped] = logged_named(records, "teaching_enqueue_skipped")
        assert logged_text(skipped, "actor") == killer
        assert logged_text(skipped, "reason") == teaching_service.SKIP_KILLER_NOT_A_PLAYER
        assert logged_text(skipped, "event_id") == BRAVEST_EVENT_ID
        assert logged_text(skipped, "break_state") == teaching_service.DEATH_BREAK_STATE
        assert skipped.levelno == logging.DEBUG

    async def test_a_non_player_kill_of_a_later_bravest_logs_nothing(self, session: AsyncSession) -> None:
        """The killer guard follows the floor guard: a later bravest is not this path's, whoever killed it."""
        later = death(BRAVEST_ACTOR, 15).model_copy(update={"killer": "hazard:lava"})

        with capture_logs(teaching_service.LOGGER, level=logging.DEBUG) as records:
            assert await teaching_service.maybe_enqueue_chorus_reward(session, WORLD, later) is None

        assert logged_named(records, "teaching_enqueue_skipped") == []


class TestTheMarkSurvivesTheWheel:
    async def test_a_body_that_bested_rotation_zeros_bravest_is_still_unlocked_in_rotation_one(
        self, session: AsyncSession, session_maker: async_sessionmaker[AsyncSession], actor_factory: ActorFactory
    ) -> None:
        """R8, the headline: the unlock lives on the body, not on the rotation's floor document."""
        killer = actor_factory()
        await floor_with_bravest(session, WORLD)
        assert await teaching_service.maybe_enqueue_chorus_reward(session, WORLD, _bravest_death(killer)) is not None
        [before] = await body_rows(session_maker, killer)

        await turn_and_commit(session_maker, WORLD)
        await floor_with_bravest(session, WORLD, "Vael", rotation=1)

        assert await teaching_service.current_body_has_bested_bravest(session, killer) is True
        [after] = await body_rows(session_maker, killer)
        assert (after.ordinal, after.slots, after.ended_at) == (before.ordinal, before.slots, None)
        # Paid once per body, not once per rotation: floor five's bravest is
        # ``event:5:0`` in every rotation, so the claim key repeats (Design 6).
        assert (
            await teaching_service.maybe_enqueue_chorus_reward(session, WORLD, _bravest_death(killer, T_MS + 1))
            is None
        )
        assert await _jobs(session_maker, killer) == 1

    async def test_an_ended_body_takes_its_mark_with_it_across_a_turn(
        self, session: AsyncSession, session_maker: async_sessionmaker[AsyncSession], actor_factory: ActorFactory
    ) -> None:
        killer = actor_factory()
        await floor_with_bravest(session, WORLD)
        assert await teaching_service.maybe_enqueue_chorus_reward(session, WORLD, _bravest_death(killer)) is not None

        await body_service.end_current_body(session, killer)
        await session.commit()

        assert await teaching_service.current_body_has_bested_bravest(session, killer) is False
        zero, one = await _bested(session_maker, killer)
        assert zero is not None
        assert one is None
        await turn_and_commit(session_maker, WORLD)
        assert await teaching_service.current_body_has_bested_bravest(session, killer) is False


class TestTheAccessor:
    async def test_it_follows_the_current_body_through_a_claim_an_end_and_the_next_claim(
        self, session: AsyncSession, session_maker: async_sessionmaker[AsyncSession], actor_factory: ActorFactory
    ) -> None:
        killer = actor_factory()
        await floor_with_bravest(session, WORLD)

        assert await teaching_service.current_body_has_bested_bravest(session, killer) is False
        assert len(await body_rows(session_maker, killer)) == 1

        await teaching_service.maybe_enqueue_chorus_reward(session, WORLD, _bravest_death(killer))
        assert await teaching_service.current_body_has_bested_bravest(session, killer) is True

        await body_service.end_current_body(session, killer)
        await session.commit()
        assert await teaching_service.current_body_has_bested_bravest(session, killer) is False

        await teaching_service.maybe_enqueue_chorus_reward(session, WORLD, _bravest_death(killer, T_MS + 1))
        assert await teaching_service.current_body_has_bested_bravest(session, killer) is True

    async def test_it_reads_the_body_and_never_a_floor_document(
        self, session: AsyncSession, session_maker: async_sessionmaker[AsyncSession], actor_factory: ActorFactory
    ) -> None:
        """No floor five exists anywhere in this world, and the answer is the same."""
        actor = actor_factory()
        await seed_body(session, actor, stamps=BESTED)

        assert await teaching_service.current_body_has_bested_bravest(session, actor) is True


class TestPeek:
    async def test_peeking_a_player_with_no_row_reads_body_zero_and_inserts_nothing(
        self,
        engine: AsyncEngine,
        session: AsyncSession,
        session_maker: async_sessionmaker[AsyncSession],
        actor_factory: ActorFactory,
    ) -> None:
        actor = actor_factory()

        with _capture_statements(engine) as log:
            state = await body_service.peek_body(session, actor)

        assert state == BodyState(0, 1, False)
        assert log.matching("INSERT") == []
        assert await body_rows(session_maker, actor) == []

    async def test_peeking_an_existing_body_reads_what_current_body_reads(
        self, session: AsyncSession, actor_factory: ActorFactory
    ) -> None:
        actor = actor_factory()
        await seed_body(session, actor, ordinal=0, stamps=ENDED)
        await seed_body(session, actor, ordinal=1, slots=3, stamps=BESTED)

        peeked = await body_service.peek_body(session, actor)

        assert peeked == await body_service.current_body(session, actor) == BodyState(1, 3, True)

    async def test_peek_has_bested_bravest_follows_the_claim(
        self, session: AsyncSession, actor_factory: ActorFactory
    ) -> None:
        killer = actor_factory()
        await floor_with_bravest(session, WORLD)

        assert await teaching_service.peek_body_has_bested_bravest(session, killer) is False
        await teaching_service.maybe_enqueue_chorus_reward(session, WORLD, _bravest_death(killer))
        assert await teaching_service.peek_body_has_bested_bravest(session, killer) is True

    async def test_peeking_a_non_player_issues_no_statement(self, engine: AsyncEngine, session: AsyncSession) -> None:
        with _capture_statements(engine) as log:
            assert await body_service.peek_body(session, "npc:persona:x:0") == BodyState(0, 1, False)

        assert log.statements == []

    async def test_a_peek_mid_transaction_commits_nothing_where_a_first_read_would(
        self, session: AsyncSession, session_maker: async_sessionmaker[AsyncSession], actor_factory: ActorFactory
    ) -> None:
        """The R9 pin, contrasted: the same pending row survives a peek and is committed by a lazy insert."""
        pending = f"pending:{actor_factory()}"
        await ingested_event_service.claim_events(session, {pending})

        await body_service.peek_body(session, actor_factory())
        assert await committed_claim(session_maker, pending) is False

        await body_service.current_body(session, actor_factory())
        assert await committed_claim(session_maker, pending) is True


class TestTheLegacyHeal:
    async def test_a_pre_ticket_claim_loses_yet_marks_the_body_once(
        self,
        engine: AsyncEngine,
        session: AsyncSession,
        session_maker: async_sessionmaker[AsyncSession],
        actor_factory: ActorFactory,
    ) -> None:
        """Ambiguity 10: partial, no backfill; it fires only when the player meets the bravest again."""
        actor = actor_factory()
        await floor_with_bravest(session, WORLD)
        session.add(IngestedEvent(event_id=_key(actor, 0)))
        await session.commit()
        await body_service.current_body(session, actor)
        assert await _bested(session_maker, actor) == [None]

        assert await teaching_service.maybe_enqueue_teaching(session, _talked_down(actor)) is None
        [healed] = await _bested(session_maker, actor)
        assert healed is not None

        with _capture_statements(engine) as log:
            assert await teaching_service.maybe_enqueue_teaching(session, _talked_down(actor)) is None
        assert log.matching("UPDATE body") == []
        assert await _jobs(session_maker, actor) == 0


class TestTheStaleOrdinalRace:
    async def test_a_claim_landing_after_its_body_ended_marks_no_body(
        self,
        session: AsyncSession,
        session_maker: async_sessionmaker[AsyncSession],
        actor_factory: ActorFactory,
        monkeypatch: pytest.MonkeyPatch,
    ) -> None:
        """The accepted race: the mark is pinned to the ordinal read, so the new body is never marked by it."""
        killer = actor_factory()
        await floor_with_bravest(session, WORLD)
        await body_service.current_body(session, killer)
        real_claim = ingested_event_service.claim_events
        ended: list[BodyEnded] = []

        async def end_the_body_then_claim(own: AsyncSession, event_ids: set[str]) -> dict[str, bool]:
            if not ended:
                ended.append(await _end_and_commit(session_maker, killer))
            return await real_claim(own, event_ids)

        monkeypatch.setattr(ingested_event_service, "claim_events", end_the_body_then_claim)

        assert await teaching_service.maybe_enqueue_chorus_reward(session, WORLD, _bravest_death(killer)) is not None

        assert ended == [BodyEnded(ended_ordinal=0, slots_lost=1, next_ordinal=1)]
        assert await _bested(session_maker, killer) == [None, None]
        assert await committed_claim(session_maker, _key(killer, 0)) is True


class TestWhatLeavesTheBodyAlone:
    """Acceptance bullet 5: a wheel turn and a run's close are not deaths of the body."""

    async def test_a_turn_and_both_closes_leave_every_body_row_identical(
        self, session: AsyncSession, session_maker: async_sessionmaker[AsyncSession], actor_factory: ActorFactory
    ) -> None:
        actor = actor_factory()
        await seed_body(session, actor, ordinal=0, stamps=ENDED_AND_BESTED)
        await seed_body(session, actor, ordinal=1, slots=3, stamps=BESTED)
        before = _snapshot(await body_rows(session_maker, actor))

        await turn_and_commit(session_maker, WORLD)
        assert _snapshot(await body_rows(session_maker, actor)) == before

        await seed_run(session, "run:body-death-close", [actor])
        await run_service.close_run(session, WORLD, run_ended_payload("run:body-death-close", actors=[actor]))
        assert _snapshot(await body_rows(session_maker, actor)) == before

        await seed_run(session, "run:body-returned-close", [actor])
        await run_service.close_run(
            session, WORLD, run_ended_payload("run:body-returned-close", reason="returned", actors=[actor])
        )
        assert _snapshot(await body_rows(session_maker, actor)) == before


class TestTheChorusRiteIsBanked:
    """RFC 0017 A5: the Chorus's rite is banked for the killer body's next offer, once per body."""

    async def test_a_chorus_kill_banks_one_job_under_a_bank_marker(
        self, session: AsyncSession, actor_factory: ActorFactory
    ) -> None:
        killer = actor_factory()
        await floor_with_bravest(session, WORLD)

        assert await teaching_service.maybe_enqueue_chorus_reward(session, WORLD, _bravest_death(killer)) is not None

        [job] = await _taught_jobs(session, killer)
        assert job.teacher_persona_id is not None
        assert job.teacher_persona_id.startswith(teaching_service.CHORUS_TEACHER_PREFIX)
        assert job.offer_id is not None
        assert job.offer_id.startswith(rite_bank_service.BANK_PREFIX)

    async def test_a_body_talked_down_then_killed_banks_one_job(
        self, session: AsyncSession, actor_factory: ActorFactory
    ) -> None:
        killer = actor_factory()
        await floor_with_bravest(session, WORLD)

        assert await teaching_service.maybe_enqueue_teaching(session, _talked_down(killer)) is not None
        assert await teaching_service.maybe_enqueue_chorus_reward(session, WORLD, _bravest_death(killer)) is None

        assert len(await _taught_jobs(session, killer)) == 1

    async def test_a_new_body_banks_a_second_rite_under_a_different_marker(
        self, session: AsyncSession, actor_factory: ActorFactory
    ) -> None:
        killer = actor_factory()
        await floor_with_bravest(session, WORLD)
        assert await teaching_service.maybe_enqueue_chorus_reward(session, WORLD, _bravest_death(killer)) is not None

        await body_service.end_current_body(session, killer)
        await session.commit()
        assert (
            await teaching_service.maybe_enqueue_chorus_reward(session, WORLD, _bravest_death(killer, T_MS + 1))
            is not None
        )

        markers = [job.offer_id for job in await _taught_jobs(session, killer)]
        assert len(markers) == 2
        assert len(set(markers)) == 2
        assert all(marker is not None and marker.startswith(rite_bank_service.BANK_PREFIX) for marker in markers)
