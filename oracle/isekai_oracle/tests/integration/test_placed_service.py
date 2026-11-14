"""Applying a placement against real Postgres (RFC 0017 A3, proposal D-PLACED).

Acceptance bullet 1: a placement lands on the body's own layer, refused past
the per-attribute ceiling or past the body's unspent points, and a refusal
changes nothing: no ``placed_attribute`` row, no ledger claim, and the same
frame corrected is then accepted. What "changes nothing" reads is always a
second session's view, as ``body_rows`` reads it.

The ended-body race (interleaving 1 of the plan): a death that ends the body
between the placement's first read and its row locks is caught by the rank-9
``FOR SHARE`` re-read and refused ``body_moved``. One test waits on a real
lock, observed by polling ``pg_stat_activity`` as ``test_body_service.py``
does; every wait is bounded by ``asyncio.wait_for``.
"""

from __future__ import annotations

import asyncio
import contextlib
import logging
from collections.abc import Callable
from dataclasses import dataclass

import pytest
from sqlalchemy import text
from sqlalchemy.ext.asyncio import AsyncEngine, AsyncSession, async_sessionmaker

from isekai_oracle.contract.common import ATTRIBUTES
from isekai_oracle.contract.link_placed import PLACED_CEILING, PlacementPayload
from isekai_oracle.core.config import settings
from isekai_oracle.domain.placed import POINTS_PER_LEVEL_UP, PlacementRefusal
from isekai_oracle.domain.skill_progress import decay_debt
from isekai_oracle.domain.vitals import vitals_decay_amount
from isekai_oracle.services import body_service, credit_service, placed_service
from isekai_oracle.services.body_service import BodyState
from isekai_oracle.services.placed_service import PlacementStatus
from isekai_oracle.tests.helpers.logs import capture_logs, logged_extra_fields, logged_named, logged_text
from isekai_oracle.tests.integration.support.bodies import ENDED, body_row_is_locked, body_rows, seed_body
from isekai_oracle.tests.integration.support.credit import committed_claim
from isekai_oracle.tests.integration.support.placed import LayerSeed, placed_rows, points_of, seed_layer
from isekai_oracle.tests.integration.support.statements import ForUpdateCounter, _capture_statements

WORLD = settings.world_id
LOCK_WAIT_TIMEOUT_SECONDS = 10.0
LOCK_POLL_INTERVAL_SECONDS = 0.02

REFUSED_FIELDS = {"actor_ref", "reason", "attribute", "points", "level_up_ordinal", "body_ordinal"}
APPLIED_FIELDS = {
    "actor_ref",
    "attribute",
    "points",
    "level_up_ordinal",
    "body_ordinal",
    "placed_now",
    "unspent_after",
}
REPLAYED_FIELDS = {"actor_ref", "attribute", "points", "level_up_ordinal", "body_ordinal", "replay_key"}

ActorFactory = Callable[[], str]


def _placement(
    actor: str, attribute: str = "dex", points: int = POINTS_PER_LEVEL_UP, ordinal: int = 1
) -> PlacementPayload:
    return PlacementPayload.model_validate(
        {"actor": actor, "attribute": attribute, "points": points, "level_up_ordinal": ordinal}
    )


async def _place(session: AsyncSession, payload: PlacementPayload, seq: int = 1) -> placed_service.PlacementOutcome:
    return await placed_service.apply_placement(session, WORLD, payload, seq=seq)


async def _backend_pid(session: AsyncSession) -> int:
    """The Postgres backend serving ``session``'s own connection (``test_body_service.py``'s probe)."""
    return int((await session.execute(text("SELECT pg_backend_pid()"))).scalar_one())


async def _wait_until_blocked_on_lock(session_maker: async_sessionmaker[AsyncSession], pid: int) -> None:
    """Poll ``pg_stat_activity`` until ``pid`` waits on a heavyweight lock; callers bound it."""
    while True:
        async with session_maker() as watcher:
            wait_event_type = (
                await watcher.execute(
                    text("SELECT wait_event_type FROM pg_stat_activity WHERE pid = :pid"), {"pid": pid}
                )
            ).scalar_one_or_none()
        if wait_event_type == "Lock":
            return
        await asyncio.sleep(LOCK_POLL_INTERVAL_SECONDS)


def _assert_refused_log(records: list[logging.LogRecord], actor: str, reason: PlacementRefusal) -> logging.LogRecord:
    [refused] = logged_named(records, placed_service.PLACEMENT_REFUSED)
    assert refused.levelno == logging.WARNING
    assert logged_text(refused, "reason") == reason.value
    assert logged_text(refused, "actor_ref") == body_service.actor_ref(actor)
    assert "actor" not in refused.__dict__
    return refused


