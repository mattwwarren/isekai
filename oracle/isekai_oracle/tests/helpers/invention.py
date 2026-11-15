"""Builders and drivers for the crossings the invention pipeline runs on.

``PROMPT_INPUT_DEFAULTS`` derives its attribute profile and world flavor from
the same sources ``invention.service`` rebuilds them from, so a test's prompt
and the service's prompt hash the same and one recorded fixture serves both.
The profile is the full six-attribute one (D-ATTR), matching what
``credit_service.get_attribute_profile`` hands the service for an actor with no
credit at all -- the four averaged attributes alone would hash differently.

Two categories live here, not one. The builders (``make_crossing``,
``make_prompt_input``, ``verdict``, ``StubClient``) are pure and synchronous.
The drivers below them (``_run_one``, ``_reload``, ``_serve``,
``_record_sleeps``) are async, open sessions, and monkeypatch
``invention.service``. They sit here rather than in one suite's module because
the unit and integration suites both need them and neither owns them; keeping
one copy is what stops the two suites' idea of "run one job" from drifting
apart. Importing ``invention.service`` from a test helper is safe in the one
direction that matters: no module under ``invention/``, ``models/``, ``db/``,
``core/`` or ``services/`` imports anything from ``isekai_oracle.tests``.

The slot drivers at the bottom (``_serve_mining``, ``_park_mining``,
``park_two_slots``, ``_release_all``) and ``hold_judge`` hold a candidate at a
chosen stage of its generation, for the offer suite and the link suite alike.
``hold_both_slots``, ``release_and_drain`` and ``assert_both_slots_are_free``
are the bound suites' scaffolding (#861, #873): fill the cap, open a gate and
drain whichever services' jobs ran, then prove no slot leaked.
"""

from __future__ import annotations

import asyncio
import contextlib
import dataclasses
import json
import logging
import threading
from collections.abc import AsyncIterator, Awaitable, Callable, Iterator, Sequence
from pathlib import Path
from typing import Any, Protocol
from uuid import UUID, uuid4

import pytest
from sqlalchemy import func, or_, select, text
from sqlalchemy.ext.asyncio import AsyncSession
from sqlmodel import col

from isekai_oracle.balance.check import BalanceVerdict
from isekai_oracle.contract.effect import Effect
from isekai_oracle.contract.skill import Skill
from isekai_oracle.core.config import AUX_JOB_BOUND_ERROR_KEY, Settings, settings
from isekai_oracle.domain.vitals import full_attribute_profile
from isekai_oracle.invention import evaluation, service
from isekai_oracle.invention.client import prompt_key
from isekai_oracle.invention.messages import prompt_messages
from isekai_oracle.invention.prompt import PromptInput, build_prompt
from isekai_oracle.invention.schema import MODEL_OWNED_FIELDS
from isekai_oracle.models.activity_log import ActivityAction, ActivityLog
from isekai_oracle.models.generation_job import GenerationJob, GenerationJobKind
from isekai_oracle.models.invention_job import InventionJob, JobStatus
from isekai_oracle.models.model_call import ModelCall, ModelCallClientKind, ModelCallKind, ModelCallOutcome
from isekai_oracle.models.skill import GrantedSkill
from isekai_oracle.motifs.loader import shipped_motif
from isekai_oracle.motifs.tracker import MotifCrossing
from isekai_oracle.services import mining_service, offer_service
from isekai_oracle.tests.helpers.effects import make_skill_doc
from isekai_oracle.tests.helpers.mining import mining_events, mining_response

DODGE_THEN_STRIKE = "dodge_then_strike"
PARRY_THEN_STRIKE = "parry_then_strike"
SNEAK_OBSERVE = "sneak_observe"
DODGE_BURST = "dodge_burst"

WORLD_FLAVOR = str(Settings.model_fields["world_flavor"].default)
"""The shipped default, pinned so a developer's ``.env`` cannot restate every recorded capture."""

CROSSING_DEFAULTS: dict[str, Any] = {
    "actor": "player:1",
    "motif_id": DODGE_THEN_STRIKE,
    "score": 12.5,
    "difficulty_tier": 1,
    "event_ids": ("event:1", "event:2"),
}


