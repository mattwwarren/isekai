"""The rotation grammar: one ``rotation`` generation job per turn, its moves written back to the world (RFC 0010 A5).

The job is enqueued for real: ``turn_and_queue`` turns the wheel through
``turn.turn_world``, so the hook runs, with the live-mode gate and
``ISEKAI_ROTATION_MOVES`` on. The model is never live (D-LLM): a reply is a
``StubClient`` or ``GatedClient`` script, or a ``RecordedModelClient`` reading a
capture the test wrote from the same builder the handler calls. Every reply is
an authored fixture (``fixtures/rotation/replies/``) or a contract fixture,
never a capture. Whatever goes wrong, the world keeps no moves.

A ``lean`` (D-LEAN in ARCHITECTURE.md) is asked for
only when the previous run shaped something, and accepted only on a floor the
record shows shaped: the request schema always lists it, so "no shaping, no
lean" is the validator's.
"""

from __future__ import annotations

import asyncio
import json
import logging
from pathlib import Path
from uuid import UUID

import httpx
import pytest
from sqlalchemy.ext.asyncio import AsyncSession, async_sessionmaker

from isekai_oracle.contract.link_session import Account
from isekai_oracle.contract.rotation import Answer, Rotation, StoredRotation
from isekai_oracle.core.config import settings
from isekai_oracle.floors import rotation_moves, turn
from isekai_oracle.floors.rotation_moves import MOVE_BUDGET, RefusalCode, StoredMoves, dump_moves
from isekai_oracle.invention import service as invention_service
from isekai_oracle.invention.client import RecordedModelClient
from isekai_oracle.invention.prompt import (
    SHAPED_RECORD_HEADING,
    STAIR_RECORD_HEADING,
    RotationPromptInput,
    build_rotation_prompt,
)
from isekai_oracle.models.generation_job import GenerationJobKind
from isekai_oracle.models.invention_job import JobStatus
from isekai_oracle.models.model_call import ModelCallClientKind, ModelCallKind, ModelCallOutcome
from isekai_oracle.motifs import run_summary
from isekai_oracle.services import generation_job_service
from isekai_oracle.tests.helpers.contract_fixtures import doc_fixture
from isekai_oracle.tests.helpers.invention import (
    GatedClient,
    StubClient,
    generation_jobs_of_kind,
    model_calls_for,
    prompt_system_and_user,
    reload_generation_job,
    write_recorded_response,
)
from isekai_oracle.tests.helpers.logs import (
    assert_job_fallback,
    capture_logs,
    logged_named,
    logged_number,
    logged_text,
)
from isekai_oracle.tests.helpers.run_records import shaped
from isekai_oracle.tests.integration.support.invention import persona_response
from isekai_oracle.tests.integration.support.wheel import (
    PARAGRAPH,
    commit_world_record,
    rotation_reply,
    stair_section,
    turn_and_commit,
    turn_and_queue,
    unique_world,
    world_record_row,
)

FLOOR = 3
POLL_BOUND_S = 5.0
ACCEPTED = "accepted_both_ops"


@pytest.fixture(autouse=True)
def gates_on(monkeypatch: pytest.MonkeyPatch) -> None:
    """The live-mode gate and the setting the rotation job is enqueued under; no test here reaches a live model."""
    monkeypatch.setattr(settings, "oracle_model_mode", "live")
    monkeypatch.setattr(settings, "rotation_moves", True)


async def _queued(session: AsyncSession, prefix: str = "rotation-world") -> tuple[str, UUID]:
    """A world turned by a death whose record shows Mara killed on floor 3, and the rotation job that turn queued."""
    world = unique_world(prefix)
    return world, await turn_and_queue(session, world, GenerationJobKind.ROTATION, FLOOR)


SHAPED_FACTS = (*shaped(FLOOR, "heat", times=2), *shaped(1, "chill"))
"""What the shaped world's previous run shaped: floor 3 twice by heat, floor 1 once by chill."""


async def _queued_shaped(session: AsyncSession, prefix: str = "rotation-shaped") -> tuple[str, UUID]:
    """``_queued``'s world, whose previous run also shaped floors 1 and 3 (``SHAPED_FACTS``)."""
    world = unique_world(prefix)
    return world, await turn_and_queue(session, world, GenerationJobKind.ROTATION, FLOOR, extra_facts=SHAPED_FACTS)


