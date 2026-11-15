"""A rotation's floors remember the run that turned the wheel to it, against Postgres.

RFC 0010 D-MEMORY. From
rotation one, ``generate_floor`` reads the previous run through
``turn.previous_run`` on a cache miss; rotation zero never reads it. Since
RFC 0019 A3 (D-RUMORCARRY as proposed) the record's rumors are minted only on
the floor that carries the lost persona, a run that cleared floor 10 turning
the wheel, and only she holds them. Every case goes through the real close: a
``death`` turns the wheel and builds the new rotation's floor 0 after its
commit (``run_service._open_floor_zero``), and later floors are generated
under the rotation they belong to.
"""

from __future__ import annotations

import json
import re
from typing import NoReturn

import pytest
from sqlalchemy import delete
from sqlalchemy.ext.asyncio import AsyncSession, async_sessionmaker
from sqlmodel import col

from isekai_oracle.contract.common import RumorAbout, Verb
from isekai_oracle.contract.floor import Floor
from isekai_oracle.core.config import settings
from isekai_oracle.domain.run_record import Fact, PersonaKilled, RiteGranted, RunRecord, VerbUsed
from isekai_oracle.floors import turn
from isekai_oracle.floors.document import build_floor_document
from isekai_oracle.floors.service import (
    GenerationOptions,
    default_persona_source,
    generate_floor,
    seed_for_rotation,
    seed_for_world,
)
from isekai_oracle.models.floor import FloorRecord
from isekai_oracle.models.invention_job import JobStatus
from isekai_oracle.services import run_service
from isekai_oracle.tests.helpers.invention import floor_name_jobs, generation_jobs_for
from isekai_oracle.tests.helpers.run_records import fold_facts
from isekai_oracle.tests.integration.support.floors import floor_row
from isekai_oracle.tests.integration.support.runs import KILLER, die, run_ended_payload, seed_run
from isekai_oracle.tests.integration.support.wheel import turn_and_commit

RITE = "Answering Step"
DEEP = 21
"""A deep enough run to admit its rotation and give the lost three facts: the death, the Rite, the depth."""
DEPTH_RUMOR = f"The last descender got as far as floor {DEEP}"
RITE_RUMOR = f"The ones below named the last descender {RITE}"
DEATH_FLOOR = 4
UNTOUCHED_FLOOR = 7
"""Deeper than ``_wipe`` ever went, so its record has no entry for it."""
OTHER_WORLD = "another-world"
ACTOR_ID = re.compile(r"(player|npc|enemy|persona):")


def _wipe(killer: str = "Old Tam", rite: str = RITE, *, deepest: int = DEATH_FLOOR) -> RunRecord:
    """A run that reached floor ``deepest``, was named a Rite, and saw Mara fall on its deepest floor."""
    facts: list[Fact] = [VerbUsed(floor=floor, verb=Verb.PERSUADE, break_state=None) for floor in range(deepest + 1)]
    facts += [
        PersonaKilled(floor=deepest, persona_id=f"persona:{deepest}:0", name="Mara", killer=killer),
        RiteGranted(skill_id="skill:answering-step", name=rite, motif="dodge_then_strike"),
    ]
    return fold_facts(facts)


async def _stored(session: AsyncSession, floor: int, rotation: int) -> Floor:
    row = await floor_row(session, settings.world_id, floor, rotation)
    assert row is not None
    return Floor.model_validate(row.document)


async def _forget(session: AsyncSession, floor: int, rotation: int) -> None:
    """Delete one stored floor, so the next ``generate_floor`` builds it again from scratch."""
    await session.execute(
        delete(FloorRecord).where(
            col(FloorRecord.world) == settings.world_id,
            col(FloorRecord.rotation) == rotation,
            col(FloorRecord.floor) == floor,
        )
    )
    await session.commit()


async def _remembered(session: AsyncSession, floor: int, rotation: int = 1) -> Floor:
    await _forget(session, floor, rotation)
    world = settings.world_id
    return await generate_floor(session, world, floor, seed_for_world(world), GenerationOptions(rotation=rotation))


def _player_texts(document: Floor) -> list[str]:
    return [rumor.text for rumor in document.rumors if rumor.about is RumorAbout.PLAYER]


