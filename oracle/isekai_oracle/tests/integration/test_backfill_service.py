"""A dead persona is replaced by one that names the death (RFC 0001 C4, R3/R5).

The job table, the claim/terminal compare-and-swap and the floor write are all
rows, so none of this can live in ``tests/unit``. The model is never live
(D-LLM): every capture is played by a stub or read off disk by prompt hash,
exactly as the invention pipeline's own are.
"""

from __future__ import annotations

import asyncio
import json
import logging
import re
from collections.abc import Callable
from typing import Any
from uuid import UUID, uuid4

import pytest
from sqlalchemy import func, select
from sqlalchemy.ext.asyncio import AsyncSession, async_sessionmaker
from sqlmodel import col

from isekai_oracle.contract.common import RoomKind
from isekai_oracle.contract.floor import Floor, Persona
from isekai_oracle.core.config import AUX_JOB_BOUND_ERROR_KEY, settings
from isekai_oracle.core.logging import get_logging_context
from isekai_oracle.floors import personas as persona_builder
from isekai_oracle.floors import turn
from isekai_oracle.floors import writers as floor_writers
from isekai_oracle.floors.fill import read_floor
from isekai_oracle.floors.service import generate_floor, seed_for_world
from isekai_oracle.invention import service as invention_service
from isekai_oracle.invention.messages import prompt_messages
from isekai_oracle.invention.prompt import STAIR_RECORD_HEADING, BackfillPromptInput, build_backfill_prompt
from isekai_oracle.models.backfill_job import BackfillJob
from isekai_oracle.models.floor import FloorRecord
from isekai_oracle.models.invention_job import JobStatus
from isekai_oracle.models.model_call import ModelCallKind, ModelCallOutcome
from isekai_oracle.motifs.run_summary import floor_section
from isekai_oracle.services import backfill_service, job_runner, link_service
from isekai_oracle.tests.helpers.invention import (
    DRAIN_TIMEOUT_S,
    GATE_TIMEOUT_S,
    HELD_BOUND_S,
    QUEUED_BOUND_S,
    WORLD_FLAVOR,
    GatedClient,
    StubClient,
    _wait_until,
    assert_both_slots_are_free,
    assert_one_aux_bound_audit,
    aux_transition_rows,
    hold_both_slots,
    model_calls_for,
    prompt_system_and_user,
    release_and_drain,
)
from isekai_oracle.tests.helpers.logs import capture_logs, extra_log_fields, logged_events, logged_number, logged_text
from isekai_oracle.tests.integration.support.floors import LegacyFloorFactory, _stored_document
from isekai_oracle.tests.integration.support.invention import persona_response
from isekai_oracle.tests.integration.support.runs import FLOOR, KILLER, T_MS, death, touched_record
from isekai_oracle.tests.integration.support.wheel import turn_and_commit

WORLD = "backfill-world"


async def _floor_with_personas(session: AsyncSession, world: str) -> Floor:
    return await generate_floor(session, world, FLOOR, seed_for_world(world))


async def _reload(session: AsyncSession, job_id: UUID) -> BackfillJob:
    session.expire_all()
    job: BackfillJob | None = await session.get(BackfillJob, job_id)
    assert job is not None
    return job


async def _job_count(session: AsyncSession, world: str) -> int:
    result = await session.execute(
        select(func.count()).select_from(BackfillJob).where(col(BackfillJob.world) == world)
    )
    return int(result.scalar_one())


def _persona(document: Floor, persona_id: str) -> Persona | None:
    return next((persona for persona in document.personas if persona.id == persona_id), None)


class TestScheduleBackfill:
    @pytest.mark.asyncio
    async def test_it_enqueues_a_queued_row_naming_the_dead_persona(self, session: AsyncSession) -> None:
        world = f"{WORLD}-{uuid4().hex[:8]}"
        document = await _floor_with_personas(session, world)
        dead = document.personas[0]

        job_id = await backfill_service.schedule_backfill(session, world, death(f"npc:{dead.id}"))

        assert job_id is not None
        job = await _reload(session, job_id)
        assert job.status == JobStatus.QUEUED
        assert job.world == world
        assert job.floor == FLOOR
        assert job.dead_persona_id == dead.id
        assert job.dead_actor == f"npc:{dead.id}"
        assert job.killer == KILLER
        assert job.t_ms == T_MS

    @pytest.mark.asyncio
    async def test_an_anonymous_npc_enqueues_nothing(self, session: AsyncSession) -> None:
        """Nothing to replace: an anonymous body was never a persona (``persona_id_from_actor``)."""
        world = f"{WORLD}-{uuid4().hex[:8]}"
        await _floor_with_personas(session, world)

        job_id = await backfill_service.schedule_backfill(session, world, death("npc:room:0:1"))

        assert job_id is None
        assert await _job_count(session, world) == 0

    @pytest.mark.asyncio
    async def test_a_player_death_enqueues_nothing(self, session: AsyncSession) -> None:
        world = f"{WORLD}-{uuid4().hex[:8]}"
        await _floor_with_personas(session, world)

        assert await backfill_service.schedule_backfill(session, world, death("player:1")) is None


