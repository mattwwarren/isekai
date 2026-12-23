"""The boss below taunts whoever bested floor five's bravest (D-TAUNT, RFC 0008 A4).

The job table, the partial unique index that is the "once per run" rule and the
terminal compare-and-swap are all rows, so none of this can live in
``tests/unit``. The model is never live (D-LLM): every answer is a stub's or a
recorded capture's.
"""

from __future__ import annotations

import asyncio
import json
import logging
from collections.abc import Callable
from uuid import UUID, uuid4

import pytest
from sqlalchemy import func, select, text, update
from sqlalchemy.ext.asyncio import AsyncSession
from sqlmodel import col

from isekai_oracle.contract.common import Outcome, RoomKind, SocialBreakState, Verb
from isekai_oracle.contract.event import Event
from isekai_oracle.contract.floor import PERSONA_TEXT_MAX_LEN
from isekai_oracle.contract.link_death import DeathPayload
from isekai_oracle.core.config import AUX_JOB_BOUND_ERROR_KEY, settings
from isekai_oracle.db import session as db_session
from isekai_oracle.floors import fill as floor_fill
from isekai_oracle.floors import roster
from isekai_oracle.invention import service as invention_service
from isekai_oracle.invention.messages import prompt_messages
from isekai_oracle.models.floor import FloorRecord
from isekai_oracle.models.generation_job import GenerationJobKind
from isekai_oracle.models.invention_job import JobStatus
from isekai_oracle.models.model_call import ModelCallKind, ModelCallOutcome
from isekai_oracle.models.taunt_job import TauntJob
from isekai_oracle.services import link_service, taunt_service
from isekai_oracle.tests.helpers.events import make_ctx, make_event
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
    release_and_drain,
)
from isekai_oracle.tests.helpers.logs import (
    capture_logs,
    logged_events,
    logged_named,
    logged_number,
    logged_text,
)
from isekai_oracle.tests.integration.support.floors import (
    BRAVEST_ACTOR,
    BRAVEST_EVENT_ID,
    PREPARED_TAUNT_HASH,
    floor_with_bravest,
    seed_taunt_line,
)
from isekai_oracle.tests.integration.support.invention import persona_response
from isekai_oracle.tests.integration.support.runs import death

TAUNT_FLOOR = 5
BRAVEST_NAME = "Hesk"
LINE = f"{BRAVEST_NAME} knelt to you. I will not."
PREPARED_LINE = f"{BRAVEST_NAME} was the first thing between us."


@pytest.fixture
def world() -> str:
    return f"taunt-world-{uuid4().hex[:8]}"


@pytest.fixture
def owner(actor_factory: Callable[[], str]) -> str:
    return actor_factory()


def _killed_by(owner: str, floor: int = TAUNT_FLOOR, actor: str = BRAVEST_ACTOR) -> DeathPayload:
    """The shared ``death`` frame, with a killer of the test's own: the unarmed index is per body."""
    return death(actor, floor).model_copy(update={"killer": owner})


def _besting(
    owner: str,
    state: SocialBreakState | None = SocialBreakState.YIELD,
    *,
    floor: int = TAUNT_FLOOR,
    **overrides: object,
) -> Event:
    """A persuasion that broke the bravest into ``state``; ``overrides`` replace any Event field."""
    ctx = make_ctx(floor=floor) if state is None else make_ctx(floor=floor, social_break=state)
    fields: dict[str, object] = {
        "actor": owner,
        "target": BRAVEST_ACTOR,
        "verb": Verb.PERSUADE,
        "outcome": Outcome.SUCCESS,
        "ctx": ctx,
    }
    return make_event(**(fields | overrides))


async def _reload(session: AsyncSession, job_id: UUID) -> TauntJob:
    session.expire_all()
    job: TauntJob | None = await session.get(TauntJob, job_id)
    assert job is not None
    return job


async def _job_count(session: AsyncSession, actor: str) -> int:
    result = await session.execute(select(func.count()).select_from(TauntJob).where(col(TauntJob.actor) == actor))
    return int(result.scalar_one())


