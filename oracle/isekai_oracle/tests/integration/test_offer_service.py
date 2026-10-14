"""Level-up offers end to end against real Postgres (#141).

The offer path reuses the invention pipeline unchanged -- same crossing, same
prompt, same validator, same two-tier balance check -- and differs only in what
it does with the result: hold it as a candidate until the player chooses, then
grant exactly one. So what is pinned here is the selection, the deadline and
the choice, not the invention: ``check_balance`` and the model client are
replaced, and ``tests/integration/test_invention_service.py`` owns the pipeline
itself.

D-LLM: every client below is a stub. No test reaches a model.
"""

from __future__ import annotations

import asyncio
import logging
import re
import time
from collections.abc import Callable, Sequence
from types import SimpleNamespace
from typing import Any
from uuid import UUID

import pytest
from sqlalchemy import select, update
from sqlalchemy.ext.asyncio import AsyncSession
from sqlmodel import col

from isekai_oracle.balance import check
from isekai_oracle.balance.check import ACCEPTED
from isekai_oracle.contract.common import Verb
from isekai_oracle.core.config import Settings, settings
from isekai_oracle.core.logging import PLAIN_LOG_FORMAT, PlainExtrasFormatter
from isekai_oracle.db import session as db_session
from isekai_oracle.invention import service as invention_service
from isekai_oracle.invention.model_slots import PrioritySemaphore, SlotPriority
from isekai_oracle.models.invention_job import InventionJob, JobStatus
from isekai_oracle.models.motif_tracker_state import MotifTrackerState
from isekai_oracle.models.verb_proficiency import VerbProficiency
from isekai_oracle.motifs.tracker import MotifCrossing
from isekai_oracle.services import body_service, link_service, mining_service, offer_service
from isekai_oracle.tests.helpers.effects import make_skill
from isekai_oracle.tests.helpers.invention import (
    FakeClock,
    GatedClient,
    StubClient,
    _serve,
    _skill_count,
    _wait_until,
    valid_response,
    verdict,
)
from isekai_oracle.tests.helpers.logs import capture_logs, logged_events, logged_named, logged_text
from isekai_oracle.tests.helpers.mining import mining_events, mining_response

DODGE_THEN_STRIKE = "dodge_then_strike"
PARRY_THEN_STRIKE = "parry_then_strike"
CROWD_INTIMIDATE = "crowd_intimidate"
SNEAK_OBSERVE = "sneak_observe"
DODGE_BURST = "dodge_burst"
"""The first shipped motif, in id order, whose pattern names ``dodge`` -- which
is what the verb fallback is specified to pick."""

MINING_WORLD = "mining-world"

GATE_TIMEOUT_S = 10.0
"""How long a test waits for a parked call to be entered before failing, not a bound under test."""


@pytest.fixture(autouse=True)
def accept_every_skill(monkeypatch: pytest.MonkeyPatch) -> None:
    monkeypatch.setattr(check, "check_balance", lambda *_a, **_k: verdict(ACCEPTED, 0.01))


@pytest.fixture
def impatient(monkeypatch: pytest.MonkeyPatch) -> None:
    """Collapse the collection deadline so a test does not wait the full cap.

    The setting is the one source for the slot-priority window too, so every
    ``PrioritySemaphore`` built after this fixture runs -- the lazily built
    ``invention_service.model_call_semaphore()`` included -- ages its waiters at
    0.5 s as well. Only one test here queues on the shared gate under it, with a
    single waiter, where rank decides nothing.
    """
    monkeypatch.setattr(settings, "oracle_offer_deadline_s", 0.5)
    monkeypatch.setattr(offer_service, "OFFER_POLL_INTERVAL_S", 0.01)


def _offered_fields(skill_id: str | None = None) -> dict[str, Any]:
    """The columns an ``offered`` candidate carries: its validated skill, that skill's id, and a prompt hash.

    The one builder for both the seeder and the row-flipper, so the two cannot
    drift. ``prompt_hash`` is what ``grant_offer_candidate`` requires of an
    ``offered`` row before it will grant it.
    """
    skill = make_skill(None) if skill_id is None else make_skill(None, id=skill_id)
    return {
        "response_json": {"skill": skill.model_dump(mode="json", by_alias=True)},
        "skill_id": skill.id,
        "prompt_hash": "sha256:0000000000000000",
    }


async def _seed_candidate(session: AsyncSession, actor: str, offer_id: str, motif_id: str, status: JobStatus) -> None:
    """A candidate row in a state the collection loop has to read, without running a job.

    The deadline cases are seeded rather than raced. A test that has to get a
    real model call to land inside a shortened deadline is a test whose verdict
    depends on how loaded the machine is; what these pin is what collection does
    with a candidate that has not finished, which is a property of the rows.

    An ``offered`` row also carries a real crossing, so a choice can grant it.
    """
    fields: dict[str, Any] = {}
    if status is JobStatus.OFFERED:
        crossing = MotifCrossing(
            actor=actor,
            motif_id=motif_id,
            score=9.0,
            difficulty_tier=1,
            event_ids=("event:seed",),
            offer_id=offer_id,
        )
        fields = _offered_fields() | {"crossing_json": invention_service.crossing_to_json(crossing)}
    session.add(InventionJob(actor=actor, motif_id=motif_id, offer_id=offer_id, status=status, **fields))
    await session.commit()


async def _land_after(offer_id: str, motif_id: str, *, after_s: float) -> None:
    """Flip one seeded ``running`` candidate to ``offered`` after ``after_s``, as a finishing job would.

    A compare-and-swap on ``running``, in a session of its own, so it lands
    only on a row nothing else has moved on.
    """
    await asyncio.sleep(after_s)
    async with db_session.async_session_maker() as session:
        await session.execute(
            update(InventionJob)
            .where(
                col(InventionJob.offer_id) == offer_id,
                col(InventionJob.motif_id) == motif_id,
                col(InventionJob.status) == JobStatus.RUNNING,
            )
            .values(status=JobStatus.OFFERED, **_offered_fields(f"skill:{offer_id}:{motif_id}"))
        )
        await session.commit()


async def _track(session: AsyncSession, actor: str, motif_id: str, score: float, *, crossed: bool = False) -> None:
    session.add(MotifTrackerState(actor=actor, motif_id=motif_id, score=score, last_hit_t=1, crossed=crossed))
    await session.commit()


async def _credit(session: AsyncSession, actor: str, verb: Verb, use_count: float) -> None:
    session.add(VerbProficiency(actor=actor, verb=verb, use_count=use_count))
    await session.commit()


async def _jobs(session: AsyncSession, offer_id: str) -> list[InventionJob]:
    session.expire_all()
    result = await session.execute(
        select(InventionJob).where(col(InventionJob.offer_id) == offer_id).order_by(col(InventionJob.motif_id))
    )
    return list(result.scalars().all())


async def _settle() -> None:
    await mining_service.drain_jobs()
    await invention_service.drain_jobs()
    await offer_service.drain_offers()


def _delivered(actor: str) -> list[link_service.OfferReady]:
    """What the link would hand ``actor``'s socket: an offer is claimed only by its requester (#613)."""
    return link_service.take_ready_offers([actor])