NORMAL_BAND = (-0.02, 0.15)


def valid_response(**overrides: object) -> str:
    return json.dumps(make_skill_doc(None, **overrides))


def model_reply(effects: Sequence[Effect] | None = None, **overrides: object) -> str:
    """A reply carrying only the model-owned fields, the shape the generation schema asks for."""
    document = make_skill_doc(effects, **overrides)
    return json.dumps({key: document[key] for key in MODEL_OWNED_FIELDS})


async def _skill_count(session: AsyncSession, actor: str) -> int:
    result = await session.execute(
        select(func.count()).select_from(GrantedSkill).where(col(GrantedSkill.actor) == actor)
    )
    return int(result.scalar_one())


def verdict(code: str, delta: float, *, unmodeled_fields: tuple[str, ...] = ()) -> BalanceVerdict:
    """A stub verdict; naming ``unmodeled_fields`` flags it ``unmodeled``.

    D-NET (ARCHITECTURE.md).

    Used where ``check.check_balance`` is replaced, so the flag can only come
    from the stub: ``test_invention_service``'s gate-event cases and
    ``test_evaluation``'s ``_balance_layer`` case.
    """
    return BalanceVerdict(
        code=code,
        baseline_win_rate=0.5,
        skill_win_rate=0.5 + delta,
        delta=delta,
        band=NORMAL_BAND,
        policy="dodge_strike",
        unmodeled=bool(unmodeled_fields),
        unmodeled_fields=unmodeled_fields,
    )


class StubClient:
    """A model client that plays a scripted list of responses or exceptions."""

    def __init__(self, *script: str | Exception) -> None:
        self._script = list(script)
        self.calls = 0

    async def complete(self, _prompt: str) -> str:
        self.calls += 1
        step = self._script[min(self.calls - 1, len(self._script) - 1)]
        if isinstance(step, Exception):
            raise step
        return step


def make_crossing(**overrides: object) -> MotifCrossing:
    return MotifCrossing(**{**CROSSING_DEFAULTS, **overrides})


UNTRAINED_ATTRIBUTE_PROFILE = full_attribute_profile({}, None, None)
"""What ``credit_service.get_attribute_profile`` reports for an actor with no credit at all."""


def make_prompt_input(
    *,
    motif_id: str = DODGE_THEN_STRIKE,
    existing_skills: list[Skill] | None = None,
    attribute_profile: dict[str, float] | None = None,
    world_flavor: str | None = None,
    parent: Skill | None = None,
) -> PromptInput:
    return PromptInput(
        motif=shipped_motif(motif_id),
        existing_skills=existing_skills if existing_skills is not None else [],
        attribute_profile=attribute_profile if attribute_profile is not None else UNTRAINED_ATTRIBUTE_PROFILE,
        world_flavor=world_flavor if world_flavor is not None else settings.world_flavor,
        parent=parent,
    )


TEACHER_TEXT = "The lamplighter keeps her hands where you can see them."


def make_teaching_prompt_input(*, teacher_text: str = TEACHER_TEXT, **overrides: object) -> PromptInput:
    """``make_prompt_input`` with a teacher attached (C4).

    A sibling rather than a sixth parameter: a teaching prompt differs from an
    ordinary one in exactly this field, and every other default is shared by
    construction because this delegates rather than restating them.
    """
    return dataclasses.replace(make_prompt_input(**overrides), teacher_text=teacher_text)  # type: ignore[arg-type]


def make_fusion_prompt_input(*, elder: Skill, younger: Skill, world_flavor: str | None = None) -> PromptInput:
    """``make_prompt_input`` for a fusion (RFC 0015 A5): the elder as ``parent``, the younger as ``second_parent``.

    A sibling rather than a sixth parameter on ``make_prompt_input`` (which is at
    the five-parameter cap, as ``tests/**`` is not exempt from PLR0913), built
    through it so every other default is shared by construction.
    """
    base = make_prompt_input(existing_skills=[elder, younger], parent=elder, world_flavor=world_flavor)
    return dataclasses.replace(base, second_parent=younger)


