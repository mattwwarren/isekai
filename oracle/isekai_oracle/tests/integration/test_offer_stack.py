"""A delivered offer's candidates are priced as an armed stack after the offer is ready (RFC 0016 A1).

The stack sim is awaited inside the collection after ``mark_offer_ready``: the
offer's own ready-time is unchanged, the verdict is recorded on four nullable ``invention_job`` columns,
and nothing about it can refuse, retire or demote a candidate. D-LLM: no test
reaches a model; ``check.check_stack`` is real where a row's numbers are
asserted and replaced by a spy everywhere else.
"""

from __future__ import annotations

import asyncio
import gc
import logging
import threading
import time
from collections.abc import Callable, Sequence
from typing import Any, cast
from uuid import UUID

import pytest
from sqlalchemy import Update, update
from sqlalchemy.ext.asyncio import AsyncSession, async_sessionmaker
from sqlmodel import col

from isekai_oracle.balance import check
from isekai_oracle.contract.skill import Skill
from isekai_oracle.core.config import settings
from isekai_oracle.invention import dominance, stack
from isekai_oracle.invention import service as invention_service
from isekai_oracle.models.invention_job import InventionJob, JobStatus
from isekai_oracle.motifs.tracker import MotifCrossing
from isekai_oracle.services import link_service, offer_service, skill_service
from isekai_oracle.tests.helpers.effects import make_simple
from isekai_oracle.tests.helpers.invention import StubClient, _serve, _settle, _wait_until, valid_response, verdict
from isekai_oracle.tests.helpers.logs import capture_logs, logged_events, logged_named
from isekai_oracle.tests.integration.support.offers import (
    _delivered,
    _jobs,
    _land_after,
    _offered_fields,
    _seed_candidate,
)
from isekai_oracle.tests.integration.support.skills import GrantSkillFactory

DODGE_THEN_STRIKE = "dodge_then_strike"
PARRY_THEN_STRIKE = "parry_then_strike"
SEEDED_DELTA = 0.01
THREAD_WAIT_S = 10.0

pytestmark = pytest.mark.usefixtures("stack_pricing_on")


@pytest.fixture(autouse=True)
def accept_every_skill(monkeypatch: pytest.MonkeyPatch) -> None:
    """The per-skill gate is not what is under test, and it must stay what it was."""
    monkeypatch.setattr(check, "check_balance", lambda *_a, **_k: verdict(check.ACCEPTED, SEEDED_DELTA))


class StackSpy:
    """A stand-in for ``check.check_stack``, called from the sim's worker thread.

    Records every call, how many ran at once, and (when ``block``) parks each
    call until ``release`` is set, so a test can look at the world while a
    stack is still being priced.
    """

    def __init__(self, *, block: bool = False, hold_s: float = 0.0, code: str = check.ACCEPTED) -> None:
        self.block = block
        self.hold_s = hold_s
        self.code = code
        self.entered = threading.Event()
        self.release = threading.Event()
        self._lock = threading.Lock()
        self.calls: list[tuple[Skill, tuple[Skill, ...]]] = []
        self.active = 0
        self.peak = 0

    def __call__(self, candidate: Skill, held: Sequence[Skill], _crossing: MotifCrossing) -> check.StackVerdict:
        with self._lock:
            self.calls.append((candidate, tuple(held)))
            self.active += 1
            self.peak = max(self.peak, self.active)
        self.entered.set()
        try:
            if self.block:
                assert self.release.wait(timeout=THREAD_WAIT_S)
            time.sleep(self.hold_s)
        finally:
            with self._lock:
                self.active -= 1
        return check.StackVerdict(verdict=verdict(self.code, 0.2, unmodeled_fields=("terrain",)), size=len(held) + 1)

    def held_ids(self) -> list[set[str]]:
        return [{skill.id for skill in held} for _, held in self.calls]


def _spy(
    monkeypatch: pytest.MonkeyPatch, *, block: bool = False, hold_s: float = 0.0, code: str = check.ACCEPTED
) -> StackSpy:
    spy = StackSpy(block=block, hold_s=hold_s, code=code)
    monkeypatch.setattr(check, "check_stack", spy)
    return spy


async def _seed_offered(
    session: AsyncSession, actor: str, offer_id: str, motif_id: str, skill_id: str, **overrides: object
) -> UUID:
    """An ``offered`` candidate with a real tier-1 crossing, a distinct skill id and an accepted per-skill verdict.

    ``overrides`` replace a column outright (a ``parent_skill_id``, a malformed ``crossing_json``).
    """
    crossing = MotifCrossing(
        actor=actor, motif_id=motif_id, score=9.0, difficulty_tier=1, event_ids=("event:seed",), offer_id=offer_id
    )
    columns: dict[str, Any] = {
        "actor": actor,
        "motif_id": motif_id,
        "offer_id": offer_id,
        "status": JobStatus.OFFERED,
        "balance_code": check.ACCEPTED,
        "balance_delta": SEEDED_DELTA,
        "crossing_json": invention_service.crossing_to_json(crossing),
        **_offered_fields(skill_id),
        **overrides,
    }
    job = InventionJob(**columns)
    session.add(job)
    await session.commit()
    return job.id


