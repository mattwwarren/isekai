"""The account from above: one ``account`` generation job per turn, written back to the world (RFC 0010 A4, #532).

The job is enqueued for real: ``touched_record`` and ``die`` turn the wheel
through ``turn.turn_world``, so the hook runs, with the live-mode gate on (in
the default ``recorded`` mode no account job is queued at all). The model is
never live (D-LLM): every reply is a ``StubClient`` or ``GatedClient`` script,
or a ``RecordedModelClient`` reading a capture the test wrote from the same
builder the handler calls. Whatever goes wrong, the world keeps the paragraph
it had.
"""

from __future__ import annotations

import asyncio
import logging
from collections.abc import Callable
from pathlib import Path
from uuid import UUID, uuid4

import httpx
import pytest
from sqlalchemy.ext.asyncio import AsyncSession, async_sessionmaker

from isekai_oracle.contract.link_message import MAX_ACCOUNT_TEXT_LEN, Account
from isekai_oracle.core.config import settings
from isekai_oracle.floors import turn
from isekai_oracle.invention import service as invention_service
from isekai_oracle.invention.client import RecordedModelClient
from isekai_oracle.invention.prompt import STAIR_RECORD_HEADING, AccountPromptInput, build_account_prompt
from isekai_oracle.models.generation_job import GenerationJobKind
from isekai_oracle.models.invention_job import JobStatus
from isekai_oracle.models.model_call import ModelCallClientKind, ModelCallKind
from isekai_oracle.motifs.run_summary import record_section
from isekai_oracle.services import generation_job_service, run_service
from isekai_oracle.tests.helpers.invention import (
    GatedClient,
    StubClient,
    generation_jobs_for,
    jobs_of_kind,
    model_calls_for,
    prompt_system_and_user,
    reload_generation_job,
    write_recorded_response,
)
from isekai_oracle.tests.helpers.logs import (
    assert_job_fallback,
    capture_logs,
    logged_events,
    logged_named,
    logged_text,
)
from isekai_oracle.tests.integration.conftest import (
    KILLER,
    PARAGRAPH,
    commit_world_record,
    die,
    persona_response,
    run_ended_payload,
    seed_run,
    touched_record,
    turn_and_commit,
    world_record_row,
)

FLOOR = 3
MARA = "Mara"
SECOND_PARAGRAPH = "We say two have gone down now, and floor 3 still keeps what it takes."
POLL_BOUND_S = 5.0

SHIPPED = Account(rotation=0, text=turn.SHIPPED_ACCOUNT)


@pytest.fixture(autouse=True)
def gate_on(monkeypatch: pytest.MonkeyPatch) -> None:
    """The live-mode gate the account job is enqueued under; no test here reaches a live model."""
    monkeypatch.setattr(settings, "oracle_model_mode", "live")


def _world() -> str:
    return f"account-world-{uuid4().hex[:8]}"


async def _account_job_ids(session: AsyncSession, world: str) -> list[UUID]:
    """The world's account jobs, in rotation order."""
    jobs = jobs_of_kind(await generation_jobs_for(session, world), GenerationJobKind.ACCOUNT)
    return [job.id for job in sorted(jobs, key=lambda job: job.rotation)]


async def _turn_and_queue(session: AsyncSession, world: str, *floors: int, killed: str | None = MARA) -> UUID:
    """Turn ``world``'s wheel by a death whose record touched ``floors``; return the account job that turn queued."""
    rotation = await touched_record(session, *floors, world=world, killed=killed if floors else None)
    jobs = jobs_of_kind(await generation_jobs_for(session, world), GenerationJobKind.ACCOUNT)
    [job] = [job for job in jobs if job.rotation == rotation]
    assert job.status == JobStatus.QUEUED
    return job.id


async def _expected_prompt(session: AsyncSession, world: str, rotation: int, previous: str) -> str:
    """The prompt the handler builds for ``rotation``'s job, from the same builder and the same record."""
    section = record_section(await turn.previous_run(session, world, rotation))
    assert section is not None
    return build_account_prompt(
        AccountPromptInput(world_flavor=settings.world_flavor, previous=previous, stair_record=section)
    )