class TestApplying:
    async def test_one_placement_writes_six_rows_zeros_plus_the_target(
        self, session: AsyncSession, session_maker: async_sessionmaker[AsyncSession], actor_factory: ActorFactory
    ) -> None:
        actor = actor_factory()

        outcome = await _place(session, _placement(actor, "dex", POINTS_PER_LEVEL_UP, 1))

        assert outcome.status is PlacementStatus.APPLIED
        assert outcome.refusal is None
        rows = await placed_rows(session_maker, actor)
        assert sorted(row.attribute for row in rows) == sorted(ATTRIBUTES)
        by_attribute = {row.attribute: row for row in rows}
        dex = by_attribute["dex"]
        assert (dex.body_ordinal, dex.points, dex.life_spent, dex.life_ordinal) == (
            0,
            POINTS_PER_LEVEL_UP,
            POINTS_PER_LEVEL_UP,
            1,
        )
        for attribute in set(ATTRIBUTES) - {"dex"}:
            row = by_attribute[attribute]
            assert (row.points, row.life_spent, row.life_ordinal) == (0, 0, 0)

    async def test_one_level_ups_points_can_be_split_over_two_attributes(
        self, session: AsyncSession, session_maker: async_sessionmaker[AsyncSession], actor_factory: ActorFactory
    ) -> None:
        actor = actor_factory()

        assert (await _place(session, _placement(actor, "dex", 1, 1), seq=1)).status is PlacementStatus.APPLIED
        assert (
            await _place(session, _placement(actor, "wis", POINTS_PER_LEVEL_UP - 1, 1), seq=2)
        ).status is PlacementStatus.APPLIED

        layer = points_of(await placed_rows(session_maker, actor))
        assert layer["dex"] == 1
        assert layer["wis"] == POINTS_PER_LEVEL_UP - 1

    async def test_ordinals_can_be_placed_late_and_out_of_order(
        self, session: AsyncSession, session_maker: async_sessionmaker[AsyncSession], actor_factory: ActorFactory
    ) -> None:
        actor = actor_factory()

        assert (await _place(session, _placement(actor, "str", POINTS_PER_LEVEL_UP, 2), seq=1)).status is (
            PlacementStatus.APPLIED
        )
        assert (await _place(session, _placement(actor, "cha", POINTS_PER_LEVEL_UP, 1), seq=2)).status is (
            PlacementStatus.APPLIED
        )

        rows = {row.attribute: row for row in await placed_rows(session_maker, actor)}
        assert rows["str"].points == POINTS_PER_LEVEL_UP
        assert rows["cha"].points == POINTS_PER_LEVEL_UP
        assert rows["cha"].life_ordinal == 1
        assert rows["str"].life_ordinal == 2

    async def test_get_placed_reports_the_layer_alone(
        self, session: AsyncSession, actor_factory: ActorFactory
    ) -> None:
        actor = actor_factory()
        await _place(session, _placement(actor, "lck", 2, 1))

        placed = await credit_service.get_placed(session, actor)

        assert placed is not None
        assert placed.model_dump() == {**dict.fromkeys(ATTRIBUTES, 0), "lck": 2}

    async def test_applied_logs_the_layer_and_the_body_wide_balance(
        self, session: AsyncSession, actor_factory: ActorFactory
    ) -> None:
        actor = actor_factory()
        await _place(session, _placement(actor, "str", 1, 1), seq=1)

        with capture_logs(placed_service.LOGGER, level=logging.INFO) as records:
            await _place(session, _placement(actor, "dex", 1, 2), seq=2)

        [applied] = logged_named(records, placed_service.PLACEMENT_APPLIED)
        assert applied.levelno == logging.INFO
        assert logged_extra_fields(applied) == APPLIED_FIELDS
        assert logged_text(applied, "actor_ref") == body_service.actor_ref(actor)
        assert applied.__dict__["placed_now"] == 1
        assert applied.__dict__["unspent_after"] == POINTS_PER_LEVEL_UP * 2 - 2
        assert applied.__dict__["body_ordinal"] == 0
        assert "actor" not in applied.__dict__