class TestRunBackfillJob:
    @pytest.mark.asyncio
    async def test_the_replacement_text_names_the_persona_that_died(
        self, session: AsyncSession, serve_persona: Callable[..., StubClient]
    ) -> None:
        world = f"{WORLD}-{uuid4().hex[:8]}"
        document = await _floor_with_personas(session, world)
        dead = document.personas[0]
        serve_persona(
            backfill_service, persona_response(f"They still speak of {dead.name}, and of who put them down.")
        )

        job_id = await backfill_service.schedule_backfill(session, world, death(f"npc:{dead.id}"))
        await backfill_service.drain_jobs()

        assert job_id is not None
        job = await _reload(session, job_id)
        assert job.status == JobStatus.GRANTED
        updated = await read_floor(session, world, FLOOR)
        assert updated is not None
        replacement = _persona(updated, str(job.new_persona_id))
        assert replacement is not None
        assert dead.name in replacement.text

    @pytest.mark.asyncio
    async def test_it_appends_one_persona_and_one_spawn(
        self, session: AsyncSession, serve_persona: Callable[..., StubClient]
    ) -> None:
        world = f"{WORLD}-{uuid4().hex[:8]}"
        document = await _floor_with_personas(session, world)
        dead = document.personas[0]
        before_personas = len(document.personas)
        before_spawns = len(document.spawns)
        serve_persona(backfill_service, persona_response(f"{dead.name} is gone; the lamps are mine now."))

        await backfill_service.schedule_backfill(session, world, death(f"npc:{dead.id}"))
        await backfill_service.drain_jobs()

        updated = await read_floor(session, world, FLOOR)
        assert updated is not None
        # One appended, none removed: the dead persona is retired in place.
        assert len(updated.personas) == before_personas + 1
        # One appended and the dead one's own spawn dropped, so the count holds.
        assert len(updated.spawns) == before_spawns

    @pytest.mark.asyncio
    async def test_it_retires_the_dead_persona_and_drops_its_spawn(
        self, session: AsyncSession, serve_persona: Callable[..., StubClient]
    ) -> None:
        world = f"{WORLD}-{uuid4().hex[:8]}"
        document = await _floor_with_personas(session, world)
        dead = document.personas[0]
        serve_persona(backfill_service, persona_response(f"{dead.name} is gone; the lamps are mine now."))

        await backfill_service.schedule_backfill(session, world, death(f"npc:{dead.id}"))
        await backfill_service.drain_jobs()

        updated = await read_floor(session, world, FLOOR)
        assert updated is not None
        retired = _persona(updated, dead.id)
        assert retired is not None
        assert retired.retired is True
        assert [spawn for spawn in updated.spawns if spawn.persona_id == dead.id] == []

    @pytest.mark.asyncio
    async def test_the_replacement_gets_a_spawn_of_its_own(
        self, session: AsyncSession, serve_persona: Callable[..., StubClient]
    ) -> None:
        world = f"{WORLD}-{uuid4().hex[:8]}"
        document = await _floor_with_personas(session, world)
        dead = document.personas[0]
        serve_persona(backfill_service, persona_response(f"{dead.name} left the door open."))

        job_id = await backfill_service.schedule_backfill(session, world, death(f"npc:{dead.id}"))
        await backfill_service.drain_jobs()

        assert job_id is not None
        new_persona_id = str((await _reload(session, job_id)).new_persona_id)
        updated = await read_floor(session, world, FLOOR)
        assert updated is not None
        assert [spawn.persona_id for spawn in updated.spawns].count(new_persona_id) == 1

    @pytest.mark.asyncio
    async def test_a_second_job_for_an_already_retired_persona_is_a_no_op(
        self, session: AsyncSession, serve_persona: Callable[..., StubClient]
    ) -> None:
        """Redrive idempotency: a crash after the floor write must not double-populate it."""
        world = f"{WORLD}-{uuid4().hex[:8]}"
        document = await _floor_with_personas(session, world)
        dead = document.personas[0]
        serve_persona(backfill_service, persona_response(f"{dead.name} is gone."))

        await backfill_service.schedule_backfill(session, world, death(f"npc:{dead.id}"))
        await backfill_service.drain_jobs()
        after_first = await read_floor(session, world, FLOOR)
        assert after_first is not None

        await backfill_service.schedule_backfill(session, world, death(f"npc:{dead.id}"))
        await backfill_service.drain_jobs()
        after_second = await read_floor(session, world, FLOOR)

        assert after_second is not None
        assert len(after_second.personas) == len(after_first.personas)
        assert len(after_second.spawns) == len(after_first.spawns)

    @pytest.mark.asyncio
    async def test_a_completed_job_marks_the_floor_due_for_a_refresh(
        self, session: AsyncSession, serve_persona: Callable[..., StubClient]
    ) -> None:
        """The delivery half: the game is told to re-fetch, or it never sees the replacement."""
        world = f"{WORLD}-{uuid4().hex[:8]}"
        document = await _floor_with_personas(session, world)
        dead = document.personas[0]
        serve_persona(backfill_service, persona_response(f"{dead.name} is gone."))

        await backfill_service.schedule_backfill(session, world, death(f"npc:{dead.id}"))
        await backfill_service.drain_jobs()

        assert FLOOR in link_service.refreshes_due()