async def _offer_two(
    session: AsyncSession, actor: str, offer_id: str, monkeypatch: pytest.MonkeyPatch
) -> list[InventionJob]:
    """Two candidates with distinct skill ids, so a choice actually discriminates between them.

    A shared ``StubClient(valid_response())`` would hand both candidates the
    identical default ``skill_id``, and a choice test built on that would pass
    even if the matching logic in ``resolve_offer_choice`` picked the wrong row.
    """
    _serve(
        monkeypatch,
        StubClient(
            valid_response(id=f"skill:{offer_id}:a"),
            valid_response(id=f"skill:{offer_id}:b"),
        ),
    )
    await _track(session, actor, DODGE_THEN_STRIKE, 9.0)
    await _track(session, actor, PARRY_THEN_STRIKE, 7.0)
    await offer_service.request_offer(session, actor=actor, level=4, offer_id=offer_id, prefetch=False)
    await _settle()
    jobs = await _jobs(session, offer_id)
    assert all(job.status == JobStatus.OFFERED for job in jobs)
    return jobs


async def _await_statuses(session: AsyncSession, offer_id: str, expected: list[JobStatus]) -> None:
    """Spin until this offer's rows read ``expected``, so a test can act mid-flight.

    The jobs commit from tasks of their own, so there is nothing to await --
    only rows to watch, the same shape ``offer_service._collect`` uses.
    """
    for _ in range(1000):
        seen = [job.status for job in await _jobs(session, offer_id)]
        if seen == expected:
            return
        await asyncio.sleep(0.01)
    message = f"{offer_id} never reached {expected}"
    raise AssertionError(message)


class TestCandidateSelection:
    @pytest.mark.asyncio
    async def test_it_takes_the_top_scored_motifs_crossed_or_not(
        self, session: AsyncSession, actor_factory: Callable[[], str], monkeypatch: pytest.MonkeyPatch
    ) -> None:
        actor = actor_factory()
        _serve(monkeypatch, StubClient(valid_response()))
        await _track(session, actor, DODGE_THEN_STRIKE, 9.0, crossed=True)
        await _track(session, actor, PARRY_THEN_STRIKE, 7.0)
        await _track(session, actor, CROWD_INTIMIDATE, 5.0)
        await _track(session, actor, SNEAK_OBSERVE, 1.0)

        await offer_service.request_offer(session, actor=actor, level=3, offer_id="offer:top", prefetch=False)
        await _settle()

        jobs = await _jobs(session, "offer:top")
        assert sorted(job.motif_id for job in jobs) == sorted([CROWD_INTIMIDATE, DODGE_THEN_STRIKE, PARRY_THEN_STRIKE])
        assert all(job.actor == actor for job in jobs)

    @pytest.mark.asyncio
    async def test_it_never_exceeds_the_candidate_cap(
        self, session: AsyncSession, actor_factory: Callable[[], str], monkeypatch: pytest.MonkeyPatch
    ) -> None:
        actor = actor_factory()
        _serve(monkeypatch, StubClient(valid_response()))
        for index, motif_id in enumerate([DODGE_THEN_STRIKE, PARRY_THEN_STRIKE, CROWD_INTIMIDATE, SNEAK_OBSERVE]):
            await _track(session, actor, motif_id, float(index + 1))

        await offer_service.request_offer(session, actor=actor, level=3, offer_id="offer:cap", prefetch=False)
        await _settle()

        assert len(await _jobs(session, "offer:cap")) == offer_service.TOP_K_MOTIFS

    @pytest.mark.asyncio
    async def test_with_no_motif_hits_it_falls_back_to_the_most_credited_verb(
        self, session: AsyncSession, actor_factory: Callable[[], str], monkeypatch: pytest.MonkeyPatch
    ) -> None:
        """A fresh actor still gets a real shipped motif, so the prompt path is unchanged."""
        actor = actor_factory()
        _serve(monkeypatch, StubClient(valid_response()))
        await _credit(session, actor, Verb.DODGE, 12.0)

        await offer_service.request_offer(session, actor=actor, level=2, offer_id="offer:verb", prefetch=False)
        await _settle()

        assert [job.motif_id for job in await _jobs(session, "offer:verb")] == [DODGE_BURST]

    @pytest.mark.asyncio
    async def test_a_motif_hit_beats_the_verb_fallback_outright(
        self, session: AsyncSession, actor_factory: Callable[[], str], monkeypatch: pytest.MonkeyPatch
    ) -> None:
        """The fallback is a binary switch on an empty tracker, not a per-slot top-up."""
        actor = actor_factory()
        _serve(monkeypatch, StubClient(valid_response()))
        await _track(session, actor, SNEAK_OBSERVE, 0.5)
        await _credit(session, actor, Verb.DODGE, 99.0)

        await offer_service.request_offer(session, actor=actor, level=2, offer_id="offer:mix", prefetch=False)
        await _settle()

        assert [job.motif_id for job in await _jobs(session, "offer:mix")] == [SNEAK_OBSERVE]

    @pytest.mark.asyncio
    async def test_an_actor_with_no_history_at_all_is_offered_nothing(
        self, session: AsyncSession, actor_factory: Callable[[], str], monkeypatch: pytest.MonkeyPatch
    ) -> None:
        actor = actor_factory()
        _serve(monkeypatch, StubClient(valid_response()))

        with capture_logs(offer_service.LOGGER, logging.INFO) as records:
            await offer_service.request_offer(session, actor=actor, level=1, offer_id="offer:none", prefetch=False)
            await _settle()

        assert await _jobs(session, "offer:none") == []
        delivered = _delivered(actor)
        assert [(ready.offer_id, ready.candidates, ready.exhausted) for ready in delivered] == [
            ("offer:none", (), True)
        ]
        assert "offer_exhausted" in logged_events(records)
        exhausted = next(r for r in records if r.getMessage() == "offer_exhausted")
        assert logged_text(exhausted, "offer_id") == "offer:none"
        assert logged_text(exhausted, "actor") == actor