async def _ask(session: AsyncSession, actor: str, offer_id: str, *, level: int = 6) -> None:
    await offer_service.request_offer(session, actor=actor, level=level, offer_id=offer_id, prefetch=False)


async def _only_job(session: AsyncSession, actor: str) -> InventionJob:
    (job,) = await _jobs(session, actor)
    return job


def _unpriced(job: InventionJob) -> bool:
    return (job.stack_code, job.stack_delta, job.stack_size, job.stack_unmodeled) == (None, None, None, None)


async def _drain_during_pricing(spy: StackSpy, *, times_out: bool) -> None:
    """Run main's ``drain_offers`` while a stack is blocked in the sim, from either end.

    ``times_out`` is the lifespan's ``wait_for`` path: the drain is cancelled while the sim is still
    blocked, the cancel reaches the collection at its ``to_thread`` await at once, and the worker thread
    is not interrupted. The caller releases it afterwards. Otherwise the drain waits, and pricing is
    part of what it waits for.
    """
    if times_out:
        with pytest.raises(TimeoutError):
            await asyncio.wait_for(offer_service.drain_offers(), 0.3)
        await asyncio.sleep(0)
        return
    drain = asyncio.create_task(offer_service.drain_offers())
    await asyncio.sleep(0.2)
    assert not drain.done()
    spy.release.set()
    await asyncio.wait_for(drain, THREAD_WAIT_S)


def _recording_record(monkeypatch: pytest.MonkeyPatch) -> list[UUID]:
    """Wrap ``stack._record`` so every write attempt is listed by job id, then runs the real write."""
    writes: list[UUID] = []
    real_record = stack._record

    async def record(job: InventionJob, priced: check.StackVerdict) -> bool:
        writes.append(job.id)
        return await real_record(job, priced)

    monkeypatch.setattr(stack, "_record", record)
    return writes


def _pause_pricing_commit(
    monkeypatch: pytest.MonkeyPatch, *, commit_first: bool
) -> tuple[asyncio.Event, asyncio.Event]:
    """Park the stack write at commit, optionally after the real transaction has persisted."""
    paused = asyncio.Event()
    release = asyncio.Event()
    write_sessions: set[AsyncSession] = set()
    real_execute = AsyncSession.execute
    real_commit = AsyncSession.commit

    async def tracked_execute(self: AsyncSession, statement: object, *args: object, **kwargs: object) -> object:
        result = await cast(Any, real_execute)(self, statement, *args, **kwargs)
        if isinstance(statement, Update) and statement.table.name == "invention_job":
            write_sessions.add(self)
        return result

    async def parked_commit(self: AsyncSession) -> None:
        if self not in write_sessions:
            await real_commit(self)
            return
        write_sessions.remove(self)
        if commit_first:
            await real_commit(self)
        paused.set()
        await release.wait()
        if not commit_first:
            await real_commit(self)

    monkeypatch.setattr(AsyncSession, "execute", tracked_execute)
    monkeypatch.setattr(AsyncSession, "commit", parked_commit)
    return paused, release


