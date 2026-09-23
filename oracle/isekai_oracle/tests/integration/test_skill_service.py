"""Skill proficiency, dormancy, evolution and selective decay against real Postgres (A6).

The math lives in ``domain/skill_progress`` and is pinned by
``tests/unit/domain/test_skill_progress``; what is asserted here is everything
that math cannot decide on its own -- which rows a fire reaches, what order the
locks are taken in, when the evolution job is enqueued, and that ``use_count``
and ``proficiency`` stay a consistent pair across a decay.

That last one is the subtle guarantee. Decay subtracts from ``proficiency``, but
the next credited fire is computed from ``use_count``; leaving the pair
inconsistent would let one fire silently undo a whole floor's decay debt.
"""

from __future__ import annotations

import asyncio
import json
import logging
from collections.abc import Iterable
from datetime import UTC, datetime

import pytest
from sqlalchemy import select
from sqlalchemy.ext.asyncio import AsyncSession
from sqlmodel import col

from isekai_oracle.contract.decay import DecayDistribution
from isekai_oracle.core.config import settings
from isekai_oracle.core.metrics import skill_proficiency_updates_total, vital_credit_updates_total
from isekai_oracle.domain import skill_progress
from isekai_oracle.domain.credit import use_count_from_proficiency as use_count_from_credit_proficiency
from isekai_oracle.domain.skill_progress import (
    DORMANCY_FLOOR,
    DORMANT_CREDIT_MULTIPLIER,
    EVOLUTION_THRESHOLD,
    skill_proficiency_from_use_count,
    use_count_from_proficiency,
)
from isekai_oracle.domain.vitals import vitals_decay_amount
from isekai_oracle.models.actor_progress import ActorProgress
from isekai_oracle.models.skill import GrantedSkill
from isekai_oracle.models.vital_credit import VitalCredit, VitalKind
from isekai_oracle.services import skill_service, stream_service
from isekai_oracle.tests.helpers.effects import make_skill_doc
from isekai_oracle.tests.helpers.events import make_ctx
from isekai_oracle.tests.helpers.invention import WORLD_FLAVOR, StubClient
from isekai_oracle.tests.helpers.logs import capture_logs, logged_events, logged_number, logged_text
from isekai_oracle.tests.integration.conftest import GrantSkillFactory, _fire, _job_count

GRANTABLE_MOTIF = "dodge_then_strike"
OTHER_MOTIF = "parry_then_strike"

CREDIT_LOG = "skill_proficiency_credited"
DEATH_LOG = "skill_decay_recorded"
DECAY_LOG = "skill_decay_applied"
RESET_LOG = "skill_decay_reset"
SACRIFICE_LOG = "skill_sacrifice_applied"
SACRIFICE_UNKNOWN_LOG = "panel_sacrifice_unknown_skill"
SACRIFICE_REPLAYED_LOG = "panel_sacrifice_replayed"
EVOLVE_LOG = "skill_evolution_enqueued"


@pytest.fixture(autouse=True)
def pinned_world_flavor(monkeypatch: pytest.MonkeyPatch) -> None:
    monkeypatch.setattr(settings, "world_flavor", WORLD_FLAVOR)


@pytest.fixture(autouse=True)
def no_live_model(monkeypatch: pytest.MonkeyPatch) -> None:
    """Evolution enqueues a real job; nothing here asserts on what the model answers."""
    monkeypatch.setattr(
        "isekai_oracle.invention.service.default_model_client",
        lambda: StubClient(json.dumps(make_skill_doc())),
    )


async def _reload(session: AsyncSession, skill: GrantedSkill) -> GrantedSkill:
    """Re-read one row through ``refresh`` rather than ``expire_all`` + ``get``.

    ``expire_all`` would also expire every *other* instance the test holds, and
    reading even ``.id`` off one of those afterwards fires a lazy load --
    synchronous IO inside an async test, which raises ``MissingGreenlet``
    rather than reloading. ``refresh`` is awaited, is scoped to the one row,
    and works on an instance a service's rollback already expired.
    """
    await session.refresh(skill)
    return skill


async def _pending_decay(session: AsyncSession, actor: str) -> float:
    row: ActorProgress | None = await session.get(ActorProgress, actor, populate_existing=True)
    assert row is not None
    pending: float = row.pending_decay
    return pending


class TestCreditFires:
    @pytest.mark.asyncio
    async def test_a_fire_credits_the_skill_its_motif_triggers(
        self, session: AsyncSession, grant_skill: GrantSkillFactory
    ) -> None:
        skill = await grant_skill("player:credit")

        deltas = await skill_service.credit_fires(session, [_fire("player:credit")])

        assert [delta.skill_id for delta in deltas] == [skill.id]
        reloaded = await _reload(session, skill)
        assert reloaded.use_count > 0.0
        assert reloaded.proficiency == pytest.approx(skill_proficiency_from_use_count(reloaded.use_count))

    @pytest.mark.asyncio
    async def test_a_fire_on_another_motif_credits_nothing(
        self, session: AsyncSession, grant_skill: GrantSkillFactory
    ) -> None:
        skill = await grant_skill("player:other-motif")

        deltas = await skill_service.credit_fires(session, [_fire("player:other-motif", motif_id=OTHER_MOTIF)])

        assert deltas == []
        assert (await _reload(session, skill)).use_count == pytest.approx(0.0)

    @pytest.mark.asyncio
    async def test_a_fire_credits_only_its_own_actor(
        self, session: AsyncSession, grant_skill: GrantSkillFactory
    ) -> None:
        mine = await grant_skill("player:mine")
        theirs = await grant_skill("player:theirs")

        await skill_service.credit_fires(session, [_fire("player:mine")])

        assert (await _reload(session, mine)).use_count > 0.0
        assert (await _reload(session, theirs)).use_count == pytest.approx(0.0)

    @pytest.mark.asyncio
    async def test_an_empty_batch_credits_nothing(self, session: AsyncSession) -> None:
        assert await skill_service.credit_fires(session, []) == []

    @pytest.mark.asyncio
    async def test_credit_is_difficulty_weighted(self, session: AsyncSession, grant_skill: GrantSkillFactory) -> None:
        """Two fires differing only in context must not credit the same amount."""
        hard_skill = await grant_skill("player:hard")
        easy_skill = await grant_skill("player:easy")

        await skill_service.credit_fires(
            session, [_fire("player:hard", ctx=make_ctx(hp_pct=5.0, enemies_in_range=4, telegraph_tier=3))]
        )
        await skill_service.credit_fires(
            session, [_fire("player:easy", target=None, ctx=make_ctx(enemies_in_range=0))]
        )

        assert (await _reload(session, hard_skill)).use_count > (await _reload(session, easy_skill)).use_count

    @pytest.mark.asyncio
    async def test_repeated_fires_converge_on_the_logistic_curve(
        self, session: AsyncSession, grant_skill: GrantSkillFactory
    ) -> None:
        skill = await grant_skill("player:converge")

        for _ in range(40):
            await skill_service.credit_fires(session, [_fire("player:converge")])

        reloaded = await _reload(session, skill)
        assert reloaded.proficiency == pytest.approx(skill_proficiency_from_use_count(reloaded.use_count))
        assert 0.0 < reloaded.proficiency < 100.0

    @pytest.mark.asyncio
    async def test_a_batch_credits_each_fire_in_it(
        self, session: AsyncSession, grant_skill: GrantSkillFactory
    ) -> None:
        one_fire = await grant_skill("player:batch-one")
        three_fires = await grant_skill("player:batch-three")

        singles = await skill_service.credit_fires(session, [_fire("player:batch-one")])
        triples = await skill_service.credit_fires(session, [_fire("player:batch-three") for _ in range(3)])

        assert len(singles) == 1
        assert len(triples) == 3
        assert (await _reload(session, three_fires)).use_count > (await _reload(session, one_fire)).use_count


