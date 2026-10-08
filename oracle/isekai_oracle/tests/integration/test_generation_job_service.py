"""A floor's personas get a live line each, through the shared ``generation_job`` table (RFC 0010 S3, #528).

The model is never live (D-LLM): every reply is a ``StubClient`` or
``GatedClient`` script, or a ``RecordedModelClient`` reading a capture the test
wrote from the same builder the handler calls. Jobs start through the real
post-commit seam where the test is about the start path (the opt-in
``persona_jobs_scheduled`` fixture), and are driven by hand where the test is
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
from sqlalchemy import update
from sqlalchemy.ext.asyncio import AsyncSession, async_sessionmaker
from sqlmodel import col

from isekai_oracle.contract.floor import PERSONA_TEXT_MAX_LEN, Floor, Persona
from isekai_oracle.core.config import settings
from isekai_oracle.core.logging import get_logging_context
from isekai_oracle.floors import curves, personas
from isekai_oracle.floors.service import (
    GenerationOptions,
    PersonaTextOutcome,
    apply_backfill,
    apply_persona_text,
    generate_floor,
    seed_for_world,
)
from isekai_oracle.invention import service as invention_service
from isekai_oracle.invention.client import RecordedModelClient
from isekai_oracle.invention.messages import prompt_messages
from isekai_oracle.invention.prompt import PersonaPromptInput, build_persona_prompt
from isekai_oracle.models.generation_job import GenerationJob, GenerationJobKind
from isekai_oracle.models.invention_job import JobStatus
from isekai_oracle.models.model_call import ModelCallKind, ModelCallOutcome
from isekai_oracle.services import backfill_service, generation_job_service, link_service
from isekai_oracle.tests.helpers.invention import (
    GatedClient,
    StubClient,
    generation_jobs_for,
    model_calls_for,
    reload_generation_job,
    write_recorded_response,
)
from isekai_oracle.tests.helpers.logs import capture_logs, logged_events, logged_number, logged_text
from isekai_oracle.tests.integration.conftest import (
    FLOOR,
    _stored_document,
    extra_log_fields,
    persona_response,
)

WORLD = "generation-job-world"

DEEP_FLOOR = 8
"""Four personas, so more jobs than the shared semaphore's two slots."""

LINE = "I trim these wicks before anyone comes down, and you are early."
OTHER_LINE = "Somebody else already wrote what I say here."

JOB_CONTEXT_FIELDS = {"job_id", "kind", "world", "floor", "rotation", "subject", "attempts"}
FALLBACK_FIELDS = JOB_CONTEXT_FIELDS | {"reason", "status"}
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


async def _one_job(session: AsyncSession, world: str, persona: Persona, status: JobStatus) -> UUID:
    """A single ``generation_job`` row for ``persona`` on a floor generated with the gate off."""
    job = GenerationJob(
        kind=GenerationJobKind.PERSONA,
        world=world,
        rotation=personas.persona_rotation(persona.id),
        floor=FLOOR,
        subject=persona.id,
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


def _events(records: list[logging.LogRecord], event: str) -> list[logging.LogRecord]:
    return [record for record in records if record.getMessage() == event]


def _assert_fallback(records: list[logging.LogRecord], status: JobStatus, reason: str | None = None) -> None:
    """``persona_job_fallback`` was logged once, with exactly the job context plus ``reason`` and ``status``."""
    [fallback] = _events(records, "persona_job_fallback")
    assert fallback.levelno == logging.WARNING
    assert extra_log_fields(fallback) == set(get_logging_context()) | FALLBACK_FIELDS
    assert logged_text(fallback, "status") == status.value
    assert logged_text(fallback, "kind") == GenerationJobKind.PERSONA.value
    if reason is not None:
        assert logged_text(fallback, "reason") == reason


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
    @pytest.mark.usefixtures("persona_jobs_scheduled")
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
        assert len(jobs) == curves.persona_count(FLOOR)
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
    @pytest.mark.usefixtures("persona_jobs_scheduled")
    async def test_jobs_that_all_read_before_any_apply_all_land(
        self, session: AsyncSession, serve_persona: Callable[..., StubClient]
    ) -> None:
        world = _world()
        serve_persona(generation_job_service, persona_response(LINE))
        semaphore = invention_service.model_call_semaphore()
        await semaphore.acquire()
        await semaphore.acquire()
        try:
            generated = await generate_floor(
                session, world, DEEP_FLOOR, seed_for_world(world), GenerationOptions(persona_jobs=True)
            )
            await _until_every_prompt_is_hashed(session, world, len(generated.personas))
        finally:
            semaphore.release()
            semaphore.release()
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
        [completed] = _events(records, "generation_job_completed")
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
        _assert_fallback(records, JobStatus.REJECTED, "the persona is retired or gone")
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
        _assert_fallback(records, JobStatus.FAILED)
        assert logged_number(_events(records, "persona_job_fallback")[0], "attempts") == invention_service.MAX_ATTEMPTS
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
        assert "persona_job_bound_s" in job.error
        assert job.attempts == hanging.calls == 1
        assert await model_calls_for(session, job_id) == []
        assert await _stored_document(session, world, FLOOR) == before
        _assert_fallback(records, JobStatus.FAILED)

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
        _assert_fallback(records, JobStatus.FAILED)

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
        _assert_fallback(records, JobStatus.REJECTED)
        assert link_service.refreshes_due() == []

    @pytest.mark.asyncio
    @pytest.mark.usefixtures("no_backoff", "persona_jobs_scheduled")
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
        _assert_fallback(records, JobStatus.REJECTED)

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
        _assert_fallback(records, JobStatus.REJECTED, "the persona is retired or gone")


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
        await semaphore.acquire()
        await semaphore.acquire()
        try:
            task = asyncio.create_task(generation_job_service.run_generation_job(job_id, client))
            await _until_every_prompt_is_hashed(session, world, 1)
            await asyncio.sleep(bound * 1.5)
            assert client.calls == 0, "the job reached the model while the shared cap was full"
        finally:
            semaphore.release()
            semaphore.release()
        await task

        assert (await reload_generation_job(session, job_id)).status == JobStatus.GRANTED


class TestObservability:
    @pytest.mark.asyncio
    async def test_a_granted_job_logs_its_context_and_marks_the_floor_for_refresh(self, session: AsyncSession) -> None:
        world, persona, job_id = await _floor_and_one_job(session)

        with capture_logs(generation_job_service.LOGGER, logging.INFO) as records:
            await generation_job_service.run_generation_job(job_id, StubClient(persona_response(LINE)))

        [completed] = _events(records, "generation_job_completed")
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

        [rejected] = _events(records, "generation_job_rejected")
        assert extra_log_fields(rejected) == set(get_logging_context()) | JOB_CONTEXT_FIELDS | {"reason"}
        assert link_service.refreshes_due() == []

    @pytest.mark.asyncio
    @pytest.mark.usefixtures("no_backoff")
    async def test_a_failed_job_logs_its_context_and_a_reason(self, session: AsyncSession) -> None:
        _, _, job_id = await _floor_and_one_job(session)

        with capture_logs(generation_job_service.LOGGER, logging.INFO) as records:
            await generation_job_service.run_generation_job(job_id, StubClient(httpx.ConnectError("refused")))

        [failed] = _events(records, "generation_job_failed")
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