async def _expected_prompt(session: AsyncSession, world: str, rotation: int) -> str:
    """The prompt the handler builds for ``rotation``'s job, from the same builder and the same record."""
    section = await stair_section(session, world, rotation)
    previous = await turn.previous_run(session, world, rotation)
    return build_rotation_prompt(
        RotationPromptInput(
            world_flavor=settings.world_flavor,
            stair_record=section,
            max_moves=MOVE_BUDGET,
            shaped_record=run_summary.shaped_section(previous, heading=False),
        )
    )


async def _stored_moves(session_maker: async_sessionmaker[AsyncSession], world: str) -> str | None:
    row = await world_record_row(session_maker, world)
    assert row is not None
    return row.moves


def _moves_json(reply: str) -> list[dict[str, object]]:
    return [move.model_dump(mode="json") for move in Rotation.model_validate_json(reply).moves]


def _serve_recorded(monkeypatch: pytest.MonkeyPatch, directory: Path) -> None:
    monkeypatch.setattr(
        generation_job_service, "default_rotation_model_client", lambda: RecordedModelClient(directory=directory)
    )


class TestAnAcceptedReplyIsStored:
    async def test_a_recorded_capture_written_from_the_same_builder_lands_the_moves(
        self,
        session: AsyncSession,
        session_maker: async_sessionmaker[AsyncSession],
        monkeypatch: pytest.MonkeyPatch,
        tmp_path: Path,
    ) -> None:
        world, job_id = await _queued(session)
        prompt = await _expected_prompt(session, world, 1)
        reply = rotation_reply(ACCEPTED)
        write_recorded_response(tmp_path, prompt, reply)
        _serve_recorded(monkeypatch, tmp_path)

        await generation_job_service.run_generation_job(job_id)

        job = await reload_generation_job(session, job_id)
        assert job.status == JobStatus.GRANTED
        assert job.attempts == 1
        assert job.response_json == {"raw": reply, "moves": _moves_json(reply)}
        assert job.prompt_hash == invention_service.compute_prompt_hash(prompt)
        moves = Rotation.model_validate_json(reply).moves
        assert await _stored_moves(session_maker, world) == dump_moves(1, moves)
        assert await turn.stored_moves(session, world, 1) == tuple(moves)
        [call] = await model_calls_for(session, job_id)
        assert call.kind == ModelCallKind.ROTATION
        assert call.client_kind == ModelCallClientKind.RECORDED
        assert call.generation_job_id == job_id
        assert call.event_ids == ["rotation:1"]
        assert call.prompt == prompt
        assert call.prompt_hash == job.prompt_hash
        assert call.outcome == ModelCallOutcome.OK

    async def test_an_empty_list_is_a_good_answer(
        self, session: AsyncSession, session_maker: async_sessionmaker[AsyncSession]
    ) -> None:
        world, job_id = await _queued(session)
        reply = json.dumps({"moves": []})

        await generation_job_service.run_generation_job(job_id, StubClient(reply))

        assert (await reload_generation_job(session, job_id)).status == JobStatus.GRANTED
        assert await _stored_moves(session_maker, world) == dump_moves(1, [])
        assert await turn.stored_moves(session, world, 1) == ()

    async def test_a_stub_call_is_recorded_under_kind_rotation(self, session: AsyncSession) -> None:
        _, job_id = await _queued(session)

        await generation_job_service.run_generation_job(job_id, StubClient(rotation_reply(ACCEPTED)))

        [call] = await model_calls_for(session, job_id)
        assert call.kind == ModelCallKind.ROTATION
        assert call.client_kind == ModelCallClientKind.STUB
        assert call.motif_id is None
        assert call.event_ids == ["rotation:1"]


def _invalid(name: str) -> str:
    return json.dumps(doc_fixture("rotation", "invalid", name))


REFUSED_REPLIES = {
    RefusalCode.UNREADABLE: "I would rather not say what grew.",
    RefusalCode.OVER_BUDGET: rotation_reply("refused_third_move"),
    RefusalCode.OP_OUTSIDE_ENUM: _invalid("03_op_outside_the_enum.json"),
    RefusalCode.EXTRA_PROPERTY: _invalid("05_extra_property_on_move.json"),
    RefusalCode.PARAMETER_OUTSIDE_CLAMP: _invalid("01_shift_above_clamp.json"),
    RefusalCode.MALFORMED_MOVE: _invalid("08_roster_mix_missing_shift.json"),
}


