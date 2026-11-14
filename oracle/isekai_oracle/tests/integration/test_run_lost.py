"""The lost return: a dead run comes back as one of the lost (RFC 0019 A2, #1095).

D-LOST and D-UNLOCK as proposed, not yet in ARCHITECTURE.md. A ``death``
close whose run cleared floor 10 (``personas.admits``) mints one lost
descriptor inside the close's own transaction (``turn._settle_lost``), behind
a savepoint with the catch outside it, and stores it in ``world_record.lost``
with a compare-and-set on the rotation. Floor generation places her on floor
``PreviousRun.deepest`` when that floor is built (``turn.stored_lost``); a
stored floor is never edited. A failed mint logs one ``world_lost_failed`` line
and costs the close nothing. No model is ever asked (D-LLM).

Real Postgres. Single wipes close through ``die`` in this test's world;
multi-world sweeps turn a ``unique_world`` through ``touched_record``.
"""

from __future__ import annotations

import logging
import traceback
from collections.abc import Awaitable, Callable
from datetime import UTC, datetime

import pytest
from sqlalchemy import select, update
from sqlalchemy.exc import DBAPIError
from sqlalchemy.ext.asyncio import AsyncSession, async_sessionmaker
from sqlmodel import col

from isekai_oracle.contract.floor import Floor, Persona
from isekai_oracle.contract.rotation import Answer
from isekai_oracle.core.config import settings
from isekai_oracle.floors import curves, rumors, stat_block, turn
from isekai_oracle.floors import lost as lost_module
from isekai_oracle.floors import service as floor_service
from isekai_oracle.floors.lost import StoredLost
from isekai_oracle.floors.store import read_record
from isekai_oracle.models.activity_log import ActivityLog
from isekai_oracle.models.run import RunReason
from isekai_oracle.models.world_record import WorldRecord
from isekai_oracle.services import run_service
from isekai_oracle.tests.helpers.logs import (
    capture_logs,
    logged_extra_fields,
    logged_named,
    logged_number,
    logged_text,
)
from isekai_oracle.tests.helpers.run_records import CORE_FACTS, fold_facts, rich_facts
from isekai_oracle.tests.integration.support.failures import (
    FAILED_FIELDS,
    UNREADABLE_RECORD,
    AsyncStep,
    assert_failed_once,
    poisoned,
    raising,
    raising_store,
)
from isekai_oracle.tests.integration.support.runs import (
    KILLER,
    die,
    run_ended_payload,
    run_row,
    seed_run,
    touched_record,
)
from isekai_oracle.tests.integration.support.wheel import (
    commit_world_record,
    turn_and_commit,
    unique_world,
    world_record_row,
)

WORLD = settings.world_id
RUN = "run:wiped"
FLOOR = 12
FLOORS = range(14)
MINTED_FIELDS = {"world", "run", "rotation", "floor", "facts"}
SKILL_KEYS = {"skill", "skills", "skill_id", "effect", "effects", "proficiency", "motif", "build"}
SENTINEL = "SENTINEL-not-a-mapping"


def _tails(depth: int) -> set[str]:
    boss = (depth - 1) // curves.BOSS_FLOOR_INTERVAL * curves.BOSS_FLOOR_INTERVAL
    return {
        f"who reached floor {depth}",
        f"who got as far as floor {depth}",
        f"who went as deep as floor {depth}",
        f"who got past the boss of floor {boss}",
        f"who cleared floor {boss}",
    }


def _assert_named_from_the_record(name: str, depth: int) -> None:
    head, _, tail = name.partition(lost_module.EPITHET_SEPARATOR)
    assert head in rumors.NAMES
    assert tail in _tails(depth)
    assert name in lost_module.name_options(head, depth, None)


async def _stored_lost(session_maker: async_sessionmaker[AsyncSession], world: str = WORLD) -> StoredLost | None:
    row = await world_record_row(session_maker, world)
    if row is None or row.lost is None:
        return None
    return lost_module.load_lost(row.lost)


