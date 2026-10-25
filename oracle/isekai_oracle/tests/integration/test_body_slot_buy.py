"""``body_service.buy_slot`` against real Postgres (RFC 0011 A2, #546).

One compare-and-set ``UPDATE ... RETURNING`` pinned on everything the caller
read: the actor, the ordinal, an open body, the slots, the bested mark and a
count below ``SLOT_MAX``. A miss is a refusal, never a retry. The race test
holds the winner's row lock open and watches the loser block on it in
``pg_stat_activity`` before the winner commits, so it proves the premise
(READ COMMITTED re-checks ``slots = expected`` against the winner's row) rather
than hoping two tasks overlap.
"""

from __future__ import annotations

import asyncio
import contextlib
from collections.abc import Callable
from dataclasses import dataclass

import pytest
from sqlalchemy import text
from sqlalchemy.ext.asyncio import AsyncEngine, AsyncSession, async_sessionmaker

from isekai_oracle.domain.skill_progress import SLOT_MAX, slot_price
from isekai_oracle.services import body_service
from isekai_oracle.services.body_service import SlotPurchase
from isekai_oracle.tests.integration.support.bodies import (
    BESTED,
    ENDED_AND_BESTED,
    OPEN,
    BodyStamps,
    body_rows,
    seed_body,
    slot_purchase_rows,
)
from isekai_oracle.tests.integration.support.statements import _capture_statements

ActorFactory = Callable[[], str]

LOCK_WAIT_TIMEOUT_SECONDS = 10.0
LOCK_POLL_INTERVAL_SECONDS = 0.02

AUDIT_KEYS = {
    "actor_ref",
    "body_ordinal",
    "before",
    "after",
    "price",
    "discarded_proficiency",
    "timestamp",
    "reason",
}


@dataclass(frozen=True)
class Miss:
    """A body the purchase must miss: what is seeded, and what the caller read."""

    seeded_slots: int
    stamps: BodyStamps
    purchase: SlotPurchase


def _purchase(slots: int = 1, *, ordinal: int = 0) -> SlotPurchase:
    price = slot_price(slots)
    return SlotPurchase(ordinal=ordinal, slots=slots, price=price, discarded_proficiency=price + 5.0)


async def _slots(session_maker: async_sessionmaker[AsyncSession], actor: str) -> list[int]:
    return [row.slots for row in await body_rows(session_maker, actor)]


async def _wait_for_a_blocked_body_update(session_maker: async_sessionmaker[AsyncSession]) -> None:
    """Poll ``pg_stat_activity`` until some backend's ``UPDATE body`` waits on a heavyweight lock.

    No deadline of its own: the caller wraps it in ``asyncio.wait_for``.
    """
    while True:
        async with session_maker() as watcher:
            waiting = (
                await watcher.execute(
                    text(
                        "SELECT count(*) FROM pg_stat_activity "
                        "WHERE wait_event_type = 'Lock' AND query ILIKE 'UPDATE body%'"
                    )
                )
            ).scalar_one()
        if int(waiting) > 0:
            return
        await asyncio.sleep(LOCK_POLL_INTERVAL_SECONDS)


class TestAPurchase:
    async def test_a_bested_open_body_gains_one_slot_and_one_audit_row(
        self, session: AsyncSession, session_maker: async_sessionmaker[AsyncSession], actor_factory: ActorFactory
    ) -> None:
        actor = actor_factory()
        await seed_body(session, actor, stamps=BESTED)
        purchase = _purchase(1)

        assert await body_service.buy_slot(session, actor, purchase) is True
        await session.commit()

        assert await _slots(session_maker, actor) == [2]
        [row] = await slot_purchase_rows(session_maker, actor)
        assert set(row.details) == AUDIT_KEYS
        assert row.details["actor_ref"] == body_service.actor_ref(actor)
        assert row.details["body_ordinal"] == 0
        assert row.details["before"] == {"slots": 1}
        assert row.details["after"] == {"slots": 2}
        assert row.details["price"] == purchase.price
        assert row.details["discarded_proficiency"] == purchase.discarded_proficiency
        assert row.details["reason"] == body_service.BODY_SLOT_PURCHASE_REASON_DEATH
        assert actor not in str(row.details)

    async def test_it_does_not_commit_by_itself(
        self, session: AsyncSession, session_maker: async_sessionmaker[AsyncSession], actor_factory: ActorFactory
    ) -> None:
        actor = actor_factory()
        await seed_body(session, actor, stamps=BESTED)

        assert await body_service.buy_slot(session, actor, _purchase(1)) is True

        assert await _slots(session_maker, actor) == [1]
        assert await slot_purchase_rows(session_maker, actor) == []
        await session.rollback()
        assert await _slots(session_maker, actor) == [1]

    async def test_a_body_one_below_the_most_slots_can_still_buy(
        self, session: AsyncSession, session_maker: async_sessionmaker[AsyncSession], actor_factory: ActorFactory
    ) -> None:
        actor = actor_factory()
        await seed_body(session, actor, slots=SLOT_MAX - 1, stamps=BESTED)

        assert await body_service.buy_slot(session, actor, _purchase(SLOT_MAX - 1)) is True
        await session.commit()

        assert await _slots(session_maker, actor) == [SLOT_MAX]