LIVE_MODEL = "qwen3.8-27b"
LIVE_BASE_URL = "http://192.0.2.10:1234/v1"
"""What a ``live`` row names, a TEST-NET address (RFC 5737), never a LAN one."""


@dataclasses.dataclass(frozen=True)
class ModelCallSpec:
    """One ``model_call`` row and the ``invention_job`` it hangs off, as a live run would have left them.

    The call-level fields describe the row; the job-level fields (``actor``
    onward) are read by ``_make_job`` and ignored when ``job_id`` names a job
    that already exists, which is how a second attempt joins the first one's
    job. ``prompt`` is ``None`` for a real ``build_prompt`` output for
    ``motif_id``, so a re-judge reads a prompt the pipeline could have sent.
    ``model`` and ``base_url`` are ``None`` to follow ``client_kind`` the way
    ``CallProvenance`` makes them follow it in production.
    """

    client_kind: ModelCallClientKind
    kind: ModelCallKind = ModelCallKind.INVENTION
    outcome: ModelCallOutcome = ModelCallOutcome.OK
    response: str | None = dataclasses.field(default_factory=valid_response)
    prompt: str | None = None
    motif_id: str = DODGE_THEN_STRIKE
    base_url: str | None = None
    model: str | None = None
    latency_ms: float = 12.5
    attempt: int = 1
    job_id: UUID | None = None
    actor: str = "player:record"
    job_status: JobStatus = JobStatus.GRANTED
    offer_id: str | None = None
    balance_code: str | None = None
    balance_delta: float | None = None
    job_response_json: dict[str, Any] | None = None
    job_error: str | None = None
    parent_skill_id: str | None = None
    second_parent_skill_id: str | None = None
    teacher_text: str | None = None
    teacher_persona_id: str | None = None
    difficulty_tier: int = 1

    def built_prompt(self) -> str:
        if self.prompt is not None:
            return self.prompt
        return build_prompt(make_prompt_input(motif_id=self.motif_id, world_flavor=WORLD_FLAVOR))


async def _make_job(
    session: AsyncSession,
    *,
    status: JobStatus,
    actor: str = "player:provenance",
    spec: ModelCallSpec | None = None,
) -> UUID:
    """A persisted ``invention_job`` row in ``status``, so a ``model_call`` row's FK has a target.

    ``spec``, when given, supplies the job-level facts a test pins (the
    crossing's motif and tier, the offer, the recorded verdict, the parent and
    the teacher); without it the row is the plain granted-skill job every
    older caller expects.
    """
    motif_id = DODGE_THEN_STRIKE if spec is None else spec.motif_id
    crossing = make_crossing(
        actor=actor,
        motif_id=motif_id,
        difficulty_tier=1 if spec is None else spec.difficulty_tier,
        offer_id=None if spec is None else spec.offer_id,
    )
    job = InventionJob(actor=actor, motif_id=motif_id, crossing_json=service.crossing_to_json(crossing), status=status)
    if spec is not None:
        job.offer_id = spec.offer_id
        job.balance_code = spec.balance_code
        job.balance_delta = spec.balance_delta
        job.response_json = spec.job_response_json
        job.error = spec.job_error
        job.parent_skill_id = spec.parent_skill_id
        job.second_parent_skill_id = spec.second_parent_skill_id
        job.teacher_text = spec.teacher_text
        job.teacher_persona_id = spec.teacher_persona_id
    session.add(job)
    await session.commit()
    await session.refresh(job)
    return job.id


