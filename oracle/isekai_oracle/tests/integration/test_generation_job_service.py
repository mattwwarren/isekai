"""A floor's personas get a live line each, through the shared ``generation_job`` table (RFC 0010 S3, #528).

The model is never live (D-LLM): every reply is a ``StubClient`` or
``GatedClient`` script, or a ``RecordedModelClient`` reading a capture the test
wrote from the same builder the handler calls. Jobs start through the real
post-commit seam where the test is about the start path (the opt-in
``generation_jobs_scheduled`` fixture), and are driven by hand where the test is
about one job's timing. Every failure path leaves the stored document exactly
as generation wrote it.
"""

from __future__ import annotations

import asyncio
import logging
from collections.abc import Callable
from pathlib import Path
from typing import Any
from uuid import UUID, uuid4

import httpx
import pytest
from sqlalchemy import delete, func, select, update
from sqlalchemy.ext.asyncio import AsyncSession, async_sessionmaker
from sqlmodel import col

from isekai_oracle.contract.floor import PERSONA_NAME_MAX_LEN, PERSONA_TEXT_MAX_LEN, Floor, Persona
from isekai_oracle.core.config import settings
from isekai_oracle.core.logging import get_logging_context
from isekai_oracle.floors import personas, roster, turn
from isekai_oracle.floors.service import GenerationOptions, generate_floor, seed_for_world
from isekai_oracle.floors.writers import (
    FloorNameOutcome,
    PersonaTextOutcome,
    apply_backfill,
    apply_floor_name,
    apply_persona_text,
)
from isekai_oracle.invention import service as invention_service
from isekai_oracle.invention.client import RecordedModelClient
from isekai_oracle.invention.messages import prompt_messages
from isekai_oracle.invention.prompt import (
    STAIR_RECORD_HEADING,
    FloorNamePromptInput,
    PersonaPromptInput,
    build_floor_name_prompt,
    build_persona_prompt,
)
from isekai_oracle.models.floor import FloorRecord
from isekai_oracle.models.generation_job import GenerationJob, GenerationJobKind
from isekai_oracle.models.invention_job import JobStatus
from isekai_oracle.models.model_call import ModelCall, ModelCallKind, ModelCallOutcome
from isekai_oracle.motifs.run_summary import floor_section
from isekai_oracle.services import backfill_service, generation_job_service, link_service, taunt_service
from isekai_oracle.tests.helpers.invention import (
    GatedClient,
    StubClient,
    generation_jobs_for,
    insert_raw_generation_job,
    jobs_of_kind,
    model_calls_for,
    prompt_system_and_user,
    raw_generation_job_row,
    reload_generation_job,
    write_recorded_response,
)
from isekai_oracle.tests.helpers.logs import (
    JOB_CONTEXT_FIELDS,
    assert_job_fallback,
    capture_logs,
    extra_log_fields,
    logged_events,
    logged_named,
    logged_number,
    logged_text,
)
from isekai_oracle.tests.helpers.persona_allotment import legacy_persona_count
from isekai_oracle.tests.integration.support.floors import (
    BRAVEST_ACTOR,
    BRAVEST_FLOOR,
    _stored_document,
    floor_with_bravest,
    seed_taunt_line,
)
from isekai_oracle.tests.integration.support.invention import persona_response
from isekai_oracle.tests.integration.support.runs import FLOOR, death, touched_record

WORLD = "generation-job-world"

DEEP_FLOOR = 8
"""Four personas, so more jobs than the shared semaphore's two slots."""

LINE = "I trim these wicks before anyone comes down, and you are early."
OTHER_LINE = "Somebody else already wrote what I say here."

POLL_BOUND_S = 5.0


def _world() -> str:
    return f"{WORLD}-{uuid4().hex[:8]}"


def _entry(document: dict[str, Any], persona_id: str) -> dict[str, Any]:
    entry: dict[str, Any] = next(entry for entry in document["personas"] if entry["id"] == persona_id)
    return entry


async def _queued_floor(session: AsyncSession, world: str, floor: int = FLOOR) -> tuple[Floor, list[GenerationJob]]:
    """A floor whose persona jobs are enqueued and left ``queued``: no scheduler is registered."""
    generated = await generate_floor(
        session, world, floor, seed_for_world(world), GenerationOptions(persona_jobs=True)
    )
    return generated, await generation_jobs_for(session, world)


async def _one_job(
    session: AsyncSession,
    world: str,
    persona: Persona,
    status: JobStatus,
    kind: GenerationJobKind = GenerationJobKind.PERSONA,
) -> UUID:
    """A single ``generation_job`` row for ``persona`` on a floor generated with the gate off.

    For a ``floor_name`` job the subject is the floor's id, and ``persona`` is
    only the carrier of the rotation its id names.
    """
    job = GenerationJob(
        kind=kind,
        world=world,
        rotation=personas.persona_rotation(persona.id),
        floor=FLOOR,
        subject=persona.id if kind is GenerationJobKind.PERSONA else f"floor:{world}:{FLOOR}",
        status=status,
    )
    session.add(job)
    await session.commit()
    await session.refresh(job)
    return job.id


async def _floor_and_one_job(session: AsyncSession, status: JobStatus = JobStatus.QUEUED) -> tuple[str, Persona, UUID]:
    world = _world()
    generated = await generate_floor(session, world, FLOOR, seed_for_world(world))
    persona = generated.personas[0]
    return world, persona, await _one_job(session, world, persona, status)


def _replacement(document: Floor, dead: Persona) -> Persona:
    rotation = document.rotation or 0
    return personas.backfill_persona(
        personas.MintContext(document.floor, seed_for_world(document.world, rotation), rotation),
        room=dead.room,
        text=dead.text,
        existing=document.personas,
    )


async def _until_every_prompt_is_hashed(session: AsyncSession, world: str, count: int) -> None:
    """Wait until every job has written its prompt hash: each has read the floor before any apply."""

    async def _poll() -> None:
        while True:
            jobs = await generation_jobs_for(session, world)
            await session.commit()
            if len(jobs) == count and all(job.prompt_hash for job in jobs):
                return
            await asyncio.sleep(0.01)

    await asyncio.wait_for(_poll(), POLL_BOUND_S)