class TestTerminalLogging:
    """Every terminal branch names its own event, mirroring ``invention/service.py``'s shape."""

    async def _run(self, session: AsyncSession, world: str, dead_id: str) -> list[logging.LogRecord]:
        with capture_logs(backfill_service.LOGGER, level=logging.INFO) as records:
            await backfill_service.schedule_backfill(session, world, death(f"npc:{dead_id}"))
            await backfill_service.drain_jobs()
        return records

    @pytest.mark.asyncio
    async def test_a_completed_job_logs_the_personas_it_swapped(
        self, session: AsyncSession, serve_persona: Callable[..., StubClient]
    ) -> None:
        world = f"{WORLD}-{uuid4().hex[:8]}"
        document = await _floor_with_personas(session, world)
        dead = document.personas[0]
        serve_persona(backfill_service, persona_response(f"{dead.name} is gone."))

        records = await self._run(session, world, dead.id)

        completed = next(r for r in records if r.getMessage() == "backfill_job_completed")
        assert logged_text(completed, "dead_persona_id") == dead.id
        assert logged_text(completed, "world") == world
        assert logged_number(completed, "floor") == FLOOR
        assert logged_text(completed, "new_persona_id") != dead.id
        assert logged_number(completed, "attempts") >= 1

    @pytest.mark.asyncio
    async def test_an_exhausted_retry_logs_the_last_transport_error(
        self,
        session: AsyncSession,
        serve_persona: Callable[..., StubClient],
        no_backoff: None,
    ) -> None:
        assert no_backoff is None
        world = f"{WORLD}-{uuid4().hex[:8]}"
        document = await _floor_with_personas(session, world)
        dead = document.personas[0]
        serve_persona(backfill_service, TimeoutError("the model never answered"))

        records = await self._run(session, world, dead.id)

        failed = next(r for r in records if r.getMessage() == "backfill_job_failed")
        assert "never answered" in logged_text(failed, "error")
        assert logged_text(failed, "dead_persona_id") == dead.id
        job = await self._only_job(session, world)
        assert (await _reload(session, job.id)).status == JobStatus.FAILED
        # #873: only the bound's failure is audited; a transport failure is not.
        assert await aux_transition_rows(session, job.id) == []

    @pytest.mark.asyncio
    async def test_an_unusable_reply_is_rejected_and_logged(
        self, session: AsyncSession, serve_persona: Callable[..., StubClient]
    ) -> None:
        """A malformed answer is not retried: asking again gets the same illegal answer."""
        world = f"{WORLD}-{uuid4().hex[:8]}"
        document = await _floor_with_personas(session, world)
        dead = document.personas[0]
        serve_persona(backfill_service, "I would rather not.")

        records = await self._run(session, world, dead.id)

        rejected = next(r for r in records if r.getMessage() == "backfill_job_rejected")
        assert logged_text(rejected, "reason") != ""
        assert (await self._only_job(session, world)).status == JobStatus.REJECTED

    @pytest.mark.asyncio
    async def test_the_floor_is_untouched_by_a_rejected_job(
        self, session: AsyncSession, serve_persona: Callable[..., StubClient]
    ) -> None:
        world = f"{WORLD}-{uuid4().hex[:8]}"
        document = await _floor_with_personas(session, world)
        dead = document.personas[0]
        serve_persona(backfill_service, "I would rather not.")

        await self._run(session, world, dead.id)

        updated = await read_floor(session, world, FLOOR)
        assert updated is not None
        assert len(updated.personas) == len(document.personas)
        retired = _persona(updated, dead.id)
        assert retired is not None
        assert retired.retired is None

    @pytest.mark.asyncio
    async def test_a_lost_claim_logs_rather_than_writing_a_second_replacement(
        self, session: AsyncSession, serve_persona: Callable[..., StubClient]
    ) -> None:
        """Two tasks race one row; the compare-and-swap lets exactly one of them land."""
        world = f"{WORLD}-{uuid4().hex[:8]}"
        document = await _floor_with_personas(session, world)
        dead = document.personas[0]
        serve_persona(backfill_service, persona_response(f"{dead.name} is gone."))

        job_id = await backfill_service.schedule_backfill(session, world, death(f"npc:{dead.id}"))
        assert job_id is not None
        with capture_logs(backfill_service.LOGGER, level=logging.INFO) as records:
            assert await backfill_service.redrive_unfinished(session) >= 1
            await backfill_service.drain_jobs()

        assert "backfill_job_completed" in logged_events(records)
        updated = await read_floor(session, world, FLOOR)
        assert updated is not None
        assert len(updated.personas) == len(document.personas) + 1

    @staticmethod
    async def _only_job(session: AsyncSession, world: str) -> BackfillJob:
        session.expire_all()
        result = await session.execute(select(BackfillJob).where(col(BackfillJob.world) == world))
        job: BackfillJob = result.scalars().one()
        return job


class TestRedrive:
    @pytest.mark.asyncio
    async def test_a_job_left_running_reaches_a_terminal_status(
        self, session: AsyncSession, serve_persona: Callable[..., StubClient]
    ) -> None:
        world = f"{WORLD}-{uuid4().hex[:8]}"
        document = await _floor_with_personas(session, world)
        dead = document.personas[0]
        serve_persona(backfill_service, persona_response(f"{dead.name} is gone."))
        job_id = await backfill_service.schedule_backfill(session, world, death(f"npc:{dead.id}"))
        assert job_id is not None
        await backfill_service.drain_jobs()

        job = await _reload(session, job_id)
        job.status = JobStatus.RUNNING
        await session.commit()

        assert await backfill_service.redrive_unfinished(session) == 1
        await backfill_service.drain_jobs()

        assert (await _reload(session, job_id)).status in {JobStatus.GRANTED, JobStatus.REJECTED}

    @pytest.mark.asyncio
    async def test_a_terminal_job_is_left_alone(
        self, session: AsyncSession, serve_persona: Callable[..., StubClient]
    ) -> None:
        world = f"{WORLD}-{uuid4().hex[:8]}"
        document = await _floor_with_personas(session, world)
        dead = document.personas[0]
        serve_persona(backfill_service, persona_response(f"{dead.name} is gone."))
        await backfill_service.schedule_backfill(session, world, death(f"npc:{dead.id}"))
        await backfill_service.drain_jobs()

        assert await backfill_service.redrive_unfinished(session) == 0


