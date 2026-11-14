"""Picking an upgrade candidate, the race it can lose, and the enqueue that builds one (RFC 0017 A4).

A pick grants the child from the row alone (no model call) and retires its parents in the
grant's own transaction. A pick whose parent went since the menu was built fails only that row,
so the level-up is not spent on nothing. ``enqueue_upgrade_candidate`` refuses a parent that is
missing, another actor's, evolved or busy, logs why, and leaves no row lock behind.

D-LLM: every model call here is a ``StubClient``; balance is accepted.
"""

from __future__ import annotations

import logging
from datetime import UTC, datetime

import pytest
from sqlalchemy import delete, select, update
from sqlalchemy.ext.asyncio import AsyncSession, async_sessionmaker
from sqlmodel import col

from isekai_oracle.contract.link_offer import OfferCandidate
from isekai_oracle.contract.skill import Skill
from isekai_oracle.domain.skill_progress import FUSE_PAIR_COUNT
from isekai_oracle.invention import service as invention_service
from isekai_oracle.models.activity_log import ActivityLog
from isekai_oracle.models.invention_job import InventionJob, JobStatus
from isekai_oracle.models.skill import GrantedSkill
from isekai_oracle.services import link_service, offer_service, offer_upgrade_service, skill_service
from isekai_oracle.tests.helpers.invention import StubClient, _serve, valid_response
from isekai_oracle.tests.helpers.logs import capture_logs, logged_list, logged_named, logged_text
from isekai_oracle.tests.integration.support.captures import pin_world_flavor
from isekai_oracle.tests.integration.support.crossing_bank import seed_bank_row
from isekai_oracle.tests.integration.support.invention import patch_accepting_balance
from isekai_oracle.tests.integration.support.offers import _offer_rows, _request, _unfinished_job
from isekai_oracle.tests.integration.support.skills import (
    PAIR_EPOCH,
    GrantSkillFactory,
    _held_ids,
    pair_counts,
    seed_pair_count,
    skill_row_is_locked,
)

pytestmark = pytest.mark.asyncio

DODGE_THEN_STRIKE = "dodge_then_strike"
PARRY_THEN_STRIKE = "parry_then_strike"
SNEAK_OBSERVE = "sneak_observe"
TRAINED = 30.0


@pytest.fixture(autouse=True)
def pinned_world_flavor(monkeypatch: pytest.MonkeyPatch) -> None:
    pin_world_flavor(monkeypatch)


@pytest.fixture(autouse=True)
def accept_every_skill(monkeypatch: pytest.MonkeyPatch) -> None:
    patch_accepting_balance(monkeypatch)


@pytest.fixture
def model(monkeypatch: pytest.MonkeyPatch) -> StubClient:
    return _serve(monkeypatch, StubClient(valid_response()))


def _upgrade(candidates: tuple[Skill, ...]) -> OfferCandidate:
    (candidate,) = [c for c in candidates if isinstance(c, OfferCandidate) and c.upgrade is not None]
    return candidate


def _plain(candidates: tuple[Skill, ...]) -> list[Skill]:
    return [c for c in candidates if not (isinstance(c, OfferCandidate) and c.upgrade is not None)]


async def _pick(
    session: AsyncSession, offer_id: str, skill_id: str, entry: offer_service.EntryPick | None = None
) -> None:
    await offer_service.resolve_offer_choice(
        session, offer_id=offer_id, skill_id=skill_id, declined=False, entry=entry
    )


async def _audits(session: AsyncSession, resource_type: str) -> list[ActivityLog]:
    session.expire_all()
    result = await session.execute(select(ActivityLog).where(col(ActivityLog.resource_type) == resource_type))
    return list(result.scalars().all())


async def _evolve_offer(
    session: AsyncSession, actor: str, grant_skill: GrantSkillFactory, offer_id: str
) -> link_service.OfferReady:
    """One trained skill and two banked motifs: one evolve upgrade and two new skills."""
    await grant_skill(actor, id="skill:parent", proficiency=TRAINED)
    await seed_bank_row(session, actor, SNEAK_OBSERVE, score=9.0)
    await seed_bank_row(session, actor, "dodge_burst", score=8.0)
    return await _request(session, actor, offer_id, reads_upgrades=True)


