"""A fusion that does not land leaves both parents held (RFC 0015 A5, acceptance 3).

The parents are deleted in the fused skill's grant transaction and nowhere else, so a rejected job, a
failed one, a bound that cuts the call, a parent lost to a death and a grant whose claim was stolen all
end with both parents held and no fused skill. A fusion that does land leaves one audit row holding both
parents as they were locked, and the lineage tree places the child under both.

D-LLM: no test here reaches a model; ``StubClient``, ``GatedClient`` and their subclasses only.
"""

from __future__ import annotations

import asyncio
import json
import logging
from http import HTTPStatus

import pytest
from httpx import AsyncClient
from sqlalchemy import select, update
from sqlalchemy.ext.asyncio import AsyncSession, async_sessionmaker
from sqlmodel import col

from isekai_oracle.contract.common import EffectOp
from isekai_oracle.core.config import INVENTION_JOB_BOUND_ERROR_KEY, settings
from isekai_oracle.domain.skill_progress import FUSE_PAIR_COUNT
from isekai_oracle.invention import service as invention_service
from isekai_oracle.models.activity_log import ActivityLog
from isekai_oracle.models.invention_job import InventionJob, JobStatus
from isekai_oracle.models.skill import GrantedSkill
from isekai_oracle.services import body_service, offer_service, skill_pair_service, skill_service
from isekai_oracle.tests.helpers.effects import make_simple, make_skill_doc
from isekai_oracle.tests.helpers.invention import (
    DRAIN_TIMEOUT_S,
    GATE_TIMEOUT_S,
    HELD_BOUND_S,
    WORLD_FLAVOR,
    GatedClient,
    StubClient,
    _serve,
    release_and_drain,
    valid_response,
)
from isekai_oracle.tests.helpers.logs import capture_logs, logged_events, logged_named, logged_text
from isekai_oracle.tests.integration.support.invention import patch_accepting_balance
from isekai_oracle.tests.integration.support.offers import _jobs, _request, _resolve
from isekai_oracle.tests.integration.support.runs import death
from isekai_oracle.tests.integration.support.skills import (
    GrantSkillFactory,
    pair_counts,
    seed_fused_child,
    seed_runnable_pair,
)

ELDER, YOUNGER = "skill:elder", "skill:younger"
PAIR = (ELDER, YOUNGER)


@pytest.fixture(autouse=True)
def pinned_world_flavor(monkeypatch: pytest.MonkeyPatch) -> None:
    monkeypatch.setattr(settings, "world_flavor", WORLD_FLAVOR)


@pytest.fixture(autouse=True)
def accept_every_skill(monkeypatch: pytest.MonkeyPatch) -> None:
    patch_accepting_balance(monkeypatch)


def _pick(actor: str) -> offer_service.EntryPick:
    return offer_service.EntryPick(hosted_actors=frozenset({actor}), fuse_ids=PAIR)


async def _pick_the_pair(session: AsyncSession, actor: str, offer_id: str) -> None:
    """List the offer, then pick the pair; the job is scheduled with whatever client is being served."""
    ready = await _request(session, actor, offer_id)
    assert ready.fuse == (PAIR,)
    await _resolve(session, ready.offer_id, _pick(actor))


async def _held_ids(session: AsyncSession, actor: str) -> list[str]:
    result = await session.execute(
        select(col(GrantedSkill.id)).where(col(GrantedSkill.actor) == actor).order_by(col(GrantedSkill.id))
    )
    return list(result.scalars().all())


async def _fusion_audits(session: AsyncSession) -> list[ActivityLog]:
    result = await session.execute(
        select(ActivityLog).where(col(ActivityLog.resource_type) == invention_service.FUSION_RETIREMENT_RESOURCE_TYPE)
    )
    return list(result.scalars().all())


async def _only_job(session: AsyncSession, actor: str) -> InventionJob:
    (job,) = await _jobs(session, actor)
    return job


class _TrainingClient(StubClient):
    """Commits more proficiency on both parents through a session of its own before it answers.

    What ``credit_fires`` does while a model call that can last minutes is in flight: the job's
    session loaded the parents before the call, so only a refreshing lock reads these values.
    """

    def __init__(self, session_maker: async_sessionmaker[AsyncSession], reply: str) -> None:
        super().__init__(reply)
        self._session_maker = session_maker

    async def complete(self, prompt: str) -> str:
        async with self._session_maker() as other:
            await other.execute(
                update(GrantedSkill).where(col(GrantedSkill.id).in_(PAIR)).values(proficiency=77.0, use_count=123.0)
            )
            await other.commit()
        return await super().complete(prompt)


