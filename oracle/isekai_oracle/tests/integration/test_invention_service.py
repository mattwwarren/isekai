"""The invention pipeline end to end against real Postgres (RFC 0001 A5).

Two halves. The fixture-flow and redrive tests monkeypatch nothing: the
captures are read by prompt hash the way a live capture would be (D-LLM), and
the validator and the Monte Carlo both run for real. The state-machine tests
replace ``check_balance`` and the model client, because what they pin is the
pipeline's own decisions -- both tiers checked, both verdicts required, what is
retried and what is not -- and not the simulation's numbers, which
``tests/unit/balance`` owns.

All of it lives here rather than in ``tests/unit`` because every terminal
transition is a row: ``tests/unit/conftest`` refuses a database session.
"""

from __future__ import annotations

import asyncio
import dataclasses
import json
import logging
from collections.abc import Callable, Sequence
from typing import Any
from uuid import UUID

import pytest
from sqlalchemy import func, select
from sqlalchemy.ext.asyncio import AsyncSession, async_sessionmaker, create_async_engine
from sqlmodel import col

from isekai_oracle.balance import check
from isekai_oracle.balance.check import ACCEPTED, DOMINANT, HARMFUL, BalanceVerdict
from isekai_oracle.contract.common import Outcome, SocialBreakState, Verb
from isekai_oracle.contract.effect import Effect
from isekai_oracle.contract.event import Event
from isekai_oracle.contract.skill import Skill
from isekai_oracle.core.config import settings
from isekai_oracle.db import session as db_session
from isekai_oracle.invention import service
from isekai_oracle.models.invention_job import InventionJob, JobStatus
from isekai_oracle.models.model_call import ModelCallClientKind, ModelCallKind
from isekai_oracle.models.motif_tracker_state import MotifTrackerState
from isekai_oracle.models.skill import GrantedSkill
from isekai_oracle.motifs.loader import shipped_motif
from isekai_oracle.motifs.tracker import MotifCrossing
from isekai_oracle.services import stream_service
from isekai_oracle.tests.helpers.effects import make_aura, make_shape, make_simple, make_skill_doc
from isekai_oracle.tests.helpers.events import make_ctx, make_event
from isekai_oracle.tests.helpers.invention import (
    TEACHER_TEXT,
    WORLD_FLAVOR,
    StubClient,
    _make_job,
    _reload,
    _run_one,
    _serve,
    _skill_count,
    _wait_until,
    make_crossing,
    model_calls_for,
    valid_response,
    verdict,
)
from isekai_oracle.tests.helpers.logs import (
    capture_logs,
    logged_events,
    logged_extra_fields,
    logged_list,
    logged_named,
    logged_number,
    logged_text,
)
from isekai_oracle.tests.integration.support.credit import _fire
from isekai_oracle.tests.integration.support.skills import GrantSkillFactory

GRANTABLE_MOTIF = "dodge_then_strike"
MALFORMED_MOTIF = "parry_then_strike"


@pytest.fixture(autouse=True)
def pinned_world_flavor(monkeypatch: pytest.MonkeyPatch) -> None:
    """The recorded captures are keyed by prompt hash; a local ``.env`` must not move it."""
    monkeypatch.setattr(settings, "world_flavor", WORLD_FLAVOR)


def response_for(effects: Sequence[Effect] | None = None, **overrides: object) -> str:
    return json.dumps(make_skill_doc(effects, **overrides))


@pytest.fixture
def accept_both_tiers(monkeypatch: pytest.MonkeyPatch) -> list[int]:
    """Record the tier of every ``check_balance`` call, accepting all of them."""
    tiers: list[int] = []

    def fake(_skill: Skill, crossing: MotifCrossing, **_kwargs: object) -> BalanceVerdict:
        tiers.append(crossing.difficulty_tier)
        return verdict(ACCEPTED, 0.01)

    monkeypatch.setattr(check, "check_balance", fake)
    return tiers


@pytest.fixture
def no_backoff(monkeypatch: pytest.MonkeyPatch) -> None:
    async def instant(_seconds: float) -> None:
        return None

    monkeypatch.setattr(service, "SLEEP", instant)


class _ParkedClient:
    """A model client that reports it started, then waits to be released.

    Used to hold a job task genuinely mid-flight -- parked between its
    ``running`` commit and its terminal write -- so a test can land a redrive
    on the same row while that task is still, provably, running.
    """

    def __init__(self, response: str) -> None:
        self._response = response
        self.started = asyncio.Event()
        self.release = asyncio.Event()

    async def complete(self, _prompt: str) -> str:
        self.started.set()
        await self.release.wait()
        return self._response


class TestFixtureFlowToGrant:
    # #1181: rejected under the post-#1171 simulator until the bands are recalibrated.
    @pytest.mark.asyncio
    async def test_a_recorded_response_is_refused_by_the_balance_check(self, session: AsyncSession) -> None:
        crossing = make_crossing(actor="player:grant", motif_id=GRANTABLE_MOTIF, difficulty_tier=1)

        job_id = await service.enqueue(session, crossing)
        with capture_logs(check.LOGGER) as records:
            await service.drain_jobs()
        job = await _reload(session, job_id)

        assert job.status == JobStatus.REJECTED
        assert job.balance_code == DOMINANT
        assert job.skill_id is None
        assert "balance_rejected" in logged_events(records)
        assert await _skill_count(session, "player:grant") == 0

        assert job.actor == "player:grant"
        assert job.motif_id == GRANTABLE_MOTIF
        assert job.prompt_hash is not None
        assert job.crossing_json["event_ids"] == list(crossing.event_ids)

    # #1181: rejected under the post-#1171 simulator until the bands are recalibrated.
    @pytest.mark.asyncio
    async def test_a_refused_job_stores_no_skill_document_and_keeps_the_raw_reply(self, session: AsyncSession) -> None:
        crossing = make_crossing(actor="player:doc", motif_id=GRANTABLE_MOTIF, difficulty_tier=1)

        job_id = await service.enqueue(session, crossing)
        with capture_logs(check.LOGGER) as records:
            await service.drain_jobs()
        job = await _reload(session, job_id)

        assert job.status == JobStatus.REJECTED
        assert job.balance_code == DOMINANT
        assert job.skill_id is None
        assert "balance_rejected" in logged_events(records)
        assert await _skill_count(session, "player:doc") == 0
        assert job.response_json is not None
        assert "Reactive Momentum" in str(job.response_json["raw"])


class TestMalformedFixtureIsRejected:
    @pytest.mark.asyncio
    async def test_an_out_of_clamp_effect_is_rejected_and_logged(self, session: AsyncSession) -> None:
        crossing = make_crossing(actor="player:reject", motif_id=MALFORMED_MOTIF, difficulty_tier=1)

        with capture_logs(service.LOGGER, level=logging.INFO) as records:
            job_id = await service.enqueue(session, crossing)
            await service.drain_jobs()

        job = await _reload(session, job_id)

        assert job.status == JobStatus.REJECTED
        assert job.skill_id is None
        assert "clamp" in (job.error or "")
        assert job.response_json is not None
        assert "invention_job_rejected" in logged_events(records)
        assert await _skill_count(session, "player:reject") == 0

    @pytest.mark.asyncio
    async def test_the_raw_response_is_kept_on_the_job_row(self, session: AsyncSession) -> None:
        crossing = make_crossing(actor="player:raw", motif_id=MALFORMED_MOTIF, difficulty_tier=1)

        job_id = await service.enqueue(session, crossing)
        await service.drain_jobs()
        job = await _reload(session, job_id)

        assert job.response_json is not None
        assert "```" in str(job.response_json["raw"])


