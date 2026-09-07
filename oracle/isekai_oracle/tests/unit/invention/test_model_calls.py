"""The three classifications a model call is judged by, none of which need a row.

``RecordingModelClient`` itself writes to the database, so it is exercised in
``tests/integration/test_model_calls.py``; this package's ``conftest`` refuses
a session on purpose. What is left here is the pure arithmetic those rows
record: which exception is a timeout, which reply is malformed, and which
concrete client answered.
"""

from __future__ import annotations

import httpx
import pytest

from isekai_oracle.invention.client import LiveModelClient, RecordedModelClient
from isekai_oracle.invention.model_calls import (
    _classify_client_kind,
    _classify_transport_exception,
    _is_malformed,
)
from isekai_oracle.models.model_call import ModelCallClientKind, ModelCallOutcome
from isekai_oracle.tests.helpers.invention import StubClient

MOTIF_ID = "dodge_then_strike"
EVENT_IDS = ("event:1", "event:2")
PROMPT_HASH = "0123456789abcdef"


def _malformed(raw: str) -> bool:
    return _is_malformed(raw, motif_id=MOTIF_ID, event_ids=EVENT_IDS, prompt_hash=PROMPT_HASH)


class TestClassifyTransportException:
    def test_a_builtin_timeout_is_a_timeout(self) -> None:
        assert _classify_transport_exception(TimeoutError("no answer")) is ModelCallOutcome.TIMEOUT

    def test_an_httpx_timeout_is_a_timeout(self) -> None:
        assert _classify_transport_exception(httpx.TimeoutException("read timed out")) is ModelCallOutcome.TIMEOUT

    def test_a_status_error_is_an_http_error(self) -> None:
        request = httpx.Request("POST", "http://192.0.2.10:1234/v1/chat/completions")
        exc = httpx.HTTPStatusError(
            "503", request=request, response=httpx.Response(503, request=request, text="model unloaded")
        )

        assert _classify_transport_exception(exc) is ModelCallOutcome.HTTP_ERROR

    def test_anything_else_is_an_http_error_too(self) -> None:
        """The fallback is deliberate: ``_complete_with_retry`` catches every exception,
        so an outcome that only covered httpx's hierarchy would leave rows unclassified
        the moment a client that is not httpx-backed fails."""
        assert _classify_transport_exception(RuntimeError("the socket went away")) is ModelCallOutcome.HTTP_ERROR


class TestIsMalformed:
    def test_bare_json_is_well_formed(self) -> None:
        assert _malformed('{"name": "Answering Step", "effects": []}') is False

    def test_fenced_json_wrapped_in_prose_is_well_formed(self) -> None:
        raw = 'Sure, here you go:\n\n```json\n{"name": "Answering Step"}\n```\n\nLet me know!'

        assert _malformed(raw) is False

    def test_prose_with_no_json_object_is_malformed(self) -> None:
        assert _malformed("I would rather not invent a skill today.") is True

    def test_truncated_json_is_malformed(self) -> None:
        assert _malformed('{"name": "Answering Step", "effects": [{"target":') is True


class TestClassifyClientKind:
    def test_the_live_client_is_live(self) -> None:
        client = LiveModelClient(base_url="http://192.0.2.10:1234/v1", model="qwen3.8-27b")

        assert _classify_client_kind(client) is ModelCallClientKind.LIVE

    def test_the_recorded_client_is_recorded(self) -> None:
        assert _classify_client_kind(RecordedModelClient()) is ModelCallClientKind.RECORDED

    def test_any_other_client_is_a_stub(self) -> None:
        """Every test double in this suite is installed by monkeypatching
        ``default_model_client``, so the branch ``_work`` took cannot tell them
        apart -- the concrete type is the only signal there is."""
        assert _classify_client_kind(StubClient("answered")) is ModelCallClientKind.STUB


class TestRetryPolicyIsDocumented:
    def test_the_malformed_round_is_one_extra_pass(self) -> None:
        from isekai_oracle.invention import model_calls

        assert model_calls.MALFORMED_RETRY_ROUNDS == 1

    def test_the_module_documents_the_policy_it_implements(self) -> None:
        from isekai_oracle.invention import model_calls

        assert model_calls.__doc__ is not None
        assert "malformed" in model_calls.__doc__.lower()


@pytest.mark.parametrize(
    ("kind", "expected"),
    [
        (ModelCallClientKind.LIVE, "live"),
        (ModelCallClientKind.RECORDED, "recorded"),
        (ModelCallClientKind.STUB, "stub"),
    ],
)
def test_client_kinds_serialize_as_lowercase_names(kind: ModelCallClientKind, expected: str) -> None:
    """A row read raw out of Postgres should say ``stub``, not ``STUB``."""
    assert kind.value == expected


@pytest.mark.parametrize(
    ("outcome", "expected"),
    [
        (ModelCallOutcome.OK, "ok"),
        (ModelCallOutcome.TIMEOUT, "timeout"),
        (ModelCallOutcome.HTTP_ERROR, "http_error"),
        (ModelCallOutcome.MALFORMED, "malformed"),
    ],
)
def test_outcomes_serialize_as_lowercase_names(outcome: ModelCallOutcome, expected: str) -> None:
    assert outcome.value == expected