class TestDelivery:
    @pytest.mark.asyncio
    async def test_every_validated_candidate_reaches_the_offer(
        self, session: AsyncSession, actor_factory: Callable[[], str], monkeypatch: pytest.MonkeyPatch
    ) -> None:
        actor = actor_factory()
        _serve(monkeypatch, StubClient(valid_response()))
        await _track(session, actor, DODGE_THEN_STRIKE, 9.0)
        await _track(session, actor, PARRY_THEN_STRIKE, 7.0)

        await offer_service.request_offer(session, actor=actor, level=4, offer_id="offer:two", prefetch=False)
        await _settle()

        # Held for its requester only: the actor `_collect` marks the offer with is what a socket claims by.
        assert link_service.take_ready_offers([actor_factory()]) == []
        (ready,) = _delivered(actor)
        assert ready.offer_id == "offer:two"
        assert ready.actor == actor
        assert ready.exhausted is False
        assert len(ready.candidates) == 2
        assert await _skill_count(session, actor) == 0

    @pytest.mark.asyncio
    @pytest.mark.usefixtures("impatient")
    async def test_the_deadline_delivers_whatever_validated_and_abandons_the_rest(
        self, session: AsyncSession, actor_factory: Callable[[], str]
    ) -> None:
        actor = actor_factory()
        await _seed_candidate(session, actor, "offer:slow", DODGE_THEN_STRIKE, JobStatus.OFFERED)
        await _seed_candidate(session, actor, "offer:slow", PARRY_THEN_STRIKE, JobStatus.RUNNING)

        await offer_service.request_offer(session, actor=actor, level=4, offer_id="offer:slow", prefetch=False)
        await offer_service.drain_offers()

        (ready,) = _delivered(actor)
        assert len(ready.candidates) == 1
        assert ready.exhausted is False
        assert (await _jobs(session, "offer:slow"))[1].status == JobStatus.RUNNING

    @pytest.mark.asyncio
    @pytest.mark.usefixtures("impatient")
    async def test_the_deadline_is_a_hard_cap_even_with_nothing_to_show(
        self, session: AsyncSession, actor_factory: Callable[[], str]
    ) -> None:
        actor = actor_factory()
        await _seed_candidate(session, actor, "offer:stuck", DODGE_THEN_STRIKE, JobStatus.RUNNING)

        with capture_logs(offer_service.LOGGER, logging.INFO) as records:
            await offer_service.request_offer(session, actor=actor, level=4, offer_id="offer:stuck", prefetch=False)
            await offer_service.drain_offers()

        (ready,) = _delivered(actor)
        assert ready.candidates == ()
        assert ready.exhausted is True
        assert "offer_exhausted" in logged_events(records)
        exhausted = next(r for r in records if r.getMessage() == "offer_exhausted")
        assert logged_text(exhausted, "offer_id") == "offer:stuck"
        assert logged_text(exhausted, "actor") == actor

    @pytest.mark.asyncio
    async def test_a_second_request_for_the_same_offer_enqueues_nothing_new(
        self, session: AsyncSession, actor_factory: Callable[[], str], monkeypatch: pytest.MonkeyPatch
    ) -> None:
        """Re-requesting is safe to repeat: it re-collects the same rows, it does not re-invent."""
        actor = actor_factory()
        _serve(monkeypatch, StubClient(valid_response()))
        await _track(session, actor, DODGE_THEN_STRIKE, 9.0)

        await offer_service.request_offer(session, actor=actor, level=4, offer_id="offer:again", prefetch=True)
        await _settle()
        first = await _jobs(session, "offer:again")
        _delivered(actor)

        await offer_service.request_offer(session, actor=actor, level=4, offer_id="offer:again", prefetch=False)
        await _settle()

        assert [job.id for job in await _jobs(session, "offer:again")] == [job.id for job in first]
        assert len(_delivered(actor)) == 1


class TestChoice:
    @pytest.mark.asyncio
    async def test_choosing_grants_exactly_that_skill_and_declines_the_rest(
        self, session: AsyncSession, actor_factory: Callable[[], str], monkeypatch: pytest.MonkeyPatch
    ) -> None:
        actor = actor_factory()
        chosen, other = await _offer_two(session, actor, "offer:pick", monkeypatch)

        await offer_service.resolve_offer_choice(
            session, offer_id="offer:pick", skill_id=chosen.skill_id, declined=False
        )

        by_id = {job.id: job for job in await _jobs(session, "offer:pick")}
        assert by_id[chosen.id].status == JobStatus.GRANTED
        assert by_id[other.id].status == JobStatus.DECLINED
        assert await _skill_count(session, actor) == 1

    @pytest.mark.asyncio
    async def test_declining_leaves_the_ledger_untouched(
        self, session: AsyncSession, actor_factory: Callable[[], str], monkeypatch: pytest.MonkeyPatch
    ) -> None:
        actor = actor_factory()
        await _offer_two(session, actor, "offer:pass", monkeypatch)

        await offer_service.resolve_offer_choice(session, offer_id="offer:pass", skill_id=None, declined=True)

        assert all(job.status == JobStatus.DECLINED for job in await _jobs(session, "offer:pass"))
        assert await _skill_count(session, actor) == 0

    @pytest.mark.asyncio
    async def test_an_unknown_skill_id_is_logged_and_changes_nothing(
        self, session: AsyncSession, actor_factory: Callable[[], str], monkeypatch: pytest.MonkeyPatch
    ) -> None:
        actor = actor_factory()
        await _offer_two(session, actor, "offer:ghost", monkeypatch)

        with capture_logs(offer_service.LOGGER, logging.INFO) as records:
            await offer_service.resolve_offer_choice(
                session, offer_id="offer:ghost", skill_id="skill:never-offered", declined=False
            )

        assert "offer_choice_unknown_skill" in logged_events(records)
        unknown = next(r for r in records if r.getMessage() == "offer_choice_unknown_skill")
        assert logged_text(unknown, "offer_id") == "offer:ghost"
        assert logged_text(unknown, "skill_id") == "skill:never-offered"
        assert logged_text(unknown, "actor") == actor
        assert all(job.status == JobStatus.OFFERED for job in await _jobs(session, "offer:ghost"))
        assert await _skill_count(session, actor) == 0

    @pytest.mark.asyncio
    async def test_choosing_twice_grants_once(
        self, session: AsyncSession, actor_factory: Callable[[], str], monkeypatch: pytest.MonkeyPatch
    ) -> None:
        actor = actor_factory()
        chosen, _other = await _offer_two(session, actor, "offer:twice", monkeypatch)

        with capture_logs(offer_service.LOGGER, logging.INFO) as records:
            for _ in range(2):
                await offer_service.resolve_offer_choice(
                    session, offer_id="offer:twice", skill_id=chosen.skill_id, declined=False
                )

        assert await _skill_count(session, actor) == 1
        assert "offer_choice_unknown_skill" not in logged_events(records)
        assert "offer_choice_already_resolved" in logged_events(records)

    @pytest.mark.asyncio
    async def test_a_request_after_the_choice_is_resolved_is_a_true_noop(
        self, session: AsyncSession, actor_factory: Callable[[], str], monkeypatch: pytest.MonkeyPatch
    ) -> None:
        """A repeat ``offer_request`` for a closed menu delivers nothing new -- not even an empty, exhausted frame."""
        actor = actor_factory()
        chosen, other = await _offer_two(session, actor, "offer:closed", monkeypatch)
        await offer_service.resolve_offer_choice(
            session, offer_id="offer:closed", skill_id=chosen.skill_id, declined=False
        )
        _delivered(actor)

        await offer_service.request_offer(session, actor=actor, level=4, offer_id="offer:closed", prefetch=False)
        await _settle()

        assert _delivered(actor) == []
        by_id = {job.id: job for job in await _jobs(session, "offer:closed")}
        assert by_id[chosen.id].status == JobStatus.GRANTED
        assert by_id[other.id].status == JobStatus.DECLINED

    @pytest.mark.asyncio
    async def test_two_concurrent_choices_grant_exactly_one(
        self, session: AsyncSession, actor_factory: Callable[[], str], monkeypatch: pytest.MonkeyPatch
    ) -> None:
        """Two genuinely concurrent resolutions, each requesting a different candidate.

        The sequential ``test_choosing_twice_grants_once`` above proves the
        idempotency guard works on retry, not that the lock actually keeps two
        overlapping transactions from each reading "not yet resolved" and
        granting different candidates -- this is the race that guard cannot
        reach. Kill-check: comment out ``_lock_offer``'s call in
        ``resolve_offer_choice`` and this goes red (both candidates ``GRANTED``,
        or a lost update leaving neither in a terminal state).
        """
        actor = actor_factory()
        chosen, other = await _offer_two(session, actor, "offer:race", monkeypatch)

        async def choose(skill_id: str | None) -> None:
            async with db_session.async_session_maker() as other_session:
                await offer_service.resolve_offer_choice(
                    other_session, offer_id="offer:race", skill_id=skill_id, declined=False
                )

        await asyncio.gather(choose(chosen.skill_id), choose(other.skill_id))

        by_id = {job.id: job for job in await _jobs(session, "offer:race")}
        assert {by_id[chosen.id].status, by_id[other.id].status} == {JobStatus.GRANTED, JobStatus.DECLINED}
        assert await _skill_count(session, actor) == 1

    @pytest.mark.asyncio
    async def test_a_lost_grant_is_logged_and_the_audit_stays_truthful(
        self, session: AsyncSession, actor_factory: Callable[[], str], monkeypatch: pytest.MonkeyPatch
    ) -> None:
        """``offer_resolved`` must log what actually landed, not what was merely chosen.

        Kill-check: revert ``granted_skill_id = chosen.skill_id`` (and its
        ``else`` branch) back to logging ``chosen.skill_id`` unconditionally --
        both assertions on the terminal record go red.
        """
        actor = actor_factory()
        chosen, other = await _offer_two(session, actor, "offer:lost", monkeypatch)

        async def lost_grant(_session: AsyncSession, _job: InventionJob) -> bool:
            return False

        monkeypatch.setattr(invention_service, "grant_offer_candidate", lost_grant)

        with capture_logs(offer_service.LOGGER, logging.INFO) as records:
            await offer_service.resolve_offer_choice(
                session, offer_id="offer:lost", skill_id=chosen.skill_id, declined=False
            )

        assert "offer_grant_lost" in logged_events(records)
        lost = next(r for r in records if r.getMessage() == "offer_grant_lost")
        assert logged_text(lost, "offer_id") == "offer:lost"
        assert logged_text(lost, "skill_id") == chosen.skill_id
        assert logged_text(lost, "actor") == actor

        resolved = next(r for r in records if r.getMessage() == "offer_resolved")
        assert resolved.__dict__["skill_id"] is None
        assert await _skill_count(session, actor) == 0

        by_id = {job.id: job for job in await _jobs(session, "offer:lost")}
        assert by_id[chosen.id].status == JobStatus.DECLINED
        assert by_id[other.id].status == JobStatus.DECLINED


