"""Skill proficiency, dormancy, evolution, sacrifice and death against real Postgres (A6, RFC 0007).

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
from datetime import UTC, datetime

import pytest
from sqlalchemy import select
from sqlalchemy.ext.asyncio import AsyncSession, async_sessionmaker
from sqlmodel import col

from isekai_oracle.contract.link_death import KEPT_SKILLS_FIELD, DeathPayload
from isekai_oracle.core.config import settings
from isekai_oracle.core.metrics import skill_proficiency_updates_total
from isekai_oracle.domain.skill_progress import (
    DORMANCY_FLOOR,
    DORMANT_CREDIT_MULTIPLIER,
    EVOLUTION_THRESHOLD,
    EVOLVE_USAGE_GATE,
    decay_debt,
    skill_proficiency_from_use_count,
    use_count_from_proficiency,
)
from isekai_oracle.domain.vitals import vitals_decay_amount
from isekai_oracle.models.activity_log import ActivityLog
from isekai_oracle.models.skill import GrantedSkill
from isekai_oracle.models.vital_credit import VitalKind
from isekai_oracle.services import body_service, skill_service, stream_service, teaching_service
from isekai_oracle.tests.helpers.effects import make_skill_doc
from isekai_oracle.tests.helpers.events import make_ctx
from isekai_oracle.tests.helpers.invention import WORLD_FLAVOR, StubClient
from isekai_oracle.tests.helpers.logs import (
    capture_logs,
    logged_events,
    logged_extra_fields,
    logged_list,
    logged_number,
    logged_text,
)
from isekai_oracle.tests.integration.support.bodies import BESTED, body_rows, seed_body
from isekai_oracle.tests.integration.support.credit import _fire, _seed_vitals, _vital
from isekai_oracle.tests.integration.support.invention import _job_count
from isekai_oracle.tests.integration.support.runs import FLOOR, death
from isekai_oracle.tests.integration.support.skills import GrantSkillFactory

GRANTABLE_MOTIF = "dodge_then_strike"
OTHER_MOTIF = "parry_then_strike"

CREDIT_LOG = "skill_proficiency_credited"
DEATH_DROPPED_LOG = "player_death_skills_dropped"
DEATH_REPLAYED_LOG = "player_death_replayed"
SACRIFICE_LOG = "skill_sacrifice_applied"
SACRIFICE_UNKNOWN_LOG = "panel_sacrifice_unknown_skill"
SACRIFICE_REPLAYED_LOG = "panel_sacrifice_replayed"
EVOLVE_LOG = "skill_evolution_enqueued"
BODY_ENDED_LOG = "body_ended"
BODY_KEPT_NOT_HELD_LOG = "body_kept_skill_not_held"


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


class TestProficiencyBefore:
    """``SkillProficiencyDelta.proficiency_before``: the row's figure ahead of each fire, for the push rule (#784)."""

    @pytest.mark.asyncio
    async def test_a_delta_carries_the_rows_figure_before_the_fire(
        self, session: AsyncSession, grant_skill: GrantSkillFactory
    ) -> None:
        await grant_skill("player:before", proficiency=12.5, use_count=use_count_from_proficiency(12.5))

        (delta,) = await skill_service.credit_fires(session, [_fire("player:before")])

        assert delta.proficiency_before == 12.5
        assert delta.proficiency > delta.proficiency_before

    @pytest.mark.asyncio
    async def test_each_fire_of_a_batch_starts_where_the_previous_one_ended(
        self, session: AsyncSession, grant_skill: GrantSkillFactory
    ) -> None:
        await grant_skill("player:before-batch")

        deltas = await skill_service.credit_fires(session, [_fire("player:before-batch") for _ in range(3)])

        assert len(deltas) == 3
        assert deltas[0].proficiency_before == 0.0
        assert deltas[1].proficiency_before == deltas[0].proficiency
        assert deltas[2].proficiency_before == deltas[1].proficiency


