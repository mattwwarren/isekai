"""``generate_floor`` enqueues persona jobs, and ``apply_persona_text`` rewrites one persona (RFC 0010 S3, #528).

Two halves. The first is the stale lock (N1): a writer that reads the floor in
its own session before a long model call applies in that same session
afterwards, and sessions keep ``expire_on_commit=False``. ``FOR UPDATE`` alone
returns the identity map's copy of a row that session still holds, so that
applier would write its persona over a stale document and wipe a sibling's
text, or a backfill. The identity map holds an instance *weakly*: a session
keeps a loaded ``FloorRecord`` only while something references it, and
``read_floor`` returns a ``Floor`` and drops its row. So each stale session
here also holds the row it loaded (``floor_row``), which is the state the
lock must be correct in -- any caller that keeps its row, or a runtime that
does not free it at once, is in it. Without ``populate_existing`` these tests
fail; with it they pass. The bug is identity-map staleness, not timing, so
they are deterministic.

The second half is the enqueue: which ``generate_floor`` calls insert job rows,
in the floor insert's own transaction, and what happens around that insert.
No model is reached anywhere in this file (D-LLM): no scheduler is registered
unless a test registers one, so every row stays ``queued``.
"""

from __future__ import annotations

import asyncio
import contextlib
import logging
from collections.abc import Sequence
from copy import deepcopy
from typing import Any
from uuid import UUID, uuid4

import pytest
import sqlalchemy as sa
from pydantic import ValidationError
from sqlalchemy import func, select
from sqlalchemy.exc import DBAPIError
from sqlalchemy.ext.asyncio import AsyncSession, async_sessionmaker
from sqlmodel import col

from isekai_oracle.contract.floor import PERSONA_NAME_MAX_LEN, Floor, Persona
from isekai_oracle.core.config import settings
from isekai_oracle.core.logging import get_logging_context
from isekai_oracle.domain.run_record import PreviousRun
from isekai_oracle.floors import document_migration, personas, turn, writers
from isekai_oracle.floors import service as floor_service
from isekai_oracle.floors.document import build_floor_document, build_remembered_floor_document
from isekai_oracle.floors.fill import read_floor
from isekai_oracle.floors.persona_source import PersonaSource
from isekai_oracle.floors.service import (
    GenerationOptions,
    generate_floor,
    register_generation_job_scheduler,
    seed_for_world,
)
from isekai_oracle.floors.writers import (
    FloorNameOutcome,
    PersonaTextOutcome,
    apply_backfill,
    apply_floor_name,
    apply_persona_text,
)
from isekai_oracle.models.activity_log import ActivityLog
from isekai_oracle.models.floor import FloorRecord
from isekai_oracle.models.generation_job import GenerationJob, GenerationJobKind
from isekai_oracle.models.invention_job import JobStatus
from isekai_oracle.models.model_call import ModelCall, ModelCallKind
from isekai_oracle.tests.helpers.invention import floor_name_jobs, generation_jobs_for, jobs_of_kind
from isekai_oracle.tests.helpers.logs import capture_logs, extra_log_fields, logged_number, logged_text
from isekai_oracle.tests.helpers.persona_allotment import legacy_persona_count
from isekai_oracle.tests.integration.support.floors import (
    LegacyFloorFactory,
    _record_count,
    _stored_document,
    floor_row,
)
from isekai_oracle.tests.integration.support.runs import FLOOR, touched_record
from isekai_oracle.tests.integration.support.wheel import turn_and_commit

WORLD = "persona-jobs-world"

DEEP_FLOOR = 8
"""Four personas (the legacy curve ``personas_on_every_floor`` installs): enough siblings for a lost update."""

APPLIED_FIELDS = {"world", "floor", "rotation", "persona_id"}
ENQUEUE_FAILED_FIELDS = {"world", "floor", "rotation", "persona_count", "error_type"}
SCHEDULE_FAILED_FIELDS = {"world", "floor", "rotation", "job_count", "error_type"}
FLOOR_NAME_APPLIED_FIELDS = {"world", "floor", "rotation"}
FLOOR_NAME_ENQUEUE_FAILED_FIELDS = {"world", "floor", "rotation", "error_type"}

NAME = "Where Mara Fell"


def _world() -> str:
    return f"{WORLD}-{uuid4().hex[:8]}"


def _line(persona_id: str) -> str:
    return f"I trim the wicks here, and I have trimmed them since before {persona_id[-3:]} was a mark on a map."


def _without_text(document: dict[str, Any]) -> dict[str, Any]:
    """The document with every persona's ``text`` and ``source`` dropped: what an apply must not move."""
    stripped = deepcopy(document)
    for entry in stripped["personas"]:
        entry.pop("text", None)
        entry.pop("source", None)
    return stripped


def _persona_entry(document: dict[str, Any], persona_id: str) -> dict[str, Any]:
    entry: dict[str, Any] = next(entry for entry in document["personas"] if entry["id"] == persona_id)
    return entry


async def _stale_session(
    stack: contextlib.AsyncExitStack,
    session_maker: async_sessionmaker[AsyncSession],
    world: str,
    *,
    rotation: int = 0,
) -> tuple[AsyncSession, FloorRecord]:
    """A session that read the floor and committed, as a job does before its call, and still holds the row.

    The row is returned so the caller keeps it alive: the identity map alone
    holds it weakly, and a freed row would be loaded fresh by the lock with or
    without ``populate_existing``.
    """
    stale = await stack.enter_async_context(session_maker())
    assert await read_floor(stale, world, DEEP_FLOOR, rotation=rotation) is not None
    held = await floor_row(stale, world, DEEP_FLOOR, rotation)
    assert held is not None
    await stale.commit()
    return stale, held