class TestEveryExitClosesTheTransaction:
    """No way out of ``resolve_offer_choice`` may leave its transaction open.

    ``_lock_offer`` takes ``pg_advisory_xact_lock``, whose lifetime *is* the
    transaction, so an exit that neither commits nor rolls back leaks the lock
    for the rest of the WebSocket connection -- every later resolution on that
    socket then blocks on it forever.

    Every exit is pinned, not just the one that leaked, because the structure
    is what is being fixed: the next branch somebody adds is the next leak, and
    a suite that only knew about the last one would not say so.

    Kill-check: delete the ``finally`` in ``resolve_offer_choice`` and
    ``test_a_decline_with_nothing_left_to_retire`` goes red.
    """

    @pytest.mark.asyncio
    async def test_an_already_resolved_choice(
        self, session: AsyncSession, actor_factory: Callable[[], str], monkeypatch: pytest.MonkeyPatch
    ) -> None:
        actor = actor_factory()
        chosen, _other = await _offer_two(session, actor, "offer:exit-resolved", monkeypatch)
        for _ in range(2):
            await offer_service.resolve_offer_choice(
                session, offer_id="offer:exit-resolved", skill_id=chosen.skill_id, declined=False
            )

        assert not session.in_transaction()

    @pytest.mark.asyncio
    async def test_an_unknown_skill_id(
        self, session: AsyncSession, actor_factory: Callable[[], str], monkeypatch: pytest.MonkeyPatch
    ) -> None:
        actor = actor_factory()
        await _offer_two(session, actor, "offer:exit-unknown", monkeypatch)

        await offer_service.resolve_offer_choice(
            session, offer_id="offer:exit-unknown", skill_id="skill:never-offered", declined=False
        )

        assert not session.in_transaction()

    @pytest.mark.asyncio
    async def test_a_decline_with_nothing_left_to_retire(
        self, session: AsyncSession, actor_factory: Callable[[], str]
    ) -> None:
        """The exit that leaked: every candidate is already terminal, so the batch writes nothing.

        A rejected candidate is terminal but *not* resolved, so the
        already-resolved exit above does not catch this and the batch has no
        rows to commit -- which is exactly the shape that used to fall out of
        the function with the lock still held.
        """
        actor = actor_factory()
        await _seed_candidate(session, actor, "offer:exit-norows", DODGE_THEN_STRIKE, JobStatus.REJECTED)

        await offer_service.resolve_offer_choice(session, offer_id="offer:exit-norows", skill_id=None, declined=True)

        assert not session.in_transaction()

    @pytest.mark.asyncio
    async def test_a_decline_of_an_offer_with_no_candidates_at_all(self, session: AsyncSession) -> None:
        await offer_service.resolve_offer_choice(session, offer_id="offer:exit-empty", skill_id=None, declined=True)

        assert not session.in_transaction()

    @pytest.mark.asyncio
    async def test_a_lost_grant(
        self, session: AsyncSession, actor_factory: Callable[[], str], monkeypatch: pytest.MonkeyPatch
    ) -> None:
        actor = actor_factory()
        chosen, _other = await _offer_two(session, actor, "offer:exit-lost", monkeypatch)

        async def lost_grant(_session: AsyncSession, _job: InventionJob) -> bool:
            return False

        monkeypatch.setattr(invention_service, "grant_offer_candidate", lost_grant)
        await offer_service.resolve_offer_choice(
            session, offer_id="offer:exit-lost", skill_id=chosen.skill_id, declined=False
        )

        assert not session.in_transaction()

    @pytest.mark.asyncio
    async def test_a_successful_grant(
        self, session: AsyncSession, actor_factory: Callable[[], str], monkeypatch: pytest.MonkeyPatch
    ) -> None:
        actor = actor_factory()
        chosen, _other = await _offer_two(session, actor, "offer:exit-grant", monkeypatch)

        await offer_service.resolve_offer_choice(
            session, offer_id="offer:exit-grant", skill_id=chosen.skill_id, declined=False
        )

        assert not session.in_transaction()