class TestProficienciesFor:
    """``proficiencies_for``: the lean ``(id, proficiency)`` read the link's skills push sends (#784)."""

    @pytest.mark.asyncio
    async def test_it_lists_the_actors_rows_in_id_order(
        self, session: AsyncSession, grant_skill: GrantSkillFactory
    ) -> None:
        await grant_skill("player:prof", id="skill:b", proficiency=40.0)
        await grant_skill("player:prof", id="skill:a", proficiency=12.5)
        await grant_skill("player:not-prof", id="skill:c", proficiency=99.0)

        assert await skill_service.proficiencies_for(session, "player:prof") == [("skill:a", 12.5), ("skill:b", 40.0)]

    @pytest.mark.asyncio
    async def test_an_actor_with_no_skills_has_none(self, session: AsyncSession) -> None:
        assert await skill_service.proficiencies_for(session, "player:nobody") == []


class TestEvolvableSkillIds:
    """``evolvable_skill_ids``: the held skills a level-up may offer for evolution (RFC 0015 A4).

    The one definition of "qualifies", used to list the entries and to vet the pick.
    """

    @pytest.mark.asyncio
    async def test_the_gate_is_inclusive_and_below_it_is_out(
        self, session: AsyncSession, grant_skill: GrantSkillFactory
    ) -> None:
        await grant_skill("player:ev", id="skill:at", proficiency=EVOLVE_USAGE_GATE)
        await grant_skill("player:ev", id="skill:below", proficiency=EVOLVE_USAGE_GATE - 0.1)

        assert await skill_service.evolvable_skill_ids(session, "player:ev") == ["skill:at"]

    @pytest.mark.asyncio
    async def test_an_evolved_skill_is_out(self, session: AsyncSession, grant_skill: GrantSkillFactory) -> None:
        await grant_skill("player:ev", id="skill:open", proficiency=40.0)
        await grant_skill("player:ev", id="skill:done", proficiency=90.0, evolved_at=datetime.now(UTC))

        assert await skill_service.evolvable_skill_ids(session, "player:ev") == ["skill:open"]

    @pytest.mark.asyncio
    async def test_it_orders_by_proficiency_descending_then_id(
        self, session: AsyncSession, grant_skill: GrantSkillFactory
    ) -> None:
        await grant_skill("player:ev", id="skill:b", proficiency=30.0)
        await grant_skill("player:ev", id="skill:a", proficiency=30.0)
        await grant_skill("player:ev", id="skill:top", proficiency=60.0)

        assert await skill_service.evolvable_skill_ids(session, "player:ev") == ["skill:top", "skill:a", "skill:b"]

    @pytest.mark.asyncio
    async def test_the_limit_keeps_the_strongest(self, session: AsyncSession, grant_skill: GrantSkillFactory) -> None:
        for index, proficiency in enumerate((30.0, 50.0, 40.0, 60.0)):
            await grant_skill("player:ev", id=f"skill:{index}", proficiency=proficiency)

        assert await skill_service.evolvable_skill_ids(session, "player:ev", limit=3) == [
            "skill:3",
            "skill:1",
            "skill:2",
        ]

    @pytest.mark.asyncio
    async def test_another_actors_skill_is_never_listed(
        self, session: AsyncSession, grant_skill: GrantSkillFactory
    ) -> None:
        await grant_skill("player:ev", id="skill:mine", proficiency=40.0)
        await grant_skill("player:other", id="skill:theirs", proficiency=90.0)

        assert await skill_service.evolvable_skill_ids(session, "player:ev") == ["skill:mine"]

    @pytest.mark.asyncio
    async def test_an_actor_with_no_skills_has_none(self, session: AsyncSession) -> None:
        assert await skill_service.evolvable_skill_ids(session, "player:nobody") == []