class TestThePricedRow:
    @pytest.mark.parametrize(("level", "size"), [(1, 2), (6, 3)], ids=["cap-2", "cap-3"])
    @pytest.mark.asyncio
    async def test_an_offered_candidate_carries_the_stack_verdict_and_its_per_skill_verdict_is_untouched(
        self,
        session: AsyncSession,
        actor_factory: Callable[[], str],
        grant_skill: GrantSkillFactory,
        level: int,
        size: int,
    ) -> None:
        actor = actor_factory()
        await grant_skill(actor, id="skill:held-a", effects=[make_simple(value=1.1)])
        await grant_skill(actor, id="skill:held-b", effects=[make_simple(value=1.3)])
        await _seed_offered(session, actor, "offer:priced", DODGE_THEN_STRIKE, "skill:cand")

        with capture_logs(stack.LOGGER, logging.INFO) as records:
            await _ask(session, actor, "offer:priced", level=level)
            await offer_service.drain_offers()

        job = await _only_job(session, actor)
        assert job.stack_size == size
        assert job.stack_code in {check.ACCEPTED, check.DOMINANT, check.HARMFUL}
        assert job.stack_delta is not None
        assert job.stack_unmodeled is False
        assert (job.balance_code, job.balance_delta) == (check.ACCEPTED, SEEDED_DELTA)
        (priced,) = logged_named(records, "offer_stack_priced")
        assert priced.__dict__["offer_id"] == "offer:priced"
        assert priced.__dict__["job_id"] == str(job.id)
        assert (priced.__dict__["level"], priced.__dict__["cap"]) == (level, size)
        assert priced.__dict__["stack_size"] == size
        assert priced.__dict__["stack_code"] == job.stack_code
        assert priced.__dict__["balance_code"] == check.ACCEPTED
        assert priced.__dict__["unmodeled_fields"] == ()

    @pytest.mark.asyncio
    async def test_the_unmodeled_names_ride_the_row_and_the_log(
        self, session: AsyncSession, actor_factory: Callable[[], str], monkeypatch: pytest.MonkeyPatch
    ) -> None:
        actor = actor_factory()
        _spy(monkeypatch)
        await _seed_offered(session, actor, "offer:unmodeled", DODGE_THEN_STRIKE, "skill:cand")

        with capture_logs(stack.LOGGER, logging.INFO) as records:
            await _ask(session, actor, "offer:unmodeled")
            await offer_service.drain_offers()

        job = await _only_job(session, actor)
        assert (job.stack_code, job.stack_delta, job.stack_size, job.stack_unmodeled) == (check.ACCEPTED, 0.2, 1, True)
        (priced,) = logged_named(records, "offer_stack_priced")
        assert priced.__dict__["unmodeled_fields"] == ("terrain",)
        assert priced.__dict__["stack_unmodeled"] is True


class TestOrderingAndLatency:
    @pytest.mark.asyncio
    async def test_the_offer_is_ready_while_its_stack_is_still_being_priced(
        self, session: AsyncSession, actor_factory: Callable[[], str], monkeypatch: pytest.MonkeyPatch
    ) -> None:
        actor = actor_factory()
        spy = _spy(monkeypatch, block=True)
        await _seed_offered(session, actor, "offer:slow", DODGE_THEN_STRIKE, "skill:cand")

        try:
            await _ask(session, actor, "offer:slow")
            await _wait_until(spy.entered.is_set, THREAD_WAIT_S)
            (ready,) = _delivered(actor)
            assert ready.offer_id == "offer:slow"
            assert [skill.id for skill in ready.candidates] == ["skill:cand"]
            assert not offer_service._COLLECTING["offer:slow"].done()
            assert "offer:slow" not in offer_service._FLIGHTS
            assert await offer_service.offer_statuses([actor]) == []
            job = await _only_job(session, actor)
            assert job.status is JobStatus.OFFERED
            assert _unpriced(job)
        finally:
            spy.release.set()
        await offer_service.drain_offers()

        assert (await _only_job(session, actor)).stack_size == 1
        assert offer_service._COLLECTING == {}

    @pytest.mark.asyncio
    async def test_the_offer_is_marked_ready_before_the_stack_starts(
        self, session: AsyncSession, actor_factory: Callable[[], str], monkeypatch: pytest.MonkeyPatch
    ) -> None:
        actor = actor_factory()
        order: list[str] = []
        real_mark = link_service.mark_offer_ready
        spy = _spy(monkeypatch)

        def mark(
            offer_id: str,
            candidates: Sequence[Skill],
            *,
            actor: str,
            exhausted: bool,
            entries: link_service.OfferEntries = link_service.NO_OFFER_ENTRIES,
        ) -> None:
            order.append("ready")
            real_mark(offer_id, candidates, actor=actor, exhausted=exhausted, entries=entries)

        def priced(candidate: Skill, held: Sequence[Skill], crossing: MotifCrossing) -> check.StackVerdict:
            order.append("stack")
            return spy(candidate, held, crossing)

        monkeypatch.setattr(link_service, "mark_offer_ready", mark)
        monkeypatch.setattr(check, "check_stack", priced)
        await _seed_offered(session, actor, "offer:order", DODGE_THEN_STRIKE, "skill:cand")

        await _ask(session, actor, "offer:order")
        await offer_service.drain_offers()

        assert order == ["ready", "stack"]


class TestItNeverRefuses:
    @pytest.mark.parametrize("gate", ["enforce", "record"])
    @pytest.mark.asyncio
    async def test_a_dominant_stack_leaves_the_candidate_offered_and_delivered(
        self,
        session: AsyncSession,
        actor_factory: Callable[[], str],
        monkeypatch: pytest.MonkeyPatch,
        gate: str,
    ) -> None:
        monkeypatch.setattr(settings, "balance_gate", gate)
        actor = actor_factory()
        _spy(monkeypatch, code=check.DOMINANT)
        await _seed_offered(session, actor, "offer:dominant", DODGE_THEN_STRIKE, "skill:cand")

        await _ask(session, actor, "offer:dominant")
        await offer_service.drain_offers()

        (ready,) = _delivered(actor)
        assert [skill.id for skill in ready.candidates] == ["skill:cand"]
        job = await _only_job(session, actor)
        assert (job.status, job.stack_code) == (JobStatus.OFFERED, check.DOMINANT)
        assert (job.balance_code, job.balance_delta) == (check.ACCEPTED, SEEDED_DELTA)
        assert await dominance.suppressed_keys(session, {(DODGE_THEN_STRIKE, 1)}) == set()


