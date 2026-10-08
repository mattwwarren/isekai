"""A player's death keeps skills by slots, and may buy one more (RFC 0011 (proposed) A2, #546).

``apply_player_death`` against real Postgres: the keep follows the body's
slots, a ``bought_slot`` frame buys one more by compare-and-set when
``domain.skill_keep.decide_keep`` accepts, and every refusal keeps the first ids
up to the slots the body already held. The pure precedence matrix lives in
``tests/unit/domain/test_skill_keep.py``; what is pinned here is what only the
database can show -- the rows kept and pruned, the slots column, the audit row,
the logs, the broadcasts, the statement order and the rollback.

Prices are read from ``slot_price``, never written as literals: they are
placeholders E1 (#549) evaluates.
"""

from __future__ import annotations

import logging
from collections.abc import Callable
from dataclasses import dataclass

import pytest
from sqlalchemy import select
from sqlalchemy.ext.asyncio import AsyncEngine, AsyncSession, async_sessionmaker
from sqlmodel import col

from isekai_oracle.contract.link_message import KEPT_SKILLS_FIELD
from isekai_oracle.core.config import settings
from isekai_oracle.domain.skill_progress import SLOT_MAX, slot_price
from isekai_oracle.models.ingested_event import IngestedEvent
from isekai_oracle.models.skill import GrantedSkill
from isekai_oracle.models.vital_credit import VitalKind
from isekai_oracle.services import body_service, skill_service, stream_service, teaching_service
from isekai_oracle.services.body_service import BodyState, SlotPurchase
from isekai_oracle.tests.helpers.logs import (
    capture_logs,
    logged_extra_fields,
    logged_list,
    logged_named,
    logged_number,
    logged_text,
)
from isekai_oracle.tests.integration.conftest import (
    BESTED,
    BRAVEST_EVENT_ID,
    FLOOR,
    GrantSkillFactory,
    _capture_statements,
    _seed_vitals,
    _vital,
    body_rows,
    committed_claim,
    death,
    seed_body,
    slot_purchase_rows,
)

ActorFactory = Callable[[], str]

REFUSED_LOG = "player_death_slot_refused"
BOUGHT_LOG = "body_slot_bought"
REPLAYED_LOG = "player_death_replayed"
DROPPED_LOG = "player_death_skills_dropped"

REFUSED_FIELDS = {"actor_ref", "floor", "code", "bought_slot", "slots_held", "kept_named", "kept"}
BOUGHT_FIELDS = {
    "actor_ref",
    "floor",
    "body_ordinal",
    "slots_before",
    "slots_after",
    "price",
    "discarded_proficiency",
    "kept",
}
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

A, B, C, D, E, F = (f"skill:keep-{name}" for name in "abcdef")


async def _held(session_maker: async_sessionmaker[AsyncSession], actor: str) -> dict[str, tuple[float, float]]:
    """Every committed skill of ``actor`` as ``id -> (proficiency, use_count)``, through a session of its own."""
    async with session_maker() as observer:
        result = await observer.execute(select(GrantedSkill).where(col(GrantedSkill.actor) == actor))
        return {row.id: (row.proficiency, row.use_count) for row in result.scalars().all()}


def _ids(actor: str, *skills: str) -> list[str]:
    """Skill ids are primary keys across the whole table, so each test's ids carry its own actor's suffix.

    The suffix drops the ``player:`` prefix: a kept id is logged, and no log
    line may carry a raw ``player:<peer_id>``.
    """
    suffix = actor.removeprefix("player:")
    return [f"{skill}:{suffix}" for skill in skills]


async def _grant(grant_skill: GrantSkillFactory, actor: str, proficiencies: dict[str, float]) -> None:
    for skill, proficiency in proficiencies.items():
        [skill_id] = _ids(actor, skill)
        await grant_skill(actor, id=skill_id, proficiency=proficiency)


async def _die(
    session: AsyncSession, actor: str, kept: list[str], *, bought_slot: bool = False, key: str = "1"
) -> list[logging.LogRecord]:
    with capture_logs(skill_service.LOGGER, level=logging.INFO) as records:
        await skill_service.apply_player_death(
            session, death(actor, kept_skills=kept, bought_slot=bought_slot), replay_key=f"replay:{actor}:{key}"
        )
    return records