class TestDormancy:
    @pytest.mark.asyncio
    async def test_a_dormant_skill_credits_double(self, session: AsyncSession, grant_skill: GrantSkillFactory) -> None:
        dormant = await grant_skill("player:dormant", dormant=True)
        awake = await grant_skill("player:awake", dormant=False)

        await skill_service.credit_fires(session, [_fire("player:dormant")])
        await skill_service.credit_fires(session, [_fire("player:awake")])

        assert (await _reload(session, dormant)).use_count == pytest.approx(
            DORMANT_CREDIT_MULTIPLIER * (await _reload(session, awake)).use_count
        )

    @pytest.mark.asyncio
    async def test_crossing_the_dormancy_floor_wakes_the_skill(
        self, session: AsyncSession, grant_skill: GrantSkillFactory
    ) -> None:
        just_below = DORMANCY_FLOOR - 1.0
        skill = await grant_skill(
            "player:wake",
            dormant=True,
            proficiency=just_below,
            use_count=use_count_from_proficiency(just_below),
        )

        for _ in range(20):
            await skill_service.credit_fires(session, [_fire("player:wake")])

        reloaded = await _reload(session, skill)
        assert reloaded.proficiency >= DORMANCY_FLOOR
        assert reloaded.dormant is False

    @pytest.mark.asyncio
    async def test_a_skill_still_below_the_floor_stays_dormant(
        self, session: AsyncSession, grant_skill: GrantSkillFactory
    ) -> None:
        """The discriminator for the test above: waking is the floor, not the fire."""
        skill = await grant_skill("player:still-asleep", dormant=True, proficiency=0.0, use_count=0.0)

        await skill_service.credit_fires(session, [_fire("player:still-asleep")])

        reloaded = await _reload(session, skill)
        assert reloaded.proficiency < DORMANCY_FLOOR
        assert reloaded.dormant is True

    @pytest.mark.asyncio
    async def test_a_dormant_skill_reaches_the_floor_no_slower_than_an_awake_one(
        self, session: AsyncSession, grant_skill: GrantSkillFactory
    ) -> None:
        """The comparative claim behind the multiplier: dormant recovery outpaces
        a skill starting from the same proficiency that was never dormant --
        not just "double credit" checked in isolation, as the test above does.

        Starts far below the floor with a low-difficulty (weight-1.0) event so a
        single fire cannot cross ``DORMANCY_FLOOR`` on its own for either skill --
        the gap the vacuous version of this test missed, where one fire crossed
        the floor regardless of the multiplier. Kill-checked by setting
        ``DORMANT_CREDIT_MULTIPLIER`` to 1.0: with that change this test fails,
        because dormant and awake then recover in the same number of fires.
        """
        start = 1.0
        low_difficulty = make_ctx(hp_pct=100.0, telegraph_tier=0, enemies_in_range=0)
        dormant = await grant_skill(
            "player:race-dormant",
            dormant=True,
            proficiency=start,
            use_count=use_count_from_proficiency(start),
        )
        awake = await grant_skill(
            "player:race-awake",
            dormant=False,
            proficiency=start,
            use_count=use_count_from_proficiency(start),
        )

        dormant_fires_to_recover: int | None = None
        awake_fires_to_recover: int | None = None
        for fire_number in range(1, 101):
            if dormant_fires_to_recover is None:
                await skill_service.credit_fires(session, [_fire("player:race-dormant", ctx=low_difficulty)])
                if (await _reload(session, dormant)).proficiency >= DORMANCY_FLOOR:
                    dormant_fires_to_recover = fire_number
            if awake_fires_to_recover is None:
                await skill_service.credit_fires(session, [_fire("player:race-awake", ctx=low_difficulty)])
                if (await _reload(session, awake)).proficiency >= DORMANCY_FLOOR:
                    awake_fires_to_recover = fire_number
            if dormant_fires_to_recover is not None and awake_fires_to_recover is not None:
                break

        assert dormant_fires_to_recover is not None
        assert awake_fires_to_recover is not None
        assert dormant_fires_to_recover < awake_fires_to_recover