class TestStragglerAfterTheDecline:
    """A candidate still inside its model call when the player declines (#141).

    The menu is closed the moment the choice resolves, so a candidate that
    validates afterwards has nothing left to be offered *to*. Promoting it to
    ``offered`` would strand it there permanently -- no later choice ever
    names that offer again -- and would defeat ``request_offer``'s own
    resolved-state guard, since ``offered`` is not a resolved status.
    """

    @pytest.mark.asyncio
    @pytest.mark.usefixtures("impatient")
    async def test_it_stays_declined_and_keeps_its_provenance(
        self, session: AsyncSession, actor_factory: Callable[[], str], monkeypatch: pytest.MonkeyPatch
    ) -> None:
        actor = actor_factory()
        client = _serve(monkeypatch, GatedClient(valid_response()))
        await _track(session, actor, DODGE_THEN_STRIKE, 9.0)
        await offer_service.request_offer(session, actor=actor, level=4, offer_id="offer:straggle", prefetch=False)
        # Inside its model call, not merely ``running``: a candidate declined
        # before it reaches the model skips the call (``_work``'s re-check).
        await asyncio.wait_for(client.entered.wait(), timeout=GATE_TIMEOUT_S)

        await offer_service.resolve_offer_choice(session, offer_id="offer:straggle", skill_id=None, declined=True)
        assert [job.status for job in await _jobs(session, "offer:straggle")] == [JobStatus.DECLINED]

        client.release()
        await _settle()
        _delivered(actor)

        (straggler,) = await _jobs(session, "offer:straggle")
        assert straggler.status == JobStatus.DECLINED
        assert await _skill_count(session, actor) == 0

        # The answer it finally gave is still on the row: a straggler is the one
        # call in the pipeline whose cost nothing else would record.
        assert straggler.response_json is not None
        assert straggler.skill_id == straggler.response_json["skill"]["id"]
        assert straggler.balance_code is not None

    @pytest.mark.asyncio
    @pytest.mark.usefixtures("impatient")
    async def test_the_offer_is_still_refused_as_resolved_afterwards(
        self, session: AsyncSession, actor_factory: Callable[[], str], monkeypatch: pytest.MonkeyPatch
    ) -> None:
        """The straggler must not re-open a menu the player already dismissed."""
        actor = actor_factory()
        client = _serve(monkeypatch, GatedClient(valid_response()))
        await _track(session, actor, DODGE_THEN_STRIKE, 9.0)
        await offer_service.request_offer(session, actor=actor, level=4, offer_id="offer:reopen", prefetch=False)
        await asyncio.wait_for(client.entered.wait(), timeout=GATE_TIMEOUT_S)
        await offer_service.resolve_offer_choice(session, offer_id="offer:reopen", skill_id=None, declined=True)
        client.release()
        await _settle()
        _delivered(actor)

        await offer_service.request_offer(session, actor=actor, level=4, offer_id="offer:reopen", prefetch=False)
        await _settle()

        assert _delivered(actor) == []
        assert [job.status for job in await _jobs(session, "offer:reopen")] == [JobStatus.DECLINED]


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


async def _release_all(clients: Sequence[GatedClient]) -> None:
    for client in clients:
        client.release()
    await _settle()


def _field(record: logging.LogRecord, name: str) -> object:
    return record.__dict__[name]


async def _gated_collection(
    session: AsyncSession, actor: str, monkeypatch: pytest.MonkeyPatch, offer_id: str, window: float
) -> FakeClock:
    """Two ``running`` candidates collected under a ``window`` s deadline on a hand-advanced clock.

    ``_collect`` reads the clock only through ``offer_service.time``: once for
    its start stamp, then once per poll (the deadline compare). ``request_offer``
    only creates the collection task, so this waits for the start stamp before
    returning; advancing first would make ``started`` read the advanced time.
    The clock stands in for the wall clock the deadline is measured on
    (D-WALL); the rows are seeded and no model runs.
    """
    clock = FakeClock()
    monkeypatch.setattr(settings, "oracle_offer_deadline_s", window)
    monkeypatch.setattr(offer_service, "OFFER_POLL_INTERVAL_S", 0.01)
    monkeypatch.setattr(offer_service, "time", SimpleNamespace(monotonic=clock))
    await _seed_candidate(session, actor, offer_id, DODGE_THEN_STRIKE, JobStatus.RUNNING)
    await _seed_candidate(session, actor, offer_id, PARRY_THEN_STRIKE, JobStatus.RUNNING)
    await offer_service.request_offer(session, actor=actor, level=4, offer_id=offer_id, prefetch=False)
    await _wait_until(lambda: clock.reads >= 1)
    return clock


async def _advance_and_observe(clock: FakeClock, seconds: float) -> None:
    """Advance the clock, then wait for two more reads: the poll loop saw the new time and kept polling."""
    before = clock.reads
    clock.advance(seconds)
    await _wait_until(lambda: clock.reads >= before + 2)


class TestCollectionCap:
    @pytest.mark.asyncio
    async def test_collection_returns_as_soon_as_every_candidate_lands(
        self, session: AsyncSession, actor_factory: Callable[[], str], monkeypatch: pytest.MonkeyPatch
    ) -> None:
        """The cap is a ceiling, not a wait: two candidates landing early are delivered early."""
        monkeypatch.setattr(settings, "oracle_offer_deadline_s", 3.0)
        monkeypatch.setattr(offer_service, "OFFER_POLL_INTERVAL_S", 0.01)
        actor = actor_factory()
        await _seed_candidate(session, actor, "offer:early", DODGE_THEN_STRIKE, JobStatus.RUNNING)
        await _seed_candidate(session, actor, "offer:early", PARRY_THEN_STRIKE, JobStatus.RUNNING)

        started = time.monotonic()
        landings = [
            asyncio.create_task(_land_after("offer:early", DODGE_THEN_STRIKE, after_s=0.2)),
            asyncio.create_task(_land_after("offer:early", PARRY_THEN_STRIKE, after_s=0.4)),
        ]
        await offer_service.request_offer(session, actor=actor, level=4, offer_id="offer:early", prefetch=False)
        await offer_service.drain_offers()
        elapsed = time.monotonic() - started
        await asyncio.gather(*landings)

        (ready,) = _delivered(actor)
        assert ready.exhausted is False
        assert len(ready.candidates) == 2
        assert elapsed < 1.5
        assert [job.status for job in await _jobs(session, "offer:early")] == [JobStatus.OFFERED, JobStatus.OFFERED]

    @pytest.mark.asyncio
    async def test_a_300s_window_waits_past_the_old_55s_cap(
        self, session: AsyncSession, actor_factory: Callable[[], str], monkeypatch: pytest.MonkeyPatch
    ) -> None:
        """#663: ``ORACLE_OFFER_DEADLINE_S=300`` holds an offer open for a slow candidate."""
        actor = actor_factory()
        clock = await _gated_collection(session, actor, monkeypatch, "offer:wide", 300.0)

        await _advance_and_observe(clock, 200.0)
        assert _delivered(actor) == []
        assert "offer:wide" in offer_service._COLLECTING

        with capture_logs(offer_service.LOGGER, logging.INFO) as records:
            landings = [
                asyncio.create_task(_land_after("offer:wide", DODGE_THEN_STRIKE, after_s=0)),
                asyncio.create_task(_land_after("offer:wide", PARRY_THEN_STRIKE, after_s=0)),
            ]
            await asyncio.gather(*landings)
            await offer_service.drain_offers()

        (ready,) = _delivered(actor)
        assert ready.exhausted is False
        assert len(ready.candidates) == 2
        (collected,) = logged_named(records, "offer_collected")
        assert _field(collected, "waited_s") == 200.0
        assert _field(collected, "deadline_hit") is False

    @pytest.mark.asyncio
    async def test_the_300s_window_still_lapses_at_300(
        self, session: AsyncSession, actor_factory: Callable[[], str], monkeypatch: pytest.MonkeyPatch
    ) -> None:
        actor = actor_factory()
        clock = await _gated_collection(session, actor, monkeypatch, "offer:wide-lapse", 300.0)

        await _advance_and_observe(clock, 299.0)
        assert _delivered(actor) == []

        with capture_logs(offer_service.LOGGER, logging.INFO) as records:
            clock.advance(2.0)
            await offer_service.drain_offers()

        (ready,) = _delivered(actor)
        assert ready.exhausted is True
        assert [job.status for job in await _jobs(session, "offer:wide-lapse")] == [
            JobStatus.DECLINED,
            JobStatus.DECLINED,
        ]
        (collected,) = logged_named(records, "offer_collected")
        assert _field(collected, "deadline_hit") is True
        assert _field(collected, "waited_s") == 301.0

    @pytest.mark.asyncio
    async def test_the_default_window_is_unchanged(
        self, session: AsyncSession, actor_factory: Callable[[], str], monkeypatch: pytest.MonkeyPatch
    ) -> None:
        """Read off the field, not the live setting, so a dev ``.env`` cannot move what this pins."""
        actor = actor_factory()
        default = float(Settings.model_fields["oracle_offer_deadline_s"].default)
        clock = await _gated_collection(session, actor, monkeypatch, "offer:default-window", default)

        await _advance_and_observe(clock, 54.0)
        assert _delivered(actor) == []

        clock.advance(2.0)
        await offer_service.drain_offers()

        (ready,) = _delivered(actor)
        assert ready.exhausted is True
        assert [job.status for job in await _jobs(session, "offer:default-window")] == [
            JobStatus.DECLINED,
            JobStatus.DECLINED,
        ]