def _assert_no_raw_actor(record: logging.LogRecord) -> None:
    assert "actor" not in record.__dict__
    assert all("player:" not in str(value) for value in record.__dict__.values())


@dataclass(frozen=True)
class Refused:
    """What one ``player_death_slot_refused`` line must say, one argument so ``_assert_refused`` stays short."""

    code: str
    kept: list[str]
    slots_held: int
    kept_named: int
    bought_slot: bool = True


def _assert_refused(records: list[logging.LogRecord], actor: str, expected: Refused) -> None:
    [refused] = logged_named(records, REFUSED_LOG)
    assert refused.levelno == logging.INFO
    assert logged_extra_fields(refused) == REFUSED_FIELDS
    assert logged_text(refused, "actor_ref") == body_service.actor_ref(actor)
    assert logged_number(refused, "floor") == FLOOR
    assert logged_text(refused, "code") == expected.code
    assert refused.__dict__["bought_slot"] is expected.bought_slot
    assert logged_number(refused, "slots_held") == expected.slots_held
    assert logged_number(refused, "kept_named") == expected.kept_named
    assert logged_list(refused, "kept") == expected.kept
    _assert_no_raw_actor(refused)
    assert logged_named(records, BOUGHT_LOG) == []


class TestKeepBySlots:
    """AC1: a body keeps as many named skills as it holds slots, each at the proficiency it held."""

    async def test_two_slots_keep_both_named_skills_unchanged_and_prune_the_rest(
        self,
        session: AsyncSession,
        session_maker: async_sessionmaker[AsyncSession],
        actor_factory: ActorFactory,
        grant_skill: GrantSkillFactory,
    ) -> None:
        actor = actor_factory()
        await _grant(grant_skill, actor, {A: 40.0, B: 20.0, C: 10.0})
        await seed_body(session, actor, slots=2)
        before = await _held(session_maker, actor)
        kept = _ids(actor, B, A)

        records = await _die(session, actor, kept)

        assert await _held(session_maker, actor) == {skill: before[skill] for skill in kept}
        [row] = await body_rows(session_maker, actor)
        assert (row.ordinal, row.slots, row.ended_at) == (0, 2, None)
        assert logged_named(records, REFUSED_LOG) == []
        [dropped] = logged_named(records, DROPPED_LOG)
        assert logged_list(dropped, KEPT_SKILLS_FIELD) == kept

    async def test_fewer_named_than_slots_keeps_those_named(
        self,
        session: AsyncSession,
        session_maker: async_sessionmaker[AsyncSession],
        actor_factory: ActorFactory,
        grant_skill: GrantSkillFactory,
    ) -> None:
        actor = actor_factory()
        await _grant(grant_skill, actor, {A: 40.0, B: 20.0})
        await seed_body(session, actor, slots=3)

        records = await _die(session, actor, _ids(actor, A))

        assert list(await _held(session_maker, actor)) == _ids(actor, A)
        assert logged_named(records, REFUSED_LOG) == []