class TestARefusedReplyKeepsNoMoves:
    @pytest.mark.parametrize(("code", "reply"), REFUSED_REPLIES.items(), ids=[code.value for code in REFUSED_REPLIES])
    async def test_each_refusal_rejects_the_job_with_its_code_and_is_never_asked_again(
        self,
        session: AsyncSession,
        session_maker: async_sessionmaker[AsyncSession],
        code: RefusalCode,
        reply: str,
    ) -> None:
        world, job_id = await _queued(session)
        client = StubClient(reply)

        with capture_logs(generation_job_service.LOGGER) as records:
            await generation_job_service.run_generation_job(job_id, client)
        await generation_job_service.run_generation_job(job_id, client)

        job = await reload_generation_job(session, job_id)
        assert job.status == JobStatus.REJECTED
        assert job.error == code.value
        assert job.attempts == 1
        assert client.calls == 1
        assert job.response_json is not None
        assert job.response_json["raw"] == reply
        refusals = job.response_json["refusals"]
        assert refusals[0]["code"] == code.value
        assert all(set(refusal) == {"code", "path", "message"} for refusal in refusals)
        assert all(
            refusal["message"] == rotation_moves.REFUSAL_MESSAGES[RefusalCode(refusal["code"])] for refusal in refusals
        )
        assert await _stored_moves(session_maker, world) is None
        [call] = await model_calls_for(session, job_id)
        assert call.response == reply
        assert_job_fallback(records, JobStatus.REJECTED, code.value, kind=GenerationJobKind.ROTATION)

    async def test_an_unknown_lineage_is_refused_through_the_recorded_path(
        self,
        session: AsyncSession,
        session_maker: async_sessionmaker[AsyncSession],
        monkeypatch: pytest.MonkeyPatch,
        tmp_path: Path,
    ) -> None:
        world, job_id = await _queued(session)
        reply = rotation_reply("refused_unknown_lineage")
        write_recorded_response(tmp_path, await _expected_prompt(session, world, 1), reply)
        _serve_recorded(monkeypatch, tmp_path)

        with capture_logs(generation_job_service.LOGGER) as records:
            await generation_job_service.run_generation_job(job_id)

        job = await reload_generation_job(session, job_id)
        assert job.status == JobStatus.REJECTED
        assert job.error == RefusalCode.UNKNOWN_LINEAGE.value
        assert job.response_json == {
            "raw": reply,
            "refusals": [
                {
                    "code": "unknown_lineage",
                    "path": "moves.1.lineage",
                    "message": rotation_moves.REFUSAL_MESSAGES[RefusalCode.UNKNOWN_LINEAGE],
                }
            ],
        }
        assert await _stored_moves(session_maker, world) is None
        [call] = await model_calls_for(session, job_id)
        assert call.client_kind == ModelCallClientKind.RECORDED
        assert call.response == reply
        # A refused reply is well-formed: the call is recorded OK, and the refusal is the job's.
        assert call.outcome == ModelCallOutcome.OK
        assert_job_fallback(
            records, JobStatus.REJECTED, RefusalCode.UNKNOWN_LINEAGE.value, kind=GenerationJobKind.ROTATION
        )

    async def test_prose_is_recorded_malformed(self, session: AsyncSession) -> None:
        _, job_id = await _queued(session)

        await generation_job_service.run_generation_job(job_id, StubClient(REFUSED_REPLIES[RefusalCode.UNREADABLE]))

        [call] = await model_calls_for(session, job_id)
        assert call.outcome == ModelCallOutcome.MALFORMED


