"""Provenance rows for every model round-trip, against real Postgres (RFC 0001 C2).

D-LLM requires every live call to be logged together with the event window that
caused it. That is a row, not a log line, so it is tested here rather than in
``tests/unit`` -- and it is written in *every* mode, recorded and stubbed
included, so the persistence path stays exercised by a suite that is forbidden
from reaching a model at all.

Two halves. The first constructs ``RecordingModelClient`` directly, which is the
only way to pin what a ``live`` row looks like without a live client. The second
drives whole jobs through ``_work``, which is where the retry composition --
transport rounds, then one malformed round -- becomes observable as a row count.
"""

from __future__ import annotations

import asyncio
import logging
from collections.abc import Sequence
from typing import cast
from uuid import UUID, uuid4

import httpx
import pytest
import sqlalchemy as sa
from sqlalchemy.exc import IntegrityError
from sqlalchemy.ext.asyncio import AsyncSession, async_sessionmaker
from sqlmodel import col

from isekai_oracle.balance import check
from isekai_oracle.balance.check import ACCEPTED
from isekai_oracle.core.metrics import (
    model_call_latency_seconds,
    model_call_persist_failures_total,
    model_calls_total,
)
from isekai_oracle.invention import model_calls, service
from isekai_oracle.invention.client import ModelClient, ModelOutputError
from isekai_oracle.invention.model_calls import CallProvenance, RecordingModelClient
from isekai_oracle.models.generation_job import GenerationJob, GenerationJobKind
from isekai_oracle.models.invention_job import JobStatus
from isekai_oracle.models.model_call import ModelCallClientKind, ModelCallKind, ModelCallOutcome
from isekai_oracle.tests.helpers.invention import (
    GATE_TIMEOUT_S,
    GatedClient,
    StubClient,
    _make_job,
    _raw_model_call,
    _record_sleeps,
    _reload,
    _run_one,
    _serve,
    model_calls_for,
    valid_response,
    verdict,
)
from isekai_oracle.tests.helpers.logs import capture_logs, logged_number, logged_text

MOTIF_ID = "dodge_then_strike"
EVENT_IDS = ("event:1", "event:2")
PROMPT_HASH = "0123456789abcdef"
PROMPT = "invent one skill for a player who dodges into the swing"

UNPARSEABLE = "I would rather not invent a skill today."


def _recorder(
    inner: ModelClient,
    job_id: UUID,
    *,
    client_kind: ModelCallClientKind = ModelCallClientKind.STUB,
    model: str | None = None,
    base_url: str | None = None,
) -> RecordingModelClient:
    return RecordingModelClient(
        inner,
        CallProvenance(
            kind=ModelCallKind.INVENTION,
            job_id=job_id,
            client_kind=client_kind,
            motif_id=MOTIF_ID,
            event_ids=EVENT_IDS,
            prompt_hash=PROMPT_HASH,
            model=model,
            base_url=base_url,
        ),
    )


def _counter_value(outcome: ModelCallOutcome) -> float:
    value: float = model_calls_total.labels(outcome=outcome.value)._value.get()
    return value


def _latency_count() -> float:
    for metric in model_call_latency_seconds.collect():
        for sample in metric.samples:
            if sample.name.endswith("_count"):
                return float(sample.value)
    return 0.0


def _persist_failure_count() -> float:
    value: float = model_call_persist_failures_total._value.get()
    return value


@pytest.fixture
def accept_balance(monkeypatch: pytest.MonkeyPatch) -> None:
    monkeypatch.setattr(check, "check_balance", lambda *_a, **_k: verdict(ACCEPTED, 0.01))