class TestBuyingASlot:
    """AC2: an unlocked body whose pruned skills cover the price buys one slot and keeps every named skill."""

    async def test_a_purchase_raises_the_slots_keeps_both_and_is_audited_and_logged(
        self,
        session: AsyncSession,
        session_maker: async_sessionmaker[AsyncSession],
        actor_factory: ActorFactory,
        grant_skill: GrantSkillFactory,
    ) -> None:
        actor = actor_factory()
        price = slot_price(1)
        await _grant(grant_skill, actor, {A: 30.0, B: 12.0, C: price / 2, D: price / 2})
        await seed_body(session, actor, stamps=BESTED)
        before = await _held(session_maker, actor)
        kept = _ids(actor, A, B)

        records = await _die(session, actor, kept, bought_slot=True)

        assert await _held(session_maker, actor) == {skill: before[skill] for skill in kept}
        [row] = await body_rows(session_maker, actor)
        assert (row.ordinal, row.slots, row.ended_at) == (0, 2, None)
        [audit] = await slot_purchase_rows(session_maker, actor)
        assert set(audit.details) == AUDIT_KEYS
        assert audit.details["actor_ref"] == body_service.actor_ref(actor)
        assert audit.details["body_ordinal"] == 0
        assert audit.details["before"] == {"slots": 1}
        assert audit.details["after"] == {"slots": 2}
        assert audit.details["price"] == price
        assert audit.details["discarded_proficiency"] == pytest.approx(price)
        assert audit.details["reason"] == body_service.BODY_SLOT_PURCHASE_REASON_DEATH
        assert actor not in str(audit.details)

        [bought] = logged_named(records, BOUGHT_LOG)
        assert bought.levelno == logging.INFO
        assert logged_extra_fields(bought) == BOUGHT_FIELDS
        assert logged_text(bought, "actor_ref") == body_service.actor_ref(actor)
        assert logged_number(bought, "floor") == FLOOR
        assert logged_number(bought, "body_ordinal") == 0
        assert logged_number(bought, "slots_before") == 1
        assert logged_number(bought, "slots_after") == 2
        assert logged_number(bought, "price") == price
        assert logged_number(bought, "discarded_proficiency") == pytest.approx(price)
        assert logged_list(bought, "kept") == kept
        _assert_no_raw_actor(bought)
        assert logged_named(records, REFUSED_LOG) == []

    async def test_a_later_death_keeps_both_without_buying_again(
        self,
        session: AsyncSession,
        session_maker: async_sessionmaker[AsyncSession],
        actor_factory: ActorFactory,
        grant_skill: GrantSkillFactory,
    ) -> None:
        actor = actor_factory()
        await _grant(grant_skill, actor, {A: 30.0, B: 12.0, C: slot_price(1)})
        await seed_body(session, actor, stamps=BESTED)
        kept = _ids(actor, A, B)
        await _die(session, actor, kept, bought_slot=True, key="buy")

        records = await _die(session, actor, kept, key="later")

        assert sorted(await _held(session_maker, actor)) == sorted(kept)
        assert [row.slots for row in await body_rows(session_maker, actor)] == [2]
        assert len(await slot_purchase_rows(session_maker, actor)) == 1
        assert logged_named(records, BOUGHT_LOG) == []
        assert logged_named(records, REFUSED_LOG) == []

    async def test_a_second_purchase_is_priced_at_the_next_slot(
        self,
        session: AsyncSession,
        session_maker: async_sessionmaker[AsyncSession],
        actor_factory: ActorFactory,
        grant_skill: GrantSkillFactory,
    ) -> None:
        actor = actor_factory()
        await _grant(grant_skill, actor, {A: 30.0, B: 12.0, C: 5.0, D: slot_price(2)})
        await seed_body(session, actor, slots=2, stamps=BESTED)

        await _die(session, actor, _ids(actor, A, B, C), bought_slot=True)

        assert [row.slots for row in await body_rows(session_maker, actor)] == [3]
        [audit] = await slot_purchase_rows(session_maker, actor)
        assert audit.details["price"] == slot_price(2)
        assert audit.details["before"] == {"slots": 2}
        assert audit.details["after"] == {"slots": 3}


