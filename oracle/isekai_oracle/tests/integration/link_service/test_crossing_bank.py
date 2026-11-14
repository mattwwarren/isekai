"""A crossing banks a candidate and grants nothing (RFC 0017 A1).

D-ONEDOOR and D-TESTFLOOR are RFC 0017 proposals, not yet in ARCHITECTURE.md.
A player's or the boss's crossing on an ordinary floor writes one
``crossing_bank`` row and no ``invention_job``; on a boss or miniboss floor it
writes neither. The bank runs last in ``ingest_events``, after every step that
was already there, so a bank failure cannot cost credit, evolution, teaching or
pair counting on events the ledger has already claimed.

Integration rather than unit because every step is a write:
``tests/unit/conftest`` refuses a database session.
"""

from __future__ import annotations

import logging
from collections.abc import Callable, Sequence

import pytest
from sqlalchemy import select
from sqlalchemy.ext.asyncio import AsyncSession
from sqlmodel import col

from isekai_oracle.contract.event import Event
from isekai_oracle.core.config import settings
from isekai_oracle.core.logging import get_logging_context
from isekai_oracle.domain.skill_progress import EVOLUTION_THRESHOLD, use_count_from_proficiency
from isekai_oracle.floors import turn
from isekai_oracle.models.invention_job import InventionJob
from isekai_oracle.models.skill import GrantedSkill
from isekai_oracle.models.world_record import WorldRecord
from isekai_oracle.services import crossing_bank_service, link_service
from isekai_oracle.services.crossing_bank_service import FlooredCrossing
from isekai_oracle.tests.helpers.events import make_ctx, make_event
from isekai_oracle.tests.helpers.invention import make_crossing
from isekai_oracle.tests.helpers.invention_actors import ENEMY_ACTOR
from isekai_oracle.tests.helpers.logs import capture_logs, logged_list, logged_named, logged_number, logged_text
from isekai_oracle.tests.integration.link_service.conftest import CROWD, _crossing_run
from isekai_oracle.tests.integration.support.crossing_bank import bank_rows
from isekai_oracle.tests.integration.support.invention import _job_count
from isekai_oracle.tests.integration.support.rows import claimed_count, tracker_row
from isekai_oracle.tests.integration.support.skills import GrantSkillFactory, pair_counts

pytestmark = pytest.mark.usefixtures("crowd_engine", "no_floor_generation")

ORDINARY_FLOORS = [0, 1, 4, 6, 9, 11, 14]
TEST_FLOORS = [5, 10, 15, 20]
BOSS = "enemy:boss"
JUST_BELOW = EVOLUTION_THRESHOLD - 1.0
ELDER_MOTIF = "dodge_burst"
YOUNGER_MOTIF = "parry_then_strike"


def _ingested(records: list[logging.LogRecord]) -> logging.LogRecord:
    [ingested] = logged_named(records, "link_events_ingested")
    return ingested


def _counts(record: logging.LogRecord) -> tuple[float, float, float, float]:
    return (
        logged_number(record, "crossings"),
        logged_number(record, "crossings_skipped"),
        logged_number(record, "crossings_test_floor"),
        logged_number(record, "crossings_banked"),
    )


def _firing_last(events: list[Event], *skill_ids: str) -> list[Event]:
    """``events`` with the last one naming ``skill_ids`` in ``skills_fired``."""
    return [*events[:-1], events[-1].model_copy(update={"skills_fired": list(skill_ids)})]