class TestEvolutionThreshold:
    @pytest.mark.asyncio
    async def test_crossing_the_threshold_enqueues_exactly_one_evolution(
        self, session: AsyncSession, grant_skill: GrantSkillFactory
    ) -> None:
        just_below = EVOLUTION_THRESHOLD - 1.0
        skill = await grant_skill(
            "player:evolve-once",
            proficiency=just_below,
            use_count=use_count_from_proficiency(just_below),
        )

        await skill_service.credit_fires(session, [_fire("player:evolve-once")])

        assert (await _reload(session, skill)).proficiency >= EVOLUTION_THRESHOLD
        assert await _job_count(session, "player:evolve-once") == 1

    @pytest.mark.asyncio
    async def test_staying_above_the_threshold_does_not_enqueue_a_second(
        self, session: AsyncSession, grant_skill: GrantSkillFactory
    ) -> None:
        just_below = EVOLUTION_THRESHOLD - 1.0
        await grant_skill(
            "player:evolve-band",
            proficiency=just_below,
            use_count=use_count_from_proficiency(just_below),
        )

        for _ in range(5):
            await skill_service.credit_fires(session, [_fire("player:evolve-band")])

        assert await _job_count(session, "player:evolve-band") == 1

    @pytest.mark.asyncio
    async def test_a_skill_below_the_threshold_enqueues_nothing(
        self, session: AsyncSession, grant_skill: GrantSkillFactory
    ) -> None:
        await grant_skill("player:not-yet", proficiency=0.0, use_count=0.0)

        await skill_service.credit_fires(session, [_fire("player:not-yet")])

        assert await _job_count(session, "player:not-yet") == 0

    @pytest.mark.asyncio
    async def test_an_already_evolved_skill_is_not_enqueued_again(
        self, session: AsyncSession, grant_skill: GrantSkillFactory
    ) -> None:
        above = EVOLUTION_THRESHOLD + 5.0
        await grant_skill(
            "player:already",
            proficiency=above,
            use_count=use_count_from_proficiency(above),
            evolved_at=datetime.now(UTC),
        )

        await skill_service.credit_fires(session, [_fire("player:already")])

        assert await _job_count(session, "player:already") == 0


class TestSkillsForAndLineageTree:
    @pytest.mark.asyncio
    async def test_skills_for_returns_only_that_actors_rows(
        self, session: AsyncSession, grant_skill: GrantSkillFactory
    ) -> None:
        mine = await grant_skill("player:list")
        await grant_skill("player:not-list")

        rows = await skill_service.skills_for(session, "player:list")

        assert [row.id for row in rows] == [mine.id]

    @pytest.mark.asyncio
    async def test_skills_for_an_unknown_actor_is_empty(self, session: AsyncSession) -> None:
        assert await skill_service.skills_for(session, "player:nobody") == []

    @pytest.mark.asyncio
    async def test_lineage_tree_maps_each_parent_to_its_children(
        self, session: AsyncSession, grant_skill: GrantSkillFactory
    ) -> None:
        root = await grant_skill("player:tree", id="skill:root")
        child = await grant_skill("player:tree", id="skill:child", lineage=("skill:root",))
        grandchild = await grant_skill("player:tree", id="skill:grandchild", lineage=("skill:root", "skill:child"))

        tree = await skill_service.lineage_tree(session, "player:tree")

        assert tree == {root.id: [child.id], child.id: [grandchild.id]}

    @pytest.mark.asyncio
    async def test_a_flat_actor_has_an_empty_tree(self, session: AsyncSession, grant_skill: GrantSkillFactory) -> None:
        await grant_skill("player:flat")

        assert await skill_service.lineage_tree(session, "player:flat") == {}


class TestRecordDeath:
    @pytest.mark.asyncio
    async def test_it_stores_the_floors_debt(self, session: AsyncSession, grant_skill: GrantSkillFactory) -> None:
        await grant_skill("player:died")

        debt = await skill_service.record_death(session, "player:died", floor=3)

        assert debt.actor == "player:died"
        assert debt.floor == 3
        assert debt.pending_decay == pytest.approx(skill_progress.decay_debt(3))
        assert await _pending_decay(session, "player:died") == pytest.approx(debt.pending_decay)

    @pytest.mark.asyncio
    async def test_it_lists_every_granted_skills_current_proficiency(
        self, session: AsyncSession, grant_skill: GrantSkillFactory
    ) -> None:
        first = await grant_skill("player:snapshot", id="skill:a", proficiency=40.0)
        second = await grant_skill("player:snapshot", id="skill:b", proficiency=10.0)

        debt = await skill_service.record_death(session, "player:snapshot", floor=1)

        assert {snapshot.skill_id: snapshot.proficiency for snapshot in debt.skills} == {
            first.id: pytest.approx(40.0),
            second.id: pytest.approx(10.0),
        }

    @pytest.mark.asyncio
    async def test_an_actor_with_no_skills_still_owes_a_debt(self, session: AsyncSession) -> None:
        debt = await skill_service.record_death(session, "player:naked", floor=2)

        assert debt.skills == []
        assert debt.pending_decay > 0.0

    @pytest.mark.asyncio
    async def test_a_second_death_before_distribution_accumulates_the_debt(
        self, session: AsyncSession, grant_skill: GrantSkillFactory
    ) -> None:
        await grant_skill("player:double_died")

        first = await skill_service.record_death(session, "player:double_died", floor=1)
        second = await skill_service.record_death(session, "player:double_died", floor=1)

        expected = min(skill_progress.DECAY_CAP, first.pending_decay + skill_progress.decay_debt(1))
        assert second.pending_decay == pytest.approx(expected)
        assert await _pending_decay(session, "player:double_died") == pytest.approx(expected)

    @pytest.mark.asyncio
    async def test_accumulated_debt_is_capped(self, session: AsyncSession, grant_skill: GrantSkillFactory) -> None:
        await grant_skill("player:overdrawn")

        await skill_service.record_death(session, "player:overdrawn", floor=40)
        debt = await skill_service.record_death(session, "player:overdrawn", floor=40)

        assert debt.pending_decay == pytest.approx(skill_progress.DECAY_CAP)
        assert await _pending_decay(session, "player:overdrawn") == pytest.approx(skill_progress.DECAY_CAP)