class TestRefusals:
    """AC3: a refused purchase keeps the first ids up to the slots held, leaves the slots, and never ends the body."""

    async def test_a_locked_body_is_refused(
        self,
        session: AsyncSession,
        session_maker: async_sessionmaker[AsyncSession],
        actor_factory: ActorFactory,
        grant_skill: GrantSkillFactory,
    ) -> None:
        actor = actor_factory()
        await _grant(grant_skill, actor, {A: 30.0, B: 12.0, C: slot_price(1) * 10})
        await seed_body(session, actor)

        records = await _die(session, actor, _ids(actor, A, B), bought_slot=True)

        _assert_refused(records, actor, Refused("slot_locked", kept=_ids(actor, A), slots_held=1, kept_named=2))
        assert list(await _held(session_maker, actor)) == _ids(actor, A)
        [row] = await body_rows(session_maker, actor)
        assert (row.ordinal, row.slots, row.ended_at) == (0, 1, None)
        assert await slot_purchase_rows(session_maker, actor) == []

    async def test_one_point_under_the_price_is_unaffordable(
        self,
        session: AsyncSession,
        session_maker: async_sessionmaker[AsyncSession],
        actor_factory: ActorFactory,
        grant_skill: GrantSkillFactory,
    ) -> None:
        actor = actor_factory()
        await _grant(grant_skill, actor, {A: 30.0, B: 12.0, C: slot_price(1) - 1})
        await seed_body(session, actor, stamps=BESTED)

        records = await _die(session, actor, _ids(actor, A, B), bought_slot=True)

        _assert_refused(records, actor, Refused("slot_unaffordable", kept=_ids(actor, A), slots_held=1, kept_named=2))
        assert list(await _held(session_maker, actor)) == _ids(actor, A)
        [row] = await body_rows(session_maker, actor)
        assert (row.ordinal, row.slots, row.ended_at) == (0, 1, None)
        assert await slot_purchase_rows(session_maker, actor) == []

    async def test_a_body_at_the_most_slots_is_refused(
        self,
        session: AsyncSession,
        session_maker: async_sessionmaker[AsyncSession],
        actor_factory: ActorFactory,
        grant_skill: GrantSkillFactory,
    ) -> None:
        """Five named and ``bought_slot``: the only shape ``DeathPayload``'s ``max_length`` allows at the cap."""
        actor = actor_factory()
        await _grant(grant_skill, actor, dict.fromkeys((A, B, C, D, E, F), 50.0))
        await seed_body(session, actor, slots=SLOT_MAX, stamps=BESTED)
        named = _ids(actor, A, B, C, D, E)

        records = await _die(session, actor, named, bought_slot=True)

        _assert_refused(records, actor, Refused("slot_at_max", kept=named, slots_held=SLOT_MAX, kept_named=SLOT_MAX))
        assert sorted(await _held(session_maker, actor)) == sorted(named)
        [row] = await body_rows(session_maker, actor)
        assert (row.ordinal, row.slots, row.ended_at) == (0, SLOT_MAX, None)
        assert await slot_purchase_rows(session_maker, actor) == []

    async def test_locked_beats_unaffordable(
        self,
        session: AsyncSession,
        actor_factory: ActorFactory,
        grant_skill: GrantSkillFactory,
    ) -> None:
        actor = actor_factory()
        await _grant(grant_skill, actor, {A: 30.0, B: 12.0})
        await seed_body(session, actor)

        records = await _die(session, actor, _ids(actor, A, B), bought_slot=True)

        _assert_refused(records, actor, Refused("slot_locked", kept=_ids(actor, A), slots_held=1, kept_named=2))

    async def test_at_max_beats_unaffordable(
        self,
        session: AsyncSession,
        actor_factory: ActorFactory,
        grant_skill: GrantSkillFactory,
    ) -> None:
        actor = actor_factory()
        await _grant(grant_skill, actor, dict.fromkeys((A, B, C, D, E), 1.0))
        await seed_body(session, actor, slots=SLOT_MAX, stamps=BESTED)
        named = _ids(actor, A, B, C, D, E)

        records = await _die(session, actor, named, bought_slot=True)

        _assert_refused(records, actor, Refused("slot_at_max", kept=named, slots_held=SLOT_MAX, kept_named=SLOT_MAX))