class TestWhichCrossingsBank:
    @pytest.mark.parametrize("floor", ORDINARY_FLOORS)
    async def test_a_player_crossing_on_an_ordinary_floor_banks_one_row_and_queues_no_job(
        self, session: AsyncSession, actor: str, floor: int
    ) -> None:
        await link_service.ingest_events(session, _crossing_run(actor, floor=floor))

        [row] = await bank_rows(session, actor)
        assert row.actor == actor
        assert row.motif_id == CROWD
        assert row.score > 0
        assert row.floor == floor
        assert row.rotation == 0
        assert row.difficulty_tier >= 0
        assert row.event_ids
        assert await _job_count(session, actor) == 0

    @pytest.mark.parametrize("floor", TEST_FLOORS)
    async def test_a_crossing_on_a_test_floor_banks_nothing_and_queues_no_job(
        self, session: AsyncSession, actor: str, floor: int
    ) -> None:
        await link_service.ingest_events(session, _crossing_run(actor, floor=floor))

        assert await bank_rows(session, actor) == []
        assert await _job_count(session, actor) == 0

    async def test_the_boss_on_its_boss_floor_banks_nothing(self, session: AsyncSession) -> None:
        await link_service.ingest_events(session, _crossing_run(BOSS, floor=10))

        assert await bank_rows(session, BOSS) == []
        assert await _job_count(session, BOSS) == 0

    async def test_the_boss_on_an_ordinary_floor_still_banks(self, session: AsyncSession) -> None:
        await link_service.ingest_events(session, _crossing_run(BOSS, floor=1))

        assert [row.motif_id for row in await bank_rows(session, BOSS)] == [CROWD]

    async def test_a_refused_actor_banks_nothing(self, session: AsyncSession) -> None:
        await link_service.ingest_events(session, _crossing_run("npc:x", floor=1))

        assert await bank_rows(session, "npc:x") == []

    async def test_a_held_motif_banks_nothing(
        self, session: AsyncSession, actor: str, grant_skill: GrantSkillFactory
    ) -> None:
        await grant_skill(actor, motif_id=CROWD)

        await link_service.ingest_events(session, _crossing_run(actor))

        assert await bank_rows(session, actor) == []

    @pytest.mark.parametrize("floor", [1, 5])
    async def test_nothing_to_bank_reads_no_rotation(
        self,
        session: AsyncSession,
        actor: str,
        grant_skill: GrantSkillFactory,
        monkeypatch: pytest.MonkeyPatch,
        floor: int,
    ) -> None:
        """A held crossing (floor 1) or a test-floor one (floor 5) leaves nothing to bank, so no wheel read."""
        await grant_skill(actor, motif_id=CROWD)

        async def no_read(_session: AsyncSession, _world: str) -> int:
            msg = "the rotation was read with nothing to bank"
            raise AssertionError(msg)

        monkeypatch.setattr(turn, "current_rotation", no_read)

        await link_service.ingest_events(session, _crossing_run(actor, floor=floor))

        assert await bank_rows(session, actor) == []

    async def test_the_row_carries_the_worlds_rotation(self, session: AsyncSession, actor: str) -> None:
        session.add(WorldRecord(world=settings.world_id, rotation=2))
        await session.commit()

        await link_service.ingest_events(session, _crossing_run(actor))

        [row] = await bank_rows(session, actor)
        assert row.rotation == 2

    async def test_a_turning_world_banks_the_previous_rotation(self, session: AsyncSession, actor: str) -> None:
        session.add(WorldRecord(world=settings.world_id, rotation=3, turning=True))
        await session.commit()

        await link_service.ingest_events(session, _crossing_run(actor))

        [row] = await bank_rows(session, actor)
        assert row.rotation == 2


class TestCrossingFloor:
    def test_the_crossings_last_event_names_the_floor(self) -> None:
        crossing = make_crossing(event_ids=("e-1", "e-2"))

        assert link_service._crossing_floor(crossing, {"e-1": 3, "e-2": 7}, {"player:1": 9}) == 7

    def test_a_last_event_from_an_earlier_batch_falls_back_to_the_actors_newest_event(self) -> None:
        crossing = make_crossing(actor="player:1", event_ids=("e-old",))

        assert link_service._crossing_floor(crossing, {"e-new": 4}, {"player:1": 4}) == 4

    def test_a_crossing_naming_no_events_falls_back_too(self) -> None:
        crossing = make_crossing(actor="player:1", event_ids=())

        assert link_service._crossing_floor(crossing, {"e-1": 2}, {"player:1": 2}) == 2

    def test_an_observer_subject_resolves_through_the_same_fallback(self) -> None:
        crossing = make_crossing(actor="npc:watcher", event_ids=("e-elsewhere",))

        assert link_service._crossing_floor(crossing, {"e-1": 6}, {"player:1": 6, "npc:watcher": 6}) == 6

    def test_the_maps_are_built_from_the_credited_events_in_tick_order(self) -> None:
        later = make_event(actor="player:1", t_ticks=200, observers=["npc:watcher"], ctx=make_ctx(floor=8))
        earlier = make_event(actor="player:1", t_ticks=100, ctx=make_ctx(floor=7))

        by_id, newest = link_service._floor_maps([later, earlier])

        assert by_id == {later.id: 8, earlier.id: 7}
        assert newest == {"player:1": 8, "npc:watcher": 8}


