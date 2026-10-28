"""The mining pipeline end to end against real Postgres (RFC 0001 C3).

Two halves, the same split ``test_invention_service.py`` keeps. The
fixture-flow test monkeypatches nothing: the capture is read by prompt hash the
way a live capture would be (D-LLM), and the compiler and the dedupe both run
for real. The state-machine tests serve a stub, because what they pin is the
runner's own decisions -- what is retried, what is dropped, what a lost claim
does -- and not the content of any capture.

All of it lives here rather than in ``tests/unit`` because every terminal
transition is a row: ``tests/unit/conftest`` refuses a database session.
"""

from __future__ import annotations

import asyncio
import json
import logging
from collections.abc import Callable, Collection
from typing import Any
from uuid import UUID, uuid4

import pytest
from sqlalchemy import func, select
from sqlalchemy.ext.asyncio import AsyncSession
from sqlmodel import col

from isekai_oracle.contract.event import Event
from isekai_oracle.core.config import AUX_JOB_BOUND_ERROR_KEY, settings
from isekai_oracle.invention import service as invention_service
from isekai_oracle.invention.client import ModelOutputError
from isekai_oracle.models.actor_mining_state import ActorMiningState
from isekai_oracle.models.invention_job import InventionJob, JobStatus
from isekai_oracle.models.mined_motif import MinedMotif, MinedMotifStatus
from isekai_oracle.models.mining_job import MiningJob, MiningJobStatus
from isekai_oracle.models.model_call import ModelCall, ModelCallClientKind, ModelCallKind, ModelCallOutcome
from isekai_oracle.motifs.compiler import compile_motif
from isekai_oracle.motifs.engine import MotifEngine
from isekai_oracle.motifs.loader import load_shipped_motifs
from isekai_oracle.motifs.window import MINING_WINDOW_EVENTS
from isekai_oracle.services import mining_service
from isekai_oracle.tests.helpers.events import make_event, make_turn_event
from isekai_oracle.tests.helpers.invention import (
    DRAIN_TIMEOUT_S,
    GATE_TIMEOUT_S,
    HELD_BOUND_S,
    QUEUED_BOUND_S,
    GatedClient,
    StubClient,
    _make_job,
    _wait_until,
    assert_both_slots_are_free,
    assert_one_aux_bound_audit,
    aux_transition_rows,
    hold_both_slots,
    model_calls_for,
    release_and_drain,
    valid_response,
)
from isekai_oracle.tests.helpers.invention import _run_one as _run_invention
from isekai_oracle.tests.helpers.invention import _serve as _serve_invention
from isekai_oracle.tests.helpers.logs import capture_logs, logged_events, logged_text
from isekai_oracle.tests.helpers.mining import (
    MINED_MOTIF_ID,
    malformed_probe_events,
    mined_document,
    mining_events,
    mining_response,
)
from isekai_oracle.tests.helpers.motifs import STALE_WHERE_DOC
from isekai_oracle.tests.integration.support.skills import MinedMotifRowFactory

WORLD = "mining-world"

pytestmark = pytest.mark.usefixtures("configured_engine")
"""``add_mined_motif`` reaches the process-lifetime engine; every test here gets its own (``conftest.py``)."""

NOVEL_DOC: dict[str, Any] = {
    "id": "mined:sprint_then_jump",
    "kind": "sequence",
    "threshold": 4,
    "decay_half_life_s": 150,
    "pattern": {"steps": [{"verb": "sprint"}, {"verb": "jump"}], "max_gap_turns": 1},
}

SHIPPED_PATTERN_DOC: dict[str, Any] = {
    "id": "mined:rolling_punish",
    "kind": "sequence",
    "threshold": 12,
    "decay_half_life_s": 120,
    "pattern": {"steps": [{"verb": "dodge"}, {"verb": "strike"}], "max_gap_turns": 1},
}


HOSTILE = "enemy:hollow-1"


def actor() -> str:
    return f"player:{uuid4().hex[:8]}"


def window(count: int, owner: str, *, start: int = 0) -> list[Event]:
    """A synthetic window of ``count`` of ``owner``'s own events, for the scheduling gate only.

    The miner counts only the actor's own events (#773), so the window names its
    owner. ``start`` offsets the ids and the clock, for a second window that is
    newer than the first.
    """
    return [
        make_event(id=f"event:{index:04d}", actor=owner, t_ticks=index * 100, verb="dodge")
        for index in range(start, start + count)
    ]


def watched(count: int, owner: str, *, start: int = 0) -> list[Event]:
    """``count`` events another body acted while ``owner`` watched: never ``owner``'s own play."""
    return [
        make_event(id=f"watched:{index:04d}", actor=HOSTILE, t_ticks=index * 100 + 50, observers=[owner])
        for index in range(start, start + count)
    ]


@pytest.fixture
def serve_motif(monkeypatch: pytest.MonkeyPatch) -> Callable[..., StubClient]:
    def _serve(*script: str | Exception) -> StubClient:
        client = StubClient(*script)
        monkeypatch.setattr(mining_service, "default_model_client", lambda: client)
        return client

    return _serve


@pytest.fixture
def no_backoff(monkeypatch: pytest.MonkeyPatch) -> None:
    async def instant(_seconds: float) -> None:
        return None

    monkeypatch.setattr(invention_service, "SLEEP", instant)


async def _reload(session: AsyncSession, job_id: UUID) -> MiningJob:
    session.expire_all()
    job: MiningJob | None = await session.get(MiningJob, job_id)
    assert job is not None
    return job


async def _mined_rows(session: AsyncSession, owner: str) -> list[MinedMotif]:
    result = await session.execute(
        select(MinedMotif).where(col(MinedMotif.actor) == owner).order_by(col(MinedMotif.motif_id))
    )
    return list(result.scalars().all())


async def _job_count(session: AsyncSession, owner: str) -> int:
    result = await session.execute(select(func.count()).select_from(MiningJob).where(col(MiningJob.actor) == owner))
    return int(result.scalar_one())


async def _mining_state(session: AsyncSession, owner: str) -> ActorMiningState | None:
    state: ActorMiningState | None = await session.get(ActorMiningState, owner)
    return state