class TestOneRowPerRoundTrip:
    @pytest.mark.asyncio
    async def test_a_successful_call_writes_one_populated_row(self, session: AsyncSession) -> None:
        job_id = await _make_job(session, status=JobStatus.QUEUED)
        recorder = _recorder(StubClient(valid_response()), job_id)

        assert await recorder.complete(PROMPT) == valid_response()

        rows = await model_calls_for(session, job_id)
        assert len(rows) == 1
        row = rows[0]
        assert row.job_id == job_id
        assert row.outcome is ModelCallOutcome.OK
        assert row.attempt == 1
        assert row.client_kind is ModelCallClientKind.STUB
        assert row.model is None
        assert row.base_url is None
        assert row.prompt == PROMPT
        assert row.response == valid_response()
        assert row.prompt_hash == PROMPT_HASH
        assert row.motif_id == MOTIF_ID
        assert row.event_ids == list(EVENT_IDS)
        assert row.latency_ms >= 0.0

    @pytest.mark.asyncio
    async def test_a_timeout_is_recorded_and_re_raised(self, session: AsyncSession) -> None:
        job_id = await _make_job(session, status=JobStatus.QUEUED)
        recorder = _recorder(StubClient(TimeoutError("no answer")), job_id)

        with pytest.raises(TimeoutError):
            await recorder.complete(PROMPT)

        rows = await model_calls_for(session, job_id)
        assert len(rows) == 1
        assert rows[0].outcome is ModelCallOutcome.TIMEOUT
        assert rows[0].response is None
        assert rows[0].client_kind is ModelCallClientKind.STUB

    @pytest.mark.asyncio
    async def test_a_status_error_is_recorded_as_an_http_error(self, session: AsyncSession) -> None:
        job_id = await _make_job(session, status=JobStatus.QUEUED)
        request = httpx.Request("POST", "http://192.0.2.10:1234/v1/chat/completions")
        exc = httpx.HTTPStatusError("503", request=request, response=httpx.Response(503, request=request))
        recorder = _recorder(StubClient(exc), job_id)

        with pytest.raises(httpx.HTTPStatusError):
            await recorder.complete(PROMPT)

        rows = await model_calls_for(session, job_id)
        assert len(rows) == 1
        assert rows[0].outcome is ModelCallOutcome.HTTP_ERROR
        assert rows[0].response is None

    @pytest.mark.asyncio
    async def test_an_unparseable_reply_is_recorded_as_malformed_and_still_returned(
        self, session: AsyncSession
    ) -> None:
        """Malformed is a judgement, not a failure: the reply is handed back so the
        caller can decide whether to ask again, and ``_judge`` stays the one place
        that turns it into a terminal status."""
        job_id = await _make_job(session, status=JobStatus.QUEUED)
        recorder = _recorder(StubClient(UNPARSEABLE), job_id)

        assert await recorder.complete(PROMPT) == UNPARSEABLE

        rows = await model_calls_for(session, job_id)
        assert len(rows) == 1
        assert rows[0].outcome is ModelCallOutcome.MALFORMED
        assert rows[0].response == UNPARSEABLE

    @pytest.mark.asyncio
    async def test_a_truncated_response_is_preserved_as_malformed(self, session: AsyncSession) -> None:
        job_id = await _make_job(session, status=JobStatus.QUEUED)
        recorder = _recorder(StubClient(ModelOutputError("budget exhausted", "partial JSON")), job_id)
        with pytest.raises(ModelOutputError, match="budget exhausted"):
            await recorder.complete(PROMPT)
        rows = await model_calls_for(session, job_id)
        assert len(rows) == 1
        assert rows[0].outcome is ModelCallOutcome.MALFORMED
        assert rows[0].response == "partial JSON"

    @pytest.mark.asyncio
    async def test_successive_calls_number_their_attempts(self, session: AsyncSession) -> None:
        job_id = await _make_job(session, status=JobStatus.QUEUED)
        recorder = _recorder(StubClient(UNPARSEABLE, valid_response()), job_id)

        await recorder.complete(PROMPT)
        await recorder.complete(PROMPT)

        assert [(row.attempt, row.outcome) for row in await model_calls_for(session, job_id)] == [
            (1, ModelCallOutcome.MALFORMED),
            (2, ModelCallOutcome.OK),
        ]


class TestModelAndBaseUrlAreLiveOnly:
    @pytest.mark.asyncio
    async def test_a_live_row_carries_the_endpoint_it_called(self, session: AsyncSession) -> None:
        job_id = await _make_job(session, status=JobStatus.QUEUED)
        recorder = _recorder(
            StubClient(valid_response()),
            job_id,
            client_kind=ModelCallClientKind.LIVE,
            model="qwen3.8-27b",
            base_url="http://example.invalid/v1",
        )

        await recorder.complete(PROMPT)

        row = (await model_calls_for(session, job_id))[0]
        assert row.client_kind is ModelCallClientKind.LIVE
        assert row.model == "qwen3.8-27b"
        assert row.base_url == "http://example.invalid/v1"

    @pytest.mark.asyncio
    @pytest.mark.parametrize("kind", [ModelCallClientKind.RECORDED, ModelCallClientKind.STUB])
    async def test_a_non_live_row_nulls_the_endpoint_even_if_one_was_passed(
        self, session: AsyncSession, kind: ModelCallClientKind
    ) -> None:
        """The nullable-except-live rule is enforced where the row is written, not
        only by caller discipline -- a fixture built from a recorded row that named
        a model would claim a capture that never happened."""
        job_id = await _make_job(session, status=JobStatus.QUEUED, actor=f"player:{kind.value}")
        recorder = _recorder(
            StubClient(valid_response()),
            job_id,
            client_kind=kind,
            model="qwen3.8-27b",
            base_url="http://example.invalid/v1",
        )

        await recorder.complete(PROMPT)

        row = (await model_calls_for(session, job_id))[0]
        assert row.client_kind is kind
        assert row.model is None
        assert row.base_url is None