class TestLateCandidate:
    """What becomes of a candidate the offer's answer did not wait for (#656)."""

    @pytest.mark.asyncio
    @pytest.mark.usefixtures("impatient")
    async def test_an_exhausted_answer_retires_every_unfinished_candidate(
        self, session: AsyncSession, actor_factory: Callable[[], str]
    ) -> None:
        actor = actor_factory()
        await _seed_candidate(session, actor, "offer:late", DODGE_THEN_STRIKE, JobStatus.RUNNING)
        await _seed_candidate(session, actor, "offer:late", PARRY_THEN_STRIKE, JobStatus.QUEUED)

        await offer_service.request_offer(session, actor=actor, level=4, offer_id="offer:late", prefetch=False)
        await offer_service.drain_offers()

        (ready,) = _delivered(actor)
        assert ready.exhausted is True
        assert ready.candidates == ()
        assert [job.status for job in await _jobs(session, "offer:late")] == [JobStatus.DECLINED, JobStatus.DECLINED]

        # The game released the id on ``exhausted``; a replay has nothing to deliver.
        await offer_service.request_offer(session, actor=actor, level=4, offer_id="offer:late", prefetch=False)
        await _settle()
        assert _delivered(actor) == []

    @pytest.mark.asyncio
    @pytest.mark.usefixtures("impatient")
    async def test_a_candidate_inside_its_call_at_the_cap_lands_as_a_declined_straggler(
        self, session: AsyncSession, actor_factory: Callable[[], str], monkeypatch: pytest.MonkeyPatch
    ) -> None:
        actor = actor_factory()
        client = _serve(monkeypatch, GatedClient(valid_response()))
        await _track(session, actor, DODGE_THEN_STRIKE, 9.0)

        with capture_logs(invention_service.LOGGER, logging.INFO) as records:
            try:
                await offer_service.request_offer(
                    session, actor=actor, level=4, offer_id="offer:straggler", prefetch=False
                )
                await asyncio.wait_for(client.entered.wait(), timeout=GATE_TIMEOUT_S)
                await offer_service.drain_offers()
                (ready,) = _delivered(actor)
                assert ready.exhausted is True
            finally:
                await _release_all([client])

        (straggler,) = await _jobs(session, "offer:straggler")
        assert straggler.status == JobStatus.DECLINED
        assert straggler.response_json is not None
        assert straggler.skill_id is not None
        assert _delivered(actor) == []
        assert await _skill_count(session, actor) == 0
        assert "invention_offer_candidate_declined" in logged_events(records)

    @pytest.mark.asyncio
    @pytest.mark.usefixtures("impatient", "configured_engine")
    async def test_a_slot_waiting_candidate_retired_by_the_cap_skips_its_call(
        self, session: AsyncSession, actor_factory: Callable[[], str], monkeypatch: pytest.MonkeyPatch
    ) -> None:
        """R3: a candidate still waiting for a slot is ``running``; the re-check inside the slot stops its call."""
        actor = actor_factory()
        arrivals: list[str] = []
        mining = _serve_mining(monkeypatch, arrivals, count=2)
        offer_client = _serve(monkeypatch, GatedClient(valid_response(), label="offer", arrivals=arrivals))
        semaphore = invention_service.model_call_semaphore()

        with capture_logs(invention_service.LOGGER, logging.INFO) as records:
            try:
                for client in mining:
                    await _park_mining(session, client, actor_factory())
                await _track(session, actor, DODGE_THEN_STRIKE, 9.0)
                await offer_service.request_offer(
                    session, actor=actor, level=4, offer_id="offer:parked", prefetch=False
                )
                # Not ``_await_statuses([RUNNING])``: the 0.5 s cap can retire
                # the row before a loaded runner reads it ``running``, and the
                # queued waiter is the thing under test either way.
                await _wait_until(lambda: semaphore.waiting == 1)
                await offer_service.drain_offers()
                (ready,) = _delivered(actor)
                assert ready.exhausted is True
            finally:
                await _release_all([*mining, offer_client])

        (row,) = await _jobs(session, "offer:parked")
        assert offer_client.calls == 0
        assert row.status == JobStatus.DECLINED
        assert row.response_json is None
        assert "invention_offer_candidate_skipped" in logged_events(records)
        assert semaphore.waiting == 0
        assert "offer" not in arrivals

    @pytest.mark.asyncio
    @pytest.mark.usefixtures("impatient")
    async def test_a_partial_answer_demotes_the_rest_and_the_pick_still_grants(
        self, session: AsyncSession, actor_factory: Callable[[], str], monkeypatch: pytest.MonkeyPatch
    ) -> None:
        """Retiring an unfinished candidate here would trip the resolved guard and block the delivered pick."""
        actor = actor_factory()
        await _seed_candidate(session, actor, "offer:partial", DODGE_THEN_STRIKE, JobStatus.OFFERED)
        await _seed_candidate(session, actor, "offer:partial", PARRY_THEN_STRIKE, JobStatus.RUNNING)
        demoted: list[list[UUID]] = []
        demote = invention_service.demote_offer_candidates

        def spy(job_ids: Sequence[UUID]) -> None:
            demoted.append(list(job_ids))
            demote(job_ids)

        monkeypatch.setattr(invention_service, "demote_offer_candidates", spy)

        await offer_service.request_offer(session, actor=actor, level=4, offer_id="offer:partial", prefetch=False)
        await offer_service.drain_offers()

        offered, running = await _jobs(session, "offer:partial")
        assert running.status == JobStatus.RUNNING
        # Before the choice: the choice's own loser-decline demotes through the same spy.
        assert demoted == [[running.id]]
        (ready,) = _delivered(actor)
        assert ready.exhausted is False
        assert len(ready.candidates) == 1

        with (
            capture_logs(offer_service.LOGGER, logging.INFO) as offer_records,
            capture_logs(invention_service.LOGGER, logging.WARNING) as invention_records,
        ):
            await offer_service.resolve_offer_choice(
                session, offer_id="offer:partial", skill_id="skill:test", declined=False
            )

        assert await _skill_count(session, actor) == 1
        by_id = {job.id: job.status for job in await _jobs(session, "offer:partial")}
        assert by_id == {offered.id: JobStatus.GRANTED, running.id: JobStatus.DECLINED}
        assert "offer_grant_lost" not in logged_events(offer_records)
        assert "offer_candidate_unusable" not in logged_events(invention_records)

    @pytest.mark.asyncio
    @pytest.mark.usefixtures("impatient")
    async def test_a_failing_retire_still_delivers_the_answer(
        self, session: AsyncSession, actor_factory: Callable[[], str], monkeypatch: pytest.MonkeyPatch
    ) -> None:
        actor = actor_factory()
        await _seed_candidate(session, actor, "offer:broken", DODGE_THEN_STRIKE, JobStatus.RUNNING)
        await _seed_candidate(session, actor, "offer:broken", PARRY_THEN_STRIKE, JobStatus.RUNNING)
        seeded = [str(job.id) for job in await _jobs(session, "offer:broken")]

        async def broken_retire(_session: AsyncSession, _job_ids: Sequence[UUID]) -> int:
            message = "retire failed"
            raise RuntimeError(message)

        monkeypatch.setattr(invention_service, "decline_offer_candidates", broken_retire)

        with capture_logs(offer_service.LOGGER, logging.INFO) as records:
            await offer_service.request_offer(session, actor=actor, level=4, offer_id="offer:broken", prefetch=False)
            await offer_service.drain_offers()

        (ready,) = _delivered(actor)
        assert ready.exhausted is True
        (failed,) = logged_named(records, "offer_retire_failed")
        assert logged_text(failed, "actor") == actor
        assert logged_text(failed, "offer_id") == "offer:broken"
        assert _field(failed, "job_ids") == seeded
        (collected,) = logged_named(records, "offer_collected")
        assert _field(collected, "retired") == 0


