"""The wrapper that turns every model round-trip into a row, and the retry policy around it.

Retry policy (RFC 0001 C2), in one place because it is split across two loops
and would otherwise be readable from neither:

- **Transport failures** -- a timeout, a non-2xx, a socket that went away --
  get two retries, so three attempts in all, waiting ``1s`` then ``4s`` between
  them. That loop is ``service.complete_with_retry``, which owns
  ``MAX_ATTEMPTS`` and ``BACKOFF_SECONDS``; nothing here duplicates those
  numbers.
- **A malformed reply** -- the model answered, but with nothing a skill
  document can be parsed out of -- gets exactly ``MALFORMED_RETRY_ROUNDS``
  further pass, with **no** backoff. Nothing is overloaded, so waiting buys
  nothing; the model just did not answer the question asked. That round is
  ``service.complete_with_provenance``, layered *around* the transport loop
  rather than inside it, so the retried question gets its own full transport
  budget and ``complete_with_retry`` stays the transport-only, session-less
  function its unit tests pin.
- **A validation or balance refusal** is never retried here: it is a decision
  about a document the model did produce, and asking the same question again gets
  the same illegal answer. The bravest's rite is the one exception (D-BRAVEST):
  ``service._ask_model`` asks once more with a different prompt, one that says why
  the first answer was refused, through the transport loop alone.

``RecordingModelClient`` implements ``ModelClient`` itself, so it is passed
*into* the transport loop as the client and records each attempt from inside
it. It never touches the caller's session: ``service._work`` deliberately
commits and releases its DB connection before the model call, because holding
one for the several minutes a live retry can take is how a burst of redriven
jobs exhausts the pool. Each row is therefore written in a short-lived session
of its own.

A cancelled attempt writes nothing by itself: ``CancelledError`` is not an
``Exception``, and a cancel is either the shutdown drain, whose job the next
boot redrives (#861), or a job bound. The recorder holds the cut attempt's
prompt and timing, and ``record_cancelled`` writes its ``timeout`` row; only
``service.bounded_call`` calls it, after its own bound fired (#873).
"""

from __future__ import annotations

import asyncio
import dataclasses
import functools
import logging
import time
from collections.abc import Callable, Sequence
from typing import cast
from uuid import UUID

import httpx
from sqlalchemy.ext.asyncio import AsyncSession, async_sessionmaker

from isekai_oracle.contract.skill import Provenance
from isekai_oracle.core.logging import get_logging_context
from isekai_oracle.core.metrics import (
    model_call_latency_seconds,
    model_call_persist_failures_total,
    model_calls_total,
)
from isekai_oracle.db import session as db_session
from isekai_oracle.invention import parse
from isekai_oracle.invention.client import LiveModelClient, ModelClient, ModelOutputError, RecordedModelClient
from isekai_oracle.models.model_call import ModelCall, ModelCallClientKind, ModelCallKind, ModelCallOutcome

LOGGER = logging.getLogger(__name__)

MALFORMED_RETRY_ROUNDS = 1
"""How many extra passes a parseable-but-not-really reply earns. See the module docstring."""


def _classify_transport_exception(exc: Exception) -> ModelCallOutcome:
    """Which outcome a raised call is recorded as.

    The fallback is ``HTTP_ERROR`` rather than a fourth "unknown" member on
    purpose: ``complete_with_retry`` catches *every* exception, so an outcome
    that only covered httpx's hierarchy would leave rows unclassified the
    moment a client that is not httpx-backed fails.
    """
    if isinstance(exc, TimeoutError | httpx.TimeoutException):
        return ModelCallOutcome.TIMEOUT
    return ModelCallOutcome.HTTP_ERROR


def _is_malformed(raw: str, *, motif_id: str, event_ids: Sequence[str], prompt_hash: str) -> bool:
    """Whether ``raw`` has a skill document in it at all.

    Deliberately the real parser rather than a cheaper "does it contain a
    brace" check, and deliberately discarding what it returns: the question is
    exactly "would ``_judge`` call this unparseable", and only one function
    answers that. ``_judge`` parses again downstream, which is a duplicated
    call to a pure function -- cheap, and cheaper than two notions of malformed
    that could disagree.
    """
    try:
        parse.parse_skill_document(
            raw,
            provenance=Provenance(motif_id=motif_id, event_ids=list(event_ids), prompt_hash=prompt_hash),
        )
    except ValueError:  # JSONDecodeError is one of these
        return True
    return False


def classify_client_kind(client: ModelClient) -> ModelCallClientKind:
    """Which concrete client answered, by type.

    By type rather than by which branch ``default_model_client`` took, because
    every test double in this tree is installed by monkeypatching that function
    itself -- the branch is identical in all of them, so it carries no signal.
    """
    if isinstance(client, LiveModelClient):
        return ModelCallClientKind.LIVE
    if isinstance(client, RecordedModelClient):
        return ModelCallClientKind.RECORDED
    return ModelCallClientKind.STUB