class TestMetricsAndLogging:
    @pytest.mark.asyncio
    async def test_each_outcome_moves_its_own_counter_and_the_latency_histogram(self, session: AsyncSession) -> None:
        job_id = await _make_job(session, status=JobStatus.QUEUED)
        before_ok = _counter_value(ModelCallOutcome.OK)
        before_timeout = _counter_value(ModelCallOutcome.TIMEOUT)
        before_latency = _latency_count()

        await _recorder(StubClient(valid_response()), job_id).complete(PROMPT)
        with pytest.raises(TimeoutError):
            await _recorder(StubClient(TimeoutError("no answer")), job_id).complete(PROMPT)

        assert _counter_value(ModelCallOutcome.OK) == before_ok + 1
        assert _counter_value(ModelCallOutcome.TIMEOUT) == before_timeout + 1
        assert _latency_count() == before_latency + 2

    @pytest.mark.asyncio
    async def test_one_log_line_per_attempt_names_the_job_and_the_outcome(self, session: AsyncSession) -> None:
        job_id = await _make_job(session, status=JobStatus.QUEUED)
        recorder = _recorder(StubClient(valid_response()), job_id)

        with capture_logs(model_calls.LOGGER, level=logging.INFO) as records:
            await recorder.complete(PROMPT)

        logged = [record for record in records if record.getMessage() == "model_call"]
        assert len(logged) == 1
        assert logged_text(logged[0], "job_id") == str(job_id)
        assert logged_number(logged[0], "attempt") == 1
        assert logged_text(logged[0], "outcome") == ModelCallOutcome.OK.value
        assert logged_number(logged[0], "latency_ms") >= 0.0


class TestPersistFailureIsNeverMistakenForATransportFailure:
    @pytest.mark.asyncio
    async def test_a_persist_failure_after_a_successful_call_still_returns_the_answer(self) -> None:
        """The model answered; the audit write then failed. The caller must see the
        answer, not the write's exception and not a retry -- see ``_record``'s
        docstring for why the two are never allowed to be confused."""

        def _broken_session_maker() -> AsyncSession:
            msg = "db unavailable"
            raise RuntimeError(msg)

        recorder = RecordingModelClient(
            StubClient(valid_response()),
            CallProvenance(
                kind=ModelCallKind.INVENTION,
                job_id=uuid4(),
                client_kind=ModelCallClientKind.STUB,
                motif_id=MOTIF_ID,
                event_ids=EVENT_IDS,
                prompt_hash=PROMPT_HASH,
            ),
            session_maker=cast("async_sessionmaker[AsyncSession]", _broken_session_maker),
        )
        before = _persist_failure_count()

        with capture_logs(model_calls.LOGGER, level=logging.ERROR) as records:
            assert await recorder.complete(PROMPT) == valid_response()

        logged = [record for record in records if record.getMessage() == "model_call_persist_failed"]
        assert len(logged) == 1
        assert logged_text(logged[0], "outcome") == ModelCallOutcome.OK.value
        assert _persist_failure_count() == before + 1


class TestPluggableMalformedClassifier:
    """``MALFORMED`` means "not the shape *this* pipeline asked for", so the check is per-caller.

    Pinned here rather than left to the mining suite because the default is the
    skill-document parse, and a pipeline that asks for something else would
    otherwise have every one of its replies recorded ``MALFORMED`` -- which
    corrupts ``model_calls_total`` into evidence about the model that is not
    true.
    """

    @pytest.mark.asyncio
    async def test_a_custom_classifier_overrides_the_skill_document_check(self, session: AsyncSession) -> None:
        job_id = await _make_job(session, status=JobStatus.QUEUED)
        recorder = RecordingModelClient(
            StubClient(UNPARSEABLE),
            CallProvenance(
                kind=ModelCallKind.INVENTION,
                job_id=job_id,
                client_kind=ModelCallClientKind.STUB,
                motif_id=None,
                event_ids=EVENT_IDS,
                prompt_hash=PROMPT_HASH,
            ),
            malformed_check=lambda _raw: False,
        )

        assert await recorder.complete(PROMPT) == UNPARSEABLE

        # Not a skill document, and recorded OK anyway: the stub classifier, not
        # the default parse, decided.
        row = (await model_calls_for(session, job_id))[0]
        assert row.outcome is ModelCallOutcome.OK
        assert row.motif_id is None