async def _generate(session: AsyncSession, floor: int, world: str = WORLD) -> Floor:
    return await floor_service.generate_floor(session, world, floor, floor_service.seed_for_world(world))


async def _lost_on(session: AsyncSession, world: str = WORLD) -> list[tuple[int, Persona]]:
    """Generate floors 0 to 13 of ``world``'s current rotation and return every lost persona, with her floor."""
    found: list[tuple[int, Persona]] = []
    for floor in FLOORS:
        document = await _generate(session, floor, world)
        found += [(floor, persona) for persona in document.personas if persona.kind == "lost"]
    return found


class TestAnAdmittingTurn:
    async def test_it_yields_exactly_one_lost_persona_named_from_the_record_with_no_skill_or_effect(
        self, session: AsyncSession, session_maker: async_sessionmaker[AsyncSession]
    ) -> None:
        with capture_logs(turn.LOGGER, logging.INFO) as records:
            await die(session, RUN, record=fold_facts(rich_facts(FLOOR)), deepest_floor=FLOOR)

        stored = await _stored_lost(session_maker)
        assert stored is not None
        assert (stored.rotation, stored.floor, stored.facts) == (1, FLOOR, curves.lost_fact_count(FLOOR))
        assert await turn.stored_lost(session, WORLD, 1, FLOOR) == stored
        _assert_named_from_the_record(stored.name, FLOOR)
        [(floor, her)] = await _lost_on(session)
        assert floor == FLOOR
        assert her.name == stored.name
        assert len(her.rumors) == stored.facts
        assert not set(her.model_dump(mode="json")) & SKILL_KEYS
        [minted] = logged_named(records, "world_lost_minted")
        assert minted.levelno == logging.INFO
        assert logged_extra_fields(minted) == MINTED_FIELDS
        assert logged_text(minted, "world") == WORLD
        assert logged_text(minted, "run") == RUN
        assert (logged_number(minted, "rotation"), logged_number(minted, "floor")) == (1, FLOOR)
        assert logged_number(minted, "facts") == stored.facts
        assert logged_named(records, "world_lost_failed") == []

    async def test_an_empty_record_admitted_by_the_column_alone_still_returns_her(
        self, session: AsyncSession, session_maker: async_sessionmaker[AsyncSession]
    ) -> None:
        await die(session, RUN, deepest_floor=FLOOR)

        stored = await _stored_lost(session_maker)
        assert stored is not None
        _assert_named_from_the_record(stored.name, FLOOR)
        [(floor, her)] = await _lost_on(session)
        assert floor == FLOOR
        assert her.name == stored.name
        assert her.rumors == []

    async def test_the_outcome_carries_what_was_stored(
        self, session: AsyncSession, session_maker: async_sessionmaker[AsyncSession]
    ) -> None:
        world = unique_world("lost")
        await seed_run(
            session,
            RUN,
            [KILLER],
            world=world,
            record=fold_facts(rich_facts(FLOOR)),
            deepest_floor=FLOOR,
            reason=RunReason.DEATH,
            ended_at=datetime.now(UTC),
        )

        outcome = await turn.turn_world(session, world, source=turn.SOURCE_RUN_ENDED, run=RUN)
        await session.commit()

        assert outcome.lost is not None
        assert outcome.lost == await _stored_lost(session_maker, world)

    @pytest.mark.usefixtures("real_persona_allotment")
    async def test_the_lost_is_additional_to_the_adventurer_budget(self, session: AsyncSession) -> None:
        world = unique_world("lost")
        await touched_record(session, FLOOR, world=world, extra_facts=rich_facts(FLOOR))
        seed = floor_service.seed_for_rotation(floor_service.seed_for_world(world), 1)

        lost_floors = []
        for decade in (0, 1):
            expected = curves.persona_floors(seed, 1, decade)
            first = decade * curves.DECADE_FLOORS
            for floor in range(first, first + curves.DECADE_FLOORS):
                document = await _generate(session, floor, world)
                adventurers = [persona for persona in document.personas if persona.kind != "lost"]
                lost_floors += [floor for persona in document.personas if persona.kind == "lost"]
                assert len(adventurers) == int(floor in expected), floor
            assert len(expected) <= curves.PERSONAS_PER_DECADE_MAX
            assert curves.kin_headroom(seed, 1, decade, admitted=True) == curves.PERSONAS_PER_DECADE_MAX - len(
                expected
            )
        assert lost_floors == [FLOOR]

    async def test_she_lands_only_on_her_floor_and_never_edits_a_stored_floor(
        self, session: AsyncSession, session_maker: async_sessionmaker[AsyncSession]
    ) -> None:
        await floor_service.generate_floor(
            session, WORLD, FLOOR, floor_service.seed_for_world(WORLD), floor_service.GenerationOptions(rotation=1)
        )
        await session.commit()
        before = await read_record(session, WORLD, FLOOR, 1)
        assert before is not None
        stored_before = before.document
        assert not [persona for persona in stored_before["personas"] if persona.get("kind") == "lost"]

        await die(session, RUN, record=fold_facts(rich_facts(FLOOR)), deepest_floor=FLOOR)

        after = await read_record(session, WORLD, FLOOR, 1)
        assert after is not None
        await session.refresh(after)
        assert after.document == stored_before
        stored = await _stored_lost(session_maker)
        assert stored is not None
        assert (stored.rotation, stored.floor) == (1, FLOOR)
        assert await _lost_on(session) == []

    async def test_generating_her_floor_twice_returns_the_same_document(self, session: AsyncSession) -> None:
        await die(session, RUN, record=fold_facts(rich_facts(FLOOR)), deepest_floor=FLOOR)

        first = await _generate(session, FLOOR)
        second = await _generate(session, FLOOR)

        assert first == second
        assert [persona.kind for persona in first.personas].count("lost") == 1

    @pytest.mark.usefixtures("spawn_attributes_on")
    async def test_with_the_producer_gate_on_she_carries_a_block_keyed_on_her_id(self, session: AsyncSession) -> None:
        await die(session, RUN, record=fold_facts(rich_facts(FLOOR)), deepest_floor=FLOOR)

        document = await _generate(session, FLOOR)

        [her] = [persona for persona in document.personas if persona.kind == "lost"]
        seed = floor_service.seed_for_rotation(floor_service.seed_for_world(WORLD), 1)
        assert her.attributes == stat_block.persona_fields(seed, FLOOR, her.id, her.archetype)["attributes"]
        [spawn] = [spawn for spawn in document.spawns if spawn.persona_id == her.id]
        assert spawn.attributes == her.attributes


