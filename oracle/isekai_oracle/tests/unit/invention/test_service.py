"""The crossing-to-grant state machine: which tiers are checked, what is retried, what is logged.

The balance check is monkeypatched throughout: what these tests pin is the
pipeline's own decisions -- both tiers checked, both verdicts required, the
harsher one recorded -- not the Monte Carlo's numbers, which
``tests/unit/balance`` already owns.
"""

from __future__ import annotations

import json
import logging
from typing import Any

import pytest
from sqlalchemy.ext.asyncio import AsyncSession

from isekai_oracle.balance import check
from isekai_oracle.balance.check import ACCEPTED, DOMINANT, HARMFUL, BalanceVerdict
from isekai_oracle.contract.common import DecayClass
from isekai_oracle.invention import service
from isekai_oracle.models.invention_job import InventionJob, JobStatus
from isekai_oracle.models.skill import GrantedSkill
from isekai_oracle.tests.helpers.effects import make_skill_doc
from isekai_oracle.tests.helpers.invention import make_crossing
from isekai_oracle.tests.helpers.logs import capture_logs, logged_events

NORMAL_BAND = (-0.02, 0.15)


def verdict(code: str, delta: float) -> BalanceVerdict:
    return BalanceVerdict(
        code=code,
        baseline_win_rate=0.5,
        skill_win_rate=0.5 + delta,
        delta=delta,
        band=NORMAL_BAND,
        policy="dodge_strike",
    )


class StubClient:
    """A model client that plays a scripted list of responses or exceptions."""

    def __init__(self, *script: str | Exception) -> None:
        self._script = list(script)
        self.calls = 0

    async def complete(self, prompt: str) -> str:  # noqa: ARG002
        self.calls += 1
        step = self._script[min(self.calls - 1, len(self._script) - 1)]
        if isinstance(step, Exception):
            raise step
        return step


async def _noop_sleep(_seconds: float) -> None:
    return None


def valid_response(**overrides: object) -> str:
    return json.dumps(make_skill_doc(**overrides))


async def _queue(session: AsyncSession, **crossing_overrides: object) -> Any:
    crossing = make_crossing(**crossing_overrides)
    job_id = await service.enqueue(session, crossing)
    await service.drain_jobs()
    return job_id


async def _reload(session: AsyncSession, job_id: Any) -> InventionJob:
    session.expire_all()
    job = await session.get(InventionJob, job_id)
    assert job is not None
    return job


@pytest.fixture
def two_tier_recorder(monkeypatch: pytest.MonkeyPatch) -> list[int]:
    """Record the tier of every ``check_balance`` call, accepting both."""
    tiers: list[int] = []

    def fake(_skill: Any, crossing: Any, **_kwargs: Any) -> BalanceVerdict:
        tiers.append(crossing.difficulty_tier)
        return verdict(ACCEPTED, 0.01)

    monkeypatch.setattr(check, "check_balance", fake)
    return tiers


class TestBalanceTiers:
    @pytest.mark.parametrize(
        ("tier", "expected"),
        [(0, (1, 1)), (1, (1, 2)), (2, (2, 3)), (3, (3, 3))],
    )
    def test_it_clamps_both_ends(self, tier: int, expected: tuple[int, int]) -> None:
        assert service.balance_tiers(make_crossing(difficulty_tier=tier)) == expected


class TestHarsherVerdict:
    def test_a_refusal_outranks_an_acceptance(self) -> None:
        accepted, refused = verdict(ACCEPTED, 0.01), verdict(DOMINANT, 0.4)

        assert service.harsher_verdict(accepted, refused) is refused
        assert service.harsher_verdict(refused, accepted) is refused

    def test_between_two_acceptances_the_thinner_margin_wins(self) -> None:
        comfortable, marginal = verdict(ACCEPTED, 0.05), verdict(ACCEPTED, 0.145)

        assert service.harsher_verdict(comfortable, marginal) is marginal
        assert service.harsher_verdict(marginal, comfortable) is marginal

    def test_an_exact_tie_goes_to_the_second_verdict(self) -> None:
        first, second = verdict(ACCEPTED, 0.05), verdict(ACCEPTED, 0.05)

        assert service.harsher_verdict(first, second) is second