async def _stored_account(session_maker: async_sessionmaker[AsyncSession], world: str) -> str | None:
    row = await world_record_row(session_maker, world)
    assert row is not None
    return row.account


class TestThePromptCarriesThePreviousParagraphAndTheRecord:
    """AC1: the prompt is the previous served paragraph and the whole previous run."""

    @pytest.mark.asyncio
    async def test_the_prompt_carries_the_shipped_paragraph_and_the_record_at_rotation_one(
        self, session: AsyncSession
    ) -> None:
        world = _world()
        job_id = await _turn_and_queue(session, world, FLOOR)

        await generation_job_service.run_generation_job(job_id, StubClient(persona_response(PARAGRAPH)))

        [call] = await model_calls_for(session, job_id)
        assert call.prompt == await _expected_prompt(session, world, 1, turn.SHIPPED_ACCOUNT)
        system, user = prompt_system_and_user(call.prompt)
        assert f"floor {FLOOR}: {MARA} (by Old Tam)" in system
        assert system.count(f"## {STAIR_RECORD_HEADING}") == 1
        assert turn.SHIPPED_ACCOUNT in user

    @pytest.mark.asyncio
    async def test_the_second_turns_prompt_carries_the_first_turns_served_paragraph(
        self, session: AsyncSession
    ) -> None:
        world = _world()
        first = await _turn_and_queue(session, world, FLOOR)
        await generation_job_service.run_generation_job(first, StubClient(persona_response(PARAGRAPH)))
        second = await _turn_and_queue(session, world, FLOOR + 1, killed=None)

        await generation_job_service.run_generation_job(second, StubClient(persona_response(SECOND_PARAGRAPH)))

        [call] = await model_calls_for(session, second)
        assert call.prompt == await _expected_prompt(session, world, 2, PARAGRAPH)
        assert await turn.served_account(session, world) == Account(rotation=2, text=SECOND_PARAGRAPH)

    @pytest.mark.asyncio
    @pytest.mark.usefixtures("no_backoff")
    async def test_a_failed_first_job_leaves_the_second_prompt_on_the_shipped_paragraph(
        self, session: AsyncSession
    ) -> None:
        world = _world()
        first = await _turn_and_queue(session, world, FLOOR)
        await generation_job_service.run_generation_job(first, StubClient(httpx.ConnectError("refused")))
        assert (await reload_generation_job(session, first)).status == JobStatus.FAILED
        second = await _turn_and_queue(session, world, FLOOR + 1, killed=None)

        await generation_job_service.run_generation_job(second, StubClient(persona_response(SECOND_PARAGRAPH)))

        [call] = await model_calls_for(session, second)
        assert call.prompt == await _expected_prompt(session, world, 2, turn.SHIPPED_ACCOUNT)


class TestTheParagraphIsStored:
    """AC2: a granted paragraph is the contract's ``Account`` for its rotation, never clipped."""

    @pytest.mark.asyncio
    async def test_a_granted_paragraph_is_stored_as_the_contracts_account_for_its_rotation(
        self, session: AsyncSession, session_maker: async_sessionmaker[AsyncSession]
    ) -> None:
        world = _world()
        job_id = await _turn_and_queue(session, world, FLOOR)
        reply = persona_response(PARAGRAPH)

        await generation_job_service.run_generation_job(job_id, StubClient(reply))

        assert await _stored_account(session_maker, world) == Account(rotation=1, text=PARAGRAPH).model_dump_json()
        assert await turn.served_account(session, world) == Account(rotation=1, text=PARAGRAPH)
        row = await world_record_row(session_maker, world)
        assert row is not None
        assert (row.rotation, row.turning) == (1, False)
        job = await reload_generation_job(session, job_id)
        assert job.status == JobStatus.GRANTED
        assert job.text == PARAGRAPH
        assert job.response_json == {"raw": reply, "text": PARAGRAPH}

    @pytest.mark.asyncio
    async def test_exactly_600_characters_is_stored(self, session: AsyncSession) -> None:
        world = _world()
        job_id = await _turn_and_queue(session, world, FLOOR)
        text = "w" * MAX_ACCOUNT_TEXT_LEN

        await generation_job_service.run_generation_job(job_id, StubClient(persona_response(text)))

        assert (await reload_generation_job(session, job_id)).status == JobStatus.GRANTED
        assert await turn.served_account(session, world) == Account(rotation=1, text=text)

    @pytest.mark.asyncio
    async def test_601_characters_is_rejected_not_cut(
        self, session: AsyncSession, session_maker: async_sessionmaker[AsyncSession]
    ) -> None:
        world = _world()
        job_id = await _turn_and_queue(session, world, FLOOR)
        reply = persona_response("w" * (MAX_ACCOUNT_TEXT_LEN + 1))

        with capture_logs(generation_job_service.LOGGER) as records:
            await generation_job_service.run_generation_job(job_id, StubClient(reply))

        job = await reload_generation_job(session, job_id)
        assert job.status == JobStatus.REJECTED
        assert job.error is not None
        assert str(MAX_ACCOUNT_TEXT_LEN) in job.error
        assert job.response_json == {"raw": reply}
        assert job.text is None
        assert await _stored_account(session_maker, world) is None
        assert_job_fallback(records, JobStatus.REJECTED, job.error, GenerationJobKind.ACCOUNT)