class TestScheduleTauntForDeath:
    @pytest.mark.asyncio
    async def test_the_bravest_falling_on_five_enqueues_one_job_for_its_killer(
        self, session: AsyncSession, world: str, owner: str, serve_persona: Callable[..., StubClient]
    ) -> None:
        serve_persona(taunt_service, persona_response(LINE))

        job_id = await taunt_service.schedule_taunt_for_death(session, world, _killed_by(owner))
        await taunt_service.drain_jobs()

        assert job_id is not None
        job = await _reload(session, job_id)
        assert (job.world, job.floor, job.actor) == (world, TAUNT_FLOOR, owner)
        assert (job.bravest_actor, job.bravest_event_id) == (BRAVEST_ACTOR, BRAVEST_EVENT_ID)
        assert await _job_count(session, owner) == 1

    @pytest.mark.asyncio
    async def test_the_bravest_falling_on_fifteen_enqueues_none(
        self, session: AsyncSession, world: str, owner: str
    ) -> None:
        """No deeper miniboss triggers one: floor five literally, not every fifth floor."""
        assert await taunt_service.schedule_taunt_for_death(session, world, _killed_by(owner, floor=15)) is None
        assert await _job_count(session, owner) == 0

    @pytest.mark.asyncio
    async def test_a_second_fall_before_the_run_ends_enqueues_none(
        self, session: AsyncSession, world: str, owner: str, serve_persona: Callable[..., StubClient]
    ) -> None:
        serve_persona(taunt_service, persona_response(LINE))

        first = await taunt_service.schedule_taunt_for_death(session, world, _killed_by(owner))
        second = await taunt_service.schedule_taunt_for_death(session, world, _killed_by(owner))
        await taunt_service.drain_jobs()

        assert first is not None
        assert second is None
        assert await _job_count(session, owner) == 1

    @pytest.mark.asyncio
    async def test_a_rearmed_body_may_be_taunted_again(
        self, session: AsyncSession, world: str, owner: str, serve_persona: Callable[..., StubClient]
    ) -> None:
        serve_persona(taunt_service, persona_response(LINE))
        assert await taunt_service.schedule_taunt_for_death(session, world, _killed_by(owner)) is not None
        await taunt_service.drain_jobs()

        await taunt_service.rearm_taunt(session, owner)

        assert await taunt_service.schedule_taunt_for_death(session, world, _killed_by(owner)) is not None
        await taunt_service.drain_jobs()
        assert await _job_count(session, owner) == 2

    @pytest.mark.asyncio
    async def test_a_replayed_returned_frame_does_not_rearm_a_new_taunt(
        self, session: AsyncSession, world: str, owner: str, serve_persona: Callable[..., StubClient]
    ) -> None:
        serve_persona(taunt_service, persona_response(LINE))

        first = await taunt_service.schedule_taunt_for_death(session, world, _killed_by(owner))
        await taunt_service.drain_jobs()
        assert first is not None

        replay_key = "returned-replay-for-test"
        await taunt_service.rearm_taunt(
            session,
            owner,
            source_frame_type="returned",
            source_frame_identity=replay_key,
        )
        second = await taunt_service.schedule_taunt_for_death(session, world, _killed_by(owner))
        await taunt_service.drain_jobs()
        assert second is not None

        await taunt_service.rearm_taunt(
            session,
            owner,
            source_frame_type="returned",
            source_frame_identity=replay_key,
        )

        assert (await _reload(session, second)).rearmed_at is None

    @pytest.mark.asyncio
    @pytest.mark.parametrize("dying", ["npc:persona:5:0", "player:2", "enemy:husk:5:1"])
    async def test_anybody_but_the_bravest_falling_enqueues_none(
        self, session: AsyncSession, world: str, owner: str, dying: str
    ) -> None:
        assert await taunt_service.schedule_taunt_for_death(session, world, _killed_by(owner, actor=dying)) is None
        assert await _job_count(session, owner) == 0