class TestKindIsRecordedPerCall:
    """The row says which pipeline produced it, not merely which table it points at.

    ``job_id`` is shared by three of the five kinds, so the FK alone cannot
    answer "was this an invention, a teaching, or an evolution" -- which is the
    question an audit of the model's output actually asks.
    """

    @pytest.mark.asyncio
    @pytest.mark.usefixtures("accept_balance")
    async def test_an_invention_job_writes_kind_invention(
        self, session: AsyncSession, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        _serve(monkeypatch, StubClient(valid_response()))

        job_id = await _run_one(session, actor="player:kind-invention")

        row = (await model_calls_for(session, job_id))[0]
        assert row.kind is ModelCallKind.INVENTION
        assert row.job_id == job_id
        assert row.backfill_job_id is None
        assert row.mining_job_id is None


class TestTheWholeJobPathRecordsEveryAttempt:
    @pytest.mark.asyncio
    @pytest.mark.usefixtures("accept_balance")
    async def test_two_transport_failures_then_a_success_write_three_rows_and_back_off_twice(
        self, session: AsyncSession, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        waited = _record_sleeps(monkeypatch)
        _serve(monkeypatch, StubClient(TimeoutError("first"), TimeoutError("second"), valid_response()))

        job = await _reload(session, await _run_one(session, actor="player:transport"))

        rows = await model_calls_for(session, job.id)
        assert [(row.attempt, row.outcome) for row in rows] == [
            (1, ModelCallOutcome.TIMEOUT),
            (2, ModelCallOutcome.TIMEOUT),
            (3, ModelCallOutcome.OK),
        ]
        assert all(row.client_kind is ModelCallClientKind.STUB for row in rows)
        assert job.attempts == 3
        assert waited == list(service.BACKOFF_SECONDS) == [1.0, 4.0]

    @pytest.mark.asyncio
    async def test_an_unparseable_reply_is_asked_once_more_with_no_backoff(
        self, session: AsyncSession, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        """The malformed round is a second *question*, not a retry of a failed
        transport, so it deliberately carries no backoff: nothing is overloaded,
        the model simply did not answer in the shape that was asked for."""
        waited = _record_sleeps(monkeypatch)
        _serve(monkeypatch, StubClient(UNPARSEABLE))

        job = await _reload(session, await _run_one(session, actor="player:malformed"))

        assert [(row.attempt, row.outcome) for row in await model_calls_for(session, job.id)] == [
            (1, ModelCallOutcome.MALFORMED),
            (2, ModelCallOutcome.MALFORMED),
        ]
        assert waited == []
        assert job.attempts == 2
        assert job.status == JobStatus.REJECTED
        assert "unparseable" in (job.error or "")

    @pytest.mark.asyncio
    @pytest.mark.usefixtures("accept_balance")
    async def test_a_malformed_reply_followed_by_a_valid_one_grants(
        self, session: AsyncSession, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        _record_sleeps(monkeypatch)
        _serve(monkeypatch, StubClient(UNPARSEABLE, valid_response()))

        job = await _reload(session, await _run_one(session, actor="player:recovered"))

        assert [(row.attempt, row.outcome) for row in await model_calls_for(session, job.id)] == [
            (1, ModelCallOutcome.MALFORMED),
            (2, ModelCallOutcome.OK),
        ]
        assert job.attempts == 2
        assert job.status == JobStatus.GRANTED

    @pytest.mark.asyncio
    async def test_the_row_carries_the_crossings_event_window(
        self, session: AsyncSession, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        """D-LLM's provenance requirement, stated as a row: the call and the events
        that caused it are readable together, without joining back through the job."""
        _serve(monkeypatch, StubClient(UNPARSEABLE))
        event_ids: Sequence[str] = ("event:7", "event:8")

        job = await _reload(session, await _run_one(session, actor="player:window", event_ids=tuple(event_ids)))

        rows = await model_calls_for(session, job.id)
        assert rows
        assert all(row.event_ids == list(event_ids) for row in rows)
        assert all(row.motif_id == MOTIF_ID for row in rows)
        assert all(row.prompt_hash == job.prompt_hash for row in rows)


async def _cancel_one_attempt(recorder: RecordingModelClient, gated: GatedClient) -> None:
    """Start one attempt on a gated client, let it run a moment, then cancel the task holding it."""
    task = asyncio.create_task(recorder.complete(PROMPT))
    await asyncio.wait_for(gated.entered.wait(), GATE_TIMEOUT_S)
    # A measurable elapsed time, so the row's latency is the attempt's and not zero.
    await asyncio.sleep(0.01)
    task.cancel()
    with pytest.raises(asyncio.CancelledError):
        await task


class TestACancelledAttemptIsRecordedOnRequest:
    """#873: a cancelled attempt writes nothing by itself; ``record_cancelled`` writes its ``timeout`` row.

    Only ``bounded_call`` asks, after its own bound fired, so a task cancel (the
    shutdown drain) still writes nothing and the redrive recovers the job (#861).
    """

    @pytest.mark.asyncio
    async def test_record_cancelled_writes_one_timeout_row_for_a_cancelled_attempt(
        self, session: AsyncSession
    ) -> None:
        job_id = await _make_job(session, status=JobStatus.QUEUED)
        gated = GatedClient(valid_response())
        recorder = _recorder(gated, job_id)
        before_timeout = _counter_value(ModelCallOutcome.TIMEOUT)
        before_latency = _latency_count()

        await _cancel_one_attempt(recorder, gated)

        assert await model_calls_for(session, job_id) == []
        assert _counter_value(ModelCallOutcome.TIMEOUT) == before_timeout

        with capture_logs(model_calls.LOGGER, level=logging.INFO) as records:
            await recorder.record_cancelled()

        (row,) = await model_calls_for(session, job_id)
        assert row.outcome is ModelCallOutcome.TIMEOUT
        assert row.response is None
        assert row.prompt == PROMPT
        assert row.attempt == recorder.attempts == 1
        assert row.latency_ms > 0.0
        assert row.job_id == job_id
        assert row.motif_id == MOTIF_ID
        assert _counter_value(ModelCallOutcome.TIMEOUT) == before_timeout + 1
        assert _latency_count() == before_latency + 1
        (logged,) = [record for record in records if record.getMessage() == "model_call"]
        assert logged_text(logged, "outcome") == ModelCallOutcome.TIMEOUT.value
        assert logged_number(logged, "attempt") == 1
        assert logged_number(logged, "latency_ms") > 0.0

    @pytest.mark.asyncio
    async def test_record_cancelled_writes_nothing_when_no_attempt_was_cancelled(self, session: AsyncSession) -> None:
        job_id = await _make_job(session, status=JobStatus.QUEUED)
        untouched = _recorder(StubClient(valid_response()), job_id)
        answered = _recorder(StubClient(valid_response()), job_id)

        await untouched.record_cancelled()
        await answered.complete(PROMPT)
        await answered.record_cancelled()

        (row,) = await model_calls_for(session, job_id)
        assert row.outcome is ModelCallOutcome.OK

    @pytest.mark.asyncio
    async def test_record_cancelled_is_idempotent(self, session: AsyncSession) -> None:
        job_id = await _make_job(session, status=JobStatus.QUEUED)
        gated = GatedClient(valid_response())
        recorder = _recorder(gated, job_id)

        await _cancel_one_attempt(recorder, gated)
        await recorder.record_cancelled()
        await recorder.record_cancelled()

        (row,) = await model_calls_for(session, job_id)
        assert row.outcome is ModelCallOutcome.TIMEOUT

    @pytest.mark.asyncio
    async def test_a_later_attempt_supersedes_an_unrecorded_cancelled_one(self, session: AsyncSession) -> None:
        """A per-attempt timeout followed by another attempt still writes no row for the cancelled one."""
        job_id = await _make_job(session, status=JobStatus.QUEUED)
        gated = GatedClient(valid_response())
        recorder = _recorder(gated, job_id)

        await _cancel_one_attempt(recorder, gated)
        gated.release()
        assert await recorder.complete(PROMPT) == valid_response()
        await recorder.record_cancelled()

        (row,) = await model_calls_for(session, job_id)
        assert row.outcome is ModelCallOutcome.OK
        assert row.attempt == 2


class TestBoundedCall:
    """#873: one helper bounds every slot-held model call and records the attempt its bound cut."""

    @pytest.mark.asyncio
    async def test_bounded_call_past_the_bound_returns_the_error_and_records_a_timeout_row(
        self, session: AsyncSession
    ) -> None:
        job_id = await _make_job(session, status=JobStatus.QUEUED)
        gated = GatedClient(valid_response())
        recorder = _recorder(gated, job_id)

        try:
            raw, attempts, error = await service.bounded_call(
                recorder, PROMPT, service.complete_with_retry, bound=0.05, bound_name="x_bound_s"
            )
        finally:
            gated.release()

        assert raw is None
        assert attempts == gated.calls == 1
        assert isinstance(error, service.JobBoundExceededError)
        assert isinstance(error, TimeoutError)
        assert str(error) == "no reply within x_bound_s (0.05 s)"
        (row,) = await model_calls_for(session, job_id)
        assert row.outcome is ModelCallOutcome.TIMEOUT
        assert row.attempt == 1
        assert row.response is None

    @pytest.mark.asyncio
    async def test_bounded_call_inside_the_bound_returns_the_reply_untouched(self, session: AsyncSession) -> None:
        job_id = await _make_job(session, status=JobStatus.QUEUED)
        recorder = _recorder(StubClient(valid_response()), job_id)

        result = await service.bounded_call(
            recorder, PROMPT, service.complete_with_retry, bound=GATE_TIMEOUT_S, bound_name="x_bound_s"
        )

        assert result == (valid_response(), 1, None)
        (row,) = await model_calls_for(session, job_id)
        assert row.outcome is ModelCallOutcome.OK

    @pytest.mark.asyncio
    async def test_a_cancelled_task_inside_bounded_call_writes_no_row(self, session: AsyncSession) -> None:
        """A guard: a task cancel is the shutdown drain's, not the bound's, so the redrive still owns the job."""
        job_id = await _make_job(session, status=JobStatus.QUEUED)
        gated = GatedClient(valid_response())
        recorder = _recorder(gated, job_id)

        task = asyncio.create_task(
            service.bounded_call(
                recorder, PROMPT, service.complete_with_retry, bound=GATE_TIMEOUT_S, bound_name="x_bound_s"
            )
        )
        try:
            await asyncio.wait_for(gated.entered.wait(), GATE_TIMEOUT_S)
            task.cancel()
            with pytest.raises(asyncio.CancelledError):
                await task
        finally:
            gated.release()

        assert await model_calls_for(session, job_id) == []


async def _generation_job(session: AsyncSession) -> UUID:
    job = GenerationJob(
        kind=GenerationJobKind.PERSONA,
        world="model-call-world",
        rotation=0,
        floor=2,
        subject=f"persona:2:{uuid4().hex[:4]}",
        status=JobStatus.GRANTED,
    )
    session.add(job)
    await session.commit()
    await session.refresh(job)
    return job.id


class TestThePersonaParentIsHeldByTheTable:
    """RFC 0010 S3: ``generation_job_id`` is the sixth provenance column the DB CHECK counts."""

    @pytest.mark.asyncio
    async def test_a_row_naming_only_its_generation_job_is_accepted(self, session: AsyncSession) -> None:
        job_id = await _generation_job(session)

        await _raw_model_call(session, generation_job_id=job_id)

        [row] = await model_calls_for(session, job_id)
        assert row.kind == ModelCallKind.PERSONA

    @pytest.mark.asyncio
    async def test_a_row_naming_two_parents_is_refused(self, session: AsyncSession) -> None:
        job_id = await _generation_job(session)
        invention_job_id = await _make_job(session, status=JobStatus.GRANTED)

        with pytest.raises(IntegrityError):
            await _raw_model_call(session, generation_job_id=job_id, job_id=invention_job_id)
        await session.rollback()

    @pytest.mark.asyncio
    async def test_a_row_naming_no_parent_is_refused(self, session: AsyncSession) -> None:
        with pytest.raises(IntegrityError):
            await _raw_model_call(session)
        await session.rollback()

    @pytest.mark.asyncio
    async def test_deleting_the_generation_job_deletes_its_calls(self, session: AsyncSession) -> None:
        job_id = await _generation_job(session)
        await _raw_model_call(session, generation_job_id=job_id)

        await session.execute(sa.delete(GenerationJob).where(col(GenerationJob.id) == job_id))
        await session.commit()

        assert await model_calls_for(session, job_id) == []