async def persist_model_call(session: AsyncSession, spec: ModelCallSpec) -> UUID:
    """One ``model_call`` row per ``spec``, committed on its own, and the id of the job it hangs off.

    A job is created from the spec's job-level fields unless ``spec.job_id``
    names one already. Each call commits in its own transaction, as
    ``RecordingModelClient._record`` does, so two calls get distinct
    ``created_at`` values.
    """
    job_id = spec.job_id
    if job_id is None:
        job_id = await _make_job(session, status=spec.job_status, actor=spec.actor, spec=spec)
    live = spec.client_kind is ModelCallClientKind.LIVE
    prompt = spec.built_prompt()
    session.add(
        ModelCall(
            kind=spec.kind,
            job_id=job_id,
            client_kind=spec.client_kind,
            model=spec.model if spec.model is not None else (LIVE_MODEL if live else None),
            base_url=spec.base_url if spec.base_url is not None else (LIVE_BASE_URL if live else None),
            prompt_hash=prompt_key(prompt),
            prompt=prompt,
            response=spec.response,
            latency_ms=spec.latency_ms,
            outcome=spec.outcome,
            attempt=spec.attempt,
            motif_id=spec.motif_id,
            event_ids=["event:1", "event:2"],
        )
    )
    await session.commit()
    return job_id


async def _raw_model_call(session: AsyncSession, *, kind: str = "persona", **parents: UUID) -> UUID:
    """A ``model_call`` row written raw, so the table's own CHECK is what judges its parents.

    ``kind`` is written as given, so a test can store a value ``ModelCallKind`` does not define
    (``model_call.kind`` is ``VARCHAR(12)``: twelve characters at most).
    """
    row_id = uuid4()
    columns = ", ".join(parents)
    values = ", ".join(f":{name}" for name in parents)
    separator = ", " if parents else ""
    await session.execute(
        text(
            f"INSERT INTO model_call (id{separator}{columns}, kind, client_kind, prompt_hash, prompt, latency_ms,"
            f" outcome, attempt, event_ids) VALUES (:id{separator}{values}, :kind, 'stub', 'hash', 'prompt',"
            " 1.0, 'ok', 1, '[]')"
        ),
        {"id": row_id, "kind": kind, **parents},
    )
    await session.commit()
    return row_id


async def _reload(session: AsyncSession, job_id: UUID) -> InventionJob:
    session.expire_all()
    job: InventionJob | None = await session.get(InventionJob, job_id)
    assert job is not None
    return job


async def reload_generation_job(session: AsyncSession, job_id: UUID) -> GenerationJob:
    """``_reload`` for the shared ``generation_job`` table (RFC 0010 S3).

    The one home for a ``GenerationJob`` reload, so the persona suites do not
    each grow a private copy the way ``test_backfill_service.py``'s ``_reload``
    and this module's invention ``_reload`` did.
    """
    session.expire_all()
    job: GenerationJob | None = await session.get(GenerationJob, job_id)
    assert job is not None
    return job


async def generation_jobs_for(session: AsyncSession, world: str) -> list[GenerationJob]:
    """Every ``generation_job`` row of one world, re-read from the table, in subject order."""
    result = await session.execute(
        select(GenerationJob)
        .where(col(GenerationJob.world) == world)
        .order_by(col(GenerationJob.subject))
        .execution_options(populate_existing=True)
    )
    return list(result.scalars().all())


async def insert_raw_generation_job(
    session: AsyncSession, *, kind: str, world: str, subject: str, status: str = "queued"
) -> UUID:
    """A ``generation_job`` row written raw, so its ``kind`` can be one ``GenerationJobKind`` does not define (#597).

    Raw SQL is the only way to store a value the enum cannot encode. Such a row
    cannot be read back as an entity: ``generation_jobs_for`` (and any entity
    read) raises ``LookupError`` on it, so seed it in a world no entity read
    asks about and read it only through ``raw_generation_job_row``.
    """
    result = await session.execute(
        text(
            "INSERT INTO generation_job (kind, world, subject, status, attempts)"
            " VALUES (:kind, :world, :subject, :status, 0) RETURNING id"
        ),
        {"kind": kind, "world": world, "subject": subject, "status": status},
    )
    job_id: UUID = result.scalar_one()
    await session.commit()
    return job_id


async def raw_generation_job_row(session: AsyncSession, job_id: UUID) -> str:
    """One ``generation_job`` row as its whole-row text image, never decoded as an entity.

    Comparing the image before and after is how a test proves a row was left
    untouched: every column is in it, and ``updated_at`` alone has no
    ``onupdate`` to prove anything.
    """
    result = await session.execute(text("SELECT g::text FROM generation_job AS g WHERE g.id = :id"), {"id": job_id})
    row: str = result.scalar_one()
    return row