class TestScheduleTauntForBesting:
    @pytest.mark.asyncio
    @pytest.mark.parametrize("state", [SocialBreakState.YIELD, SocialBreakState.FOLLOW])
    async def test_talking_the_bravest_down_enqueues_one_job_for_the_speaker(
        self,
        session: AsyncSession,
        world: str,
        owner: str,
        serve_persona: Callable[..., StubClient],
        state: SocialBreakState,
    ) -> None:
        serve_persona(taunt_service, persona_response(LINE))

        job_id = await taunt_service.schedule_taunt_for_besting(session, world, _besting(owner, state))
        await taunt_service.drain_jobs()

        assert job_id is not None
        job = await _reload(session, job_id)
        assert (job.actor, job.floor, job.bravest_actor) == (owner, TAUNT_FLOOR, BRAVEST_ACTOR)

    @pytest.mark.asyncio
    @pytest.mark.parametrize("state", [SocialBreakState.FLEE, SocialBreakState.EXTRACT, SocialBreakState.BETRAY])
    async def test_a_bravest_that_fled_was_emptied_or_turned_enqueues_none(
        self, session: AsyncSession, world: str, owner: str, state: SocialBreakState
    ) -> None:
        assert await taunt_service.schedule_taunt_for_besting(session, world, _besting(owner, state)) is None
        assert await _job_count(session, owner) == 0

    @pytest.mark.asyncio
    async def test_a_besting_on_fifteen_enqueues_none(self, session: AsyncSession, world: str, owner: str) -> None:
        assert await taunt_service.schedule_taunt_for_besting(session, world, _besting(owner, floor=15)) is None

    @pytest.mark.asyncio
    @pytest.mark.parametrize(
        "build",
        [
            lambda owner: _besting(owner, None),
            lambda owner: _besting(owner, verb=Verb.STRIKE),
            lambda owner: _besting(owner, outcome=Outcome.FAIL),
            lambda owner: _besting(owner, target="npc:persona:5:0"),
        ],
        ids=["no-break", "non-social-verb", "failed-verb", "persona-target"],
    )
    async def test_anything_short_of_a_social_besting_enqueues_none(
        self, session: AsyncSession, world: str, owner: str, build: Callable[[str], Event]
    ) -> None:
        assert await taunt_service.schedule_taunt_for_besting(session, world, build(owner)) is None
        assert await _job_count(session, owner) == 0

    @pytest.mark.asyncio
    async def test_a_second_besting_before_the_run_ends_enqueues_none(
        self, session: AsyncSession, world: str, owner: str, serve_persona: Callable[..., StubClient]
    ) -> None:
        serve_persona(taunt_service, persona_response(LINE))

        assert await taunt_service.schedule_taunt_for_besting(session, world, _besting(owner)) is not None
        assert await taunt_service.schedule_taunt_for_besting(session, world, _besting(owner)) is None
        await taunt_service.drain_jobs()

        await taunt_service.rearm_taunt(session, owner)
        assert await taunt_service.schedule_taunt_for_besting(session, world, _besting(owner)) is not None
        await taunt_service.drain_jobs()

    @pytest.mark.asyncio
    async def test_a_death_and_a_besting_for_two_owners_both_enqueue(
        self,
        session: AsyncSession,
        world: str,
        actor_factory: Callable[[], str],
        serve_persona: Callable[..., StubClient],
    ) -> None:
        """Keyed off the owner, never the bravest: two bodies can each earn a taunt from one fall."""
        serve_persona(taunt_service, persona_response(LINE))
        striker, speaker = actor_factory(), actor_factory()

        by_death = await taunt_service.schedule_taunt_for_death(session, world, _killed_by(striker))
        by_besting = await taunt_service.schedule_taunt_for_besting(session, world, _besting(speaker))
        await taunt_service.drain_jobs()

        assert by_death is not None
        assert by_besting is not None


