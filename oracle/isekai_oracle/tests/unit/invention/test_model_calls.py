"""The three classifications a model call is judged by, none of which need a row.

``RecordingModelClient`` itself writes to the database, so it is exercised in
``tests/integration/test_model_calls.py``; this package's ``conftest`` refuses
a session on purpose. What is left here is the pure arithmetic those rows
record: which exception is a timeout, which reply is malformed, and which
concrete client answered.
"""

from __future__ import annotations

from uuid import uuid4

import httpx
import pytest

from isekai_oracle.invention import model_calls
from isekai_oracle.invention.client import LiveModelClient, RecordedModelClient
from isekai_oracle.invention.model_calls import (
    CallProvenance,
    RecordingModelClient,
    _classify_transport_exception,
    _is_malformed,
    classify_client_kind,
)
from isekai_oracle.models.model_call import ModelCallClientKind, ModelCallKind, ModelCallOutcome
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
        """The fallback is deliberate: ``complete_with_retry`` catches every exception,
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

        assert classify_client_kind(client) is ModelCallClientKind.LIVE

    def test_the_recorded_client_is_recorded(self) -> None:
        assert classify_client_kind(RecordedModelClient()) is ModelCallClientKind.RECORDED

    def test_any_other_client_is_a_stub(self) -> None:
        """Every test double in this suite is installed by monkeypatching
        ``default_model_client``, so the branch ``_work`` took cannot tell them
        apart -- the concrete type is the only signal there is."""
        assert classify_client_kind(StubClient("answered")) is ModelCallClientKind.STUB


class TestRecordingClientRequiresAClassifierWithoutAMotif:
    """A motifless call with no classifier of its own is refused at construction.

    The default classifier parses for a skill document, and it needs the motif
    id to build the ``Provenance`` it feeds the parser. Left to run with no
    motif it raises inside the parse, is caught as "unparseable", and records
    *every* reply ``MALFORMED`` -- a silently wrong audit trail rather than a
    failure. Raising here turns that into a mistake a caller cannot ship.
    """

    def test_no_motif_and_no_check_is_a_construction_error(self) -> None:
        with pytest.raises(ValueError, match="classifier"):
            RecordingModelClient(
                StubClient("x"),
                CallProvenance(
                    kind=ModelCallKind.BACKFILL,
                    backfill_job_id=uuid4(),
                    client_kind=ModelCallClientKind.STUB,
                    motif_id=None,
                    event_ids=(),
                    prompt_hash=PROMPT_HASH,
                ),
            )

    def test_a_motifless_call_that_brings_its_own_check_is_accepted(self) -> None:
        recorder = RecordingModelClient(
            StubClient("x"),
            CallProvenance(
                kind=ModelCallKind.BACKFILL,
                backfill_job_id=uuid4(),
                client_kind=ModelCallClientKind.STUB,
                motif_id=None,
                event_ids=(),
                prompt_hash=PROMPT_HASH,
            ),
            malformed_check=lambda _raw: False,
        )

        assert recorder.attempts == 0


class TestCallProvenanceNamesOneJob:
    """``kind`` and the FK columns must agree, or the row's own discriminator lies."""

    def test_a_kind_that_disagrees_with_the_column_set_is_refused(self) -> None:
        with pytest.raises(ValueError, match="must name its provenance parent as backfill_job_id"):
            CallProvenance(
                kind=ModelCallKind.BACKFILL,
                job_id=uuid4(),
                client_kind=ModelCallClientKind.STUB,
                motif_id=None,
                event_ids=(),
                prompt_hash=PROMPT_HASH,
            )

    def test_naming_two_jobs_at_once_is_refused(self) -> None:
        with pytest.raises(ValueError, match="exactly one"):
            CallProvenance(
                kind=ModelCallKind.INVENTION,
                job_id=uuid4(),
                backfill_job_id=uuid4(),
                client_kind=ModelCallClientKind.STUB,
                motif_id=MOTIF_ID,
                event_ids=(),
                prompt_hash=PROMPT_HASH,
            )

    def test_naming_no_job_at_all_is_refused(self) -> None:
        with pytest.raises(ValueError, match="exactly one"):
            CallProvenance(
                kind=ModelCallKind.INVENTION,
                client_kind=ModelCallClientKind.STUB,
                motif_id=MOTIF_ID,
                event_ids=(),
                prompt_hash=PROMPT_HASH,
            )

    def test_a_conversation_call_names_its_conversation_turn(self) -> None:
        provenance = CallProvenance(
            kind=ModelCallKind.CONVERSATION,
            conversation_turn_id=uuid4(),
            client_kind=ModelCallClientKind.STUB,
            motif_id=None,
            event_ids=("player:1", "floor:3", "persona:3:0"),
            prompt_hash=PROMPT_HASH,
        )

        assert provenance.job_ref == ("conversation_turn_id", provenance.conversation_turn_id)