class TestAFailureKeepsNoMoves:
    @pytest.mark.usefixtures("no_backoff")
    async def test_an_unreachable_model_fails_the_job(
        self, session: AsyncSession, session_maker: async_sessionmaker[AsyncSession]
    ) -> None:
        world, job_id = await _queued(session)

        with capture_logs(generation_job_service.LOGGER) as records:
            await generation_job_service.run_generation_job(job_id, StubClient(httpx.ConnectError("refused")))

        job = await reload_generation_job(session, job_id)
        assert job.status == JobStatus.FAILED
        assert job.attempts == invention_service.MAX_ATTEMPTS
        assert await _stored_moves(session_maker, world) is None
        assert_job_fallback(records, JobStatus.FAILED, kind=GenerationJobKind.ROTATION)

    async def test_a_model_that_never_answers_fails_the_job_at_the_bound(
        self,
        session: AsyncSession,
        session_maker: async_sessionmaker[AsyncSession],
        monkeypatch: pytest.MonkeyPatch,
    ) -> None:
        monkeypatch.setattr(settings, "persona_job_bound_s", 0.05)
        world, job_id = await _queued(session)
        gated = GatedClient(rotation_reply(ACCEPTED))

        try:
            await generation_job_service.run_generation_job(job_id, gated)
        finally:
            gated.release()

        job = await reload_generation_job(session, job_id)
        assert job.status == JobStatus.FAILED
        assert job.error is not None
        assert "persona_job_bound_s" in job.error
        assert await _stored_moves(session_maker, world) is None
        (call,) = await model_calls_for(session, job_id)
        assert call.kind == ModelCallKind.ROTATION
        assert call.outcome == ModelCallOutcome.TIMEOUT
        assert call.attempt == 1


class TestThePreconditions:
    async def test_a_command_turn_has_no_record_and_is_rejected_without_a_call(
        self, session: AsyncSession, session_maker: async_sessionmaker[AsyncSession]
    ) -> None:
        world = unique_world("rotation-command")
        await turn_and_commit(session_maker, world)
        [job] = await generation_jobs_of_kind(session, world, GenerationJobKind.ROTATION)
        client = StubClient(rotation_reply(ACCEPTED))

        with capture_logs(generation_job_service.LOGGER) as records:
            await generation_job_service.run_generation_job(job.id, client)

        rejected = await reload_generation_job(session, job.id)
        assert rejected.status == JobStatus.REJECTED
        assert rejected.error == generation_job_service.ROTATION_NO_RECORD
        assert client.calls == 0
        assert await model_calls_for(session, job.id) == []
        assert_job_fallback(
            records, JobStatus.REJECTED, generation_job_service.ROTATION_NO_RECORD, GenerationJobKind.ROTATION
        )

    async def test_a_job_for_a_rotation_the_wheel_has_passed_is_rejected_without_a_call(
        self, session: AsyncSession, session_maker: async_sessionmaker[AsyncSession]
    ) -> None:
        world, job_id = await _queued(session)
        await turn_and_commit(session_maker, world)
        client = StubClient(rotation_reply(ACCEPTED))

        with capture_logs(generation_job_service.LOGGER) as records:
            await generation_job_service.run_generation_job(job_id, client)

        job = await reload_generation_job(session, job_id)
        assert job.status == JobStatus.REJECTED
        assert job.error == generation_job_service.ROTATION_SUPERSEDED
        assert client.calls == 0
        assert await _stored_moves(session_maker, world) is None
        assert_job_fallback(
            records, JobStatus.REJECTED, generation_job_service.ROTATION_SUPERSEDED, GenerationJobKind.ROTATION
        )

    async def test_a_job_superseded_during_the_call_does_not_write(
        self, session: AsyncSession, session_maker: async_sessionmaker[AsyncSession]
    ) -> None:
        world, job_id = await _queued(session)
        reply = rotation_reply(ACCEPTED)
        gated = GatedClient(reply)

        with capture_logs(generation_job_service.LOGGER) as records:
            task = asyncio.create_task(generation_job_service.run_generation_job(job_id, gated))
            await asyncio.wait_for(gated.entered.wait(), POLL_BOUND_S)
            await commit_world_record(session_maker, world, rotation=2)
            gated.release()
            await task

        job = await reload_generation_job(session, job_id)
        assert job.status == JobStatus.REJECTED
        assert job.error == generation_job_service.ROTATION_SUPERSEDED
        assert job.response_json == {"raw": reply}
        assert await _stored_moves(session_maker, world) is None
        assert_job_fallback(
            records, JobStatus.REJECTED, generation_job_service.ROTATION_SUPERSEDED, GenerationJobKind.ROTATION
        )

    async def test_moves_already_written_for_the_rotation_finish_without_a_call(
        self, session: AsyncSession, session_maker: async_sessionmaker[AsyncSession]
    ) -> None:
        world, job_id = await _queued(session)
        landed = StoredMoves(rotation=1, moves=StoredRotation.model_validate_json(rotation_reply(ACCEPTED)).moves)
        await commit_world_record(session_maker, world, rotation=1, moves=landed)
        client = StubClient(json.dumps({"moves": []}))

        with capture_logs(generation_job_service.LOGGER, logging.INFO) as records:
            await generation_job_service.run_generation_job(job_id, client)

        assert (await reload_generation_job(session, job_id)).status == JobStatus.GRANTED
        assert client.calls == 0
        assert logged_named(records, "rotation_job_fallback") == []
        [completed] = logged_named(records, "generation_job_completed")
        assert logged_text(completed, "reason") == generation_job_service.ROTATION_ALREADY_APPLIED
        assert await _stored_moves(session_maker, world) == dump_moves(1, landed.moves)