class TestApplyDecay:
    @pytest.mark.asyncio
    async def test_it_subtracts_the_distributed_amounts(
        self, session: AsyncSession, grant_skill: GrantSkillFactory
    ) -> None:
        first = await grant_skill("player:spend", id="skill:x", proficiency=40.0)
        second = await grant_skill("player:spend", id="skill:y", proficiency=30.0)
        debt = await skill_service.record_death(session, "player:spend", floor=0)

        await skill_service.apply_decay(
            session,
            DecayDistribution(actor="player:spend", distribution={first.id: 6.0, second.id: debt.pending_decay - 6.0}),
        )

        assert (await _reload(session, first)).proficiency == pytest.approx(34.0)
        assert (await _reload(session, second)).proficiency == pytest.approx(30.0 - (debt.pending_decay - 6.0))

    @pytest.mark.asyncio
    async def test_a_distribution_naming_someone_elses_skill_is_refused(
        self, session: AsyncSession, grant_skill: GrantSkillFactory
    ) -> None:
        """The sum can be right while the recipients are wrong; both have to hold."""
        mine = await grant_skill("player:wrong-owner", id="skill:mine", proficiency=50.0)
        theirs = await grant_skill("player:someone-else", id="skill:theirs", proficiency=50.0)
        debt = await skill_service.record_death(session, "player:wrong-owner", floor=0)

        with pytest.raises(ValueError, match="not a skill granted"):
            await skill_service.apply_decay(
                session,
                DecayDistribution(actor="player:wrong-owner", distribution={theirs.id: debt.pending_decay}),
            )

        assert (await _reload(session, mine)).proficiency == pytest.approx(50.0)
        assert (await _reload(session, theirs)).proficiency == pytest.approx(50.0)

    @pytest.mark.asyncio
    async def test_it_clears_the_pending_debt(self, session: AsyncSession, grant_skill: GrantSkillFactory) -> None:
        skill = await grant_skill("player:cleared", proficiency=50.0)
        debt = await skill_service.record_death(session, "player:cleared", floor=0)

        await skill_service.apply_decay(
            session, DecayDistribution(actor="player:cleared", distribution={skill.id: debt.pending_decay})
        )

        assert await _pending_decay(session, "player:cleared") == pytest.approx(0.0)

    @pytest.mark.asyncio
    async def test_a_distribution_that_does_not_sum_to_the_debt_is_refused(
        self, session: AsyncSession, grant_skill: GrantSkillFactory
    ) -> None:
        skill = await grant_skill("player:short", proficiency=50.0)
        await skill_service.record_death(session, "player:short", floor=0)

        with pytest.raises(ValueError, match="pending_decay"):
            await skill_service.apply_decay(
                session, DecayDistribution(actor="player:short", distribution={skill.id: 1.0})
            )

        assert (await _reload(session, skill)).proficiency == pytest.approx(50.0)

    @pytest.mark.asyncio
    async def test_use_count_is_recomputed_so_the_pair_stays_consistent(
        self, session: AsyncSession, grant_skill: GrantSkillFactory
    ) -> None:
        """The bug this guards: subtracting from ``proficiency`` alone leaves
        ``use_count`` at its pre-decay value, so the next credited fire snaps the
        proficiency straight back and the whole debt evaporates."""
        skill = await grant_skill("player:pair", proficiency=60.0, use_count=use_count_from_proficiency(60.0))
        debt = await skill_service.record_death(session, "player:pair", floor=0)

        await skill_service.apply_decay(
            session, DecayDistribution(actor="player:pair", distribution={skill.id: debt.pending_decay})
        )

        decayed = await _reload(session, skill)
        assert decayed.use_count == pytest.approx(use_count_from_proficiency(decayed.proficiency))
        assert decayed.proficiency == pytest.approx(60.0 - debt.pending_decay)

    @pytest.mark.asyncio
    async def test_one_fire_after_a_decay_does_not_undo_it(
        self, session: AsyncSession, grant_skill: GrantSkillFactory
    ) -> None:
        skill = await grant_skill("player:no-snapback", proficiency=60.0, use_count=use_count_from_proficiency(60.0))
        debt = await skill_service.record_death(session, "player:no-snapback", floor=0)
        await skill_service.apply_decay(
            session, DecayDistribution(actor="player:no-snapback", distribution={skill.id: debt.pending_decay})
        )

        await skill_service.credit_fires(session, [_fire("player:no-snapback")])

        assert (await _reload(session, skill)).proficiency < 60.0

    @pytest.mark.asyncio
    async def test_decaying_below_the_floor_marks_the_skill_dormant(
        self, session: AsyncSession, grant_skill: GrantSkillFactory
    ) -> None:
        skill = await grant_skill("player:sleeps", proficiency=20.0, use_count=use_count_from_proficiency(20.0))
        debt = await skill_service.record_death(session, "player:sleeps", floor=0)

        await skill_service.apply_decay(
            session, DecayDistribution(actor="player:sleeps", distribution={skill.id: debt.pending_decay})
        )

        decayed = await _reload(session, skill)
        assert decayed.proficiency < DORMANCY_FLOOR
        assert decayed.dormant is True

    @pytest.mark.asyncio
    async def test_a_skill_left_above_the_floor_stays_awake(
        self, session: AsyncSession, grant_skill: GrantSkillFactory
    ) -> None:
        """Discriminator for the test above: dormancy is the floor, not the decay."""
        skill = await grant_skill("player:stays-awake", proficiency=80.0, use_count=use_count_from_proficiency(80.0))
        debt = await skill_service.record_death(session, "player:stays-awake", floor=0)

        await skill_service.apply_decay(
            session, DecayDistribution(actor="player:stays-awake", distribution={skill.id: debt.pending_decay})
        )

        decayed = await _reload(session, skill)
        assert decayed.proficiency > DORMANCY_FLOOR
        assert decayed.dormant is False

    @pytest.mark.asyncio
    async def test_a_distribution_that_overdraws_the_only_skill_is_refused(
        self, session: AsyncSession, grant_skill: GrantSkillFactory
    ) -> None:
        """The sum can equal the debt while still asking one skill for more than
        it has; that is the same silent normalisation the docstring refuses,
        just wearing a single-skill costume."""
        skill = await grant_skill("player:overdrawn", proficiency=2.0, use_count=use_count_from_proficiency(2.0))
        debt = await skill_service.record_death(session, "player:overdrawn", floor=0)

        with pytest.raises(ValueError, match="cannot absorb"):
            await skill_service.apply_decay(
                session, DecayDistribution(actor="player:overdrawn", distribution={skill.id: debt.pending_decay})
            )

        assert (await _reload(session, skill)).proficiency == pytest.approx(2.0)

    @pytest.mark.asyncio
    async def test_a_distribution_overallocating_one_skill_is_refused_even_if_the_total_matches(
        self, session: AsyncSession, grant_skill: GrantSkillFactory
    ) -> None:
        """The sum-must-equal-debt check alone would wave this through: the two
        amounts add up to the debt, but the first skill cannot cover its share."""
        low = await grant_skill("player:overallocated", id="skill:low", proficiency=5.0)
        high = await grant_skill("player:overallocated", id="skill:high", proficiency=50.0)
        debt = await skill_service.record_death(session, "player:overallocated", floor=0)
        assert debt.pending_decay == pytest.approx(10.0)

        with pytest.raises(ValueError, match="cannot absorb"):
            await skill_service.apply_decay(
                session,
                DecayDistribution(actor="player:overallocated", distribution={low.id: 8.0, high.id: 2.0}),
            )

        assert (await _reload(session, low)).proficiency == pytest.approx(5.0)
        assert (await _reload(session, high)).proficiency == pytest.approx(50.0)