class TestOnlyOfferCandidatesArePriced:
    @pytest.mark.asyncio
    async def test_a_crossing_grant_is_never_priced(
        self, session: AsyncSession, actor_factory: Callable[[], str], monkeypatch: pytest.MonkeyPatch
    ) -> None:
        actor = actor_factory()
        spy = _spy(monkeypatch)
        _serve(monkeypatch, StubClient(valid_response()))
        crossing = MotifCrossing(
            actor=actor, motif_id=DODGE_THEN_STRIKE, score=9.0, difficulty_tier=1, event_ids=("event:grant",)
        )

        await invention_service.enqueue(session, crossing)
        await _settle()

        job = await _only_job(session, actor)
        assert job.status is JobStatus.GRANTED
        assert _unpriced(job)
        assert spy.calls == []

    @pytest.mark.asyncio
    async def test_an_offer_with_no_candidate_rows_starts_no_pricing_task(
        self, session: AsyncSession, actor_factory: Callable[[], str], monkeypatch: pytest.MonkeyPatch
    ) -> None:
        actor = actor_factory()
        started: list[str] = []

        async def price(actor: str, *_rest: object) -> None:
            started.append(actor)

        monkeypatch.setattr(stack, "price_offer_stacks", price)
        _serve(monkeypatch, StubClient(valid_response()))

        await _ask(session, actor, "offer:empty")
        await offer_service.drain_offers()

        assert [ready.exhausted for ready in _delivered(actor)] == [True]
        assert started == []
        assert offer_service._COLLECTING == {}

    @pytest.mark.asyncio
    async def test_a_candidate_demoted_at_the_deadline_is_not_priced(
        self, session: AsyncSession, actor_factory: Callable[[], str], monkeypatch: pytest.MonkeyPatch
    ) -> None:
        """Only an ``offered`` row is a target, even one that already carries a crossing and a skill."""
        monkeypatch.setattr(settings, "oracle_offer_deadline_s", 0.3)
        monkeypatch.setattr(offer_service, "OFFER_POLL_INTERVAL_S", 0.01)
        actor = actor_factory()
        spy = _spy(monkeypatch)
        await _seed_offered(session, actor, "offer:late", DODGE_THEN_STRIKE, "skill:ready")
        await _seed_offered(session, actor, "offer:late", PARRY_THEN_STRIKE, "skill:late", status=JobStatus.RUNNING)

        await _ask(session, actor, "offer:late")
        await offer_service.drain_offers()

        by_skill = {job.skill_id: job for job in await _jobs(session, actor)}
        assert by_skill["skill:late"].status is JobStatus.RUNNING
        assert _unpriced(by_skill["skill:late"])
        assert by_skill["skill:ready"].stack_size == 1
        assert [candidate.id for candidate, _ in spy.calls] == ["skill:ready"]

    @pytest.mark.asyncio
    async def test_a_row_with_no_crossing_is_filtered_before_a_task_starts(
        self, session: AsyncSession, actor_factory: Callable[[], str], monkeypatch: pytest.MonkeyPatch
    ) -> None:
        """A seeded ``running`` row flipped to ``offered`` carries the column's ``{}`` default: not an error."""
        monkeypatch.setattr(settings, "oracle_offer_deadline_s", 3.0)
        monkeypatch.setattr(offer_service, "OFFER_POLL_INTERVAL_S", 0.01)
        actor = actor_factory()
        spy = _spy(monkeypatch)
        await _seed_candidate(session, actor, "offer:bare", DODGE_THEN_STRIKE, JobStatus.RUNNING)

        with capture_logs(stack.LOGGER, logging.INFO) as records:
            landing = asyncio.create_task(_land_after("offer:bare", DODGE_THEN_STRIKE, after_s=0.1))
            await _ask(session, actor, "offer:bare")
            await offer_service.drain_offers()
            await landing

        job = await _only_job(session, actor)
        assert job.status is JobStatus.OFFERED
        assert _unpriced(job)
        assert spy.calls == []
        assert offer_service._COLLECTING == {}
        assert logged_events(records).isdisjoint({"offer_stack_failed", "offer_stack_priced", "offer_stack_lost"})