class TestTheTurnsTwoJobs:
    async def test_a_rotation_job_and_an_account_job_on_one_turn_do_not_interfere(
        self, session: AsyncSession, session_maker: async_sessionmaker[AsyncSession]
    ) -> None:
        world, rotation_job = await _queued(session)
        [account] = await generation_jobs_of_kind(session, world, GenerationJobKind.ACCOUNT)
        account_job = account.id
        reply = rotation_reply(ACCEPTED)

        await generation_job_service.run_generation_job(account_job, StubClient(persona_response(PARAGRAPH)))
        await generation_job_service.run_generation_job(rotation_job, StubClient(reply))

        assert (await reload_generation_job(session, account_job)).status == JobStatus.GRANTED
        assert (await reload_generation_job(session, rotation_job)).status == JobStatus.GRANTED
        assert await turn.served_account(session, world) == Account(rotation=1, text=PARAGRAPH)
        assert await _stored_moves(session_maker, world) == dump_moves(1, Rotation.model_validate_json(reply).moves)
        [account_call] = await model_calls_for(session, account_job)
        [rotation_call] = await model_calls_for(session, rotation_job)
        assert (account_call.kind, rotation_call.kind) == (ModelCallKind.ACCOUNT, ModelCallKind.ROTATION)


LEAN_SENTENCE_START = 'A third kind of entry is {"op": "lean"'
"""How the lean's format sentence opens: present only when the previous run shaped something."""