async def _stale_sessions(
    stack: contextlib.AsyncExitStack, session_maker: async_sessionmaker[AsyncSession], world: str, count: int
) -> list[tuple[AsyncSession, FloorRecord]]:
    return [await _stale_session(stack, session_maker, world) for _ in range(count)]


async def _model_call_count(session: AsyncSession) -> int:
    result = await session.execute(
        select(func.count()).select_from(ModelCall).where(col(ModelCall.kind) == ModelCallKind.PERSONA)
    )
    return int(result.scalar_one())


def _replacement(document: Floor, dead: Persona) -> Persona:
    rotation = document.rotation or 0
    return personas.backfill_persona(
        personas.MintContext(document.floor, floor_service.seed_for_world(document.world, rotation), rotation),
        room=dead.room,
        text=dead.text,
        existing=document.personas,
    )


class TestStaleLockPersonaVersusPersona:
    """PRIMARY (N1): every persona's own session is stale before any apply, and every apply survives."""

    @pytest.mark.asyncio
    async def test_sequential_applies_from_stale_sessions_all_survive(
        self, session: AsyncSession, session_maker: async_sessionmaker[AsyncSession]
    ) -> None:
        world = _world()
        generated = await generate_floor(session, world, DEEP_FLOOR, seed_for_world(world))
        ids = [persona.id for persona in generated.personas]
        assert len(ids) == legacy_persona_count(DEEP_FLOOR) > 1
        before = await _stored_document(session, world, DEEP_FLOOR)

        async with contextlib.AsyncExitStack() as stack:
            stale = await _stale_sessions(stack, session_maker, world, len(ids))
            for (applier, _held), persona_id in zip(stale, ids, strict=True):
                outcome = await apply_persona_text(applier, world, DEEP_FLOOR, persona_id, _line(persona_id))
                assert outcome is PersonaTextOutcome.APPLIED

        after = await _stored_document(session, world, DEEP_FLOOR)
        for persona_id in ids:
            entry = _persona_entry(after, persona_id)
            assert entry["source"] == "model", persona_id
            assert entry["text"] == _line(persona_id)
        assert _without_text(after) == _without_text(before)
        assert len(after["personas"]) == len(before["personas"])

    @pytest.mark.asyncio
    async def test_contended_applies_from_stale_sessions_all_survive(
        self, session: AsyncSession, session_maker: async_sessionmaker[AsyncSession]
    ) -> None:
        world = _world()
        generated = await generate_floor(session, world, DEEP_FLOOR, seed_for_world(world))
        ids = [persona.id for persona in generated.personas]
        before = await _stored_document(session, world, DEEP_FLOOR)

        async with contextlib.AsyncExitStack() as stack:
            stale = await _stale_sessions(stack, session_maker, world, len(ids))
            outcomes = await asyncio.gather(
                *(
                    apply_persona_text(applier, world, DEEP_FLOOR, persona_id, _line(persona_id))
                    for (applier, _held), persona_id in zip(stale, ids, strict=True)
                )
            )

        assert set(outcomes) == {PersonaTextOutcome.APPLIED}
        after = await _stored_document(session, world, DEEP_FLOOR)
        assert {entry["id"]: entry.get("source") for entry in after["personas"]} == dict.fromkeys(ids, "model")
        assert _without_text(after) == _without_text(before)


class TestStaleLockBackfillVersusPersona:
    """SECOND (N1): a backfill and a persona apply interleaved either way both survive."""

    @pytest.mark.asyncio
    async def test_a_persona_apply_from_a_snapshot_taken_before_a_backfill_keeps_the_backfill(
        self, session: AsyncSession, session_maker: async_sessionmaker[AsyncSession]
    ) -> None:
        world = _world()
        generated = await generate_floor(session, world, DEEP_FLOOR, seed_for_world(world))
        dead, speaker = generated.personas[0], generated.personas[1]
        replacement = _replacement(generated, dead)

        async with contextlib.AsyncExitStack() as stack:
            snapshot, _held = await _stale_session(stack, session_maker, world)
            async with session_maker() as backfiller:
                await apply_backfill(backfiller, world, DEEP_FLOOR, dead.id, replacement)
            outcome = await apply_persona_text(snapshot, world, DEEP_FLOOR, speaker.id, _line(speaker.id))

        assert outcome is PersonaTextOutcome.APPLIED
        after = await _stored_document(session, world, DEEP_FLOOR)
        assert _persona_entry(after, dead.id)["retired"] is True
        assert _persona_entry(after, replacement.id)["name"] == replacement.name
        assert any(spawn.get("persona_id") == replacement.id for spawn in after["spawns"])
        assert _persona_entry(after, speaker.id)["source"] == "model"

    @pytest.mark.asyncio
    async def test_a_backfill_from_a_snapshot_taken_before_a_persona_apply_keeps_the_text(
        self, session: AsyncSession, session_maker: async_sessionmaker[AsyncSession]
    ) -> None:
        """``backfill_service._work`` reads the floor before its model call, then applies in the same session."""
        world = _world()
        generated = await generate_floor(session, world, DEEP_FLOOR, seed_for_world(world))
        dead, speaker = generated.personas[0], generated.personas[1]
        replacement = _replacement(generated, dead)

        async with contextlib.AsyncExitStack() as stack:
            backfiller, _held = await _stale_session(stack, session_maker, world)
            async with session_maker() as applier:
                outcome = await apply_persona_text(applier, world, DEEP_FLOOR, speaker.id, _line(speaker.id))
            await apply_backfill(backfiller, world, DEEP_FLOOR, dead.id, replacement)

        assert outcome is PersonaTextOutcome.APPLIED
        after = await _stored_document(session, world, DEEP_FLOOR)
        assert _persona_entry(after, speaker.id)["source"] == "model"
        assert _persona_entry(after, speaker.id)["text"] == _line(speaker.id)
        assert _persona_entry(after, dead.id)["retired"] is True
        assert _persona_entry(after, replacement.id)["name"] == replacement.name