class TestSchema:
    """Every new table round-trips, and ``model_call`` still serves both pipelines."""

    @pytest.mark.asyncio
    async def test_a_mined_motif_row_round_trips(self, session: AsyncSession) -> None:
        owner = actor()
        session.add(
            MinedMotif(
                world=WORLD,
                actor=owner,
                motif_id=MINED_MOTIF_ID,
                document=NOVEL_DOC,
                source_window=["event:1", "event:2"],
                prompt_hash="deadbeef",
                status=MinedMotifStatus.ACTIVE,
            )
        )
        await session.commit()

        rows = await _mined_rows(session, owner)
        assert [row.motif_id for row in rows] == [MINED_MOTIF_ID]
        assert rows[0].document == NOVEL_DOC
        assert rows[0].source_window == ["event:1", "event:2"]

    @pytest.mark.asyncio
    async def test_two_dropped_rows_may_share_a_motif_id(self, session: AsyncSession) -> None:
        """The partial unique index gates ``active`` only: a rejected candidate is still audited."""
        owner = actor()
        for _ in range(2):
            session.add(
                MinedMotif(
                    world=WORLD,
                    actor=owner,
                    motif_id="mined:collides",
                    document=NOVEL_DOC,
                    source_window=[],
                    prompt_hash="deadbeef",
                    status=MinedMotifStatus.DROPPED,
                )
            )
        await session.commit()

        assert len(await _mined_rows(session, owner)) == 2

    @pytest.mark.asyncio
    async def test_an_actor_mining_state_row_round_trips(self, session: AsyncSession) -> None:
        owner = actor()
        session.add(ActorMiningState(actor=owner, last_mined_t_ms=8_000))
        await session.commit()

        state = await _mining_state(session, owner)
        assert state is not None
        assert state.last_mined_t_ms == 8_000

    @pytest.mark.asyncio
    async def test_a_model_call_may_name_a_mining_job(self, session: AsyncSession) -> None:
        job = MiningJob(actor=actor(), world=WORLD, window_json=[], status=MiningJobStatus.QUEUED)
        session.add(job)
        await session.commit()
        await session.refresh(job)

        session.add(
            ModelCall(
                kind=ModelCallKind.MINING,
                job_id=None,
                mining_job_id=job.id,
                client_kind=ModelCallClientKind.STUB,
                prompt_hash="deadbeef",
                prompt="p",
                response="r",
                latency_ms=1.0,
                outcome=ModelCallOutcome.OK,
                attempt=1,
                motif_id=MINED_MOTIF_ID,
                event_ids=[],
            )
        )
        await session.commit()

        result = await session.execute(select(ModelCall).where(col(ModelCall.mining_job_id) == job.id))
        row = result.scalar_one()
        assert row.job_id is None

    @pytest.mark.asyncio
    async def test_a_model_call_may_still_name_an_invention_job(self, session: AsyncSession) -> None:
        """The widened FK must not have cost the invention pipeline its own provenance."""
        job_id = await _make_job(session, status=JobStatus.RUNNING)

        session.add(
            ModelCall(
                kind=ModelCallKind.INVENTION,
                job_id=job_id,
                mining_job_id=None,
                client_kind=ModelCallClientKind.STUB,
                prompt_hash="deadbeef",
                prompt="p",
                response="r",
                latency_ms=1.0,
                outcome=ModelCallOutcome.OK,
                attempt=1,
                motif_id="dodge_then_strike",
                event_ids=[],
            )
        )
        await session.commit()

        result = await session.execute(select(ModelCall).where(col(ModelCall.job_id) == job_id))
        assert result.scalar_one().mining_job_id is None


