"""The passive mid-fight evolution replaces its parent (RFC 0017 A4, R1); a legacy pick keeps it (R4).

The retire is computed in ``invention.service._resolve_ancestry`` from the job's persisted
evidence (real event ids, not ``offer:``) and applied in the grant's own transaction, with one
``skill_evolution_retirement`` audit row. The grant frame's ``retires`` is re-derived on every
send by ``skill_pair_service.retired_parents``.

D-LLM: every model call here is a ``StubClient``; balance is accepted.
"""

from __future__ import annotations

import json

import pytest
from sqlalchemy import delete, select
from sqlalchemy.ext.asyncio import AsyncSession
from sqlmodel import col

from isekai_oracle.balance import check
from isekai_oracle.db import session as db_session
from isekai_oracle.domain.skill_progress import EVOLUTION_THRESHOLD, use_count_from_proficiency
from isekai_oracle.invention import service
from isekai_oracle.models.activity_log import ActivityLog
from isekai_oracle.models.invention_job import InventionJob, JobStatus
from isekai_oracle.models.skill import GrantedSkill
from isekai_oracle.services import link_service, skill_pair_service, skill_service
from isekai_oracle.tests.helpers.effects import make_skill_doc
from isekai_oracle.tests.helpers.invention import StubClient, _serve, verdict
from isekai_oracle.tests.helpers.invention_actors import ADMITTED_ACTORS
from isekai_oracle.tests.integration.support.captures import pin_world_flavor
from isekai_oracle.tests.integration.support.credit import _fire
from isekai_oracle.tests.integration.support.invention import patch_accepting_balance
from isekai_oracle.tests.integration.support.skills import (
    GrantSkillFactory,
    SeededJob,
    _evolved_at,
    _held_ids,
    pair_counts,
    seed_evolved_child,
    seed_fused_child,
    seed_pair_count,
)

pytestmark = pytest.mark.asyncio

PARRY_THEN_STRIKE = "parry_then_strike"


@pytest.fixture(autouse=True)
def pinned_world_flavor(monkeypatch: pytest.MonkeyPatch) -> None:
    pin_world_flavor(monkeypatch)


@pytest.fixture(autouse=True)
def enabled_passive_retirement(monkeypatch: pytest.MonkeyPatch) -> None:
    monkeypatch.setenv(service.PASSIVE_EVOLUTION_RETIREMENT_ACTORS_ENV, "*")


@pytest.fixture
def accepted(monkeypatch: pytest.MonkeyPatch) -> StubClient:
    patch_accepting_balance(monkeypatch)
    return _serve(monkeypatch, StubClient(json.dumps(make_skill_doc())))


async def _retirements(session: AsyncSession) -> list[ActivityLog]:
    session.expire_all()
    result = await session.execute(
        select(ActivityLog).where(col(ActivityLog.resource_type) == service.EVOLUTION_RETIREMENT_RESOURCE_TYPE)
    )
    return list(result.scalars().all())


async def _job(session: AsyncSession, actor: str) -> InventionJob:
    session.expire_all()
    result = await session.execute(select(InventionJob).where(col(InventionJob.actor) == actor))
    jobs: list[InventionJob] = list(result.scalars().all())
    (job,) = jobs
    return job


