"""A delivered offer's candidates are priced as an armed stack after the offer is ready (RFC 0016 A1).

The stack sim is a post-ready detached task: the offer's own ready-time is
unchanged, the verdict is recorded on four nullable ``invention_job`` columns,
and nothing about it can refuse, retire or demote a candidate. D-LLM: no test
reaches a model; ``check.check_stack`` is real where a row's numbers are
asserted and replaced by a spy everywhere else.
"""

from __future__ import annotations

import asyncio
import logging
import threading
import time
from collections.abc import Callable, Sequence
from typing import Any
from uuid import UUID

import pytest
from sqlalchemy import update
from sqlalchemy.ext.asyncio import AsyncSession
from sqlmodel import col

from isekai_oracle.balance import check
from isekai_oracle.contract.skill import Skill
from isekai_oracle.core.config import settings
from isekai_oracle.invention import dominance, stack
from isekai_oracle.invention import service as invention_service
from isekai_oracle.models.invention_job import InventionJob, JobStatus
from isekai_oracle.motifs.tracker import MotifCrossing
from isekai_oracle.services import link_service, offer_service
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
            assert offer_service._COLLECTING == {}
            assert not offer_service._STACK_PRICING["offer:slow"].done()
            job = await _only_job(session, actor)
            assert job.status is JobStatus.OFFERED
            assert _unpriced(job)
        finally:
            spy.release.set()
        await offer_service.drain_offers()

        assert (await _only_job(session, actor)).stack_size == 1
        assert offer_service._COLLECTING == {}
        assert offer_service._STACK_PRICING == {}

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
        assert await dominance.suppressed_motifs(session, [DODGE_THEN_STRIKE]) == set()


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
        assert offer_service._STACK_PRICING == {}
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
    async def test_a_repeat_request_while_stack_pricing_is_running_prices_once(
        self, session: AsyncSession, actor_factory: Callable[[], str], monkeypatch: pytest.MonkeyPatch
    ) -> None:
        actor = actor_factory()
        spy = _spy(monkeypatch, block=True)
        await _seed_offered(session, actor, "offer:dup", DODGE_THEN_STRIKE, "skill:cand")

        try:
            await _ask(session, actor, "offer:dup")
            await _wait_until(spy.entered.is_set, THREAD_WAIT_S)
            first = offer_service._STACK_PRICING["offer:dup"]

            await _ask(session, actor, "offer:dup")

            assert offer_service._STACK_PRICING["offer:dup"] is first
            assert len(spy.calls) == 1
        finally:
            spy.release.set()
        await offer_service.drain_offers()

        assert len(spy.calls) == 1
        assert offer_service._COLLECTING == {}
        assert offer_service._STACK_PRICING == {}


class TestLostToShutdown:
    @pytest.mark.asyncio
    async def test_a_cancelled_pricing_logs_what_it_lost_and_is_not_swallowed(
        self, session: AsyncSession, actor_factory: Callable[[], str], monkeypatch: pytest.MonkeyPatch
    ) -> None:
        actor = actor_factory()
        spy = _spy(monkeypatch, block=True)
        job_id = await _seed_offered(session, actor, "offer:lost", DODGE_THEN_STRIKE, "skill:cand")

        try:
            with capture_logs(stack.LOGGER, logging.INFO) as records:
                await _ask(session, actor, "offer:lost")
                await _wait_until(spy.entered.is_set, THREAD_WAIT_S)
                task = offer_service._STACK_PRICING["offer:lost"]

                task.cancel()
                spy.release.set()
                with pytest.raises(asyncio.CancelledError):
                    await task
        finally:
            spy.release.set()
        await offer_service.drain_offers()

        assert task.cancelled()
        (lost,) = logged_named(records, "offer_stack_lost")
        assert lost.__dict__["offer_id"] == "offer:lost"
        assert lost.__dict__["actor"] == actor
        assert lost.__dict__["job_ids"] == [str(job_id)]
        assert _unpriced(await _only_job(session, actor))
        assert offer_service._COLLECTING == {}
        assert offer_service._STACK_PRICING == {}


class TestShutdownDrainHandoff:
    @pytest.mark.asyncio
    async def test_shutdown_settles_a_collection_after_it_hands_off_stack_pricing(self) -> None:
        """A collection that already spawned pricing cannot hold up its handoff."""
        collection_started = asyncio.Event()
        stack_finished = asyncio.Event()
        never = asyncio.Event()

        async def price() -> None:
            await asyncio.sleep(0)
            stack_finished.set()

        async def collection() -> None:
            offer_service._STACK_PRICING["offer:handoff"] = asyncio.create_task(price())
            collection_started.set()
            await never.wait()

        collection_task = asyncio.create_task(collection())
        offer_service._COLLECTING["offer:handoff"] = collection_task
        await collection_started.wait()

        await offer_service.drain_stack_pricing(shutdown=True)

        assert collection_task.cancelled()
        assert stack_finished.is_set()
        assert offer_service._COLLECTING == {}
        assert offer_service._STACK_PRICING == {}
        assert offer_service._SHUTTING_DOWN == {}

    @pytest.mark.asyncio
    async def test_shutdown_does_not_wait_for_an_unrelated_blocked_collection(self) -> None:
        """A blocked collection is cancelled so already-registered pricing can drain."""
        never = asyncio.Event()
        stack_finished = asyncio.Event()

        async def blocked_collection() -> None:
            await never.wait()

        async def price() -> None:
            await asyncio.sleep(0)
            stack_finished.set()

        collection_task = asyncio.create_task(blocked_collection())
        stack_task = asyncio.create_task(price())
        offer_service._COLLECTING["offer:blocked"] = collection_task
        offer_service._STACK_PRICING["offer:priced"] = stack_task

        await offer_service.drain_stack_pricing(shutdown=True)

        assert collection_task.cancelled()
        assert stack_finished.is_set()
        assert offer_service._COLLECTING == {}
        assert offer_service._STACK_PRICING == {}
        assert offer_service._SHUTTING_DOWN == {}