class TestMaybeSchedule:
    @pytest.mark.asyncio
    async def test_a_window_at_the_threshold_schedules_one_job(
        self, session: AsyncSession, serve_motif: Callable[..., StubClient]
    ) -> None:
        serve_motif(json.dumps(NOVEL_DOC))
        owner = actor()

        job_id = await mining_service.maybe_schedule(session, owner, window(mining_service.MINING_MIN_EVENTS, owner))
        await mining_service.drain_jobs()

        assert job_id is not None
        assert await _job_count(session, owner) == 1

    @pytest.mark.asyncio
    async def test_a_short_window_schedules_nothing(self, session: AsyncSession) -> None:
        owner = actor()

        job_id = await mining_service.maybe_schedule(
            session, owner, window(mining_service.MINING_MIN_EVENTS - 1, owner)
        )

        assert job_id is None
        assert await _job_count(session, owner) == 0

    @pytest.mark.asyncio
    async def test_an_empty_window_schedules_nothing(self, session: AsyncSession) -> None:
        owner = actor()

        assert await mining_service.maybe_schedule(session, owner, []) is None
        assert await _job_count(session, owner) == 0

    @pytest.mark.asyncio
    async def test_it_does_not_schedule_a_second_job_while_one_is_in_flight(
        self, session: AsyncSession, serve_motif: Callable[..., StubClient]
    ) -> None:
        """One mining call per actor at a time: the second window has nothing new to say yet."""
        serve_motif(json.dumps(NOVEL_DOC))
        owner = actor()
        events = window(mining_service.MINING_MIN_EVENTS, owner)

        first = await mining_service.maybe_schedule(session, owner, events)
        second = await mining_service.maybe_schedule(session, owner, events)
        await mining_service.drain_jobs()

        assert first is not None
        assert second is None
        assert await _job_count(session, owner) == 1

    @pytest.mark.asyncio
    async def test_a_job_in_flight_holds_off_a_window_with_enough_new_play(self, session: AsyncSession) -> None:
        """The in-flight gate on its own: the window clears every other gate, and a queued job still wins.

        The test above is refused by the watermark first, since its second
        window holds no new own play (#773).
        """
        owner = actor()
        session.add(MiningJob(actor=owner, world=WORLD, window_json=[], status=MiningJobStatus.QUEUED))
        await session.commit()

        assert (
            await mining_service.maybe_schedule(session, owner, window(mining_service.MINING_MIN_EVENTS, owner))
            is None
        )
        assert await _job_count(session, owner) == 1

    @pytest.mark.asyncio
    async def test_it_advances_the_actors_mining_watermark(
        self, session: AsyncSession, serve_motif: Callable[..., StubClient]
    ) -> None:
        """Claimed when the call is made, not when it succeeds.

        A window is spoken for the moment a model call is made about it. Waiting
        for acceptance would leave a failed or duplicate-answering job's window
        immediately free to be asked about again, which is a model call per
        batch for as long as the actor keeps playing the same way.
        """
        serve_motif(json.dumps(NOVEL_DOC))
        owner = actor()
        events = window(mining_service.MINING_MIN_EVENTS, owner)

        await mining_service.maybe_schedule(session, owner, events)
        await mining_service.drain_jobs()

        state = await _mining_state(session, owner)
        assert state is not None
        assert state.last_mined_t_ms == max(event.t_ticks for event in events)

    @pytest.mark.asyncio
    async def test_a_failed_job_does_not_free_the_window_again(
        self, session: AsyncSession, serve_motif: Callable[..., StubClient], no_backoff: None
    ) -> None:
        assert no_backoff is None
        serve_motif(TimeoutError("the model never answered"))
        owner = actor()
        events = window(mining_service.MINING_MIN_EVENTS, owner)

        await mining_service.maybe_schedule(session, owner, events)
        await mining_service.drain_jobs()

        assert await mining_service.maybe_schedule(session, owner, events) is None

    @pytest.mark.asyncio
    async def test_it_does_not_re_mine_a_window_it_has_already_mined(
        self, session: AsyncSession, serve_motif: Callable[..., StubClient]
    ) -> None:
        """``last_mined_t_ms`` is what stops the same play being mined on every batch."""
        serve_motif(json.dumps(NOVEL_DOC))
        owner = actor()
        events = window(mining_service.MINING_MIN_EVENTS, owner)

        await mining_service.maybe_schedule(session, owner, events)
        await mining_service.drain_jobs()
        again = await mining_service.maybe_schedule(session, owner, events)
        await mining_service.drain_jobs()

        assert again is None
        assert await _job_count(session, owner) == 1

    @pytest.mark.asyncio
    async def test_a_hostile_body_is_never_mined(self, session: AsyncSession) -> None:
        """A mined motif is world-wide, so an enemy's habits must never become one (#773)."""
        owner = f"enemy:hollow-{uuid4().hex[:8]}"

        assert (
            await mining_service.maybe_schedule(session, owner, window(mining_service.MINING_MIN_EVENTS, owner))
            is None
        )
        assert await _job_count(session, owner) == 0

    @pytest.mark.asyncio
    async def test_an_npc_body_is_never_mined(self, session: AsyncSession) -> None:
        owner = f"npc:persona:{uuid4().hex[:8]}"

        assert (
            await mining_service.maybe_schedule(session, owner, window(mining_service.MINING_MIN_EVENTS, owner))
            is None
        )
        assert await _job_count(session, owner) == 0

    @pytest.mark.asyncio
    async def test_an_unprefixed_actor_is_mined(
        self, session: AsyncSession, serve_motif: Callable[..., StubClient]
    ) -> None:
        """The gate is a negative test: only ``enemy:`` and ``npc:`` ids are refused.

        Production ids are always prefixed by the authority, so this is exact
        there; an id of no known shape is treated as a body worth mining.
        """
        serve_motif(json.dumps(NOVEL_DOC))
        owner = f"actor:{uuid4().hex[:8]}"

        job_id = await mining_service.maybe_schedule(session, owner, window(mining_service.MINING_MIN_EVENTS, owner))
        await mining_service.drain_jobs()

        assert job_id is not None
        assert await _job_count(session, owner) == 1

    @pytest.mark.asyncio
    async def test_events_the_actor_only_watched_do_not_count_toward_the_gate(self, session: AsyncSession) -> None:
        owner = actor()
        events = sorted([*window(30, owner), *watched(30, owner)], key=lambda event: event.t_ticks)

        assert await mining_service.maybe_schedule(session, owner, events) is None
        assert await _job_count(session, owner) == 0

    @pytest.mark.asyncio
    async def test_the_job_window_holds_only_the_actors_own_events(
        self, session: AsyncSession, serve_motif: Callable[..., StubClient]
    ) -> None:
        serve_motif(json.dumps(NOVEL_DOC))
        owner = actor()
        own = window(mining_service.MINING_MIN_EVENTS, owner)
        events = sorted([*own, *watched(10, owner)], key=lambda event: event.t_ticks)

        job_id = await mining_service.maybe_schedule(session, owner, events)
        await mining_service.drain_jobs()

        assert job_id is not None
        job = await _reload(session, job_id)
        assert [doc["id"] for doc in job.window_json] == [event.id for event in own]

    @pytest.mark.asyncio
    async def test_last_mined_watermark_follows_own_events(
        self, session: AsyncSession, serve_motif: Callable[..., StubClient]
    ) -> None:
        """A newer watched event neither sets the watermark nor re-triggers mining."""
        serve_motif(json.dumps(NOVEL_DOC))
        owner = actor()
        own = window(mining_service.MINING_MIN_EVENTS, owner)

        await mining_service.maybe_schedule(session, owner, [*own, *watched(1, owner, start=1000)])
        await mining_service.drain_jobs()
        again = await mining_service.maybe_schedule(session, owner, [*own, *watched(1, owner, start=2000)])
        await mining_service.drain_jobs()

        state = await _mining_state(session, owner)
        assert state is not None
        assert state.last_mined_t_ms == max(event.t_ticks for event in own)
        assert again is None
        assert await _job_count(session, owner) == 1

    @pytest.mark.asyncio
    async def test_a_window_needs_forty_new_own_events_to_be_mined_again(
        self, session: AsyncSession, serve_motif: Callable[..., StubClient]
    ) -> None:
        """The persisted window always holds forty own events now, so only new ones count (#773)."""
        serve_motif(json.dumps(NOVEL_DOC))
        owner = actor()
        minimum = mining_service.MINING_MIN_EVENTS

        first = await mining_service.maybe_schedule(session, owner, window(minimum, owner))
        await mining_service.drain_jobs()
        too_few_new = await mining_service.maybe_schedule(session, owner, window(minimum, owner, start=10))
        await mining_service.drain_jobs()
        enough_new = await mining_service.maybe_schedule(session, owner, window(minimum, owner, start=minimum))
        await mining_service.drain_jobs()

        assert first is not None
        assert too_few_new is None
        assert enough_new is not None
        assert await _job_count(session, owner) == 2


def test_the_retained_depth_covers_the_gate() -> None:
    """The engine keeps enough of a player's own events for the miner to ever fire (#773)."""
    assert MINING_WINDOW_EVENTS >= mining_service.MINING_MIN_EVENTS


class TestTheEnginesWindowFeedsTheMiner:
    """The persisted window the link hands the miner reaches the gate on a player's own play (#773)."""

    TURNS = 43

    @pytest.mark.asyncio
    async def test_forty_three_own_turns_make_maybe_schedule_fire_for_a_player(
        self, session: AsyncSession, serve_motif: Callable[..., StubClient]
    ) -> None:
        serve_motif(json.dumps(NOVEL_DOC))
        owner = actor()
        engine = MotifEngine(load_shipped_motifs())
        for turn in range(self.TURNS):
            engine.ingest(make_turn_event(turn, actor=owner))

        job_id = await mining_service.maybe_schedule(session, owner, engine.actor_windows([owner])[owner])
        await mining_service.drain_jobs()

        assert job_id is not None
        assert await _job_count(session, owner) == 1

    @pytest.mark.asyncio
    async def test_the_same_stream_with_only_watched_events_does_not(self, session: AsyncSession) -> None:
        """A legacy row polluted with watched play: an engine after #773 never folds these itself."""
        owner = actor()
        engine = MotifEngine(load_shipped_motifs())
        engine.seed_windows(
            {owner: [make_turn_event(turn, actor=HOSTILE, observers=[owner]) for turn in range(self.TURNS)]}
        )

        assert await mining_service.maybe_schedule(session, owner, engine.actor_windows([owner])[owner]) is None
        assert await _job_count(session, owner) == 0