class TestMismatch:
    """``slot_mismatch``: a log-only code for a frame that disagrees with the body the oracle holds."""

    async def test_a_bought_list_as_long_as_the_slots_buys_nothing(
        self,
        session: AsyncSession,
        session_maker: async_sessionmaker[AsyncSession],
        actor_factory: ActorFactory,
        grant_skill: GrantSkillFactory,
    ) -> None:
        actor = actor_factory()
        await _grant(grant_skill, actor, {A: 30.0, B: 12.0, C: slot_price(2) * 10})
        await seed_body(session, actor, slots=2, stamps=BESTED)

        records = await _die(session, actor, _ids(actor, A, B), bought_slot=True)

        _assert_refused(records, actor, Refused("slot_mismatch", kept=_ids(actor, A, B), slots_held=2, kept_named=2))
        assert [row.slots for row in await body_rows(session_maker, actor)] == [2]
        assert await slot_purchase_rows(session_maker, actor) == []

    async def test_an_unheld_named_id_buys_nothing(
        self,
        session: AsyncSession,
        session_maker: async_sessionmaker[AsyncSession],
        actor_factory: ActorFactory,
        grant_skill: GrantSkillFactory,
    ) -> None:
        actor = actor_factory()
        await _grant(grant_skill, actor, {A: 30.0, C: slot_price(1) * 10})
        await seed_body(session, actor, stamps=BESTED)

        records = await _die(session, actor, [*_ids(actor, A), "skill:never-held"], bought_slot=True)

        _assert_refused(records, actor, Refused("slot_mismatch", kept=_ids(actor, A), slots_held=1, kept_named=2))
        assert list(await _held(session_maker, actor)) == _ids(actor, A)
        assert [row.slots for row in await body_rows(session_maker, actor)] == [1]

    async def test_an_over_long_list_without_a_purchase_is_cut_and_logged(
        self,
        session: AsyncSession,
        session_maker: async_sessionmaker[AsyncSession],
        actor_factory: ActorFactory,
        grant_skill: GrantSkillFactory,
    ) -> None:
        actor = actor_factory()
        await _grant(grant_skill, actor, {A: 30.0, B: 12.0})
        await seed_body(session, actor)

        records = await _die(session, actor, _ids(actor, A, B))

        _assert_refused(
            records,
            actor,
            Refused("slot_mismatch", kept=_ids(actor, A), slots_held=1, bought_slot=False, kept_named=2),
        )
        assert list(await _held(session_maker, actor)) == _ids(actor, A)

    async def test_a_stale_read_misses_the_compare_and_set_and_keeps_what_it_read(
        self,
        session: AsyncSession,
        session_maker: async_sessionmaker[AsyncSession],
        actor_factory: ActorFactory,
        grant_skill: GrantSkillFactory,
        monkeypatch: pytest.MonkeyPatch,
    ) -> None:
        """One compare-and-set and no re-read: a miss under-keeps, it never over-keeps."""
        actor = actor_factory()
        await _grant(grant_skill, actor, {A: 30.0, B: 12.0, C: slot_price(1) * 10})
        await seed_body(session, actor, slots=2, stamps=BESTED)

        async def stale(_session: AsyncSession, _actor: str) -> BodyState:
            return BodyState(ordinal=0, slots=1, bested_bravest=True)

        monkeypatch.setattr(body_service, "current_body", stale)

        records = await _die(session, actor, _ids(actor, A, B), bought_slot=True)

        _assert_refused(records, actor, Refused("slot_mismatch", kept=_ids(actor, A), slots_held=1, kept_named=2))
        assert list(await _held(session_maker, actor)) == _ids(actor, A)
        assert [row.slots for row in await body_rows(session_maker, actor)] == [2]
        assert await slot_purchase_rows(session_maker, actor) == []


class TestLegacyFailsClosed:
    """R7: the unlock is the body row alone; a body never stamped reads locked, with no ledger-scan heal."""

    async def test_a_player_with_skills_and_no_body_row_is_locked(
        self,
        session: AsyncSession,
        session_maker: async_sessionmaker[AsyncSession],
        actor_factory: ActorFactory,
        grant_skill: GrantSkillFactory,
    ) -> None:
        actor = actor_factory()
        await _grant(grant_skill, actor, {A: 30.0, B: 12.0, C: slot_price(1) * 10})

        records = await _die(session, actor, _ids(actor, A, B), bought_slot=True)

        _assert_refused(records, actor, Refused("slot_locked", kept=_ids(actor, A), slots_held=1, kept_named=2))
        [row] = await body_rows(session_maker, actor)
        assert (row.ordinal, row.slots, row.ended_at, row.bested_bravest_at) == (0, 1, None, None)

    async def test_a_body_zero_bravest_claim_without_the_stamp_is_still_locked(
        self,
        session: AsyncSession,
        session_maker: async_sessionmaker[AsyncSession],
        actor_factory: ActorFactory,
        grant_skill: GrantSkillFactory,
    ) -> None:
        actor = actor_factory()
        await _grant(grant_skill, actor, {A: 30.0, B: 12.0, C: slot_price(1) * 10})
        await seed_body(session, actor)
        session.add(
            IngestedEvent(event_id=teaching_service._bravest_bested_key(settings.world_id, actor, BRAVEST_EVENT_ID, 0))
        )
        await session.commit()

        records = await _die(session, actor, _ids(actor, A, B), bought_slot=True)

        _assert_refused(records, actor, Refused("slot_locked", kept=_ids(actor, A), slots_held=1, kept_named=2))
        [row] = await body_rows(session_maker, actor)
        assert (row.slots, row.bested_bravest_at) == (1, None)