class TestEveryPersonaGetsALine:
    """AC1, reachable: generation starts the jobs through the post-commit seam, and every persona speaks."""

    @pytest.mark.asyncio
    @pytest.mark.usefixtures("generation_jobs_scheduled")
    async def test_a_generated_floor_ends_with_a_model_line_per_persona(
        self, session: AsyncSession, serve_persona: Callable[..., StubClient]
    ) -> None:
        world = _world()
        serve_persona(generation_job_service, persona_response(LINE))

        generated = await generate_floor(
            session, world, FLOOR, seed_for_world(world), GenerationOptions(persona_jobs=True)
        )
        await generation_job_service.drain_jobs()

        stored = await _stored_document(session, world, FLOOR)
        assert len(stored["personas"]) == len(generated.personas)
        for entry in stored["personas"]:
            assert entry["source"] == "model"
            assert entry["text"] == LINE
        jobs = await generation_jobs_for(session, world)
        assert len(jobs) == legacy_persona_count(FLOOR)
        for job in jobs:
            assert job.status == JobStatus.GRANTED
            assert job.text == LINE
            assert job.response_json == {"raw": persona_response(LINE), "text": LINE}
            [call] = await model_calls_for(session, job.id)
            assert call.kind == ModelCallKind.PERSONA
            assert call.generation_job_id == job.id
            assert call.event_ids == [job.subject, f"floor:{FLOOR}"]
            system, user = (message["content"] for message in prompt_messages(call.prompt))
            assert system.count(f"## The world\n{settings.world_flavor}") == 1
            assert (system + user).count("## The world") == 1

    @pytest.mark.asyncio
    async def test_a_recorded_capture_written_from_the_same_builder_serves_the_call(
        self, session: AsyncSession, monkeypatch: pytest.MonkeyPatch, tmp_path: Path
    ) -> None:
        """A recorded fixture serves the call without anyone committing a capture."""
        world = _world()
        generated, jobs = await _queued_floor(session, world)
        for persona in generated.personas:
            prompt = build_persona_prompt(
                PersonaPromptInput(
                    name=persona.name,
                    archetype=persona.archetype,
                    disposition=persona.disposition,
                    room_kind=backfill_service.room_kind(generated, persona.room),
                    world_flavor=settings.world_flavor,
                )
            )
            write_recorded_response(tmp_path, prompt, persona_response(f"{persona.name} keeps this room."))
        monkeypatch.setattr(
            generation_job_service, "default_model_client", lambda: RecordedModelClient(directory=tmp_path)
        )

        assert await generation_job_service.redrive_unfinished(session) == len(jobs)
        await generation_job_service.drain_jobs()

        stored = await _stored_document(session, world, FLOOR)
        for persona in generated.personas:
            assert _entry(stored, persona.id)["text"] == f"{persona.name} keeps this room."
        for job in await generation_jobs_for(session, world):
            assert job.status == JobStatus.GRANTED
            [call] = await model_calls_for(session, job.id)
            assert call.client_kind.value == "recorded"


class TestTheStaleLockAtJobLevel:
    """PRIMARY at job level (N1): every job reads the floor before any job applies, and every line survives.

    The end-to-end shape of the hazard, not its sharpest proof. The handler's
    ``read_floor`` returns a ``Floor`` and drops its row, which the weak
    identity map then lets go, so on CPython this passes with or without
    ``populate_existing``. The stale-session tests in
    ``test_floor_persona_jobs.py`` hold the row and fail without it.
    """

    @pytest.mark.asyncio
    @pytest.mark.usefixtures("generation_jobs_scheduled")
    async def test_jobs_that_all_read_before_any_apply_all_land(
        self, session: AsyncSession, serve_persona: Callable[..., StubClient]
    ) -> None:
        world = _world()
        serve_persona(generation_job_service, persona_response(LINE))
        semaphore = invention_service.model_call_semaphore()
        async with semaphore.slot(), semaphore.slot():
            generated = await generate_floor(
                session, world, DEEP_FLOOR, seed_for_world(world), GenerationOptions(persona_jobs=True)
            )
            await _until_every_prompt_is_hashed(session, world, len(generated.personas))
        await generation_job_service.drain_jobs()

        stored = await _stored_document(session, world, DEEP_FLOOR)
        assert {entry["id"]: (entry.get("source"), entry["text"]) for entry in stored["personas"]} == {
            persona.id: ("model", LINE) for persona in generated.personas
        }
        for job in await generation_jobs_for(session, world):
            assert job.status == JobStatus.GRANTED
            assert len(await model_calls_for(session, job.id)) == 1


class TestAConcurrentApply:
    """SECOND at job level (N1), and N5: what a job does when the floor moved under its call."""

    @pytest.mark.asyncio
    async def test_a_line_applied_elsewhere_during_the_call_ends_the_job_granted_without_a_fallback(
        self, session: AsyncSession, session_maker: async_sessionmaker[AsyncSession]
    ) -> None:
        world, persona, job_id = await _floor_and_one_job(session)
        gated = GatedClient(persona_response(LINE))

        with capture_logs(generation_job_service.LOGGER, logging.INFO) as records:
            task = asyncio.create_task(generation_job_service.run_generation_job(job_id, gated))
            await asyncio.wait_for(gated.entered.wait(), POLL_BOUND_S)
            async with session_maker() as other:
                assert await apply_persona_text(other, world, FLOOR, persona.id, OTHER_LINE) is (
                    PersonaTextOutcome.APPLIED
                )
            gated.release()
            await task

        job = await reload_generation_job(session, job_id)
        assert job.status == JobStatus.GRANTED
        assert job.text is None
        assert job.response_json == {"raw": persona_response(LINE)}
        assert "persona_job_fallback" not in logged_events(records)
        [completed] = logged_named(records, "generation_job_completed")
        assert logged_text(completed, "reason") == "the persona text was already applied"
        assert link_service.refreshes_due() == []
        assert _entry(await _stored_document(session, world, FLOOR), persona.id)["text"] == OTHER_LINE
        assert len(await model_calls_for(session, job_id)) == 1

    @pytest.mark.asyncio
    async def test_a_persona_retired_during_the_call_ends_the_job_rejected(
        self, session: AsyncSession, session_maker: async_sessionmaker[AsyncSession]
    ) -> None:
        world = _world()
        generated = await generate_floor(session, world, FLOOR, seed_for_world(world))
        persona = generated.personas[0]
        job_id = await _one_job(session, world, persona, JobStatus.QUEUED)
        replacement = _replacement(generated, persona)
        gated = GatedClient(persona_response(LINE))

        with capture_logs(generation_job_service.LOGGER) as records:
            task = asyncio.create_task(generation_job_service.run_generation_job(job_id, gated))
            await asyncio.wait_for(gated.entered.wait(), POLL_BOUND_S)
            async with session_maker() as other:
                await apply_backfill(other, world, FLOOR, persona.id, replacement)
            backfilled = await _stored_document(session, world, FLOOR)
            await session.commit()
            gated.release()
            await task

        assert (await reload_generation_job(session, job_id)).status == JobStatus.REJECTED
        assert_job_fallback(records, JobStatus.REJECTED, "the persona is retired or gone")
        assert await _stored_document(session, world, FLOOR) == backfilled
        assert link_service.refreshes_due() == []