class TestTheGate:
    """R5: ``None`` follows the model mode; an explicit bool wins either way."""

    @pytest.mark.asyncio
    async def test_gate_off_generates_exactly_as_today(
        self, session: AsyncSession, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        """No job, no call, and the stored document byte-identical to the pure builder's.

        ``generate_floor`` builds with ``build_remembered_floor_document``. At
        rotation 0 with no previous run that is exactly ``build_floor_document``
        (its docstring says so), which is why this compares against the latter:
        the comparison holds only for rotation 0 and no previous run.
        """
        monkeypatch.setattr(settings, "oracle_model_mode", "recorded")
        world = _world()

        await generate_floor(session, world, FLOOR, seed_for_world(world))

        assert await generation_jobs_for(session, world) == []
        assert await _model_call_count(session) == 0
        stored = await _stored_document(session, world, FLOOR)
        expected = build_floor_document(
            world, FLOOR, seed_for_world(world), floor_service.default_persona_source(), 0
        ).model_dump(mode="json")
        assert stored == expected
        assert all("source" not in entry for entry in stored["personas"])

    @pytest.mark.asyncio
    async def test_live_mode_with_no_choice_enqueues(
        self, session: AsyncSession, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        monkeypatch.setattr(settings, "oracle_model_mode", "live")
        world = _world()

        await generate_floor(session, world, FLOOR, seed_for_world(world))

        assert len(await generation_jobs_for(session, world)) == legacy_persona_count(FLOOR)

    @pytest.mark.asyncio
    async def test_an_explicit_false_overrides_live_mode(
        self, session: AsyncSession, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        monkeypatch.setattr(settings, "oracle_model_mode", "live")
        world = _world()

        await generate_floor(session, world, FLOOR, seed_for_world(world), GenerationOptions(persona_jobs=False))

        assert await generation_jobs_for(session, world) == []

    @pytest.mark.asyncio
    async def test_an_explicit_true_overrides_recorded_mode(
        self, session: AsyncSession, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        monkeypatch.setattr(settings, "oracle_model_mode", "recorded")
        world = _world()

        await generate_floor(session, world, FLOOR, seed_for_world(world), GenerationOptions(persona_jobs=True))

        assert len(await generation_jobs_for(session, world)) == legacy_persona_count(FLOOR)


class TestTheEnqueue:
    @pytest.mark.asyncio
    async def test_one_queued_job_per_persona_naming_it(self, session: AsyncSession) -> None:
        world = _world()

        generated = await generate_floor(
            session, world, DEEP_FLOOR, seed_for_world(world), GenerationOptions(persona_jobs=True)
        )

        jobs = await generation_jobs_for(session, world)
        assert sorted(job.subject for job in jobs) == sorted(persona.id for persona in generated.personas)
        for job in jobs:
            assert job.status == JobStatus.QUEUED
            assert job.kind == GenerationJobKind.PERSONA
            assert (job.world, job.floor, job.rotation) == (world, DEEP_FLOOR, 0)
            assert job.attempts == 0
            assert personas.persona_rotation(job.subject) == job.rotation

    @pytest.mark.asyncio
    async def test_a_rotation_one_floor_names_rotation_one_personas(self, session: AsyncSession) -> None:
        world = _world()

        await generate_floor(
            session, world, FLOOR, seed_for_world(world), GenerationOptions(rotation=1, persona_jobs=True)
        )

        jobs = await generation_jobs_for(session, world)
        assert jobs
        for job in jobs:
            assert job.subject.startswith(f"persona:r1:{FLOOR}:")
            assert job.rotation == 1
            assert personas.persona_rotation(job.subject) == job.rotation

    @pytest.mark.asyncio
    async def test_a_second_generate_for_the_same_floor_enqueues_nothing(self, session: AsyncSession) -> None:
        world = _world()
        options = GenerationOptions(persona_jobs=True)

        await generate_floor(session, world, FLOOR, seed_for_world(world), options)
        await generate_floor(session, world, FLOOR, seed_for_world(world), options)

        assert len(await generation_jobs_for(session, world)) == legacy_persona_count(FLOOR)

    @pytest.mark.asyncio
    async def test_only_the_winning_insert_of_two_concurrent_generates_enqueues(
        self, session: AsyncSession, session_maker: async_sessionmaker[AsyncSession]
    ) -> None:
        world = _world()
        options = GenerationOptions(persona_jobs=True)

        async with session_maker() as first, session_maker() as second:
            await asyncio.gather(
                generate_floor(first, world, FLOOR, seed_for_world(world), options),
                generate_floor(second, world, FLOOR, seed_for_world(world), options),
            )

        assert await _record_count(session, world, FLOOR) == 1
        assert len(await generation_jobs_for(session, world)) == legacy_persona_count(FLOOR)


class TestTheScheduler:
    @pytest.mark.asyncio
    async def test_a_registered_scheduler_is_called_once_after_commit_with_the_new_ids(
        self, session: AsyncSession
    ) -> None:
        world = _world()
        calls: list[tuple[list[UUID], bool]] = []

        def recording(job_ids: Sequence[UUID]) -> None:
            calls.append((list(job_ids), session.in_transaction()))

        register_generation_job_scheduler(recording)
        await generate_floor(session, world, FLOOR, seed_for_world(world), GenerationOptions(persona_jobs=True))

        [(scheduled, in_transaction)] = calls
        assert in_transaction is False, "the scheduler ran before the enqueuing transaction committed"
        jobs = await generation_jobs_for(session, world)
        assert sorted(scheduled) == sorted(job.id for job in jobs)
        assert {job.status for job in jobs} == {JobStatus.QUEUED}

    @pytest.mark.asyncio
    async def test_no_scheduler_leaves_the_rows_queued(self, session: AsyncSession) -> None:
        world = _world()

        await generate_floor(session, world, FLOOR, seed_for_world(world), GenerationOptions(persona_jobs=True))

        assert {job.status for job in await generation_jobs_for(session, world)} == {JobStatus.QUEUED}

    @pytest.mark.asyncio
    async def test_a_scheduler_that_raises_does_not_fail_generation(self, session: AsyncSession) -> None:
        world = _world()

        def broken(_job_ids: Sequence[UUID]) -> None:
            msg = "no loop to schedule on"
            raise RuntimeError(msg)

        register_generation_job_scheduler(broken)
        with capture_logs(floor_service.LOGGER) as records:
            generated = await generate_floor(
                session, world, FLOOR, seed_for_world(world), GenerationOptions(persona_jobs=True)
            )

        assert generated.floor == FLOOR
        [failed] = [record for record in records if record.getMessage() == "persona_job_schedule_failed"]
        assert failed.levelno == logging.ERROR
        assert extra_log_fields(failed) == set(get_logging_context()) | SCHEDULE_FAILED_FIELDS
        assert logged_text(failed, "world") == world
        assert logged_number(failed, "job_count") == legacy_persona_count(FLOOR)
        assert logged_text(failed, "error_type") == "RuntimeError"
        assert {job.status for job in await generation_jobs_for(session, world)} == {JobStatus.QUEUED}


class TestAJobInsertFailure:
    """N4: a job insert failure preserves a new floor for a later generation retry."""

    @pytest.mark.asyncio
    async def test_the_floor_insert_is_committed_and_the_failure_is_logged(
        self, session: AsyncSession, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        world = _world()

        async def failing(failing_session: AsyncSession, *_args: object) -> list[UUID]:
            # A real DBAPIError from Postgres, which poisons the transaction the
            # savepoint has to absorb; no DDL, so no table is renamed.
            await failing_session.execute(sa.text("SELECT 1/0"))
            return []

        monkeypatch.setattr(floor_service, "_enqueue_persona_jobs", failing)
        with capture_logs(floor_service.LOGGER) as records:
            await generate_floor(session, world, FLOOR, seed_for_world(world), GenerationOptions(persona_jobs=True))

        assert await _record_count(session, world, FLOOR) == 1
        assert await generation_jobs_for(session, world) == []
        [failed] = [record for record in records if record.getMessage() == "persona_jobs_enqueue_failed"]
        assert failed.levelno == logging.ERROR
        assert extra_log_fields(failed) == set(get_logging_context()) | ENQUEUE_FAILED_FIELDS
        assert logged_number(failed, "persona_count") == legacy_persona_count(FLOOR)
        assert failed.exc_info is not None
        assert isinstance(failed.exc_info[1], DBAPIError)
        assert logged_text(failed, "error_type") == type(failed.exc_info[1]).__name__


class TestApplyPersonaText:
    @pytest.mark.asyncio
    async def test_it_writes_only_the_text_and_the_source(self, session: AsyncSession) -> None:
        world = _world()
        generated = await generate_floor(
            session, world, DEEP_FLOOR, seed_for_world(world), GenerationOptions(persona_jobs=True)
        )
        speaker = generated.personas[1]
        before = await _stored_document(session, world, DEEP_FLOOR)
        job = next(job for job in await generation_jobs_for(session, world) if job.subject == speaker.id)

        with capture_logs(writers.LOGGER, logging.INFO) as records:
            outcome = await apply_persona_text(session, world, DEEP_FLOOR, speaker.id, _line(speaker.id))

        assert outcome is PersonaTextOutcome.APPLIED
        assert not session.in_transaction(), "the row lock outlived the apply"
        after = await _stored_document(session, world, DEEP_FLOOR)
        expected = deepcopy(before)
        _persona_entry(expected, speaker.id).update(text=_line(speaker.id), source="model")
        assert after == expected
        [applied] = [record for record in records if record.getMessage() == "floor_persona_text_applied"]
        assert extra_log_fields(applied) == set(get_logging_context()) | APPLIED_FIELDS
        assert logged_text(applied, "persona_id") == speaker.id
        assert logged_number(applied, "rotation") == 0
        audit_result = await session.execute(
            select(ActivityLog).where(ActivityLog.resource_type == writers.PERSONA_TEXT_RESOURCE)
        )
        [audit] = list(audit_result.scalars())
        assert audit.details == {
            "world": world,
            "floor": DEEP_FLOOR,
            "rotation": 0,
            "persona_id": speaker.id,
            "job_id": str(job.id),
            "before": {"text": speaker.text, "source": None},
            "after": {"text": _line(speaker.id), "source": "model"},
            "timestamp": audit.details["timestamp"],
            "reason": "live persona generation",
        }

    @pytest.mark.asyncio
    async def test_a_rotation_one_persona_is_applied_on_its_own_rotation(self, session: AsyncSession) -> None:
        world = _world()
        generated = await generate_floor(session, world, FLOOR, seed_for_world(world), GenerationOptions(rotation=1))
        speaker = generated.personas[0]

        outcome = await apply_persona_text(session, world, FLOOR, speaker.id, _line(speaker.id))

        assert outcome is PersonaTextOutcome.APPLIED
        stored = await _stored_document(session, world, FLOOR, rotation=1)
        assert _persona_entry(stored, speaker.id)["source"] == "model"

    @pytest.mark.asyncio
    async def test_an_already_model_persona_is_left_alone(self, session: AsyncSession) -> None:
        world = _world()
        generated = await generate_floor(session, world, FLOOR, seed_for_world(world))
        speaker = generated.personas[0]
        await apply_persona_text(session, world, FLOOR, speaker.id, _line(speaker.id))
        before = await _stored_document(session, world, FLOOR)

        outcome = await apply_persona_text(session, world, FLOOR, speaker.id, "A second line nobody should see.")

        assert outcome is PersonaTextOutcome.ALREADY_MODEL
        assert not session.in_transaction()
        assert await _stored_document(session, world, FLOOR) == before

    @pytest.mark.asyncio
    async def test_a_retired_persona_is_not_applicable(self, session: AsyncSession) -> None:
        world = _world()
        generated = await generate_floor(session, world, FLOOR, seed_for_world(world))
        dead = generated.personas[0]
        await apply_backfill(session, world, FLOOR, dead.id, _replacement(generated, dead))
        before = await _stored_document(session, world, FLOOR)

        outcome = await apply_persona_text(session, world, FLOOR, dead.id, _line(dead.id))

        assert outcome is PersonaTextOutcome.NOT_APPLICABLE
        assert not session.in_transaction()
        after = await _stored_document(session, world, FLOOR)
        assert after == before
        assert "source" not in _persona_entry(after, dead.id)

    @pytest.mark.asyncio
    async def test_an_unknown_persona_or_floor_is_not_applicable(self, session: AsyncSession) -> None:
        world = _world()
        await generate_floor(session, world, FLOOR, seed_for_world(world))
        before = await _stored_document(session, world, FLOOR)

        unknown_persona = await apply_persona_text(session, world, FLOOR, f"persona:{FLOOR}:99", "Nobody.")
        unknown_floor = await apply_persona_text(session, world, FLOOR + 40, f"persona:{FLOOR + 40}:0", "Nobody.")

        assert unknown_persona is PersonaTextOutcome.NOT_APPLICABLE
        assert unknown_floor is PersonaTextOutcome.NOT_APPLICABLE
        assert not session.in_transaction()
        assert await _stored_document(session, world, FLOOR) == before

    @pytest.mark.asyncio
    async def test_a_legacy_persona_entry_is_applied_without_gaining_fields(self, session: AsyncSession) -> None:
        """A stored persona that predates ``disposition``/``will_max``/``hp_max`` validates on a filled copy only."""
        world = _world()
        generated = await generate_floor(session, world, FLOOR, seed_for_world(world))
        speaker = generated.personas[0]
        legacy = await _stored_document(session, world, FLOOR)
        for field in ("disposition", "will_max", "hp_max"):
            del _persona_entry(legacy, speaker.id)[field]
        await session.execute(sa.update(FloorRecord).where(col(FloorRecord.world) == world).values(document=legacy))
        await session.commit()

        outcome = await apply_persona_text(session, world, FLOOR, speaker.id, _line(speaker.id))

        assert outcome is PersonaTextOutcome.APPLIED
        entry = _persona_entry(await _stored_document(session, world, FLOOR), speaker.id)
        assert entry["source"] == "model"
        assert not {"disposition", "will_max", "hp_max"} & set(entry)

    @pytest.mark.asyncio
    async def test_a_floor_migration_rollback_is_refused_after_a_persona_rewrite(
        self, session: AsyncSession, legacy_floor_record: LegacyFloorFactory
    ) -> None:
        """Fails safe: the stored document no longer equals the migration's audited ``after``."""
        world = _world()
        persona_id = "persona:3:0"
        legacy_persona = {
            "id": persona_id,
            "name": "Oreni",
            "room": "room:0",
            "archetype": "lamplighter",
            "text": "She keeps the lamps lit for whoever comes down next.",
            "rumors": [],
        }
        await legacy_floor_record(world, 3, seed_for_world(world), respawn_after_s=120.0, personas=[legacy_persona])
        migrated = await document_migration.migrate_floor_document(session, world, 3)
        assert migrated is not None

        assert await apply_persona_text(session, world, 3, persona_id, _line(persona_id)) is (
            PersonaTextOutcome.APPLIED
        )

        with pytest.raises(RuntimeError, match="refusing unsafe rollback"):
            await document_migration.rollback_floor_migration(session, migrated["migration_id"])

    @pytest.mark.asyncio
    async def test_it_never_stamps_recorded(self, session: AsyncSession) -> None:
        world = _world()
        generated = await generate_floor(session, world, DEEP_FLOOR, seed_for_world(world))

        await apply_persona_text(session, world, DEEP_FLOOR, generated.personas[0].id, "I keep this lamp.")

        stored = await _stored_document(session, world, DEEP_FLOOR)
        assert [entry.get("source") for entry in stored["personas"]].count("recorded") == 0


@pytest.mark.asyncio
async def test_the_unique_key_refuses_a_second_job_for_one_persona(session: AsyncSession) -> None:
    """The unique key is ``(world, rotation, kind, subject)``: a second persona job for one persona is refused."""
    world = _world()
    await generate_floor(session, world, FLOOR, seed_for_world(world), GenerationOptions(persona_jobs=True))
    [job, *_] = await generation_jobs_for(session, world)

    session.add(
        GenerationJob(
            kind=GenerationJobKind.PERSONA,
            world=world,
            rotation=job.rotation,
            floor=job.floor,
            subject=job.subject,
            status=JobStatus.QUEUED,
        )
    )
    with pytest.raises(sa.exc.IntegrityError):
        await session.commit()
    await session.rollback()


async def _touched_world(session: AsyncSession, floor: int = FLOOR) -> str:
    """A fresh world turned to rotation one by a death whose record touched ``floor``."""
    world = _world()
    assert await touched_record(session, floor, world=world) == 1
    return world


async def _generate(session: AsyncSession, world: str, floor: int = FLOOR, *, persona_jobs: bool = True) -> Floor:
    return await generate_floor(
        session, world, floor, seed_for_world(world), GenerationOptions(persona_jobs=persona_jobs)
    )


class TestTheFloorNameEnqueue:
    """RFC 0010 A3: the winning insert of a rotation-one floor the previous run touched enqueues one name job."""

    @pytest.mark.asyncio
    async def test_a_touched_rotation_one_floor_enqueues_one_queued_name_job(self, session: AsyncSession) -> None:
        world = await _touched_world(session)

        generated = await _generate(session, world)

        jobs = await generation_jobs_for(session, world)
        [job] = floor_name_jobs(jobs)
        assert job.subject == generated.id == f"floor:{world}:{FLOOR}"
        assert (job.world, job.floor, job.rotation) == (world, FLOOR, 1)
        assert job.status == JobStatus.QUEUED
        assert job.attempts == 0
        assert len(jobs_of_kind(jobs, GenerationJobKind.PERSONA)) == len(generated.personas)

    @pytest.mark.asyncio
    async def test_a_touched_floor_with_no_personas_still_enqueues_its_name(
        self, session: AsyncSession, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        world = await _touched_world(session)
        # ``floors/service.py`` imports the builder by name and calls it positionally.
        real = build_remembered_floor_document

        def without_personas(
            context: personas.MintContext, world: str, source: PersonaSource, previous: PreviousRun | None
        ) -> Floor:
            document = real(context, world, source, previous)
            return document.model_copy(
                update={"personas": [], "spawns": [spawn for spawn in document.spawns if spawn.persona_id is None]}
            )

        monkeypatch.setattr(floor_service, "build_remembered_floor_document", without_personas)

        generated = await _generate(session, world)

        assert generated.personas == []
        jobs = await generation_jobs_for(session, world)
        assert jobs_of_kind(jobs, GenerationJobKind.PERSONA) == []
        assert len(floor_name_jobs(jobs)) == 1

    @pytest.mark.asyncio
    async def test_rotation_zero_enqueues_none_and_reads_no_record(
        self, session: AsyncSession, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        reads: list[int] = []

        async def spying(_session: AsyncSession, _world: str, rotation: int) -> PreviousRun | None:
            reads.append(rotation)
            return None

        monkeypatch.setattr(turn, "previous_run", spying)
        world = _world()

        await _generate(session, world)

        assert floor_name_jobs(await generation_jobs_for(session, world)) == []
        assert reads == []

    @pytest.mark.asyncio
    async def test_a_rotation_one_floor_the_previous_run_never_reached_enqueues_none(
        self, session: AsyncSession
    ) -> None:
        world = await _touched_world(session, floor=1)

        await _generate(session, world)

        assert floor_name_jobs(await generation_jobs_for(session, world)) == []

    @pytest.mark.asyncio
    async def test_a_death_with_an_empty_record_enqueues_none(self, session: AsyncSession) -> None:
        world = _world()
        assert await touched_record(session, world=world) == 1

        await _generate(session, world)

        assert floor_name_jobs(await generation_jobs_for(session, world)) == []

    @pytest.mark.asyncio
    async def test_the_gate_off_enqueues_none(self, session: AsyncSession) -> None:
        world = await _touched_world(session)

        await _generate(session, world, persona_jobs=False)

        assert await generation_jobs_for(session, world) == []

    @pytest.mark.asyncio
    async def test_a_command_turn_enqueues_none(
        self, session: AsyncSession, session_maker: async_sessionmaker[AsyncSession]
    ) -> None:
        world = _world()
        assert await turn_and_commit(session_maker, world) == 1

        await _generate(session, world)

        assert floor_name_jobs(await generation_jobs_for(session, world)) == []

    @pytest.mark.asyncio
    async def test_a_repeated_generate_enqueues_one_name_job(self, session: AsyncSession) -> None:
        world = await _touched_world(session)

        await _generate(session, world)
        await _generate(session, world)

        assert len(floor_name_jobs(await generation_jobs_for(session, world))) == 1

    @pytest.mark.asyncio
    async def test_a_cached_unnamed_floor_is_never_given_a_name_job(self, session: AsyncSession) -> None:
        """R2: no repair path. The persona jobs are repaired on a cached floor; the name job is not."""
        world = await _touched_world(session)
        generated = await _generate(session, world, persona_jobs=False)

        await _generate(session, world)

        jobs = await generation_jobs_for(session, world)
        assert floor_name_jobs(jobs) == []
        assert len(jobs_of_kind(jobs, GenerationJobKind.PERSONA)) == len(generated.personas)

    @pytest.mark.asyncio
    async def test_a_failed_name_enqueue_keeps_the_floor_and_the_persona_jobs(
        self, session: AsyncSession, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        world = await _touched_world(session)

        async def failing(failing_session: AsyncSession, *_args: object) -> list[UUID]:
            await failing_session.execute(sa.text("SELECT 1/0"))
            return []

        monkeypatch.setattr(floor_service, "_enqueue_floor_name_job", failing)
        with capture_logs(floor_service.LOGGER) as records:
            generated = await _generate(session, world)

        assert await _record_count(session, world, FLOOR, rotation=1) == 1
        jobs = await generation_jobs_for(session, world)
        assert floor_name_jobs(jobs) == []
        assert len(jobs_of_kind(jobs, GenerationJobKind.PERSONA)) == len(generated.personas)
        [failed] = [record for record in records if record.getMessage() == "floor_name_job_enqueue_failed"]
        assert failed.levelno == logging.ERROR
        assert extra_log_fields(failed) == set(get_logging_context()) | FLOOR_NAME_ENQUEUE_FAILED_FIELDS
        assert logged_number(failed, "rotation") == 1
        assert failed.exc_info is not None
        assert isinstance(failed.exc_info[1], DBAPIError)
        assert logged_text(failed, "error_type") == type(failed.exc_info[1]).__name__

    @pytest.mark.asyncio
    async def test_the_name_job_is_scheduled_in_the_same_single_call_as_the_persona_jobs(
        self, session: AsyncSession
    ) -> None:
        world = await _touched_world(session)
        calls: list[list[UUID]] = []
        register_generation_job_scheduler(lambda job_ids: calls.append(list(job_ids)))

        await _generate(session, world)

        [scheduled] = calls
        jobs = await generation_jobs_for(session, world)
        assert sorted(scheduled) == sorted(job.id for job in jobs)
        assert len(floor_name_jobs(jobs)) == 1


class TestApplyFloorName:
    """RFC 0010 A3: the third writer sets ``name`` once and moves nothing else."""

    @pytest.mark.asyncio
    async def test_it_writes_only_the_name(self, session: AsyncSession) -> None:
        world = await _touched_world(session)
        await _generate(session, world)
        before = await _stored_document(session, world, FLOOR, rotation=1)
        [job] = floor_name_jobs(await generation_jobs_for(session, world))
        row = await floor_row(session, world, FLOOR, 1)
        assert row is not None

        with capture_logs(writers.LOGGER, logging.INFO) as records:
            outcome = await apply_floor_name(session, world, FLOOR, 1, NAME)

        assert outcome is FloorNameOutcome.APPLIED
        assert not session.in_transaction(), "the row lock outlived the apply"
        assert await _stored_document(session, world, FLOOR, rotation=1) == before | {"name": NAME}
        [applied] = [record for record in records if record.getMessage() == "floor_name_applied"]
        assert applied.levelno == logging.INFO
        assert extra_log_fields(applied) == set(get_logging_context()) | FLOOR_NAME_APPLIED_FIELDS
        assert logged_number(applied, "rotation") == 1
        audit_result = await session.execute(
            select(ActivityLog).where(
                ActivityLog.resource_type == writers.FLOOR_NAME_RESOURCE, ActivityLog.resource_id == row.id
            )
        )
        [audit] = list(audit_result.scalars())
        assert audit.details == {
            "world": world,
            "floor": FLOOR,
            "rotation": 1,
            "job_id": str(job.id),
            "before": {"name": None},
            "after": {"name": NAME},
            "timestamp": audit.details["timestamp"],
            "reason": "live floor name generation",
        }

    @pytest.mark.asyncio
    async def test_a_rotation_one_floor_is_named_on_its_own_rotation(self, session: AsyncSession) -> None:
        world = _world()
        await generate_floor(session, world, FLOOR, seed_for_world(world))
        await generate_floor(session, world, FLOOR, seed_for_world(world), GenerationOptions(rotation=1))

        outcome = await apply_floor_name(session, world, FLOOR, 1, NAME)

        assert outcome is FloorNameOutcome.APPLIED
        assert (await _stored_document(session, world, FLOOR, rotation=1))["name"] == NAME
        assert "name" not in await _stored_document(session, world, FLOOR)

    @pytest.mark.asyncio
    async def test_an_already_named_floor_is_left_alone(self, session: AsyncSession) -> None:
        world = _world()
        await generate_floor(session, world, FLOOR, seed_for_world(world))
        await apply_floor_name(session, world, FLOOR, 0, NAME)
        before = await _stored_document(session, world, FLOOR)

        outcome = await apply_floor_name(session, world, FLOOR, 0, "Another Name")

        assert outcome is FloorNameOutcome.ALREADY_NAMED
        assert not session.in_transaction()
        assert await _stored_document(session, world, FLOOR) == before

    @pytest.mark.asyncio
    async def test_a_missing_floor_is_not_applicable(self, session: AsyncSession) -> None:
        outcome = await apply_floor_name(session, _world(), FLOOR, 1, NAME)

        assert outcome is FloorNameOutcome.NOT_APPLICABLE
        assert not session.in_transaction()

    @pytest.mark.asyncio
    async def test_a_name_over_forty_characters_is_refused(self, session: AsyncSession) -> None:
        world = _world()
        await generate_floor(session, world, FLOOR, seed_for_world(world))
        before = await _stored_document(session, world, FLOOR)
        await session.commit()

        with pytest.raises(ValidationError):
            await apply_floor_name(session, world, FLOOR, 0, "x" * (PERSONA_NAME_MAX_LEN + 1))

        assert not session.in_transaction(), "the refusal took the row lock before checking the name"
        assert await _stored_document(session, world, FLOOR) == before

    @pytest.mark.asyncio
    async def test_a_legacy_floor_entry_is_named_without_gaining_fields(self, session: AsyncSession) -> None:
        world = _world()
        generated = await generate_floor(session, world, FLOOR, seed_for_world(world))
        speaker = generated.personas[0]
        legacy = await _stored_document(session, world, FLOOR)
        for field in ("disposition", "will_max", "hp_max"):
            del _persona_entry(legacy, speaker.id)[field]
        await session.execute(sa.update(FloorRecord).where(col(FloorRecord.world) == world).values(document=legacy))
        await session.commit()

        outcome = await apply_floor_name(session, world, FLOOR, 0, NAME)

        assert outcome is FloorNameOutcome.APPLIED
        assert await _stored_document(session, world, FLOOR) == legacy | {"name": NAME}

    @pytest.mark.asyncio
    async def test_a_floor_migration_rollback_is_refused_after_a_naming(
        self, session: AsyncSession, legacy_floor_record: LegacyFloorFactory
    ) -> None:
        """Fails safe: the stored document no longer equals the migration's audited ``after``."""
        world = _world()
        await legacy_floor_record(world, 3, seed_for_world(world), respawn_after_s=120.0)
        migrated = await document_migration.migrate_floor_document(session, world, 3)
        assert migrated is not None

        assert await apply_floor_name(session, world, 3, 0, NAME) is FloorNameOutcome.APPLIED

        with pytest.raises(RuntimeError, match="refusing unsafe rollback"):
            await document_migration.rollback_floor_migration(session, migrated["migration_id"])


class TestStaleLockBackfillVersusName:
    """N1 for the third writer: a backfill and a name apply interleaved either way both survive."""

    @pytest.mark.asyncio
    async def test_a_name_apply_from_a_snapshot_taken_before_a_backfill_keeps_the_backfill(
        self, session: AsyncSession, session_maker: async_sessionmaker[AsyncSession]
    ) -> None:
        world = await _touched_world(session, floor=DEEP_FLOOR)
        generated = await _generate(session, world, DEEP_FLOOR, persona_jobs=False)
        dead = generated.personas[0]
        replacement = _replacement(generated, dead)

        async with contextlib.AsyncExitStack() as stack:
            snapshot, _held = await _stale_session(stack, session_maker, world, rotation=1)
            async with session_maker() as backfiller:
                await apply_backfill(backfiller, world, DEEP_FLOOR, dead.id, replacement)
            outcome = await apply_floor_name(snapshot, world, DEEP_FLOOR, 1, NAME)

        assert outcome is FloorNameOutcome.APPLIED
        after = await _stored_document(session, world, DEEP_FLOOR, rotation=1)
        assert after["name"] == NAME
        assert _persona_entry(after, dead.id)["retired"] is True
        assert _persona_entry(after, replacement.id)["name"] == replacement.name
        assert any(spawn.get("persona_id") == replacement.id for spawn in after["spawns"])
        for persona in generated.personas[1:]:
            assert _persona_entry(after, persona.id)["text"] == persona.text

    @pytest.mark.asyncio
    async def test_a_backfill_from_a_snapshot_taken_before_a_name_apply_keeps_the_name(
        self, session: AsyncSession, session_maker: async_sessionmaker[AsyncSession]
    ) -> None:
        world = await _touched_world(session, floor=DEEP_FLOOR)
        generated = await _generate(session, world, DEEP_FLOOR, persona_jobs=False)
        dead = generated.personas[0]
        replacement = _replacement(generated, dead)

        async with contextlib.AsyncExitStack() as stack:
            backfiller, _held = await _stale_session(stack, session_maker, world, rotation=1)
            async with session_maker() as applier:
                outcome = await apply_floor_name(applier, world, DEEP_FLOOR, 1, NAME)
            await apply_backfill(backfiller, world, DEEP_FLOOR, dead.id, replacement)

        assert outcome is FloorNameOutcome.APPLIED
        after = await _stored_document(session, world, DEEP_FLOOR, rotation=1)
        assert after["name"] == NAME
        assert _persona_entry(after, dead.id)["retired"] is True
        assert _persona_entry(after, replacement.id)["name"] == replacement.name
        for persona in generated.personas[1:]:
            assert _persona_entry(after, persona.id)["text"] == persona.text