class TestBodyWideUnspent:
    async def test_spending_the_award_on_str_refuses_dex_at_the_same_ordinal_and_accepts_the_next(
        self, session: AsyncSession, session_maker: async_sessionmaker[AsyncSession], actor_factory: ActorFactory
    ) -> None:
        actor = actor_factory()
        await _place(session, _placement(actor, "str", POINTS_PER_LEVEL_UP, 1), seq=1)
        before = points_of(await placed_rows(session_maker, actor))

        with capture_logs(placed_service.LOGGER) as records:
            refused = await _place(session, _placement(actor, "dex", 1, 1), seq=2)

        assert refused.refusal is PlacementRefusal.PAST_UNSPENT
        _assert_refused_log(records, actor, PlacementRefusal.PAST_UNSPENT)
        assert points_of(await placed_rows(session_maker, actor)) == before

        with capture_logs(placed_service.LOGGER, level=logging.INFO) as records:
            accepted = await _place(session, _placement(actor, "dex", 1, 2), seq=3)

        assert accepted.status is PlacementStatus.APPLIED
        [applied] = logged_named(records, placed_service.PLACEMENT_APPLIED)
        assert applied.__dict__["unspent_after"] == POINTS_PER_LEVEL_UP * 2 - POINTS_PER_LEVEL_UP - 1


@dataclass(frozen=True)
class _RefusalCase:
    """One refused frame: the layer it meets, the frame as ``(attribute, points, ordinal)``, its fix and why."""

    seeded: dict[str, int]
    frame: tuple[str, int, int]
    corrected_points: int
    reason: PlacementRefusal


REFUSAL_CASES = [
    pytest.param(_RefusalCase({"dex": 15}, ("dex", 6, 7), 5, PlacementRefusal.OVER_CEILING), id="over_ceiling"),
    pytest.param(
        _RefusalCase({}, ("dex", POINTS_PER_LEVEL_UP + 1, 1), POINTS_PER_LEVEL_UP, PlacementRefusal.PAST_UNSPENT),
        id="past_unspent",
    ),
]


class TestRefusals:
    @pytest.mark.parametrize("case", REFUSAL_CASES)
    async def test_a_refusal_changes_nothing_and_its_corrected_resend_is_accepted(
        self,
        session: AsyncSession,
        session_maker: async_sessionmaker[AsyncSession],
        actor_factory: ActorFactory,
        case: _RefusalCase,
    ) -> None:
        actor = actor_factory()
        if case.seeded:
            await seed_layer(session, actor, LayerSeed(points=case.seeded))
        before = points_of(await placed_rows(session_maker, actor))
        payload = _placement(actor, *case.frame)

        with capture_logs(placed_service.LOGGER) as records:
            outcome = await _place(session, payload, seq=5)

        assert outcome.status is PlacementStatus.REFUSED
        assert outcome.refusal is case.reason
        refused = _assert_refused_log(records, actor, case.reason)
        assert logged_extra_fields(refused) == REFUSED_FIELDS
        assert refused.__dict__["body_ordinal"] == 0
        assert refused.__dict__["points"] == case.frame[1]
        assert points_of(await placed_rows(session_maker, actor)) == before
        assert await committed_claim(session_maker, placed_service.placement_replay_key(WORLD, payload, 5)) is False

        corrected = payload.model_copy(update={"points": case.corrected_points})
        assert (await _place(session, corrected, seq=5)).status is PlacementStatus.APPLIED

    async def test_a_cumulative_placement_past_the_ceiling_is_over_ceiling(
        self, session: AsyncSession, session_maker: async_sessionmaker[AsyncSession], actor_factory: ActorFactory
    ) -> None:
        """15 then 6: the second frame is judged against the 15 already held."""
        actor = actor_factory()
        assert (await _place(session, _placement(actor, "con", 15, 5), seq=1)).status is PlacementStatus.APPLIED

        outcome = await _place(session, _placement(actor, "con", 6, 7), seq=2)

        assert outcome.refusal is PlacementRefusal.OVER_CEILING
        assert points_of(await placed_rows(session_maker, actor))["con"] == 15

    async def test_a_first_placement_refused_writes_no_row_at_all(
        self, session: AsyncSession, session_maker: async_sessionmaker[AsyncSession], actor_factory: ActorFactory
    ) -> None:
        actor = actor_factory()

        await _place(session, _placement(actor, "dex", PLACED_CEILING, 1))

        assert await placed_rows(session_maker, actor) == []

    async def test_a_non_player_is_refused_with_no_database_work(
        self, session: AsyncSession, session_maker: async_sessionmaker[AsyncSession], engine: AsyncEngine
    ) -> None:
        npc = "npc:persona:x:0"
        payload = _placement(npc)

        with capture_logs(placed_service.LOGGER) as records, _capture_statements(engine) as statements:
            outcome = await _place(session, payload)

        assert outcome.status is PlacementStatus.REFUSED
        assert outcome.refusal is PlacementRefusal.NOT_A_PLAYER
        assert statements.statements == []
        refused = _assert_refused_log(records, npc, PlacementRefusal.NOT_A_PLAYER)
        assert logged_extra_fields(refused) == REFUSED_FIELDS
        assert refused.__dict__["body_ordinal"] is None
        assert await placed_rows(session_maker, npc) == []
        assert await committed_claim(session_maker, placed_service.placement_replay_key(WORLD, payload, 1)) is False