class TestCollectionLog:
    """One ``offer_collected`` per collection run, every row-derived field from one read (#656)."""

    async def _collected(
        self,
        session: AsyncSession,
        monkeypatch: pytest.MonkeyPatch,
        actor: str,
        offer_id: str,
        seeded: Sequence[tuple[str, JobStatus]],
    ) -> logging.LogRecord:
        for motif_id, status in seeded:
            await _seed_candidate(session, actor, offer_id, motif_id, status)
        reads: list[str] = []
        read_rows = offer_service._candidate_jobs

        async def counted(session: AsyncSession, offer_id: str) -> list[InventionJob]:
            reads.append(offer_id)
            return await read_rows(session, offer_id)

        with capture_logs(offer_service.LOGGER, logging.INFO) as records:
            await offer_service.request_offer(session, actor=actor, level=4, offer_id=offer_id, prefetch=False)
            # After ``request_offer`` returns: it reads the rows itself, and its
            # collection task has not run yet.
            monkeypatch.setattr(offer_service, "_candidate_jobs", counted)
            await offer_service.drain_offers()

        assert reads == [offer_id]
        (collected,) = logged_named(records, "offer_collected")
        assert logged_text(collected, "actor") == actor
        assert logged_text(collected, "offer_id") == offer_id
        waited = _field(collected, "waited_s")
        assert isinstance(waited, float)
        assert waited >= 0
        assert _field(collected, "candidate_jobs") == len(seeded)
        ready, unfinished = _field(collected, "ready"), _field(collected, "unfinished")
        assert isinstance(ready, int)
        assert isinstance(unfinished, int)
        assert ready + unfinished <= len(seeded)
        assert _field(collected, "exhausted") == (ready == 0)
        return collected

    @staticmethod
    def _outcome(record: logging.LogRecord) -> dict[str, object]:
        names = ("ready", "unfinished", "retired", "deadline_hit", "exhausted")
        return {name: _field(record, name) for name in names}

    @pytest.mark.asyncio
    @pytest.mark.usefixtures("impatient")
    async def test_every_candidate_ready(
        self, session: AsyncSession, actor_factory: Callable[[], str], monkeypatch: pytest.MonkeyPatch
    ) -> None:
        seeded = [(DODGE_THEN_STRIKE, JobStatus.OFFERED), (PARRY_THEN_STRIKE, JobStatus.OFFERED)]
        record = await self._collected(session, monkeypatch, actor_factory(), "offer:log-ready", seeded)

        assert self._outcome(record) == {
            "ready": 2,
            "unfinished": 0,
            "retired": 0,
            "deadline_hit": False,
            "exhausted": False,
        }

    @pytest.mark.asyncio
    @pytest.mark.usefixtures("impatient")
    async def test_capped_with_a_partial_menu(
        self, session: AsyncSession, actor_factory: Callable[[], str], monkeypatch: pytest.MonkeyPatch
    ) -> None:
        seeded = [(DODGE_THEN_STRIKE, JobStatus.OFFERED), (PARRY_THEN_STRIKE, JobStatus.RUNNING)]
        record = await self._collected(session, monkeypatch, actor_factory(), "offer:log-partial", seeded)

        assert self._outcome(record) == {
            "ready": 1,
            "unfinished": 1,
            "retired": 0,
            "deadline_hit": True,
            "exhausted": False,
        }

    @pytest.mark.asyncio
    @pytest.mark.usefixtures("impatient")
    async def test_exhausted(
        self, session: AsyncSession, actor_factory: Callable[[], str], monkeypatch: pytest.MonkeyPatch
    ) -> None:
        seeded = [(DODGE_THEN_STRIKE, JobStatus.RUNNING), (PARRY_THEN_STRIKE, JobStatus.QUEUED)]
        record = await self._collected(session, monkeypatch, actor_factory(), "offer:log-exhausted", seeded)

        assert self._outcome(record) == {
            "ready": 0,
            "unfinished": 2,
            "retired": 2,
            "deadline_hit": True,
            "exhausted": True,
        }

    @pytest.mark.asyncio
    @pytest.mark.usefixtures("impatient")
    async def test_collected_line_renders_through_the_plain_formatter(
        self, session: AsyncSession, actor_factory: Callable[[], str], monkeypatch: pytest.MonkeyPatch
    ) -> None:
        """The real ``offer_collected`` record, formatted as a plain launch prints it (#666)."""
        actor = actor_factory()
        seeded = [(DODGE_THEN_STRIKE, JobStatus.OFFERED), (PARRY_THEN_STRIKE, JobStatus.RUNNING)]
        record = await self._collected(session, monkeypatch, actor, "offer:log-render", seeded)

        line = PlainExtrasFormatter(PLAIN_LOG_FORMAT).format(record)

        assert line.startswith(f"INFO {offer_service.LOGGER.name}: offer_collected ")
        for field in (
            "candidate_jobs=2",
            "ready=1",
            "unfinished=1",
            "deadline_hit=True",
            "exhausted=False",
            "retired=0",
        ):
            assert field in line
        assert re.search(r"waited_s=\d+\.\d+", line)
        assert "offer_id=offer:log-render" in line
        assert f"actor={body_service.actor_ref(actor)}" in line
        assert actor not in line