class TestIdempotence:
    @pytest.mark.asyncio
    async def test_a_repeat_request_after_the_first_finished_does_not_price_again(
        self, session: AsyncSession, actor_factory: Callable[[], str], monkeypatch: pytest.MonkeyPatch
    ) -> None:
        actor = actor_factory()
        spy = _spy(monkeypatch)
        await _seed_offered(session, actor, "offer:twice", DODGE_THEN_STRIKE, "skill:cand")

        await _ask(session, actor, "offer:twice")
        await offer_service.drain_offers()
        await _ask(session, actor, "offer:twice")
        await offer_service.drain_offers()

        assert len(spy.calls) == 1
        assert (await _only_job(session, actor)).stack_code == check.ACCEPTED

    @pytest.mark.asyncio
    async def test_the_update_never_overwrites_a_priced_row(
        self, session: AsyncSession, actor_factory: Callable[[], str], monkeypatch: pytest.MonkeyPatch
    ) -> None:
        """The ``stack_code IS NULL`` guard on the write is the backstop for a row priced while this one ran."""
        actor = actor_factory()
        spy = _spy(monkeypatch, block=True, code=check.DOMINANT)
        job_id = await _seed_offered(session, actor, "offer:raced", DODGE_THEN_STRIKE, "skill:cand")

        with capture_logs(stack.LOGGER, logging.INFO) as records:
            try:
                await _ask(session, actor, "offer:raced")
                await _wait_until(spy.entered.is_set, THREAD_WAIT_S)
                await session.execute(
                    update(InventionJob)
                    .where(col(InventionJob.id) == job_id)
                    .values(stack_code=check.HARMFUL, stack_delta=-0.5, stack_size=9, stack_unmodeled=False)
                )
                await session.commit()
            finally:
                spy.release.set()
            await offer_service.drain_offers()

        row = await _only_job(session, actor)
        assert (row.stack_code, row.stack_delta, row.stack_size) == (check.HARMFUL, -0.5, 9)
        assert "offer_stack_priced" not in logged_events(records)

    @pytest.mark.asyncio
    async def test_a_repeat_request_during_the_collection_joins_it_and_prices_once(
        self, session: AsyncSession, actor_factory: Callable[[], str], monkeypatch: pytest.MonkeyPatch
    ) -> None:
        actor = actor_factory()
        spy = _spy(monkeypatch, block=True)
        await _seed_offered(session, actor, "offer:dup", DODGE_THEN_STRIKE, "skill:cand")

        try:
            await _ask(session, actor, "offer:dup")
            await _wait_until(spy.entered.is_set, THREAD_WAIT_S)
            first = offer_service._COLLECTING["offer:dup"]

            await _ask(session, actor, "offer:dup")

            assert offer_service._COLLECTING["offer:dup"] is first
            assert len(spy.calls) == 1
            assert len(_delivered(actor)) == 1
        finally:
            spy.release.set()
        await offer_service.drain_offers()

        assert len(spy.calls) == 1
        assert offer_service._COLLECTING == {}