@pytest.mark.usefixtures("accepted")
class TestThePassiveRouteRetiresItsParent:
    @pytest.mark.parametrize("mode", ["disabled", "dry_run"])
    async def test_retirement_rollout_gate_preserves_the_parent_until_enabled(
        self,
        session: AsyncSession,
        actor: str,
        grant_skill: GrantSkillFactory,
        monkeypatch: pytest.MonkeyPatch,
        mode: str,
    ) -> None:
        if mode == "disabled":
            monkeypatch.delenv(service.PASSIVE_EVOLUTION_RETIREMENT_ACTORS_ENV)
        else:
            monkeypatch.setenv(service.PASSIVE_EVOLUTION_RETIREMENT_DRY_RUN_ENV, "true")
        parent = await grant_skill(actor, id="skill:rollout-parent", proficiency=80.0)

        await service.enqueue_evolution(session, parent, _fire(actor))
        await service.drain_jobs()

        assert await _evolved_at(session, parent.id) is not None
        assert parent.id in await _held_ids(session, actor)
        assert await _retirements(session) == []

    async def test_the_child_replaces_the_parent_in_one_commit(
        self, session: AsyncSession, actor: str, grant_skill: GrantSkillFactory
    ) -> None:
        parent = await grant_skill(actor, id="skill:parent", proficiency=80.0)
        await grant_skill(actor, id="skill:partner", motif_id=PARRY_THEN_STRIKE)
        await seed_pair_count(session, actor, "skill:parent", "skill:partner", 3)
        held = await skill_service.held_skill_count(session, actor)

        await service.enqueue_evolution(session, parent, _fire(actor))
        await service.drain_jobs()

        job = await _job(session, actor)
        job_id, child_id = job.id, job.skill_id
        assert job.status is JobStatus.GRANTED
        ids = await _held_ids(session, actor)
        assert "skill:parent" not in ids
        assert child_id in ids
        assert await pair_counts(session, actor) == {}
        assert await skill_service.held_skill_count(session, actor) == held
        (audit,) = await _retirements(session)
        assert audit.details["reason"] == "evolution"
        assert audit.details["job_id"] == str(job_id)
        assert [snapshot["id"] for snapshot in audit.details["skills"]] == ["skill:parent"]

    async def test_the_childs_proficiency_starts_at_zero_and_the_parents_survives_only_in_the_audit(
        self, session: AsyncSession, actor: str, grant_skill: GrantSkillFactory
    ) -> None:
        """Decision 11 point 7: the stated consequence, pinned."""
        parent = await grant_skill(actor, id="skill:parent", proficiency=80.0)

        await service.enqueue_evolution(session, parent, _fire(actor))
        await service.drain_jobs()

        job = await _job(session, actor)
        child = await session.get(GrantedSkill, job.skill_id, populate_existing=True)
        assert child is not None
        assert child.proficiency == 0.0
        (audit,) = await _retirements(session)
        assert audit.details["skills"][0]["proficiency"] == pytest.approx(80.0)

    @pytest.mark.parametrize("holder", ADMITTED_ACTORS)
    async def test_through_credit_fires(
        self, session: AsyncSession, grant_skill: GrantSkillFactory, holder: str
    ) -> None:
        below = EVOLUTION_THRESHOLD - 1.0
        await grant_skill(holder, id="skill:parent", proficiency=below, use_count=use_count_from_proficiency(below))

        await skill_service.credit_fires(session, [_fire(holder)])
        await service.drain_jobs()

        assert "skill:parent" not in await _held_ids(session, holder)
        assert len(await _retirements(session)) == 1

    @pytest.mark.usefixtures("parked_invention_jobs")
    async def test_a_parent_already_gone_at_the_start_grants_with_no_retire(
        self, session: AsyncSession, actor: str, grant_skill: GrantSkillFactory
    ) -> None:
        parent = await grant_skill(actor, id="skill:parent", proficiency=80.0)
        job_id = await service.enqueue_evolution(session, parent, _fire(actor))
        assert job_id is not None
        await session.execute(delete(GrantedSkill).where(col(GrantedSkill.id) == "skill:parent"))
        await session.commit()

        await service.run_job(job_id)

        assert (await _job(session, actor)).status is JobStatus.GRANTED
        assert await _retirements(session) == []