class TestAFailureKeepsThePreviousParagraph:
    """AC3: whatever goes wrong, the world serves what it served, and the turn was never held."""

    @pytest.mark.asyncio
    @pytest.mark.usefixtures("no_backoff")
    async def test_an_unreachable_model_leaves_the_previous_paragraph_and_logs(
        self, session: AsyncSession, session_maker: async_sessionmaker[AsyncSession]
    ) -> None:
        world = _world()
        job_id = await _turn_and_queue(session, world, FLOOR)

        with capture_logs(generation_job_service.LOGGER) as records:
            await generation_job_service.run_generation_job(job_id, StubClient(httpx.ConnectError("refused")))

        job = await reload_generation_job(session, job_id)
        assert job.status == JobStatus.FAILED
        assert job.attempts == invention_service.MAX_ATTEMPTS
        assert len(await model_calls_for(session, job_id)) == invention_service.MAX_ATTEMPTS
        assert await _stored_account(session_maker, world) is None
        assert await turn.served_account(session, world) == SHIPPED
        assert_job_fallback(records, JobStatus.FAILED, kind=GenerationJobKind.ACCOUNT)

    @pytest.mark.asyncio
    async def test_an_unusable_reply_is_rejected(
        self, session: AsyncSession, session_maker: async_sessionmaker[AsyncSession]
    ) -> None:
        world = _world()
        job_id = await _turn_and_queue(session, world, FLOOR)

        with capture_logs(generation_job_service.LOGGER) as records:
            await generation_job_service.run_generation_job(job_id, StubClient("I would rather not."))

        job = await reload_generation_job(session, job_id)
        assert job.status == JobStatus.REJECTED
        assert job.response_json == {"raw": "I would rather not."}
        assert await _stored_account(session_maker, world) is None
        assert_job_fallback(records, JobStatus.REJECTED, kind=GenerationJobKind.ACCOUNT)

    @pytest.mark.asyncio
    async def test_a_record_less_turn_is_rejected_without_a_call(
        self, session: AsyncSession, session_maker: async_sessionmaker[AsyncSession]
    ) -> None:
        """A command turn names no run, so it has no record to tell: queued like any turn, rejected unasked."""
        world = _world()
        await turn_and_commit(session_maker, world)
        [job_id] = await _account_job_ids(session, world)
        client = StubClient(persona_response(PARAGRAPH))

        with capture_logs(generation_job_service.LOGGER) as records:
            await generation_job_service.run_generation_job(job_id, client)

        job = await reload_generation_job(session, job_id)
        assert job.status == JobStatus.REJECTED
        assert job.error == generation_job_service.ACCOUNT_NO_RECORD
        assert client.calls == 0
        assert await model_calls_for(session, job_id) == []
        assert_job_fallback(
            records, JobStatus.REJECTED, generation_job_service.ACCOUNT_NO_RECORD, GenerationJobKind.ACCOUNT
        )

    @pytest.mark.asyncio
    async def test_an_empty_record_with_no_depth_is_rejected_without_a_call(self, session: AsyncSession) -> None:
        world = _world()
        job_id = await _turn_and_queue(session, world)
        client = StubClient(persona_response(PARAGRAPH))

        await generation_job_service.run_generation_job(job_id, client)

        job = await reload_generation_job(session, job_id)
        assert job.status == JobStatus.REJECTED
        assert job.error == generation_job_service.ACCOUNT_NO_RECORD
        assert client.calls == 0

    @pytest.mark.asyncio
    async def test_a_depth_only_record_is_asked(self, session: AsyncSession) -> None:
        """A run that recorded nothing but went six floors down: the account says how deep (RFC 0010 Epic III)."""
        await die(session, "run:deep", deepest_floor=6)
        [job_id] = await _account_job_ids(session, settings.world_id)
        client = StubClient(persona_response(PARAGRAPH))

        await generation_job_service.run_generation_job(job_id, client)

        assert client.calls == 1
        [call] = await model_calls_for(session, job_id)
        system, _ = prompt_system_and_user(call.prompt)
        assert "deepest floor: 6" in system
        assert (await reload_generation_job(session, job_id)).status == JobStatus.GRANTED

    @pytest.mark.asyncio
    async def test_a_job_for_a_rotation_the_wheel_has_passed_is_rejected_without_a_call(
        self, session: AsyncSession, session_maker: async_sessionmaker[AsyncSession]
    ) -> None:
        world = _world()
        job_id = await _turn_and_queue(session, world, FLOOR)
        await turn_and_commit(session_maker, world)
        client = StubClient(persona_response(PARAGRAPH))

        with capture_logs(generation_job_service.LOGGER) as records:
            await generation_job_service.run_generation_job(job_id, client)

        job = await reload_generation_job(session, job_id)
        assert job.status == JobStatus.REJECTED
        assert job.error == generation_job_service.ACCOUNT_SUPERSEDED
        assert client.calls == 0
        assert await _stored_account(session_maker, world) is None
        assert_job_fallback(
            records, JobStatus.REJECTED, generation_job_service.ACCOUNT_SUPERSEDED, GenerationJobKind.ACCOUNT
        )

    @pytest.mark.asyncio
    async def test_a_job_superseded_during_the_call_does_not_overwrite(
        self, session: AsyncSession, session_maker: async_sessionmaker[AsyncSession]
    ) -> None:
        """R8, the documented limit: the late paragraph is dropped, so that run's contribution is lost."""
        world = _world()
        job_id = await _turn_and_queue(session, world, FLOOR)
        reply = persona_response(PARAGRAPH)
        gated = GatedClient(reply)
        newer = Account(rotation=2, text=SECOND_PARAGRAPH)

        with capture_logs(generation_job_service.LOGGER) as records:
            task = asyncio.create_task(generation_job_service.run_generation_job(job_id, gated))
            await asyncio.wait_for(gated.entered.wait(), POLL_BOUND_S)
            await commit_world_record(session_maker, world, rotation=2, account=newer)
            gated.release()
            await task

        job = await reload_generation_job(session, job_id)
        assert job.status == JobStatus.REJECTED
        assert job.error == generation_job_service.ACCOUNT_SUPERSEDED
        assert job.response_json == {"raw": reply}
        assert await turn.served_account(session, world) == newer
        assert_job_fallback(
            records, JobStatus.REJECTED, generation_job_service.ACCOUNT_SUPERSEDED, GenerationJobKind.ACCOUNT
        )

    @pytest.mark.asyncio
    async def test_a_redriven_job_whose_paragraph_already_landed_finishes_without_a_call(
        self, session: AsyncSession, session_maker: async_sessionmaker[AsyncSession]
    ) -> None:
        world = _world()
        job_id = await _turn_and_queue(session, world, FLOOR)
        landed = Account(rotation=1, text=PARAGRAPH)
        await commit_world_record(session_maker, world, rotation=1, account=landed)
        client = StubClient(persona_response(SECOND_PARAGRAPH))

        with capture_logs(generation_job_service.LOGGER, logging.INFO) as records:
            await generation_job_service.run_generation_job(job_id, client)

        assert (await reload_generation_job(session, job_id)).status == JobStatus.GRANTED
        assert client.calls == 0
        assert "account_job_fallback" not in logged_events(records)
        [completed] = logged_named(records, "generation_job_completed")
        assert logged_text(completed, "reason") == generation_job_service.ACCOUNT_ALREADY_APPLIED
        assert await _stored_account(session_maker, world) == landed.model_dump_json()

    @pytest.mark.asyncio
    async def test_the_early_exit_holds_after_the_wheel_has_moved_on(
        self, session: AsyncSession, session_maker: async_sessionmaker[AsyncSession]
    ) -> None:
        world = _world()
        job_id = await _turn_and_queue(session, world, FLOOR)
        await commit_world_record(session_maker, world, rotation=2, account=Account(rotation=1, text=PARAGRAPH))
        client = StubClient(persona_response(SECOND_PARAGRAPH))

        await generation_job_service.run_generation_job(job_id, client)

        assert (await reload_generation_job(session, job_id)).status == JobStatus.GRANTED
        assert client.calls == 0

    @pytest.mark.asyncio
    @pytest.mark.usefixtures("no_backoff", "persona_jobs_scheduled")
    async def test_a_failed_account_job_never_holds_the_turn(
        self,
        session: AsyncSession,
        session_maker: async_sessionmaker[AsyncSession],
        serve_persona: Callable[..., StubClient],
    ) -> None:
        serve_persona(generation_job_service, httpx.ConnectError("refused"))
        await seed_run(session, "run:failing", [KILLER])

        outcome = await run_service.close_run(session, settings.world_id, run_ended_payload("run:failing"))
        await generation_job_service.drain_jobs()

        assert outcome.rotation == 1
        row = await world_record_row(session_maker, settings.world_id)
        assert row is not None
        assert (row.rotation, row.turning, row.account) == (1, False, None)
        [job_id] = await _account_job_ids(session, settings.world_id)
        assert (await reload_generation_job(session, job_id)).status == JobStatus.FAILED