def jobs_of_kind(jobs: list[GenerationJob], kind: GenerationJobKind) -> list[GenerationJob]:
    """The rows of one kind among a world's shared generation-job rows, in the order given.

    ``generation_jobs_for`` returns every kind: a rotation-one touched floor has
    a ``floor_name`` row beside its persona rows, and a turn an ``account`` row.
    """
    return [job for job in jobs if job.kind == kind]


async def generation_jobs_of_kind(session: AsyncSession, world: str, kind: GenerationJobKind) -> list[GenerationJob]:
    """One world's generation-job rows of one kind, re-read from the table, in subject order.

    ``generation_jobs_for`` and ``jobs_of_kind`` in one call: the turn's two
    kinds (``account``, ``rotation``) are asked for this way by every suite
    that turns a wheel.
    """
    return jobs_of_kind(await generation_jobs_for(session, world), kind)


def floor_name_jobs(jobs: list[GenerationJob]) -> list[GenerationJob]:
    """Return the floor-name jobs from a world's shared generation-job rows."""
    return jobs_of_kind(jobs, GenerationJobKind.FLOOR_NAME)


class GatedClient:
    """A model client whose one reply waits on a gate the test opens.

    ``StubClient`` answers at once, so it cannot hold a call open while a test
    does something else. This one sets ``entered`` when a call arrives and then
    waits until ``release()``: the hanging client a bound test leaves closed,
    and the gate a concurrency test opens once it has raced the call.

    ``label`` and ``arrivals`` record the order calls reached the model: when a
    shared ``arrivals`` list is given, each call appends this client's
    ``label`` to it, so a priority test can read who was admitted first.
    """

    def __init__(self, reply: str, *, label: str = "", arrivals: list[str] | None = None) -> None:
        self._reply = reply
        self._gate = asyncio.Event()
        self._label = label
        self._arrivals = arrivals
        self.entered = asyncio.Event()
        self.calls = 0

    async def complete(self, _prompt: str) -> str:
        self.calls += 1
        if self._arrivals is not None:
            self._arrivals.append(self._label)
        self.entered.set()
        await self._gate.wait()
        return self._reply

    def release(self) -> None:
        self._gate.set()


class UsageLoggingClient(StubClient):
    """A stub that logs one ``model_completion_usage`` record per call, as ``LiveModelClient`` does.

    It stands in for the live client only where a test needs several calls in
    flight at once, each with its own record: the real record's keys are
    pinned by driving ``LiveModelClient`` through ``ScriptedPost``. When
    ``usage`` is not given, call ``i`` logs ``completion_tokens == i``; with no
    script, call ``i`` replies with a skill named ``Offer i``.

    ``hold``, when given, is awaited after the record is logged, so every
    admitted call parks until the test sets it; ``logged`` is set by the first
    record. ``in_flight`` and ``max_in_flight`` count calls inside
    ``complete`` the way ``test_invention_service._ConcurrencyProbe`` counts
    its peak, so a test can read how many calls a slot gate admitted.
    """

    def __init__(
        self,
        *script: str | Exception,
        finish_reason: str | None = "stop",
        usage: dict[str, int] | None = None,
        hold: asyncio.Event | None = None,
    ) -> None:
        super().__init__(*script)
        self._finish_reason = finish_reason
        self._usage = usage
        self._hold = hold
        self.logged = asyncio.Event()
        self.in_flight = 0
        self.max_in_flight = 0

    async def complete(self, _prompt: str) -> str:
        self.calls += 1
        call = self.calls
        self.in_flight += 1
        self.max_in_flight = max(self.max_in_flight, self.in_flight)
        try:
            logging.getLogger(evaluation.USAGE_LOGGER_NAME).info(
                evaluation.USAGE_RECORD,
                extra={
                    "usage": self._usage or {"prompt_tokens": 1, "completion_tokens": call},
                    "finish_reason": self._finish_reason,
                },
            )
            self.logged.set()
            if self._hold is not None:
                await self._hold.wait()
            return self._reply(call)
        finally:
            self.in_flight -= 1

    def _reply(self, call: int) -> str:
        if not self._script:
            return valid_response(name=f"Offer {call}")
        step = self._script[min(call - 1, len(self._script) - 1)]
        if isinstance(step, Exception):
            raise step
        return step