class TestApplyPanelSacrifice:
    """RFC 0007 A1: a `panel_resolved` option paid for with a skill lowers that skill's proficiency."""

    @pytest.mark.asyncio
    async def test_apply_panel_sacrifice_lowers_proficiency_by_the_amount_paid(
        self, session: AsyncSession, grant_skill: GrantSkillFactory
    ) -> None:
        skill = await grant_skill("player:sacrifice-lowers", proficiency=50.0)

        await skill_service.apply_panel_sacrifice(
            session, actor="player:sacrifice-lowers", skill_id=skill.id, amount=5.0, replay_key="replay:lowers:1"
        )

        assert (await _reload(session, skill)).proficiency == pytest.approx(45.0)

    @pytest.mark.asyncio
    async def test_apply_panel_sacrifice_never_goes_below_zero(
        self, session: AsyncSession, grant_skill: GrantSkillFactory
    ) -> None:
        skill = await grant_skill("player:sacrifice-floor", proficiency=3.0)

        await skill_service.apply_panel_sacrifice(
            session, actor="player:sacrifice-floor", skill_id=skill.id, amount=10.0, replay_key="replay:floor:1"
        )

        assert (await _reload(session, skill)).proficiency == pytest.approx(0.0)

    @pytest.mark.asyncio
    async def test_apply_panel_sacrifice_reconciles_use_count_via_the_inverse_curve(
        self, session: AsyncSession, grant_skill: GrantSkillFactory
    ) -> None:
        """The bug this guards is `apply_decay`'s own: leaving `use_count` at its
        pre-sacrifice value would let the next credited fire snap proficiency
        straight back, undoing the sacrifice the player already paid."""
        skill = await grant_skill(
            "player:sacrifice-pair", proficiency=60.0, use_count=use_count_from_proficiency(60.0)
        )

        await skill_service.apply_panel_sacrifice(
            session, actor="player:sacrifice-pair", skill_id=skill.id, amount=10.0, replay_key="replay:pair:1"
        )

        sacrificed = await _reload(session, skill)
        assert sacrificed.use_count == pytest.approx(use_count_from_proficiency(sacrificed.proficiency))
        assert sacrificed.proficiency == pytest.approx(50.0)

    @pytest.mark.asyncio
    async def test_apply_panel_sacrifice_sets_dormant_below_the_floor(
        self, session: AsyncSession, grant_skill: GrantSkillFactory
    ) -> None:
        skill = await grant_skill(
            "player:sacrifice-sleeps", proficiency=20.0, use_count=use_count_from_proficiency(20.0)
        )

        await skill_service.apply_panel_sacrifice(
            session, actor="player:sacrifice-sleeps", skill_id=skill.id, amount=10.0, replay_key="replay:sleeps:1"
        )

        sacrificed = await _reload(session, skill)
        assert sacrificed.proficiency < DORMANCY_FLOOR
        assert sacrificed.dormant is True

    @pytest.mark.asyncio
    async def test_apply_panel_sacrifice_on_an_unknown_skill_changes_nothing(
        self, session: AsyncSession, grant_skill: GrantSkillFactory
    ) -> None:
        theirs = await grant_skill("player:sacrifice-owner", id="skill:theirs", proficiency=50.0)

        with capture_logs(skill_service.LOGGER, level=logging.INFO) as records:
            await skill_service.apply_panel_sacrifice(
                session,
                actor="player:sacrifice-stranger",
                skill_id="skill:does-not-exist",
                amount=5.0,
                replay_key="replay:stranger:1",
            )

        assert (await _reload(session, theirs)).proficiency == pytest.approx(50.0)
        result = await session.execute(select(GrantedSkill).where(col(GrantedSkill.id) == "skill:does-not-exist"))
        assert result.scalar_one_or_none() is None
        unknown = next(record for record in records if record.getMessage() == SACRIFICE_UNKNOWN_LOG)
        assert logged_text(unknown, "actor") == "player:sacrifice-stranger"
        assert logged_text(unknown, "skill_id") == "skill:does-not-exist"

    @pytest.mark.asyncio
    async def test_apply_panel_sacrifice_broadcasts_a_decay_event(
        self, session: AsyncSession, grant_skill: GrantSkillFactory
    ) -> None:
        skill = await grant_skill("player:sacrifice-broadcast", proficiency=50.0)
        queue = stream_service.subscribe("player:sacrifice-broadcast")

        await skill_service.apply_panel_sacrifice(
            session,
            actor="player:sacrifice-broadcast",
            skill_id=skill.id,
            amount=5.0,
            replay_key="replay:broadcast:1",
        )

        event, payload = queue.get_nowait()
        assert event == "decay"
        assert payload == {"actor": "player:sacrifice-broadcast", "distribution": {skill.id: 5.0}, "reset": False}

    @pytest.mark.asyncio
    async def test_apply_panel_sacrifice_below_the_floor_broadcasts_the_actual_loss_not_the_requested_cost(
        self, session: AsyncSession, grant_skill: GrantSkillFactory
    ) -> None:
        """A skill pays what it has left, not what was asked (RFC 0007 review #3):
        draining a 3.0-proficiency skill for a cost of 10.0 only ever takes 3.0."""
        skill = await grant_skill("player:sacrifice-drained", proficiency=3.0)
        queue = stream_service.subscribe("player:sacrifice-drained")

        with capture_logs(skill_service.LOGGER, level=logging.INFO) as records:
            await skill_service.apply_panel_sacrifice(
                session,
                actor="player:sacrifice-drained",
                skill_id=skill.id,
                amount=10.0,
                replay_key="replay:drained:1",
            )

        assert (await _reload(session, skill)).proficiency == pytest.approx(0.0)

        event, payload = queue.get_nowait()
        assert event == "decay"
        assert payload == {"actor": "player:sacrifice-drained", "distribution": {skill.id: 3.0}, "reset": False}

        applied = next(record for record in records if record.getMessage() == SACRIFICE_LOG)
        assert logged_number(applied, "amount") == pytest.approx(3.0)
        assert logged_number(applied, "proficiency") == pytest.approx(0.0)

    @pytest.mark.asyncio
    async def test_apply_panel_sacrifice_logs_what_it_took(
        self, session: AsyncSession, grant_skill: GrantSkillFactory
    ) -> None:
        skill = await grant_skill("player:sacrifice-log", proficiency=50.0)

        with capture_logs(skill_service.LOGGER, level=logging.INFO) as records:
            await skill_service.apply_panel_sacrifice(
                session, actor="player:sacrifice-log", skill_id=skill.id, amount=5.0, replay_key="replay:log:1"
            )

        applied = next(record for record in records if record.getMessage() == SACRIFICE_LOG)
        assert logged_text(applied, "actor") == "player:sacrifice-log"
        assert logged_text(applied, "skill_id") == skill.id
        assert logged_number(applied, "amount") == pytest.approx(5.0)
        assert logged_number(applied, "proficiency") == pytest.approx(45.0)

    @pytest.mark.asyncio
    async def test_apply_panel_sacrifice_with_the_same_replay_key_twice_drains_once(
        self, session: AsyncSession, grant_skill: GrantSkillFactory
    ) -> None:
        """The link is at-least-once: a redelivered frame (same seq, e.g. resent
        after a reconnect) must not drain the skill a second time."""
        skill = await grant_skill("player:sacrifice-replay", proficiency=50.0)

        for _ in range(2):
            await skill_service.apply_panel_sacrifice(
                session,
                actor="player:sacrifice-replay",
                skill_id=skill.id,
                amount=5.0,
                replay_key="replay:same-key:1",
            )

        assert (await _reload(session, skill)).proficiency == pytest.approx(45.0)

    @pytest.mark.asyncio
    async def test_apply_panel_sacrifice_with_the_same_replay_key_twice_logs_the_replay_and_broadcasts_once(
        self, session: AsyncSession, grant_skill: GrantSkillFactory
    ) -> None:
        skill = await grant_skill("player:sacrifice-replay-log", proficiency=50.0)
        skill_id = skill.id
        queue = stream_service.subscribe("player:sacrifice-replay-log")

        with capture_logs(skill_service.LOGGER, level=logging.INFO) as records:
            for _ in range(2):
                await skill_service.apply_panel_sacrifice(
                    session,
                    actor="player:sacrifice-replay-log",
                    skill_id=skill_id,
                    amount=5.0,
                    replay_key="replay:same-key:2",
                )

        replayed = next(record for record in records if record.getMessage() == SACRIFICE_REPLAYED_LOG)
        assert logged_text(replayed, "actor") == "player:sacrifice-replay-log"
        assert logged_text(replayed, "skill_id") == skill_id
        assert logged_text(replayed, "replay_key") == "replay:same-key:2"

        queue.get_nowait()
        with pytest.raises(asyncio.QueueEmpty):
            queue.get_nowait()

    @pytest.mark.asyncio
    async def test_apply_panel_sacrifice_with_different_replay_keys_drains_each_time(
        self, session: AsyncSession, grant_skill: GrantSkillFactory
    ) -> None:
        """Two distinct real payments for the same option, in the same downing,
        each carry their own `seq` and must both apply."""
        skill = await grant_skill("player:sacrifice-distinct", proficiency=50.0)

        await skill_service.apply_panel_sacrifice(
            session, actor="player:sacrifice-distinct", skill_id=skill.id, amount=5.0, replay_key="replay:distinct:1"
        )
        await skill_service.apply_panel_sacrifice(
            session, actor="player:sacrifice-distinct", skill_id=skill.id, amount=5.0, replay_key="replay:distinct:2"
        )

        assert (await _reload(session, skill)).proficiency == pytest.approx(40.0)


