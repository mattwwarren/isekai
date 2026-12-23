"""The service's decisions that need no database: which tiers, which verdict, how many attempts.

The state machine itself writes rows, so it is tested in
``tests/integration/test_invention_service.py`` -- this package's ``conftest``
refuses a session on purpose. What is left here is the arithmetic those rows
record.
"""

from __future__ import annotations

import pytest

from isekai_oracle.balance import check
from isekai_oracle.balance.check import ACCEPTED, DOMINANT, HARMFUL
from isekai_oracle.core.config import Settings, settings
from isekai_oracle.invention import service
from isekai_oracle.invention.client import (
    MINING_MODEL_OPTIONS,
    NON_THINKING_MODEL_OPTIONS,
    LiveModelClient,
    ModelOutputError,
    RecordedModelClient,
)
from isekai_oracle.invention.model_calls import MALFORMED_RETRY_ROUNDS
from isekai_oracle.invention.model_slots import SlotPriority
from isekai_oracle.models.model_call import ModelCallKind
from isekai_oracle.services import backfill_service, mining_service
from isekai_oracle.tests.helpers.effects import make_aura
from isekai_oracle.tests.helpers.invention import (
    StubClient,
    _record_sleeps,
    make_crossing,
    model_reply,
    valid_response,
    verdict,
)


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


class TestJobBound:
    """#861: the unset bound is derived from the model timeout, so a raised timeout cannot cut a valid retry."""

    @pytest.fixture(autouse=True)
    def _unset_bound(self, monkeypatch: pytest.MonkeyPatch) -> None:
        monkeypatch.setattr(settings, "invention_job_bound_s", None)

    def test_the_derived_default_at_the_default_timeout_is_1840_seconds(self, monkeypatch: pytest.MonkeyPatch) -> None:
        monkeypatch.setattr(settings, "oracle_model_timeout_s", 300.0)

        assert service.job_bound_s() == 1840.0

    @pytest.mark.parametrize(("timeout", "expected"), [(45.0, 310.0), (300.0, 1840.0), (600.0, 3640.0)])
    def test_the_derived_default_is_two_rounds_of_the_retry_policy_plus_a_margin(
        self, monkeypatch: pytest.MonkeyPatch, timeout: float, expected: float
    ) -> None:
        monkeypatch.setattr(settings, "oracle_model_timeout_s", timeout)

        assert service.job_bound_s() == 2 * (3 * timeout + 5) + 30
        assert service.job_bound_s() == expected

    @pytest.mark.parametrize("timeout", [45.0, 300.0, 600.0])
    def test_the_derived_default_outlasts_the_longest_legitimate_chain(
        self, monkeypatch: pytest.MonkeyPatch, timeout: float
    ) -> None:
        monkeypatch.setattr(settings, "oracle_model_timeout_s", timeout)
        longest_chain = (1 + MALFORMED_RETRY_ROUNDS) * (service.MAX_ATTEMPTS * timeout + sum(service.BACKOFF_SECONDS))

        assert service.job_bound_s() > longest_chain

    def test_the_derived_default_follows_the_retry_constants(self, monkeypatch: pytest.MonkeyPatch) -> None:
        monkeypatch.setattr(settings, "oracle_model_timeout_s", 300.0)
        monkeypatch.setattr(service, "BACKOFF_SECONDS", (2.0, 8.0))

        assert service.job_bound_s() == 2 * (900 + 10) + 30

    @pytest.mark.parametrize("explicit", [300.0, 305.5, 5000.0])
    def test_an_explicit_setting_wins_even_below_the_derived_value(
        self, monkeypatch: pytest.MonkeyPatch, explicit: float
    ) -> None:
        monkeypatch.setattr(settings, "oracle_model_timeout_s", 300.0)
        monkeypatch.setattr(settings, "invention_job_bound_s", explicit)

        assert service.job_bound_s() == explicit