class TestReplay:
    async def test_the_same_frame_twice_applies_once_and_logs_the_replay(
        self, session: AsyncSession, session_maker: async_sessionmaker[AsyncSession], actor_factory: ActorFactory
    ) -> None:
        actor = actor_factory()
        payload = _placement(actor, "dex", 1, 1)
        await _place(session, payload, seq=9)

        with capture_logs(placed_service.LOGGER, level=logging.INFO) as records:
            outcome = await _place(session, payload, seq=9)

        assert outcome.status is PlacementStatus.REPLAYED
        assert points_of(await placed_rows(session_maker, actor))["dex"] == 1
        [replayed] = logged_named(records, placed_service.PLACEMENT_REPLAYED)
        assert replayed.levelno == logging.INFO
        assert logged_extra_fields(replayed) == REPLAYED_FIELDS
        assert logged_text(replayed, "replay_key") == placed_service.placement_replay_key(WORLD, payload, 9)
        assert logged_text(replayed, "actor_ref") == body_service.actor_ref(actor)
        assert "actor" not in replayed.__dict__
        assert logged_named(records, placed_service.PLACEMENT_APPLIED) == []

    async def test_two_frames_with_different_seq_both_apply(
        self, session: AsyncSession, session_maker: async_sessionmaker[AsyncSession], actor_factory: ActorFactory
    ) -> None:
        actor = actor_factory()
        payload = _placement(actor, "dex", 1, 1)

        await _place(session, payload, seq=1)
        await _place(session, payload, seq=2)

        assert points_of(await placed_rows(session_maker, actor))["dex"] == 2


class TestHeadroomAfterDecay:
    async def test_a_full_attribute_takes_points_again_after_a_decay(
        self, session: AsyncSession, session_maker: async_sessionmaker[AsyncSession], actor_factory: ActorFactory
    ) -> None:
        actor = actor_factory()
        await seed_layer(session, actor, LayerSeed(points={"dex": PLACED_CEILING}))
        assert (await _place(session, _placement(actor, "dex", 1, 1), seq=1)).refusal is PlacementRefusal.OVER_CEILING

        await placed_service.decay_layer(
            session, actor, vitals_decay_amount(decay_debt(0)), death_replay_key="test-death"
        )
        await session.commit()

        assert (await _place(session, _placement(actor, "dex", 1, 1), seq=2)).status is PlacementStatus.APPLIED


class TestLockShape:
    async def test_an_accepted_placement_locks_six_rows(
        self, session: AsyncSession, actor_factory: ActorFactory, count_placed_attribute_locks: ForUpdateCounter
    ) -> None:
        await _place(session, _placement(actor_factory()))
        assert count_placed_attribute_locks.count == 6

    async def test_a_refused_placement_locks_six_rows(
        self, session: AsyncSession, actor_factory: ActorFactory, count_placed_attribute_locks: ForUpdateCounter
    ) -> None:
        await _place(session, _placement(actor_factory(), "dex", PLACED_CEILING, 1))
        assert count_placed_attribute_locks.count == 6

    async def test_a_replayed_placement_locks_nothing(
        self, session: AsyncSession, actor_factory: ActorFactory, count_placed_attribute_locks: ForUpdateCounter
    ) -> None:
        payload = _placement(actor_factory())
        await _place(session, payload)
        after_first = count_placed_attribute_locks.count

        assert (await _place(session, payload)).status is PlacementStatus.REPLAYED

        assert count_placed_attribute_locks.count == after_first

    async def test_get_placed_takes_no_lock(
        self, session: AsyncSession, actor_factory: ActorFactory, count_placed_attribute_locks: ForUpdateCounter
    ) -> None:
        actor = actor_factory()
        await seed_layer(session, actor, LayerSeed(points={"dex": 1}))
        assert await credit_service.get_placed(session, actor) is not None
        assert count_placed_attribute_locks.count == 0


