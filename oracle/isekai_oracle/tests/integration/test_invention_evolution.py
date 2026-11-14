"""Evolving a skill into a child of itself (RFC 0001 A6).

The grant path (A5) and the evolution path share one state machine and one job
table; the only difference is the ``parent_skill_id`` on the row, which is what
supplies the lineage A5 hardcoded to empty. Depth is not decoration: it feeds
``compute_budget``, so a third-generation skill is allowed to be stronger than
a first-generation one.

Since RFC 0017 A4 (R1) the passive evolution's child replaces its parent in the
grant's own transaction, with a ``skill_evolution_retirement`` audit row; a legacy
bare ``evolve_id`` pick still keeps its parent (R4).
"""

from __future__ import annotations

import json

import pytest
from sqlalchemy import select
from sqlalchemy.ext.asyncio import AsyncSession
from sqlmodel import col

from isekai_oracle.balance import check
from isekai_oracle.core.config import settings
from isekai_oracle.invention import service
from isekai_oracle.models.activity_log import ActivityLog
from isekai_oracle.models.invention_job import InventionJob
from isekai_oracle.models.model_call import ModelCallKind
from isekai_oracle.models.skill import GrantedSkill
from isekai_oracle.skills import budget
from isekai_oracle.tests.helpers.effects import make_skill_doc
from isekai_oracle.tests.helpers.invention import (
    WORLD_FLAVOR,
    StubClient,
    make_crossing,
    model_calls_for,
    verdict,
)
from isekai_oracle.tests.integration.support.credit import _fire
from isekai_oracle.tests.integration.support.invention import _job_count
from isekai_oracle.tests.integration.support.skills import GrantSkillFactory, _evolved_at


@pytest.fixture(autouse=True)
def pinned_world_flavor(monkeypatch: pytest.MonkeyPatch) -> None:
    monkeypatch.setattr(settings, "world_flavor", WORLD_FLAVOR)


@pytest.fixture(autouse=True)
def enabled_passive_retirement(monkeypatch: pytest.MonkeyPatch) -> None:
    monkeypatch.setenv(service.PASSIVE_EVOLUTION_RETIREMENT_ACTORS_ENV, "*")


@pytest.fixture
def accept_everything(monkeypatch: pytest.MonkeyPatch) -> None:
    monkeypatch.setattr(check, "check_balance", lambda *_a, **_k: verdict(check.ACCEPTED, 0.01))


@pytest.fixture
def serve_a_valid_response(monkeypatch: pytest.MonkeyPatch) -> None:
    monkeypatch.setattr(service, "default_model_client", lambda: StubClient(json.dumps(make_skill_doc())))


@pytest.fixture
def recorded_budgets(monkeypatch: pytest.MonkeyPatch) -> list[tuple[int, int]]:
    """Every ``(difficulty_tier, lineage_depth)`` pair the budget was computed for."""
    calls: list[tuple[int, int]] = []
    real = budget.compute_budget

    def spy(difficulty_tier: int, lineage_depth: int) -> float:
        calls.append((difficulty_tier, lineage_depth))
        return real(difficulty_tier, lineage_depth)

    monkeypatch.setattr(budget, "compute_budget", spy)
    return calls


async def _granted_for(session: AsyncSession, actor: str) -> list[GrantedSkill]:
    result = await session.execute(
        select(GrantedSkill).where(col(GrantedSkill.actor) == actor).order_by(col(GrantedSkill.granted_at))
    )
    return list(result.scalars().all())