class TestAuxJobBound:
    """#873: backfill, mining and taunt run one transport round, so their derived bound is one chain plus margin."""

    @pytest.fixture(autouse=True)
    def _unset_bounds(self, monkeypatch: pytest.MonkeyPatch) -> None:
        monkeypatch.setattr(settings, "aux_job_bound_s", None)
        monkeypatch.setattr(settings, "invention_job_bound_s", None)

    def test_the_derived_default_at_the_default_timeout_is_935_seconds(self, monkeypatch: pytest.MonkeyPatch) -> None:
        monkeypatch.setattr(settings, "oracle_model_timeout_s", 300.0)

        assert service.aux_job_bound_s() == 935.0

    @pytest.mark.parametrize("timeout", [45.0, 300.0, 600.0])
    def test_the_derived_default_is_one_round_of_the_retry_policy_plus_a_margin(
        self, monkeypatch: pytest.MonkeyPatch, timeout: float
    ) -> None:
        monkeypatch.setattr(settings, "oracle_model_timeout_s", timeout)

        assert service.aux_job_bound_s() == 3 * timeout + 5 + 30

    @pytest.mark.parametrize("timeout", [45.0, 300.0, 600.0])
    def test_the_derived_default_outlasts_one_chain(self, monkeypatch: pytest.MonkeyPatch, timeout: float) -> None:
        monkeypatch.setattr(settings, "oracle_model_timeout_s", timeout)
        chain = service.MAX_ATTEMPTS * timeout + sum(service.BACKOFF_SECONDS)

        assert service.aux_job_bound_s() > chain

    def test_the_derived_default_follows_the_retry_constants(self, monkeypatch: pytest.MonkeyPatch) -> None:
        monkeypatch.setattr(settings, "oracle_model_timeout_s", 300.0)
        monkeypatch.setattr(service, "BACKOFF_SECONDS", (2.0, 8.0))

        assert service.aux_job_bound_s() == 900 + 10 + 30

    @pytest.mark.parametrize("explicit", [300.0, 305.5, 5000.0])
    def test_an_explicit_setting_wins(self, monkeypatch: pytest.MonkeyPatch, explicit: float) -> None:
        monkeypatch.setattr(settings, "oracle_model_timeout_s", 300.0)
        monkeypatch.setattr(settings, "aux_job_bound_s", explicit)

        assert service.aux_job_bound_s() == explicit

    def test_the_invention_bound_is_unchanged(self, monkeypatch: pytest.MonkeyPatch) -> None:
        monkeypatch.setattr(settings, "oracle_model_timeout_s", 300.0)
        monkeypatch.setattr(settings, "aux_job_bound_s", 400.0)

        assert service.job_bound_s() == 1840.0