class TestTheRecordedFixtureAndTheKind:
    """AC4: a recorded capture serves the paragraph, and every call is a ``model_call`` row of kind ``account``."""

    @pytest.mark.asyncio
    async def test_a_recorded_capture_written_from_the_same_builder_serves_the_paragraph(
        self, session: AsyncSession, monkeypatch: pytest.MonkeyPatch, tmp_path: Path
    ) -> None:
        world = _world()
        job_id = await _turn_and_queue(session, world, FLOOR)
        prompt = await _expected_prompt(session, world, 1, turn.SHIPPED_ACCOUNT)
        write_recorded_response(tmp_path, prompt, persona_response(PARAGRAPH))
        monkeypatch.setattr(
            generation_job_service, "default_model_client", lambda: RecordedModelClient(directory=tmp_path)
        )

        await generation_job_service.run_generation_job(job_id)

        assert await turn.served_account(session, world) == Account(rotation=1, text=PARAGRAPH)
        job = await reload_generation_job(session, job_id)
        [call] = await model_calls_for(session, job_id)
        assert call.client_kind.value == "recorded"
        assert call.kind == ModelCallKind.ACCOUNT
        assert call.generation_job_id == job_id
        assert call.event_ids == ["rotation:1"]
        assert call.prompt_hash == job.prompt_hash

    @pytest.mark.asyncio
    async def test_a_stub_call_is_recorded_under_kind_account(self, session: AsyncSession) -> None:
        world = _world()
        job_id = await _turn_and_queue(session, world, FLOOR)

        await generation_job_service.run_generation_job(job_id, StubClient(persona_response(PARAGRAPH)))

        [call] = await model_calls_for(session, job_id)
        assert call.kind == ModelCallKind.ACCOUNT
        assert call.client_kind == ModelCallClientKind.STUB
        assert call.generation_job_id == job_id
        assert call.motif_id is None
        assert call.event_ids == ["rotation:1"]


class TestThePostCommitSeam:
    @pytest.mark.asyncio
    @pytest.mark.usefixtures("persona_jobs_scheduled")
    async def test_a_death_close_through_the_post_commit_seam_writes_the_paragraph(
        self, session: AsyncSession, serve_persona: Callable[..., StubClient]
    ) -> None:
        serve_persona(generation_job_service, persona_response(PARAGRAPH))

        await die(session, "run:seam")
        await generation_job_service.drain_jobs()

        assert await turn.served_account(session, settings.world_id) == Account(rotation=1, text=PARAGRAPH)