@pytest.mark.usefixtures("accept_everything", "serve_a_valid_response")
class TestEnqueuePickedEvolution:
    """``enqueue_picked_evolution``: the menu's pick, with the passive route's gate and job shape (RFC 0015 A4)."""

    @pytest.mark.asyncio
    async def test_it_writes_a_job_carrying_the_parent_and_the_offer_in_its_evidence(
        self, session: AsyncSession, grant_skill: GrantSkillFactory
    ) -> None:
        parent = await grant_skill("player:picked", proficiency=30.0)

        job_id = await service.enqueue_picked_evolution(session, parent, offer_id="offer:picked:1")
        await service.drain_jobs()

        job = await session.get(InventionJob, job_id, populate_existing=True)
        assert job is not None
        assert job.parent_skill_id == parent.id
        assert job.actor == "player:picked"
        assert job.motif_id == parent.motif_id
        assert job.offer_id is None
        assert service.crossing_from_json(job.crossing_json).event_ids == ("offer:offer:picked:1",)

    @pytest.mark.asyncio
    async def test_it_stamps_the_parent_and_keeps_it(
        self, session: AsyncSession, grant_skill: GrantSkillFactory
    ) -> None:
        parent = await grant_skill("player:picked-stamp", proficiency=30.0)

        await service.enqueue_picked_evolution(session, parent, offer_id="offer:picked:2")
        await service.drain_jobs()

        reloaded = await session.get(GrantedSkill, parent.id, populate_existing=True)
        assert reloaded is not None
        assert reloaded.evolved_at is not None
        assert reloaded.dormant is False
        children = [row for row in await _granted_for(session, "player:picked-stamp") if row.id != parent.id]
        assert [child.skill_json["lineage"] for child in children] == [[parent.id]]

    @pytest.mark.asyncio
    async def test_it_is_recorded_as_an_evolution_call(
        self, session: AsyncSession, grant_skill: GrantSkillFactory
    ) -> None:
        parent = await grant_skill("player:picked-kind", proficiency=30.0)

        job_id = await service.enqueue_picked_evolution(session, parent, offer_id="offer:picked:3")
        await service.drain_jobs()

        assert job_id is not None
        rows = await model_calls_for(session, job_id)
        assert [row.kind for row in rows] == [ModelCallKind.EVOLUTION]

    @pytest.mark.asyncio
    async def test_a_parent_that_already_evolved_is_refused_and_writes_no_job(
        self, session: AsyncSession, grant_skill: GrantSkillFactory
    ) -> None:
        parent = await grant_skill("player:picked-twice", proficiency=30.0)
        assert await service.enqueue_picked_evolution(session, parent, offer_id="offer:picked:4") is not None

        assert await service.enqueue_picked_evolution(session, parent, offer_id="offer:picked:4") is None
        await service.drain_jobs()

        assert await _job_count(session, "player:picked-twice") == 1


@pytest.mark.usefixtures("accept_everything", "serve_a_valid_response")
class TestEnqueueEvolution:
    @pytest.mark.asyncio
    async def test_it_writes_a_job_carrying_the_parent(
        self, session: AsyncSession, grant_skill: GrantSkillFactory
    ) -> None:
        parent = await grant_skill("player:evolve")

        job_id = await service.enqueue_evolution(session, parent, _fire("player:evolve"))
        await service.drain_jobs()

        job = await session.get(InventionJob, job_id, populate_existing=True)
        assert job is not None
        assert job.parent_skill_id == parent.id
        assert job.actor == "player:evolve"

    @pytest.mark.asyncio
    async def test_an_evolution_call_is_recorded_as_an_evolution(
        self, session: AsyncSession, grant_skill: GrantSkillFactory
    ) -> None:
        """Same job table as a first-generation grant, so ``kind`` is the only discriminator."""
        parent = await grant_skill("player:evolve-kind")

        job_id = await service.enqueue_evolution(session, parent, _fire("player:evolve-kind"))
        await service.drain_jobs()

        assert job_id is not None
        rows = await model_calls_for(session, job_id)
        assert len(rows) == 1
        assert rows[0].kind is ModelCallKind.EVOLUTION
        assert rows[0].job_id == job_id
        assert rows[0].backfill_job_id is None

    @pytest.mark.asyncio
    async def test_the_child_carries_the_parent_in_its_lineage(
        self, session: AsyncSession, grant_skill: GrantSkillFactory
    ) -> None:
        parent = await grant_skill("player:lineage")

        await service.enqueue_evolution(session, parent, _fire("player:lineage"))
        await service.drain_jobs()

        children = [row for row in await _granted_for(session, "player:lineage") if row.id != parent.id]
        assert len(children) == 1
        assert children[0].skill_json["lineage"] == [parent.id]

    @pytest.mark.asyncio
    async def test_the_parent_is_replaced_by_the_child(
        self, session: AsyncSession, grant_skill: GrantSkillFactory
    ) -> None:
        """RFC 0017 A4 (R1): the passive evolution's child replaces its parent, with one audit row."""
        parent = await grant_skill("player:keep", proficiency=80.0)
        parent_id = parent.id

        await service.enqueue_evolution(session, parent, _fire("player:keep"))
        await service.drain_jobs()

        session.expire_all()
        assert await session.get(GrantedSkill, parent_id) is None
        (child,) = await _granted_for(session, "player:keep")
        assert child.skill_json["lineage"] == [parent_id]
        audits = (
            (
                await session.execute(
                    select(ActivityLog).where(
                        col(ActivityLog.resource_type) == service.EVOLUTION_RETIREMENT_RESOURCE_TYPE
                    )
                )
            )
            .scalars()
            .all()
        )
        assert [audit.details["skills"][0]["id"] for audit in audits] == [parent_id]

    @pytest.mark.asyncio
    async def test_lineage_chains_across_three_generations(
        self, session: AsyncSession, grant_skill: GrantSkillFactory
    ) -> None:
        first = await grant_skill("player:three")

        await service.enqueue_evolution(session, first, _fire("player:three"))
        await service.drain_jobs()
        second = next(row for row in await _granted_for(session, "player:three") if row.id != first.id)

        await service.enqueue_evolution(session, second, _fire("player:three"))
        await service.drain_jobs()
        third = next(row for row in await _granted_for(session, "player:three") if row.id not in {first.id, second.id})

        assert second.skill_json["lineage"] == [first.id]
        assert third.skill_json["lineage"] == [first.id, second.id]

    @pytest.mark.asyncio
    async def test_a_plain_grant_still_records_no_parent(self, session: AsyncSession) -> None:
        job_id = await service.enqueue(session, make_crossing(actor="player:plain"))
        await service.drain_jobs()

        job = await session.get(InventionJob, job_id, populate_existing=True)
        assert job is not None
        assert job.parent_skill_id is None