_KIND_COLUMNS: dict[ModelCallKind, str] = {
    ModelCallKind.INVENTION: "job_id",
    ModelCallKind.TEACHING: "job_id",
    ModelCallKind.EVOLUTION: "job_id",
    ModelCallKind.OFFER: "job_id",
    ModelCallKind.MINING: "mining_job_id",
    ModelCallKind.BACKFILL: "backfill_job_id",
    ModelCallKind.CONVERSATION: "conversation_turn_id",
    ModelCallKind.TAUNT: "taunt_job_id",
    ModelCallKind.PERSONA: "generation_job_id",
    ModelCallKind.FLOOR_NAME: "generation_job_id",
    ModelCallKind.ACCOUNT: "generation_job_id",
    ModelCallKind.ROTATION: "generation_job_id",
    ModelCallKind.TAUNT_LINE: "generation_job_id",
}
"""Which foreign key each kind hangs off. Four kinds share ``job_id`` because
they share ``invention_job``: the table is one state machine, and the pipelines
differ only in what they were given to start from. The post-generation kinds
(RFC 0010 S3 on) share ``generation_job`` the same way, so a later kind adds
only its member and its entry here."""


@dataclasses.dataclass(frozen=True)
class CallProvenance:
    """Everything a ``model_call`` row carries that is the same for every attempt on one request.

    Gathered rather than passed as seven parameters because they are one thing:
    the answer to "which job, asking what, of which client". Only ``prompt``,
    ``response``, ``latency_ms``, ``outcome`` and ``attempt`` vary per row.

    Exactly one provenance parent is set, and it must be the one ``kind`` names:
    a call is asked to invent a skill, mine a motif, replace a dead persona,
    answer a conversation turn, write a taunt, or write a generated persona's
    line, never two of those. Checked below as well as by
    the table's own CHECK, because a caller that got it wrong wants a readable
    error at construction rather than an ``IntegrityError`` several frames
    later from inside the audit write that is deliberately allowed to fail
    quietly.
    """

    kind: ModelCallKind
    client_kind: ModelCallClientKind
    motif_id: str | None
    """The motif that caused this call, or ``None`` for a mining, backfill,
    taunt or persona call, none of which has one to name."""
    event_ids: Sequence[str]
    prompt_hash: str
    job_id: UUID | None = None
    mining_job_id: UUID | None = None
    backfill_job_id: UUID | None = None
    conversation_turn_id: UUID | None = None
    taunt_job_id: UUID | None = None
    generation_job_id: UUID | None = None
    model: str | None = None
    base_url: str | None = None

    def __post_init__(self) -> None:
        """Null the endpoint for anything but a live call, and freeze the event window.

        Enforced here rather than trusted to the caller: a fixture built from a
        recorded row that named a model would claim a capture that never
        happened, and nothing downstream could tell.
        """
        named = {field: getattr(self, field) for field in _KIND_COLUMNS.values()}
        if sum(value is not None for value in named.values()) != 1:
            msg = "a model call belongs to exactly one provenance parent"
            raise ValueError(msg)
        expected = _KIND_COLUMNS[self.kind]
        if named[expected] is None:
            msg = f"a {self.kind.value} call must name its provenance parent as {expected}"
            raise ValueError(msg)
        if self.client_kind is not ModelCallClientKind.LIVE:
            object.__setattr__(self, "model", None)
            object.__setattr__(self, "base_url", None)
        object.__setattr__(self, "event_ids", list(self.event_ids))

    @property
    def job_ref(self) -> tuple[str, UUID]:
        """The one foreign key column this call names, and its value.

        Both are guaranteed by ``__post_init__``, which is why the cast is safe:
        an instance that reached here named exactly one job, and named the one
        its ``kind`` calls for. Returned as a pair so a log line can key the id
        under the column it actually lives in, rather than emitting all three
        provenance columns with the others null on every line.
        """
        column = _KIND_COLUMNS[self.kind]
        return column, cast("UUID", getattr(self, column))


def _default_malformed_check(provenance: CallProvenance) -> Callable[[str], bool]:
    """The skill-document parse, bound to this call's motif, for a caller that named no check.

    Refuses a motifless call outright rather than parsing with a placeholder
    motif: the parser would raise on it, ``_is_malformed`` would read that as
    "unparseable", and *every* reply would be recorded ``MALFORMED`` -- a
    silently wrong audit trail and a ``model_calls_total`` that reads as
    evidence about the model when it is evidence about this function. A pipeline
    with no motif is asking for a document in some other grammar, and only it
    knows what that grammar is.
    """
    if provenance.motif_id is None:
        msg = f"a {provenance.kind.value} call has no motif, so it must bring a malformed classifier of its own"
        raise ValueError(msg)
    return functools.partial(
        _is_malformed,
        motif_id=provenance.motif_id,
        event_ids=provenance.event_ids,
        prompt_hash=provenance.prompt_hash,
    )