class TestBackfillAcrossATurn:
    """A backfill completes against the rotation its dead persona's id names (AC6, AC7).

    RFC 0010 D-WHEEL. The job
    carries no rotation: it reads it off the dead persona's id, resolves that
    rotation's document, and mints the replacement in the document's own
    rotation from that rotation's seed.
    """

    @pytest.mark.asyncio
    async def test_a_job_queued_before_a_turn_completes_against_rotation_zero(
        self,
        session: AsyncSession,
        session_maker: async_sessionmaker[AsyncSession],
        serve_persona: Callable[..., StubClient],
    ) -> None:
        """AC7: the wiping run's last deaths still land on the floor they were queued for."""
        world = f"{WORLD}-{uuid4().hex[:8]}"
        document0 = await _floor_with_personas(session, world)
        dead = document0.personas[0]
        job_id = await _queued_job(session, world, dead.id)
        await turn_and_commit(session_maker, world)
        document1 = await _floor_with_personas(session, world)
        stub = serve_persona(backfill_service, persona_response(f"{dead.name} fell before the wheel turned."))

        await backfill_service.run_backfill_job(job_id, stub)

        job = await _reload(session, job_id)
        assert job.status == JobStatus.GRANTED, job.error
        assert job.new_persona_id is not None
        assert re.fullmatch(rf"persona:{FLOOR}:\d+", job.new_persona_id)
        rotation_zero = await read_floor(session, world, FLOOR, rotation=0)
        assert rotation_zero is not None
        retired = _persona(rotation_zero, dead.id)
        assert retired is not None
        assert retired.retired
        assert _persona(rotation_zero, job.new_persona_id) is not None
        assert document1.rotation == 1
        assert await _stored_document(session, world, FLOOR, rotation=1) == document1.model_dump(mode="json")

    @pytest.mark.asyncio
    async def test_a_rotation_one_backfill_mints_an_r1_id_from_its_documents_seed(
        self,
        session: AsyncSession,
        session_maker: async_sessionmaker[AsyncSession],
        serve_persona: Callable[..., StubClient],
    ) -> None:
        """AC6: the replacement's keyed draws come from the document's own rotation, not the world's."""
        world = f"{WORLD}-{uuid4().hex[:8]}"
        await turn_and_commit(session_maker, world)
        document1 = await _floor_with_personas(session, world)
        dead = document1.personas[0]
        job_id = await _queued_job(session, world, dead.id)
        stub = serve_persona(backfill_service, persona_response(f"{dead.name} is gone; the lamps are mine now."))

        await backfill_service.run_backfill_job(job_id, stub)

        job = await _reload(session, job_id)
        assert job.status == JobStatus.GRANTED, job.error
        expected = persona_builder.backfill_persona(
            persona_builder.MintContext(FLOOR, seed_for_world(world, 1), 1),
            room=dead.room,
            text=dead.text,
            existing=document1.personas,
        )
        assert dead.id.startswith(f"persona:r1:{FLOOR}:")
        assert job.new_persona_id == expected.id
        assert expected.id.startswith(f"persona:r1:{FLOOR}:")
        rotation_one = await read_floor(session, world, FLOOR, rotation=1)
        assert rotation_one is not None
        replacement = _persona(rotation_one, expected.id)
        assert replacement is not None
        assert (replacement.name, replacement.archetype, replacement.disposition) == (
            expected.name,
            expected.archetype,
            expected.disposition,
        )

    @pytest.mark.asyncio
    async def test_a_rotation_one_death_queues_its_id_and_no_rotation(
        self, session: AsyncSession, session_maker: async_sessionmaker[AsyncSession]
    ) -> None:
        world = f"{WORLD}-{uuid4().hex[:8]}"
        await turn_and_commit(session_maker, world)
        await _floor_with_personas(session, world)
        dead_id = f"persona:r1:{FLOOR}:0"

        job_id = await backfill_service.schedule_backfill(session, world, death(f"npc:{dead_id}"))

        assert job_id is not None
        job = await _reload(session, job_id)
        assert job.dead_persona_id == dead_id
        assert "rotation" not in BackfillJob.model_fields


FLOOR_BACKFILLED_FIELDS = {"world", "floor", "rotation", "dead_persona_id", "new_persona_id"}


class TestTheReplacementsStatBlock:
    """RFC 0012 A2, R10: the gate decides whether the replacement is drafted with a block; the writer mirrors it."""

    async def _backfill(
        self, session: AsyncSession, serve_persona: Callable[..., StubClient]
    ) -> tuple[Persona, dict[str, Any], dict[str, Any], list[logging.LogRecord]]:
        """Run one backfill job; the drafted replacement, its stored entry and spawn, and the writer's log."""
        world = f"{WORLD}-{uuid4().hex[:8]}"
        document = await _floor_with_personas(session, world)
        dead = document.personas[0]
        job_id = await _queued_job(session, world, dead.id)
        stub = serve_persona(backfill_service, persona_response(f"{dead.name} is gone; the lamps are mine now."))

        with capture_logs(floor_writers.LOGGER, level=logging.INFO) as records:
            await backfill_service.run_backfill_job(job_id, stub)

        job = await _reload(session, job_id)
        assert job.status == JobStatus.GRANTED, job.error
        expected = persona_builder.backfill_persona(
            persona_builder.MintContext(FLOOR, seed_for_world(world), 0, stat_blocks=settings.spawn_attributes),
            room=dead.room,
            text=dead.text,
            existing=document.personas,
        )
        assert job.new_persona_id == expected.id
        stored = await _stored_document(session, world, FLOOR)
        [persona] = [entry for entry in stored["personas"] if entry["id"] == expected.id]
        [spawn] = [entry for entry in stored["spawns"] if entry.get("persona_id") == expected.id]
        return expected, persona, spawn, records

    @pytest.mark.asyncio
    @pytest.mark.usefixtures("spawn_attributes_on")
    async def test_with_the_gate_on_the_replacement_and_its_spawn_carry_its_block(
        self, session: AsyncSession, serve_persona: Callable[..., StubClient]
    ) -> None:
        expected, persona, spawn, _ = await self._backfill(session, serve_persona)

        assert expected.attributes is not None
        block = expected.attributes.model_dump(mode="json")
        assert persona["attributes"] == block
        assert spawn["attributes"] == block
        assert "resist" not in persona
        assert "resist" not in spawn

    @pytest.mark.asyncio
    @pytest.mark.usefixtures("spawn_attributes_off")
    async def test_with_the_gate_off_neither_carries_a_key(
        self, session: AsyncSession, serve_persona: Callable[..., StubClient]
    ) -> None:
        expected, persona, spawn, _ = await self._backfill(session, serve_persona)

        assert expected.attributes is None
        for entry in (persona, spawn):
            assert "attributes" not in entry
            assert "resist" not in entry

    @pytest.mark.asyncio
    @pytest.mark.usefixtures("spawn_attributes_on")
    async def test_floor_backfilled_logs_the_same_fields_with_the_gate_on(
        self, session: AsyncSession, serve_persona: Callable[..., StubClient]
    ) -> None:
        """R7: no log field is added for the block."""
        expected, _, _, records = await self._backfill(session, serve_persona)

        [line] = [record for record in records if record.getMessage() == "floor_backfilled"]
        assert extra_log_fields(line) == set(get_logging_context()) | FLOOR_BACKFILLED_FIELDS
        assert logged_text(line, "new_persona_id") == expected.id