class TestTheIngestLog:
    async def test_one_ordinary_crossing_is_counted_banked(self, session: AsyncSession, actor: str) -> None:
        with capture_logs(link_service.LOGGER, logging.INFO) as records:
            await link_service.ingest_events(session, _crossing_run(actor, floor=1))

        assert _counts(_ingested(records)) == (1, 0, 0, 1)

    async def test_one_test_floor_crossing_is_counted_as_such(self, session: AsyncSession, actor: str) -> None:
        with capture_logs(link_service.LOGGER, logging.INFO) as records:
            await link_service.ingest_events(session, _crossing_run(actor, floor=5))

        assert _counts(_ingested(records)) == (1, 0, 1, 0)

    async def test_a_mixed_batch_sums_to_its_crossings(
        self, session: AsyncSession, actor_factory: Callable[[], str]
    ) -> None:
        tested, banked = actor_factory(), actor_factory()
        batch = [
            *_crossing_run(ENEMY_ACTOR, floor=1),
            *_crossing_run(tested, floor=5),
            *_crossing_run(banked, floor=1),
        ]

        with capture_logs(link_service.LOGGER, logging.INFO) as records:
            await link_service.ingest_events(session, batch)

        crossings, skipped, test_floor, banked_count = _counts(_ingested(records))
        assert (crossings, skipped, test_floor, banked_count) == (3, 1, 1, 1)
        assert crossings == skipped + test_floor + banked_count

    async def test_a_held_crossing_is_counted_skipped(
        self, session: AsyncSession, actor: str, grant_skill: GrantSkillFactory
    ) -> None:
        await grant_skill(actor, motif_id=CROWD)

        with capture_logs(link_service.LOGGER, logging.INFO) as records:
            await link_service.ingest_events(session, _crossing_run(actor, floor=1))

        assert _counts(_ingested(records)) == (1, 1, 0, 0)


class TestTheTestFloorLog:
    async def test_one_batch_logs_one_record_for_every_test_floor_crossing(
        self, session: AsyncSession, actor_factory: Callable[[], str]
    ) -> None:
        on_five, on_ten = sorted([actor_factory(), actor_factory()])
        batch = [*_crossing_run(on_five, floor=5), *_crossing_run(on_ten, floor=10)]

        with capture_logs(crossing_bank_service.LOGGER, logging.INFO) as records:
            await link_service.ingest_events(session, batch)

        [skipped] = logged_named(records, crossing_bank_service.CROSSING_BANK_SKIPPED_TEST_FLOOR)
        assert skipped.levelno == logging.INFO
        assert logged_number(skipped, "count") == 2
        assert logged_list(skipped, "floors") == [5, 10]
        assert logged_list(skipped, "actors") == [on_five, on_ten]
        assert logged_list(skipped, "motif_ids") == [CROWD]
        assert set(get_logging_context()) <= set(skipped.__dict__)
        assert logged_named(records, crossing_bank_service.CROSSING_BANKED) == []

    async def test_an_ordinary_batch_logs_no_test_floor_record(self, session: AsyncSession, actor: str) -> None:
        with capture_logs(crossing_bank_service.LOGGER, logging.INFO) as records:
            await link_service.ingest_events(session, _crossing_run(actor, floor=1))

        assert logged_named(records, crossing_bank_service.CROSSING_BANK_SKIPPED_TEST_FLOOR) == []