class TestTwoTierBalanceCheck:
    @pytest.mark.asyncio
    async def test_it_checks_the_crossing_tier_and_one_above(
        self, session: AsyncSession, accept_both_tiers: list[int], monkeypatch: pytest.MonkeyPatch
    ) -> None:
        _serve(monkeypatch, StubClient(valid_response()))

        await _run_one(session, difficulty_tier=1)

        assert accept_both_tiers == [1, 2]

    @pytest.mark.asyncio
    async def test_a_tier_zero_crossing_is_still_checked_at_tier_one(
        self, session: AsyncSession, accept_both_tiers: list[int], monkeypatch: pytest.MonkeyPatch
    ) -> None:
        _serve(monkeypatch, StubClient(valid_response()))

        await _run_one(session, difficulty_tier=0)

        assert accept_both_tiers == [1, 1]

    @pytest.mark.asyncio
    @pytest.mark.parametrize(
        ("first", "second", "expected_status"),
        [
            (verdict(ACCEPTED, 0.01), verdict(ACCEPTED, 0.02), JobStatus.GRANTED),
            (verdict(ACCEPTED, 0.01), verdict(DOMINANT, 0.40), JobStatus.REJECTED),
            (verdict(HARMFUL, -0.30), verdict(ACCEPTED, 0.01), JobStatus.REJECTED),
        ],
    )
    async def test_a_grant_requires_both_tiers(
        self,
        session: AsyncSession,
        monkeypatch: pytest.MonkeyPatch,
        first: BalanceVerdict,
        second: BalanceVerdict,
        expected_status: JobStatus,
    ) -> None:
        verdicts = iter((first, second))
        monkeypatch.setattr(check, "check_balance", lambda *_a, **_k: next(verdicts))
        _serve(monkeypatch, StubClient(valid_response()))

        job_id = await _run_one(session, difficulty_tier=1)

        assert (await _reload(session, job_id)).status == expected_status

    @pytest.mark.asyncio
    async def test_the_harsher_verdict_is_the_one_recorded(
        self, session: AsyncSession, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        verdicts = iter((verdict(ACCEPTED, 0.02), verdict(ACCEPTED, 0.14)))
        monkeypatch.setattr(check, "check_balance", lambda *_a, **_k: next(verdicts))
        _serve(monkeypatch, StubClient(valid_response()))

        job = await _reload(session, await _run_one(session, difficulty_tier=1))

        assert job.balance_code == ACCEPTED
        assert job.balance_delta == pytest.approx(0.14)


class TestTransportRetry:
    @pytest.mark.asyncio
    @pytest.mark.usefixtures("no_backoff")
    async def test_two_failures_then_a_success_still_grants(
        self, session: AsyncSession, accept_both_tiers: list[int], monkeypatch: pytest.MonkeyPatch
    ) -> None:
        client = _serve(monkeypatch, StubClient(TimeoutError("first"), TimeoutError("second"), valid_response()))

        job = await _reload(session, await _run_one(session))

        assert client.calls == 3
        assert job.attempts == 3
        assert job.status == JobStatus.GRANTED
        assert accept_both_tiers == [1, 2]

    @pytest.mark.asyncio
    @pytest.mark.usefixtures("no_backoff")
    async def test_three_failures_exhaust_the_attempts_and_fail_the_job(
        self, session: AsyncSession, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        client = _serve(monkeypatch, StubClient(TimeoutError("the model never answered")))

        job = await _reload(session, await _run_one(session))

        assert client.calls == service.MAX_ATTEMPTS == 3
        assert job.attempts == 3
        assert job.status == JobStatus.FAILED
        assert "the model never answered" in (job.error or "")
        assert job.skill_id is None


class TestValidationRejection:
    @pytest.mark.asyncio
    async def test_a_clamp_violation_is_rejected_without_a_second_model_call(
        self, session: AsyncSession, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        out_of_clamp = make_simple(target="verb.dodge.cooldown_turns", op="mul", value=50.0)
        client = _serve(monkeypatch, StubClient(response_for([out_of_clamp])))

        job = await _reload(session, await _run_one(session))

        assert client.calls == 1
        assert job.attempts == 1
        assert job.status == JobStatus.REJECTED
        assert "clamp" in (job.error or "")
        assert job.response_json is not None

    @pytest.mark.asyncio
    async def test_a_forbidden_op_is_rejected(self, session: AsyncSession, monkeypatch: pytest.MonkeyPatch) -> None:
        forbidden = make_simple(target="verb.strike.power", op="set", value=40.0)
        _serve(monkeypatch, StubClient(response_for([forbidden])))

        job = await _reload(session, await _run_one(session))

        assert job.status == JobStatus.REJECTED
        assert "forbidden_op" in (job.error or "")

    @pytest.mark.asyncio
    @pytest.mark.parametrize("damage_type", ["dark", "light"])
    async def test_a_disabled_damage_type_is_rejected(
        self, session: AsyncSession, monkeypatch: pytest.MonkeyPatch, damage_type: str
    ) -> None:
        """RFC 0012 A3 (R11): contract-valid, never granted while in ``common.DISABLED_DAMAGE_TYPES``."""
        _serve(monkeypatch, StubClient(response_for([make_simple(value=1.02, damage_type=damage_type)])))

        job = await _reload(session, await _run_one(session))

        assert job.status == JobStatus.REJECTED
        assert "damage_type_disabled" in (job.error or "")

    @pytest.mark.asyncio
    async def test_a_granted_typed_skill_keeps_its_type_in_the_stored_document(
        self, session: AsyncSession, accept_both_tiers: list[int], monkeypatch: pytest.MonkeyPatch
    ) -> None:
        """A heat-typed reply is granted and stored with its type (RFC 0012 A3).

        ``StubClient`` bypasses the prompt and the client's schema check, so
        this pins the validator, the grant and ``skill_json`` only; the flag-on
        prompt is pinned by the snapshot tests.
        """
        _serve(monkeypatch, StubClient(response_for([make_simple(value=1.02, damage_type="heat")])))

        job = await _reload(session, await _run_one(session))
        granted = await session.get(GrantedSkill, job.skill_id or "")

        assert job.status == JobStatus.GRANTED
        assert accept_both_tiers
        assert granted is not None
        assert granted.skill_json["effects"][0]["damage_type"] == "heat"

    @pytest.mark.asyncio
    async def test_an_unreachable_budget_is_a_rejection_not_a_retry(
        self, session: AsyncSession, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        # Three auras at their smallest legal radius. Scaling toward neutral
        # cannot rescue them, because an aura's neutral form still costs.
        smallest = make_aura(radius=64.0, disposition_delta=0.0)
        client = _serve(monkeypatch, StubClient(response_for([smallest, smallest, smallest])))

        job = await _reload(session, await _run_one(session))

        assert client.calls == 1
        assert job.status == JobStatus.REJECTED
        assert "budget_unreachable" in (job.error or "")

    @pytest.mark.asyncio
    async def test_unparseable_prose_is_rejected(self, session: AsyncSession, monkeypatch: pytest.MonkeyPatch) -> None:
        """One retry, then the same rejection: prose is the one refusal C2 asks again about.

        A validation or balance refusal is a decision about a document the
        model did produce, so asking twice gets the same answer. Prose with no
        JSON in it is not a decision at all -- it is the model failing to
        answer the question -- which is why this is the only judged outcome
        that gets a second round (C2), and why it still ends ``rejected``.
        """
        client = _serve(monkeypatch, StubClient("I would rather not invent a skill today."))

        job = await _reload(session, await _run_one(session))

        assert client.calls == 2
        assert job.attempts == 2
        assert job.status == JobStatus.REJECTED
        assert "unparseable" in (job.error or "")


class TestTerminalTransitionLogging:
    @pytest.mark.asyncio
    async def test_a_validator_rejection_logs_its_reason(
        self, session: AsyncSession, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        forbidden = make_simple(target="verb.strike.power", op="set", value=40.0)
        _serve(monkeypatch, StubClient(response_for([forbidden])))

        with capture_logs(service.LOGGER, level=logging.INFO) as records:
            await _run_one(session)

        assert "invention_job_rejected" in logged_events(records)
        rejected = next(r for r in records if r.getMessage() == "invention_job_rejected")
        assert "forbidden_op" in logged_text(rejected, "reason")
        assert logged_text(rejected, "motif_id") == GRANTABLE_MOTIF
        assert logged_text(rejected, "actor") == "player:1"
        assert logged_number(rejected, "attempts") == 1

    @pytest.mark.asyncio
    async def test_a_balance_rejection_logs_the_code_and_delta(
        self, session: AsyncSession, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        monkeypatch.setattr(check, "check_balance", lambda *_a, **_k: verdict(DOMINANT, 0.42))
        _serve(monkeypatch, StubClient(valid_response()))

        with capture_logs(service.LOGGER, level=logging.INFO) as records:
            await _run_one(session)

        rejected = next(r for r in records if r.getMessage() == "invention_job_rejected")
        assert DOMINANT in logged_text(rejected, "reason")
        assert "0.42" in logged_text(rejected, "reason")

    @pytest.mark.asyncio
    @pytest.mark.usefixtures("no_backoff")
    async def test_an_exhausted_retry_logs_the_last_exception(
        self, session: AsyncSession, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        _serve(monkeypatch, StubClient(TimeoutError("connection reset")))

        with capture_logs(service.LOGGER, level=logging.INFO) as records:
            await _run_one(session)

        failed = next(r for r in records if r.getMessage() == "invention_job_failed")
        assert "connection reset" in logged_text(failed, "error")
        assert logged_number(failed, "attempts") == 3

    @pytest.mark.asyncio
    async def test_a_grant_logs_the_skill_it_granted(
        self, session: AsyncSession, accept_both_tiers: list[int], monkeypatch: pytest.MonkeyPatch
    ) -> None:
        assert accept_both_tiers is not None
        _serve(monkeypatch, StubClient(valid_response(name="Answering Step")))

        with capture_logs(service.LOGGER, level=logging.INFO) as records:
            await _run_one(session)

        granted = next(r for r in records if r.getMessage() == "skill_granted")
        assert logged_text(granted, "skill_name") == "Answering Step"
        assert logged_text(granted, "actor") == "player:1"
        assert logged_number(granted, "power_total") > 0


class TestEnqueue:
    @pytest.mark.asyncio
    async def test_it_writes_a_job_row_carrying_the_crossing(
        self, session: AsyncSession, accept_both_tiers: list[int], monkeypatch: pytest.MonkeyPatch
    ) -> None:
        assert accept_both_tiers is not None
        _serve(monkeypatch, StubClient(valid_response()))

        job = await _reload(session, await _run_one(session))

        assert job.actor == "player:1"
        assert job.motif_id == GRANTABLE_MOTIF
        assert job.crossing_json["event_ids"] == ["event:1", "event:2"]
        assert job.prompt_hash is not None

    @pytest.mark.asyncio
    async def test_a_grant_writes_the_skill_row_the_job_points_at(
        self, session: AsyncSession, accept_both_tiers: list[int], monkeypatch: pytest.MonkeyPatch
    ) -> None:
        assert accept_both_tiers is not None
        _serve(monkeypatch, StubClient(valid_response()))

        job = await _reload(session, await _run_one(session))

        assert job.skill_id is not None
        granted = await session.get(GrantedSkill, job.skill_id)
        assert granted is not None
        assert granted.actor == "player:1"
        assert granted.proficiency == 0.0
        assert granted.dormant is False


class TestRedriveAfterRestart:
    # #1181: rejected under the post-#1171 simulator until the bands are recalibrated.
    @pytest.mark.asyncio
    async def test_a_job_left_running_by_a_dead_process_reaches_a_terminal_status(self, session: AsyncSession) -> None:
        crossing = make_crossing(actor="player:redrive", motif_id=GRANTABLE_MOTIF, difficulty_tier=1)
        orphan = InventionJob(
            actor=crossing.actor,
            motif_id=crossing.motif_id,
            crossing_json=service.crossing_to_json(crossing),
            status=JobStatus.RUNNING,
        )
        session.add(orphan)
        await session.commit()

        with capture_logs(check.LOGGER) as records:
            redriven = await service.redrive_unfinished(session)
            await service.drain_jobs()

        assert redriven == 1
        job = await _reload(session, orphan.id)
        assert job.status == JobStatus.REJECTED
        assert job.balance_code == DOMINANT
        assert "balance_rejected" in logged_events(records)
        assert await _skill_count(session, "player:redrive") == 0

    @pytest.mark.asyncio
    async def test_a_terminal_job_is_left_alone(self, session: AsyncSession) -> None:
        crossing = make_crossing(actor="player:done", motif_id=GRANTABLE_MOTIF, difficulty_tier=1)
        finished = InventionJob(
            actor=crossing.actor,
            motif_id=crossing.motif_id,
            crossing_json=service.crossing_to_json(crossing),
            status=JobStatus.REJECTED,
        )
        session.add(finished)
        await session.commit()

        assert await service.redrive_unfinished(session) == 0
        await service.drain_jobs()
        assert await _skill_count(session, "player:done") == 0

    @pytest.mark.asyncio
    async def test_a_queued_job_is_redriven_too(self, session: AsyncSession) -> None:
        crossing = make_crossing(actor="player:queued", motif_id=MALFORMED_MOTIF, difficulty_tier=1)
        waiting = InventionJob(
            actor=crossing.actor,
            motif_id=crossing.motif_id,
            crossing_json=service.crossing_to_json(crossing),
            status=JobStatus.QUEUED,
        )
        session.add(waiting)
        await session.commit()

        assert await service.redrive_unfinished(session) == 1
        await service.drain_jobs()

        assert (await _reload(session, waiting.id)).status == JobStatus.REJECTED


class TestConcurrentRedriveDoesNotDoubleGrant:
    # #1181: rejected under the post-#1171 simulator until the bands are recalibrated.
    @pytest.mark.asyncio
    async def test_two_concurrent_redrives_of_one_running_job_reach_one_terminal_outcome(
        self, session: AsyncSession
    ) -> None:
        """Two redrives racing the same orphaned ``running`` row must not both run the pipeline.

        Regression test for the double-grant hole: before the fix, ``_work``
        accepted a row it found already ``running`` as if it might still be
        unclaimed, so the loser of the ``FOR UPDATE`` race ran the whole
        pipeline anyway and granted a second, un-traceable ``GrantedSkill``.
        Re-expressed for #1181: the simulator refuses the job, so the invariant
        is one terminal outcome and one pipeline run, not one grant.
        """
        crossing = make_crossing(actor="player:race", motif_id=GRANTABLE_MOTIF, difficulty_tier=1)
        orphan = InventionJob(
            actor=crossing.actor,
            motif_id=crossing.motif_id,
            crossing_json=service.crossing_to_json(crossing),
            status=JobStatus.RUNNING,
        )
        session.add(orphan)
        await session.commit()

        async def redrive_in_its_own_session() -> int:
            async with db_session.async_session_maker() as other_session:
                return await service.redrive_unfinished(other_session)

        with (
            capture_logs(check.LOGGER) as balance_records,
            capture_logs(service.LOGGER, level=logging.INFO) as records,
        ):
            redriven = await asyncio.gather(
                redrive_in_its_own_session(),
                redrive_in_its_own_session(),
            )
            await service.drain_jobs()

        assert sum(redriven) >= 1
        job = await _reload(session, orphan.id)
        assert job.status == JobStatus.REJECTED
        assert job.balance_code == DOMINANT
        assert "balance_rejected" in logged_events(balance_records)
        assert await _skill_count(session, "player:race") == 0
        assert len(logged_named(records, "invention_job_rejected")) == 1
        assert len(await model_calls_for(session, orphan.id)) == 1


class TestRedriveRacingAGenuinelyInFlightWorker:
    @pytest.mark.asyncio
    async def test_a_redrive_landing_mid_flight_still_grants_only_once(
        self, session: AsyncSession, accept_both_tiers: list[int], monkeypatch: pytest.MonkeyPatch
    ) -> None:
        """A redrive landing on a row that is genuinely still running must not double-grant.

        Cycle 1 only closed the race between two redrives hitting an
        *orphaned* ``running`` row (no live task left). It left this one
        open: ``_work`` releases its claim's DB lock the moment it commits
        ``running``, well before the pipeline finishes, so a redrive that
        resets the row to ``queued`` while the original task is still
        genuinely working (a rolling restart is the realistic trigger) lets a
        second task claim and run the whole pipeline concurrently with the
        first -- and both can independently reach ``_grant``. Red without the
        compare-and-swap in ``_terminate``/``_grant``, green with it.
        """
        crossing = make_crossing(actor="player:live-race", motif_id=GRANTABLE_MOTIF, difficulty_tier=1)
        client = _ParkedClient(valid_response())
        _serve(monkeypatch, client)

        job_id = await service.enqueue(session, crossing)
        await client.started.wait()

        try:
            assert await service.redrive_unfinished(session) == 1
        finally:
            client.release.set()
            await service.drain_jobs()

        job = await _reload(session, job_id)
        assert job.status == JobStatus.GRANTED
        assert await _skill_count(session, "player:live-race") == 1


class _ConcurrencyProbe:
    """Counts how many model calls are in flight at once, and parks each one.

    Parking is what makes the count meaningful: a client that returns
    immediately would never have two calls overlap even with no cap at all, so
    the probe holds every admitted caller until the test releases them.
    """

    def __init__(self, response: str) -> None:
        self._response = response
        self.in_flight = 0
        self.peak = 0
        self.release = asyncio.Event()

    async def complete(self, _prompt: str) -> str:
        self.in_flight += 1
        self.peak = max(self.peak, self.in_flight)
        await self.release.wait()
        self.in_flight -= 1
        return self._response


class TestReconnectFanOutIsCapped:
    """A reconnect replay can cross five motifs at once; the model sees two at a time."""

    @pytest.mark.asyncio
    async def test_five_crossings_produce_five_rows_but_at_most_two_model_calls(
        self, session: AsyncSession, accept_both_tiers: list[int], monkeypatch: pytest.MonkeyPatch
    ) -> None:
        assert accept_both_tiers is not None
        crossings = 5
        probe = _serve(monkeypatch, _ConcurrencyProbe(valid_response()))

        for index in range(crossings):
            await service.enqueue(
                session, make_crossing(actor=f"player:fanout-{index}", motif_id=GRANTABLE_MOTIF, difficulty_tier=1)
            )

        try:
            await _wait_until(lambda: probe.in_flight >= service.MAX_INVENTION_JOBS_IN_FLIGHT)
            result = await session.execute(select(func.count()).select_from(InventionJob))
            assert int(result.scalar_one()) == crossings
        finally:
            probe.release.set()
            await service.drain_jobs()

        assert probe.peak == service.MAX_INVENTION_JOBS_IN_FLIGHT


class TestPromptHashCommitReleasesItsConnection:
    @pytest.mark.asyncio
    async def test_the_prompt_hash_write_frees_its_connection_before_the_model_is_called(
        self, session: AsyncSession, database_url: str, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        """Regression for the pool-exhaustion fix in ``_work`` (cycle 2 of #13).

        ``_work`` commits the prompt-hash write -- and so returns its
        connection to the pool -- before starting the retry loop, rather than
        holding the connection open for however long a live model retry
        takes; see ``_work``'s own docstring for the "checked-out DB
        connection" rationale this proves. A pool sized to exactly one
        connection makes the hazard observable directly: if the fix ever
        moved back, the job's own connection would still be checked out when
        the model client is called, and a second, independent connection
        request against the same pool would starve instead of succeeding
        immediately.
        """
        probe_engine = create_async_engine(database_url, pool_size=1, max_overflow=0)
        monkeypatch.setattr(
            db_session,
            "async_session_maker",
            async_sessionmaker(probe_engine, expire_on_commit=False, class_=AsyncSession),
        )

        class _PoolProbeClient:
            def __init__(self, response: str) -> None:
                self._response = response
                self.probed = False

            async def complete(self, _prompt: str) -> str:
                async with asyncio.timeout(1.0), probe_engine.connect() as probe_connection:
                    await probe_connection.execute(select(1))
                self.probed = True
                return self._response

        client = _serve(monkeypatch, _PoolProbeClient(valid_response()))

        try:
            await _run_one(session)
        finally:
            await probe_engine.dispose()

        assert client.probed


@pytest.fixture
def recorded_broadcasts(monkeypatch: pytest.MonkeyPatch) -> list[tuple[str, str, dict[str, Any]]]:
    """Every ``(actor, event, payload)`` the grant path fanned out to the tree viewer."""
    calls: list[tuple[str, str, dict[str, Any]]] = []
    monkeypatch.setattr(
        stream_service, "broadcast", lambda actor, event, payload: calls.append((actor, event, payload))
    )
    return calls


@pytest.fixture
def accept_everything(monkeypatch: pytest.MonkeyPatch) -> None:
    monkeypatch.setattr(check, "check_balance", lambda *_a, **_k: verdict(ACCEPTED, 0.01))


@pytest.fixture
def serve_a_valid_response(monkeypatch: pytest.MonkeyPatch) -> None:
    monkeypatch.setattr(service, "default_model_client", lambda: StubClient(valid_response()))


@pytest.mark.usefixtures("accept_everything", "serve_a_valid_response")
class TestGrantsReachTheViewer:
    """Which grants the tree viewer is told about, and under which name (C5).

    ``skill_service`` never grants -- ``invention.service._grant`` is the only
    place a ``GrantedSkill`` row is written, for both generations -- so the
    'evolution' fan-out lives here, gated on the job's ``parent_skill_id``.
    """

    @pytest.mark.asyncio
    async def test_an_evolution_grant_is_broadcast_as_an_evolution(
        self,
        session: AsyncSession,
        grant_skill: GrantSkillFactory,
        recorded_broadcasts: list[tuple[str, str, dict[str, Any]]],
    ) -> None:
        parent = await grant_skill("player:evolve-stream")

        await service.enqueue_evolution(session, parent, _fire("player:evolve-stream"))
        await service.drain_jobs()

        assert [(actor, event) for actor, event, _payload in recorded_broadcasts] == [
            ("player:evolve-stream", "evolution")
        ]
        payload = recorded_broadcasts[0][2]
        assert payload["actor"] == "player:evolve-stream"
        assert payload["skill"]["lineage"] == [parent.id]
        # RFC 0017 A4 (R1): the passive child replaced its parent, and says so to the viewer.
        assert payload["retires"] == [parent.id]

    @pytest.mark.asyncio
    async def test_a_legacy_evolve_pick_says_it_retired_nothing(
        self,
        session: AsyncSession,
        grant_skill: GrantSkillFactory,
        recorded_broadcasts: list[tuple[str, str, dict[str, Any]]],
    ) -> None:
        """R4: a bare ``evolve_id`` pick keeps its parent, so the payload's ``retires`` is empty."""
        parent = await grant_skill("player:evolve-pick-stream", proficiency=30.0)

        await service.enqueue_picked_evolution(session, parent, offer_id="pick-stream")
        await service.drain_jobs()

        ((_actor, event, payload),) = recorded_broadcasts
        assert event == "evolution"
        assert payload["skill"]["lineage"] == [parent.id]
        assert payload["retires"] == []

    @pytest.mark.asyncio
    async def test_a_first_generation_grant_is_not_broadcast_as_an_evolution(
        self, session: AsyncSession, recorded_broadcasts: list[tuple[str, str, dict[str, Any]]]
    ) -> None:
        """The link's own dispatch carries a first grant to the viewer; this path must not double it."""
        await _run_one(session, actor="player:first-stream")

        assert recorded_broadcasts == []

    @pytest.mark.asyncio
    async def test_a_rejected_evolution_is_not_broadcast(
        self,
        session: AsyncSession,
        grant_skill: GrantSkillFactory,
        recorded_broadcasts: list[tuple[str, str, dict[str, Any]]],
        monkeypatch: pytest.MonkeyPatch,
    ) -> None:
        """Only a grant that actually won its claim is a grant the viewer should draw."""
        monkeypatch.setattr(check, "check_balance", lambda *_a, **_k: verdict(HARMFUL, 5.0))
        parent = await grant_skill("player:rejected-stream")

        await service.enqueue_evolution(session, parent, _fire("player:rejected-stream"))
        await service.drain_jobs()

        assert recorded_broadcasts == []


TEACHER_MOTIF = "observe_then_persuade"
BREAKER_MOTIF = "crowd_intimidate"
TEACHER_PERSONA_ID = "persona:1:0"
DOCUMENT_MOTIF = "dodge_burst"
"""A shipped motif neither side of ``_break_event`` has crossed: only a floor document could name it."""


async def _tracker_pair(session: AsyncSession, actor: str, motif_id: str, score: float) -> None:
    """A crossed ``motif_tracker_state`` row, the only source ``enqueue_taught`` may draw a motif from."""
    session.add(MotifTrackerState(actor=actor, motif_id=motif_id, score=score, last_hit_t=1, crossed=True))
    await session.commit()


def _break_event(actor: str, teacher_persona_id: str = TEACHER_PERSONA_ID) -> Event:
    return make_event(
        actor=actor,
        verb=Verb.PERSUADE,
        outcome=Outcome.SUCCESS,
        target=f"npc:{teacher_persona_id}",
        ctx=make_ctx(social_break=SocialBreakState.YIELD, telegraph_tier=1),
    )


async def _enqueue_break(session: AsyncSession, actor: str, *, motif_id: str | None = None) -> UUID | None:
    """``enqueue_taught`` for a persona's ``yield``, fed from ``_break_event`` as ``teaching_service`` feeds it."""
    event = _break_event(actor)
    return await service.enqueue_taught(
        session,
        service.Teaching(
            actor=event.actor,
            event_ids=(event.id,),
            telegraph_tier=event.ctx.telegraph_tier,
            break_state="yield",
            teacher_persona_id=TEACHER_PERSONA_ID,
            teacher_text=TEACHER_TEXT,
            motif_id=motif_id,
        ),
    )


class TestEnqueueTaught:
    """D-MOTIF: a taught skill's motif is a real crossed one, never a synthesised sentinel.

    The teacher's own highest-scoring crossed motif first, the breaking player's
    second, and nothing at all when neither has crossed anything -- an invented
    motif id would be a third source D-MOTIF does not permit.
    """

    @pytest.mark.asyncio
    async def test_it_uses_the_teachers_own_highest_crossed_motif(
        self, session: AsyncSession, actor_factory: Callable[[], str]
    ) -> None:
        actor = actor_factory()
        await _tracker_pair(session, f"npc:{TEACHER_PERSONA_ID}", TEACHER_MOTIF, 8.0)
        await _tracker_pair(session, actor, BREAKER_MOTIF, 99.0)

        job_id = await _enqueue_break(session, actor)

        assert job_id is not None
        job = await _reload(session, job_id)
        assert job.motif_id == TEACHER_MOTIF
        assert job.crossing_json["motif_id"] == TEACHER_MOTIF
        assert job.teacher_persona_id == TEACHER_PERSONA_ID
        assert job.teacher_text == TEACHER_TEXT

    @pytest.mark.asyncio
    async def test_it_falls_back_to_the_breaking_players_motif(
        self, session: AsyncSession, actor_factory: Callable[[], str]
    ) -> None:
        """A persona that has crossed nothing still teaches -- from what the player just did."""
        actor = actor_factory()
        await _tracker_pair(session, actor, BREAKER_MOTIF, 5.0)

        job_id = await _enqueue_break(session, actor)

        assert job_id is not None
        assert (await _reload(session, job_id)).motif_id == BREAKER_MOTIF

    @pytest.mark.asyncio
    async def test_the_enqueued_motif_always_resolves_as_a_shipped_motif(
        self, session: AsyncSession, actor_factory: Callable[[], str]
    ) -> None:
        """The whole point of the D-MOTIF fix: the prompt builder can look this id up."""
        actor = actor_factory()
        await _tracker_pair(session, f"npc:{TEACHER_PERSONA_ID}", TEACHER_MOTIF, 8.0)

        job_id = await _enqueue_break(session, actor)

        assert job_id is not None
        assert shipped_motif((await _reload(session, job_id)).motif_id).id == TEACHER_MOTIF

    @pytest.mark.asyncio
    async def test_no_crossed_motif_on_either_side_enqueues_nothing(
        self, session: AsyncSession, actor_factory: Callable[[], str]
    ) -> None:
        actor = actor_factory()

        with capture_logs(service.LOGGER, level=logging.INFO) as records:
            job_id = await _enqueue_break(session, actor)

        assert job_id is None
        assert await _job_rows_for(session, actor) == 0
        skipped = next(r for r in records if r.getMessage() == "teaching_skipped_no_motif")
        assert logged_text(skipped, "actor") == actor
        assert logged_text(skipped, "teacher") == TEACHER_PERSONA_ID
        assert logged_text(skipped, "break_state") == "yield"

    @pytest.mark.asyncio
    async def test_an_uncrossed_motif_is_not_a_motif_source(
        self, session: AsyncSession, actor_factory: Callable[[], str]
    ) -> None:
        """The discriminator for the skip above: rows exist, none of them crossed."""
        actor = actor_factory()
        session.add(MotifTrackerState(actor=actor, motif_id=BREAKER_MOTIF, score=99.0, last_hit_t=1, crossed=False))
        await session.commit()

        job_id = await _enqueue_break(session, actor)

        assert job_id is None

    @pytest.mark.asyncio
    async def test_a_taught_job_grants_a_skill_naming_the_teacher(
        self,
        session: AsyncSession,
        actor_factory: Callable[[], str],
        accept_both_tiers: list[int],
        monkeypatch: pytest.MonkeyPatch,
    ) -> None:
        assert accept_both_tiers is not None
        _serve(monkeypatch, StubClient(valid_response(name="Hands In Sight")))
        actor = actor_factory()
        await _tracker_pair(session, f"npc:{TEACHER_PERSONA_ID}", TEACHER_MOTIF, 8.0)

        job_id = await _enqueue_break(session, actor)
        await service.drain_jobs()

        assert job_id is not None
        job = await _reload(session, job_id)
        assert job.status == JobStatus.GRANTED
        assert job.skill_id is not None
        granted = await session.get(GrantedSkill, job.skill_id)
        assert granted is not None
        assert Skill.model_validate(granted.skill_json).provenance.taught_by == TEACHER_PERSONA_ID

    @pytest.mark.asyncio
    async def test_an_ordinary_job_names_no_teacher(
        self, session: AsyncSession, accept_both_tiers: list[int], monkeypatch: pytest.MonkeyPatch
    ) -> None:
        """The regression guard: a motif-driven grant is unchanged by the teaching path."""
        assert accept_both_tiers is not None
        _serve(monkeypatch, StubClient(valid_response()))

        job = await _reload(session, await _run_one(session))

        assert job.teacher_persona_id is None
        assert job.skill_id is not None
        granted = await session.get(GrantedSkill, job.skill_id)
        assert granted is not None
        assert Skill.model_validate(granted.skill_json).provenance.taught_by is None

    @pytest.mark.asyncio
    async def test_a_taught_call_is_recorded_as_a_teaching(
        self,
        session: AsyncSession,
        actor_factory: Callable[[], str],
        accept_both_tiers: list[int],
        monkeypatch: pytest.MonkeyPatch,
    ) -> None:
        """Teaching shares ``invention_job`` with the other two kinds, so only ``kind`` tells them apart."""
        assert accept_both_tiers is not None
        _serve(monkeypatch, StubClient(valid_response()))
        actor = actor_factory()
        await _tracker_pair(session, f"npc:{TEACHER_PERSONA_ID}", TEACHER_MOTIF, 8.0)

        job_id = await _enqueue_break(session, actor)
        await service.drain_jobs()

        assert job_id is not None
        rows = await model_calls_for(session, job_id)
        assert len(rows) == 1
        assert rows[0].kind is ModelCallKind.TEACHING
        assert rows[0].job_id == job_id
        assert rows[0].backfill_job_id is None

    @pytest.mark.asyncio
    async def test_a_document_supplied_motif_id_bypasses_the_crossed_motif_lookup(
        self, session: AsyncSession, actor_factory: Callable[[], str]
    ) -> None:
        """D-BRAVEST: the bravest's floor document names the motif, so nobody needs a crossing on record.

        The contrast is ``test_no_crossed_motif_on_either_side_enqueues_nothing``:
        the same empty tracker, and only the supplied id makes the difference.
        """
        actor = actor_factory()

        job_id = await _enqueue_break(session, actor, motif_id=DOCUMENT_MOTIF)

        assert job_id is not None
        job = await _reload(session, job_id)
        assert job.motif_id == DOCUMENT_MOTIF
        assert job.crossing_json["motif_id"] == DOCUMENT_MOTIF
        assert job.crossing_json["score"] == pytest.approx(1.0)

    @pytest.mark.asyncio
    async def test_a_document_supplied_motif_grants_naming_no_tracker_score(
        self,
        session: AsyncSession,
        actor_factory: Callable[[], str],
        accept_both_tiers: list[int],
        monkeypatch: pytest.MonkeyPatch,
    ) -> None:
        """The document's motif outranks a crossing the breaking player does have on record."""
        assert accept_both_tiers is not None
        _serve(monkeypatch, StubClient(valid_response()))
        actor = actor_factory()
        await _tracker_pair(session, actor, BREAKER_MOTIF, 99.0)

        job_id = await _enqueue_break(session, actor, motif_id=DOCUMENT_MOTIF)
        await service.drain_jobs()

        assert job_id is not None
        job = await _reload(session, job_id)
        assert job.status == JobStatus.GRANTED, job.error
        assert job.crossing_json["motif_id"] == DOCUMENT_MOTIF
        granted = await session.get(GrantedSkill, job.skill_id or "")
        assert granted is not None
        provenance = Skill.model_validate(granted.skill_json).provenance
        assert provenance.motif_id == DOCUMENT_MOTIF
        assert provenance.taught_by == TEACHER_PERSONA_ID


async def _job_rows_for(session: AsyncSession, actor: str) -> int:
    result = await session.execute(
        select(func.count()).select_from(InventionJob).where(col(InventionJob.actor) == actor)
    )
    return int(result.scalar_one())


class TestTaughtSkillFromARecordedCapture:
    """R5: the teaching prompt has a capture of its own, keyed by its own hash (D-LLM).

    No stub anywhere: the capture is read off disk exactly as a live answer
    would be, and the validator and both balance tiers run for real. That is
    what makes "a taught skill is a real skill" a claim about the pipeline
    rather than about a fixture the test itself wrote.
    """

    @pytest.mark.asyncio
    async def test_the_recorded_capture_becomes_a_granted_taught_skill(
        self, session: AsyncSession, actor_factory: Callable[[], str]
    ) -> None:
        actor = actor_factory()
        await _tracker_pair(session, f"npc:{TEACHER_PERSONA_ID}", TEACHER_MOTIF, 8.0)

        job_id = await _enqueue_break(session, actor)
        await service.drain_jobs()

        assert job_id is not None
        job = await _reload(session, job_id)
        assert job.status == JobStatus.GRANTED, job.error
        granted = await session.get(GrantedSkill, job.skill_id or "")
        assert granted is not None
        skill = Skill.model_validate(granted.skill_json)
        assert skill.provenance.taught_by == TEACHER_PERSONA_ID
        assert skill.provenance.motif_id == TEACHER_MOTIF
        assert skill.trigger == TEACHER_MOTIF

    @pytest.mark.asyncio
    async def test_the_recorded_miniboss_teacher_capture_grants_at_zero_proficiency(
        self, session: AsyncSession, actor_factory: Callable[[], str]
    ) -> None:
        actor = actor_factory()
        job_id = await service.enqueue_taught(
            session,
            service.Teaching(
                actor=actor,
                event_ids=("event:5:0",),
                telegraph_tier=1,
                break_state="yield",
                teacher_persona_id="event:5:0",
                teacher_text="Hesk stands where the stair narrows.",
                motif_id=GRANTABLE_MOTIF,
            ),
        )
        await service.drain_jobs()

        assert job_id is not None
        job = await _reload(session, job_id)
        assert job.status == JobStatus.GRANTED, job.error
        granted = await session.get(GrantedSkill, job.skill_id or "")
        assert granted is not None
        assert granted.proficiency == 0.0
        skill = Skill.model_validate(granted.skill_json)
        assert skill.provenance.taught_by == "event:5:0"
        assert skill.provenance.motif_id == GRANTABLE_MOTIF

    # #1181: rejected under the post-#1171 simulator until the bands are recalibrated.
    @pytest.mark.asyncio
    async def test_the_recorded_chorus_capture_is_refused_by_the_balance_check(
        self, session: AsyncSession, actor_factory: Callable[[], str], monkeypatch: pytest.MonkeyPatch
    ) -> None:
        """The no-teacher Chorus prompt uses the exact recorded capture, never motif fallback.

        Re-expressed for #1181: the capture is still read as recorded (same
        prompt hash, RECORDED client), and the simulator refuses the taught
        skill, so no grant row is written.
        """
        monkeypatch.setattr(settings, "oracle_demo_mode", False)
        actor = actor_factory()
        job_id = await service.enqueue_taught(
            session,
            service.Teaching(
                actor=actor,
                event_ids=("death:enemy:miniboss:event:5:0:9000",),
                telegraph_tier=1,
                break_state="death",
                teacher_persona_id="chorus:hesk",
                teacher_text=None,
                motif_id=GRANTABLE_MOTIF,
            ),
        )
        with capture_logs(check.LOGGER) as records:
            await service.drain_jobs()

        assert job_id is not None
        job = await _reload(session, job_id)
        assert job.status == JobStatus.REJECTED
        assert job.balance_code == DOMINANT
        assert job.skill_id is None
        assert "balance_rejected" in logged_events(records)
        assert job.prompt_hash == "eed7c30ebd3e3b25"
        [call] = await model_calls_for(session, job_id)
        assert call.client_kind is ModelCallClientKind.RECORDED


class TestOfferCandidateStateMachine:
    """A crossing tagged with an ``offer_id`` stops at ``offered`` (#141).

    The pipeline is the same one a spontaneous crossing runs -- invent,
    validate, balance at both tiers -- and only the last step differs: the skill
    is held as a candidate rather than written into the ledger, because the
    player has not chosen it yet.
    """

    @pytest.mark.asyncio
    async def test_a_validated_offer_candidate_stops_at_offered(
        self, session: AsyncSession, accept_both_tiers: list[int], monkeypatch: pytest.MonkeyPatch
    ) -> None:
        _serve(monkeypatch, StubClient(valid_response()))

        job_id = await _run_one(session, actor="player:offered", offer_id="offer:1")

        job = await _reload(session, job_id)
        assert job.status == JobStatus.OFFERED
        assert job.offer_id == "offer:1"
        assert await _skill_count(session, "player:offered") == 0

    @pytest.mark.asyncio
    async def test_the_budget_scaled_skill_is_persisted_for_the_deferred_grant(
        self, session: AsyncSession, accept_both_tiers: list[int], monkeypatch: pytest.MonkeyPatch
    ) -> None:
        """``outcome.document`` is the model's raw answer; the grant needs the judged one."""
        _serve(monkeypatch, StubClient(valid_response()))

        job = await _reload(session, await _run_one(session, actor="player:offered2", offer_id="offer:2"))

        assert job.response_json is not None
        skill = Skill.model_validate(job.response_json["skill"])
        assert job.skill_id == skill.id

    @pytest.mark.asyncio
    async def test_a_rejected_offer_candidate_is_still_rejected(
        self, session: AsyncSession, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        monkeypatch.setattr(check, "check_balance", lambda *_a, **_k: verdict(DOMINANT, 0.42))
        _serve(monkeypatch, StubClient(valid_response()))

        job_id = await _run_one(session, actor="player:offered3", offer_id="offer:3")

        assert (await _reload(session, job_id)).status == JobStatus.REJECTED

    @pytest.mark.asyncio
    async def test_a_job_with_no_offer_id_still_grants(
        self, session: AsyncSession, accept_both_tiers: list[int], monkeypatch: pytest.MonkeyPatch
    ) -> None:
        """The regression guard on the branch: an ordinary crossing is untouched."""
        _serve(monkeypatch, StubClient(valid_response()))

        job_id = await _run_one(session, actor="player:ordinary")

        assert (await _reload(session, job_id)).status == JobStatus.GRANTED
        assert await _skill_count(session, "player:ordinary") == 1

    @pytest.mark.asyncio
    async def test_an_offer_candidates_model_call_is_recorded_as_an_offer(
        self, session: AsyncSession, accept_both_tiers: list[int], monkeypatch: pytest.MonkeyPatch
    ) -> None:
        _serve(monkeypatch, StubClient(valid_response()))

        job_id = await _run_one(session, actor="player:offered4", offer_id="offer:4")

        calls = await model_calls_for(session, job_id)
        assert [call.kind for call in calls] == [ModelCallKind.OFFER]

    @pytest.mark.asyncio
    async def test_granting_a_candidate_writes_exactly_one_skill(
        self, session: AsyncSession, accept_both_tiers: list[int], monkeypatch: pytest.MonkeyPatch
    ) -> None:
        _serve(monkeypatch, StubClient(valid_response()))
        job_id = await _run_one(session, actor="player:chosen", offer_id="offer:5")

        assert await service.grant_offer_candidate(session, await _reload(session, job_id)) is True

        job = await _reload(session, job_id)
        assert job.status == JobStatus.GRANTED
        assert await _skill_count(session, "player:chosen") == 1

    @pytest.mark.asyncio
    async def test_granting_a_candidate_twice_grants_once(
        self, session: AsyncSession, accept_both_tiers: list[int], monkeypatch: pytest.MonkeyPatch
    ) -> None:
        """The same compare-and-swap that makes a stolen claim safe for ``_grant``."""
        _serve(monkeypatch, StubClient(valid_response()))
        job_id = await _run_one(session, actor="player:chosen2", offer_id="offer:6")
        job = await _reload(session, job_id)

        assert await service.grant_offer_candidate(session, job) is True
        assert await service.grant_offer_candidate(session, job) is False

        assert await _skill_count(session, "player:chosen2") == 1

    @pytest.mark.asyncio
    async def test_declining_a_candidate_never_reaches_the_ledger(
        self, session: AsyncSession, accept_both_tiers: list[int], monkeypatch: pytest.MonkeyPatch
    ) -> None:
        _serve(monkeypatch, StubClient(valid_response()))
        job_id = await _run_one(session, actor="player:passed", offer_id="offer:7")

        assert await service.decline_offer_candidate(session, job_id) is True

        assert (await _reload(session, job_id)).status == JobStatus.DECLINED
        assert await _skill_count(session, "player:passed") == 0

    @pytest.mark.asyncio
    async def test_a_declined_candidate_can_no_longer_be_granted(
        self, session: AsyncSession, accept_both_tiers: list[int], monkeypatch: pytest.MonkeyPatch
    ) -> None:
        _serve(monkeypatch, StubClient(valid_response()))
        job_id = await _run_one(session, actor="player:passed2", offer_id="offer:8")
        job = await _reload(session, job_id)
        await service.decline_offer_candidate(session, job_id)

        assert await service.grant_offer_candidate(session, job) is False
        assert await _skill_count(session, "player:passed2") == 0

    @pytest.mark.asyncio
    async def test_declining_retires_candidates_that_have_not_finished_yet(self, session: AsyncSession) -> None:
        """A decline closes the menu, so an unfinished candidate has nothing left to be offered to.

        Retiring only the ``offered`` rows leaves a straggler free to validate
        afterwards and land at ``offered`` permanently -- a status no later
        choice reaches, and one ``request_offer``'s resolved-state guard does
        not count as resolved.
        """
        unfinished = [
            await _make_job(session, status=status, actor="player:straggler")
            for status in (JobStatus.QUEUED, JobStatus.RUNNING, JobStatus.OFFERED)
        ]

        assert await service.decline_offer_candidates(session, unfinished) == 3

        for job_id in unfinished:
            assert (await _reload(session, job_id)).status == JobStatus.DECLINED

    @pytest.mark.asyncio
    async def test_declining_leaves_an_already_terminal_candidate_alone(self, session: AsyncSession) -> None:
        """The widened compare-and-swap must not rewrite a verdict the pipeline already reached."""
        settled = [
            await _make_job(session, status=status, actor="player:settled")
            for status in (JobStatus.REJECTED, JobStatus.FAILED, JobStatus.GRANTED)
        ]

        assert await service.decline_offer_candidates(session, settled) == 0

        assert [(await _reload(session, job_id)).status for job_id in settled] == [
            JobStatus.REJECTED,
            JobStatus.FAILED,
            JobStatus.GRANTED,
        ]


GATE_EVENT = "invention_balance_gate_recorded"
GATE_EVENT_FIELDS = {
    "job_id",
    "actor",
    "motif_id",
    "attempts",
    "balance_code",
    "balance_delta",
    "balance_unmodeled",
    "unmodeled_fields",
}
TERRAIN_WHEN = {"field": "terrain", "op": "eq", "value": "heat"}


def _world_field_response() -> str:
    """A skill whose only effect is gated on a world field the sim does not model.

    D-NET (ARCHITECTURE.md).
    """
    return response_for([make_simple(when=TERRAIN_WHEN)])


@pytest.fixture
def record_gate(monkeypatch: pytest.MonkeyPatch) -> None:
    """``ISEKAI_BALANCE_GATE=record`` for one test.

    Requested explicitly, so it instantiates after the root conftest's autouse
    ``enforce`` pin and wins over it.
    """
    monkeypatch.setattr(settings, "balance_gate", "record")


def _judge_every_tier_as(
    monkeypatch: pytest.MonkeyPatch, code: str, delta: float, *, unmodeled_fields: tuple[str, ...] = ()
) -> None:
    """Stub every tier's verdict; the unmodeled flag can only come from the stub, which replaces the check."""
    monkeypatch.setattr(
        check, "check_balance", lambda *_a, **_k: verdict(code, delta, unmodeled_fields=unmodeled_fields)
    )


async def _run_logged(session: AsyncSession, **crossing_overrides: object) -> tuple[UUID, list[logging.LogRecord]]:
    """``_run_one`` with the invention logger captured at INFO, so a test can count what was emitted."""
    with capture_logs(service.LOGGER, level=logging.INFO) as records:
        job_id = await _run_one(session, **crossing_overrides)
    return job_id, records


@pytest.mark.usefixtures("record_gate")
class TestBalanceGateRecord:
    """#607: under ``record`` the verdict is kept and persisted but no longer refuses.

    Every refusal that is not a balance verdict is unchanged: an invalid or
    unparseable skill is still rejected, and the balance check does not run
    for either.
    """

    @pytest.mark.asyncio
    @pytest.mark.parametrize(("code", "delta"), [(DOMINANT, 0.42), (HARMFUL, -0.30)])
    async def test_a_refused_verdict_is_granted_with_the_verdict_kept(
        self, session: AsyncSession, monkeypatch: pytest.MonkeyPatch, code: str, delta: float
    ) -> None:
        _judge_every_tier_as(monkeypatch, code, delta)
        _serve(monkeypatch, StubClient(valid_response()))

        job_id, records = await _run_logged(session, actor="player:gate-grant")

        job = await _reload(session, job_id)
        assert job.status == JobStatus.GRANTED
        assert job.error is None
        assert job.skill_id is not None
        assert job.balance_code == code
        assert job.balance_delta == pytest.approx(delta)
        assert await _skill_count(session, "player:gate-grant") == 1
        assert len(logged_named(records, GATE_EVENT)) == 1

    @pytest.mark.asyncio
    async def test_the_gate_event_carries_the_job_the_motif_and_the_verdict_and_follows_the_grant(
        self, session: AsyncSession, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        _judge_every_tier_as(monkeypatch, DOMINANT, 0.42)
        _serve(monkeypatch, StubClient(valid_response()))

        job_id, records = await _run_logged(session)

        [event] = logged_named(records, GATE_EVENT)
        assert event.levelno == logging.WARNING
        assert logged_extra_fields(event) == GATE_EVENT_FIELDS
        assert logged_text(event, "job_id") == str(job_id)
        assert logged_text(event, "actor") == "player:1"
        assert logged_text(event, "motif_id") == GRANTABLE_MOTIF
        assert logged_number(event, "attempts") == 1
        assert logged_text(event, "balance_code") == DOMINANT
        assert logged_number(event, "balance_delta") == pytest.approx(0.42)
        assert event.__dict__["balance_unmodeled"] is False
        assert logged_list(event, "unmodeled_fields") == []
        messages = [record.getMessage() for record in records]
        assert messages.index("skill_granted") < messages.index(GATE_EVENT)

    @pytest.mark.asyncio
    async def test_the_gate_event_names_an_unmodeled_field(
        self, session: AsyncSession, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        """D-NET (ARCHITECTURE.md): a world field is priced at full and flagged."""
        _judge_every_tier_as(monkeypatch, DOMINANT, 0.42, unmodeled_fields=("terrain",))
        _serve(monkeypatch, StubClient(_world_field_response()))

        job_id, records = await _run_logged(session, actor="player:gate-unmodeled")

        job = await _reload(session, job_id)
        assert job.status == JobStatus.GRANTED
        assert job.balance_code == DOMINANT
        assert job.balance_delta == pytest.approx(0.42)
        [event] = logged_named(records, GATE_EVENT)
        assert logged_extra_fields(event) == GATE_EVENT_FIELDS
        assert event.__dict__["balance_unmodeled"] is True
        assert logged_list(event, "unmodeled_fields") == ["terrain"]
        assert logged_text(event, "balance_code") == DOMINANT
        assert logged_number(event, "balance_delta") == pytest.approx(0.42)

    @pytest.mark.asyncio
    async def test_the_gate_event_names_a_shape_as_unmodeled(
        self, session: AsyncSession, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        """RFC 0012 A7: the real verdict's ``"shape"`` sentinel reaches the event; only its code is forced.

        A shape-only verdict is accepted, and an accepted verdict logs no gate
        event, so the refusal is forced around the real check rather than by
        ``_judge_every_tier_as``, whose stub would supply the names itself.
        """
        real = check.check_balance
        monkeypatch.setattr(
            check,
            "check_balance",
            lambda skill, crossing, **kw: dataclasses.replace(real(skill, crossing, **kw), code=DOMINANT, delta=0.42),
        )
        _serve(monkeypatch, StubClient(response_for([make_simple(), make_shape()])))

        job_id, records = await _run_logged(session, actor="player:gate-shape")

        job = await _reload(session, job_id)
        assert job.status == JobStatus.GRANTED
        [event] = logged_named(records, GATE_EVENT)
        assert logged_extra_fields(event) == GATE_EVENT_FIELDS
        assert event.__dict__["balance_unmodeled"] is True
        # The default shape is heat, so its rider is named beside it (RFC 0014 A1).
        assert logged_list(event, "unmodeled_fields") == ["rider", "shape"]

    @pytest.mark.asyncio
    @pytest.mark.parametrize(
        "tiers",
        [
            (
                verdict(ACCEPTED, 0.01, unmodeled_fields=("last_verbs",)),
                verdict(DOMINANT, 0.40, unmodeled_fields=("terrain",)),
            ),
            (
                verdict(DOMINANT, 0.40, unmodeled_fields=("last_verbs",)),
                verdict(ACCEPTED, 0.01, unmodeled_fields=("terrain",)),
            ),
        ],
        ids=["deeper-harsher", "earned-harsher"],
    )
    async def test_the_gate_event_names_the_union_over_both_tiers(
        self, session: AsyncSession, monkeypatch: pytest.MonkeyPatch, tiers: tuple[BalanceVerdict, BalanceVerdict]
    ) -> None:
        """Whichever verdict ``harsher_verdict`` records, the event names both tiers' fields."""
        verdicts = iter(tiers)
        monkeypatch.setattr(check, "check_balance", lambda *_a, **_k: next(verdicts))
        _serve(monkeypatch, StubClient(_world_field_response()))

        _, records = await _run_logged(session, difficulty_tier=1)

        [event] = logged_named(records, GATE_EVENT)
        assert event.__dict__["balance_unmodeled"] is True
        assert logged_list(event, "unmodeled_fields") == ["last_verbs", "terrain"]

    @pytest.mark.asyncio
    async def test_an_accepted_flagged_verdict_logs_no_gate_event(
        self, session: AsyncSession, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        """An accepted flagged verdict is visible only on the judged row (Adopted Assumption 11)."""
        _judge_every_tier_as(monkeypatch, ACCEPTED, 0.01, unmodeled_fields=("terrain",))
        _serve(monkeypatch, StubClient(_world_field_response()))

        job_id, records = await _run_logged(session)

        job = await _reload(session, job_id)
        assert job.status == JobStatus.GRANTED
        assert job.balance_code == ACCEPTED
        assert logged_named(records, GATE_EVENT) == []

    @pytest.mark.asyncio
    async def test_both_tiers_are_still_checked(self, session: AsyncSession, monkeypatch: pytest.MonkeyPatch) -> None:
        """The check is the record: skipping the second tier would persist a verdict nobody computed."""
        tiers: list[int] = []

        def fake(_skill: Skill, crossing: MotifCrossing, **_kwargs: object) -> BalanceVerdict:
            tiers.append(crossing.difficulty_tier)
            return verdict(DOMINANT, 0.40)

        monkeypatch.setattr(check, "check_balance", fake)
        _serve(monkeypatch, StubClient(valid_response()))

        await _run_one(session, difficulty_tier=1)

        assert tiers == [1, 2]

    @pytest.mark.asyncio
    @pytest.mark.parametrize(
        ("tiers", "recorded"),
        [
            ((verdict(ACCEPTED, 0.01), verdict(DOMINANT, 0.40)), verdict(DOMINANT, 0.40)),
            ((verdict(HARMFUL, -0.30), verdict(ACCEPTED, 0.01)), verdict(HARMFUL, -0.30)),
        ],
    )
    async def test_the_harsher_tier_is_the_one_recorded(
        self,
        session: AsyncSession,
        monkeypatch: pytest.MonkeyPatch,
        tiers: tuple[BalanceVerdict, BalanceVerdict],
        recorded: BalanceVerdict,
    ) -> None:
        verdicts = iter(tiers)
        monkeypatch.setattr(check, "check_balance", lambda *_a, **_k: next(verdicts))
        _serve(monkeypatch, StubClient(valid_response()))

        job_id, records = await _run_logged(session, difficulty_tier=1)

        job = await _reload(session, job_id)
        assert job.status == JobStatus.GRANTED
        assert job.balance_code == recorded.code
        assert job.balance_delta == pytest.approx(recorded.delta)
        assert len(logged_named(records, GATE_EVENT)) == 1

    @pytest.mark.asyncio
    async def test_an_accepted_verdict_logs_no_gate_event(
        self, session: AsyncSession, accept_both_tiers: list[int], monkeypatch: pytest.MonkeyPatch
    ) -> None:
        assert accept_both_tiers is not None
        _serve(monkeypatch, StubClient(valid_response()))

        job_id, records = await _run_logged(session)

        job = await _reload(session, job_id)
        assert job.status == JobStatus.GRANTED
        assert job.balance_code == ACCEPTED
        assert logged_named(records, GATE_EVENT) == []

    @pytest.mark.asyncio
    async def test_a_validation_failure_is_still_rejected_and_never_balance_checked(
        self, session: AsyncSession, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        checked: list[MotifCrossing] = []

        def spy(_skill: Skill, crossing: MotifCrossing, **_kwargs: object) -> BalanceVerdict:
            checked.append(crossing)
            return verdict(DOMINANT, 0.42)

        monkeypatch.setattr(check, "check_balance", spy)
        forbidden = make_simple(target="verb.strike.power", op="set", value=40.0)
        _serve(monkeypatch, StubClient(response_for([forbidden])))

        job_id, records = await _run_logged(session)

        job = await _reload(session, job_id)
        assert job.status == JobStatus.REJECTED
        assert "forbidden_op" in (job.error or "")
        assert job.balance_code is None
        assert checked == []
        assert logged_named(records, GATE_EVENT) == []

    @pytest.mark.asyncio
    async def test_an_unparseable_response_is_still_rejected(
        self, session: AsyncSession, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        _serve(monkeypatch, StubClient("I would rather not invent a skill today."))

        job_id, records = await _run_logged(session)

        job = await _reload(session, job_id)
        assert job.status == JobStatus.REJECTED
        assert "unparseable" in (job.error or "")
        assert logged_named(records, GATE_EVENT) == []

    @pytest.mark.asyncio
    async def test_an_evolution_is_granted_with_the_verdict_kept(
        self,
        session: AsyncSession,
        grant_skill: GrantSkillFactory,
        recorded_broadcasts: list[tuple[str, str, dict[str, Any]]],
        monkeypatch: pytest.MonkeyPatch,
    ) -> None:
        _judge_every_tier_as(monkeypatch, HARMFUL, -0.30)
        _serve(monkeypatch, StubClient(valid_response()))
        parent = await grant_skill("player:gate-evolve")
        parent_id = parent.id

        with capture_logs(service.LOGGER, level=logging.INFO) as records:
            job_id = await service.enqueue_evolution(session, parent, _fire("player:gate-evolve"))
            await service.drain_jobs()

        assert job_id is not None
        job = await _reload(session, job_id)
        assert job.status == JobStatus.GRANTED
        assert job.balance_code == HARMFUL
        granted = await session.get(GrantedSkill, job.skill_id or "")
        assert granted is not None
        assert Skill.model_validate(granted.skill_json).lineage == [parent_id]
        assert [(actor, event) for actor, event, _payload in recorded_broadcasts] == [
            ("player:gate-evolve", "evolution")
        ]
        assert len(logged_named(records, GATE_EVENT)) == 1

    @pytest.mark.asyncio
    async def test_an_offer_candidate_is_held_as_offered_and_counted_once_across_its_grant(
        self, session: AsyncSession, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        """The event is counted when the candidate is held; choosing it later re-judges nothing and logs nothing."""
        _judge_every_tier_as(monkeypatch, DOMINANT, 0.42)
        _serve(monkeypatch, StubClient(valid_response()))

        with capture_logs(service.LOGGER, level=logging.INFO) as records:
            job_id = await _run_one(session, actor="player:gate-offer", offer_id="offer:gate")

            held = await _reload(session, job_id)
            assert held.status == JobStatus.OFFERED
            assert held.balance_code == DOMINANT
            assert await _skill_count(session, "player:gate-offer") == 0
            assert len(logged_named(records, GATE_EVENT)) == 1

            assert await service.grant_offer_candidate(session, held) is True

        chosen = await _reload(session, job_id)
        assert chosen.status == JobStatus.GRANTED
        assert chosen.balance_code == DOMINANT
        assert await _skill_count(session, "player:gate-offer") == 1
        assert len(logged_named(records, GATE_EVENT)) == 1

    @pytest.mark.asyncio
    async def test_a_candidate_retired_mid_call_keeps_its_verdict_on_the_declined_row(
        self, session: AsyncSession, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        """A declined straggler's answer is written onto its row, so the verdict it persisted is counted."""
        _judge_every_tier_as(monkeypatch, DOMINANT, 0.42)
        client = _ParkedClient(valid_response())
        _serve(monkeypatch, client)
        crossing = make_crossing(actor="player:gate-straggler", offer_id="offer:straggler")

        with capture_logs(service.LOGGER, level=logging.INFO) as records:
            job_id = await service.enqueue(session, crossing)
            await client.started.wait()
            try:
                assert await service.decline_offer_candidates(session, [job_id]) == 1
            finally:
                client.release.set()
                await service.drain_jobs()

        job = await _reload(session, job_id)
        assert job.status == JobStatus.DECLINED
        assert job.balance_code == DOMINANT
        assert await _skill_count(session, "player:gate-straggler") == 0
        assert len(logged_named(records, GATE_EVENT)) == 1

    @pytest.mark.asyncio
    async def test_a_taught_skill_is_granted_with_the_verdict_kept(
        self, session: AsyncSession, actor_factory: Callable[[], str], monkeypatch: pytest.MonkeyPatch
    ) -> None:
        _judge_every_tier_as(monkeypatch, DOMINANT, 0.42)
        _serve(monkeypatch, StubClient(valid_response()))
        actor = actor_factory()
        await _tracker_pair(session, f"npc:{TEACHER_PERSONA_ID}", TEACHER_MOTIF, 8.0)

        with capture_logs(service.LOGGER, level=logging.INFO) as records:
            job_id = await _enqueue_break(session, actor)
            await service.drain_jobs()

        assert job_id is not None
        job = await _reload(session, job_id)
        assert job.status == JobStatus.GRANTED
        assert job.balance_code == DOMINANT
        granted = await session.get(GrantedSkill, job.skill_id or "")
        assert granted is not None
        assert Skill.model_validate(granted.skill_json).provenance.taught_by == TEACHER_PERSONA_ID
        assert len(logged_named(records, GATE_EVENT)) == 1

    @pytest.mark.asyncio
    @pytest.mark.usefixtures("stolen_claim")
    @pytest.mark.parametrize("offer_id", [None, "offer:stolen"])
    async def test_a_lost_claim_logs_no_gate_event(
        self, session: AsyncSession, monkeypatch: pytest.MonkeyPatch, offer_id: str | None
    ) -> None:
        """The event follows a write that landed: a task that lost its claim persisted nothing to count."""
        _judge_every_tier_as(monkeypatch, DOMINANT, 0.42)
        _serve(monkeypatch, StubClient(valid_response()))

        job_id, records = await _run_logged(session, actor="player:gate-stolen", offer_id=offer_id)

        assert (await _reload(session, job_id)).status == JobStatus.QUEUED
        assert await _skill_count(session, "player:gate-stolen") == 0
        assert logged_named(records, GATE_EVENT) == []
        assert len(logged_named(records, "invention_job_claim_lost")) == 1
        assert logged_events(records).isdisjoint({"skill_granted", "invention_offer_candidate_ready"})

    @pytest.mark.asyncio
    @pytest.mark.parametrize(
        ("offer_id", "expected_status", "expected_skills"),
        [(None, JobStatus.GRANTED, 1), ("offer:race", JobStatus.OFFERED, 0)],
    )
    async def test_a_redrive_landing_mid_flight_logs_one_gate_event(
        self,
        session: AsyncSession,
        monkeypatch: pytest.MonkeyPatch,
        offer_id: str | None,
        expected_status: JobStatus,
        expected_skills: int,
    ) -> None:
        """Two tasks reach a terminal write for one row; one compare-and-swap decides, and only its winner counts."""
        _judge_every_tier_as(monkeypatch, DOMINANT, 0.42)
        client = _ParkedClient(valid_response())
        _serve(monkeypatch, client)
        crossing = make_crossing(actor="player:gate-race", offer_id=offer_id)

        with capture_logs(service.LOGGER, level=logging.INFO) as records:
            job_id = await service.enqueue(session, crossing)
            await client.started.wait()
            try:
                assert await service.redrive_unfinished(session) == 1
            finally:
                client.release.set()
                await service.drain_jobs()

        assert (await _reload(session, job_id)).status == expected_status
        assert await _skill_count(session, "player:gate-race") == expected_skills
        assert len(logged_named(records, GATE_EVENT)) == 1
        # One loser either way. An offer candidate's loser may instead find the
        # row already moved on at its re-check inside the slot and skip its
        # call (#656); every other job has no re-check and loses at the write.
        losers = [
            *logged_named(records, "invention_job_claim_lost"),
            *logged_named(records, "invention_offer_candidate_skipped"),
        ]
        assert len(losers) == 1


class TestBalanceGateEnforce:
    """The default is the behaviour the pipeline had before #607, with no new log line."""

    @pytest.mark.asyncio
    @pytest.mark.parametrize(
        ("code", "delta", "message"),
        [(DOMINANT, 0.42, "balance_dominant/0.4200"), (HARMFUL, -0.30, "balance_harmful/-0.3000")],
    )
    async def test_a_refused_verdict_rejects_the_job(
        self, session: AsyncSession, monkeypatch: pytest.MonkeyPatch, code: str, delta: float, message: str
    ) -> None:
        monkeypatch.setattr(settings, "balance_gate", "enforce")
        _judge_every_tier_as(monkeypatch, code, delta)
        _serve(monkeypatch, StubClient(valid_response()))

        job_id, records = await _run_logged(session, actor="player:gate-enforce")

        job = await _reload(session, job_id)
        assert job.status == JobStatus.REJECTED
        assert job.error == message
        assert job.balance_code == code
        assert await _skill_count(session, "player:gate-enforce") == 0
        assert logged_named(records, GATE_EVENT) == []

    @pytest.mark.asyncio
    async def test_a_flagged_dominant_verdict_refuses_exactly_as_an_unflagged_one(
        self, session: AsyncSession, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        """The flag is a record, never a second refusal reason.

        D-NET (ARCHITECTURE.md).
        """
        monkeypatch.setattr(settings, "balance_gate", "enforce")
        _judge_every_tier_as(monkeypatch, DOMINANT, 0.42, unmodeled_fields=("terrain",))
        _serve(monkeypatch, StubClient(_world_field_response()))

        job_id, records = await _run_logged(session, actor="player:gate-enforce-flagged")

        job = await _reload(session, job_id)
        assert job.status == JobStatus.REJECTED
        assert job.error == "balance_dominant/0.4200"
        assert logged_named(records, GATE_EVENT) == []