class TestResetReuse:
    """``reset_world`` keeps every floor (D-FLOOR) and clears the descriptor: the documented caveat."""

    async def _reset(self, session_maker: async_sessionmaker[AsyncSession]) -> None:
        async with session_maker() as resetter:
            await turn.reset_world(resetter, WORLD)
            await resetter.commit()

    async def test_a_second_life_reaching_another_floor_leaves_two_in_rotation_one(
        self, session: AsyncSession, session_maker: async_sessionmaker[AsyncSession]
    ) -> None:
        await die(session, "run:first", record=fold_facts(rich_facts(FLOOR)), deepest_floor=FLOOR)
        first = await _generate(session, FLOOR)
        await self._reset(session_maker)
        assert await _stored_lost(session_maker) is None

        await die(session, "run:second", record=fold_facts(rich_facts(13)), deepest_floor=13)

        found = await _lost_on(session)
        assert [floor for floor, _ in found] == [FLOOR, 13]
        assert found[0][1] == next(persona for persona in first.personas if persona.kind == "lost")

    async def test_a_second_life_reaching_the_same_floor_places_no_second_one(
        self, session: AsyncSession, session_maker: async_sessionmaker[AsyncSession]
    ) -> None:
        await die(session, "run:first", record=fold_facts(rich_facts(FLOOR)), deepest_floor=FLOOR)
        first = await _generate(session, FLOOR)
        await self._reset(session_maker)

        await die(session, "run:second", record=fold_facts(rich_facts(FLOOR)), deepest_floor=FLOOR)

        assert await _generate(session, FLOOR) == first
        assert len(await _lost_on(session)) == 1

    async def test_a_reset_clears_the_descriptor_so_no_ghost_is_placed(
        self, session: AsyncSession, session_maker: async_sessionmaker[AsyncSession]
    ) -> None:
        await die(session, "run:first", record=fold_facts(rich_facts(FLOOR)), deepest_floor=FLOOR)
        await self._reset(session_maker)

        assert await turn_and_commit(session_maker, WORLD) == 1

        assert await _stored_lost(session_maker) is None
        assert await _lost_on(session) == []