class TestFailureIsolation:
    @pytest.mark.asyncio
    async def test_a_raising_check_leaves_the_row_unpriced_and_the_offer_delivered(
        self, session: AsyncSession, actor_factory: Callable[[], str], monkeypatch: pytest.MonkeyPatch
    ) -> None:
        actor = actor_factory()

        def boom(*_a: object, **_k: object) -> check.StackVerdict:
            message = "the sim fell over"
            raise RuntimeError(message)

        monkeypatch.setattr(check, "check_stack", boom)
        await _seed_offered(session, actor, "offer:boom", DODGE_THEN_STRIKE, "skill:cand")

        with capture_logs(stack.LOGGER, logging.INFO) as records:
            await _ask(session, actor, "offer:boom")
            await offer_service.drain_offers()

        (ready,) = _delivered(actor)
        assert [skill.id for skill in ready.candidates] == ["skill:cand"]
        assert _unpriced(await _only_job(session, actor))
        (failed,) = logged_named(records, "offer_stack_failed")
        assert failed.__dict__["offer_id"] == "offer:boom"
        assert failed.__dict__["actor"] == actor
        assert "offer_stack_priced" not in logged_events(records)

    @pytest.mark.asyncio
    async def test_one_failing_candidate_does_not_cost_its_sibling_its_pricing(
        self, session: AsyncSession, actor_factory: Callable[[], str], monkeypatch: pytest.MonkeyPatch
    ) -> None:
        actor = actor_factory()
        real = check.check_stack

        def fails_for_one(candidate: Skill, held: Sequence[Skill], crossing: MotifCrossing) -> check.StackVerdict:
            if candidate.id == "skill:bad":
                message = "one candidate's sim fell over"
                raise RuntimeError(message)
            return real(candidate, held, crossing, n=40)

        monkeypatch.setattr(check, "check_stack", fails_for_one)
        await _seed_offered(session, actor, "offer:pair", DODGE_THEN_STRIKE, "skill:bad")
        await _seed_offered(session, actor, "offer:pair", PARRY_THEN_STRIKE, "skill:good")

        with capture_logs(stack.LOGGER, logging.INFO) as records:
            await _ask(session, actor, "offer:pair")
            await offer_service.drain_offers()

        by_skill = {job.skill_id: job for job in await _jobs(session, actor)}
        assert _unpriced(by_skill["skill:bad"])
        assert by_skill["skill:good"].stack_size == 1
        assert len(logged_named(records, "offer_stack_failed")) == 1
        assert len(logged_named(records, "offer_stack_priced")) == 1

    @pytest.mark.asyncio
    async def test_a_failed_held_skills_read_is_one_logged_failure_and_nothing_is_priced(
        self, session: AsyncSession, actor_factory: Callable[[], str], monkeypatch: pytest.MonkeyPatch
    ) -> None:
        actor = actor_factory()
        spy = _spy(monkeypatch)

        async def unreadable(_session: AsyncSession, _actor: str) -> list[Skill]:
            message = "the held read fell over"
            raise RuntimeError(message)

        monkeypatch.setattr(skill_service, "skills_for", unreadable)
        await _seed_offered(session, actor, "offer:noheld", DODGE_THEN_STRIKE, "skill:one")
        await _seed_offered(session, actor, "offer:noheld", PARRY_THEN_STRIKE, "skill:two")

        with capture_logs(stack.LOGGER, logging.INFO) as records:
            await _ask(session, actor, "offer:noheld")
            await offer_service.drain_offers()

        assert all(_unpriced(job) for job in await _jobs(session, actor))
        assert spy.calls == []
        (failed,) = logged_named(records, "offer_stack_failed")
        assert failed.__dict__["offer_id"] == "offer:noheld"
        assert len(_delivered(actor)) == 1

    @pytest.mark.asyncio
    async def test_a_malformed_crossing_is_a_logged_failure_not_a_crash(
        self, session: AsyncSession, actor_factory: Callable[[], str], monkeypatch: pytest.MonkeyPatch
    ) -> None:
        actor = actor_factory()
        spy = _spy(monkeypatch)
        await _seed_offered(
            session,
            actor,
            "offer:malformed",
            DODGE_THEN_STRIKE,
            "skill:cand",
            crossing_json={"actor": actor, "motif_id": DODGE_THEN_STRIKE},
        )

        with capture_logs(stack.LOGGER, logging.INFO) as records:
            await _ask(session, actor, "offer:malformed")
            await offer_service.drain_offers()

        assert _unpriced(await _only_job(session, actor))
        assert spy.calls == []
        assert len(logged_named(records, "offer_stack_failed")) == 1


class TestTheHeldSet:
    @pytest.mark.asyncio
    async def test_no_candidates_stack_contains_a_sibling_candidates_skill(
        self,
        session: AsyncSession,
        actor_factory: Callable[[], str],
        monkeypatch: pytest.MonkeyPatch,
        grant_skill: GrantSkillFactory,
    ) -> None:
        """A sibling picked in the meantime is granted, and so held, by the time the stack is read."""
        actor = actor_factory()
        spy = _spy(monkeypatch)
        await grant_skill(actor, id="skill:held")
        await grant_skill(actor, id="skill:sib-a")
        await _seed_offered(session, actor, "offer:sibs", DODGE_THEN_STRIKE, "skill:sib-a")
        await _seed_offered(session, actor, "offer:sibs", PARRY_THEN_STRIKE, "skill:sib-b")

        await _ask(session, actor, "offer:sibs", level=11)
        await offer_service.drain_offers()

        assert len(spy.calls) == 2
        assert spy.held_ids() == [{"skill:held"}, {"skill:held"}]

    @pytest.mark.asyncio
    async def test_the_jobs_parent_is_not_in_its_own_stack(
        self,
        session: AsyncSession,
        actor_factory: Callable[[], str],
        monkeypatch: pytest.MonkeyPatch,
        grant_skill: GrantSkillFactory,
    ) -> None:
        actor = actor_factory()
        spy = _spy(monkeypatch)
        await grant_skill(actor, id="skill:held")
        await grant_skill(actor, id="skill:parent")
        await _seed_offered(
            session, actor, "offer:parent", DODGE_THEN_STRIKE, "skill:cand", parent_skill_id="skill:parent"
        )

        await _ask(session, actor, "offer:parent", level=11)
        await offer_service.drain_offers()

        assert spy.held_ids() == [{"skill:held"}]