class TestRunTauntJob:
    @pytest.mark.asyncio
    async def test_a_granted_job_stores_the_line_and_the_boss_below(
        self, session: AsyncSession, world: str, owner: str, serve_persona: Callable[..., StubClient]
    ) -> None:
        document = await floor_with_bravest(session, world)
        serve_persona(taunt_service, persona_response(LINE))

        job_id = await taunt_service.schedule_taunt_for_death(session, world, _killed_by(owner))
        await taunt_service.drain_jobs()

        assert job_id is not None
        job = await _reload(session, job_id)
        assert job.status == JobStatus.GRANTED, job.error
        assert job.text == LINE
        assert (job.boss_name, job.boss_archetype) == roster.boss_identity(document.seed, 10)
        assert link_service.actor_taunt_due() == [owner]

    @pytest.mark.asyncio
    async def test_the_prompt_carries_the_world_the_bravest_and_the_boss(
        self, session: AsyncSession, world: str, owner: str, serve_persona: Callable[..., StubClient]
    ) -> None:
        document = await floor_with_bravest(session, world)
        serve_persona(taunt_service, persona_response(LINE))

        job_id = await taunt_service.schedule_taunt_for_death(session, world, _killed_by(owner))
        await taunt_service.drain_jobs()

        assert job_id is not None
        rows = await model_calls_for(session, job_id)
        assert len(rows) == 1
        row = rows[0]
        assert row.kind is ModelCallKind.TAUNT
        assert row.taunt_job_id == job_id
        assert row.motif_id is None
        assert row.event_ids == [BRAVEST_ACTOR, f"floor:{TAUNT_FLOOR}"]
        system, user = (message["content"] for message in prompt_messages(row.prompt))
        assert f"## The world\n{settings.world_flavor}" in system
        fell = json.loads(user.split("## Who fell\n", 1)[1].split("\n\n", 1)[0])
        assert fell == {"name": BRAVEST_NAME, "room_kind": RoomKind.CHAMBER.value}
        speaker = json.loads(user.split("## Who is speaking\n", 1)[1].split("\n\n", 1)[0])
        boss_name, boss_archetype = roster.boss_identity(document.seed, 10)
        assert speaker == {"name": boss_name, "archetype": boss_archetype}

    @pytest.mark.asyncio
    async def test_an_unusable_reply_is_rejected_without_a_retry(
        self, session: AsyncSession, world: str, owner: str, serve_persona: Callable[..., StubClient]
    ) -> None:
        await floor_with_bravest(session, world)
        client = serve_persona(taunt_service, json.dumps({"nope": True}))

        job_id = await taunt_service.schedule_taunt_for_death(session, world, _killed_by(owner))
        await taunt_service.drain_jobs()

        assert job_id is not None
        assert (await _reload(session, job_id)).status == JobStatus.REJECTED
        assert [row.outcome for row in await model_calls_for(session, job_id)] == [ModelCallOutcome.MALFORMED]
        assert client.calls == 1
        assert link_service.actor_taunt_due() == []

    @pytest.mark.asyncio
    async def test_a_line_longer_than_a_persona_may_speak_is_rejected(
        self, session: AsyncSession, world: str, owner: str, serve_persona: Callable[..., StubClient]
    ) -> None:
        await floor_with_bravest(session, world)
        serve_persona(taunt_service, persona_response("x" * (PERSONA_TEXT_MAX_LEN + 1)))

        job_id = await taunt_service.schedule_taunt_for_death(session, world, _killed_by(owner))
        await taunt_service.drain_jobs()

        assert job_id is not None
        job = await _reload(session, job_id)
        assert job.status == JobStatus.REJECTED
        assert job.text is None

    @pytest.mark.asyncio
    async def test_exhausted_retries_fail_the_job(
        self,
        session: AsyncSession,
        world: str,
        owner: str,
        serve_persona: Callable[..., StubClient],
        no_backoff: None,
    ) -> None:
        assert no_backoff is None
        await floor_with_bravest(session, world)
        serve_persona(taunt_service, TimeoutError("the model never answered"))

        job_id = await taunt_service.schedule_taunt_for_death(session, world, _killed_by(owner))
        await taunt_service.drain_jobs()

        assert job_id is not None
        job = await _reload(session, job_id)
        assert job.status == JobStatus.FAILED
        assert "never answered" in str(job.error)

    @pytest.mark.asyncio
    async def test_a_floor_that_no_longer_names_the_bravest_rejects_the_job(
        self, session: AsyncSession, world: str, owner: str, serve_persona: Callable[..., StubClient]
    ) -> None:
        """Floor five was never generated for this world: there is nobody to name as fallen."""
        client = serve_persona(taunt_service, persona_response(LINE))

        job_id = await taunt_service.schedule_taunt_for_death(session, world, _killed_by(owner))
        await taunt_service.drain_jobs()

        assert job_id is not None
        assert (await _reload(session, job_id)).status == JobStatus.REJECTED
        assert client.calls == 0

    @pytest.mark.asyncio
    async def test_a_job_left_running_is_redriven_to_a_terminal_status(
        self, session: AsyncSession, world: str, owner: str, serve_persona: Callable[..., StubClient]
    ) -> None:
        await floor_with_bravest(session, world)
        serve_persona(taunt_service, persona_response(LINE))
        job_id = await taunt_service.schedule_taunt_for_death(session, world, _killed_by(owner))
        assert job_id is not None
        await taunt_service.drain_jobs()
        await session.execute(update(TauntJob).where(col(TauntJob.id) == job_id).values(status=JobStatus.RUNNING))
        await session.commit()

        assert await taunt_service.redrive_unfinished(session) == 1
        await taunt_service.drain_jobs()

        assert (await _reload(session, job_id)).status == JobStatus.GRANTED