class TestFactsGrowWithDepth:
    async def test_a_deeper_run_carries_at_least_as_many_facts_up_to_the_clamp(self, session: AsyncSession) -> None:
        """Pinned for ``StoredLost.facts`` and ``rich_facts`` runs only.

        A real record with few events on her floor carries fewer facts whatever its depth, by design.
        """
        depths = [11, 12, 15, 16, 20, 21, 26, 31, 45]
        carried: list[int] = []
        facts: list[int] = []
        for depth in depths:
            world = unique_world("lost")
            await touched_record(session, depth, world=world, extra_facts=rich_facts(depth))
            stored = await turn.stored_lost(session, world, 1, depth)
            assert stored is not None
            facts.append(stored.facts)
            [her] = [
                persona for persona in (await _generate(session, depth, world)).personas if persona.kind == "lost"
            ]
            carried.append(len(her.rumors))
            assert len(her.rumors) == min(curves.lost_fact_count(depth), curves.LOST_FACTS_MAX), depth

        assert carried == sorted(carried)
        assert facts == sorted(facts)
        assert carried[-2:] == [curves.LOST_FACTS_MAX, curves.LOST_FACTS_MAX]


TurnedBy = Callable[[AsyncSession, async_sessionmaker[AsyncSession]], Awaitable[None]]


async def _died_at_ten(session: AsyncSession, _: async_sessionmaker[AsyncSession]) -> None:
    await die(session, RUN, record=fold_facts(rich_facts(10)), deepest_floor=10)


async def _died_at_three(session: AsyncSession, _: async_sessionmaker[AsyncSession]) -> None:
    await die(session, RUN, deepest_floor=3)


async def _no_run_row(session: AsyncSession, _: async_sessionmaker[AsyncSession]) -> None:
    await turn.turn_world(session, WORLD, source=turn.SOURCE_RUN_ENDED, run="run:never-seeded")
    await session.commit()


async def _command_turn(_: AsyncSession, session_maker: async_sessionmaker[AsyncSession]) -> None:
    await turn_and_commit(session_maker, WORLD)


async def _returned(session: AsyncSession, _: async_sessionmaker[AsyncSession]) -> None:
    await seed_run(session, RUN, [KILLER], record=fold_facts(rich_facts(FLOOR)))
    await run_service.close_run(session, WORLD, run_ended_payload(RUN, reason="returned", deepest_floor=FLOOR))