class TestSerialization:
    @pytest.mark.asyncio
    async def test_two_offers_never_run_a_stack_sim_at_the_same_time(
        self, session: AsyncSession, actor_factory: Callable[[], str], monkeypatch: pytest.MonkeyPatch
    ) -> None:
        actor, other = actor_factory(), actor_factory()
        spy = _spy(monkeypatch, hold_s=0.15)
        await _seed_offered(session, actor, "offer:one", DODGE_THEN_STRIKE, "skill:one")
        await _seed_offered(session, other, "offer:two", DODGE_THEN_STRIKE, "skill:two")

        await _ask(session, actor, "offer:one")
        await _ask(session, other, "offer:two")
        await offer_service.drain_offers()

        assert len(spy.calls) == 2
        assert spy.peak == 1


class TestLostToShutdown:
    @pytest.mark.asyncio
    async def test_cancelling_during_the_simulation_writes_no_row_and_leaves_no_task_running(
        self, session: AsyncSession, actor_factory: Callable[[], str], monkeypatch: pytest.MonkeyPatch
    ) -> None:
        actor = actor_factory()
        spy = _spy(monkeypatch, block=True)
        writes = _recording_record(monkeypatch)
        job_id = await _seed_offered(session, actor, "offer:lost", DODGE_THEN_STRIKE, "skill:cand")
        before = asyncio.all_tasks()

        try:
            with capture_logs(stack.LOGGER, logging.INFO) as records:
                await _ask(session, actor, "offer:lost")
                await _wait_until(spy.entered.is_set, THREAD_WAIT_S)
                task = offer_service._COLLECTING["offer:lost"]

                task.cancel()
                with pytest.raises(asyncio.CancelledError):
                    await task
                # Pin the R8 consequence before releasing: the cancel did not wait for the worker
                # thread, which is still inside the sim, and it freed the gate anyway.
                assert spy.active == 1
                assert not stack._stack_gate().locked()
        finally:
            spy.release.set()
        await _wait_until(lambda: spy.active == 0, THREAD_WAIT_S)
        await offer_service.drain_offers()
        await asyncio.sleep(0.1)

        assert task.cancelled()
        assert writes == []
        (lost,) = logged_named(records, "offer_stack_lost")
        assert lost.__dict__["offer_id"] == "offer:lost"
        assert lost.__dict__["actor"] == actor
        assert lost.__dict__["job_ids"] == [str(job_id)]
        assert not logged_named(records, "offer_stack_priced")
        assert not logged_named(records, "offer_stack_failed")
        assert _unpriced(await _only_job(session, actor))
        assert offer_service._COLLECTING == {}
        assert asyncio.all_tasks() - before == set()

    @pytest.mark.asyncio
    async def test_cancelled_failed_sim_is_logged_without_an_unhandled_worker_exception(
        self, session: AsyncSession, actor_factory: Callable[[], str], monkeypatch: pytest.MonkeyPatch
    ) -> None:
        actor = actor_factory()
        entered = threading.Event()
        release = threading.Event()

        def fail_after_release(*_args: object, **_kwargs: object) -> check.StackVerdict:
            entered.set()
            if not release.wait(timeout=THREAD_WAIT_S):
                message = "the sim worker did not release"
            else:
                message = "the sim fell over while cancellation was pending"
            raise RuntimeError(message)

        monkeypatch.setattr(check, "check_stack", fail_after_release)
        await _seed_offered(session, actor, "offer:cancelled-failure", DODGE_THEN_STRIKE, "skill:cand")
        unhandled: list[dict[str, Any]] = []
        loop = asyncio.get_running_loop()
        previous_handler = loop.get_exception_handler()

        def exception_handler(_loop: asyncio.AbstractEventLoop, context: dict[str, Any]) -> None:
            unhandled.append(context)

        loop.set_exception_handler(exception_handler)
        try:
            with capture_logs(stack.LOGGER, logging.INFO) as records:
                await _ask(session, actor, "offer:cancelled-failure")
                await _wait_until(entered.is_set, THREAD_WAIT_S)
                task = offer_service._COLLECTING["offer:cancelled-failure"]
                task.cancel()
                release.set()
                with pytest.raises(asyncio.CancelledError):
                    await task
                await offer_service.drain_offers()
                await asyncio.sleep(0)
                gc.collect()

            (lost,) = logged_named(records, "offer_stack_lost")
            assert lost.__dict__["offer_id"] == "offer:cancelled-failure"
            assert not any(context.get("message") == "Task exception was never retrieved" for context in unhandled)
        finally:
            loop.set_exception_handler(previous_handler)
            release.set()

    @pytest.mark.parametrize("commit_first", [False, True], ids=["before-commit", "after-commit"])
    @pytest.mark.asyncio
    async def test_cancelling_at_the_write_boundary_leaves_no_task_running(
        self,
        session: AsyncSession,
        session_maker: async_sessionmaker[AsyncSession],
        actor_factory: Callable[[], str],
        monkeypatch: pytest.MonkeyPatch,
        commit_first: bool,
    ) -> None:
        actor = actor_factory()
        offer_id = "offer:write"
        job_id = await _seed_offered(session, actor, offer_id, DODGE_THEN_STRIKE, "skill:cand")
        spy = _spy(monkeypatch)
        writes = _recording_record(monkeypatch)
        before = asyncio.all_tasks()

        with monkeypatch.context() as patched, capture_logs(stack.LOGGER, logging.INFO) as records:
            paused, release = _pause_pricing_commit(patched, commit_first=commit_first)
            try:
                await _ask(session, actor, offer_id)
                await _wait_until(paused.is_set, THREAD_WAIT_S)
                task = offer_service._COLLECTING[offer_id]
                task.cancel()
                with pytest.raises(asyncio.CancelledError):
                    await task
            finally:
                release.set()
                await offer_service.drain_offers()

        assert task.cancelled()
        assert writes == [job_id]
        (lost,) = logged_named(records, "offer_stack_lost")
        assert lost.__dict__["offer_id"] == offer_id
        assert lost.__dict__["job_ids"] == [str(job_id)]
        assert not logged_named(records, "offer_stack_priced")
        assert not logged_named(records, "offer_stack_failed")

        if commit_first:
            # A retry can re-collect the offer, but must skip the verdict already committed by the cancelled task.
            async with session_maker() as retry:
                await _ask(retry, actor, offer_id)
            assert offer_id in offer_service._COLLECTING
            await offer_service.drain_offers()
            assert writes == [job_id]
            assert len(spy.calls) == 1

        async with session_maker() as verification:
            job = await _only_job(verification, actor)
            assert job.status is JobStatus.OFFERED
            if commit_first:
                assert (job.stack_code, job.stack_delta, job.stack_size, job.stack_unmodeled) == (
                    check.ACCEPTED,
                    0.2,
                    1,
                    True,
                )
            else:
                assert _unpriced(job)
        assert offer_service._COLLECTING == {}
        assert asyncio.all_tasks() - before == set()

    @pytest.mark.parametrize("drain_times_out", [False, True], ids=["drain-waits", "drain-times-out"])
    @pytest.mark.asyncio
    async def test_shutdown_during_inline_stack_pricing_leaves_no_task_running_and_no_write_after_disposal(
        self,
        session: AsyncSession,
        actor_factory: Callable[[], str],
        monkeypatch: pytest.MonkeyPatch,
        drain_times_out: bool,
    ) -> None:
        """Pricing is part of the collection, so ``offer_service.drain_offers`` (unchanged) covers it.

        ``disposed`` and ``events`` stand in for the lifespan's ``engine.dispose()`` right after its
        drain; the real engine is shared by the session fixtures and is not disposed.
        """
        actor = actor_factory()
        spy = _spy(monkeypatch, block=True)
        job_id = await _seed_offered(session, actor, "offer:down", DODGE_THEN_STRIKE, "skill:cand")
        events: list[str] = []
        disposed = False
        real_record = stack._record

        async def record(job: InventionJob, priced: check.StackVerdict) -> bool:
            events.append("write")
            if disposed:
                message = "a stack write after the engine was disposed"
                raise AssertionError(message)
            return await real_record(job, priced)

        monkeypatch.setattr(stack, "_record", record)
        before = asyncio.all_tasks()

        with capture_logs(stack.LOGGER, logging.INFO) as records:
            try:
                await _ask(session, actor, "offer:down")
                await _wait_until(spy.entered.is_set, THREAD_WAIT_S)
                assert not offer_service._COLLECTING["offer:down"].done()
                (ready,) = _delivered(actor)
                assert [skill.id for skill in ready.candidates] == ["skill:cand"]
                job = await _only_job(session, actor)
                assert job.status is JobStatus.OFFERED
                assert _unpriced(job)

                await _drain_during_pricing(spy, times_out=drain_times_out)
                events.append("disposed")
                disposed = True
            finally:
                spy.release.set()
            await _wait_until(lambda: spy.active == 0, THREAD_WAIT_S)
            await asyncio.sleep(0.3)

        row = await _only_job(session, actor)
        assert offer_service._COLLECTING == {}
        assert asyncio.all_tasks() - before == set()
        if drain_times_out:
            assert "write" not in events
            assert (row.status, _unpriced(row)) == (JobStatus.OFFERED, True)
            (lost,) = logged_named(records, "offer_stack_lost")
            assert lost.__dict__["job_ids"] == [str(job_id)]
        else:
            assert events == ["write", "disposed"]
            assert row.stack_size == 1