async def _fuse_offer(
    session: AsyncSession, actor: str, grant_skill: GrantSkillFactory, offer_id: str
) -> link_service.OfferReady:
    await grant_skill(actor, id="skill:a-elder", motif_id=DODGE_THEN_STRIKE, granted_at=PAIR_EPOCH)
    await grant_skill(actor, id="skill:b-younger", motif_id=PARRY_THEN_STRIKE, granted_at=PAIR_EPOCH.replace(minute=1))
    await seed_pair_count(session, actor, "skill:a-elder", "skill:b-younger", FUSE_PAIR_COUNT)
    await seed_bank_row(session, actor, SNEAK_OBSERVE, score=9.0)
    return await _request(session, actor, offer_id, reads_upgrades=True)


class TestTheEvolvePick:
    async def test_it_grants_with_no_model_call_and_retires_the_parent(
        self, session: AsyncSession, actor: str, grant_skill: GrantSkillFactory, model: StubClient
    ) -> None:
        await grant_skill(actor, id="skill:partner", motif_id=PARRY_THEN_STRIKE)
        await seed_pair_count(session, actor, "skill:parent", "skill:partner", 2)
        ready = await _evolve_offer(session, actor, grant_skill, "offer:pick:evolve")
        held_before = await skill_service.held_skill_count(session, actor)
        calls = model.calls
        candidate = _upgrade(ready.candidates)

        await _pick(session, "offer:pick:evolve", candidate.id)

        assert model.calls == calls
        held = await _held_ids(session, actor)
        assert candidate.id in held
        assert "skill:parent" not in held
        assert await pair_counts(session, actor) == {}
        (audit,) = await _audits(session, invention_service.EVOLUTION_RETIREMENT_RESOURCE_TYPE)
        assert audit.details["reason"] == "evolution_pick"
        assert [snapshot["id"] for snapshot in audit.details["skills"]] == ["skill:parent"]
        statuses = {job.skill_id: job.status for job in await _offer_rows(session, "offer:pick:evolve")}
        assert statuses.pop(candidate.id) is JobStatus.GRANTED
        assert set(statuses.values()) == {JobStatus.DECLINED}
        assert await skill_service.held_skill_count(session, actor) == held_before

    async def test_the_grant_frame_retires_the_parent(
        self, session: AsyncSession, actor: str, grant_skill: GrantSkillFactory, model: StubClient
    ) -> None:
        ready = await _evolve_offer(session, actor, grant_skill, "offer:pick:owed")
        candidate = _upgrade(ready.candidates)

        await _pick(session, "offer:pick:owed", candidate.id)

        owed = {grant.skill.id: grant for grant in await link_service.undispatched_grants(session, [actor])}
        assert owed[candidate.id].retires == ("skill:parent",)


class TestTheFusePick:
    async def test_it_retires_both_parents_with_no_model_call(
        self, session: AsyncSession, actor: str, grant_skill: GrantSkillFactory, model: StubClient
    ) -> None:
        ready = await _fuse_offer(session, actor, grant_skill, "offer:pick:fuse")
        calls = model.calls
        candidate = _upgrade(ready.candidates)

        await _pick(session, "offer:pick:fuse", candidate.id)

        assert model.calls == calls
        held = await _held_ids(session, actor)
        assert "skill:a-elder" not in held
        assert "skill:b-younger" not in held
        assert len(await _audits(session, invention_service.FUSION_RETIREMENT_RESOURCE_TYPE)) == 1
        owed = {grant.skill.id: grant for grant in await link_service.undispatched_grants(session, [actor])}
        assert owed[candidate.id].retires == ("skill:a-elder", "skill:b-younger")