@contextlib.contextmanager
def attached_usage() -> Iterator[evaluation.Usage]:
    """``evaluation.attach_usage()`` for one test, detached afterwards whatever happens."""
    usage = evaluation.attach_usage()
    try:
        yield usage
    finally:
        usage.detach()


class FakeClock:
    """A monotonic clock a test advances by hand, for code that takes ``clock=``.

    The slot gate's aging window is measured on the wall clock (D-WALL); a real
    clock would make a test of it either sleep for the window or race a loaded
    runner, so the gate takes a clock and the tests hand it this one.

    ``reads`` counts how many times the code under test consulted the clock, so
    a test can wait for a polling loop to have observed an advance.
    """

    def __init__(self) -> None:
        self.now: float = 0.0
        self.reads: int = 0

    def __call__(self) -> float:
        self.reads += 1
        return self.now

    def advance(self, seconds: float) -> None:
        self.now += seconds


async def _wait_until(predicate: Callable[[], bool], timeout: float = 10.0) -> None:
    """Spin until ``predicate`` holds, failing the test after ``timeout`` seconds."""
    async with asyncio.timeout(timeout):
        while not predicate():
            await asyncio.sleep(0.01)


def write_recorded_response(directory: Path, prompt: str, response: str) -> Path:
    """Write the capture ``RecordedModelClient`` reads for ``prompt``: ``{prompt_key}.json`` holding ``response``.

    A test-time fixture, never a committed capture: the prompt is built by the
    test from the same builder the service calls, so the recorded client serves
    the call without anyone claiming a model said it.
    """
    path = directory / f"{prompt_key(prompt)}.json"
    path.write_text(json.dumps({"response": response}), encoding="utf-8")
    return path


SNAPSHOT_FLAVOR = "The descent is a stack of stone floors. Light comes from lamps someone else lit."
"""The fixed ``world_flavor`` every dated prompt snapshot under ``fixtures/floor_gen/`` was built with.

Passed explicitly by each snapshot test, so nothing read from settings reaches a pin.
"""

SYSTEM_MARKER = "=== system ===\n"
USER_MARKER = "\n=== user ===\n"
FORMAT_SENTENCE_START = 'Return exactly one JSON object with one key, "text"'
"""How a one-key ``text`` prompt's format sentence opens: the persona, replacement, taunt and floor-name prompts'."""
ROTATION_FORMAT_SENTENCE_START = 'Return exactly one JSON object with one key, "moves"'
"""How the rotation prompt's format sentence opens (RFC 0010 A5): one key, ``moves``, not ``text``."""


def read_prompt_snapshot(path: Path) -> tuple[str, str]:
    """A whole-string prompt snapshot's system and user blocks.

    The snapshots under ``fixtures/floor_gen/`` are header-commented records of
    a prompt built for a fixed input: ``# `` header lines are dropped, the
    system block follows ``SYSTEM_MARKER``, the user block follows
    ``USER_MARKER``, and the file's trailing newline is not part of the prompt.
    One reader for every such snapshot, so no suite keeps a private splitter.
    """
    lines = path.read_text(encoding="utf-8").splitlines(keepends=True)
    body = "".join(line for line in lines if not line.startswith("# "))
    assert body.startswith(SYSTEM_MARKER)
    system, user = body.removeprefix(SYSTEM_MARKER).split(USER_MARKER, 1)
    return system, user.removesuffix("\n")


def prompt_system_and_user(prompt: str) -> tuple[str, str]:
    """A built chat prompt's system and user message contents, asserting it carries exactly those two."""
    messages = prompt_messages(prompt)
    assert [message["role"] for message in messages] == ["system", "user"]
    return messages[0]["content"], messages[1]["content"]