class TestCompleteWithRetry:
    @pytest.mark.asyncio
    async def test_a_first_answer_is_one_attempt_and_no_backoff(self, monkeypatch: pytest.MonkeyPatch) -> None:
        waited = _record_sleeps(monkeypatch)
        client = StubClient("answered")

        assert await service.complete_with_retry(client, "prompt") == ("answered", 1, None)
        assert waited == []

    @pytest.mark.asyncio
    async def test_two_failures_then_an_answer_is_three_attempts(self, monkeypatch: pytest.MonkeyPatch) -> None:
        waited = _record_sleeps(monkeypatch)
        client = StubClient(TimeoutError("first"), TimeoutError("second"), "answered")

        raw, attempts, error = await service.complete_with_retry(client, "prompt")

        assert (raw, attempts, error) == ("answered", 3, None)
        assert waited == list(service.BACKOFF_SECONDS)

    @pytest.mark.asyncio
    async def test_it_gives_up_after_the_third_attempt_and_keeps_the_last_error(
        self, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        _record_sleeps(monkeypatch)
        client = StubClient(TimeoutError("first"), TimeoutError("second"), TimeoutError("third"))

        raw, attempts, error = await service.complete_with_retry(client, "prompt")

        assert raw is None
        assert attempts == service.MAX_ATTEMPTS == 3
        assert client.calls == 3
        assert str(error) == "third"

    @pytest.mark.asyncio
    async def test_an_exhausted_budget_does_not_repeat_the_same_expensive_request(
        self, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        waited = _record_sleeps(monkeypatch)
        failure = ModelOutputError("budget exhausted", "partial JSON")
        client = StubClient(failure, "should not be called")
        assert await service.complete_with_retry(client, "prompt") == (None, 1, failure)
        assert client.calls == 1
        assert waited == []

    def test_there_is_one_backoff_for_every_gap_between_attempts(self) -> None:
        assert len(service.BACKOFF_SECONDS) == service.MAX_ATTEMPTS - 1

    def test_the_backoff_matches_the_documented_policy(self) -> None:
        assert service.BACKOFF_SECONDS == (1.0, 4.0)


class TestCrossingSerialization:
    def test_a_crossing_round_trips_through_the_job_row(self) -> None:
        crossing = make_crossing(difficulty_tier=2, event_ids=("event:9",))

        document = service.crossing_to_json(crossing)

        assert document["event_ids"] == ["event:9"]
        assert service.crossing_from_json(document) == crossing


class TestDefaultModelClient:
    def test_recorded_mode_never_builds_a_live_client(self, monkeypatch: pytest.MonkeyPatch) -> None:
        monkeypatch.setattr(settings, "oracle_model_mode", "recorded")
        monkeypatch.setattr(settings, "oracle_demo_mode", False)

        client = service.default_model_client()

        assert isinstance(client, RecordedModelClient)
        assert client.allow_by_motif_fallback is False

    def test_demo_recorded_mode_enables_the_motif_fallback(self, monkeypatch: pytest.MonkeyPatch) -> None:
        monkeypatch.setattr(settings, "oracle_model_mode", "recorded")
        monkeypatch.setattr(settings, "oracle_demo_mode", True)

        client = service.default_model_client()

        assert isinstance(client, RecordedModelClient)
        assert client.allow_by_motif_fallback is True

    def test_live_mode_builds_the_live_client_from_settings(self, monkeypatch: pytest.MonkeyPatch) -> None:
        monkeypatch.setattr(settings, "oracle_model_mode", "live")
        monkeypatch.setattr(settings, "oracle_model_base_url", "http://192.0.2.10:1234/v1")

        client = service.default_model_client()

        assert isinstance(client, LiveModelClient)
        assert client.base_url == "http://192.0.2.10:1234/v1"

    def test_live_mode_without_an_address_is_a_configuration_error(self) -> None:
        errors: list[str] = []
        Settings(ORACLE_MODEL_MODE="live", ORACLE_MODEL_BASE_URL=None)._validate_model_config(errors)

        assert errors == ["ORACLE_MODEL_BASE_URL required for ORACLE_MODEL_MODE=live"]


class TestJobKind:
    """Which of the four pipelines sharing ``invention_job`` produced a job.

    Derived from the row's own columns rather than a stored kind, so the
    precedence between them is the only thing worth pinning: a job that is
    somehow both an evolution and an offer is an evolution, because the lineage
    is the stronger claim about where the skill came from.
    """

    def test_a_bare_job_is_an_invention(self) -> None:
        assert service._job_kind(None, None, None) is ModelCallKind.INVENTION

    def test_an_offer_id_makes_it_an_offer(self) -> None:
        assert service._job_kind(None, None, "offer:1") is ModelCallKind.OFFER

    def test_a_teacher_outranks_an_offer(self) -> None:
        assert service._job_kind(None, "persona:3:0", "offer:1") is ModelCallKind.TEACHING

    def test_a_parent_outranks_both(self) -> None:
        assert service._job_kind("skill:1", "persona:3:0", "offer:1") is ModelCallKind.EVOLUTION


class TestRetryReason:
    """#1255: which refusals can earn the bravest's rite its one further ask, and what that ask is told."""

    @staticmethod
    def _judged(raw: str) -> service._Outcome:
        return service._judge(raw, make_crossing(), "hash", service._Ancestry())

    @staticmethod
    def _pin_verdicts(monkeypatch: pytest.MonkeyPatch, code: str, delta: float) -> None:
        monkeypatch.setattr(check, "check_balance", lambda *_a, **_k: verdict(code, delta))

    def test_a_validator_refusal_sets_it(self) -> None:
        outcome = self._judged(model_reply([make_aura(radius=64.0, disposition_delta=0.0)] * 6))

        assert outcome.message is not None
        assert "budget_unreachable" in outcome.message
        assert outcome.retry_reason == f"validation: {outcome.message}"

    def test_a_balance_refusal_names_the_code_the_delta_and_the_band(self, monkeypatch: pytest.MonkeyPatch) -> None:
        self._pin_verdicts(monkeypatch, HARMFUL, -0.125)

        outcome = self._judged(valid_response())

        assert outcome.retry_reason == (
            "balance_harmful: the skill changed its owner's win rate by -0.1250; it must stay between -0.02 and 0.15"
        )

    def test_the_balance_reason_is_the_harsher_tiers(self, monkeypatch: pytest.MonkeyPatch) -> None:
        verdicts = iter([verdict(ACCEPTED, 0.01), verdict(DOMINANT, 0.4)])
        monkeypatch.setattr(check, "check_balance", lambda *_a, **_k: next(verdicts))

        outcome = self._judged(valid_response())

        assert outcome.retry_reason is not None
        assert outcome.retry_reason.startswith("balance_dominant: ")
        assert "+0.4000" in outcome.retry_reason

    def test_an_unparseable_reply_does_not_set_it(self) -> None:
        outcome = self._judged("I would rather not.")

        assert outcome.message is not None
        assert outcome.message.startswith("unparseable")
        assert outcome.retry_reason is None

    def test_an_accepted_reply_does_not_set_it(self, monkeypatch: pytest.MonkeyPatch) -> None:
        self._pin_verdicts(monkeypatch, ACCEPTED, 0.01)

        assert self._judged(valid_response()).retry_reason is None

    def test_a_refusal_record_mode_overrides_does_not_set_it(self, monkeypatch: pytest.MonkeyPatch) -> None:
        self._pin_verdicts(monkeypatch, HARMFUL, -0.125)
        monkeypatch.setattr(settings, "balance_gate", "record")

        outcome = self._judged(valid_response())

        assert outcome.balance_overridden
        assert outcome.retry_reason is None


class TestDefaultModelClientRequestOptions:
    """The offer path's own non-thinking switch, on the shared ``default_model_client``."""

    def test_recorded_mode_never_builds_a_live_client(self, monkeypatch: pytest.MonkeyPatch) -> None:
        monkeypatch.setattr(settings, "oracle_model_mode", "recorded")
        monkeypatch.setattr(settings, "oracle_demo_mode", False)

        client = service.default_model_client(request_options=NON_THINKING_MODEL_OPTIONS)

        assert isinstance(client, RecordedModelClient)

    def test_live_mode_asks_the_model_not_to_think(self, monkeypatch: pytest.MonkeyPatch) -> None:
        monkeypatch.setattr(settings, "oracle_model_mode", "live")
        monkeypatch.setattr(settings, "oracle_model_base_url", "http://192.0.2.10:1234/v1")

        client = service.default_model_client(request_options=NON_THINKING_MODEL_OPTIONS)

        assert isinstance(client, LiveModelClient)
        assert client.request_options["reasoning_effort"] == "none"


def test_backfill_uses_non_thinking_and_json_schema(monkeypatch: pytest.MonkeyPatch) -> None:
    monkeypatch.setattr(settings, "oracle_model_mode", "live")
    monkeypatch.setattr(settings, "oracle_model_base_url", "http://example.test/v1")
    client = backfill_service.default_model_client()
    assert isinstance(client, LiveModelClient)
    assert client.request_options["reasoning_effort"] == "none"
    assert client.request_options["response_format"]["type"] == "json_schema"


def test_mining_uses_the_mining_profile(monkeypatch: pytest.MonkeyPatch) -> None:
    monkeypatch.setattr(settings, "oracle_model_mode", "live")
    monkeypatch.setattr(settings, "oracle_model_base_url", "http://example.test/v1")
    client = mining_service.default_model_client()
    assert isinstance(client, LiveModelClient)
    assert client.request_options["reasoning_effort"] == "none"
    assert client.request_options["max_tokens"] == MINING_MODEL_OPTIONS["max_tokens"]


def test_mining_in_recorded_mode_never_builds_a_live_client(monkeypatch: pytest.MonkeyPatch) -> None:
    monkeypatch.setattr(settings, "oracle_model_mode", "recorded")
    assert isinstance(mining_service.default_model_client(), RecordedModelClient)


class TestSlotPriority:
    """Which class a job waits for its model-call slot in: the actor decides, not the offer id alone (#860)."""

    @pytest.mark.parametrize(
        ("actor", "offer_id", "expected"),
        [
            ("player:1", None, SlotPriority.DEFAULT),
            ("player:1", "offer:1", SlotPriority.OFFER),
            ("npc:x", "offer:1", SlotPriority.BACKGROUND),
            ("npc:x", None, SlotPriority.BACKGROUND),
            ("enemy:boss", None, SlotPriority.BACKGROUND),
        ],
    )
    def test_it_follows_the_actor_then_the_offer(
        self, actor: str, offer_id: str | None, expected: SlotPriority
    ) -> None:
        assert service._slot_priority(actor, offer_id) is expected