class TestFixtureFlowToAccepted:
    """The capture is read by prompt hash, as a live one would be (D-LLM)."""

    @pytest.mark.asyncio
    async def test_a_recorded_reply_becomes_an_active_mined_motif(self, session: AsyncSession) -> None:
        owner = actor()

        job_id = await mining_service.enqueue(session, owner, WORLD, mining_events())
        await mining_service.drain_jobs()

        job = await _reload(session, job_id)
        assert job.status == MiningJobStatus.ACCEPTED
        rows = await _mined_rows(session, owner)
        assert [(row.motif_id, row.status) for row in rows] == [(MINED_MOTIF_ID, MinedMotifStatus.ACTIVE)]

    @pytest.mark.asyncio
    async def test_the_stored_document_is_the_compiled_form_of_the_reply(self, session: AsyncSession) -> None:
        """Stored as it compiled, not as it arrived: the row is what reloads into the engine.

        The two differ in exactly two ways, both of them the pipeline's doing --
        the ``mined:`` prefix on the id, and the defaults the grammar fills in
        (an omitted step ``outcome`` becomes an explicit null). Asserting
        against the compiled form is what pins that a reload cannot produce a
        different motif from the one that was accepted.
        """
        owner = actor()

        await mining_service.enqueue(session, owner, WORLD, mining_events())
        await mining_service.drain_jobs()

        expected = compile_motif({**mined_document(), "id": MINED_MOTIF_ID}).motif
        assert (await _mined_rows(session, owner))[0].document == expected.model_dump(mode="json", by_alias=True)

    @pytest.mark.asyncio
    async def test_the_stored_document_reloads_into_the_same_motif(self, session: AsyncSession) -> None:
        owner = actor()

        await mining_service.enqueue(session, owner, WORLD, mining_events())
        await mining_service.drain_jobs()

        row = (await _mined_rows(session, owner))[0]
        assert compile_motif(row.document).motif.id == MINED_MOTIF_ID

    @pytest.mark.asyncio
    async def test_the_source_window_names_the_events_it_was_mined_from(self, session: AsyncSession) -> None:
        owner = actor()
        events = mining_events()

        await mining_service.enqueue(session, owner, WORLD, events)
        await mining_service.drain_jobs()

        assert (await _mined_rows(session, owner))[0].source_window == sorted(event.id for event in events)

    @pytest.mark.asyncio
    async def test_the_model_call_row_names_the_mining_job(self, session: AsyncSession) -> None:
        """D-LLM: a mining call is logged with the window behind it, exactly as an invention call is."""
        owner = actor()

        job_id = await mining_service.enqueue(session, owner, WORLD, mining_events())
        await mining_service.drain_jobs()

        result = await session.execute(select(ModelCall).where(col(ModelCall.mining_job_id) == job_id))
        calls = list(result.scalars().all())
        assert len(calls) == 1
        assert calls[0].job_id is None
        # No motif: this call is what produced one. The window is its provenance.
        assert calls[0].motif_id is None
        assert set(calls[0].event_ids) == {event.id for event in mining_events()}
        assert calls[0].outcome == ModelCallOutcome.OK

    @pytest.mark.asyncio
    async def test_the_engine_starts_tracking_the_new_motif(
        self, session: AsyncSession, configured_engine: MotifEngine
    ) -> None:
        owner = actor()

        await mining_service.enqueue(session, owner, WORLD, mining_events())
        await mining_service.drain_jobs()

        assert MINED_MOTIF_ID in {compiled.motif.id for compiled in configured_engine._motifs}

    @pytest.mark.asyncio
    async def test_it_logs_the_acceptance(self, session: AsyncSession) -> None:
        owner = actor()

        with capture_logs(logging.getLogger(mining_service.__name__), logging.INFO) as records:
            await mining_service.enqueue(session, owner, WORLD, mining_events())
            await mining_service.drain_jobs()

        assert "mined_motif_accepted" in logged_events(records)
        accepted = next(r for r in records if r.getMessage() == "mined_motif_accepted")
        assert logged_text(accepted, "motif_id") == MINED_MOTIF_ID


