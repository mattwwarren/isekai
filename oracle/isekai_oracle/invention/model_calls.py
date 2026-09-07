"""The wrapper that turns every model round-trip into a row, and the retry policy around it.

Retry policy (RFC 0001 C2), in one place because it is split across two loops
and would otherwise be readable from neither:

- **Transport failures** -- a timeout, a non-2xx, a socket that went away --
  get two retries, so three attempts in all, waiting ``1s`` then ``4s`` between
  them. That loop is ``service._complete_with_retry``, which owns
  ``MAX_ATTEMPTS`` and ``BACKOFF_SECONDS``; nothing here duplicates those
  numbers.
- **A malformed reply** -- the model answered, but with nothing a skill
  document can be parsed out of -- gets exactly ``MALFORMED_RETRY_ROUNDS``
  further pass, with **no** backoff. Nothing is overloaded, so waiting buys
  nothing; the model just did not answer the question asked. That round is
  ``service._complete_with_provenance``, layered *around* the transport loop
  rather than inside it, so the retried question gets its own full transport
  budget and ``_complete_with_retry`` stays the transport-only, session-less
  function its unit tests pin.
- **A validation or balance refusal** is never retried, here or anywhere: it is
  a decision about a document the model did produce, and asking again gets the
  same illegal answer.

``RecordingModelClient`` implements ``ModelClient`` itself, so it is passed
*into* the transport loop as the client and records each attempt from inside
it. It never touches the caller's session: ``service._work`` deliberately
commits and releases its DB connection before the model call, because holding
one for the several minutes a live retry can take is how a burst of redriven
jobs exhausts the pool. Each row is therefore written in a short-lived session
of its own.
"""

from __future__ import annotations

import dataclasses
import logging
import time
from collections.abc import Callable, Sequence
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
from isekai_oracle.invention.client import LiveModelClient, ModelClient, RecordedModelClient
from isekai_oracle.models.model_call import ModelCall, ModelCallClientKind, ModelCallOutcome

LOGGER = logging.getLogger(__name__)

MALFORMED_RETRY_ROUNDS = 1
"""How many extra passes a parseable-but-not-really reply earns. See the module docstring."""


def _classify_transport_exception(exc: Exception) -> ModelCallOutcome:
    """Which outcome a raised call is recorded as.

    The fallback is ``HTTP_ERROR`` rather than a fourth "unknown" member on
    purpose: ``_complete_with_retry`` catches *every* exception, so an outcome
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


@dataclasses.dataclass(frozen=True)
class CallProvenance:
    """Everything a ``model_call`` row carries that is the same for every attempt on one job.

    Gathered rather than passed as seven parameters because they are one thing:
    the answer to "which job, asking what, of which client". Only ``prompt``,
    ``response``, ``latency_ms``, ``outcome`` and ``attempt`` vary per row.

    Exactly one of ``job_id``/``mining_job_id`` is set: a call is asked either
    to invent a skill or to mine a motif, never both. Checked below rather than
    as a database CHECK, matching how ``model``/``base_url`` are handled -- one
    place that knows what a coherent row looks like.
    """

    client_kind: ModelCallClientKind
    motif_id: str | None
    """The motif that caused this call, or ``None`` for a mining call, which has
    no motif until it produces one."""
    event_ids: Sequence[str]
    prompt_hash: str
    job_id: UUID | None = None
    mining_job_id: UUID | None = None
    model: str | None = None
    base_url: str | None = None

    def __post_init__(self) -> None:
        """Null the endpoint for anything but a live call, and freeze the event window.

        Enforced here rather than trusted to the caller: a fixture built from a
        recorded row that named a model would claim a capture that never
        happened, and nothing downstream could tell.
        """
        if (self.job_id is None) == (self.mining_job_id is None):
            msg = "a model call belongs to exactly one of an invention job or a mining job"
            raise ValueError(msg)
        if self.client_kind is not ModelCallClientKind.LIVE:
            object.__setattr__(self, "model", None)
            object.__setattr__(self, "base_url", None)
        object.__setattr__(self, "event_ids", list(self.event_ids))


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
        self._malformed_check = malformed_check

        self.attempts = 0
        self.last_outcome: ModelCallOutcome | None = None

    def _is_reply_malformed(self, raw: str) -> bool:
        """Whether ``raw`` answers the question this call actually asked.

        Pluggable because ``MALFORMED`` means "the model did not answer in the
        shape asked for", and the two pipelines ask for documents in two
        different grammars. Left defaulting to the skill parse so every existing
        caller behaves exactly as it did; a mining call passes the motif check
        instead. Without this, every mining reply would be recorded ``MALFORMED``
        -- a well-formed motif is not a skill document -- which would both
        corrupt ``model_calls_total`` and make the counter unreadable as
        evidence about the model.
        """
        provenance = self._provenance
        if self._malformed_check is not None:
            return self._malformed_check(raw)
        return _is_malformed(
            # The Provenance _is_malformed builds is fed to the parser and then
            # discarded, so the empty fallback never reaches a row. It is only
            # reachable at all from a caller that passed no check of its own,
            # which today means the invention path, where motif_id is always set.
            raw,
            motif_id=provenance.motif_id or "",
            event_ids=provenance.event_ids,
            prompt_hash=provenance.prompt_hash,
        )

    async def complete(self, prompt: str) -> str:
        self.attempts += 1
        started = time.perf_counter()
        try:
            raw = await self._inner.complete(prompt)
        except Exception as exc:
            await self._record(prompt, None, _classify_transport_exception(exc), time.perf_counter() - started)
            raise

        elapsed = time.perf_counter() - started
        outcome = ModelCallOutcome.MALFORMED if self._is_reply_malformed(raw) else ModelCallOutcome.OK
        await self._record(prompt, raw, outcome, elapsed)
        return raw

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

        try:
            session_maker = self._session_maker or db_session.async_session_maker
            async with session_maker() as session:
                session.add(
                    ModelCall(
                        job_id=provenance.job_id,
                        mining_job_id=provenance.mining_job_id,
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
                    "job_id": str(provenance.job_id),
                    "mining_job_id": str(provenance.mining_job_id),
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
                "job_id": str(provenance.job_id),
                "mining_job_id": str(provenance.mining_job_id),
                "attempt": self.attempts,
                "outcome": outcome.value,
                "latency_ms": latency_ms,
                "client_kind": provenance.client_kind.value,
                "motif_id": provenance.motif_id,
            },
        )
