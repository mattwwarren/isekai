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
from collections.abc import Callable

import pytest
from sqlalchemy import select
from sqlalchemy.ext.asyncio import AsyncSession
from sqlmodel import col

from isekai_oracle.balance import check
from isekai_oracle.balance.check import ACCEPTED
from isekai_oracle.contract.common import Verb
from isekai_oracle.db import session as db_session
from isekai_oracle.invention import service as invention_service
from isekai_oracle.models.invention_job import InventionJob, JobStatus
from isekai_oracle.models.motif_tracker_state import MotifTrackerState
from isekai_oracle.models.verb_proficiency import VerbProficiency
from isekai_oracle.services import link_service, offer_service
from isekai_oracle.tests.helpers.effects import make_skill
from isekai_oracle.tests.helpers.invention import StubClient, _serve, _skill_count, valid_response, verdict
from isekai_oracle.tests.helpers.logs import capture_logs, logged_events, logged_text

DODGE_THEN_STRIKE = "dodge_then_strike"
PARRY_THEN_STRIKE = "parry_then_strike"
CROWD_INTIMIDATE = "crowd_intimidate"
SNEAK_OBSERVE = "sneak_observe"
DODGE_BURST = "dodge_burst"
"""The first shipped motif, in id order, whose pattern names ``dodge`` -- which
is what the verb fallback is specified to pick."""


@pytest.fixture(autouse=True)
def accept_every_skill(monkeypatch: pytest.MonkeyPatch) -> None:
    monkeypatch.setattr(check, "check_balance", lambda *_a, **_k: verdict(ACCEPTED, 0.01))


@pytest.fixture
def impatient(monkeypatch: pytest.MonkeyPatch) -> None:
    """Collapse the collection deadline so a test does not wait fifteen seconds."""
    monkeypatch.setattr(offer_service, "OFFER_DEADLINE_S", 0.5)
    monkeypatch.setattr(offer_service, "OFFER_POLL_INTERVAL_S", 0.01)


async def _seed_candidate(session: AsyncSession, actor: str, offer_id: str, motif_id: str, status: JobStatus) -> None:
    """A candidate row in a state the collection loop has to read, without running a job.

    The deadline cases are seeded rather than raced. A test that has to get a
    real model call to land inside a shortened deadline is a test whose verdict
    depends on how loaded the machine is; what these pin is what collection does
    with a candidate that has not finished, which is a property of the rows.
    """
    skill = make_skill(None) if status is JobStatus.OFFERED else None
    session.add(
        InventionJob(
            actor=actor,
            motif_id=motif_id,
            offer_id=offer_id,
            status=status,
            response_json=None if skill is None else {"skill": skill.model_dump(mode="json", by_alias=True)},
            skill_id=None if skill is None else skill.id,
        )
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
        release = asyncio.Event()

        class _BlockingClient:
            async def complete(self, _prompt: str) -> str:
                await release.wait()
                return valid_response()

        _serve(monkeypatch, _BlockingClient())
        await _track(session, actor, DODGE_THEN_STRIKE, 9.0)
        await offer_service.request_offer(session, actor=actor, level=4, offer_id="offer:straggle", prefetch=False)
        await _await_statuses(session, "offer:straggle", [JobStatus.RUNNING])

        await offer_service.resolve_offer_choice(session, offer_id="offer:straggle", skill_id=None, declined=True)
        assert [job.status for job in await _jobs(session, "offer:straggle")] == [JobStatus.DECLINED]

        release.set()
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
        release = asyncio.Event()

        class _BlockingClient:
            async def complete(self, _prompt: str) -> str:
                await release.wait()
                return valid_response()

        _serve(monkeypatch, _BlockingClient())
        await _track(session, actor, DODGE_THEN_STRIKE, 9.0)
        await offer_service.request_offer(session, actor=actor, level=4, offer_id="offer:reopen", prefetch=False)
        await _await_statuses(session, "offer:reopen", [JobStatus.RUNNING])
        await offer_service.resolve_offer_choice(session, offer_id="offer:reopen", skill_id=None, declined=True)
        release.set()
        await _settle()
        _delivered(actor)

        await offer_service.request_offer(session, actor=actor, level=4, offer_id="offer:reopen", prefetch=False)
        await _settle()

        assert _delivered(actor) == []
        assert [job.status for job in await _jobs(session, "offer:reopen")] == [JobStatus.DECLINED]