class TestNonAdmittingTurns:
    @pytest.mark.parametrize(
        "turned_by",
        [_died_at_ten, _died_at_three, _no_run_row, _command_turn, _returned],
        ids=["died-at-ten", "died-at-three", "no-run-row", "command", "returned"],
    )
    async def test_no_lost_is_minted_or_placed(
        self, session: AsyncSession, session_maker: async_sessionmaker[AsyncSession], turned_by: TurnedBy
    ) -> None:
        with capture_logs(turn.LOGGER, logging.INFO) as records:
            await turned_by(session, session_maker)

        assert await _stored_lost(session_maker) is None
        assert await turn.stored_lost(session, WORLD, 1, FLOOR) is None
        assert logged_named(records, "world_lost_minted") == []
        assert logged_named(records, "world_lost_failed") == []
        assert await _lost_on(session) == []

    async def test_rotation_zero_holds_none(self, session: AsyncSession) -> None:
        document = await _generate(session, 0)

        assert not [persona for persona in document.personas if persona.kind == "lost"]
        assert await turn.stored_lost(session, WORLD, 0, 0) is None

    async def test_rotation_zero_never_reads_the_column(
        self, session: AsyncSession, session_maker: async_sessionmaker[AsyncSession]
    ) -> None:
        """Even a descriptor tagged rotation 0 (no turn writes one) places no one on a rotation-zero floor."""
        ghost = StoredLost(rotation=0, floor=0, name="Vess, who reached floor 0", facts=1)
        await commit_world_record(session_maker, WORLD, rotation=0)
        await session.execute(
            update(WorldRecord).where(col(WorldRecord.world) == WORLD).values(lost=lost_module.dump_lost(ghost))
        )
        await session.commit()

        assert await turn.stored_lost(session, WORLD, 0, 0) is None
        document = await _generate(session, 0)
        assert not [persona for persona in document.personas if persona.kind == "lost"]

    async def test_a_descriptor_for_an_earlier_rotation_is_inert(
        self, session: AsyncSession, session_maker: async_sessionmaker[AsyncSession]
    ) -> None:
        """A command turn after an admitting death leaves her tagged rotation 1; rotation 2 never places her."""
        await die(session, RUN, record=fold_facts(rich_facts(FLOOR)), deepest_floor=FLOOR)
        assert await turn_and_commit(session_maker, WORLD) == 2

        stored = await _stored_lost(session_maker)
        assert stored is not None
        assert stored.rotation == 1
        assert await turn.stored_lost(session, WORLD, 2, FLOOR) is None
        assert await _lost_on(session) == []


async def _assert_close_committed(session: AsyncSession, session_maker: async_sessionmaker[AsyncSession]) -> None:
    row = await world_record_row(session_maker, WORLD)
    assert row is not None
    assert (row.rotation, row.turning, row.lost) == (1, False, None)
    run = await run_row(session_maker, RUN)
    assert run is not None
    assert run.ended_at is not None
    previous = await turn.previous_run(session, WORLD, 1)
    assert previous is not None
    assert previous.run_id == RUN
    assert await read_record(session, WORLD, 0, 1) is not None


class TestAFailedMintNeverCostsTheClose:
    @pytest.mark.parametrize("target", ["mint", "_store_lost", "poison:_read_turning_run", "poison:_store_lost"])
    async def test_a_failure_logs_one_line_and_the_close_the_turn_and_the_answer_commit(
        self,
        session: AsyncSession,
        session_maker: async_sessionmaker[AsyncSession],
        monkeypatch: pytest.MonkeyPatch,
        target: str,
    ) -> None:
        if target == "mint":
            monkeypatch.setattr(lost_module, "mint", raising)
        elif target == "_store_lost":
            monkeypatch.setattr(turn, "_store_lost", raising_store)
        else:
            name = target.removeprefix("poison:")
            original: AsyncStep = getattr(turn, name)
            monkeypatch.setattr(turn, name, poisoned(original))

        with capture_logs(turn.LOGGER, logging.INFO) as records:
            await die(session, RUN, record=fold_facts([*rich_facts(FLOOR), *CORE_FACTS]), deepest_floor=FLOOR)

        failed = assert_failed_once(
            records, failed="world_lost_failed", stored="world_lost_minted", world=WORLD, run=RUN
        )
        assert failed.exc_info is not None
        if target.startswith("poison:"):
            assert isinstance(failed.exc_info[1], DBAPIError)
        assert logged_text(failed, "error_type") == type(failed.exc_info[1]).__name__
        assert logged_named(records, "world_answer_failed") == []
        await _assert_close_committed(session, session_maker)
        answer = Answer.model_validate(
            {"op": "answer", "verb": "strike", "attribute": "con", "strength": 2, "damage_type": "shock"}
        )
        assert await turn.stored_moves(session, WORLD, 1) == (answer,)
        audits = (
            (
                await session.execute(
                    select(ActivityLog).where(col(ActivityLog.resource_type) == turn.ANSWER_SETTLEMENT_RESOURCE_TYPE)
                )
            )
            .scalars()
            .all()
        )
        assert len(audits) == 1
        assert await _lost_on(session) == []