class TestTheBankedLog:
    async def test_each_banked_row_logs_once_with_its_fields(self, session: AsyncSession, actor: str) -> None:
        with capture_logs(crossing_bank_service.LOGGER, logging.INFO) as records:
            await link_service.ingest_events(session, _crossing_run(actor, floor=4))

        [row] = await bank_rows(session, actor)
        [banked] = logged_named(records, crossing_bank_service.CROSSING_BANKED)
        assert banked.levelno == logging.INFO
        assert logged_text(banked, "actor") == actor
        assert logged_text(banked, "motif_id") == CROWD
        assert logged_number(banked, "score") == row.score
        assert logged_number(banked, "difficulty_tier") == row.difficulty_tier
        assert logged_number(banked, "floor") == 4
        assert logged_number(banked, "rotation") == 0
        assert set(get_logging_context()) <= set(banked.__dict__)

    async def test_a_failed_commit_recovers_the_row_and_logs_after_recovery(
        self, session: AsyncSession, actor: str, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        entries = [FlooredCrossing(crossing=make_crossing(actor=actor, motif_id=CROWD), floor=1)]

        real_commit = session.commit
        failed = False

        async def fail_once() -> None:
            nonlocal failed
            if not failed:
                failed = True
                msg = "the bank's commit fell over"
                raise RuntimeError(msg)
            await real_commit()

        with capture_logs(crossing_bank_service.LOGGER, logging.INFO) as records:
            monkeypatch.setattr(session, "commit", fail_once)
            assert await crossing_bank_service.bank_crossings(session, entries, rotation=0) == 1
            await session.rollback()

        assert len(logged_named(records, crossing_bank_service.CROSSING_BANKED)) == 1
        assert len(await bank_rows(session, actor)) == 1

    async def test_no_entries_commit_nothing(self, session: AsyncSession, monkeypatch: pytest.MonkeyPatch) -> None:
        async def no_commit() -> None:
            msg = "an empty bank must not commit"
            raise AssertionError(msg)

        monkeypatch.setattr(session, "commit", no_commit)

        assert await crossing_bank_service.bank_crossings(session, [], rotation=0) == 0


@pytest.mark.usefixtures("parked_invention_jobs")
class TestPassiveEvolutionUnchanged:
    async def test_the_evolution_queues_and_the_crossing_banks(
        self, session: AsyncSession, actor: str, grant_skill: GrantSkillFactory
    ) -> None:
        skill = await grant_skill(
            actor, motif_id=ELDER_MOTIF, proficiency=JUST_BELOW, use_count=use_count_from_proficiency(JUST_BELOW)
        )

        skill_id = skill.id

        await link_service.ingest_events(session, _firing_last(_crossing_run(actor), skill_id))

        jobs = await _jobs(session, actor)
        assert [job.parent_skill_id for job in jobs] == [skill_id]
        await session.refresh(skill)
        assert skill.evolved_at is not None
        assert [row.motif_id for row in await bank_rows(session, actor)] == [CROWD]


async def _jobs(session: AsyncSession, actor: str) -> list[InventionJob]:
    session.expire_all()
    result = await session.execute(select(InventionJob).where(col(InventionJob.actor) == actor))
    return list(result.scalars().all())


class TestABankFailureNeverCostsTheEarlierSteps:
    async def test_credit_fires_and_pairs_land_before_the_bank_raises(
        self, session: AsyncSession, actor: str, grant_skill: GrantSkillFactory, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        suffix = actor.removeprefix("player:")
        elder_id, younger_id = f"skill:elder:{suffix}", f"skill:younger:{suffix}"
        await grant_skill(actor, id=elder_id, motif_id=ELDER_MOTIF)
        await grant_skill(actor, id=younger_id, motif_id=YOUNGER_MOTIF)
        events = _firing_last(_crossing_run(actor), elder_id, younger_id)

        async def explode(_db: AsyncSession, _entries: Sequence[FlooredCrossing], *, rotation: int) -> int:
            msg = f"the bank fell over at rotation {rotation}"
            raise RuntimeError(msg)

        monkeypatch.setattr(crossing_bank_service, "bank_crossings", explode)

        with pytest.raises(RuntimeError, match="the bank fell over"):
            await link_service.ingest_events(session, events)

        await session.rollback()
        assert await claimed_count(session, [event.id for event in events]) == len(events)
        elder = await session.get(GrantedSkill, elder_id, populate_existing=True)
        assert elder is not None
        assert elder.use_count > 0
        assert await pair_counts(session, actor) == {(elder_id, younger_id): 1}
        assert await bank_rows(session, actor) == []
        tracker = await tracker_row(session, actor, CROWD)
        assert tracker is not None
        assert tracker.crossed is True