class TestRejection:
    @pytest.mark.asyncio
    async def test_an_unparseable_reply_is_dropped(
        self, session: AsyncSession, serve_motif: Callable[..., StubClient]
    ) -> None:
        serve_motif("I would rather talk about the weather.")
        owner = actor()

        job_id = await mining_service.enqueue(session, owner, WORLD, mining_events())
        await mining_service.drain_jobs()

        assert (await _reload(session, job_id)).status == MiningJobStatus.DROPPED

    @pytest.mark.asyncio
    async def test_a_document_outside_the_grammar_is_dropped(self, session: AsyncSession) -> None:
        """D-VERBS: a motif over an invented verb is a validation failure, not a new verb.

        Read by prompt hash through ``RecordedModelClient``, the same fixture-flow
        discipline ``TestFixtureFlowToAccepted`` uses for the valid reply -- an
        inline ``StubClient`` string cannot be swapped for a real model capture
        later (#40), but a fixture file can, and this is exactly the ugly
        malformed shape worth keeping as one for C2's record command to replace.
        """
        owner = actor()

        job_id = await mining_service.enqueue(session, owner, WORLD, malformed_probe_events())
        await mining_service.drain_jobs()

        assert (await _reload(session, job_id)).status == MiningJobStatus.DROPPED

    @pytest.mark.asyncio
    async def test_a_candidate_carrying_an_authored_window_is_dropped(
        self, session: AsyncSession, serve_motif: Callable[..., StubClient]
    ) -> None:
        """A motif has no authored window any more (#442): the window is derived from the pattern's
        own turn counts, so a model reply that still names one fails the grammar. Never reaches
        ``add_motifs``."""
        serve_motif(json.dumps({**NOVEL_DOC, "window_ticks": 2000}))
        owner = actor()

        job_id = await mining_service.enqueue(session, owner, WORLD, mining_events())
        await mining_service.drain_jobs()

        assert (await _reload(session, job_id)).status == MiningJobStatus.DROPPED
        assert [row for row in await _mined_rows(session, owner) if row.status == MinedMotifStatus.ACTIVE] == []

    @pytest.mark.asyncio
    async def test_an_oversized_max_gap_is_dropped(
        self, session: AsyncSession, serve_motif: Callable[..., StubClient]
    ) -> None:
        oversized_pattern = {**NOVEL_DOC["pattern"], "max_gap_turns": mining_service.MAX_MINED_GAP_TURNS + 1}
        serve_motif(json.dumps({**NOVEL_DOC, "pattern": oversized_pattern}))
        owner = actor()

        job_id = await mining_service.enqueue(session, owner, WORLD, mining_events())
        await mining_service.drain_jobs()

        assert (await _reload(session, job_id)).status == MiningJobStatus.DROPPED

    @pytest.mark.asyncio
    async def test_an_oversized_span_is_dropped(
        self, session: AsyncSession, serve_motif: Callable[..., StubClient]
    ) -> None:
        """``span_turns`` lives on the frequency pattern, not on sequence's ``max_gap_turns`` -- its own kind."""
        frequency_doc = {
            "id": "mined:sprint_burst",
            "kind": "frequency",
            "threshold": NOVEL_DOC["threshold"],
            "decay_half_life_s": NOVEL_DOC["decay_half_life_s"],
            "pattern": {"verb": "sprint", "count": 3, "span_turns": mining_service.MAX_MINED_GAP_TURNS + 1},
        }
        serve_motif(json.dumps(frequency_doc))
        owner = actor()

        job_id = await mining_service.enqueue(session, owner, WORLD, mining_events())
        await mining_service.drain_jobs()

        assert (await _reload(session, job_id)).status == MiningJobStatus.DROPPED

    @pytest.mark.asyncio
    async def test_a_dropped_candidate_activates_no_motif(
        self, session: AsyncSession, serve_motif: Callable[..., StubClient]
    ) -> None:
        serve_motif("not json at all")
        owner = actor()

        await mining_service.enqueue(session, owner, WORLD, mining_events())
        await mining_service.drain_jobs()

        assert [row for row in await _mined_rows(session, owner) if row.status == MinedMotifStatus.ACTIVE] == []

    @pytest.mark.asyncio
    async def test_it_logs_the_rejection_with_a_reason(
        self, session: AsyncSession, serve_motif: Callable[..., StubClient]
    ) -> None:
        serve_motif("not json at all")
        owner = actor()

        with capture_logs(logging.getLogger(mining_service.__name__), logging.INFO) as records:
            await mining_service.enqueue(session, owner, WORLD, mining_events())
            await mining_service.drain_jobs()

        assert "mined_motif_rejected" in logged_events(records)


class TestDuplicates:
    @pytest.mark.asyncio
    async def test_a_shipped_id_is_dropped_as_a_duplicate(
        self, session: AsyncSession, serve_motif: Callable[..., StubClient]
    ) -> None:
        serve_motif(json.dumps({**NOVEL_DOC, "id": "dodge_then_strike"}))
        owner = actor()

        job_id = await mining_service.enqueue(session, owner, WORLD, mining_events())
        await mining_service.drain_jobs()

        assert (await _reload(session, job_id)).status == MiningJobStatus.DROPPED

    @pytest.mark.asyncio
    async def test_a_renamed_shipped_pattern_is_dropped_as_a_duplicate(
        self, session: AsyncSession, serve_motif: Callable[..., StubClient]
    ) -> None:
        """The case an id check alone would miss: the same play under a new name."""
        serve_motif(json.dumps(SHIPPED_PATTERN_DOC))
        owner = actor()

        job_id = await mining_service.enqueue(session, owner, WORLD, mining_events())
        await mining_service.drain_jobs()

        assert (await _reload(session, job_id)).status == MiningJobStatus.DROPPED

    @pytest.mark.asyncio
    async def test_an_already_active_mined_motif_is_dropped_as_a_duplicate(
        self, session: AsyncSession, serve_motif: Callable[..., StubClient]
    ) -> None:
        session.add(
            MinedMotif(
                world=WORLD,
                actor=actor(),
                motif_id=str(NOVEL_DOC["id"]),
                document=NOVEL_DOC,
                source_window=[],
                prompt_hash="deadbeef",
                status=MinedMotifStatus.ACTIVE,
            )
        )
        await session.commit()
        serve_motif(json.dumps(NOVEL_DOC))
        owner = actor()

        job_id = await mining_service.enqueue(session, owner, WORLD, mining_events())
        await mining_service.drain_jobs()

        assert (await _reload(session, job_id)).status == MiningJobStatus.DROPPED

    @pytest.mark.asyncio
    async def test_a_dropped_mined_motif_does_not_gate_a_later_candidate(
        self, session: AsyncSession, serve_motif: Callable[..., StubClient]
    ) -> None:
        """Only active rows gate: a rejected candidate is audit, not a reservation of its id."""
        session.add(
            MinedMotif(
                world=WORLD,
                actor=actor(),
                motif_id=str(NOVEL_DOC["id"]),
                document=NOVEL_DOC,
                source_window=[],
                prompt_hash="deadbeef",
                status=MinedMotifStatus.DROPPED,
            )
        )
        await session.commit()
        serve_motif(json.dumps(NOVEL_DOC))
        owner = actor()

        job_id = await mining_service.enqueue(session, owner, WORLD, mining_events())
        await mining_service.drain_jobs()

        assert (await _reload(session, job_id)).status == MiningJobStatus.ACCEPTED

    @pytest.mark.asyncio
    async def test_it_logs_the_duplicate(self, session: AsyncSession, serve_motif: Callable[..., StubClient]) -> None:
        serve_motif(json.dumps(SHIPPED_PATTERN_DOC))
        owner = actor()

        with capture_logs(logging.getLogger(mining_service.__name__), logging.INFO) as records:
            await mining_service.enqueue(session, owner, WORLD, mining_events())
            await mining_service.drain_jobs()

        assert "mined_motif_duplicate" in logged_events(records)