class TestEndedBodyRace:
    """Interleaving 1: a body ended between the placement's read and its locks is refused ``body_moved``."""

    async def test_a_body_ended_between_read_and_lock_is_refused_body_moved(
        self,
        session: AsyncSession,
        session_maker: async_sessionmaker[AsyncSession],
        actor_factory: ActorFactory,
        monkeypatch: pytest.MonkeyPatch,
    ) -> None:
        actor = actor_factory()
        real_current_body = body_service.current_body

        async def read_then_die(own: AsyncSession, who: str) -> BodyState:
            state = await real_current_body(own, who)
            async with session_maker() as death:
                await body_service.end_current_body(death, who)
                await death.commit()
            return state

        monkeypatch.setattr(body_service, "current_body", read_then_die)
        payload = _placement(actor)

        with capture_logs(placed_service.LOGGER) as records:
            outcome = await _place(session, payload)

        assert outcome.refusal is PlacementRefusal.BODY_MOVED
        assert await placed_rows(session_maker, actor) == []
        assert [row.ordinal for row in await body_rows(session_maker, actor)] == [0, 1]
        assert await committed_claim(session_maker, placed_service.placement_replay_key(WORLD, payload, 1)) is False
        refused = _assert_refused_log(records, actor, PlacementRefusal.BODY_MOVED)
        assert logged_extra_fields(refused) == REFUSED_FIELDS | {"open_ordinal"}
        assert refused.__dict__["body_ordinal"] == 0
        assert refused.__dict__["open_ordinal"] == 1

    async def test_the_body_row_is_share_locked_until_the_placement_commits(
        self,
        session: AsyncSession,
        session_maker: async_sessionmaker[AsyncSession],
        actor_factory: ActorFactory,
        monkeypatch: pytest.MonkeyPatch,
    ) -> None:
        """Probed as ``lock_open_body`` returns: a ``FOR UPDATE NOWAIT`` conflicts with its ``FOR SHARE``."""
        actor = actor_factory()
        real_lock_open_body = body_service.lock_open_body
        seen: list[bool] = []

        async def lock_then_probe(own: AsyncSession, who: str) -> int | None:
            ordinal = await real_lock_open_body(own, who)
            seen.append(await body_row_is_locked(session_maker, who))
            return ordinal

        monkeypatch.setattr(body_service, "lock_open_body", lock_then_probe)

        assert (await _place(session, _placement(actor))).status is PlacementStatus.APPLIED

        assert seen == [True]
        assert await body_row_is_locked(session_maker, actor) is False

    async def test_a_placement_waits_for_a_death_in_flight_and_then_refuses(
        self, session_maker: async_sessionmaker[AsyncSession], actor_factory: ActorFactory
    ) -> None:
        actor = actor_factory()
        async with session_maker() as seeding:
            await seed_body(seeding, actor)

        async with session_maker() as dying, session_maker() as placing:
            await body_service.end_current_body(dying, actor)
            pid = await _backend_pid(placing)
            task = asyncio.create_task(placed_service.apply_placement(placing, WORLD, _placement(actor), seq=1))
            try:
                await asyncio.wait_for(
                    _wait_until_blocked_on_lock(session_maker, pid), timeout=LOCK_WAIT_TIMEOUT_SECONDS
                )
                assert not task.done()
                await dying.commit()
                outcome = await asyncio.wait_for(task, timeout=LOCK_WAIT_TIMEOUT_SECONDS)
            finally:
                if not task.done():
                    task.cancel()
                    with contextlib.suppress(BaseException):
                        await task

        assert outcome.refusal is PlacementRefusal.BODY_MOVED
        assert await placed_rows(session_maker, actor) == []


class TestLockOpenBody:
    async def test_it_returns_the_open_ordinal(self, session: AsyncSession, actor_factory: ActorFactory) -> None:
        actor = actor_factory()
        await seed_body(session, actor, ordinal=0, stamps=ENDED)
        await seed_body(session, actor, ordinal=1)

        assert await body_service.lock_open_body(session, actor) == 1
        await session.rollback()

    async def test_it_returns_none_once_the_body_ended_with_no_successor(
        self, session: AsyncSession, actor_factory: ActorFactory
    ) -> None:
        actor = actor_factory()
        await seed_body(session, actor, stamps=ENDED)

        assert await body_service.lock_open_body(session, actor) is None
        await session.rollback()

    async def test_a_non_player_issues_no_statement(self, session: AsyncSession, engine: AsyncEngine) -> None:
        with _capture_statements(engine) as statements:
            assert await body_service.lock_open_body(session, "npc:persona:x:0") == body_service.FIRST_ORDINAL
        assert statements.statements == []