class TestTwoTierBalanceCheck:
    @pytest.mark.asyncio
    async def test_it_checks_the_crossing_tier_and_one_above(
        self, session: AsyncSession, two_tier_recorder: list[int], monkeypatch: pytest.MonkeyPatch
    ) -> None:
        monkeypatch.setattr(service, "default_model_client", lambda: StubClient(valid_response()))

        await _queue(session, difficulty_tier=1)

        assert two_tier_recorder == [1, 2]

    @pytest.mark.asyncio
    async def test_a_tier_zero_crossing_is_still_checked_at_tier_one(
        self, session: AsyncSession, two_tier_recorder: list[int], monkeypatch: pytest.MonkeyPatch
    ) -> None:
        monkeypatch.setattr(service, "default_model_client", lambda: StubClient(valid_response()))

        await _queue(session, difficulty_tier=0)

        assert two_tier_recorder == [1, 1]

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
        monkeypatch.setattr(service, "default_model_client", lambda: StubClient(valid_response()))

        job_id = await _queue(session, difficulty_tier=1)

        assert (await _reload(session, job_id)).status == expected_status

    @pytest.mark.asyncio
    async def test_the_harsher_verdict_is_the_one_recorded(
        self, session: AsyncSession, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        verdicts = iter((verdict(ACCEPTED, 0.02), verdict(ACCEPTED, 0.14)))
        monkeypatch.setattr(check, "check_balance", lambda *_a, **_k: next(verdicts))
        monkeypatch.setattr(service, "default_model_client", lambda: StubClient(valid_response()))

        job_id = await _queue(session, difficulty_tier=1)
        job = await _reload(session, job_id)

        assert job.balance_code == ACCEPTED
        assert job.balance_delta == pytest.approx(0.14)


class TestTransportRetry:
    @pytest.mark.asyncio
    async def test_two_failures_then_a_success_still_grants(
        self, session: AsyncSession, two_tier_recorder: list[int], monkeypatch: pytest.MonkeyPatch
    ) -> None:
        client = StubClient(TimeoutError("first"), TimeoutError("second"), valid_response())
        monkeypatch.setattr(service, "default_model_client", lambda: client)
        monkeypatch.setattr(service, "SLEEP", _noop_sleep)

        job_id = await _queue(session)
        job = await _reload(session, job_id)

        assert client.calls == 3
        assert job.attempts == 3
        assert job.status == JobStatus.GRANTED
        assert two_tier_recorder == [1, 2]

    @pytest.mark.asyncio
    async def test_three_failures_exhaust_the_attempts_and_fail_the_job(
        self, session: AsyncSession, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        client = StubClient(TimeoutError("the model never answered"))
        monkeypatch.setattr(service, "default_model_client", lambda: client)
        monkeypatch.setattr(service, "SLEEP", _noop_sleep)

        job_id = await _queue(session)
        job = await _reload(session, job_id)

        assert client.calls == service.MAX_ATTEMPTS == 3
        assert job.attempts == 3
        assert job.status == JobStatus.FAILED
        assert "the model never answered" in (job.error or "")

    @pytest.mark.asyncio
    async def test_it_backs_off_between_attempts(
        self, session: AsyncSession, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        waited: list[float] = []

        async def recording_sleep(seconds: float) -> None:
            waited.append(seconds)

        monkeypatch.setattr(service, "default_model_client", lambda: StubClient(TimeoutError("nope")))
        monkeypatch.setattr(service, "SLEEP", recording_sleep)

        await _queue(session)

        assert waited == [0.5, 1.0]


class TestValidationRejection:
    @pytest.mark.asyncio
    async def test_a_clamp_violation_is_rejected_without_a_second_model_call(
        self, session: AsyncSession, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        out_of_clamp = valid_response(
            effects=[
                {
                    "target": "verb.dodge.window_ms",
                    "op": "mul",
                    "value": 50.0,
                    "when": None,
                    "duration": "instant",
                }
            ]
        )
        client = StubClient(out_of_clamp)
        monkeypatch.setattr(service, "default_model_client", lambda: client)

        job_id = await _queue(session)
        job = await _reload(session, job_id)

        assert client.calls == 1
        assert job.attempts == 1
        assert job.status == JobStatus.REJECTED
        assert "clamp" in (job.error or "")
        assert job.response_json is not None

    @pytest.mark.asyncio
    async def test_a_forbidden_op_is_rejected(self, session: AsyncSession, monkeypatch: pytest.MonkeyPatch) -> None:
        forbidden = valid_response(
            effects=[
                {"target": "verb.strike.power", "op": "set", "value": 40.0, "when": None, "duration": "instant"}
            ]
        )
        monkeypatch.setattr(service, "default_model_client", lambda: StubClient(forbidden))

        job_id = await _queue(session)
        job = await _reload(session, job_id)

        assert job.status == JobStatus.REJECTED
        assert "forbidden_op" in (job.error or "")

    @pytest.mark.asyncio
    async def test_an_unreachable_budget_is_a_rejection_not_a_retry(
        self, session: AsyncSession, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        # Twelve maximal attribute nudges: legal individually, unaffordable together.
        unreachable = valid_response(
            decay_class=DecayClass.SLOW.value,
            effects=[
                {"target": f"attr.{attribute}", "op": "add", "value": 10.0, "when": None, "duration": "instant"}
                for attribute in ("dex", "str", "wis", "cha")
            ]
            * 3,
        )
        client = StubClient(unreachable)
        monkeypatch.setattr(service, "default_model_client", lambda: client)

        job_id = await _queue(session)
        job = await _reload(session, job_id)

        assert client.calls == 1
        assert job.status == JobStatus.REJECTED
        assert "budget_unreachable" in (job.error or "")

    @pytest.mark.asyncio
    async def test_unparseable_prose_is_rejected(self, session: AsyncSession, monkeypatch: pytest.MonkeyPatch) -> None:
        client = StubClient("I would rather not invent a skill today.")
        monkeypatch.setattr(service, "default_model_client", lambda: client)

        job_id = await _queue(session)
        job = await _reload(session, job_id)

        assert client.calls == 1
        assert job.status == JobStatus.REJECTED


class TestTerminalTransitionLogging:
    @pytest.mark.asyncio
    async def test_a_validator_rejection_logs_its_reason(
        self, session: AsyncSession, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        forbidden = valid_response(
            effects=[
                {"target": "verb.strike.power", "op": "set", "value": 40.0, "when": None, "duration": "instant"}
            ]
        )
        monkeypatch.setattr(service, "default_model_client", lambda: StubClient(forbidden))

        with capture_logs(service.LOGGER, level=logging.INFO) as records:
            await _queue(session)

        assert "invention_job_rejected" in logged_events(records)
        rejected = next(r for r in records if r.getMessage() == "invention_job_rejected")
        assert "forbidden_op" in rejected.reason  # type: ignore[attr-defined]
        assert rejected.motif_id == "dodge_then_strike"  # type: ignore[attr-defined]
        assert rejected.attempts == 1  # type: ignore[attr-defined]

    @pytest.mark.asyncio
    async def test_a_balance_rejection_logs_the_code_and_delta(
        self, session: AsyncSession, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        monkeypatch.setattr(check, "check_balance", lambda *_a, **_k: verdict(DOMINANT, 0.42))
        monkeypatch.setattr(service, "default_model_client", lambda: StubClient(valid_response()))

        with capture_logs(service.LOGGER, level=logging.INFO) as records:
            await _queue(session)

        rejected = next(r for r in records if r.getMessage() == "invention_job_rejected")
        assert DOMINANT in rejected.reason  # type: ignore[attr-defined]
        assert "0.42" in rejected.reason  # type: ignore[attr-defined]

    @pytest.mark.asyncio
    async def test_an_exhausted_retry_logs_the_last_exception(
        self, session: AsyncSession, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        monkeypatch.setattr(service, "default_model_client", lambda: StubClient(TimeoutError("connection reset")))
        monkeypatch.setattr(service, "SLEEP", _noop_sleep)

        with capture_logs(service.LOGGER, level=logging.INFO) as records:
            await _queue(session)

        failed = next(r for r in records if r.getMessage() == "invention_job_failed")
        assert "connection reset" in failed.error  # type: ignore[attr-defined]
        assert failed.attempts == 3  # type: ignore[attr-defined]

    @pytest.mark.asyncio
    async def test_a_grant_logs_the_skill_it_granted(
        self, session: AsyncSession, two_tier_recorder: list[int], monkeypatch: pytest.MonkeyPatch
    ) -> None:
        assert two_tier_recorder is not None
        monkeypatch.setattr(service, "default_model_client", lambda: StubClient(valid_response(name="Answering Step")))

        with capture_logs(service.LOGGER, level=logging.INFO) as records:
            await _queue(session)

        granted = next(r for r in records if r.getMessage() == "skill_granted")
        assert granted.skill_name == "Answering Step"  # type: ignore[attr-defined]
        assert granted.actor == "player:1"  # type: ignore[attr-defined]


class TestEnqueue:
    @pytest.mark.asyncio
    async def test_it_writes_a_job_row_carrying_the_crossing(
        self, session: AsyncSession, two_tier_recorder: list[int], monkeypatch: pytest.MonkeyPatch
    ) -> None:
        assert two_tier_recorder is not None
        monkeypatch.setattr(service, "default_model_client", lambda: StubClient(valid_response()))

        job_id = await _queue(session)
        job = await _reload(session, job_id)

        assert job.actor == "player:1"
        assert job.motif_id == "dodge_then_strike"
        assert job.crossing_json["event_ids"] == ["event:1", "event:2"]
        assert job.prompt_hash is not None

    @pytest.mark.asyncio
    async def test_a_grant_writes_the_skill_row_the_job_points_at(
        self, session: AsyncSession, two_tier_recorder: list[int], monkeypatch: pytest.MonkeyPatch
    ) -> None:
        assert two_tier_recorder is not None
        monkeypatch.setattr(service, "default_model_client", lambda: StubClient(valid_response()))

        job_id = await _queue(session)
        job = await _reload(session, job_id)

        assert job.skill_id is not None
        granted = await session.get(GrantedSkill, job.skill_id)
        assert granted is not None
        assert granted.actor == "player:1"
        assert granted.proficiency == 0.0
        assert granted.dormant is False