class TestTransportExhaustion:
    @pytest.mark.asyncio
    async def test_a_client_that_always_raises_fails_the_job(
        self, session: AsyncSession, serve_motif: Callable[..., StubClient], no_backoff: None
    ) -> None:
        """``failed``, not ``dropped``: the model never answered, so nothing was judged."""
        assert no_backoff is None
        client = serve_motif(TimeoutError("the model never answered"))
        owner = actor()

        job_id = await mining_service.enqueue(session, owner, WORLD, mining_events())
        await mining_service.drain_jobs()

        job = await _reload(session, job_id)
        assert job.status == MiningJobStatus.FAILED
        assert client.calls == invention_service.MAX_ATTEMPTS
        assert job.attempts == invention_service.MAX_ATTEMPTS

    @pytest.mark.asyncio
    async def test_a_capped_reply_fails_fast_without_a_retry(
        self, session: AsyncSession, serve_motif: Callable[..., StubClient], no_backoff: None
    ) -> None:
        """The token cap relies on this: a reasoning model that burns its budget is not asked again."""
        assert no_backoff is None
        client = serve_motif(ModelOutputError("model response exhausted its output token budget"))
        owner = actor()

        job_id = await mining_service.enqueue(session, owner, WORLD, mining_events())
        await mining_service.drain_jobs()

        job = await _reload(session, job_id)
        assert job.status == MiningJobStatus.FAILED
        assert client.calls == 1
        assert job.attempts == 1

    @pytest.mark.asyncio
    async def test_the_transport_error_lands_on_the_row(
        self, session: AsyncSession, serve_motif: Callable[..., StubClient], no_backoff: None
    ) -> None:
        assert no_backoff is None
        serve_motif(TimeoutError("the model never answered"))
        owner = actor()

        job_id = await mining_service.enqueue(session, owner, WORLD, mining_events())
        await mining_service.drain_jobs()

        assert "the model never answered" in str((await _reload(session, job_id)).error)

    @pytest.mark.asyncio
    async def test_it_creates_no_mined_motif_row(
        self, session: AsyncSession, serve_motif: Callable[..., StubClient], no_backoff: None
    ) -> None:
        assert no_backoff is None
        serve_motif(TimeoutError("the model never answered"))
        owner = actor()

        await mining_service.enqueue(session, owner, WORLD, mining_events())
        await mining_service.drain_jobs()

        assert await _mined_rows(session, owner) == []

    @pytest.mark.asyncio
    async def test_it_logs_the_failure(
        self, session: AsyncSession, serve_motif: Callable[..., StubClient], no_backoff: None
    ) -> None:
        assert no_backoff is None
        serve_motif(TimeoutError("the model never answered"))
        owner = actor()

        with capture_logs(logging.getLogger(mining_service.__name__), logging.INFO) as records:
            await mining_service.enqueue(session, owner, WORLD, mining_events())
            await mining_service.drain_jobs()

        assert "mining_job_failed" in logged_events(records)

    @pytest.mark.asyncio
    async def test_a_recovered_transport_still_accepts(
        self, session: AsyncSession, serve_motif: Callable[..., StubClient], no_backoff: None
    ) -> None:
        assert no_backoff is None
        serve_motif(TimeoutError("first"), json.dumps(NOVEL_DOC))
        owner = actor()

        job_id = await mining_service.enqueue(session, owner, WORLD, mining_events())
        await mining_service.drain_jobs()

        assert (await _reload(session, job_id)).status == MiningJobStatus.ACCEPTED


class TestRedrive:
    @pytest.mark.asyncio
    async def test_it_restarts_a_job_a_dead_process_left_running(
        self, session: AsyncSession, serve_motif: Callable[..., StubClient]
    ) -> None:
        serve_motif(json.dumps(NOVEL_DOC))
        owner = actor()
        orphan = MiningJob(
            actor=owner,
            world=WORLD,
            window_json=[event.model_dump(mode="json") for event in mining_events()],
            status=MiningJobStatus.RUNNING,
        )
        session.add(orphan)
        await session.commit()
        await session.refresh(orphan)

        redriven = await mining_service.redrive_unfinished(session)
        await mining_service.drain_jobs()

        assert redriven == 1
        assert (await _reload(session, orphan.id)).status == MiningJobStatus.ACCEPTED

    @pytest.mark.asyncio
    async def test_it_leaves_terminal_jobs_alone(
        self, session: AsyncSession, serve_motif: Callable[..., StubClient]
    ) -> None:
        serve_motif(json.dumps(NOVEL_DOC))
        finished = MiningJob(
            actor=actor(),
            world=WORLD,
            window_json=[],
            status=MiningJobStatus.DROPPED,
        )
        session.add(finished)
        await session.commit()
        await session.refresh(finished)

        redriven = await mining_service.redrive_unfinished(session)
        await mining_service.drain_jobs()

        assert redriven == 0
        assert (await _reload(session, finished.id)).status == MiningJobStatus.DROPPED

    @pytest.mark.asyncio
    async def test_a_redriven_job_rebuilds_its_window_from_the_row(
        self, session: AsyncSession, serve_motif: Callable[..., StubClient]
    ) -> None:
        """A restart has only the row to work from, so the window has to live on it."""
        serve_motif(mining_response())
        owner = actor()
        orphan = MiningJob(
            actor=owner,
            world=WORLD,
            window_json=[event.model_dump(mode="json") for event in mining_events()],
            status=MiningJobStatus.QUEUED,
        )
        session.add(orphan)
        await session.commit()
        await session.refresh(orphan)

        await mining_service.redrive_unfinished(session)
        await mining_service.drain_jobs()

        rows = await _mined_rows(session, owner)
        assert [row.motif_id for row in rows] == [MINED_MOTIF_ID]


class TestConcurrency:
    @pytest.mark.asyncio
    async def test_two_runners_racing_one_job_produce_one_mined_motif(
        self, session: AsyncSession, serve_motif: Callable[..., StubClient]
    ) -> None:
        """The terminal write is a compare-and-swap, so the loser writes nothing."""
        serve_motif(json.dumps(NOVEL_DOC))
        owner = actor()
        job = MiningJob(
            actor=owner,
            world=WORLD,
            window_json=[event.model_dump(mode="json") for event in mining_events()],
            status=MiningJobStatus.QUEUED,
        )
        session.add(job)
        await session.commit()
        await session.refresh(job)

        await asyncio.gather(mining_service.run_job(job.id), mining_service.run_job(job.id))

        assert len(await _mined_rows(session, owner)) == 1

    @pytest.mark.asyncio
    async def test_two_jobs_racing_the_same_motif_id_leave_the_loser_dropped(
        self, session: AsyncSession, serve_motif: Callable[..., StubClient]
    ) -> None:
        """A TOCTOU the app-level dedupe cannot see: two *different* jobs, each with a clean
        dedupe check at the moment it ran, answer with the same id at close to the same instant.
        Only the partial unique index on ``mined_motif.motif_id`` can pick a winner.

        Regression test for the hole ``_accept``'s two-commit split left open: the loser's
        insert raising ``IntegrityError`` must land the job ``dropped``, not leave it
        ``accepted`` with no ``MinedMotif`` row to show for it.
        """
        serve_motif(json.dumps(NOVEL_DOC))
        owner_a, owner_b = actor(), actor()
        window_json = [event.model_dump(mode="json") for event in mining_events()]
        job_a = MiningJob(actor=owner_a, world=WORLD, window_json=window_json, status=MiningJobStatus.QUEUED)
        job_b = MiningJob(actor=owner_b, world=WORLD, window_json=window_json, status=MiningJobStatus.QUEUED)
        session.add(job_a)
        session.add(job_b)
        await session.commit()
        await session.refresh(job_a)
        await session.refresh(job_b)
        # Captured before either reload: the first reload's `expire_all` also expires
        # the *other* job's still-unread attributes, `id` included, and reading an
        # expired attribute outside of an awaited call is its own `MissingGreenlet`.
        job_a_id, job_b_id = job_a.id, job_b.id

        with capture_logs(logging.getLogger(mining_service.__name__), logging.INFO) as records:
            await asyncio.gather(mining_service.run_job(job_a_id), mining_service.run_job(job_b_id))

        # Read immediately, not kept as ORM objects: `_reload`'s `expire_all` blanket-expires
        # the whole identity map, so a second `_reload` would silently invalidate the first
        # object's attributes again before they were ever read.
        status_a = (await _reload(session, job_a_id)).status
        status_b = (await _reload(session, job_b_id)).status
        assert {status_a, status_b} == {MiningJobStatus.ACCEPTED, MiningJobStatus.DROPPED}

        result = await session.execute(select(MinedMotif).where(col(MinedMotif.motif_id) == NOVEL_DOC["id"]))
        rows = list(result.scalars().all())
        assert [row.status for row in rows] == [MinedMotifStatus.ACTIVE]

        assert "mined_motif_duplicate" in logged_events(records)
        assert "mining_job_claim_lost" not in logged_events(records)