class TestAPersonaCallNamesItsGenerationJob:
    """RFC 0010 S3 (#528): a persona line hangs off the shared ``generation_job`` table."""

    def test_a_persona_call_names_its_generation_job(self) -> None:
        provenance = CallProvenance(
            kind=ModelCallKind.PERSONA,
            generation_job_id=uuid4(),
            client_kind=ModelCallClientKind.STUB,
            motif_id=None,
            event_ids=("persona:3:0", "floor:3"),
            prompt_hash=PROMPT_HASH,
        )

        assert provenance.job_ref == ("generation_job_id", provenance.generation_job_id)

    def test_a_persona_call_naming_an_invention_job_is_refused(self) -> None:
        with pytest.raises(ValueError, match="must name its provenance parent as generation_job_id"):
            CallProvenance(
                kind=ModelCallKind.PERSONA,
                job_id=uuid4(),
                client_kind=ModelCallClientKind.STUB,
                motif_id=None,
                event_ids=(),
                prompt_hash=PROMPT_HASH,
            )

    def test_a_generation_job_and_a_backfill_job_at_once_is_refused(self) -> None:
        with pytest.raises(ValueError, match="exactly one"):
            CallProvenance(
                kind=ModelCallKind.PERSONA,
                generation_job_id=uuid4(),
                backfill_job_id=uuid4(),
                client_kind=ModelCallClientKind.STUB,
                motif_id=None,
                event_ids=(),
                prompt_hash=PROMPT_HASH,
            )

    def test_the_persona_kind_hangs_off_the_generation_job_column(self) -> None:
        assert model_calls._KIND_COLUMNS[ModelCallKind.PERSONA] == "generation_job_id"
        assert ModelCallKind.PERSONA.value == "persona"


class TestAFloorNameCallNamesItsGenerationJob:
    """RFC 0010 A3 (#531): a floor's name is the second kind on the shared ``generation_job`` table."""

    def test_the_floor_name_kind_hangs_off_the_generation_job_column(self) -> None:
        assert model_calls._KIND_COLUMNS[ModelCallKind.FLOOR_NAME] == "generation_job_id"
        assert ModelCallKind.FLOOR_NAME.value == "floor_name"

    def test_a_floor_name_call_names_its_generation_job(self) -> None:
        provenance = CallProvenance(
            kind=ModelCallKind.FLOOR_NAME,
            generation_job_id=uuid4(),
            client_kind=ModelCallClientKind.STUB,
            motif_id=None,
            event_ids=("floor:3",),
            prompt_hash=PROMPT_HASH,
        )

        assert provenance.job_ref == ("generation_job_id", provenance.generation_job_id)

    def test_a_floor_name_call_naming_a_backfill_job_is_refused(self) -> None:
        with pytest.raises(ValueError, match="must name its provenance parent as generation_job_id"):
            CallProvenance(
                kind=ModelCallKind.FLOOR_NAME,
                backfill_job_id=uuid4(),
                client_kind=ModelCallClientKind.STUB,
                motif_id=None,
                event_ids=(),
                prompt_hash=PROMPT_HASH,
            )


class TestAnAccountCallNamesItsGenerationJob:
    """RFC 0010 A4 (#532): the account is the third kind on the shared ``generation_job`` table."""

    def test_the_account_kind_hangs_off_the_generation_job_column(self) -> None:
        assert model_calls._KIND_COLUMNS[ModelCallKind.ACCOUNT] == "generation_job_id"
        assert ModelCallKind.ACCOUNT.value == "account"

    def test_an_account_call_names_its_generation_job(self) -> None:
        provenance = CallProvenance(
            kind=ModelCallKind.ACCOUNT,
            generation_job_id=uuid4(),
            client_kind=ModelCallClientKind.STUB,
            motif_id=None,
            event_ids=("rotation:1",),
            prompt_hash=PROMPT_HASH,
        )

        assert provenance.job_ref == ("generation_job_id", provenance.generation_job_id)

    def test_an_account_call_naming_a_backfill_job_is_refused(self) -> None:
        with pytest.raises(ValueError, match="must name its provenance parent as generation_job_id"):
            CallProvenance(
                kind=ModelCallKind.ACCOUNT,
                backfill_job_id=uuid4(),
                client_kind=ModelCallClientKind.STUB,
                motif_id=None,
                event_ids=(),
                prompt_hash=PROMPT_HASH,
            )


class TestARotationCallNamesItsGenerationJob:
    """RFC 0010 A5 (#533): the rotation grammar is the fourth kind on the shared ``generation_job`` table."""

    def test_the_rotation_kind_hangs_off_the_generation_job_column(self) -> None:
        assert model_calls._KIND_COLUMNS[ModelCallKind.ROTATION] == "generation_job_id"
        assert ModelCallKind.ROTATION.value == "rotation"

    def test_a_rotation_call_names_its_generation_job(self) -> None:
        provenance = CallProvenance(
            kind=ModelCallKind.ROTATION,
            generation_job_id=uuid4(),
            client_kind=ModelCallClientKind.STUB,
            motif_id=None,
            event_ids=("rotation:1",),
            prompt_hash=PROMPT_HASH,
        )

        assert provenance.job_ref == ("generation_job_id", provenance.generation_job_id)


class TestATauntLineCallNamesItsGenerationJob:
    """#1256: a prepared taunt hangs off ``generation_job``, where the on-demand ``taunt`` hangs off its own table."""

    def test_the_taunt_line_kind_hangs_off_the_generation_job_column(self) -> None:
        assert model_calls._KIND_COLUMNS[ModelCallKind.TAUNT_LINE] == "generation_job_id"
        assert ModelCallKind.TAUNT_LINE.value == "taunt_line"

    def test_a_taunt_line_call_names_its_generation_job(self) -> None:
        provenance = CallProvenance(
            kind=ModelCallKind.TAUNT_LINE,
            generation_job_id=uuid4(),
            client_kind=ModelCallClientKind.STUB,
            motif_id=None,
            event_ids=("floor:5",),
            prompt_hash=PROMPT_HASH,
        )

        assert provenance.job_ref == ("generation_job_id", provenance.generation_job_id)


class TestRetryPolicyIsDocumented:
    def test_the_malformed_round_is_one_extra_pass(self) -> None:
        assert model_calls.MALFORMED_RETRY_ROUNDS == 1

    def test_the_module_documents_the_policy_it_implements(self) -> None:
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
