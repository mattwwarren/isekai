"""The service's decisions that need no database: which tiers, which verdict, how many attempts.

The state machine itself writes rows, so it is tested in
``tests/integration/test_invention_service.py`` -- this package's ``conftest``
refuses a session on purpose. What is left here is the arithmetic those rows
record.
"""

from __future__ import annotations

import pytest

from isekai_oracle.balance.check import ACCEPTED, DOMINANT, HARMFUL, BalanceVerdict
from isekai_oracle.core.config import Settings
from isekai_oracle.invention import service
from isekai_oracle.invention.client import LiveModelClient, RecordedModelClient
from isekai_oracle.tests.helpers.invention import make_crossing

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

    def test_the_thin_margin_may_be_at_the_low_edge_too(self) -> None:
        comfortable, nearly_harmful = verdict(ACCEPTED, 0.05), verdict(ACCEPTED, -0.019)

        assert service.harsher_verdict(comfortable, nearly_harmful) is nearly_harmful

    def test_an_exact_tie_goes_to_the_deeper_tiers_verdict(self) -> None:
        first, second = verdict(ACCEPTED, 0.05), verdict(ACCEPTED, 0.05)

        assert service.harsher_verdict(first, second) is second

    def test_between_two_refusals_the_worse_one_still_wins(self) -> None:
        dominant, harmful = verdict(DOMINANT, 0.30), verdict(HARMFUL, -0.90)

        assert service.harsher_verdict(dominant, harmful) is harmful


class TestCompleteWithRetry:
    @pytest.mark.asyncio
    async def test_a_first_answer_is_one_attempt_and_no_backoff(self, monkeypatch: pytest.MonkeyPatch) -> None:
        waited = _record_sleeps(monkeypatch)
        client = StubClient("answered")

        assert await service._complete_with_retry(client, "prompt") == ("answered", 1, None)
        assert waited == []

    @pytest.mark.asyncio
    async def test_two_failures_then_an_answer_is_three_attempts(self, monkeypatch: pytest.MonkeyPatch) -> None:
        waited = _record_sleeps(monkeypatch)
        client = StubClient(TimeoutError("first"), TimeoutError("second"), "answered")

        raw, attempts, error = await service._complete_with_retry(client, "prompt")

        assert (raw, attempts, error) == ("answered", 3, None)
        assert waited == list(service.BACKOFF_SECONDS)

    @pytest.mark.asyncio
    async def test_it_gives_up_after_the_third_attempt_and_keeps_the_last_error(
        self, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        _record_sleeps(monkeypatch)
        client = StubClient(TimeoutError("first"), TimeoutError("second"), TimeoutError("third"))

        raw, attempts, error = await service._complete_with_retry(client, "prompt")

        assert raw is None
        assert attempts == service.MAX_ATTEMPTS == 3
        assert client.calls == 3
        assert str(error) == "third"

    def test_there_is_one_backoff_for_every_gap_between_attempts(self) -> None:
        assert len(service.BACKOFF_SECONDS) == service.MAX_ATTEMPTS - 1


class TestCrossingSerialization:
    def test_a_crossing_round_trips_through_the_job_row(self) -> None:
        crossing = make_crossing(difficulty_tier=2, event_ids=("event:9",))

        document = service.crossing_to_json(crossing)

        assert document["event_ids"] == ["event:9"]
        assert service.crossing_from_json(document) == crossing


class TestDefaultModelClient:
    def test_recorded_mode_never_builds_a_live_client(self, monkeypatch: pytest.MonkeyPatch) -> None:
        monkeypatch.setattr(service.settings, "oracle_model_mode", "recorded")

        assert isinstance(service.default_model_client(), RecordedModelClient)

    def test_live_mode_builds_the_live_client_from_settings(self, monkeypatch: pytest.MonkeyPatch) -> None:
        monkeypatch.setattr(service.settings, "oracle_model_mode", "live")
        monkeypatch.setattr(service.settings, "oracle_model_base_url", "http://192.0.2.10:1234/v1")

        client = service.default_model_client()

        assert isinstance(client, LiveModelClient)
        assert client.base_url == "http://192.0.2.10:1234/v1"

    def test_live_mode_without_an_address_is_a_configuration_error(self) -> None:
        errors: list[str] = []
        Settings(ORACLE_MODEL_MODE="live", ORACLE_MODEL_BASE_URL=None)._validate_model_config(errors)

        assert errors == ["ORACLE_MODEL_BASE_URL required for ORACLE_MODEL_MODE=live"]


def _record_sleeps(monkeypatch: pytest.MonkeyPatch) -> list[float]:
    waited: list[float] = []

    async def recording_sleep(seconds: float) -> None:
        waited.append(seconds)

    monkeypatch.setattr(service, "SLEEP", recording_sleep)
    return waited