class TestALean:
    """The rotation job asks for a lean only when a run shaped.

    D-LEAN (ARCHITECTURE.md).
    """

    async def test_a_recorded_capture_from_the_same_builder_lands_the_lean(
        self,
        session: AsyncSession,
        session_maker: async_sessionmaker[AsyncSession],
        monkeypatch: pytest.MonkeyPatch,
        tmp_path: Path,
    ) -> None:
        world, job_id = await _queued_shaped(session)
        prompt = await _expected_prompt(session, world, 1)
        reply = rotation_reply("accepted_lean")
        write_recorded_response(tmp_path, prompt, reply)
        _serve_recorded(monkeypatch, tmp_path)

        with capture_logs(turn.LOGGER, logging.INFO) as records:
            await generation_job_service.run_generation_job(job_id)

        job = await reload_generation_job(session, job_id)
        assert job.status == JobStatus.GRANTED
        assert job.response_json == {"raw": reply, "moves": _moves_json(reply)}
        assert LEAN_SENTENCE_START in prompt_system_and_user(prompt)[0]
        moves = Rotation.model_validate_json(reply).moves
        assert await _stored_moves(session_maker, world) == dump_moves(1, moves)
        [stored] = logged_named(records, "rotation_moves_stored")
        assert logged_number(stored, "move_count") == 1
        [call] = await model_calls_for(session, job_id)
        assert call.prompt == prompt
        assert call.client_kind == ModelCallClientKind.RECORDED

    async def test_the_shaped_prompt_carries_the_shaped_section_after_the_stair(self, session: AsyncSession) -> None:
        world, _ = await _queued_shaped(session)

        system, user = prompt_system_and_user(await _expected_prompt(session, world, 1))

        body = run_summary.shaped_section(await turn.previous_run(session, world, 1), heading=False)
        assert body == "floor 1\nchill: 1\n\nfloor 3\nheat: 2"
        stair = f"## {STAIR_RECORD_HEADING}\n{await stair_section(session, world, 1)}"
        assert system.index(stair) < system.index(f"## {SHAPED_RECORD_HEADING}\n{body}")
        assert SHAPED_RECORD_HEADING not in user

    async def test_an_unshaped_record_asks_for_no_lean(self, session: AsyncSession) -> None:
        world, _ = await _queued(session)
        section = await stair_section(session, world, 1)

        prompt = await _expected_prompt(session, world, 1)

        unshaped = build_rotation_prompt(
            RotationPromptInput(world_flavor=settings.world_flavor, stair_record=section, max_moves=MOVE_BUDGET)
        )
        assert prompt == unshaped
        system, user = prompt_system_and_user(prompt)
        assert LEAN_SENTENCE_START not in system
        assert run_summary.SHAPED_HEADING not in system + user

    async def test_with_an_unshaped_record_a_lean_is_refused_whole(
        self, session: AsyncSession, session_maker: async_sessionmaker[AsyncSession]
    ) -> None:
        """No shaping, no lean: the request schema always lists the op, so the validator is what refuses it."""
        world, job_id = await _queued(session)
        reply = rotation_reply("accepted_lean")

        await generation_job_service.run_generation_job(job_id, StubClient(reply))

        job = await reload_generation_job(session, job_id)
        assert job.status == JobStatus.REJECTED
        assert job.error == RefusalCode.LEAN_FLOOR_NOT_SHAPED.value
        assert job.response_json is not None
        assert job.response_json["refusals"] == [
            {
                "code": "lean_floor_not_shaped",
                "path": "moves.0.floor",
                "message": rotation_moves.REFUSAL_MESSAGES[RefusalCode.LEAN_FLOOR_NOT_SHAPED],
            }
        ]
        assert await _stored_moves(session_maker, world) is None

    @pytest.mark.parametrize(
        ("code", "reply"),
        [
            (RefusalCode.AMBIENT_OUTSIDE_VOCABULARY, "refused_lean_ambient_outside_vocabulary"),
            (RefusalCode.INTENSITY_OUTSIDE_CLAMP, "refused_lean_intensity_outside_clamp"),
            (RefusalCode.RESILIENCE_OUTSIDE_CLAMP, "refused_lean_resilience_outside_clamp"),
            (RefusalCode.DUPLICATE_LEAN, "refused_lean_duplicate"),
        ],
        ids=lambda value: value.value if isinstance(value, RefusalCode) else value,
    )
    async def test_each_lean_refusal_rejects_the_job_with_its_code(
        self,
        session: AsyncSession,
        session_maker: async_sessionmaker[AsyncSession],
        code: RefusalCode,
        reply: str,
    ) -> None:
        world, job_id = await _queued_shaped(session)
        raw = rotation_reply(reply)
        client = StubClient(raw)

        with capture_logs(generation_job_service.LOGGER) as records:
            await generation_job_service.run_generation_job(job_id, client)

        job = await reload_generation_job(session, job_id)
        assert job.status == JobStatus.REJECTED
        assert job.error == code.value
        assert client.calls == 1
        assert job.response_json is not None
        assert [refusal["code"] for refusal in job.response_json["refusals"]] == [code.value]
        assert await _stored_moves(session_maker, world) is None
        assert_job_fallback(records, JobStatus.REJECTED, code.value, kind=GenerationJobKind.ROTATION)

    async def test_a_lean_on_a_floor_the_record_did_not_shape_is_refused(self, session: AsyncSession) -> None:
        _, job_id = await _queued_shaped(session)
        reply = json.dumps({"moves": [{"op": "lean", "floor": 2, "resilience": 10}]})

        await generation_job_service.run_generation_job(job_id, StubClient(reply))

        job = await reload_generation_job(session, job_id)
        assert job.status == JobStatus.REJECTED
        assert job.error == RefusalCode.LEAN_FLOOR_NOT_SHAPED.value

    async def test_a_record_that_only_shaped_has_no_record_and_is_never_asked(self, session: AsyncSession) -> None:
        """Shaping makes no ``floors`` entry and no depth: ``record_section`` is ``None``, so no lean is asked."""
        world = unique_world("rotation-shaped-only")
        job_id = await turn_and_queue(session, world, GenerationJobKind.ROTATION, extra_facts=shaped(2, "shock"))
        client = StubClient(rotation_reply("accepted_lean"))

        await generation_job_service.run_generation_job(job_id, client)

        job = await reload_generation_job(session, job_id)
        assert job.status == JobStatus.REJECTED
        assert job.error == generation_job_service.ROTATION_NO_RECORD
        assert client.calls == 0
        assert await model_calls_for(session, job_id) == []