class _DyingClient(StubClient):
    """Kills the player through a session of its own before it answers, so both parents are dropped mid-call."""

    def __init__(self, session_maker: async_sessionmaker[AsyncSession], actor: str, reply: str) -> None:
        super().__init__(reply)
        self._session_maker = session_maker
        self._actor = actor

    async def complete(self, prompt: str) -> str:
        async with self._session_maker() as other:
            await skill_service.apply_player_death(
                other, death(self._actor, kept_skills=[]), replay_key=f"replay:{self._actor}:fuse"
            )
        return await super().complete(prompt)


@pytest.mark.usefixtures("no_model")
class TestAFusionThatDoesNotLand:
    async def _assert_both_parents_held(self, session: AsyncSession, actor: str) -> None:
        assert await _held_ids(session, actor) == [ELDER, YOUNGER]
        assert await _fusion_audits(session) == []
        assert await pair_counts(session, actor) == {PAIR: FUSE_PAIR_COUNT}

    async def test_a_rejected_fusion_leaves_both_parents_held_and_grants_nothing(
        self, session: AsyncSession, actor: str, grant_skill: GrantSkillFactory, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        await seed_runnable_pair(session, actor, grant_skill)
        out_of_clamp = make_simple(target="verb.strike.power", op=EffectOp.MUL, value=50.0)
        _serve(monkeypatch, StubClient(json.dumps(make_skill_doc([out_of_clamp]))))

        await _pick_the_pair(session, actor, "offer:fuse:fail:1")
        await invention_service.drain_jobs()

        assert (await _only_job(session, actor)).status is JobStatus.REJECTED
        await self._assert_both_parents_held(session, actor)

    async def test_a_failed_fusion_leaves_both_parents_held(
        self, session: AsyncSession, actor: str, grant_skill: GrantSkillFactory, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        await seed_runnable_pair(session, actor, grant_skill)
        _serve(monkeypatch, StubClient(ConnectionError("model down")))

        await _pick_the_pair(session, actor, "offer:fuse:fail:2")
        await invention_service.drain_jobs()

        assert (await _only_job(session, actor)).status is JobStatus.FAILED
        await self._assert_both_parents_held(session, actor)

    async def test_a_fusion_job_bound_timeout_leaves_both_parents_held(
        self, session: AsyncSession, actor: str, grant_skill: GrantSkillFactory, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        await seed_runnable_pair(session, actor, grant_skill)
        monkeypatch.setattr(settings, "invention_job_bound_s", HELD_BOUND_S)
        client = _serve(monkeypatch, GatedClient(valid_response()))

        try:
            await _pick_the_pair(session, actor, "offer:fuse:fail:3")
            await asyncio.wait_for(client.entered.wait(), GATE_TIMEOUT_S)
            await asyncio.wait_for(invention_service.drain_jobs(), DRAIN_TIMEOUT_S)
        finally:
            await release_and_drain([client], invention_service.drain_jobs)

        job = await _only_job(session, actor)
        assert job.status is JobStatus.FAILED
        assert INVENTION_JOB_BOUND_ERROR_KEY in (job.error or "")
        await self._assert_both_parents_held(session, actor)

    async def test_a_parent_deleted_by_death_mid_call_fails_the_job_through_the_fusion_parent_gone_handler(
        self,
        session: AsyncSession,
        session_maker: async_sessionmaker[AsyncSession],
        actor: str,
        grant_skill: GrantSkillFactory,
        monkeypatch: pytest.MonkeyPatch,
    ) -> None:
        await seed_runnable_pair(session, actor, grant_skill)
        _serve(monkeypatch, _DyingClient(session_maker, actor, valid_response()))

        with capture_logs(logging.getLogger(invention_service.__name__), logging.INFO) as records:
            await _pick_the_pair(session, actor, "offer:fuse:fail:4")
            await invention_service.drain_jobs()

        job = await _only_job(session, actor)
        assert job.status is JobStatus.FAILED
        assert "no longer held" in (job.error or "")
        assert "invention_job_crashed" not in logged_events(records)
        (failed,) = logged_named(records, "invention_job_failed")
        assert logged_text(failed, "actor") == actor
        assert await _held_ids(session, actor) == []
        assert await _fusion_audits(session) == []
        transitions = await session.execute(
            select(ActivityLog).where(
                col(ActivityLog.resource_type) == invention_service.INVENTION_JOB_TRANSITION_RESOURCE,
                col(ActivityLog.resource_id) == job.id,
            )
        )
        assert len(transitions.scalars().all()) == 1

    @pytest.mark.usefixtures("parked_invention_jobs")
    async def test_a_parent_missing_at_work_start_fails_the_job(
        self, session: AsyncSession, actor: str, grant_skill: GrantSkillFactory
    ) -> None:
        await seed_runnable_pair(session, actor, grant_skill)
        await _pick_the_pair(session, actor, "offer:fuse:fail:5")
        job = await _only_job(session, actor)
        job_id = job.id
        await session.delete(await session.get(GrantedSkill, ELDER))
        await session.commit()

        client = StubClient(valid_response())
        await invention_service.run_job(job_id, client)

        reloaded = await _only_job(session, actor)
        assert reloaded.status is JobStatus.FAILED
        assert ELDER in (reloaded.error or "")
        assert client.calls == 0
        assert await _held_ids(session, actor) == [YOUNGER]

    @pytest.mark.usefixtures("stolen_claim")
    async def test_a_lost_grant_claim_rolls_back_the_parent_deletes(
        self, session: AsyncSession, actor: str, grant_skill: GrantSkillFactory, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        await seed_runnable_pair(session, actor, grant_skill)
        _serve(monkeypatch, StubClient(valid_response()))

        with capture_logs(logging.getLogger(invention_service.__name__), logging.INFO) as records:
            await _pick_the_pair(session, actor, "offer:fuse:fail:6")
            await invention_service.drain_jobs()

        assert len(logged_named(records, "invention_job_claim_lost")) == 1
        await self._assert_both_parents_held(session, actor)


@pytest.mark.usefixtures("no_model")
class TestAFusionThatLands:
    async def test_a_successful_fusion_writes_one_skill_fusion_retirement_audit_row_with_both_parents_snapshots(
        self, session: AsyncSession, actor: str, grant_skill: GrantSkillFactory, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        await seed_runnable_pair(session, actor, grant_skill)
        _serve(monkeypatch, StubClient(valid_response()))

        await _pick_the_pair(session, actor, "offer:fuse:land:1")
        await invention_service.drain_jobs()

        job = await _only_job(session, actor)
        (audit,) = await _fusion_audits(session)
        details = audit.details
        assert job.status is JobStatus.GRANTED
        assert audit.resource_id == job.id
        assert details["reason"] == "fusion"
        assert details["job_id"] == str(job.id)
        assert details["actor_ref"] == body_service.actor_ref(actor)
        assert [snapshot["id"] for snapshot in details["skills"]] == [ELDER, YOUNGER]
        assert len(await _held_ids(session, actor)) == 1

    async def test_the_retirement_audit_snapshots_the_parents_as_locked_not_as_the_job_session_loaded_them(
        self,
        session: AsyncSession,
        session_maker: async_sessionmaker[AsyncSession],
        actor: str,
        grant_skill: GrantSkillFactory,
        monkeypatch: pytest.MonkeyPatch,
    ) -> None:
        await seed_runnable_pair(session, actor, grant_skill)
        _serve(monkeypatch, _TrainingClient(session_maker, valid_response()))

        await _pick_the_pair(session, actor, "offer:fuse:land:2")
        await invention_service.drain_jobs()

        (audit,) = await _fusion_audits(session)
        snapshots = audit.details["skills"]
        assert [(snapshot["proficiency"], snapshot["use_count"]) for snapshot in snapshots] == [(77.0, 123.0)] * 2

    async def test_the_failed_job_does_not_block_a_later_pick_of_the_same_pair(
        self, session: AsyncSession, actor: str, grant_skill: GrantSkillFactory, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        await seed_runnable_pair(session, actor, grant_skill)
        _serve(monkeypatch, StubClient(ConnectionError("model down")))
        await _pick_the_pair(session, actor, "offer:fuse:land:3")
        await invention_service.drain_jobs()
        assert await skill_pair_service.fusable_pairs(session, actor) == [PAIR]

        _serve(monkeypatch, StubClient(valid_response()))
        await _pick_the_pair(session, actor, "offer:fuse:land:4")
        await invention_service.drain_jobs()

        statuses = sorted(job.status for job in await _jobs(session, actor))
        assert statuses == [JobStatus.FAILED, JobStatus.GRANTED]
        assert len(await _held_ids(session, actor)) == 1


async def test_lineage_tree_places_a_fused_child_under_both_parents_and_an_evolve_child_under_one(
    session: AsyncSession, client: AsyncClient, actor: str, grant_skill: GrantSkillFactory
) -> None:
    child = await seed_fused_child(session, actor, grant_skill)
    await grant_skill(actor, id="skill:grand", lineage=["skill:root", "skill:mid"])

    tree = await skill_service.lineage_tree(session, actor)
    response = await client.get(f"/worlds/{settings.world_id}/actors/{actor}/skills")

    expected = {ELDER: [child], YOUNGER: [child], "skill:mid": ["skill:grand"]}
    assert tree == expected
    assert response.status_code == HTTPStatus.OK
    assert response.json()["lineage"] == expected