class RecordingModelClient:
    """A ``ModelClient`` that writes one ``model_call`` row per attempt it forwards.

    Transparent in both directions: a transport exception is re-raised
    unchanged, so the transport loop it sits inside retries exactly as it did
    before; a malformed reply is *returned*, not raised, because malformed is a
    judgement for the caller to act on and not a failed call.
    """

    def __init__(
        self,
        inner: ModelClient,
        provenance: CallProvenance,
        session_maker: async_sessionmaker[AsyncSession] | None = None,
        malformed_check: Callable[[str], bool] | None = None,
    ) -> None:
        self._inner = inner
        self._provenance = provenance
        self._session_maker = session_maker
        self._malformed_check = malformed_check or _default_malformed_check(provenance)

        self.attempts = 0
        self.last_outcome: ModelCallOutcome | None = None
        # The prompt and elapsed seconds of the latest attempt a cancel cut, until recorded or superseded.
        self._cancelled: tuple[str, float] | None = None

    async def complete(self, prompt: str) -> str:
        self.attempts += 1
        self._cancelled = None
        started = time.perf_counter()
        try:
            raw = await self._inner.complete(prompt)
        except asyncio.CancelledError:
            # Held, not written: only ``record_cancelled`` writes it, and only the job bound calls that.
            self._cancelled = (prompt, time.perf_counter() - started)
            raise
        except ModelOutputError as exc:
            await self._record(prompt, exc.response, ModelCallOutcome.MALFORMED, time.perf_counter() - started)
            raise
        except Exception as exc:
            await self._record(prompt, None, _classify_transport_exception(exc), time.perf_counter() - started)
            raise

        elapsed = time.perf_counter() - started
        outcome = ModelCallOutcome.MALFORMED if self._malformed_check(raw) else ModelCallOutcome.OK
        await self._record(prompt, raw, outcome, elapsed)
        return raw

    async def record_cancelled(self) -> None:
        """Write the ``timeout`` row of the attempt a job bound cut, if one is pending (#873).

        Bound-only: ``service.bounded_call`` calls it after its own wall-clock
        bound fired, which is the one cancel that ends the job. A task cancel
        (the shutdown drain's) must never call it: that job's row stays
        ``running`` for the next boot's redrive (#861), and the redriven job
        asks again. Writes through ``_record``, so it lands exactly what an
        attempt that timed out on its own lands: the ``model_call`` row
        (``outcome=timeout``, ``response`` null, ``attempt`` the cut attempt's
        number, latency its real elapsed time), the ``model_calls_total`` and
        ``model_call_latency_seconds`` metrics and the ``model_call`` log line,
        or on a failed write the ``model_call_persist_failed`` log and counter,
        swallowed as ever.

        Takes the pending attempt as it clears it, so a second call writes
        nothing; a later attempt clears it on entry, so a per-attempt timeout
        followed by another attempt is never written.
        """
        pending, self._cancelled = self._cancelled, None
        if pending is None:
            return
        prompt, elapsed = pending
        await self._record(prompt, None, ModelCallOutcome.TIMEOUT, elapsed)

    async def _record(self, prompt: str, response: str | None, outcome: ModelCallOutcome, elapsed: float) -> None:
        """Write the provenance row, then the metric and log line that depend on it landing.

        The write is its own try/except, deliberately not covered by
        ``complete``'s: a persistence failure is not a transport failure, and
        must never be mistaken for one by the retry loop wrapping this class --
        raising here would replace a real transport exception with this one on
        the failure path, or discard an already-successful ``raw`` answer on
        the success path. Either way the caller's actual outcome is reported
        untouched; a broken audit write is surfaced only through the log line
        and counter below.
        """
        self.last_outcome = outcome
        provenance = self._provenance
        latency_ms = elapsed * 1000.0
        job_column, job_ref = provenance.job_ref

        try:
            session_maker = self._session_maker or db_session.async_session_maker
            async with session_maker() as session:
                session.add(
                    ModelCall(
                        kind=provenance.kind,
                        job_id=provenance.job_id,
                        mining_job_id=provenance.mining_job_id,
                        backfill_job_id=provenance.backfill_job_id,
                        conversation_turn_id=provenance.conversation_turn_id,
                        taunt_job_id=provenance.taunt_job_id,
                        generation_job_id=provenance.generation_job_id,
                        client_kind=provenance.client_kind,
                        model=provenance.model,
                        base_url=provenance.base_url,
                        prompt_hash=provenance.prompt_hash,
                        prompt=prompt,
                        response=response,
                        latency_ms=latency_ms,
                        outcome=outcome,
                        attempt=self.attempts,
                        motif_id=provenance.motif_id,
                        event_ids=list(provenance.event_ids),
                    )
                )
                await session.commit()
        except Exception:
            model_call_persist_failures_total.inc()
            LOGGER.exception(
                "model_call_persist_failed",
                extra={
                    **get_logging_context(),
                    job_column: str(job_ref),
                    "kind": provenance.kind.value,
                    "attempt": self.attempts,
                    "outcome": outcome.value,
                },
            )
            return

        model_calls_total.labels(outcome=outcome.value).inc()
        model_call_latency_seconds.observe(elapsed)
        LOGGER.info(
            "model_call",
            extra={
                **get_logging_context(),
                job_column: str(job_ref),
                "kind": provenance.kind.value,
                "attempt": self.attempts,
                "outcome": outcome.value,
                "latency_ms": latency_ms,
                "client_kind": provenance.client_kind.value,
                "motif_id": provenance.motif_id,
            },
        )