class TestHeldMotifIds:
    """``held_motif_ids``: the motifs an actor currently holds a skill from (#773, #783).

    One definition for two readers: a level-up offer never re-offers a held motif and a crossing never
    re-grants one (RFC 0013 D-GRANT).
    """

    @pytest.mark.asyncio
    async def test_an_actor_holding_nothing_holds_no_motif(self, session: AsyncSession) -> None:
        assert await skill_service.held_motif_ids(session, "player:nobody") == set()

    @pytest.mark.asyncio
    async def test_it_returns_the_actors_motifs_and_not_another_actors(
        self, session: AsyncSession, grant_skill: GrantSkillFactory
    ) -> None:
        await grant_skill("player:held", motif_id=GRANTABLE_MOTIF)
        await grant_skill("player:not-held", motif_id=OTHER_MOTIF)

        assert await skill_service.held_motif_ids(session, "player:held") == {GRANTABLE_MOTIF}

    @pytest.mark.asyncio
    async def test_a_dormant_skill_still_counts(self, session: AsyncSession, grant_skill: GrantSkillFactory) -> None:
        await grant_skill("player:dormant", motif_id=GRANTABLE_MOTIF, dormant=True)

        assert await skill_service.held_motif_ids(session, "player:dormant") == {GRANTABLE_MOTIF}

    @pytest.mark.asyncio
    async def test_an_evolved_child_and_its_parent_share_one_motif(
        self, session: AsyncSession, grant_skill: GrantSkillFactory
    ) -> None:
        await grant_skill("player:evolved", id="skill:parent", motif_id=GRANTABLE_MOTIF)
        await grant_skill("player:evolved", id="skill:child", lineage=["skill:parent"], motif_id=GRANTABLE_MOTIF)

        assert await skill_service.held_motif_ids(session, "player:evolved") == {GRANTABLE_MOTIF}

    @pytest.mark.asyncio
    async def test_two_skills_on_one_motif_are_one_id_and_a_second_motif_adds_one(
        self, session: AsyncSession, grant_skill: GrantSkillFactory
    ) -> None:
        await grant_skill("player:two", motif_id=GRANTABLE_MOTIF)
        await grant_skill("player:two", motif_id=GRANTABLE_MOTIF)
        assert await skill_service.held_motif_ids(session, "player:two") == {GRANTABLE_MOTIF}

        await grant_skill("player:two", motif_id=OTHER_MOTIF)

        assert await skill_service.held_motif_ids(session, "player:two") == {GRANTABLE_MOTIF, OTHER_MOTIF}

    @pytest.mark.asyncio
    async def test_a_death_that_keeps_nothing_empties_the_set(
        self, session: AsyncSession, grant_skill: GrantSkillFactory
    ) -> None:
        actor = "player:held-death"
        await grant_skill(actor, motif_id=GRANTABLE_MOTIF)
        assert await skill_service.held_motif_ids(session, actor) == {GRANTABLE_MOTIF}

        await skill_service.apply_player_death(session, death(actor), replay_key="replay:held-death:1")

        assert await skill_service.held_motif_ids(session, actor) == set()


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