@pytest.mark.usefixtures("configured_engine")
class TestOfferPriority:
    """Offer candidates take the next free model-call slot, and cannot hold other work past the window (#656).

    Every test parks real mining jobs on both shared slots with ``GatedClient``
    and reads who reached the model in what order from one ``arrivals`` list.
    """

    @pytest.mark.asyncio
    async def test_an_offer_takes_the_next_free_slot_ahead_of_queued_mining(
        self, session: AsyncSession, actor_factory: Callable[[], str], monkeypatch: pytest.MonkeyPatch
    ) -> None:
        actor = actor_factory()
        arrivals: list[str] = []
        mining = _serve_mining(monkeypatch, arrivals, count=3)
        offer_client = _serve(monkeypatch, GatedClient(valid_response(), label="offer", arrivals=arrivals))
        semaphore = invention_service.model_call_semaphore()

        try:
            await _park_mining(session, mining[0], actor_factory())
            await _park_mining(session, mining[1], actor_factory())
            await mining_service.enqueue(session, actor_factory(), MINING_WORLD, mining_events())
            await _wait_until(lambda: semaphore.waiting == 1)
            await _track(session, actor, DODGE_THEN_STRIKE, 9.0)
            await offer_service.request_offer(session, actor=actor, level=4, offer_id="offer:first", prefetch=False)
            await _wait_until(lambda: semaphore.waiting == 2)

            mining[0].release()
            await asyncio.wait_for(offer_client.entered.wait(), timeout=GATE_TIMEOUT_S)

            assert arrivals == ["mining-1", "mining-2", "offer"]
            assert mining[2].calls == 0
        finally:
            await _release_all([*mining, offer_client])

    @pytest.mark.asyncio
    async def test_a_stream_of_fresh_offers_cannot_hold_mining_past_the_window(
        self, session: AsyncSession, actor_factory: Callable[[], str], monkeypatch: pytest.MonkeyPatch
    ) -> None:
        """R2, on the gate's own clock: no real elapsed time decides who is admitted."""
        clock = FakeClock()
        monkeypatch.setitem(
            invention_service._MODEL_CALL_SEMAPHORES,
            asyncio.get_running_loop(),
            PrioritySemaphore(invention_service.MAX_INVENTION_JOBS_IN_FLIGHT, clock=clock),
        )
        semaphore = invention_service.model_call_semaphore()
        monkeypatch.setattr(semaphore, "offer_window_s", 10.0)
        first, second = actor_factory(), actor_factory()
        arrivals: list[str] = []
        mining = _serve_mining(monkeypatch, arrivals, count=3)
        offer_a = GatedClient(valid_response(), label="offer-a", arrivals=arrivals)
        offer_b = GatedClient(valid_response(), label="offer-b", arrivals=arrivals)

        try:
            await _park_mining(session, mining[0], actor_factory())
            await _park_mining(session, mining[1], actor_factory())
            await mining_service.enqueue(session, actor_factory(), MINING_WORLD, mining_events())
            await _wait_until(lambda: semaphore.waiting == 1)
            _serve(monkeypatch, offer_a)
            await _track(session, first, DODGE_THEN_STRIKE, 9.0)
            await offer_service.request_offer(session, actor=first, level=4, offer_id="offer:a", prefetch=False)
            await _wait_until(lambda: semaphore.waiting == 2)

            # With the clock frozen at 0, offer A outranks the waiting mining job.
            mining[0].release()
            await asyncio.wait_for(offer_a.entered.wait(), timeout=GATE_TIMEOUT_S)
            clock.advance(11.0)

            # A fresh offer B, stamped at 11, against a mining job that has waited 11.
            _serve(monkeypatch, offer_b)
            await _track(session, second, DODGE_THEN_STRIKE, 9.0)
            await offer_service.request_offer(session, actor=second, level=4, offer_id="offer:b", prefetch=False)
            await _wait_until(lambda: semaphore.waiting == 2)

            offer_a.release()
            await asyncio.wait_for(mining[2].entered.wait(), timeout=GATE_TIMEOUT_S)

            assert arrivals[-1] == "mining-3"
            assert offer_b.calls == 0
        finally:
            await _release_all([*mining, offer_a, offer_b])

    @pytest.mark.asyncio
    async def test_a_retired_slot_waiting_candidate_is_demoted_and_skips_its_call(
        self, session: AsyncSession, actor_factory: Callable[[], str], monkeypatch: pytest.MonkeyPatch
    ) -> None:
        """R3 + R2: the decline demotes the waiter at once, and its re-check passes the slot straight on."""
        actor = actor_factory()
        arrivals: list[str] = []
        mining = _serve_mining(monkeypatch, arrivals, count=3)
        offer_client = _serve(monkeypatch, GatedClient(valid_response(), label="offer", arrivals=arrivals))
        semaphore = invention_service.model_call_semaphore()

        try:
            await _park_mining(session, mining[0], actor_factory())
            await _park_mining(session, mining[1], actor_factory())
            await _track(session, actor, DODGE_THEN_STRIKE, 9.0)
            await offer_service.request_offer(session, actor=actor, level=4, offer_id="offer:retired", prefetch=False)
            await _await_statuses(session, "offer:retired", [JobStatus.RUNNING])
            await _wait_until(lambda: semaphore.waiting == 1)
            # Enqueued after the offer, so the demoted offer waiter is still first in line.
            await mining_service.enqueue(session, actor_factory(), MINING_WORLD, mining_events())
            await _wait_until(lambda: semaphore.waiting == 2)

            with capture_logs(invention_service.LOGGER, logging.INFO) as records:
                await offer_service.resolve_offer_choice(
                    session, offer_id="offer:retired", skill_id=None, declined=True
                )
                assert semaphore.waiting_at(SlotPriority.OFFER) == 0

                mining[0].release()
                await asyncio.wait_for(mining[2].entered.wait(), timeout=GATE_TIMEOUT_S)
        finally:
            await _release_all([*mining, offer_client])

        (row,) = await _jobs(session, "offer:retired")
        assert offer_client.calls == 0
        assert row.status == JobStatus.DECLINED
        assert row.response_json is None
        assert "invention_offer_candidate_skipped" in logged_events(records)
        assert arrivals[-1] == "mining-3"