class TestFailuresLeaveTheRecordedText:
    """AC2: whatever goes wrong, the document is today's and the job says why."""

    @pytest.mark.asyncio
    @pytest.mark.usefixtures("no_backoff")
    async def test_an_unreachable_model_fails_the_job_after_three_attempts(
        self, session: AsyncSession, serve_persona: Callable[..., StubClient]
    ) -> None:
        world, _, job_id = await _floor_and_one_job(session)
        before = await _stored_document(session, world, FLOOR)
        serve_persona(generation_job_service, httpx.ConnectError("connection refused"))

        with capture_logs(generation_job_service.LOGGER) as records:
            await generation_job_service.run_generation_job(job_id)

        job = await reload_generation_job(session, job_id)
        assert job.status == JobStatus.FAILED
        assert job.attempts == invention_service.MAX_ATTEMPTS
        calls = await model_calls_for(session, job_id)
        assert len(calls) == invention_service.MAX_ATTEMPTS
        assert all(call.outcome != ModelCallOutcome.OK for call in calls)
        assert await _stored_document(session, world, FLOOR) == before
        assert_job_fallback(records, JobStatus.FAILED)
        assert (
            logged_number(logged_named(records, "persona_job_fallback")[0], "attempts")
            == invention_service.MAX_ATTEMPTS
        )
        assert link_service.refreshes_due() == []

    @pytest.mark.asyncio
    async def test_a_model_that_hangs_past_the_bound_fails_the_job(
        self, session: AsyncSession, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        monkeypatch.setattr(settings, "persona_job_bound_s", 0.05)
        world, _, job_id = await _floor_and_one_job(session)
        before = await _stored_document(session, world, FLOOR)
        hanging = GatedClient(persona_response(LINE))

        with capture_logs(generation_job_service.LOGGER) as records:
            await generation_job_service.run_generation_job(job_id, hanging)

        job = await reload_generation_job(session, job_id)
        assert job.status == JobStatus.FAILED
        assert job.error is not None
        assert job.error == "no reply within persona_job_bound_s (0.05 s)"
        assert job.attempts == hanging.calls == 1
        # The attempt the bound cut is recorded (#873).
        (call,) = await model_calls_for(session, job_id)
        assert call.kind == ModelCallKind.PERSONA
        assert call.outcome == ModelCallOutcome.TIMEOUT
        assert call.attempt == 1
        assert call.response is None
        assert await _stored_document(session, world, FLOOR) == before
        assert_job_fallback(records, JobStatus.FAILED)

    @pytest.mark.asyncio
    @pytest.mark.usefixtures("no_backoff")
    async def test_the_default_recorded_client_with_no_capture_fails_the_job(
        self, session: AsyncSession, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        """``FixtureMissingError`` is retried like any transport failure, hence ``no_backoff``."""
        monkeypatch.setattr(settings, "oracle_model_mode", "recorded")
        world, _, job_id = await _floor_and_one_job(session)
        before = await _stored_document(session, world, FLOOR)

        with capture_logs(generation_job_service.LOGGER) as records:
            await generation_job_service.run_generation_job(job_id)

        assert (await reload_generation_job(session, job_id)).status == JobStatus.FAILED
        assert await _stored_document(session, world, FLOOR) == before
        assert_job_fallback(records, JobStatus.FAILED)

    @pytest.mark.asyncio
    @pytest.mark.parametrize(
        "reply",
        ['{"nope": true}', persona_response("x" * (PERSONA_TEXT_MAX_LEN + 1))],
        ids=["no-text", "too-long"],
    )
    async def test_an_unusable_reply_rejects_the_job(
        self, session: AsyncSession, serve_persona: Callable[..., StubClient], reply: str
    ) -> None:
        world, _, job_id = await _floor_and_one_job(session)
        before = await _stored_document(session, world, FLOOR)
        serve_persona(generation_job_service, reply)

        with capture_logs(generation_job_service.LOGGER) as records:
            await generation_job_service.run_generation_job(job_id)

        job = await reload_generation_job(session, job_id)
        assert job.status == JobStatus.REJECTED
        assert job.response_json == {"raw": reply}
        assert job.text is None
        assert await _stored_document(session, world, FLOOR) == before
        assert_job_fallback(records, JobStatus.REJECTED)
        assert link_service.refreshes_due() == []

    @pytest.mark.asyncio
    @pytest.mark.usefixtures("no_backoff", "generation_jobs_scheduled")
    async def test_generation_itself_never_raises_when_its_jobs_fail(
        self, session: AsyncSession, serve_persona: Callable[..., StubClient]
    ) -> None:
        world = _world()
        serve_persona(generation_job_service, httpx.ConnectError("connection refused"))

        generated = await generate_floor(
            session, world, FLOOR, seed_for_world(world), GenerationOptions(persona_jobs=True)
        )
        await generation_job_service.drain_jobs()

        assert await _stored_document(session, world, FLOOR) == generated.model_dump(mode="json")
        assert {job.status for job in await generation_jobs_for(session, world)} == {JobStatus.FAILED}


class TestARestart:
    """AC3: a redrive finishes what a dead process left, without a second line or a second call."""

    @pytest.mark.asyncio
    async def test_a_job_left_running_before_its_apply_is_redriven_once(
        self, session: AsyncSession, serve_persona: Callable[..., StubClient]
    ) -> None:
        world, persona, job_id = await _floor_and_one_job(session, JobStatus.RUNNING)
        before = await _stored_document(session, world, FLOOR)
        serve_persona(generation_job_service, persona_response(LINE))

        assert await generation_job_service.redrive_unfinished(session) == 1
        await generation_job_service.drain_jobs()

        after = await _stored_document(session, world, FLOOR)
        assert _entry(after, persona.id)["text"] == LINE
        assert len(after["personas"]) == len(before["personas"])
        ids = [entry["id"] for entry in after["personas"]]
        assert len(ids) == len(set(ids))
        assert (await reload_generation_job(session, job_id)).status == JobStatus.GRANTED
        assert len(await model_calls_for(session, job_id)) == 1

    @pytest.mark.asyncio
    async def test_a_job_left_running_after_its_apply_finishes_without_a_call(
        self, session: AsyncSession, serve_persona: Callable[..., StubClient]
    ) -> None:
        world, persona, job_id = await _floor_and_one_job(session, JobStatus.RUNNING)
        await apply_persona_text(session, world, FLOOR, persona.id, OTHER_LINE)
        before = await _stored_document(session, world, FLOOR)
        await session.commit()
        client = serve_persona(generation_job_service, persona_response(LINE))

        assert await generation_job_service.redrive_unfinished(session) == 1
        await generation_job_service.drain_jobs()

        assert (await reload_generation_job(session, job_id)).status == JobStatus.GRANTED
        assert client.calls == 0
        assert await model_calls_for(session, job_id) == []
        assert await _stored_document(session, world, FLOOR) == before


async def _unknown_kind_jobs(session: AsyncSession) -> tuple[UUID, UUID]:
    """A ``queued`` and a ``running`` row of a kind this build cannot decode, in a world of their own.

    No entity read is ever asked about that world: ``generation_jobs_for`` would
    raise ``LookupError`` on these rows.
    """
    world = _world()
    queued = await insert_raw_generation_job(session, kind="future_kind", world=world, subject="future:queued")
    running = await insert_raw_generation_job(
        session, kind="future_kind", world=world, subject="future:running", status="running"
    )
    return queued, running


class TestARollbackBoundary:
    """#597: a redrive leaves a row of a kind this build cannot decode, queued or running, to a newer worker."""

    @pytest.mark.asyncio
    async def test_redrive_leaves_a_kind_it_cannot_decode_alone_and_requeues_the_known_rows(
        self, session: AsyncSession, serve_persona: Callable[..., StubClient]
    ) -> None:
        world = _world()
        generated = await generate_floor(
            session, world, FLOOR, seed_for_world(world), GenerationOptions(persona_jobs=False)
        )
        known_queued = await _one_job(session, world, generated.personas[0], JobStatus.QUEUED)
        known_running = await _one_job(session, world, generated.personas[1], JobStatus.RUNNING)
        unknown_queued, unknown_running = await _unknown_kind_jobs(session)
        before = {
            job_id: await raw_generation_job_row(session, job_id) for job_id in (unknown_queued, unknown_running)
        }

        with pytest.raises(LookupError):
            (
                await session.execute(select(GenerationJob).where(col(GenerationJob.id) == unknown_queued))
            ).scalars().all()
        await session.rollback()

        with capture_logs(generation_job_service.LOGGER, logging.ERROR) as records:
            serve_persona(generation_job_service, persona_response(LINE))
            redriven = await generation_job_service.redrive_unfinished(session)
            await generation_job_service.drain_jobs()

        assert redriven == 2
        assert (await reload_generation_job(session, known_queued)).status == JobStatus.GRANTED
        assert (await reload_generation_job(session, known_running)).status == JobStatus.GRANTED
        for job_id, image in before.items():
            assert await raw_generation_job_row(session, job_id) == image
        assert logged_named(records, "generation_job_crashed") == []

    @pytest.mark.asyncio
    async def test_redrive_with_only_unknown_kind_rows_schedules_nothing(
        self, session: AsyncSession, serve_persona: Callable[..., StubClient]
    ) -> None:
        unknown_queued, unknown_running = await _unknown_kind_jobs(session)
        before = {
            job_id: await raw_generation_job_row(session, job_id) for job_id in (unknown_queued, unknown_running)
        }
        serve_persona(generation_job_service, persona_response(LINE))

        assert await generation_job_service.redrive_unfinished(session) == 0
        await generation_job_service.drain_jobs()

        for job_id, image in before.items():
            assert await raw_generation_job_row(session, job_id) == image
        assert (await session.execute(select(func.count()).select_from(ModelCall))).scalar_one() == 0


class TestNothingToSpeakFor:
    @pytest.mark.asyncio
    async def test_a_retired_persona_is_rejected_without_a_call(
        self, session: AsyncSession, serve_persona: Callable[..., StubClient]
    ) -> None:
        world = _world()
        generated = await generate_floor(session, world, FLOOR, seed_for_world(world))
        persona = generated.personas[0]
        await apply_backfill(session, world, FLOOR, persona.id, _replacement(generated, persona))
        job_id = await _one_job(session, world, persona, JobStatus.QUEUED)
        client = serve_persona(generation_job_service, persona_response(LINE))

        with capture_logs(generation_job_service.LOGGER) as records:
            await generation_job_service.run_generation_job(job_id)

        assert (await reload_generation_job(session, job_id)).status == JobStatus.REJECTED
        assert client.calls == 0
        assert_job_fallback(records, JobStatus.REJECTED)

    @pytest.mark.asyncio
    @pytest.mark.parametrize("floor", [FLOOR, None], ids=["ungenerated-floor", "no-floor-named"])
    async def test_a_missing_floor_is_rejected_without_a_call(
        self, session: AsyncSession, serve_persona: Callable[..., StubClient], floor: int | None
    ) -> None:
        world = _world()
        job = GenerationJob(
            kind=GenerationJobKind.PERSONA,
            world=world,
            rotation=0,
            floor=floor,
            subject=f"persona:{FLOOR}:0",
            status=JobStatus.QUEUED,
        )
        session.add(job)
        await session.commit()
        await session.refresh(job)
        client = serve_persona(generation_job_service, persona_response(LINE))

        with capture_logs(generation_job_service.LOGGER) as records:
            await generation_job_service.run_generation_job(job.id)

        assert (await reload_generation_job(session, job.id)).status == JobStatus.REJECTED
        assert client.calls == 0
        assert_job_fallback(records, JobStatus.REJECTED, "the persona is retired or gone")


class TestTheClaim:
    @pytest.mark.asyncio
    async def test_two_tasks_on_one_job_make_one_call(self, session: AsyncSession) -> None:
        world, persona, job_id = await _floor_and_one_job(session)
        client = StubClient(persona_response(LINE))

        await asyncio.gather(
            generation_job_service.run_generation_job(job_id, client),
            generation_job_service.run_generation_job(job_id, client),
        )

        assert client.calls == 1
        assert len(await model_calls_for(session, job_id)) == 1
        assert _entry(await _stored_document(session, world, FLOOR), persona.id)["text"] == LINE


class TestTheSharedCap:
    @pytest.mark.asyncio
    async def test_queue_wait_on_the_semaphore_does_not_count_against_the_bound(
        self, session: AsyncSession, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        # Long enough that the stub call and its model_call row write fit inside
        # it on a loaded CI worker; the job then queues for 1.5x this.
        bound = 1.0
        monkeypatch.setattr(settings, "persona_job_bound_s", bound)
        world, _, job_id = await _floor_and_one_job(session)
        client = StubClient(persona_response(LINE))
        semaphore = invention_service.model_call_semaphore()
        async with semaphore.slot(), semaphore.slot():
            task = asyncio.create_task(generation_job_service.run_generation_job(job_id, client))
            await _until_every_prompt_is_hashed(session, world, 1)
            await asyncio.sleep(bound * 1.5)
            assert client.calls == 0, "the job reached the model while the shared cap was full"
        await task

        assert (await reload_generation_job(session, job_id)).status == JobStatus.GRANTED


class TestObservability:
    @pytest.mark.asyncio
    async def test_a_granted_job_logs_its_context_and_marks_the_floor_for_refresh(self, session: AsyncSession) -> None:
        world, persona, job_id = await _floor_and_one_job(session)

        with capture_logs(generation_job_service.LOGGER, logging.INFO) as records:
            await generation_job_service.run_generation_job(job_id, StubClient(persona_response(LINE)))

        [completed] = logged_named(records, "generation_job_completed")
        assert extra_log_fields(completed) == set(get_logging_context()) | JOB_CONTEXT_FIELDS
        assert logged_text(completed, "job_id") == str(job_id)
        assert logged_text(completed, "subject") == persona.id
        assert logged_text(completed, "world") == world
        assert logged_number(completed, "rotation") == 0
        assert logged_number(completed, "attempts") == 1
        assert link_service.refreshes_due() == [FLOOR]

    @pytest.mark.asyncio
    async def test_a_rejected_job_logs_its_context_and_a_reason(self, session: AsyncSession) -> None:
        _, _, job_id = await _floor_and_one_job(session)

        with capture_logs(generation_job_service.LOGGER, logging.INFO) as records:
            await generation_job_service.run_generation_job(job_id, StubClient('{"nope": true}'))

        [rejected] = logged_named(records, "generation_job_rejected")
        assert extra_log_fields(rejected) == set(get_logging_context()) | JOB_CONTEXT_FIELDS | {"reason"}
        assert link_service.refreshes_due() == []

    @pytest.mark.asyncio
    @pytest.mark.usefixtures("no_backoff")
    async def test_a_failed_job_logs_its_context_and_a_reason(self, session: AsyncSession) -> None:
        _, _, job_id = await _floor_and_one_job(session)

        with capture_logs(generation_job_service.LOGGER, logging.INFO) as records:
            await generation_job_service.run_generation_job(job_id, StubClient(httpx.ConnectError("refused")))

        [failed] = logged_named(records, "generation_job_failed")
        assert extra_log_fields(failed) == set(get_logging_context()) | JOB_CONTEXT_FIELDS | {"reason"}
        assert link_service.refreshes_due() == []

    @pytest.mark.asyncio
    async def test_a_lost_claim_is_logged_and_writes_nothing(self, session: AsyncSession) -> None:
        """A redrive that reset the row mid-flight wins; this job's terminal CAS writes nothing."""
        world, persona, job_id = await _floor_and_one_job(session)
        gated = GatedClient(persona_response(LINE))

        with capture_logs(generation_job_service.LOGGER) as records:
            task = asyncio.create_task(generation_job_service.run_generation_job(job_id, gated))
            await asyncio.wait_for(gated.entered.wait(), POLL_BOUND_S)
            await session.execute(
                update(GenerationJob).where(col(GenerationJob.id) == job_id).values(status=JobStatus.QUEUED)
            )
            await session.commit()
            gated.release()
            await task

        assert "generation_job_claim_lost" in logged_events(records)
        assert (await reload_generation_job(session, job_id)).status == JobStatus.QUEUED
        assert _entry(await _stored_document(session, world, FLOOR), persona.id)["text"] == LINE


MARA = "Mara"
NAME = "Where Mara Fell"
"""Short enough to be both a floor's name and a persona's line, so one script serves both prompts."""

STAIR_SECTION_HEADING = f"## {STAIR_RECORD_HEADING}"


def _persona_prompt(document: Floor, persona: Persona, stair_record: str | None = None) -> str:
    """The persona prompt the handler builds for ``persona``, with or without the floor's slice."""
    return build_persona_prompt(
        PersonaPromptInput(
            name=persona.name,
            archetype=persona.archetype,
            disposition=persona.disposition,
            room_kind=backfill_service.room_kind(document, persona.room),
            world_flavor=settings.world_flavor,
            stair_record=stair_record,
        )
    )


async def _touched_floor(session: AsyncSession) -> tuple[str, Floor, list[GenerationJob]]:
    """A rotation-one floor the previous run touched, with its jobs enqueued by generation and left ``queued``."""
    world = _world()
    await touched_record(session, FLOOR, world=world, killed=MARA)
    generated, jobs = await _queued_floor(session, world)
    return world, generated, jobs


async def _floor_name_job(session: AsyncSession) -> tuple[str, Floor, UUID]:
    world, generated, jobs = await _touched_floor(session)
    [job] = jobs_of_kind(jobs, GenerationJobKind.FLOOR_NAME)
    return world, generated, job.id


async def _section(session: AsyncSession, world: str, rotation: int = 1) -> str | None:
    return floor_section(await turn.previous_run(session, world, rotation), FLOOR)


class TestThePersonaPromptCarriesTheStair:
    """RFC 0010 A3: from rotation one, a persona job asks with its floor's slice of the previous run."""

    @pytest.mark.asyncio
    async def test_a_rotation_one_persona_on_a_touched_floor_is_asked_with_the_slice(
        self, session: AsyncSession
    ) -> None:
        world, generated, jobs = await _touched_floor(session)
        job = jobs_of_kind(jobs, GenerationJobKind.PERSONA)[0]
        persona = generated.persona(job.subject)
        assert persona is not None

        await generation_job_service.run_generation_job(job.id, StubClient(persona_response(LINE)))

        [call] = await model_calls_for(session, job.id)
        system, user = prompt_system_and_user(call.prompt)
        assert system.count(STAIR_RECORD_HEADING) == 1
        assert STAIR_RECORD_HEADING not in user
        assert system.index("## The world") < system.index(STAIR_SECTION_HEADING)
        assert f"floor {FLOOR} (the deepest yet)" in system
        assert f"{MARA} (by Old Tam)" in system
        assert call.prompt == _persona_prompt(generated, persona, await _section(session, world))

    @pytest.mark.asyncio
    async def test_a_rotation_zero_persona_is_asked_with_no_slice(self, session: AsyncSession) -> None:
        world, persona, job_id = await _floor_and_one_job(session)
        generated = Floor.model_validate(await _stored_document(session, world, FLOOR))

        await generation_job_service.run_generation_job(job_id, StubClient(persona_response(LINE)))

        [call] = await model_calls_for(session, job_id)
        assert call.prompt == _persona_prompt(generated, persona)
        assert STAIR_RECORD_HEADING not in call.prompt

    @pytest.mark.asyncio
    async def test_a_rotation_zero_persona_after_the_wheel_turned_is_asked_with_no_slice(
        self, session: AsyncSession
    ) -> None:
        world, persona, job_id = await _floor_and_one_job(session)
        generated = Floor.model_validate(await _stored_document(session, world, FLOOR))
        await touched_record(session, FLOOR, world=world, killed=MARA)

        await generation_job_service.run_generation_job(job_id, StubClient(persona_response(LINE)))

        [call] = await model_calls_for(session, job_id)
        assert call.prompt == _persona_prompt(generated, persona)

    @pytest.mark.asyncio
    async def test_a_rotation_one_floor_the_previous_run_never_reached_is_asked_with_no_slice(
        self, session: AsyncSession
    ) -> None:
        world = _world()
        await touched_record(session, 1, world=world)
        generated, jobs = await _queued_floor(session, world)
        assert jobs_of_kind(jobs, GenerationJobKind.FLOOR_NAME) == []
        job = jobs_of_kind(jobs, GenerationJobKind.PERSONA)[0]
        persona = generated.persona(job.subject)
        assert persona is not None

        await generation_job_service.run_generation_job(job.id, StubClient(persona_response(LINE)))

        [call] = await model_calls_for(session, job.id)
        assert call.prompt == _persona_prompt(generated, persona)


class TestTheFloorName:
    """RFC 0010 A3: a touched floor's name is asked once, from what happened there, and written once."""

    @pytest.mark.asyncio
    async def test_a_granted_name_is_stored_and_nothing_else_moves(self, session: AsyncSession) -> None:
        world, _, job_id = await _floor_name_job(session)
        before = await _stored_document(session, world, FLOOR, rotation=1)

        await generation_job_service.run_generation_job(job_id, StubClient(persona_response(NAME)))

        assert await _stored_document(session, world, FLOOR, rotation=1) == before | {"name": NAME}
        job = await reload_generation_job(session, job_id)
        assert job.status == JobStatus.GRANTED
        assert job.text == NAME
        assert job.response_json == {"raw": persona_response(NAME), "text": NAME}
        [call] = await model_calls_for(session, job_id)
        assert call.kind == ModelCallKind.FLOOR_NAME
        assert call.generation_job_id == job_id
        assert call.event_ids == [f"floor:{FLOOR}"]
        assert call.motif_id is None
        assert call.prompt_hash == job.prompt_hash
        assert link_service.refreshes_due() == [FLOOR]

    @pytest.mark.asyncio
    async def test_the_prompt_says_the_world_once_then_the_slice_then_which_floor(self, session: AsyncSession) -> None:
        world, _, job_id = await _floor_name_job(session)

        await generation_job_service.run_generation_job(job_id, StubClient(persona_response(NAME)))

        [call] = await model_calls_for(session, job_id)
        system, user = prompt_system_and_user(call.prompt)
        assert (system + user).count("## The world") == 1
        assert system.index("## The world") < system.index(STAIR_SECTION_HEADING)
        assert "## Which floor" in user
        section = await _section(session, world)
        assert section is not None
        assert call.prompt == build_floor_name_prompt(
            FloorNamePromptInput(world_flavor=settings.world_flavor, floor=FLOOR, stair_record=section)
        )

    @pytest.mark.asyncio
    async def test_a_name_over_forty_characters_is_rejected_not_cut(self, session: AsyncSession) -> None:
        world, _, job_id = await _floor_name_job(session)
        before = await _stored_document(session, world, FLOOR, rotation=1)
        reply = persona_response("x" * (PERSONA_NAME_MAX_LEN + 1))

        with capture_logs(generation_job_service.LOGGER) as records:
            await generation_job_service.run_generation_job(job_id, StubClient(reply))

        job = await reload_generation_job(session, job_id)
        assert job.status == JobStatus.REJECTED
        assert job.error is not None
        assert str(PERSONA_NAME_MAX_LEN) in job.error
        assert job.response_json == {"raw": reply}
        assert job.text is None
        assert await _stored_document(session, world, FLOOR, rotation=1) == before
        assert_job_fallback(records, JobStatus.REJECTED, job.error, GenerationJobKind.FLOOR_NAME)
        assert link_service.refreshes_due() == []

    @pytest.mark.asyncio
    async def test_an_unusable_reply_is_rejected(self, session: AsyncSession) -> None:
        world, _, job_id = await _floor_name_job(session)

        with capture_logs(generation_job_service.LOGGER) as records:
            await generation_job_service.run_generation_job(job_id, StubClient("I would rather not."))

        assert (await reload_generation_job(session, job_id)).status == JobStatus.REJECTED
        assert "name" not in await _stored_document(session, world, FLOOR, rotation=1)
        assert_job_fallback(records, JobStatus.REJECTED, kind=GenerationJobKind.FLOOR_NAME)

    @pytest.mark.asyncio
    @pytest.mark.usefixtures("no_backoff")
    async def test_an_unreachable_model_fails_the_job_after_its_attempts(self, session: AsyncSession) -> None:
        """A terminal ``failed``: no redrive restarts it, so the floor stays unnamed (no repair path, R2)."""
        world, _, job_id = await _floor_name_job(session)

        with capture_logs(generation_job_service.LOGGER) as records:
            await generation_job_service.run_generation_job(job_id, StubClient(httpx.ConnectError("refused")))

        job = await reload_generation_job(session, job_id)
        assert job.status == JobStatus.FAILED
        assert job.attempts == invention_service.MAX_ATTEMPTS
        assert len(await model_calls_for(session, job_id)) == invention_service.MAX_ATTEMPTS
        assert "name" not in await _stored_document(session, world, FLOOR, rotation=1)
        assert_job_fallback(records, JobStatus.FAILED, kind=GenerationJobKind.FLOOR_NAME)

    @pytest.mark.asyncio
    async def test_a_redrive_after_the_name_landed_finishes_without_a_call(self, session: AsyncSession) -> None:
        world, _, job_id = await _floor_name_job(session)
        assert await apply_floor_name(session, world, FLOOR, 1, NAME) is FloorNameOutcome.APPLIED
        client = StubClient(persona_response("Another Name"))

        with capture_logs(generation_job_service.LOGGER, logging.INFO) as records:
            await generation_job_service.run_generation_job(job_id, client)

        assert (await reload_generation_job(session, job_id)).status == JobStatus.GRANTED
        assert client.calls == 0
        [completed] = logged_named(records, "generation_job_completed")
        assert logged_text(completed, "reason") == generation_job_service.FLOOR_ALREADY_NAMED
        assert (await _stored_document(session, world, FLOOR, rotation=1))["name"] == NAME

    @pytest.mark.asyncio
    async def test_a_name_applied_elsewhere_during_the_call_ends_the_job_granted_without_a_fallback(
        self, session: AsyncSession, session_maker: async_sessionmaker[AsyncSession]
    ) -> None:
        world, _, job_id = await _floor_name_job(session)
        gated = GatedClient(persona_response("Another Name"))

        with capture_logs(generation_job_service.LOGGER, logging.INFO) as records:
            task = asyncio.create_task(generation_job_service.run_generation_job(job_id, gated))
            await asyncio.wait_for(gated.entered.wait(), POLL_BOUND_S)
            async with session_maker() as other:
                assert await apply_floor_name(other, world, FLOOR, 1, NAME) is FloorNameOutcome.APPLIED
            gated.release()
            await task

        job = await reload_generation_job(session, job_id)
        assert job.status == JobStatus.GRANTED
        assert job.text is None
        assert job.response_json == {"raw": persona_response("Another Name")}
        assert "floor_name_job_fallback" not in logged_events(records)
        [completed] = logged_named(records, "generation_job_completed")
        assert logged_text(completed, "reason") == generation_job_service.FLOOR_ALREADY_NAMED
        assert link_service.refreshes_due() == []
        assert (await _stored_document(session, world, FLOOR, rotation=1))["name"] == NAME

    @pytest.mark.asyncio
    async def test_a_floor_deleted_during_the_call_ends_the_job_rejected(
        self, session: AsyncSession, session_maker: async_sessionmaker[AsyncSession]
    ) -> None:
        world, _, job_id = await _floor_name_job(session)
        gated = GatedClient(persona_response(NAME))

        with capture_logs(generation_job_service.LOGGER) as records:
            task = asyncio.create_task(generation_job_service.run_generation_job(job_id, gated))
            await asyncio.wait_for(gated.entered.wait(), POLL_BOUND_S)
            async with session_maker() as other:
                await other.execute(
                    delete(FloorRecord).where(col(FloorRecord.world) == world, col(FloorRecord.rotation) == 1)
                )
                await other.commit()
            gated.release()
            await task

        job = await reload_generation_job(session, job_id)
        assert job.status == JobStatus.REJECTED
        assert job.error == generation_job_service.FLOOR_GONE
        assert_job_fallback(
            records, JobStatus.REJECTED, generation_job_service.FLOOR_GONE, GenerationJobKind.FLOOR_NAME
        )
        assert link_service.refreshes_due() == []

    @pytest.mark.asyncio
    async def test_a_floor_the_record_never_touched_is_rejected_without_a_call(self, session: AsyncSession) -> None:
        world = _world()
        await touched_record(session, 1, world=world)
        generated, _ = await _queued_floor(session, world)
        job_id = await _one_job(session, world, generated.personas[0], JobStatus.QUEUED, GenerationJobKind.FLOOR_NAME)
        client = StubClient(persona_response(NAME))

        with capture_logs(generation_job_service.LOGGER) as records:
            await generation_job_service.run_generation_job(job_id, client)

        job = await reload_generation_job(session, job_id)
        assert job.status == JobStatus.REJECTED
        assert job.error == generation_job_service.FLOOR_NOT_TOUCHED
        assert client.calls == 0
        assert await model_calls_for(session, job_id) == []
        assert_job_fallback(
            records, JobStatus.REJECTED, generation_job_service.FLOOR_NOT_TOUCHED, GenerationJobKind.FLOOR_NAME
        )

    @pytest.mark.asyncio
    async def test_a_floor_that_is_gone_is_rejected_without_a_call(self, session: AsyncSession) -> None:
        world = _world()
        job = GenerationJob(
            kind=GenerationJobKind.FLOOR_NAME,
            world=world,
            rotation=1,
            floor=FLOOR,
            subject=f"floor:{world}:{FLOOR}",
            status=JobStatus.QUEUED,
        )
        session.add(job)
        await session.commit()
        await session.refresh(job)
        client = StubClient(persona_response(NAME))

        with capture_logs(generation_job_service.LOGGER) as records:
            await generation_job_service.run_generation_job(job.id, client)

        reloaded = await reload_generation_job(session, job.id)
        assert reloaded.status == JobStatus.REJECTED
        assert reloaded.error == generation_job_service.FLOOR_GONE
        assert client.calls == 0
        assert_job_fallback(
            records, JobStatus.REJECTED, generation_job_service.FLOOR_GONE, GenerationJobKind.FLOOR_NAME
        )

    @pytest.mark.asyncio
    async def test_a_recorded_capture_written_from_the_same_builder_serves_the_name(
        self, session: AsyncSession, monkeypatch: pytest.MonkeyPatch, tmp_path: Path
    ) -> None:
        """The acceptance's "recorded fixtures serve the floor name", with no committed capture."""
        world, _, job_id = await _floor_name_job(session)
        section = await _section(session, world)
        assert section is not None
        prompt = build_floor_name_prompt(
            FloorNamePromptInput(world_flavor=settings.world_flavor, floor=FLOOR, stair_record=section)
        )
        write_recorded_response(tmp_path, prompt, persona_response(NAME))
        monkeypatch.setattr(
            generation_job_service, "default_model_client", lambda: RecordedModelClient(directory=tmp_path)
        )

        await generation_job_service.run_generation_job(job_id)

        assert (await _stored_document(session, world, FLOOR, rotation=1))["name"] == NAME
        [call] = await model_calls_for(session, job_id)
        assert call.client_kind.value == "recorded"

    @pytest.mark.asyncio
    @pytest.mark.usefixtures("generation_jobs_scheduled")
    async def test_generation_through_the_post_commit_seam_names_the_floor_and_its_personas_speak(
        self, session: AsyncSession, serve_persona: Callable[..., StubClient]
    ) -> None:
        world = _world()
        await touched_record(session, FLOOR, world=world, killed=MARA)
        serve_persona(generation_job_service, persona_response(NAME))

        generated = await generate_floor(
            session, world, FLOOR, seed_for_world(world), GenerationOptions(persona_jobs=True)
        )
        await generation_job_service.drain_jobs()

        stored = await _stored_document(session, world, FLOOR, rotation=1)
        assert stored["name"] == NAME
        assert {entry["id"]: (entry.get("source"), entry["text"]) for entry in stored["personas"]} == {
            persona.id: ("model", NAME) for persona in generated.personas
        }
        jobs = await generation_jobs_for(session, world)
        assert len(jobs_of_kind(jobs, GenerationJobKind.FLOOR_NAME)) == 1
        assert len(jobs_of_kind(jobs, GenerationJobKind.PERSONA)) == len(generated.personas)
        assert {job.status for job in jobs} == {JobStatus.GRANTED}


@pytest.mark.usefixtures("spawn_attributes_on")
class TestABlockedFloorRidesTheJobs:
    """RFC 0012 A2: both jobs revalidate a ``model_dump()`` of what they write over; a block rides it intact.

    ``_apply`` validates ``Persona.model_validate(persona.model_dump() | {"text": ...})``
    and ``_apply_name`` validates ``Floor.model_validate(document.model_dump() | {"name": ...})``.
    ``ContractModel`` drops an unset optional on dump, so a blockless body never
    meets the null-refusing validator, and a blocked one must survive unchanged.
    """

    @pytest.mark.asyncio
    async def test_a_persona_line_lands_on_a_persona_carrying_a_block_and_keeps_it(
        self, session: AsyncSession
    ) -> None:
        world, persona, job_id = await _floor_and_one_job(session)
        before = await _stored_document(session, world, FLOOR)
        assert persona.attributes is not None

        await generation_job_service.run_generation_job(job_id, StubClient(persona_response(LINE)))

        job = await reload_generation_job(session, job_id)
        assert job.status == JobStatus.GRANTED, job.error
        after = await _stored_document(session, world, FLOOR)
        assert _entry(after, persona.id) == _entry(before, persona.id) | {"text": LINE, "source": "model"}
        assert _entry(after, persona.id)["attributes"] == persona.attributes.model_dump(mode="json")
        assert after["spawns"] == before["spawns"]

    @pytest.mark.asyncio
    async def test_a_floor_name_lands_on_a_floor_carrying_blocks_and_nothing_else_moves(
        self, session: AsyncSession
    ) -> None:
        world, generated, job_id = await _floor_name_job(session)
        before = await _stored_document(session, world, FLOOR, rotation=1)
        assert any(spawn.attributes is not None for spawn in generated.spawns)

        await generation_job_service.run_generation_job(job_id, StubClient(persona_response(NAME)))

        job = await reload_generation_job(session, job_id)
        assert job.status == JobStatus.GRANTED, job.error
        assert await _stored_document(session, world, FLOOR, rotation=1) == before | {"name": NAME}


TAUNT_LINE = "The one above me fell quietly. I will not be quiet."


async def _taunt_line_job(session: AsyncSession, status: JobStatus = JobStatus.QUEUED) -> tuple[Floor, UUID]:
    document = await floor_with_bravest(session, _world())
    return document, await seed_taunt_line(session, document, TAUNT_LINE, status, prompt_hash=None)


class TestTheTauntLine:
    """#1256: the boss below's line, written from floor five's document before anybody bests its bravest."""

    @pytest.mark.asyncio
    async def test_a_granted_line_is_stored_with_its_speaker_and_its_call(
        self, session: AsyncSession, serve_persona: Callable[..., StubClient]
    ) -> None:
        document, job_id = await _taunt_line_job(session)
        before = await _stored_document(session, document.world, BRAVEST_FLOOR)
        client = serve_persona(taunt_service, persona_response(TAUNT_LINE))

        with capture_logs(generation_job_service.LOGGER, logging.INFO) as records:
            await generation_job_service.run_generation_job(job_id)

        job = await reload_generation_job(session, job_id)
        assert job.status == JobStatus.GRANTED, job.error
        assert job.text == TAUNT_LINE
        boss_name, boss_archetype = roster.boss_identity(document.seed, 10)
        assert job.response_json == {
            "raw": persona_response(TAUNT_LINE),
            "text": TAUNT_LINE,
            "boss_name": boss_name,
            "boss_archetype": boss_archetype,
        }
        assert client.calls == 1
        [call] = await model_calls_for(session, job_id)
        assert call.kind is ModelCallKind.TAUNT_LINE
        assert call.generation_job_id == job_id
        assert call.event_ids == [f"floor:{BRAVEST_FLOOR}"]
        assert "generation_job_completed" in logged_events(records)
        assert await _stored_document(session, document.world, BRAVEST_FLOOR) == before
        assert link_service.actor_taunt_due() == []

    @pytest.mark.asyncio
    async def test_it_asks_exactly_what_the_on_demand_taunt_asks(
        self, session: AsyncSession, serve_persona: Callable[..., StubClient], actor_factory: Callable[[], str]
    ) -> None:
        document, job_id = await _taunt_line_job(session)
        serve_persona(taunt_service, persona_response(TAUNT_LINE))
        killed = death(BRAVEST_ACTOR, BRAVEST_FLOOR).model_copy(update={"killer": actor_factory()})
        on_demand = await taunt_service.schedule_taunt_for_death(session, document.world, killed)
        await taunt_service.drain_jobs()

        await generation_job_service.run_generation_job(job_id)

        assert on_demand is not None
        [asked] = [call.prompt_hash for call in await model_calls_for(session, on_demand)]
        [prepared] = [call.prompt_hash for call in await model_calls_for(session, job_id)]
        assert prepared == asked
        assert (await reload_generation_job(session, job_id)).prompt_hash == asked

    @pytest.mark.asyncio
    async def test_a_floor_with_no_named_bravest_is_rejected_without_a_call(
        self, session: AsyncSession, serve_persona: Callable[..., StubClient]
    ) -> None:
        document, job_id = await _taunt_line_job(session)
        bravestless = document.model_copy(update={"events": []}).model_dump(mode="json")
        await session.execute(
            update(FloorRecord).where(col(FloorRecord.world) == document.world).values(document=bravestless)
        )
        await session.commit()
        client = serve_persona(taunt_service, persona_response(TAUNT_LINE))

        with capture_logs(generation_job_service.LOGGER) as records:
            await generation_job_service.run_generation_job(job_id)

        assert (await reload_generation_job(session, job_id)).status == JobStatus.REJECTED
        assert client.calls == 0
        assert_job_fallback(
            records, JobStatus.REJECTED, generation_job_service.NO_BRAVEST, kind=GenerationJobKind.TAUNT_LINE
        )

    @pytest.mark.asyncio
    async def test_a_gone_floor_is_rejected_without_a_call(
        self, session: AsyncSession, serve_persona: Callable[..., StubClient]
    ) -> None:
        document, job_id = await _taunt_line_job(session)
        await session.execute(delete(FloorRecord).where(col(FloorRecord.world) == document.world))
        await session.commit()
        client = serve_persona(taunt_service, persona_response(TAUNT_LINE))

        await generation_job_service.run_generation_job(job_id)

        job = await reload_generation_job(session, job_id)
        assert (job.status, job.error) == (JobStatus.REJECTED, generation_job_service.NO_BRAVEST)
        assert client.calls == 0

    @pytest.mark.asyncio
    @pytest.mark.parametrize(
        "reply",
        ['{"nope": true}', persona_response("x" * (PERSONA_TEXT_MAX_LEN + 1))],
        ids=["no-text", "too-long"],
    )
    async def test_an_unusable_reply_is_rejected(
        self, session: AsyncSession, serve_persona: Callable[..., StubClient], reply: str
    ) -> None:
        _, job_id = await _taunt_line_job(session)
        serve_persona(taunt_service, reply)

        await generation_job_service.run_generation_job(job_id)

        job = await reload_generation_job(session, job_id)
        assert (job.status, job.text, job.response_json) == (JobStatus.REJECTED, None, {"raw": reply})
        assert job.error

    @pytest.mark.asyncio
    @pytest.mark.usefixtures("no_backoff")
    async def test_an_unreachable_model_fails_the_job(
        self, session: AsyncSession, serve_persona: Callable[..., StubClient]
    ) -> None:
        _, job_id = await _taunt_line_job(session)
        serve_persona(taunt_service, httpx.ConnectError("connection refused"))

        with capture_logs(generation_job_service.LOGGER) as records:
            await generation_job_service.run_generation_job(job_id)

        job = await reload_generation_job(session, job_id)
        assert (job.status, job.attempts) == (JobStatus.FAILED, invention_service.MAX_ATTEMPTS)
        assert "connection refused" in str(job.error)
        assert_job_fallback(records, JobStatus.FAILED, kind=GenerationJobKind.TAUNT_LINE)

    @pytest.mark.asyncio
    async def test_a_line_left_running_is_redriven(
        self, session: AsyncSession, serve_persona: Callable[..., StubClient]
    ) -> None:
        _, job_id = await _taunt_line_job(session, JobStatus.RUNNING)
        serve_persona(taunt_service, persona_response(TAUNT_LINE))

        assert await generation_job_service.redrive_unfinished(session) == 1
        await generation_job_service.drain_jobs()

        assert (await reload_generation_job(session, job_id)).status == JobStatus.GRANTED