class TestResetDecay:
    @pytest.mark.asyncio
    async def test_it_zeroes_every_skill(self, session: AsyncSession, grant_skill: GrantSkillFactory) -> None:
        first = await grant_skill(
            "player:reset", id="skill:r1", proficiency=80.0, use_count=use_count_from_proficiency(80.0)
        )
        second = await grant_skill(
            "player:reset", id="skill:r2", proficiency=30.0, use_count=use_count_from_proficiency(30.0)
        )
        await skill_service.record_death(session, "player:reset", floor=4)

        await skill_service.reset_decay(session, "player:reset")

        for skill in (first, second):
            reloaded = await _reload(session, skill)
            assert reloaded.proficiency == pytest.approx(0.0)
            assert reloaded.use_count == pytest.approx(0.0)
            assert reloaded.dormant is True

    @pytest.mark.asyncio
    async def test_it_clears_the_pending_debt(self, session: AsyncSession, grant_skill: GrantSkillFactory) -> None:
        await grant_skill("player:reset-debt", proficiency=50.0)
        await skill_service.record_death(session, "player:reset-debt", floor=4)

        await skill_service.reset_decay(session, "player:reset-debt")

        assert await _pending_decay(session, "player:reset-debt") == pytest.approx(0.0)

    @pytest.mark.asyncio
    async def test_a_reset_distribution_routes_through_the_same_path(
        self, session: AsyncSession, grant_skill: GrantSkillFactory
    ) -> None:
        skill = await grant_skill("player:reset-doc", proficiency=90.0, use_count=use_count_from_proficiency(90.0))
        await skill_service.record_death(session, "player:reset-doc", floor=4)

        await skill_service.apply_decay(session, DecayDistribution(actor="player:reset-doc", reset=True))

        reloaded = await _reload(session, skill)
        assert reloaded.proficiency == pytest.approx(0.0)
        assert reloaded.dormant is True