async def model_calls_for(session: AsyncSession, job_id: UUID) -> list[ModelCall]:
    """Every provenance row naming one job, in attempt order, whichever job table it names.

    Matches every job column rather than taking the caller's word for which
    one applies: the suites that assert on these rows are exactly the ones that
    would still pass if a call were recorded against the wrong column. A row
    found under the wrong name is then a visible assertion failure on ``kind``
    rather than an empty list that reads as "nothing was recorded".

    No ``expire_all`` here, unlike ``_reload``: the rows were written by another
    session entirely and have never been in this one's identity map, and
    expiring would detach a job a caller is still holding.
    """
    result = await session.execute(
        select(ModelCall)
        .where(
            or_(
                col(ModelCall.job_id) == job_id,
                col(ModelCall.backfill_job_id) == job_id,
                col(ModelCall.mining_job_id) == job_id,
                col(ModelCall.taunt_job_id) == job_id,
                col(ModelCall.generation_job_id) == job_id,
            )
        )
        .order_by(col(ModelCall.attempt))
    )
    return list(result.scalars().all())


async def aux_transition_rows(session: AsyncSession, job_id: UUID) -> list[ActivityLog]:
    """Every ``aux_job_transition`` audit naming one backfill, mining or taunt job (#873)."""
    result = await session.execute(
        select(ActivityLog).where(
            col(ActivityLog.resource_type) == service.AUX_JOB_TRANSITION_RESOURCE,
            col(ActivityLog.resource_id) == job_id,
        )
    )
    return list(result.scalars().all())


async def assert_one_aux_bound_audit(
    session: AsyncSession, job_id: UUID, *, kind: ModelCallKind, service_account: str
) -> None:
    """The bound-triggered failure wrote exactly one audit, naming the transition, bound and attempt."""
    (audit,) = await aux_transition_rows(session, job_id)
    assert audit.action == ActivityAction.UPDATE
    details = audit.details
    assert details["job_id"] == str(job_id)
    assert details["kind"] == kind.value
    assert (details["prior_status"], details["next_status"]) == ("running", "failed")
    assert details["bound_name"] == AUX_JOB_BOUND_ERROR_KEY
    assert details["bound_s"] == HELD_BOUND_S
    assert details["attempt"] == 1
    assert details["service_account"] == service_account
    assert details["timestamp"]


async def _run_one(session: AsyncSession, **crossing_overrides: object) -> UUID:
    job_id = await service.enqueue(session, make_crossing(**crossing_overrides))
    await service.drain_jobs()
    return job_id


class _Client(Protocol):
    async def complete(self, prompt: str, /) -> str: ...


def _serve[ClientT: _Client](monkeypatch: pytest.MonkeyPatch, client: ClientT) -> ClientT:
    monkeypatch.setattr(service, "default_model_client", lambda *_a, **_kw: client)
    return client


def _record_sleeps(monkeypatch: pytest.MonkeyPatch) -> list[float]:
    """Replace the service's backoff with one that records what it was asked to wait.

    Distinct from the integration suite's ``no_backoff`` fixture, which is a
    no-op ``instant()``: a test that asserts *which* backoffs ran -- or that
    none did, as the malformed round requires -- needs the list, not the
    silence.
    """
    waited: list[float] = []

    async def recording_sleep(seconds: float) -> None:
        waited.append(seconds)

    monkeypatch.setattr(service, "SLEEP", recording_sleep)
    return waited


MINING_WORLD = "mining-world"

GATE_TIMEOUT_S = 10.0
"""How long a test waits for a parked call to be entered before failing, not a bound under test."""

DRAIN_TIMEOUT_S = 5.0
"""How long a test waits for ``drain_jobs`` to see a job end before failing, not a bound under test."""

HELD_BOUND_S = 0.3
"""The explicit bound the held-call tests set: short enough to wait out, long enough to be unmistakable."""

QUEUED_BOUND_S = 1.0
"""The queued-wait guard's bound. It covers the provenance DB write, so 0.3 s can expire under load."""