class TestPreparedLine:
    """#1256: a line written before the besting is stored granted at once, with no model call on the way."""

    @pytest.mark.asyncio
    @pytest.mark.parametrize("by", ["death", "yield", "follow"])
    async def test_a_besting_releases_the_prepared_line_without_asking_the_model(
        self, session: AsyncSession, world: str, owner: str, serve_persona: Callable[..., StubClient], by: str
    ) -> None:
        document = await floor_with_bravest(session, world)
        source = await seed_taunt_line(session, document, PREPARED_LINE)
        client = serve_persona(taunt_service, persona_response(LINE))

        with capture_logs(taunt_service.LOGGER, level=logging.INFO) as records:
            if by == "death":
                job_id = await taunt_service.schedule_taunt_for_death(session, world, _killed_by(owner))
            else:
                job_id = await taunt_service.schedule_taunt_for_besting(
                    session, world, _besting(owner, SocialBreakState(by))
                )

        # Asserted before any drain: nothing is left to a background task.
        assert job_id is not None
        assert link_service.actor_taunt_due() == [owner]
        job = await _reload(session, job_id)
        assert job.status == JobStatus.GRANTED
        assert (job.boss_name, job.boss_archetype) == roster.boss_identity(document.seed, 10)
        assert job.prompt_hash == PREPARED_TAUNT_HASH
        assert job.response_json == {"text": PREPARED_LINE, "generation_job_id": str(source)}
        assert [taunt.text for taunt in await taunt_service.stored_taunts(session, [owner])] == [PREPARED_LINE]
        [released] = logged_named(records, "taunt_released_prepared")
        assert logged_text(released, "job_id") == str(job_id)
        assert logged_text(released, "actor") == owner
        assert logged_text(released, "generation_job_id") == str(source)
        assert not hasattr(released, "text")
        await taunt_service.drain_jobs()
        assert client.calls == 0
        assert await model_calls_for(session, job_id) == []

    @pytest.mark.asyncio
    @pytest.mark.parametrize(
        "prepared",
        [
            (JobStatus.QUEUED, {}),
            (JobStatus.RUNNING, {}),
            (JobStatus.REJECTED, {}),
            (JobStatus.FAILED, {}),
            (JobStatus.FAILED, {"text": PREPARED_LINE, "response_json": {"boss_name": "x", "boss_archetype": "y"}}),
            (JobStatus.GRANTED, {"text": None}),
            (JobStatus.GRANTED, {"response_json": None}),
            (JobStatus.GRANTED, {"rotation": 1}),
            (JobStatus.GRANTED, {"subject": "floor:another:5"}),
            (JobStatus.GRANTED, {"world": "another-world"}),
            (JobStatus.GRANTED, {"kind": GenerationJobKind.FLOOR_NAME}),
        ],
        ids=[
            "queued",
            "running",
            "rejected",
            "failed",
            "failed-with-text",
            "no-text",
            "no-speaker",
            "rotation",
            "document",
            "world",
            "kind",
        ],
    )
    async def test_with_no_ready_line_the_job_is_asked_on_demand(
        self,
        session: AsyncSession,
        world: str,
        owner: str,
        serve_persona: Callable[..., StubClient],
        prepared: tuple[JobStatus, dict[str, object]],
    ) -> None:
        document = await floor_with_bravest(session, world)
        status, overrides = prepared
        await seed_taunt_line(session, document, PREPARED_LINE, status, **overrides)
        serve_persona(taunt_service, persona_response(LINE))

        with capture_logs(taunt_service.LOGGER, level=logging.INFO) as records:
            job_id = await taunt_service.schedule_taunt_for_death(session, world, _killed_by(owner))
            assert job_id is not None
            assert link_service.actor_taunt_due() == []
            await taunt_service.drain_jobs()

        assert (await _reload(session, job_id)).text == LINE
        assert "taunt_released_prepared" not in logged_events(records)
        [held] = logged_named(records, "taunt_held")
        assert logged_text(held, "actor") == owner
        assert logged_text(held, "reason") == "waiting_for_next_frame"

    @pytest.mark.asyncio
    async def test_a_line_about_another_bravest_is_not_released(
        self, session: AsyncSession, world: str, owner: str, serve_persona: Callable[..., StubClient]
    ) -> None:
        """The prepared line names the floor's own bravest, so a frame naming any other id never gets it."""
        document = await floor_with_bravest(session, world)
        await seed_taunt_line(session, document, PREPARED_LINE)
        client = serve_persona(taunt_service, persona_response(LINE))

        job_id = await taunt_service.schedule_taunt_for_death(
            session, world, _killed_by(owner, actor="enemy:miniboss:event:5:9")
        )
        await taunt_service.drain_jobs()

        assert job_id is not None
        assert (await _reload(session, job_id)).status == JobStatus.REJECTED
        assert client.calls == 0
        assert link_service.actor_taunt_due() == []

    @pytest.mark.asyncio
    async def test_two_bodies_get_the_same_line_and_each_only_once(
        self, session: AsyncSession, world: str, actor_factory: Callable[[], str]
    ) -> None:
        document = await floor_with_bravest(session, world)
        await seed_taunt_line(session, document, PREPARED_LINE)
        striker, speaker = actor_factory(), actor_factory()

        assert await taunt_service.schedule_taunt_for_death(session, world, _killed_by(striker)) is not None
        assert link_service.take_actor_taunt_due() == [striker]
        assert await taunt_service.schedule_taunt_for_besting(session, world, _besting(speaker)) is not None
        assert link_service.take_actor_taunt_due() == [speaker]

        with capture_logs(taunt_service.LOGGER, level=logging.INFO) as records:
            assert await taunt_service.schedule_taunt_for_besting(session, world, _besting(striker)) is None

        assert link_service.actor_taunt_due() == []
        assert "taunt_released_prepared" not in logged_events(records)
        assert await _job_count(session, striker) == 1
        taunts = await taunt_service.stored_taunts(session, [striker, speaker])
        assert [taunt.text for taunt in taunts] == [PREPARED_LINE, PREPARED_LINE]

    @pytest.mark.asyncio
    async def test_a_lookup_that_fails_is_logged_and_asks_on_demand(
        self,
        session: AsyncSession,
        world: str,
        owner: str,
        serve_persona: Callable[..., StubClient],
        monkeypatch: pytest.MonkeyPatch,
    ) -> None:
        """The lookup runs on the frame path, so even a statement Postgres refused must leave a usable session."""
        await floor_with_bravest(session, world)
        serve_persona(taunt_service, persona_response(LINE))
        real_read = floor_fill.read_floor

        async def broken_once(read_session: AsyncSession, *_args: object, **_kwargs: object) -> None:
            monkeypatch.setattr(floor_fill, "read_floor", real_read)
            await read_session.execute(text("SELECT 1 / 0"))

        monkeypatch.setattr(floor_fill, "read_floor", broken_once)
        with capture_logs(taunt_service.LOGGER, level=logging.INFO) as records:
            job_id = await taunt_service.schedule_taunt_for_death(session, world, _killed_by(owner))
            await taunt_service.drain_jobs()

        assert job_id is not None
        assert (await _reload(session, job_id)).text == LINE
        [failed] = logged_named(records, "taunt_prepared_lookup_failed")
        assert failed.levelno == logging.WARNING
        assert logged_text(failed, "world") == world
        assert logged_number(failed, "floor") == TAUNT_FLOOR
        assert logged_text(failed, "error_type") == "DBAPIError"