class TestObservability:
    @pytest.mark.asyncio
    async def test_crediting_logs_what_it_credited(
        self, session: AsyncSession, grant_skill: GrantSkillFactory
    ) -> None:
        await grant_skill("player:log-credit")

        with capture_logs(skill_service.LOGGER, level=logging.INFO) as records:
            await skill_service.credit_fires(session, [_fire("player:log-credit"), _fire("player:log-credit")])

        credited = next(record for record in records if record.getMessage() == CREDIT_LOG)
        assert logged_number(credited, "fires") == 2
        assert logged_number(credited, "updated_rows") == 2
        assert credited.__dict__["actor"] == ["player:log-credit"]

    @pytest.mark.asyncio
    async def test_the_counter_records_each_credited_row(
        self, session: AsyncSession, grant_skill: GrantSkillFactory
    ) -> None:
        await grant_skill("player:metric")
        labels = skill_proficiency_updates_total.labels(motif_id=GRANTABLE_MOTIF, dormant="false")
        before = labels._value.get()

        await skill_service.credit_fires(session, [_fire("player:metric")])

        assert labels._value.get() == pytest.approx(before + 1)

    @pytest.mark.asyncio
    async def test_recording_a_death_logs_the_debt(
        self, session: AsyncSession, grant_skill: GrantSkillFactory
    ) -> None:
        await grant_skill("player:log-death", proficiency=90.0)

        with capture_logs(skill_service.LOGGER, level=logging.INFO) as records:
            debt = await skill_service.record_death(session, "player:log-death", floor=2)

        recorded = next(record for record in records if record.getMessage() == DEATH_LOG)
        assert logged_text(recorded, "actor") == "player:log-death"
        assert logged_number(recorded, "floor") == 2
        assert logged_number(recorded, "pending_decay") == pytest.approx(debt.pending_decay)

    @pytest.mark.asyncio
    async def test_applying_decay_logs_the_debt_it_spent(
        self, session: AsyncSession, grant_skill: GrantSkillFactory
    ) -> None:
        skill = await grant_skill("player:log-decay", proficiency=90.0)
        debt = await skill_service.record_death(session, "player:log-decay", floor=0)

        with capture_logs(skill_service.LOGGER, level=logging.INFO) as records:
            await skill_service.apply_decay(
                session, DecayDistribution(actor="player:log-decay", distribution={skill.id: debt.pending_decay})
            )

        applied = next(record for record in records if record.getMessage() == DECAY_LOG)
        assert logged_text(applied, "actor") == "player:log-decay"
        assert logged_number(applied, "pending_decay") == pytest.approx(debt.pending_decay)
        assert logged_number(applied, "skills_affected") == 1

    @pytest.mark.asyncio
    async def test_resetting_logs_how_many_it_zeroed(
        self, session: AsyncSession, grant_skill: GrantSkillFactory
    ) -> None:
        await grant_skill("player:log-reset", id="skill:lr1", proficiency=50.0)
        await grant_skill("player:log-reset", id="skill:lr2", proficiency=50.0)
        await skill_service.record_death(session, "player:log-reset", floor=0)

        with capture_logs(skill_service.LOGGER, level=logging.INFO) as records:
            await skill_service.reset_decay(session, "player:log-reset")

        reset = next(record for record in records if record.getMessage() == RESET_LOG)
        assert logged_text(reset, "actor") == "player:log-reset"
        assert logged_number(reset, "skills_reset") == 2

    @pytest.mark.asyncio
    async def test_an_evolution_enqueue_logs_its_parent(
        self, session: AsyncSession, grant_skill: GrantSkillFactory
    ) -> None:
        just_below = EVOLUTION_THRESHOLD - 1.0
        skill = await grant_skill(
            "player:log-evolve",
            proficiency=just_below,
            use_count=use_count_from_proficiency(just_below),
        )

        with capture_logs(skill_service.LOGGER, level=logging.INFO) as records:
            await skill_service.credit_fires(session, [_fire("player:log-evolve")])

        assert EVOLVE_LOG in logged_events(records)
        enqueued = next(record for record in records if record.getMessage() == EVOLVE_LOG)
        assert logged_text(enqueued, "parent_skill_id") == skill.id
        assert logged_text(enqueued, "motif_id") == GRANTABLE_MOTIF


async def _vital(session: AsyncSession, actor: str, kind: VitalKind) -> VitalCredit | None:
    result = await session.execute(
        select(VitalCredit).where(col(VitalCredit.actor) == actor, col(VitalCredit.kind) == kind)
    )
    row: VitalCredit | None = result.scalar_one_or_none()
    if row is not None:
        await session.refresh(row)
    return row


async def _seed_vitals(
    session: AsyncSession, actor: str, proficiency: float, kinds: Iterable[VitalKind] = tuple(VitalKind)
) -> None:
    """Every kind in ``kinds`` at one proficiency, so a per-kind drop is readable as a per-kind drop.

    Defaults to all of them, which is what a test asserting the decay reaches
    the whole body wants; a caller naming one kind is isolating that kind.
    """
    for kind in kinds:
        session.add(
            VitalCredit(
                actor=actor,
                kind=kind,
                use_count=use_count_from_credit_proficiency(proficiency),
                proficiency=proficiency,
            )
        )
    await session.commit()


def _vital_counter_value(kind: VitalKind) -> float:
    try:
        value: float = vital_credit_updates_total.labels(kind=kind.value)._value.get()
    except AttributeError:  # pragma: no cover - prometheus_client always exposes _value
        return 0.0
    return value