class TestAMissIsARefusal:
    @pytest.mark.parametrize(
        "miss",
        [
            pytest.param(Miss(2, BESTED, _purchase(1)), id="stale-expected-slots"),
            pytest.param(Miss(1, BESTED, _purchase(1, ordinal=1)), id="wrong-ordinal"),
            pytest.param(Miss(1, ENDED_AND_BESTED, _purchase(1)), id="ended-body"),
            pytest.param(Miss(1, OPEN, _purchase(1)), id="unbested-body"),
        ],
    )
    async def test_nothing_changes_and_nothing_is_audited(
        self,
        session: AsyncSession,
        session_maker: async_sessionmaker[AsyncSession],
        actor_factory: ActorFactory,
        miss: Miss,
    ) -> None:
        actor = actor_factory()
        await seed_body(session, actor, slots=miss.seeded_slots, stamps=miss.stamps)

        assert await body_service.buy_slot(session, actor, miss.purchase) is False
        await session.commit()

        assert await _slots(session_maker, actor) == [miss.seeded_slots]
        assert await slot_purchase_rows(session_maker, actor) == []

    async def test_a_body_at_the_most_slots_buys_nothing(
        self, session: AsyncSession, session_maker: async_sessionmaker[AsyncSession], actor_factory: ActorFactory
    ) -> None:
        """No ``slot_price`` exists at the cap, so the purchase is built by hand: the statement alone must refuse."""
        actor = actor_factory()
        await seed_body(session, actor, slots=SLOT_MAX, stamps=BESTED)
        purchase = SlotPurchase(ordinal=0, slots=SLOT_MAX, price=1.0, discarded_proficiency=1.0)

        assert await body_service.buy_slot(session, actor, purchase) is False
        await session.commit()

        assert await _slots(session_maker, actor) == [SLOT_MAX]
        assert await slot_purchase_rows(session_maker, actor) == []

    async def test_a_non_player_buys_nothing_and_issues_no_statement(
        self, engine: AsyncEngine, session: AsyncSession
    ) -> None:
        with _capture_statements(engine) as log:
            assert await body_service.buy_slot(session, "npc:persona:x:0", _purchase(1)) is False

        assert log.statements == []


class TestTwoBuysAtOnce:
    async def test_the_second_blocks_on_the_first_and_then_misses(
        self, session: AsyncSession, session_maker: async_sessionmaker[AsyncSession], actor_factory: ActorFactory
    ) -> None:
        """Deferred premise P1: under READ COMMITTED the loser re-checks ``slots = 1`` against the winner's row."""
        actor = actor_factory()
        await seed_body(session, actor, stamps=BESTED)

        async with session_maker() as winner, session_maker() as loser:
            assert await body_service.buy_slot(winner, actor, _purchase(1)) is True

            async def lose() -> bool:
                bought = await body_service.buy_slot(loser, actor, _purchase(1))
                await loser.commit()
                return bought

            racing = asyncio.create_task(lose())
            try:
                await asyncio.wait_for(_wait_for_a_blocked_body_update(session_maker), LOCK_WAIT_TIMEOUT_SECONDS)
                assert not racing.done()
                await winner.commit()
                assert await asyncio.wait_for(racing, LOCK_WAIT_TIMEOUT_SECONDS) is False
            finally:
                if not racing.done():
                    racing.cancel()
                    with contextlib.suppress(BaseException):
                        await racing

        assert await _slots(session_maker, actor) == [2]
        assert len(await slot_purchase_rows(session_maker, actor)) == 1

    async def test_gathered_buys_leave_exactly_one_win(
        self, session: AsyncSession, session_maker: async_sessionmaker[AsyncSession], actor_factory: ActorFactory
    ) -> None:
        """A smoke check beside the pinned race: whichever order the loop picks, one buy wins."""
        actor = actor_factory()
        await seed_body(session, actor, stamps=BESTED)

        async def buy() -> bool:
            async with session_maker() as buyer:
                bought = await body_service.buy_slot(buyer, actor, _purchase(1))
                await buyer.commit()
                return bought

        results = await asyncio.wait_for(asyncio.gather(buy(), buy()), LOCK_WAIT_TIMEOUT_SECONDS)

        assert sorted(results) == [False, True]
        assert await _slots(session_maker, actor) == [2]
        assert len(await slot_purchase_rows(session_maker, actor)) == 1