class TestApplyPlayerDeath:
    """RFC 0007 A2: a player death keeps at most one skill and retires the decay debt."""

    @pytest.mark.asyncio
    async def test_it_leaves_only_the_kept_skill_at_its_prior_proficiency(
        self, session: AsyncSession, grant_skill: GrantSkillFactory
    ) -> None:
        actor = "player:death-kept"
        kept = await grant_skill(actor, id="skill:death-kept", proficiency=42.0)
        await grant_skill(actor, id="skill:death-dropped", proficiency=17.0)

        await skill_service.apply_player_death(
            session, death(actor, kept_skills=[kept.id]), replay_key="replay:death-kept:1"
        )

        remaining = await skill_service.skills_for(session, actor)
        assert [skill.id for skill in remaining] == ["skill:death-kept"]
        assert remaining[0].proficiency == pytest.approx(42.0)

    @pytest.mark.asyncio
    async def test_no_kept_skill_drops_every_skill(
        self, session: AsyncSession, grant_skill: GrantSkillFactory
    ) -> None:
        actor = "player:death-none"
        await grant_skill(actor, proficiency=40.0)
        await grant_skill(actor, proficiency=10.0)

        await skill_service.apply_player_death(session, death(actor), replay_key="replay:death-none:1")

        assert await skill_service.skills_for(session, actor) == []

    @pytest.mark.asyncio
    async def test_an_unknown_kept_skill_drops_everything(
        self, session: AsyncSession, grant_skill: GrantSkillFactory
    ) -> None:
        actor = "player:death-unknown"
        await grant_skill(actor, proficiency=40.0)

        await skill_service.apply_player_death(
            session, death(actor, kept_skills=["skill:never-held"]), replay_key="replay:death-unknown:1"
        )

        assert await skill_service.skills_for(session, actor) == []

    @pytest.mark.asyncio
    async def test_only_the_first_of_several_kept_skills_is_kept(
        self, session: AsyncSession, grant_skill: GrantSkillFactory
    ) -> None:
        """RFC 0011 A2: one slot keeps the first named id; the rest is cut and logged (slot_mismatch)."""
        actor = "player:death-two-kept"
        first = await grant_skill(actor, id="skill:death-first", proficiency=42.0)
        second = await grant_skill(actor, id="skill:death-second", proficiency=17.0)

        await skill_service.apply_player_death(
            session, death(actor, kept_skills=[first.id, second.id]), replay_key="replay:death-two-kept:1"
        )

        remaining = await skill_service.skills_for(session, actor)
        assert [skill.id for skill in remaining] == ["skill:death-first"]
        assert remaining[0].proficiency == pytest.approx(42.0)

    @pytest.mark.asyncio
    async def test_an_unknown_first_kept_id_drops_everything_even_when_the_second_is_held(
        self, session: AsyncSession, grant_skill: GrantSkillFactory
    ) -> None:
        """No fall-through: at one slot the first id is the whole claim; an unheld one keeps nothing."""
        actor = "player:death-unknown-first"
        held = await grant_skill(actor, id="skill:death-held-second", proficiency=40.0)

        await skill_service.apply_player_death(
            session,
            death(actor, kept_skills=["skill:never-held", held.id]),
            replay_key="replay:death-unknown-first:1",
        )

        assert await skill_service.skills_for(session, actor) == []

    @pytest.mark.asyncio
    async def test_an_npc_actor_is_untouched(self, session: AsyncSession, grant_skill: GrantSkillFactory) -> None:
        actor = "npc:persona:x:0"
        npc_skill = await grant_skill(actor, id="skill:npc-held", proficiency=40.0)
        await grant_skill(actor, id="skill:npc-also-held", proficiency=10.0)

        await skill_service.apply_player_death(
            session, death(actor, kept_skills=[npc_skill.id]), replay_key="replay:death-npc:1"
        )

        remaining = await skill_service.skills_for(session, actor)
        assert sorted(skill.id for skill in remaining) == ["skill:npc-also-held", "skill:npc-held"]

    @pytest.mark.asyncio
    async def test_an_anonymous_npc_actor_is_also_untouched(
        self, session: AsyncSession, grant_skill: GrantSkillFactory
    ) -> None:
        """An anonymous body has no persona either, so `social.persona_id_from_actor`
        answers `None` for it exactly as it would for a real player --
        `None` is "not persona-backed", not "is a player" (codex review #319
        round 2). The `NPC_ACTOR_PREFIX` check this guards against regressing
        to catches an anonymous NPC (`npc:anonymous`,
        `floors/floor_spawner.gd`'s own default) the same as a persona-backed
        one, and drops nothing it doesn't own."""
        actor = "npc:anonymous"
        held = await grant_skill(actor, id="skill:anon-npc-held", proficiency=40.0)
        await _seed_vitals(session, actor, proficiency=40.0)

        await skill_service.apply_player_death(
            session, death(actor, kept_skills=[held.id]), replay_key="replay:death-anon-npc:1"
        )

        remaining = await skill_service.skills_for(session, actor)
        assert [skill.id for skill in remaining] == ["skill:anon-npc-held"]
        for kind in VitalKind:
            row = await _vital(session, actor, kind)
            assert row is not None
            assert row.proficiency == pytest.approx(40.0)

    @pytest.mark.asyncio
    async def test_an_enemy_miniboss_actor_is_also_untouched(
        self, session: AsyncSession, grant_skill: GrantSkillFactory
    ) -> None:
        """Floor five's bravest is neither an NPC nor a player (RFC 0008 A3).

        Its id sits outside ``npc:`` as well, so a guard that only named the NPC
        space would have run D-DEATH's drop on it. The guard names the player
        space instead, and anybody outside it is left alone.
        """
        actor = "enemy:miniboss:event:5:0"
        held = await grant_skill(actor, id="skill:bravest-held", proficiency=40.0)
        await _seed_vitals(session, actor, proficiency=40.0)

        await skill_service.apply_player_death(session, death(actor), replay_key="replay:death-bravest:1")

        remaining = await skill_service.skills_for(session, actor)
        assert [skill.id for skill in remaining] == [held.id]
        for kind in VitalKind:
            row = await _vital(session, actor, kind)
            assert row is not None
            assert row.proficiency == pytest.approx(40.0)

    @pytest.mark.asyncio
    async def test_an_actor_with_no_skills_is_a_no_op(self, session: AsyncSession) -> None:
        await skill_service.apply_player_death(session, death("player:death-empty"), replay_key="replay:death-empty:1")

        assert await skill_service.skills_for(session, "player:death-empty") == []

    @pytest.mark.asyncio
    async def test_a_replayed_death_frame_leaves_skills_idempotent(
        self, session: AsyncSession, grant_skill: GrantSkillFactory
    ) -> None:
        """The link is at-least-once: a redelivered death frame (same seq, e.g.
        resent after a reconnect) must not drop skills or decay vitals a
        second time -- both settle exactly once, the guarantee A2's
        replay-key guard gives, mirroring `apply_panel_sacrifice`'s own for
        `panel_resolved`."""
        actor = "player:death-replay"
        kept = await grant_skill(actor, id="skill:kept-replay", proficiency=30.0)
        # Read once, up front: the replay's rollback expires every instance in
        # this shared session, and a lazy reload of `kept` afterwards would be
        # synchronous IO inside an async test.
        kept_id = kept.id
        await grant_skill(actor, id="skill:dropped-replay", proficiency=10.0)
        await _seed_vitals(session, actor, proficiency=40.0)

        for _ in range(2):
            await skill_service.apply_player_death(
                session, death(actor, kept_skills=[kept_id]), replay_key="replay:death-replay:1"
            )

        remaining = await skill_service.skills_for(session, actor)
        assert [skill.id for skill in remaining] == [kept_id]

        expected = vitals_decay_amount(decay_debt(FLOOR))
        for kind in VitalKind:
            row = await _vital(session, actor, kind)
            assert row is not None
            assert row.proficiency == pytest.approx(40.0 - expected)

    @pytest.mark.asyncio
    async def test_a_replayed_death_frame_logs_the_replay_and_broadcasts_once(
        self, session: AsyncSession, grant_skill: GrantSkillFactory
    ) -> None:
        actor = "player:death-replay-log"
        await grant_skill(actor, proficiency=10.0)
        queue = stream_service.subscribe(actor)

        with capture_logs(skill_service.LOGGER, level=logging.INFO) as records:
            for _ in range(2):
                await skill_service.apply_player_death(session, death(actor), replay_key="replay:death-replay-log:1")

        replayed = next(record for record in records if record.getMessage() == DEATH_REPLAYED_LOG)
        assert logged_text(replayed, "actor") == actor
        assert logged_text(replayed, "replay_key") == "replay:death-replay-log:1"

        queue.get_nowait()
        assert queue.empty()

    @pytest.mark.asyncio
    async def test_two_distinct_deaths_for_the_same_actor_both_decay_vitals(self, session: AsyncSession) -> None:
        """Two real deaths, not a replay: each carries its own `t_ms` and so
        its own replay key, and both must drain -- the same guarantee
        `test_apply_panel_sacrifice_with_different_replay_keys_drains_each_time`
        gives a sacrifice."""
        actor = "player:death-twice"
        await _seed_vitals(session, actor, proficiency=40.0)

        await skill_service.apply_player_death(session, death(actor), replay_key="replay:death-twice:1")
        await skill_service.apply_player_death(session, death(actor), replay_key="replay:death-twice:2")

        per_death = vitals_decay_amount(decay_debt(FLOOR))
        for kind in VitalKind:
            row = await _vital(session, actor, kind)
            assert row is not None
            assert row.proficiency == pytest.approx(40.0 - 2 * per_death)

    @pytest.mark.asyncio
    async def test_a_player_death_still_decays_vitals_by_half_the_floors_debt(
        self, session: AsyncSession, grant_skill: GrantSkillFactory
    ) -> None:
        """D-VITALS is unchanged by RFC 0007 A2: a death still costs the body half
        what it costs the tree, now computed straight off the floor instead of
        off the ``pending_decay`` column A2 retired and #340 dropped."""
        actor = "player:death-vitals"
        await grant_skill(actor, proficiency=80.0, use_count=use_count_from_proficiency(80.0))
        await _seed_vitals(session, actor, proficiency=40.0)

        await skill_service.apply_player_death(session, death(actor, floor=3), replay_key="replay:death-vitals:1")

        expected = vitals_decay_amount(decay_debt(3))
        for kind in VitalKind:
            row = await _vital(session, actor, kind)
            assert row is not None
            assert row.proficiency == pytest.approx(40.0 - expected)

    @pytest.mark.asyncio
    async def test_a_kept_skill_broadcasts_a_reset_then_restores_it(
        self, session: AsyncSession, grant_skill: GrantSkillFactory
    ) -> None:
        kept = await grant_skill("player:death-broadcast-kept", id="skill:kept-one", proficiency=42.0)
        await grant_skill("player:death-broadcast-kept", id="skill:dropped-one", proficiency=10.0)
        queue = stream_service.subscribe("player:death-broadcast-kept")

        await skill_service.apply_player_death(
            session,
            death("player:death-broadcast-kept", kept_skills=[kept.id]),
            replay_key="replay:death-broadcast-kept:1",
        )

        first_event, first_payload = queue.get_nowait()
        assert first_event == "decay"
        assert first_payload == {"actor": "player:death-broadcast-kept", "distribution": {}, "reset": True}

        second_event, second_payload = queue.get_nowait()
        assert second_event == "grant"
        assert second_payload["actor"] == "player:death-broadcast-kept"
        assert second_payload["skill"]["id"] == kept.id
        assert second_payload["skill"]["proficiency"] == pytest.approx(42.0)
        assert queue.empty()

    @pytest.mark.asyncio
    async def test_dropping_everything_broadcasts_only_the_reset(
        self, session: AsyncSession, grant_skill: GrantSkillFactory
    ) -> None:
        await grant_skill("player:death-broadcast-none", proficiency=10.0)
        queue = stream_service.subscribe("player:death-broadcast-none")

        await skill_service.apply_player_death(
            session, death("player:death-broadcast-none"), replay_key="replay:death-broadcast-none:1"
        )

        event, payload = queue.get_nowait()
        assert event == "decay"
        assert payload == {"actor": "player:death-broadcast-none", "distribution": {}, "reset": True}
        assert queue.empty()