class TestStoredTaunts:
    @pytest.mark.asyncio
    async def test_a_granted_unarmed_taunt_is_returned_as_the_contract_shape(
        self, session: AsyncSession, world: str, owner: str, serve_persona: Callable[..., StubClient]
    ) -> None:
        document = await floor_with_bravest(session, world)
        serve_persona(taunt_service, persona_response(LINE))
        await taunt_service.schedule_taunt_for_besting(session, world, _besting(owner))
        await taunt_service.drain_jobs()

        taunts = await taunt_service.stored_taunts(session, [owner, "player:nobody"])

        boss_name, _ = roster.boss_identity(document.seed, 10)
        assert [taunt.model_dump(mode="json") for taunt in taunts] == [
            {"actor": owner, "floor": TAUNT_FLOOR, "boss_name": boss_name, "text": LINE}
        ]

    @pytest.mark.asyncio
    async def test_a_rearmed_taunt_is_no_longer_returned(
        self, session: AsyncSession, world: str, owner: str, serve_persona: Callable[..., StubClient]
    ) -> None:
        await floor_with_bravest(session, world)
        serve_persona(taunt_service, persona_response(LINE))
        job_id = await taunt_service.schedule_taunt_for_death(session, world, _killed_by(owner))
        assert job_id is not None
        await taunt_service.drain_jobs()

        await taunt_service.rearm_taunt(session, owner)

        assert await taunt_service.stored_taunts(session, [owner]) == []
        assert (await _reload(session, job_id)).rearmed_at is not None

    @pytest.mark.asyncio
    async def test_a_rejected_taunt_is_never_returned(
        self, session: AsyncSession, world: str, owner: str, serve_persona: Callable[..., StubClient]
    ) -> None:
        await floor_with_bravest(session, world)
        serve_persona(taunt_service, "I would rather not.")
        await taunt_service.schedule_taunt_for_death(session, world, _killed_by(owner))
        await taunt_service.drain_jobs()

        assert await taunt_service.stored_taunts(session, [owner]) == []

    @pytest.mark.asyncio
    async def test_no_actors_asks_nothing(self, session: AsyncSession) -> None:
        assert await taunt_service.stored_taunts(session, []) == []

    @pytest.mark.asyncio
    async def test_rearming_a_body_with_no_taunt_is_a_no_op(self, session: AsyncSession, owner: str) -> None:
        await taunt_service.rearm_taunt(session, owner)

        assert await _job_count(session, owner) == 0