def _dump(document: Floor) -> str:
    return json.dumps(document.model_dump(mode="json"), sort_keys=True, separators=(",", ":"))


class TestRotationZeroAndCommandTurns:
    async def test_a_rotation_zero_floor_never_reads_the_record(
        self, session: AsyncSession, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        async def refuse(*_args: object, **_kwargs: object) -> NoReturn:
            pytest.fail("rotation zero must never read the previous run")

        monkeypatch.setattr(turn, "previous_run", refuse)

        document = await generate_floor(session, settings.world_id, DEATH_FLOOR, seed_for_world(settings.world_id))

        assert document.rotation is None
        assert not _player_texts(document)

    async def test_floors_after_a_command_turn_carry_the_two_way_pool(
        self, session: AsyncSession, session_maker: async_sessionmaker[AsyncSession]
    ) -> None:
        world = settings.world_id
        rotation = await turn_and_commit(session_maker, world)

        document = await generate_floor(session, world, DEATH_FLOOR, seed_for_world(world))

        expected = build_floor_document(
            world, DEATH_FLOOR, seed_for_rotation(seed_for_world(world), rotation), default_persona_source(), rotation
        )
        assert document == expected
        assert not _player_texts(document)


class TestTheRecordReachesTheFloors:
    """RFC 0019 A3: the record's rumors stand on the lost persona's floor, held by her alone."""

    async def test_floor_zero_after_a_wipe_carries_no_record_rumor(self, session: AsyncSession) -> None:
        await die(session, record=_wipe(deepest=DEEP), deepest_floor=DEEP)

        document = await _remembered(session, 0)

        assert not _player_texts(document)
        assert not [persona for persona in document.personas if persona.kind == "lost"]

    async def test_the_lost_floor_carries_the_rite_depth_and_death_rumors_and_only_she_holds_them(
        self, session: AsyncSession
    ) -> None:
        await die(session, record=_wipe(deepest=DEEP), deepest_floor=DEEP)
        await _remembered(session, DEEP)

        stored = await _stored(session, DEEP, 1)
        texts = _player_texts(stored)
        player_ids = {rumor.id for rumor in stored.rumors if rumor.about is RumorAbout.PLAYER}
        [her] = [persona for persona in stored.personas if persona.kind == "lost"]

        assert stored.rotation == 1
        assert DEPTH_RUMOR in texts
        assert RITE_RUMOR in texts
        assert not any(ACTOR_ID.search(text) for text in texts)
        assert all(rumor.subject == "player" for rumor in stored.rumors if rumor.about is RumorAbout.PLAYER)
        assert set(her.rumors) == player_ids
        for persona in stored.personas:
            assert persona is her or not player_ids & set(persona.rumors)

    @pytest.mark.parametrize(
        ("killer", "text"),
        [
            ("Old Tam", f"Mara died on floor {DEEP}, and Old Tam is blamed"),
            ("player", f"Mara died on floor {DEEP}, and nobody has said who"),
            ("enemy", f"Mara died on floor {DEEP}"),
        ],
        ids=["persona", "player", "enemy"],
    )
    async def test_a_floor_where_a_persona_died_names_them_and_the_killer(
        self, session: AsyncSession, killer: str, text: str
    ) -> None:
        await die(session, record=_wipe(killer=killer, deepest=DEEP), deepest_floor=DEEP)

        document = await _remembered(session, DEEP)

        assert text in _player_texts(document)
        assert text in _player_texts(await _stored(session, DEEP, 1))

    async def test_a_floor_below_the_lost_carries_no_record_rumor(self, session: AsyncSession) -> None:
        await die(session, record=_wipe(deepest=DEEP), deepest_floor=DEEP)

        document = await _remembered(session, DEEP - 1)

        assert not _player_texts(document)


class TestTheRecordNamesTheFloors:
    """RFC 0010 A3, through the real close: a floor the wipe touched is queued for a name, from floor 0 on."""

    async def test_with_the_gate_on_the_closes_floor_zero_is_queued_for_a_name(
        self, session: AsyncSession, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        monkeypatch.setattr(settings, "oracle_model_mode", "live")

        await die(session, record=_wipe(), deepest_floor=4)

        floor_zero = await _stored(session, 0, 1)
        [job] = floor_name_jobs(await generation_jobs_for(session, settings.world_id))
        assert (job.subject, job.floor, job.rotation, job.status) == (floor_zero.id, 0, 1, JobStatus.QUEUED)

    async def test_a_floor_the_wipe_never_touched_is_not_queued_for_a_name(
        self, session: AsyncSession, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        monkeypatch.setattr(settings, "oracle_model_mode", "live")
        await die(session, record=_wipe(), deepest_floor=4)

        await generate_floor(
            session, settings.world_id, UNTOUCHED_FLOOR, seed_for_world(settings.world_id), GenerationOptions()
        )

        jobs = await generation_jobs_for(session, settings.world_id)
        assert [job.floor for job in floor_name_jobs(jobs)] == [0]
        assert any(job.floor == UNTOUCHED_FLOOR for job in jobs), "the gate was on, so its persona jobs were queued"

    async def test_with_the_gate_left_at_recorded_no_name_is_queued(self, session: AsyncSession) -> None:
        await die(session, record=_wipe(), deepest_floor=4)

        assert await _stored(session, 0, 1) is not None
        assert await generation_jobs_for(session, settings.world_id) == []


class TestEveryWorldReadsItsRecord:
    async def test_a_world_other_than_the_serving_one_reads_a_non_empty_record_from_rotation_one(
        self, session: AsyncSession
    ) -> None:
        assert settings.world_id != OTHER_WORLD
        await seed_run(session, "run:elsewhere", [KILLER], world=OTHER_WORLD, record=_wipe(deepest=DEEP))
        await run_service.close_run(session, OTHER_WORLD, run_ended_payload("run:elsewhere", deepest_floor=DEEP))

        document = await generate_floor(
            session, OTHER_WORLD, DEEP, seed_for_world(OTHER_WORLD), GenerationOptions(rotation=1)
        )

        texts = _player_texts(document)
        assert DEPTH_RUMOR in texts
        assert RITE_RUMOR in texts


class TestDeterminism:
    async def test_deleting_and_regenerating_the_floor_yields_a_byte_identical_document(
        self, session: AsyncSession
    ) -> None:
        world = settings.world_id
        await die(session, record=_wipe(deepest=DEEP), deepest_floor=DEEP)
        first = await _remembered(session, DEEP)

        await _forget(session, DEEP, 1)
        again = await generate_floor(session, world, DEEP, seed_for_world(world), GenerationOptions(rotation=1))

        assert _player_texts(first)
        assert _dump(again) == _dump(first)

    async def test_a_replayed_close_does_not_change_the_pool(self, session: AsyncSession) -> None:
        """Deferred Premise 1: a replayed close neither turns again nor reaches the closed run's record."""
        world = settings.world_id
        await die(session, record=_wipe(deepest=DEEP), deepest_floor=DEEP)
        floor_zero = _dump(await _stored(session, 0, 1))
        first = await _remembered(session, DEEP)

        await run_service.close_run(session, world, run_ended_payload("run:wiped", deepest_floor=DEEP))
        await _forget(session, DEEP, 1)
        again = await _remembered(session, DEEP)

        assert await turn.current_rotation(session, world) == 1
        assert _dump(await _stored(session, 0, 1)) == floor_zero
        assert _dump(again) == _dump(first)

    async def test_a_later_wipe_supersedes_the_lost_and_the_old_rotation_mints_no_record_rumor(
        self, session: AsyncSession
    ) -> None:
        """The lost slot is one per world, tagged with its rotation, so a later wipe supersedes it.

        Generation reads the previous run of the document's own rotation, never the newest run's, so
        the second run's Rite reaches no rotation-1 floor either.
        """
        world = settings.world_id
        await die(session, "run:first", record=_wipe(rite="First Step", deepest=DEEP), deepest_floor=DEEP)
        await die(session, "run:second", record=_wipe(rite="Second Step", deepest=DEEP), deepest_floor=DEEP)

        document = await generate_floor(session, world, DEEP, seed_for_world(world), GenerationOptions(rotation=1))

        assert not _player_texts(document)
        assert not any("Second Step" in rumor.text for rumor in document.rumors)