class TestJobBound:
    """#873: a mining job's model call is bounded from slot acquisition by ``ISEKAI_AUX_JOB_BOUND_S``."""

    @pytest.mark.asyncio
    async def test_a_call_held_past_the_bound_fails_the_job(
        self, session: AsyncSession, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        monkeypatch.setattr(settings, "aux_job_bound_s", HELD_BOUND_S)
        gated = GatedClient(mining_response())
        monkeypatch.setattr(mining_service, "default_model_client", lambda: gated)
        owner = actor()

        with capture_logs(mining_service.LOGGER, level=logging.INFO) as records:
            try:
                job_id = await mining_service.enqueue(session, owner, WORLD, mining_events())
                await asyncio.wait_for(gated.entered.wait(), GATE_TIMEOUT_S)
                await asyncio.wait_for(mining_service.drain_jobs(), DRAIN_TIMEOUT_S)
            finally:
                await release_and_drain([gated], mining_service.drain_jobs)

        job = await _reload(session, job_id)
        assert job.status == MiningJobStatus.FAILED
        assert job.error is not None
        assert AUX_JOB_BOUND_ERROR_KEY in job.error
        assert str(HELD_BOUND_S) in job.error
        assert job.attempts == gated.calls == 1
        (call,) = await model_calls_for(session, job_id)
        assert call.kind is ModelCallKind.MINING
        assert call.mining_job_id == job_id
        assert call.outcome is ModelCallOutcome.TIMEOUT
        assert call.response is None
        assert "mining_job_failed" in logged_events(records)
        await assert_one_aux_bound_audit(session, job_id, kind=ModelCallKind.MINING, service_account=owner)
        assert await _mined_rows(session, owner) == []
        await assert_both_slots_are_free()

    @pytest.mark.asyncio
    async def test_time_queued_for_a_slot_does_not_count_against_the_bound(
        self, session: AsyncSession, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        """A guard: the bound starts at slot acquisition, so a mining job waiting behind a full cap is not failed."""
        monkeypatch.setattr(settings, "aux_job_bound_s", QUEUED_BOUND_S)
        gated = GatedClient(mining_response())
        monkeypatch.setattr(mining_service, "default_model_client", lambda: gated)
        semaphore = invention_service.model_call_semaphore()
        owner = actor()

        try:
            async with hold_both_slots():
                job_id = await mining_service.enqueue(session, owner, WORLD, mining_events())
                await _wait_until(lambda: semaphore.waiting == 1)
                # A negative assertion needs elapsed time: three times the bound, spent queued.
                await asyncio.sleep(QUEUED_BOUND_S * 3)

                assert (await _reload(session, job_id)).status != MiningJobStatus.FAILED
                assert gated.calls == 0
        finally:
            await release_and_drain([gated], mining_service.drain_jobs)

        done = await _reload(session, job_id)
        assert done.status == MiningJobStatus.ACCEPTED
        assert done.error is None
        assert gated.calls == 1
        assert await aux_transition_rows(session, job_id) == []


class _ParkedClient:
    """A model client that reports it started, then waits to be released.

    Mirrors ``test_invention_service.py``'s helper of the same name: used to hold
    a job task genuinely mid-flight -- parked between its ``running`` commit and
    its terminal write -- so a test can land a redrive on the same row while that
    task is still, provably, running.
    """

    def __init__(self, response: str) -> None:
        self._response = response
        self.started = asyncio.Event()
        self.release = asyncio.Event()

    async def complete(self, _prompt: str) -> str:
        self.started.set()
        await self.release.wait()
        return self._response


class TestRedriveRacingAGenuinelyInFlightWorker:
    @pytest.mark.asyncio
    async def test_a_redrive_landing_mid_flight_still_accepts_only_once(
        self, session: AsyncSession, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        """``_accept``'s claim-lost branch, previously untested (cycle 1 review).

        A redrive resets the row to ``queued`` while the original task is still genuinely
        working -- parked inside its model call, the same way
        ``test_invention_service.py::test_a_redrive_landing_mid_flight_still_grants_only_once``
        holds invention's equivalent race open. A second task then claims and runs the whole
        pipeline concurrently with the first; exactly one of them may reach ``_accept``, and the
        other must land ``mining_job_claim_lost``, not a second ``MinedMotif`` row.
        """
        client = _ParkedClient(json.dumps(NOVEL_DOC))
        monkeypatch.setattr(mining_service, "default_model_client", lambda: client)
        owner = actor()

        job_id = await mining_service.enqueue(session, owner, WORLD, mining_events())
        await client.started.wait()

        with capture_logs(logging.getLogger(mining_service.__name__), logging.INFO) as records:
            try:
                assert await mining_service.redrive_unfinished(session) == 1
            finally:
                client.release.set()
                await mining_service.drain_jobs()

        assert (await _reload(session, job_id)).status == MiningJobStatus.ACCEPTED
        assert len(await _mined_rows(session, owner)) == 1
        assert "mining_job_claim_lost" in logged_events(records)

    @pytest.mark.asyncio
    async def test_a_redrive_landing_mid_flight_during_a_rejection_logs_the_lost_claim(
        self, session: AsyncSession, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        """The same race, through ``_finish``'s claim-lost branch instead of ``_accept``'s.

        Answered with a reply that gets rejected rather than accepted, so both the winner
        and the loser take the non-accepting path -- the loser must still log
        ``mining_job_claim_lost``, the branch ``_finish`` had no coverage of before this.
        """
        client = _ParkedClient("not json at all")
        monkeypatch.setattr(mining_service, "default_model_client", lambda: client)
        owner = actor()

        job_id = await mining_service.enqueue(session, owner, WORLD, mining_events())
        await client.started.wait()

        with capture_logs(logging.getLogger(mining_service.__name__), logging.INFO) as records:
            try:
                assert await mining_service.redrive_unfinished(session) == 1
            finally:
                client.release.set()
                await mining_service.drain_jobs()

        assert (await _reload(session, job_id)).status == MiningJobStatus.DROPPED
        assert "mining_job_claim_lost" in logged_events(records)


STALE_AT_NOVEL_ID: dict[str, Any] = {**STALE_WHERE_DOC, "id": NOVEL_DOC["id"]}
"""A stored row under ``NOVEL_DOC``'s id that no longer compiles: skipped by the dedupe, still holding the index."""


async def _rows_for(session: AsyncSession, motif_id: str) -> list[MinedMotif]:
    session.expire_all()
    result = await session.execute(
        select(MinedMotif).where(col(MinedMotif.motif_id) == motif_id).order_by(col(MinedMotif.created_at))
    )
    return list(result.scalars().all())


class TestStaleActiveRow:
    """A stale ``active`` row no longer holds its id against a valid re-proposal (#726).

    The dedupe skips the stale row, so the miner may propose its id again, and
    the partial unique index still refuses the insert. ``_accept`` retires the
    one colliding row if it does not compile and retries the insert once; a
    stale row nothing collides with is left alone (R1).
    """

    async def test_a_re_proposed_id_is_accepted_over_its_stale_holder(
        self,
        session: AsyncSession,
        serve_motif: Callable[..., StubClient],
        mined_motif_row: MinedMotifRowFactory,
    ) -> None:
        stale_id = (await mined_motif_row(actor(), STALE_AT_NOVEL_ID)).id
        client = serve_motif(json.dumps(NOVEL_DOC))

        with capture_logs(logging.getLogger("isekai_oracle"), logging.INFO) as records:
            job_id = await mining_service.enqueue(session, actor(), WORLD, mining_events())
            await mining_service.drain_jobs()

        assert (await _reload(session, job_id)).status == MiningJobStatus.ACCEPTED
        rows = await _rows_for(session, str(NOVEL_DOC["id"]))
        (stale,) = (row for row in rows if row.id == stale_id)
        (active,) = (row for row in rows if row.id != stale_id)
        assert stale.status == MinedMotifStatus.DROPPED
        assert active.status == MinedMotifStatus.ACTIVE
        assert compile_motif(active.document).motif.id == NOVEL_DOC["id"]
        assert "mined_motif_retired" in logged_events(records)
        assert "mined_motif_duplicate" not in logged_events(records)
        # The retry is a database retry, not a model retry.
        assert client.calls == 1

    async def test_an_invention_job_that_retired_the_row_first_leaves_mining_nothing_to_retire(
        self,
        session: AsyncSession,
        monkeypatch: pytest.MonkeyPatch,
        serve_motif: Callable[..., StubClient],
        mined_motif_row: MinedMotifRowFactory,
    ) -> None:
        stale_id = (await mined_motif_row(actor(), STALE_AT_NOVEL_ID)).id
        invention = _serve_invention(monkeypatch, StubClient(valid_response()))
        invention_job = await _run_invention(session, actor=actor(), motif_id=NOVEL_DOC["id"])
        serve_motif(json.dumps(NOVEL_DOC))

        with capture_logs(logging.getLogger("isekai_oracle"), logging.INFO) as records:
            job_id = await mining_service.enqueue(session, actor(), WORLD, mining_events())
            await mining_service.drain_jobs()

        session.expire_all()
        invention_row = await session.get(InventionJob, invention_job)
        assert invention_row is not None
        assert invention_row.status == JobStatus.FAILED
        assert invention.calls == 0
        assert (await _reload(session, job_id)).status == MiningJobStatus.ACCEPTED
        statuses = {row.id: row.status for row in await _rows_for(session, str(NOVEL_DOC["id"]))}
        assert statuses[stale_id] == MinedMotifStatus.DROPPED
        assert list(statuses.values()).count(MinedMotifStatus.ACTIVE) == 1
        assert "mined_motif_retired" not in logged_events(records)

    async def test_a_stale_row_under_another_id_is_left_alone(
        self,
        session: AsyncSession,
        serve_motif: Callable[..., StubClient],
        mined_motif_row: MinedMotifRowFactory,
    ) -> None:
        unrelated_id = (await mined_motif_row(actor(), STALE_WHERE_DOC)).id
        serve_motif(json.dumps(NOVEL_DOC))

        job_id = await mining_service.enqueue(session, actor(), WORLD, mining_events())
        await mining_service.drain_jobs()

        assert (await _reload(session, job_id)).status == MiningJobStatus.ACCEPTED
        (row,) = await _rows_for(session, str(STALE_WHERE_DOC["id"]))
        assert row.id == unrelated_id
        assert row.status == MinedMotifStatus.ACTIVE

    async def test_the_insert_is_retried_once_only(
        self,
        session: AsyncSession,
        monkeypatch: pytest.MonkeyPatch,
        serve_motif: Callable[..., StubClient],
        mined_motif_row: MinedMotifRowFactory,
    ) -> None:
        """A retire that claims success but frees nothing collides again and ends a lost race, not a loop."""
        retires: list[list[str]] = []

        async def claims_to_retire(
            _session: AsyncSession, motif_ids: Collection[str], _job_context: dict[str, object]
        ) -> list[str]:
            retires.append(list(motif_ids))
            return list(motif_ids)

        monkeypatch.setattr(mining_service, "retire_uncompilable_mined_motifs", claims_to_retire)
        await mined_motif_row(actor(), STALE_AT_NOVEL_ID)
        client = serve_motif(json.dumps(NOVEL_DOC))

        job_id = await mining_service.enqueue(session, actor(), WORLD, mining_events())
        await mining_service.drain_jobs()

        job = await _reload(session, job_id)
        assert job.status == MiningJobStatus.DROPPED
        assert job.error == f"{NOVEL_DOC['id']} lost a race to another acceptance"
        assert retires == [[NOVEL_DOC["id"]]]
        assert client.calls == 1