class TestAStalePick:
    """The chosen row fails, its siblings stay offered, and a sibling pick still grants (decision 12)."""

    async def _assert_stale(
        self, session: AsyncSession, offer_id: str, candidate: OfferCandidate, records: list[logging.LogRecord]
    ) -> None:
        rows = {job.skill_id: job for job in await _offer_rows(session, offer_id)}
        chosen = rows.pop(candidate.id)
        assert chosen.status is JobStatus.FAILED
        assert "skill:parent" in (chosen.error or "")
        assert {job.status for job in rows.values()} == {JobStatus.OFFERED}
        (lost,) = logged_named(records, "offer_grant_lost")
        assert logged_text(lost, "reason") == "parent_gone"
        assert logged_named(records, "offer_resolved") == []
        assert logged_named(records, "offer_choice_already_resolved") == []
        transitions = await _audits(session, invention_service.INVENTION_JOB_TRANSITION_RESOURCE)
        assert [audit for audit in transitions if audit.details.get("job_id") == str(chosen.id)] == []

    async def _assert_a_sibling_still_grants(
        self, session: AsyncSession, actor: str, offer_id: str, sibling: Skill
    ) -> None:
        await _pick(session, offer_id, sibling.id)
        assert sibling.id in await _held_ids(session, actor)

    async def test_a_parent_deleted_between_listing_and_pick(
        self, session: AsyncSession, actor: str, grant_skill: GrantSkillFactory, model: StubClient
    ) -> None:
        ready = await _evolve_offer(session, actor, grant_skill, "offer:stale:gone")
        candidate = _upgrade(ready.candidates)
        await session.execute(delete(GrantedSkill).where(col(GrantedSkill.id) == "skill:parent"))
        await session.commit()

        with capture_logs(offer_service.LOGGER, logging.INFO) as records:
            await _pick(session, "offer:stale:gone", candidate.id)

        await self._assert_stale(session, "offer:stale:gone", candidate, records)
        await self._assert_a_sibling_still_grants(session, actor, "offer:stale:gone", _plain(ready.candidates)[0])

    async def test_a_parent_passively_evolved_between_listing_and_pick(
        self, session: AsyncSession, actor: str, grant_skill: GrantSkillFactory, model: StubClient
    ) -> None:
        ready = await _evolve_offer(session, actor, grant_skill, "offer:stale:stamped")
        candidate = _upgrade(ready.candidates)
        await session.execute(
            update(GrantedSkill).where(col(GrantedSkill.id) == "skill:parent").values(evolved_at=datetime.now(UTC))
        )
        await session.commit()

        with capture_logs(offer_service.LOGGER, logging.INFO) as records:
            await _pick(session, "offer:stale:stamped", candidate.id)

        await self._assert_stale(session, "offer:stale:stamped", candidate, records)
        assert "skill:parent" in await _held_ids(session, actor)

    async def test_two_offers_naming_one_parent_the_second_pick_is_stale(
        self, session: AsyncSession, actor: str, grant_skill: GrantSkillFactory, model: StubClient
    ) -> None:
        first = await _evolve_offer(session, actor, grant_skill, "offer:stale:one")
        second = await _request(session, actor, "offer:stale:two", reads_upgrades=True)
        await _pick(session, "offer:stale:one", _upgrade(first.candidates).id)
        candidate = _upgrade(second.candidates)

        with capture_logs(offer_service.LOGGER, logging.INFO) as records:
            await _pick(session, "offer:stale:two", candidate.id)

        await self._assert_stale(session, "offer:stale:two", candidate, records)


class TestARefusedPick:
    @pytest.mark.parametrize(
        "refusal",
        [(False, True, "not_declared"), (True, False, "not_hosted")],
        ids=["not-declared", "not-hosted"],
    )
    @pytest.mark.usefixtures("model")
    async def test_it_is_a_no_op_and_a_legitimate_pick_still_works(
        self, session: AsyncSession, actor: str, grant_skill: GrantSkillFactory, refusal: tuple[bool, bool, str]
    ) -> None:
        reads_upgrades, hosted, reason = refusal
        ready = await _evolve_offer(session, actor, grant_skill, "offer:refused")
        candidate = _upgrade(ready.candidates)
        refused = offer_service.EntryPick(
            hosted_actors=frozenset({actor} if hosted else {"player:other"}), reads_upgrades=reads_upgrades
        )

        with capture_logs(offer_service.LOGGER, logging.INFO) as records:
            await _pick(session, "offer:refused", candidate.id, refused)

        (record,) = logged_named(records, "offer_choice_unknown_skill")
        assert logged_text(record, "reason") == reason
        assert {job.status for job in await _offer_rows(session, "offer:refused")} == {JobStatus.OFFERED}
        assert "skill:parent" in await _held_ids(session, actor)

        await _pick(session, "offer:refused", candidate.id, offer_service.EntryPick(hosted_actors=frozenset({actor})))

        assert candidate.id in await _held_ids(session, actor)