class TestTheBodyEnd:
    """R8: the end stays keyed on the frame's empty list."""

    async def test_an_empty_list_with_bought_slot_ends_the_body_and_buys_nothing(
        self,
        session: AsyncSession,
        session_maker: async_sessionmaker[AsyncSession],
        actor_factory: ActorFactory,
        grant_skill: GrantSkillFactory,
    ) -> None:
        actor = actor_factory()
        await _grant(grant_skill, actor, {A: slot_price(2) * 10})
        await seed_body(session, actor, slots=2, stamps=BESTED)

        records = await _die(session, actor, [], bought_slot=True)

        zero, one = await body_rows(session_maker, actor)
        assert zero.ended_at is not None
        assert (one.ordinal, one.slots, one.ended_at) == (1, 1, None)
        assert await _held(session_maker, actor) == {}
        assert await slot_purchase_rows(session_maker, actor) == []
        assert logged_named(records, REFUSED_LOG) == []
        assert logged_named(records, BOUGHT_LOG) == []

    async def test_a_non_player_death_with_bought_slot_touches_nothing(
        self,
        session: AsyncSession,
        session_maker: async_sessionmaker[AsyncSession],
        grant_skill: GrantSkillFactory,
    ) -> None:
        actor = "npc:persona:x:0"
        await _grant(grant_skill, actor, {A: 30.0, B: 12.0})
        before = await _held(session_maker, actor)

        await _die(session, actor, _ids(actor, A, B), bought_slot=True)

        assert await _held(session_maker, actor) == before
        assert await body_rows(session_maker, actor) == []


class TestReplay:
    """AC4: a resent death frame buys nothing twice."""

    async def test_the_same_frame_twice_buys_once_and_broadcasts_once(
        self,
        session: AsyncSession,
        session_maker: async_sessionmaker[AsyncSession],
        actor_factory: ActorFactory,
        grant_skill: GrantSkillFactory,
    ) -> None:
        actor = actor_factory()
        await _grant(grant_skill, actor, {A: 30.0, B: 12.0, C: slot_price(1)})
        await seed_body(session, actor, stamps=BESTED)
        kept = _ids(actor, A, B)
        queue = stream_service.subscribe(actor)

        await _die(session, actor, kept, bought_slot=True)
        after_first = await _held(session_maker, actor)
        records = await _die(session, actor, kept, bought_slot=True)

        assert [row.slots for row in await body_rows(session_maker, actor)] == [2]
        assert len(await slot_purchase_rows(session_maker, actor)) == 1
        assert await _held(session_maker, actor) == after_first
        assert len(logged_named(records, REPLAYED_LOG)) == 1
        assert logged_named(records, BOUGHT_LOG) == []
        assert logged_named(records, REFUSED_LOG) == []
        events = [queue.get_nowait()[0] for _ in range(3)]
        assert events == ["decay", "grant", "grant"]
        assert queue.empty()