ANSWER = Answer.model_validate({"op": "answer", "verb": "strike", "attribute": "con", "strength": 2})
"""An answer a wipe stored for the rotation (RFC 0013 A4): derived, never offered, and no reason to skip the model."""


class TestAStoredAnswer:
    """RFC 0013 A4 (#802): an answer-only store is not the model's moves landing, so the job still asks."""

    async def test_an_answer_only_store_still_asks_the_model_and_keeps_the_answer(
        self, session: AsyncSession, session_maker: async_sessionmaker[AsyncSession]
    ) -> None:
        world, job_id = await _queued(session)
        await commit_world_record(session_maker, world, rotation=1, moves=StoredMoves(rotation=1, moves=[ANSWER]))
        reply = rotation_reply(ACCEPTED)
        client = StubClient(reply)

        await generation_job_service.run_generation_job(job_id, client)

        assert (await reload_generation_job(session, job_id)).status == JobStatus.GRANTED
        assert client.calls == 1
        moves = Rotation.model_validate_json(reply).moves
        assert await turn.stored_moves(session, world, 1) == (*moves, ANSWER)

    async def test_an_answer_beside_an_empty_reply_still_finishes_without_a_second_call(
        self, session: AsyncSession, session_maker: async_sessionmaker[AsyncSession]
    ) -> None:
        """The model's ``()`` beside the answer: a redrive asks once more (rare and bounded), and lands it again."""
        world, job_id = await _queued(session)
        await commit_world_record(session_maker, world, rotation=1, moves=StoredMoves(rotation=1, moves=[ANSWER]))
        client = StubClient(json.dumps({"moves": []}))

        await generation_job_service.run_generation_job(job_id, client)

        assert (await reload_generation_job(session, job_id)).status == JobStatus.GRANTED
        assert client.calls == 1
        assert await turn.stored_moves(session, world, 1) == (ANSWER,)

    async def test_a_late_job_for_an_earlier_rotation_never_clobbers_a_newer_answer(
        self, session: AsyncSession, session_maker: async_sessionmaker[AsyncSession]
    ) -> None:
        world, job_id = await _queued(session)
        newer = StoredMoves(rotation=2, moves=[ANSWER])
        await commit_world_record(session_maker, world, rotation=2, moves=newer)
        client = StubClient(rotation_reply(ACCEPTED))

        await generation_job_service.run_generation_job(job_id, client)

        job = await reload_generation_job(session, job_id)
        assert job.status == JobStatus.REJECTED
        assert job.error == generation_job_service.ROTATION_SUPERSEDED
        assert client.calls == 0
        assert await _stored_moves(session_maker, world) == dump_moves(2, [ANSWER])

    async def test_a_job_superseded_during_the_call_keeps_the_newer_answer(
        self, session: AsyncSession, session_maker: async_sessionmaker[AsyncSession]
    ) -> None:
        world, job_id = await _queued(session)
        gated = GatedClient(rotation_reply(ACCEPTED))

        task = asyncio.create_task(generation_job_service.run_generation_job(job_id, gated))
        await asyncio.wait_for(gated.entered.wait(), POLL_BOUND_S)
        await commit_world_record(session_maker, world, rotation=2, moves=StoredMoves(rotation=2, moves=[ANSWER]))
        gated.release()
        await task

        job = await reload_generation_job(session, job_id)
        assert job.status == JobStatus.REJECTED
        assert job.error == generation_job_service.ROTATION_SUPERSEDED
        assert await _stored_moves(session_maker, world) == dump_moves(2, [ANSWER])