class TestAWriteThatDoesNotLand:
    async def test_a_compare_and_set_that_finds_no_row_stores_and_logs_nothing(
        self, session: AsyncSession, session_maker: async_sessionmaker[AsyncSession], monkeypatch: pytest.MonkeyPatch
    ) -> None:
        """Unreachable under the row lock ``turn_world``'s raise holds, and read as nothing stored if it ever were."""

        async def not_landed(*_args: object) -> bool:
            return False

        monkeypatch.setattr(turn, "_store_lost", not_landed)

        with capture_logs(turn.LOGGER, logging.INFO) as records:
            await die(session, RUN, record=fold_facts(rich_facts(FLOOR)), deepest_floor=FLOOR)

        assert await _stored_lost(session_maker) is None
        assert logged_named(records, "world_lost_minted") == []
        assert logged_named(records, "world_lost_failed") == []

    async def test_a_turn_with_no_run_reads_no_turning_run(self, session: AsyncSession) -> None:
        assert await turn._read_turning_run(session, turn.TurnOutcome(world=WORLD, previous=0, rotation=1)) is None


def _formatted(record: logging.LogRecord) -> str:
    text = logging.Formatter().format(record) + record.getMessage() + str(record.__dict__)
    if record.exc_info is not None and record.exc_info[0] is not None:
        text += "".join(traceback.format_exception(*record.exc_info))
    return text


class TestAnUnreadableRecord:
    @pytest.mark.parametrize("deepest_floor", [3, FLOOR])
    async def test_it_logs_one_failure_at_any_depth_and_mints_nothing(
        self, session: AsyncSession, session_maker: async_sessionmaker[AsyncSession], deepest_floor: int
    ) -> None:
        """The record may be what proves the depth, so an unreadable one is a logged failure even below floor 11."""
        with capture_logs(turn.LOGGER, logging.INFO) as records:
            await seed_run(session, RUN, [KILLER], record=UNREADABLE_RECORD)
            await run_service.close_run(session, WORLD, run_ended_payload(RUN, deepest_floor=deepest_floor))

        [failed] = logged_named(records, "world_lost_failed")
        assert logged_text(failed, "error_type") == "UnreadableRunRecordError"
        assert logged_extra_fields(failed) == FAILED_FIELDS
        assert logged_named(records, "world_lost_minted") == []
        for record in records:
            assert SENTINEL not in _formatted(record), record.getMessage()
        row = await world_record_row(session_maker, WORLD)
        assert row is not None
        assert (row.rotation, row.turning, row.lost) == (1, False, None)
        run = await run_row(session_maker, RUN)
        assert run is not None
        assert run.ended_at is not None
        assert await _lost_on(session) == []


async def test_world_lost_unreadable_serves_the_floor(session: AsyncSession) -> None:
    world = unique_world("lost")
    await touched_record(session, FLOOR, world=world, extra_facts=rich_facts(FLOOR))
    await session.execute(update(WorldRecord).where(col(WorldRecord.world) == world).values(lost=SENTINEL))
    await session.commit()

    with capture_logs(turn.LOGGER, logging.INFO) as records:
        document = await _generate(session, FLOOR, world)

    assert not [persona for persona in document.personas if persona.kind == "lost"]
    [unreadable] = logged_named(records, "world_lost_unreadable")
    assert unreadable.levelno == logging.WARNING
    assert logged_extra_fields(unreadable) == {"world", "rotation", "floor", "error_count"}
    assert isinstance(unreadable.__dict__["error_count"], int)
    assert (logged_number(unreadable, "rotation"), logged_number(unreadable, "floor")) == (1, FLOOR)
    assert SENTINEL not in _formatted(unreadable)