class TestDecayReachesVitals:
    """D-DEATH costs vitality and resolve half what it costs the skills (#185)."""

    @pytest.mark.asyncio
    async def test_apply_decay_takes_half_the_settled_debt_from_each_kind(
        self, session: AsyncSession, grant_skill: GrantSkillFactory
    ) -> None:
        actor = "player:vital-decay"
        skill = await grant_skill(actor, proficiency=80.0, use_count=use_count_from_proficiency(80.0))
        await _seed_vitals(session, actor, proficiency=40.0)
        debt = await skill_service.record_death(session, actor, floor=0)

        await skill_service.apply_decay(
            session, DecayDistribution(actor=actor, distribution={skill.id: debt.pending_decay})
        )

        decayed_skill = await _reload(session, skill)
        assert decayed_skill.proficiency == pytest.approx(80.0 - debt.pending_decay)
        for kind in VitalKind:
            row = await _vital(session, actor, kind)
            assert row is not None
            assert row.proficiency == pytest.approx(40.0 - debt.pending_decay * 0.5)

    @pytest.mark.asyncio
    async def test_apply_decay_keeps_the_vital_pair_consistent(
        self, session: AsyncSession, grant_skill: GrantSkillFactory
    ) -> None:
        actor = "player:vital-pair"
        skill = await grant_skill(actor, proficiency=80.0, use_count=use_count_from_proficiency(80.0))
        await _seed_vitals(session, actor, proficiency=40.0)
        debt = await skill_service.record_death(session, actor, floor=0)

        await skill_service.apply_decay(
            session, DecayDistribution(actor=actor, distribution={skill.id: debt.pending_decay})
        )

        row = await _vital(session, actor, VitalKind.VITALITY)
        assert row is not None
        assert row.use_count == pytest.approx(use_count_from_credit_proficiency(row.proficiency))

    @pytest.mark.asyncio
    async def test_reset_decay_takes_half_the_pending_debt_rather_than_wiping(
        self, session: AsyncSession, grant_skill: GrantSkillFactory
    ) -> None:
        """A reset zeroes the tree, not the body: vitals still only owe half the debt."""
        actor = "player:vital-reset"
        await grant_skill(actor, proficiency=80.0, use_count=use_count_from_proficiency(80.0))
        await _seed_vitals(session, actor, proficiency=40.0)
        debt = await skill_service.record_death(session, actor, floor=0)

        await skill_service.reset_decay(session, actor)

        for kind in VitalKind:
            row = await _vital(session, actor, kind)
            assert row is not None
            assert row.proficiency == pytest.approx(40.0 - debt.pending_decay * 0.5)

    @pytest.mark.asyncio
    async def test_an_actor_with_no_vital_rows_decays_without_minting_any(
        self, session: AsyncSession, grant_skill: GrantSkillFactory
    ) -> None:
        actor = "player:vital-none"
        skill = await grant_skill(actor, proficiency=80.0, use_count=use_count_from_proficiency(80.0))
        debt = await skill_service.record_death(session, actor, floor=0)

        await skill_service.apply_decay(
            session, DecayDistribution(actor=actor, distribution={skill.id: debt.pending_decay})
        )

        for kind in VitalKind:
            assert await _vital(session, actor, kind) is None

    @pytest.mark.asyncio
    async def test_a_calm_only_body_pays_half_the_debt_in_calm(
        self, session: AsyncSession, grant_skill: GrantSkillFactory
    ) -> None:
        """AC2 through the real D-DEATH path: calm decays like any other vital and mints no sibling."""
        actor = "player:vital-calm-only"
        skill = await grant_skill(actor, proficiency=80.0, use_count=use_count_from_proficiency(80.0))
        await _seed_vitals(session, actor, proficiency=40.0, kinds=(VitalKind.CALM,))
        debt = await skill_service.record_death(session, actor, floor=0)

        await skill_service.apply_decay(
            session, DecayDistribution(actor=actor, distribution={skill.id: debt.pending_decay})
        )

        calm = await _vital(session, actor, VitalKind.CALM)
        assert calm is not None
        assert calm.proficiency == pytest.approx(40.0 - vitals_decay_amount(debt.pending_decay))
        for kind in (VitalKind.VITALITY, VitalKind.RESOLVE, VitalKind.LUCK):
            assert await _vital(session, actor, kind) is None

    @pytest.mark.asyncio
    async def test_neither_decay_path_increments_the_credit_counter(
        self, session: AsyncSession, grant_skill: GrantSkillFactory
    ) -> None:
        """``vital_credit_updates_total`` counts play, never decay.

        The convention ``skill_proficiency_updates_total``'s own doc comment states.
        """
        actor = "player:vital-counter"
        skill = await grant_skill(actor, proficiency=80.0, use_count=use_count_from_proficiency(80.0))
        await _seed_vitals(session, actor, proficiency=40.0)
        debt = await skill_service.record_death(session, actor, floor=0)
        before = {kind: _vital_counter_value(kind) for kind in VitalKind}

        await skill_service.apply_decay(
            session, DecayDistribution(actor=actor, distribution={skill.id: debt.pending_decay})
        )
        await skill_service.reset_decay(session, actor)

        for kind in VitalKind:
            assert _vital_counter_value(kind) == pytest.approx(before[kind])

    @pytest.mark.asyncio
    async def test_apply_decay_logs_what_each_kind_lost(
        self, session: AsyncSession, grant_skill: GrantSkillFactory
    ) -> None:
        actor = "player:vital-log"
        skill = await grant_skill(actor, proficiency=80.0, use_count=use_count_from_proficiency(80.0))
        await _seed_vitals(session, actor, proficiency=40.0)
        debt = await skill_service.record_death(session, actor, floor=0)

        with capture_logs(skill_service.LOGGER, level=logging.INFO) as records:
            await skill_service.apply_decay(
                session, DecayDistribution(actor=actor, distribution={skill.id: debt.pending_decay})
            )

        assert DECAY_LOG in logged_events(records)
        applied = next(record for record in records if record.getMessage() == DECAY_LOG)
        assert logged_number(applied, "vitality_decay_amount") == pytest.approx(debt.pending_decay * 0.5)
        assert logged_number(applied, "resolve_decay_amount") == pytest.approx(debt.pending_decay * 0.5)

    @pytest.mark.asyncio
    async def test_reset_decay_logs_what_each_kind_lost(
        self, session: AsyncSession, grant_skill: GrantSkillFactory
    ) -> None:
        actor = "player:vital-reset-log"
        await grant_skill(actor, proficiency=80.0, use_count=use_count_from_proficiency(80.0))
        await _seed_vitals(session, actor, proficiency=40.0)
        debt = await skill_service.record_death(session, actor, floor=0)

        with capture_logs(skill_service.LOGGER, level=logging.INFO) as records:
            await skill_service.reset_decay(session, actor)

        assert RESET_LOG in logged_events(records)
        reset = next(record for record in records if record.getMessage() == RESET_LOG)
        assert logged_number(reset, "vitality_decay_amount") == pytest.approx(debt.pending_decay * 0.5)
        assert logged_number(reset, "resolve_decay_amount") == pytest.approx(debt.pending_decay * 0.5)

    @pytest.mark.asyncio
    async def test_a_refused_distribution_rolls_back_the_vitals_subtraction(
        self, session: AsyncSession, grant_skill: GrantSkillFactory
    ) -> None:
        """Mirrors ``TestApplyDecay.test_a_distribution_that_does_not_sum_to_the_debt_is_refused``:
        ``decay_vitals_by`` runs before the distribution-sum check, in the same
        transaction, so the refusal's rollback has to undo it too."""
        actor = "player:vital-refused"
        skill = await grant_skill(actor, proficiency=80.0, use_count=use_count_from_proficiency(80.0))
        await _seed_vitals(session, actor, proficiency=40.0)
        await skill_service.record_death(session, actor, floor=0)

        with pytest.raises(ValueError, match="pending_decay"):
            await skill_service.apply_decay(session, DecayDistribution(actor=actor, distribution={skill.id: 1.0}))

        for kind in VitalKind:
            row = await _vital(session, actor, kind)
            assert row is not None
            assert row.proficiency == pytest.approx(40.0)
            assert row.use_count == pytest.approx(use_count_from_credit_proficiency(40.0))