JUDGE_HOLD_TIMEOUT_S = 30.0
"""The backstop on ``hold_judge``'s wait, so a failed test cannot park an executor thread forever."""


async def release_and_drain(clients: Sequence[GatedClient], *drains: Callable[[], Awaitable[None]]) -> None:
    """Open every gate and let the jobs finish; cancel what a failed test left hung so no task outlives it.

    ``drains`` are the services' own ``drain_jobs`` (each keeps its own task
    set). Past ``DRAIN_TIMEOUT_S`` the ``wait_for`` cancel runs down through
    ``gather`` into every drain's job tasks, and each drain is awaited once more
    so the cancelled tasks have ended before the test returns.
    """
    for client in clients:
        client.release()
    try:
        await asyncio.wait_for(asyncio.gather(*(drain() for drain in drains)), DRAIN_TIMEOUT_S)
    except TimeoutError:
        for drain in drains:
            await drain()


async def assert_both_slots_are_free() -> None:
    """Take both shared slots through the public API: this hangs, and so times out, if either leaked."""
    semaphore = service.model_call_semaphore()
    async with asyncio.timeout(2), semaphore.slot(), semaphore.slot():
        pass
    assert semaphore.waiting == 0


@contextlib.asynccontextmanager
async def hold_both_slots() -> AsyncIterator[None]:
    """Hold both shared model-call slots for the body, so a job started inside it queues behind a full cap."""
    semaphore = service.model_call_semaphore()
    async with semaphore.slot(), semaphore.slot():
        yield


async def _settle() -> None:
    await mining_service.drain_jobs()
    await service.drain_jobs()
    await offer_service.drain_offers()


def _serve_mining(monkeypatch: pytest.MonkeyPatch, arrivals: list[str], count: int) -> list[GatedClient]:
    """One parked client per mining job, handed out in enqueue order and labelled ``mining-1``, ``mining-2``, ..."""
    clients = [GatedClient(mining_response(), label=f"mining-{n}", arrivals=arrivals) for n in range(1, count + 1)]
    queue = iter(clients)
    monkeypatch.setattr(mining_service, "default_model_client", lambda: next(queue))
    return clients


async def _park_mining(session: AsyncSession, client: GatedClient, actor: str) -> None:
    """Enqueue one mining job and wait until it is inside its model call, holding a slot."""
    await mining_service.enqueue(session, actor, MINING_WORLD, mining_events())
    await asyncio.wait_for(client.entered.wait(), timeout=GATE_TIMEOUT_S)


async def park_two_slots(
    session: AsyncSession, clients: Sequence[GatedClient], actor_factory: Callable[[], str]
) -> None:
    """Hold both shared model-call slots with a mining job parked inside its call, one per leading client.

    ``clients`` comes from ``_serve_mining``; any past the first
    ``MAX_INVENTION_JOBS_IN_FLIGHT`` are left for the caller to queue behind them.
    """
    for client in clients[: service.MAX_INVENTION_JOBS_IN_FLIGHT]:
        await _park_mining(session, client, actor_factory())


async def _release_all(clients: Sequence[GatedClient]) -> None:
    for client in clients:
        client.release()
    await _settle()


def hold_judge(monkeypatch: pytest.MonkeyPatch) -> threading.Event:
    """Park every judging step until the returned event is set, then judge as usual.

    The judge runs in ``asyncio.to_thread``, so the wait is a thread's and the
    event is a ``threading.Event``: a candidate held here has had its model
    answer and is being validated. Set the event in a ``finally``, so no
    executor thread outlives the test; ``JUDGE_HOLD_TIMEOUT_S`` is only the
    backstop for a test that failed before it could.
    """
    gate = threading.Event()
    judge = service._judge

    def held(
        raw: str,
        crossing: MotifCrossing,
        prompt_hash: str,
        ancestry: service._Ancestry,
        taught_by: str | None = None,
    ) -> service._Outcome:
        gate.wait(timeout=JUDGE_HOLD_TIMEOUT_S)
        return judge(raw, crossing, prompt_hash, ancestry, taught_by)

    monkeypatch.setattr(service, "_judge", held)
    return gate