@pytest.mark.usefixtures("accept_everything", "serve_a_valid_response")
class TestLineageDepthReachesTheBudget:
    @pytest.mark.asyncio
    async def test_a_first_generation_grant_is_judged_at_depth_zero(
        self, session: AsyncSession, recorded_budgets: list[tuple[int, int]]
    ) -> None:
        await service.enqueue(session, make_crossing(actor="player:depth0", difficulty_tier=1))
        await service.drain_jobs()

        assert recorded_budgets == [(1, 0)]

    @pytest.mark.asyncio
    async def test_a_child_is_judged_at_depth_one(
        self, session: AsyncSession, grant_skill: GrantSkillFactory, recorded_budgets: list[tuple[int, int]]
    ) -> None:
        parent = await grant_skill("player:depth1")

        await service.enqueue_evolution(session, parent, _fire("player:depth1"))
        await service.drain_jobs()

        assert [depth for _tier, depth in recorded_budgets] == [1]

    @pytest.mark.asyncio
    async def test_a_grandchild_is_judged_at_depth_two(
        self, session: AsyncSession, grant_skill: GrantSkillFactory, recorded_budgets: list[tuple[int, int]]
    ) -> None:
        parent = await grant_skill("player:depth2", lineage=("skill:ancestor",))

        await service.enqueue_evolution(session, parent, _fire("player:depth2"))
        await service.drain_jobs()

        assert [depth for _tier, depth in recorded_budgets] == [2]

    @pytest.mark.asyncio
    async def test_depth_buys_a_larger_budget(self) -> None:
        """The discriminator: depth is not bookkeeping, it changes what the validator allows."""
        assert budget.compute_budget(1, 2) > budget.compute_budget(1, 0)


@pytest.mark.usefixtures("accept_everything", "serve_a_valid_response")
class TestEvolutionIsEnqueuedAtMostOnce:
    @pytest.mark.asyncio
    async def test_the_first_enqueue_stamps_evolved_at(
        self, session: AsyncSession, grant_skill: GrantSkillFactory
    ) -> None:
        parent = await grant_skill("player:once")
        assert parent.evolved_at is None

        await service.enqueue_evolution(session, parent, _fire("player:once"))

        # Read before the drain: since RFC 0017 A4 (R1) the grant deletes the parent.
        assert await _evolved_at(session, parent.id) is not None
        await service.drain_jobs()

    @pytest.mark.asyncio
    async def test_a_second_enqueue_on_an_already_evolved_parent_is_refused(
        self, session: AsyncSession, grant_skill: GrantSkillFactory
    ) -> None:
        parent = await grant_skill("player:twice")

        first = await service.enqueue_evolution(session, parent, _fire("player:twice"))
        second = await service.enqueue_evolution(session, parent, _fire("player:twice"))
        await service.drain_jobs()

        assert first is not None
        assert second is None
        assert await _job_count(session, "player:twice") == 1

    @pytest.mark.asyncio
    async def test_a_refused_enqueue_grants_nothing(
        self, session: AsyncSession, grant_skill: GrantSkillFactory
    ) -> None:
        parent = await grant_skill("player:refused")

        await service.enqueue_evolution(session, parent, _fire("player:refused"))
        await service.drain_jobs()
        after_first = len(await _granted_for(session, "player:refused"))

        await service.enqueue_evolution(session, parent, _fire("player:refused"))
        await service.drain_jobs()

        assert len(await _granted_for(session, "player:refused")) == after_first

    @pytest.mark.asyncio
    async def test_a_failed_job_still_leaves_the_parent_stamped(
        self, session: AsyncSession, grant_skill: GrantSkillFactory, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        """Stamping at enqueue, not at grant, is what closes the double-enqueue race.

        The cost is that a rejected evolution does not re-open the door. That
        is the deliberate trade: a skill that already spent its one evolution
        on a refused answer is safer than one that can queue a second job
        while the first is still in flight.
        """
        monkeypatch.setattr(service, "default_model_client", lambda: StubClient("I would rather not."))
        parent = await grant_skill("player:failed")

        await service.enqueue_evolution(session, parent, _fire("player:failed"))
        await service.drain_jobs()

        reloaded = await session.get(GrantedSkill, parent.id, populate_existing=True)
        assert reloaded is not None
        assert reloaded.evolved_at is not None
        assert await service.enqueue_evolution(session, reloaded, _fire("player:failed")) is None