class TestFailures:
    async def test_a_rejected_evolution_keeps_the_parent_stamped(
        self, session: AsyncSession, actor: str, grant_skill: GrantSkillFactory, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        monkeypatch.setattr(check, "check_balance", lambda *_a, **_k: verdict(check.DOMINANT, 9.0))
        _serve(monkeypatch, StubClient(json.dumps(make_skill_doc())))
        parent = await grant_skill(actor, id="skill:parent", proficiency=80.0)

        await service.enqueue_evolution(session, parent, _fire(actor))
        await service.drain_jobs()

        assert (await _job(session, actor)).status is JobStatus.REJECTED
        assert await _held_ids(session, actor) == ["skill:parent"]
        assert await _evolved_at(session, "skill:parent") is not None
        assert await _retirements(session) == []

    async def test_a_parent_deleted_mid_call_fails_the_job(
        self, session: AsyncSession, actor: str, grant_skill: GrantSkillFactory, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        patch_accepting_balance(monkeypatch)

        class DeletingClient(StubClient):
            async def complete(self, prompt: str) -> str:
                async with db_session.async_session_maker() as other:
                    await other.execute(delete(GrantedSkill).where(col(GrantedSkill.id) == "skill:parent"))
                    await other.commit()
                return await super().complete(prompt)

        _serve(monkeypatch, DeletingClient(json.dumps(make_skill_doc())))
        parent = await grant_skill(actor, id="skill:parent", proficiency=80.0)

        await service.enqueue_evolution(session, parent, _fire(actor))
        await service.drain_jobs()

        job = await _job(session, actor)
        assert job.status is JobStatus.FAILED
        assert "no longer held" in (job.error or "")
        assert await _held_ids(session, actor) == []


class TestRetiredParents:
    async def test_every_arm(self, session: AsyncSession, actor: str, grant_skill: GrantSkillFactory) -> None:
        await grant_skill(actor, id="skill:still-held")
        passive = await seed_evolved_child(
            session, actor, grant_skill, "skill:gone", SeededJob(child_id="skill:passive")
        )
        pre_r1 = await seed_evolved_child(
            session, actor, grant_skill, "skill:still-held", SeededJob(child_id="skill:pre-r1")
        )
        upgrade = await seed_evolved_child(
            session, actor, grant_skill, "skill:still-held", SeededJob(child_id="skill:up", offer_id="offer:x")
        )
        legacy = await seed_evolved_child(
            session, actor, grant_skill, "skill:gone", SeededJob(child_id="skill:legacy", event_ids=("offer:x",))
        )
        fused = await seed_fused_child(session, actor, grant_skill, job=SeededJob(child_id="skill:fused"))
        fused_up = await seed_fused_child(
            session,
            actor,
            grant_skill,
            parents=("skill:e2", "skill:y2"),
            job=SeededJob(child_id="skill:fused-up", offer_id="offer:y"),
        )

        retires = await skill_pair_service.retired_parents(
            session, [passive, pre_r1, upgrade, legacy, fused, fused_up, "skill:still-held"]
        )

        assert retires == {
            passive: ("skill:gone",),
            upgrade: ("skill:still-held",),
            fused: ("skill:elder", "skill:younger"),
            fused_up: ("skill:e2", "skill:y2"),
        }

    async def test_the_passive_childs_grant_carries_retires_on_every_send(
        self, session: AsyncSession, actor: str, grant_skill: GrantSkillFactory
    ) -> None:
        child = await seed_evolved_child(session, actor, grant_skill, "skill:gone")

        owed = {grant.skill.id: grant for grant in await link_service.undispatched_grants(session, [actor])}
        resent = {
            grant.skill.id: grant for grant in await link_service._grants(session, [actor], include_dispatched=True)
        }

        assert owed[child].retires == ("skill:gone",)
        assert resent[child].retires == ("skill:gone",)


@pytest.mark.usefixtures("accepted")
class TestTheLegacyPickKeepsItsParent:
    async def test_r4(self, session: AsyncSession, actor: str, grant_skill: GrantSkillFactory) -> None:
        parent = await grant_skill(actor, id="skill:parent", proficiency=30.0)

        await service.enqueue_picked_evolution(session, parent, offer_id="legacy")
        await service.drain_jobs()

        job = await _job(session, actor)
        child_id = job.skill_id
        assert job.status is JobStatus.GRANTED
        assert child_id is not None
        assert "skill:parent" in await _held_ids(session, actor)
        assert await _evolved_at(session, "skill:parent") is not None
        assert await _retirements(session) == []
        assert await skill_pair_service.retired_parents(session, [child_id]) == {}