class TestModelCallCapIsShared:
    """R3: a backfill call counts against the same in-flight cap an invention call does.

    Asserted by holding the shared semaphore rather than by counting concurrent
    calls: the cap is two, so a count-based test would need three jobs racing
    to prove anything, and the thing under test is which semaphore is waited
    on, not the number.
    """

    @pytest.mark.asyncio
    async def test_a_backfill_call_waits_on_the_shared_semaphore(self, session: AsyncSession) -> None:
        world = f"{WORLD}-{uuid4().hex[:8]}"
        document = await _floor_with_personas(session, world)
        dead = document.personas[0]
        entered = asyncio.Event()

        class _Probe:
            async def complete(self, _prompt: str) -> str:
                entered.set()
                return persona_response(f"{dead.name} is gone.")

        job_id = await _queued_job(session, world, dead.id)
        semaphore = invention_service.model_call_semaphore()
        async with semaphore.slot(), semaphore.slot():
            task = asyncio.create_task(backfill_service.run_backfill_job(job_id, _Probe()))
            await asyncio.sleep(0)
            await asyncio.sleep(0)
            assert not entered.is_set(), "backfill reached the model while the shared cap was full"

        await task
        assert entered.is_set()
        assert (await _reload(session, job_id)).status == JobStatus.GRANTED