class TestPlayerDeathEndsTheBody:
    """RFC 0011 A1 (#545): a death that keeps nothing ends the body; one that keeps a skill does not.

    Keyed on the frame's own ``kept_skills`` (R3), never on what the oracle
    honoured: a frame naming a skill the player does not hold still kept
    something, so the body stays, and the disagreement is logged.
    """

    @pytest.mark.asyncio
    async def test_keeping_a_skill_leaves_the_body_alone(
        self,
        session: AsyncSession,
        session_maker: async_sessionmaker[AsyncSession],
        grant_skill: GrantSkillFactory,
    ) -> None:
        actor = "player:body-kept"
        kept = await grant_skill(actor, id="skill:body-kept", proficiency=42.0)
        await grant_skill(actor, proficiency=10.0)
        await seed_body(session, actor)

        await skill_service.apply_player_death(
            session, death(actor, kept_skills=[kept.id]), replay_key="replay:body-kept:1"
        )

        [row] = await body_rows(session_maker, actor)
        assert (row.ordinal, row.ended_at) == (0, None)

    @pytest.mark.asyncio
    async def test_keeping_nothing_ends_the_body_opens_the_next_and_logs_it_once(
        self,
        session: AsyncSession,
        session_maker: async_sessionmaker[AsyncSession],
        grant_skill: GrantSkillFactory,
    ) -> None:
        actor = "player:body-none"
        await grant_skill(actor, proficiency=40.0)
        await grant_skill(actor, proficiency=10.0)

        with capture_logs(skill_service.LOGGER, level=logging.INFO) as records:
            await skill_service.apply_player_death(session, death(actor), replay_key="replay:body-none:1")

        zero, one = await body_rows(session_maker, actor)
        assert zero.ended_at is not None
        assert (one.ordinal, one.slots, one.ended_at, one.bested_bravest_at) == (1, 1, None, None)
        [ended] = [record for record in records if record.getMessage() == BODY_ENDED_LOG]
        assert logged_extra_fields(ended) == {
            "actor_ref",
            "floor",
            "ended_ordinal",
            "next_ordinal",
            "slots_lost",
            "door",
            "skills_dropped",
        }
        assert logged_text(ended, "actor_ref") == body_service.actor_ref(actor)
        assert logged_number(ended, "floor") == FLOOR
        assert logged_number(ended, "ended_ordinal") == 0
        assert logged_number(ended, "next_ordinal") == 1
        assert logged_number(ended, "slots_lost") == 1
        assert logged_text(ended, "door") == "kept_nothing"
        assert logged_number(ended, "skills_dropped") == 2
        assert "actor" not in ended.__dict__
        assert all("player:" not in str(value) for value in ended.__dict__.values())

    @pytest.mark.asyncio
    async def test_omitting_the_keep_decision_ends_the_body(
        self, session: AsyncSession, session_maker: async_sessionmaker[AsyncSession]
    ) -> None:
        actor = "player:body-keep-omitted"
        await seed_body(session, actor)
        death_without_keep_decision = DeathPayload(actor=actor, floor=FLOOR, killer="player:1", t_ms=12_000)

        await skill_service.apply_player_death(
            session, death_without_keep_decision, replay_key="replay:body-keep-omitted:1"
        )

        _zero, one = await body_rows(session_maker, actor)
        assert (one.ordinal, one.ended_at, one.slots) == (1, None, 1)

    @pytest.mark.asyncio
    @pytest.mark.parametrize("door", ["ratchet_death_roll", "cant_pay_fallthrough", "let_go_naming_none"])
    async def test_every_keep_nothing_door_loses_the_slots_the_mark_and_the_skills(
        self,
        session: AsyncSession,
        session_maker: async_sessionmaker[AsyncSession],
        grant_skill: GrantSkillFactory,
        door: str,
    ) -> None:
        """The three doors arrive as one identical frame: an empty ``kept_skills``.

        ``game_over_flow.gd``'s ``_die_with_nothing_kept`` sends it for a failed
        ratchet roll and for a death that cannot pay, and ``_let_go`` sends it
        when the player names nothing; the frame carries no door (R1).
        """
        actor = f"player:body-door-{door}"
        await grant_skill(actor, proficiency=40.0)
        await grant_skill(actor, proficiency=10.0)
        await grant_skill(actor, proficiency=5.0)
        await seed_body(session, actor, slots=3, stamps=BESTED)

        await skill_service.apply_player_death(session, death(actor), replay_key=f"replay:{door}:1")

        assert await skill_service.skills_for(session, actor) == []
        _zero, one = await body_rows(session_maker, actor)
        assert (one.ordinal, one.slots, one.bested_bravest_at) == (1, 1, None)
        assert await teaching_service.peek_body_has_bested_bravest(session, actor) is False

    @pytest.mark.asyncio
    async def test_a_replayed_keep_nothing_death_ends_the_body_once(
        self, session: AsyncSession, session_maker: async_sessionmaker[AsyncSession]
    ) -> None:
        actor = "player:body-replay"

        with capture_logs(skill_service.LOGGER, level=logging.INFO) as records:
            for _ in range(2):
                await skill_service.apply_player_death(session, death(actor), replay_key="replay:body-replay:1")

        rows = await body_rows(session_maker, actor)
        assert [(row.ordinal, row.ended_at is None) for row in rows] == [(0, False), (1, True)]
        assert len([record for record in records if record.getMessage() == BODY_ENDED_LOG]) == 1

    @pytest.mark.asyncio
    async def test_naming_a_skill_not_held_still_kept_something_and_logs_the_mismatch(
        self,
        session: AsyncSession,
        session_maker: async_sessionmaker[AsyncSession],
        grant_skill: GrantSkillFactory,
    ) -> None:
        """R3: the frame kept something, so the body stays, even though the oracle honoured nothing."""
        actor = "player:body-not-held"
        held = await grant_skill(actor, proficiency=40.0)
        await seed_body(session, actor)

        with capture_logs(skill_service.LOGGER, level=logging.INFO) as records:
            await skill_service.apply_player_death(
                session, death(actor, kept_skills=["skill:never-held", held.id]), replay_key="replay:body-not-held:1"
            )

        [row] = await body_rows(session_maker, actor)
        assert (row.ordinal, row.ended_at) == (0, None)
        assert BODY_ENDED_LOG not in logged_events(records)
        [mismatch] = [record for record in records if record.getMessage() == BODY_KEPT_NOT_HELD_LOG]
        assert logged_extra_fields(mismatch) == {"actor_ref", "floor", "kept_named", "skills_held"}
        assert logged_number(mismatch, "kept_named") == 2
        assert logged_number(mismatch, "skills_held") == 1
        assert logged_text(mismatch, "actor_ref") == body_service.actor_ref(actor)
        assert "actor" not in mismatch.__dict__

    @pytest.mark.asyncio
    async def test_a_non_player_death_gains_no_body(
        self, session: AsyncSession, session_maker: async_sessionmaker[AsyncSession]
    ) -> None:
        actor = "npc:persona:x:0"

        await skill_service.apply_player_death(session, death(actor), replay_key="replay:body-npc:1")

        assert await body_rows(session_maker, actor) == []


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
    async def test_dropping_skills_logs_what_was_kept(
        self,
        session: AsyncSession,
        session_maker: async_sessionmaker[AsyncSession],
        grant_skill: GrantSkillFactory,
    ) -> None:
        actor = "player:death-log"
        kept = await grant_skill(actor, id="skill:death-log-kept", proficiency=50.0)
        dropped_a = await grant_skill(
            actor,
            id="skill:death-log-a",
            proficiency=20.0,
            use_count=3.0,
            dormant=True,
            evolved_at=datetime(2026, 1, 2, tzinfo=UTC),
        )
        dropped_b = await grant_skill(actor, id="skill:death-log-b", proficiency=20.0)
        await _seed_vitals(session, actor, proficiency=40.0)

        with capture_logs(skill_service.LOGGER, level=logging.INFO) as records:
            await skill_service.apply_player_death(
                session, death(actor, kept_skills=[kept.id]), replay_key="replay:death-log:1"
            )

        dropped = next(record for record in records if record.getMessage() == DEATH_DROPPED_LOG)
        assert logged_text(dropped, "actor") == actor
        assert logged_list(dropped, KEPT_SKILLS_FIELD) == ["skill:death-log-kept"]
        assert logged_number(dropped, "dropped") == 2
        # The structured deletion audit preserves the complete pre-delete rows;
        # this log remains the compact operational summary.
        assert sorted(logged_list(dropped, "dropped_skills"), key=lambda row: row["skill_id"]) == [
            {"skill_id": "skill:death-log-a", "proficiency": pytest.approx(20.0)},
            {"skill_id": "skill:death-log-b", "proficiency": pytest.approx(20.0)},
        ]
        async with session_maker() as observer:
            result = await observer.execute(
                select(ActivityLog).where(col(ActivityLog.resource_type) == skill_service.SKILL_DELETION_RESOURCE_TYPE)
            )
            [audit] = list(result.scalars())
        assert sorted(audit.details["skills"], key=lambda row: row["id"]) == sorted(
            [dropped_a.model_dump(mode="json"), dropped_b.model_dump(mode="json")], key=lambda row: row["id"]
        )
        expected = vitals_decay_amount(decay_debt(FLOOR))
        for kind in VitalKind:
            assert logged_number(dropped, f"{kind.value}_decay_amount") == pytest.approx(expected)

    @pytest.mark.asyncio
    async def test_dropping_skills_logs_only_the_ids_actually_kept(
        self, session: AsyncSession, grant_skill: GrantSkillFactory
    ) -> None:
        """The log names what was kept, not what was claimed: an unknown first id keeps nothing, so ``[]``."""
        actor = "player:death-log-none"
        held = await grant_skill(actor, id="skill:death-log-none-held", proficiency=20.0)

        with capture_logs(skill_service.LOGGER, level=logging.INFO) as records:
            await skill_service.apply_player_death(
                session, death(actor, kept_skills=["skill:never-held", held.id]), replay_key="replay:death-log-none:1"
            )

        dropped = next(record for record in records if record.getMessage() == DEATH_DROPPED_LOG)
        assert logged_list(dropped, KEPT_SKILLS_FIELD) == []
        assert logged_number(dropped, "dropped") == 1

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