class TestTerminalLogging:
    """Every terminal branch names its own event and both identities, mirroring ``backfill_service``."""

    async def _run(self, session: AsyncSession, world: str, owner: str) -> list[logging.LogRecord]:
        with capture_logs(taunt_service.LOGGER, level=logging.INFO) as records:
            await taunt_service.schedule_taunt_for_death(session, world, _killed_by(owner))
            await taunt_service.drain_jobs()
        return records

    @staticmethod
    def _assert_identity(record: logging.LogRecord, world: str, owner: str) -> None:
        assert logged_text(record, "world") == world
        assert logged_number(record, "floor") == TAUNT_FLOOR
        assert logged_text(record, "actor") == owner
        assert logged_text(record, "bravest_actor") == BRAVEST_ACTOR
        assert logged_text(record, "job_id") != ""

    @pytest.mark.asyncio
    async def test_a_completed_job_logs_the_line_and_its_speaker(
        self, session: AsyncSession, world: str, owner: str, serve_persona: Callable[..., StubClient]
    ) -> None:
        document = await floor_with_bravest(session, world)
        serve_persona(taunt_service, persona_response(LINE))

        records = await self._run(session, world, owner)

        completed = next(r for r in records if r.getMessage() == "taunt_job_completed")
        self._assert_identity(completed, world, owner)
        assert logged_text(completed, "text") == LINE
        assert logged_text(completed, "boss_name") == roster.boss_identity(document.seed, 10)[0]
        assert logged_number(completed, "attempts") == 1

    @pytest.mark.asyncio
    async def test_a_rejected_job_logs_its_reason(
        self, session: AsyncSession, world: str, owner: str, serve_persona: Callable[..., StubClient]
    ) -> None:
        await floor_with_bravest(session, world)
        serve_persona(taunt_service, "I would rather not.")

        records = await self._run(session, world, owner)

        rejected = next(r for r in records if r.getMessage() == "taunt_job_rejected")
        self._assert_identity(rejected, world, owner)
        assert logged_text(rejected, "reason") != ""

    @pytest.mark.asyncio
    async def test_a_failed_job_logs_the_last_transport_error(
        self,
        session: AsyncSession,
        world: str,
        owner: str,
        serve_persona: Callable[..., StubClient],
        no_backoff: None,
    ) -> None:
        assert no_backoff is None
        await floor_with_bravest(session, world)
        serve_persona(taunt_service, TimeoutError("the model never answered"))

        records = await self._run(session, world, owner)

        failed = next(r for r in records if r.getMessage() == "taunt_job_failed")
        self._assert_identity(failed, world, owner)
        assert "never answered" in logged_text(failed, "error")

    @pytest.mark.asyncio
    async def test_a_lost_claim_logs_rather_than_storing_a_line(
        self, session: AsyncSession, world: str, owner: str
    ) -> None:
        """Another task finished the row while this one was waiting on the model."""
        await floor_with_bravest(session, world)
        job_id = await _queued_job(session, world, owner)

        class _Overtaken:
            async def complete(self, _prompt: str) -> str:
                async with db_session.async_session_maker() as other:
                    await other.execute(
                        update(TauntJob).where(col(TauntJob.id) == job_id).values(status=JobStatus.FAILED)
                    )
                    await other.commit()
                return persona_response(LINE)

        with capture_logs(taunt_service.LOGGER, level=logging.INFO) as records:
            await taunt_service.run_taunt_job(job_id, _Overtaken())

        lost = next(r for r in records if r.getMessage() == "taunt_job_claim_lost")
        self._assert_identity(lost, world, owner)
        job = await _reload(session, job_id)
        assert job.status == JobStatus.FAILED
        assert job.text is None
        assert link_service.actor_taunt_due() == []

    @pytest.mark.asyncio
    async def test_an_unhandled_exception_logs_a_crash(
        self, session: AsyncSession, world: str, owner: str, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        job_id = await _queued_job(session, world, owner)

        async def boom(*_args: object) -> None:
            msg = "the floor store is gone"
            raise RuntimeError(msg)

        monkeypatch.setattr(floor_fill, "read_floor", boom)
        with capture_logs(taunt_service.LOGGER, level=logging.INFO) as records:
            await taunt_service.run_taunt_job(job_id)

        crashed = next(r for r in records if r.getMessage() == "taunt_job_crashed")
        assert logged_text(crashed, "job_id") == str(job_id)


class TestJobBound:
    """#873: a taunt's model call is bounded from slot acquisition by ``ISEKAI_AUX_JOB_BOUND_S``."""

    @pytest.mark.asyncio
    async def test_a_call_held_past_the_bound_fails_the_job(
        self, session: AsyncSession, world: str, owner: str, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        monkeypatch.setattr(settings, "aux_job_bound_s", HELD_BOUND_S)
        await floor_with_bravest(session, world)
        gated = GatedClient(persona_response(LINE))
        monkeypatch.setattr(taunt_service, "default_model_client", lambda: gated)

        with capture_logs(taunt_service.LOGGER, level=logging.INFO) as records:
            try:
                job_id = await taunt_service.schedule_taunt_for_death(session, world, _killed_by(owner))
                await asyncio.wait_for(gated.entered.wait(), GATE_TIMEOUT_S)
                await asyncio.wait_for(taunt_service.drain_jobs(), DRAIN_TIMEOUT_S)
            finally:
                await release_and_drain([gated], taunt_service.drain_jobs)

        assert job_id is not None
        job = await _reload(session, job_id)
        assert job.status == JobStatus.FAILED
        assert job.error is not None
        assert AUX_JOB_BOUND_ERROR_KEY in job.error
        assert str(HELD_BOUND_S) in job.error
        assert job.attempts == gated.calls == 1
        assert job.text is None
        (call,) = await model_calls_for(session, job_id)
        assert call.kind is ModelCallKind.TAUNT
        assert call.taunt_job_id == job_id
        assert call.outcome is ModelCallOutcome.TIMEOUT
        assert call.response is None
        assert "taunt_job_failed" in logged_events(records)
        await assert_one_aux_bound_audit(session, job_id, kind=ModelCallKind.TAUNT, service_account=owner)
        assert owner not in link_service.actor_taunt_due()
        assert await taunt_service.stored_taunts(session, [owner]) == []
        await assert_both_slots_are_free()

    @pytest.mark.asyncio
    async def test_time_queued_for_a_slot_does_not_count_against_the_bound(
        self, session: AsyncSession, world: str, owner: str, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        """A guard: the bound starts at slot acquisition, so a taunt waiting behind a full cap is not failed."""
        monkeypatch.setattr(settings, "aux_job_bound_s", QUEUED_BOUND_S)
        await floor_with_bravest(session, world)
        gated = GatedClient(persona_response(LINE))
        monkeypatch.setattr(taunt_service, "default_model_client", lambda: gated)
        semaphore = invention_service.model_call_semaphore()

        try:
            async with hold_both_slots():
                job_id = await taunt_service.schedule_taunt_for_death(session, world, _killed_by(owner))
                await _wait_until(lambda: semaphore.waiting == 1)
                # A negative assertion needs elapsed time: three times the bound, spent queued.
                await asyncio.sleep(QUEUED_BOUND_S * 3)

                assert job_id is not None
                assert (await _reload(session, job_id)).status != JobStatus.FAILED
                assert gated.calls == 0
        finally:
            await release_and_drain([gated], taunt_service.drain_jobs)

        done = await _reload(session, job_id)
        assert done.status == JobStatus.GRANTED, done.error
        assert done.text == LINE
        assert gated.calls == 1
        assert await aux_transition_rows(session, job_id) == []


async def _queued_job(session: AsyncSession, world: str, owner: str) -> UUID:
    """A queued row written directly, so a test can drive ``run_taunt_job`` by hand."""
    job = TauntJob(
        world=world,
        floor=TAUNT_FLOOR,
        actor=owner,
        bravest_actor=BRAVEST_ACTOR,
        bravest_event_id=BRAVEST_EVENT_ID,
        status=JobStatus.QUEUED,
    )
    session.add(job)
    await session.commit()
    await session.refresh(job)
    return job.id


class TestRecordedCapture:
    """The taunt prompt has a capture of its own, keyed by its own hash (D-LLM).

    No stub: the line is read off disk exactly as a live answer would be, which
    is what makes "a recorded fixture serves the line offline" true without a
    live model.
    """

    RECORDED_WORLD = "taunt-recorded"

    @pytest.mark.asyncio
    async def test_the_recorded_capture_becomes_the_stored_taunt(
        self, session: AsyncSession, owner: str, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        monkeypatch.setattr(settings, "world_flavor", WORLD_FLAVOR)
        world = self.RECORDED_WORLD
        existing = await session.execute(select(FloorRecord).where(col(FloorRecord.world) == world))
        if existing.scalars().first() is None:
            await floor_with_bravest(session, world)

        job_id = await taunt_service.schedule_taunt_for_death(session, world, _killed_by(owner))
        await taunt_service.drain_jobs()

        assert job_id is not None
        job = await _reload(session, job_id)
        assert job.status == JobStatus.GRANTED, job.error
        assert job.text is not None
        assert BRAVEST_NAME in job.text
        rows = await model_calls_for(session, job_id)
        assert [row.outcome for row in rows] == [ModelCallOutcome.OK]