class TestJobBound:
    """#873: a backfill's model call is bounded from slot acquisition by ``ISEKAI_AUX_JOB_BOUND_S``."""

    @pytest.mark.asyncio
    async def test_a_call_held_past_the_bound_fails_the_job(
        self, session: AsyncSession, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        monkeypatch.setattr(settings, "aux_job_bound_s", HELD_BOUND_S)
        world = f"{WORLD}-{uuid4().hex[:8]}"
        document = await _floor_with_personas(session, world)
        dead = document.personas[0]
        before = await _stored_document(session, world, FLOOR)
        gated = GatedClient(persona_response(f"{dead.name} is gone."))
        monkeypatch.setattr(backfill_service, "default_model_client", lambda: gated)

        with capture_logs(backfill_service.LOGGER, level=logging.INFO) as records:
            try:
                job_id = await backfill_service.schedule_backfill(session, world, death(f"npc:{dead.id}"))
                await asyncio.wait_for(gated.entered.wait(), GATE_TIMEOUT_S)
                await asyncio.wait_for(backfill_service.drain_jobs(), DRAIN_TIMEOUT_S)
            finally:
                await release_and_drain([gated], backfill_service.drain_jobs)

        assert job_id is not None
        job = await _reload(session, job_id)
        assert job.status == JobStatus.FAILED
        assert job.error is not None
        assert AUX_JOB_BOUND_ERROR_KEY in job.error
        assert str(HELD_BOUND_S) in job.error
        assert job.attempts == gated.calls == 1
        (call,) = await model_calls_for(session, job_id)
        assert call.kind is ModelCallKind.BACKFILL
        assert call.backfill_job_id == job_id
        assert call.outcome is ModelCallOutcome.TIMEOUT
        assert call.response is None
        assert "backfill_job_failed" in logged_events(records)
        await assert_one_aux_bound_audit(session, job_id, kind=ModelCallKind.BACKFILL, service_account=KILLER)
        assert await _stored_document(session, world, FLOOR) == before
        await assert_both_slots_are_free()

    @pytest.mark.asyncio
    async def test_time_queued_for_a_slot_does_not_count_against_the_bound(
        self, session: AsyncSession, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        """A guard: the bound starts at slot acquisition, so a backfill waiting behind a full cap is not failed."""
        monkeypatch.setattr(settings, "aux_job_bound_s", QUEUED_BOUND_S)
        world = f"{WORLD}-{uuid4().hex[:8]}"
        document = await _floor_with_personas(session, world)
        dead = document.personas[0]
        gated = GatedClient(persona_response(f"{dead.name} is gone."))
        monkeypatch.setattr(backfill_service, "default_model_client", lambda: gated)
        semaphore = invention_service.model_call_semaphore()

        try:
            async with hold_both_slots():
                job_id = await backfill_service.schedule_backfill(session, world, death(f"npc:{dead.id}"))
                await _wait_until(lambda: semaphore.waiting == 1)
                # A negative assertion needs elapsed time: three times the bound, spent queued.
                await asyncio.sleep(QUEUED_BOUND_S * 3)

                assert job_id is not None
                assert (await _reload(session, job_id)).status != JobStatus.FAILED
                assert gated.calls == 0
        finally:
            await release_and_drain([gated], backfill_service.drain_jobs)

        done = await _reload(session, job_id)
        assert done.status == JobStatus.GRANTED
        assert done.error is None
        assert gated.calls == 1
        assert await aux_transition_rows(session, job_id) == []

    @pytest.mark.asyncio
    async def test_a_lost_claim_writes_no_audit(self, session: AsyncSession) -> None:
        """The audit rides the terminal compare-and-swap: a row no longer ``running`` gets neither."""
        world = f"{WORLD}-{uuid4().hex[:8]}"
        document = await _floor_with_personas(session, world)
        job_id = await _queued_job(session, world, document.personas[0].id)
        audit = invention_service.aux_job_bound_transition_audit(
            job_id, kind=ModelCallKind.BACKFILL, bound=HELD_BOUND_S, attempts=1, service_account=KILLER
        )
        config = job_runner.FinishConfig({JobStatus.FAILED: "failed"}, "claim_lost", backfill_service.LOGGER, audit)

        landed = await job_runner.finish(
            session,
            BackfillJob,
            backfill_service._Terminal(job_id, JobStatus.FAILED, attempts=1, error="bound"),
            {},
            config,
        )

        assert landed is False
        assert (await _reload(session, job_id)).status == JobStatus.QUEUED
        assert await aux_transition_rows(session, job_id) == []


async def _queued_job(session: AsyncSession, world: str, dead_persona_id: str) -> UUID:
    """A queued row written directly, so a test can drive ``run_backfill_job`` itself.

    ``schedule_backfill`` also *starts* the job, which a test pinning the model
    call's own timing has to be able to do by hand.
    """
    job = BackfillJob(
        world=world,
        floor=FLOOR,
        dead_persona_id=dead_persona_id,
        dead_actor=f"npc:{dead_persona_id}",
        killer=KILLER,
        t_ms=T_MS,
        status=JobStatus.QUEUED,
    )
    session.add(job)
    await session.commit()
    await session.refresh(job)
    return job.id


class TestModelCallRecorded:
    """D-LLM: a backfill call is a model round-trip, so it owes a provenance row too.

    Asserted against the same rows the invention pipeline writes rather than a
    log line, because the point of the row is that it is queryable and
    replayable into a fixture -- and because a pipeline whose calls are absent
    from ``model_call`` is invisible to every audit built on that table.
    """

    @pytest.mark.asyncio
    async def test_a_successful_call_writes_one_row_naming_the_death(
        self, session: AsyncSession, serve_persona: Callable[..., StubClient]
    ) -> None:
        world = f"{WORLD}-{uuid4().hex[:8]}"
        document = await _floor_with_personas(session, world)
        dead = document.personas[0]
        serve_persona(backfill_service, persona_response(f"{dead.name} fell here; the lamps are mine now."))

        job_id = await backfill_service.schedule_backfill(session, world, death(f"npc:{dead.id}"))
        await backfill_service.drain_jobs()

        assert job_id is not None
        rows = await model_calls_for(session, job_id)
        assert len(rows) == 1
        row = rows[0]
        assert row.kind is ModelCallKind.BACKFILL
        assert row.backfill_job_id == job_id
        assert row.job_id is None
        assert row.mining_job_id is None
        # A backfill has no motif: it is asked about a death, and the death is
        # what its event window names.
        assert row.motif_id is None
        assert row.event_ids == [f"npc:{dead.id}", f"floor:{FLOOR}"]
        assert row.outcome is ModelCallOutcome.OK
        messages = prompt_messages(row.prompt)
        updated = await read_floor(session, world, FLOOR)
        job = await _reload(session, job_id)
        assert updated is not None
        replacement = _persona(updated, str(job.new_persona_id))
        assert replacement is not None
        assert messages[0]["role"] == "system"
        speaker_section = messages[1]["content"].split("## Who is speaking\n", 1)[1].split("\n\n", 1)[0]
        speaker = json.loads(speaker_section)
        assert speaker["name"] == replacement.name
        assert speaker["archetype"] == replacement.archetype
        assert speaker["disposition"] == round(replacement.disposition, 4)

    @pytest.mark.asyncio
    async def test_two_transport_failures_then_a_success_write_three_rows(
        self, session: AsyncSession, serve_persona: Callable[..., StubClient], no_backoff: None
    ) -> None:
        assert no_backoff is None
        world = f"{WORLD}-{uuid4().hex[:8]}"
        document = await _floor_with_personas(session, world)
        dead = document.personas[0]
        serve_persona(
            backfill_service,
            TimeoutError("first"),
            TimeoutError("second"),
            persona_response(f"{dead.name} is gone."),
        )

        job_id = await backfill_service.schedule_backfill(session, world, death(f"npc:{dead.id}"))
        await backfill_service.drain_jobs()

        assert job_id is not None
        rows = await model_calls_for(session, job_id)
        assert [(row.attempt, row.outcome) for row in rows] == [
            (1, ModelCallOutcome.TIMEOUT),
            (2, ModelCallOutcome.TIMEOUT),
            (3, ModelCallOutcome.OK),
        ]
        assert all(row.kind is ModelCallKind.BACKFILL for row in rows)

    @pytest.mark.asyncio
    async def test_an_unusable_reply_is_recorded_as_malformed(
        self, session: AsyncSession, serve_persona: Callable[..., StubClient]
    ) -> None:
        """Well-formed JSON carrying no persona text, which the skill-document check would call fine.

        Discriminates the backfill classifier from the default one: this reply
        parses as JSON and would only be judged malformed by a check that knows
        a backfill asks for a ``text`` field.
        """
        world = f"{WORLD}-{uuid4().hex[:8]}"
        document = await _floor_with_personas(session, world)
        dead = document.personas[0]
        serve_persona(backfill_service, json.dumps({"nope": True}))

        job_id = await backfill_service.schedule_backfill(session, world, death(f"npc:{dead.id}"))
        await backfill_service.drain_jobs()

        assert job_id is not None
        rows = await model_calls_for(session, job_id)
        assert [row.outcome for row in rows] == [ModelCallOutcome.MALFORMED]
        assert (await _reload(session, job_id)).status == JobStatus.REJECTED


class TestRecordedCapture:
    """R5: the backfill prompt has a capture of its own, keyed by its own hash (D-LLM).

    No stub: the capture is read off disk exactly as a live answer would be,
    which is what makes "the replacement's text names the death" verifiable
    without a live model.
    """

    RECORDED_WORLD = "backfill-recorded"

    @pytest.mark.asyncio
    async def test_the_recorded_capture_becomes_the_replacements_own_line(
        self,
        session: AsyncSession,
        monkeypatch: pytest.MonkeyPatch,
    ) -> None:
        monkeypatch.setattr(settings, "world_flavor", WORLD_FLAVOR)
        # The capture is keyed by a prompt built from these exact facts, so the
        # floor is staged to name them rather than generated and hoped over.
        world = self.RECORDED_WORLD
        document = await _floor_with_personas(session, world)
        dead = document.personas[0]
        staged = document.model_copy(
            update={
                "personas": [
                    dead.model_copy(update={"name": "Oreni", "archetype": "lamplighter", "room": "room:0"}),
                    *document.personas[1:],
                ],
                "rooms": [document.rooms[0].model_copy(update={"id": "room:0", "kind": RoomKind.CHAMBER})],
            }
        )
        await _restage(session, world, staged)

        job_id = await backfill_service.schedule_backfill(session, world, death(f"npc:{dead.id}"))
        await backfill_service.drain_jobs()

        assert job_id is not None
        job = await _reload(session, job_id)
        assert job.status == JobStatus.GRANTED, job.error
        updated = await read_floor(session, world, FLOOR)
        assert updated is not None
        replacement = _persona(updated, str(job.new_persona_id))
        assert replacement is not None
        assert "Oreni" in replacement.text


def _expected_prompt(document: Floor, dead: Persona, stair_record: str | None = None) -> str:
    """The prompt ``_work`` builds for ``dead``'s replacement on ``document``, minted in its own rotation."""
    rotation = document.rotation or 0
    replacement = persona_builder.backfill_persona(
        persona_builder.MintContext(FLOOR, seed_for_world(document.world, rotation), rotation),
        room=dead.room,
        text=dead.text,
        existing=document.personas,
    )
    return build_backfill_prompt(
        BackfillPromptInput(
            dead_name=dead.name,
            archetype=dead.archetype,
            room_kind=backfill_service.room_kind(document, dead.room),
            killer=KILLER,
            world_flavor=settings.world_flavor,
            replacement_name=replacement.name,
            replacement_archetype=replacement.archetype,
            replacement_disposition=replacement.disposition,
            stair_record=stair_record,
        )
    )


class TestTheStairRecord:
    """RFC 0010 A3: from rotation one, the replacement is asked with its floor's slice of the previous run."""

    @pytest.mark.asyncio
    async def test_a_rotation_one_backfill_on_a_touched_floor_carries_the_slice(self, session: AsyncSession) -> None:
        world = f"{WORLD}-{uuid4().hex[:8]}"
        await touched_record(session, FLOOR, world=world, killed="Mara")
        document = await _floor_with_personas(session, world)
        dead = document.personas[0]
        job_id = await _queued_job(session, world, dead.id)

        await backfill_service.run_backfill_job(job_id, StubClient(persona_response(f"{dead.name} is gone.")))

        [row] = await model_calls_for(session, job_id)
        system, user = prompt_system_and_user(row.prompt)
        assert system.count(STAIR_RECORD_HEADING) == 1
        assert STAIR_RECORD_HEADING not in user
        assert system.index("## The world") < system.index(f"## {STAIR_RECORD_HEADING}")
        assert "Mara (by Old Tam)" in system
        section = floor_section(await turn.previous_run(session, world, 1), FLOOR)
        assert section is not None
        assert row.prompt == _expected_prompt(document, dead, section)

    @pytest.mark.asyncio
    async def test_a_rotation_zero_job_after_the_wheel_turned_carries_none(self, session: AsyncSession) -> None:
        world = f"{WORLD}-{uuid4().hex[:8]}"
        document = await _floor_with_personas(session, world)
        dead = document.personas[0]
        job_id = await _queued_job(session, world, dead.id)
        await touched_record(session, FLOOR, world=world, killed="Mara")

        await backfill_service.run_backfill_job(job_id, StubClient(persona_response(f"{dead.name} is gone.")))

        [row] = await model_calls_for(session, job_id)
        assert row.prompt == _expected_prompt(document, dead)
        assert STAIR_RECORD_HEADING not in row.prompt

    @pytest.mark.asyncio
    async def test_a_rotation_one_floor_the_previous_run_never_reached_carries_none(
        self, session: AsyncSession
    ) -> None:
        world = f"{WORLD}-{uuid4().hex[:8]}"
        await touched_record(session, 1, world=world)
        document = await _floor_with_personas(session, world)
        dead = document.personas[0]
        job_id = await _queued_job(session, world, dead.id)

        await backfill_service.run_backfill_job(job_id, StubClient(persona_response(f"{dead.name} is gone.")))

        [row] = await model_calls_for(session, job_id)
        assert row.prompt == _expected_prompt(document, dead)


async def _restage(session: AsyncSession, world: str, document: Floor, rotation: int = 0) -> None:
    """Overwrite a generated floor with a pinned one, so a prompt hash is reproducible."""
    result = await session.execute(
        select(FloorRecord).where(
            col(FloorRecord.world) == world, col(FloorRecord.rotation) == rotation, col(FloorRecord.floor) == FLOOR
        )
    )
    record: FloorRecord = result.scalars().one()
    record.document = document.model_dump(mode="json")
    session.add(record)
    await session.commit()


async def _stamp_kind(session: AsyncSession, world: str, persona_id: str, kind: str) -> Floor:
    """Restage ``world``'s floor with one persona carrying ``kind``: an adventurer, or the lost (RFC 0019 A3)."""
    document = await _floor_with_personas(session, world)
    stamped = document.model_copy(
        update={
            "personas": [
                persona.model_copy(update={"kind": kind}) if persona.id == persona_id else persona
                for persona in document.personas
            ]
        }
    )
    await _restage(session, world, stamped)
    return stamped


class TestWanderersAreNotBackfilled:
    """A persona that carries a ``kind`` wanders (RFC 0019 A3, D-WANDER as proposed), so nothing replaces it.

    The oracle backfills iff the game does not wander the persona. A kind-less
    persona is static and still backfills (the tests above).
    """

    @pytest.mark.asyncio
    @pytest.mark.parametrize("kind", ["adventurer", "lost"])
    async def test_killing_a_wanderer_enqueues_no_job(self, session: AsyncSession, kind: str) -> None:
        world = f"{WORLD}-{uuid4().hex[:8]}"
        dead = (await _floor_with_personas(session, world)).personas[0]
        await _stamp_kind(session, world, dead.id, kind)

        job_id = await backfill_service.schedule_backfill(session, world, death(f"npc:{dead.id}"))

        assert job_id is None
        assert await _job_count(session, world) == 0

    @pytest.mark.asyncio
    async def test_a_wanderer_that_died_on_another_floor_enqueues_no_job(self, session: AsyncSession) -> None:
        """The death frame names the floor it died on; the home floor is the persona id's."""
        world = f"{WORLD}-{uuid4().hex[:8]}"
        dead = (await _floor_with_personas(session, world)).personas[0]
        await _stamp_kind(session, world, dead.id, "adventurer")

        job_id = await backfill_service.schedule_backfill(session, world, death(f"npc:{dead.id}", floor=FLOOR + 1))

        assert job_id is None
        assert await _job_count(session, world) == 0

    @pytest.mark.asyncio
    async def test_a_kind_less_persona_beside_a_wanderer_still_enqueues(self, session: AsyncSession) -> None:
        world = f"{WORLD}-{uuid4().hex[:8]}"
        document = await _floor_with_personas(session, world)
        wanderer, static = document.personas[0], document.personas[1]
        await _stamp_kind(session, world, wanderer.id, "adventurer")

        job_id = await backfill_service.schedule_backfill(session, world, death(f"npc:{static.id}"))

        assert job_id is not None
        assert await _job_count(session, world) == 1

    @pytest.mark.asyncio
    async def test_a_persona_the_floor_does_not_hold_still_enqueues_and_is_rejected_later(
        self, session: AsyncSession
    ) -> None:
        world = f"{WORLD}-{uuid4().hex[:8]}"
        await _floor_with_personas(session, world)

        job_id = await backfill_service.schedule_backfill(session, world, death("npc:persona:12:99"))

        assert job_id is not None
        await backfill_service.drain_jobs()

    @pytest.mark.asyncio
    async def test_a_persona_id_with_no_home_floor_still_enqueues(self, session: AsyncSession) -> None:
        world = f"{WORLD}-{uuid4().hex[:8]}"

        job_id = await backfill_service.schedule_backfill(session, world, death("npc:persona:oddity"))

        assert job_id is not None
        await backfill_service.drain_jobs()
        assert (await _reload(session, job_id)).status == JobStatus.REJECTED

    @pytest.mark.asyncio
    async def test_a_home_floor_the_fill_cannot_read_still_enqueues(
        self, session: AsyncSession, legacy_floor_record: LegacyFloorFactory
    ) -> None:
        """A document needing the explicit migration is not a verdict: the pipeline's own handling stands."""
        world = f"{WORLD}-{uuid4().hex[:8]}"
        await legacy_floor_record(world, FLOOR, seed_for_world(world), drop=("boss", "stairs_room"))

        job_id = await backfill_service.schedule_backfill(session, world, death(f"npc:persona:{FLOOR}:0"))

        assert job_id is not None
        await backfill_service.drain_jobs()

    @pytest.mark.asyncio
    async def test_a_floor_that_is_not_stored_still_enqueues(self, session: AsyncSession) -> None:
        world = f"{WORLD}-{uuid4().hex[:8]}"

        job_id = await backfill_service.schedule_backfill(session, world, death("npc:persona:12:0"))

        assert job_id is not None
        await backfill_service.drain_jobs()

    @pytest.mark.asyncio
    async def test_a_queued_row_for_a_wanderer_is_rejected_without_a_model_call(self, session: AsyncSession) -> None:
        """A row enqueued before this build and redriven after it."""
        world = f"{WORLD}-{uuid4().hex[:8]}"
        dead = (await _floor_with_personas(session, world)).personas[0]
        stamped = await _stamp_kind(session, world, dead.id, "adventurer")
        job_id = await _queued_job(session, world, dead.id)
        stub = StubClient(persona_response("never asked"))

        await backfill_service.run_backfill_job(job_id, stub)

        job = await _reload(session, job_id)
        assert job.status == JobStatus.REJECTED
        assert job.error == "a wanderer is not backfilled"
        assert stub.calls == 0
        assert await model_calls_for(session, job_id) == []
        assert await _stored_document(session, world, FLOOR) == stamped.model_dump(mode="json")