@pytest.mark.usefixtures("parked_invention_jobs")
class TestEnqueueUpgradeCandidate:
    async def _skipped(
        self, session: AsyncSession, actor: str, parents: list[str], offer_id: str = "offer:enq"
    ) -> logging.LogRecord:
        with capture_logs(invention_service.LOGGER, logging.INFO) as records:
            job_id = await invention_service.enqueue_upgrade_candidate(session, actor, parents, offer_id=offer_id)
        assert job_id is None
        (record,) = logged_named(records, "offer_upgrade_skipped")
        assert (logged_text(record, "actor"), logged_text(record, "offer_id")) == (actor, offer_id)
        assert logged_list(record, "parent_ids") == parents
        return record

    async def test_a_missing_parent_is_unavailable(
        self, session: AsyncSession, session_maker: async_sessionmaker[AsyncSession], actor: str
    ) -> None:
        record = await self._skipped(session, actor, ["skill:missing"])

        assert logged_text(record, "reason") == "parent_unavailable"
        assert await skill_row_is_locked(session_maker, "skill:missing") is False

    async def test_another_actors_parent_is_unavailable(
        self,
        session: AsyncSession,
        session_maker: async_sessionmaker[AsyncSession],
        actor: str,
        grant_skill: GrantSkillFactory,
    ) -> None:
        await grant_skill("player:someone-else", id="skill:theirs", proficiency=TRAINED)

        record = await self._skipped(session, actor, ["skill:theirs"])

        assert logged_text(record, "reason") == "parent_unavailable"
        assert await skill_row_is_locked(session_maker, "skill:theirs") is False

    async def test_an_evolved_parent_is_unavailable(
        self,
        session: AsyncSession,
        session_maker: async_sessionmaker[AsyncSession],
        actor: str,
        grant_skill: GrantSkillFactory,
    ) -> None:
        await grant_skill(actor, id="skill:stamped", proficiency=TRAINED, evolved_at=datetime.now(UTC))

        record = await self._skipped(session, actor, ["skill:stamped"])

        assert logged_text(record, "reason") == "parent_unavailable"
        assert await skill_row_is_locked(session_maker, "skill:stamped") is False

    @pytest.mark.parametrize("busy_offer", ["offer:other", None], ids=["another-offer", "no-offer"])
    async def test_a_parent_named_by_an_unfinished_job_is_busy(
        self,
        session: AsyncSession,
        session_maker: async_sessionmaker[AsyncSession],
        actor: str,
        grant_skill: GrantSkillFactory,
        busy_offer: str | None,
    ) -> None:
        await grant_skill(actor, id="skill:busy", proficiency=TRAINED)
        await _unfinished_job(session, actor, "skill:busy", None, offer_id=busy_offer)

        record = await self._skipped(session, actor, ["skill:busy"])

        assert logged_text(record, "reason") == "parent_busy"
        assert await skill_row_is_locked(session_maker, "skill:busy") is False

    async def test_a_sibling_of_the_same_offer_does_not_block(
        self,
        session: AsyncSession,
        session_maker: async_sessionmaker[AsyncSession],
        actor: str,
        grant_skill: GrantSkillFactory,
    ) -> None:
        await grant_skill(actor, id="skill:shared", proficiency=TRAINED)
        await _unfinished_job(session, actor, "skill:shared", None, offer_id="offer:enq")

        with capture_logs(invention_service.LOGGER, logging.INFO) as records:
            job_id = await invention_service.enqueue_upgrade_candidate(
                session, actor, ["skill:shared"], offer_id="offer:enq"
            )

        assert job_id is not None
        assert logged_named(records, "offer_upgrade_skipped") == []
        job = await session.get(InventionJob, job_id, populate_existing=True)
        assert job is not None
        assert (job.actor, job.parent_skill_id, job.offer_id) == (actor, "skill:shared", "offer:enq")
        assert await skill_row_is_locked(session_maker, "skill:shared") is False

    async def test_enqueue_upgrades_skips_a_refusal_and_holds_no_lock(
        self,
        session: AsyncSession,
        session_maker: async_sessionmaker[AsyncSession],
        actor: str,
        grant_skill: GrantSkillFactory,
    ) -> None:
        """The refused first option's parent sorts after the second's, so a held lock would be out of order."""
        await grant_skill(actor, id="skill:z-busy", proficiency=TRAINED)
        await grant_skill(actor, id="skill:a-free", proficiency=TRAINED)
        await _unfinished_job(session, actor, "skill:z-busy", None)
        options = [
            offer_upgrade_service.UpgradeOption("evolve", ("skill:z-busy",)),
            offer_upgrade_service.UpgradeOption("evolve", ("skill:a-free",)),
        ]

        job_ids = await offer_upgrade_service.enqueue_upgrades(
            session, offer_upgrade_service.UpgradeSlots(actor, "offer:mixed", options, 2)
        )

        assert len(job_ids) == 1
        (row,) = [job for job in await _offer_rows(session, "offer:mixed")]
        assert row.parent_skill_id == "skill:a-free"
        for skill_id in ("skill:z-busy", "skill:a-free"):
            assert await skill_row_is_locked(session_maker, skill_id) is False