class TestBroadcast:
    """AC6: the reset first, then one grant per kept skill in the order the player named them."""

    @pytest.mark.parametrize(
        ("slots", "bought_slot"),
        [pytest.param(1, True, id="buy"), pytest.param(2, False, id="keep-two")],
    )
    async def test_every_kept_skill_is_restored_after_the_reset(
        self,
        session: AsyncSession,
        actor_factory: ActorFactory,
        grant_skill: GrantSkillFactory,
        slots: int,
        bought_slot: bool,
    ) -> None:
        actor = actor_factory()
        await _grant(grant_skill, actor, {A: 30.0, B: 12.0, C: slot_price(1)})
        await seed_body(session, actor, slots=slots, stamps=BESTED)
        kept = _ids(actor, B, A)
        queue = stream_service.subscribe(actor)

        await _die(session, actor, kept, bought_slot=bought_slot)

        event, payload = queue.get_nowait()
        assert (event, payload) == ("decay", {"actor": actor, "distribution": {}, "reset": True})
        for skill_id, proficiency in zip(kept, (12.0, 30.0), strict=True):
            event, payload = queue.get_nowait()
            assert event == "grant"
            assert payload["actor"] == actor
            assert payload["skill"]["id"] == skill_id
            assert payload["skill"]["proficiency"] == pytest.approx(proficiency)
        assert queue.empty()

    async def test_keeping_nothing_broadcasts_only_the_reset(
        self, session: AsyncSession, actor_factory: ActorFactory, grant_skill: GrantSkillFactory
    ) -> None:
        actor = actor_factory()
        await _grant(grant_skill, actor, {A: 30.0})
        queue = stream_service.subscribe(actor)

        await _die(session, actor, [])

        assert queue.get_nowait() == ("decay", {"actor": actor, "distribution": {}, "reset": True})
        assert queue.empty()


class TestStatementOrder:
    async def test_a_kept_death_reads_the_body_before_the_claim_and_buys_after_the_skills_lock(
        self,
        engine: AsyncEngine,
        session: AsyncSession,
        actor_factory: ActorFactory,
        grant_skill: GrantSkillFactory,
    ) -> None:
        """R6: ``current_body`` (it may commit) before the replay claim; the compare-and-set after ``skills``."""
        actor = actor_factory()
        await _grant(grant_skill, actor, {A: 30.0, B: 12.0, C: slot_price(1)})
        await seed_body(session, actor, stamps=BESTED)

        with _capture_statements(engine) as log:
            await _die(session, actor, _ids(actor, A, B), bought_slot=True)

        statements = [sql.lstrip() for sql in log.statements]
        body_read = next(i for i, sql in enumerate(statements) if sql.startswith("SELECT") and "FROM body" in sql)
        claim = next(i for i, sql in enumerate(statements) if sql.startswith("INSERT INTO ingested_event"))
        skills = next(i for i, sql in enumerate(statements) if "FOR UPDATE" in sql and "FROM skills" in sql)
        buy = next(i for i, sql in enumerate(statements) if sql.startswith("UPDATE body"))
        assert body_read < claim < skills < buy


class TestAtomicity:
    async def test_a_failed_purchase_rolls_the_whole_death_back(
        self,
        session: AsyncSession,
        session_maker: async_sessionmaker[AsyncSession],
        actor_factory: ActorFactory,
        grant_skill: GrantSkillFactory,
        monkeypatch: pytest.MonkeyPatch,
    ) -> None:
        """Nothing half-applied, mirroring the exhausted body-end retry: the resend retries everything."""
        actor = actor_factory()
        await _grant(grant_skill, actor, {A: 30.0, B: 12.0, C: slot_price(1)})
        await seed_body(session, actor, stamps=BESTED)
        await _seed_vitals(session, actor, proficiency=40.0)
        before = await _held(session_maker, actor)

        async def broken(_session: AsyncSession, _actor: str, _purchase: SlotPurchase) -> bool:
            msg = "slot purchase failed"
            raise RuntimeError(msg)

        monkeypatch.setattr(body_service, "buy_slot", broken)

        with pytest.raises(RuntimeError):
            await _die(session, actor, _ids(actor, A, B), bought_slot=True)
        await session.rollback()

        assert await committed_claim(session_maker, f"replay:{actor}:1") is False
        assert await _held(session_maker, actor) == before
        assert [row.slots for row in await body_rows(session_maker, actor)] == [1]
        assert await slot_purchase_rows(session_maker, actor) == []
        async with session_maker() as observer:
            for kind in VitalKind:
                row = await _vital(observer, actor, kind)
                assert row is not None
                assert row.proficiency == pytest.approx(40.0)
