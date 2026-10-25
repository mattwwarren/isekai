"""An event's ``skills_fired`` credits the granted skills it names through the link's ingest (D-PREDICT).

Integration rather than unit because every step is a write:
``tests/unit/conftest`` refuses a database session.
"""

from __future__ import annotations

from collections.abc import Callable

import pytest
from sqlalchemy.ext.asyncio import AsyncSession

from isekai_oracle.domain.rounding import round_half_away_from_zero
from isekai_oracle.domain.skill_progress import use_count_from_proficiency
from isekai_oracle.invention import service as invention_service
from isekai_oracle.models.skill import GrantedSkill
from isekai_oracle.motifs.engine import MotifEngine
from isekai_oracle.services import link_service
from isekai_oracle.tests.integration.link_service.conftest import CROWD, _no_enqueue
from isekai_oracle.tests.integration.support.link_frames import skills_fired_event
from isekai_oracle.tests.integration.support.skills import GrantSkillFactory


class TestSkillsFiredCredit:
    """An event's ``skills_fired`` is the authority telling the oracle which
    granted skills its own approximation fired (D-PREDICT). The oracle credits
    those through the same ``credit_fires`` path a natively-detected crossing
    uses -- the authority names skills, and ``GrantedSkill.motif_id`` is what
    turns each one back into the motif the credit is keyed on.
    """

    @pytest.fixture(autouse=True)
    def _no_invention(self, monkeypatch: pytest.MonkeyPatch) -> None:
        monkeypatch.setattr(invention_service, "enqueue", _no_enqueue)

    async def test_an_events_skills_fired_ids_credit_the_named_skills(
        self,
        session: AsyncSession,
        crowd_engine: MotifEngine,
        actor: str,
        grant_skill: GrantSkillFactory,
    ) -> None:
        assert crowd_engine is not None
        skill = await grant_skill(actor, id="skill:tide-step", motif_id=CROWD)

        await link_service.ingest_events(session, [skills_fired_event(actor, ["skill:tide-step"])])

        await session.refresh(skill)
        assert skill.use_count > 0.0

    async def test_an_event_with_no_skills_fired_credits_nothing_new_via_that_path(
        self,
        session: AsyncSession,
        crowd_engine: MotifEngine,
        actor: str,
        grant_skill: GrantSkillFactory,
    ) -> None:
        assert crowd_engine is not None
        skill = await grant_skill(actor, id="skill:tide-step", motif_id=CROWD)

        await link_service.ingest_events(session, [skills_fired_event(actor, [])])

        await session.refresh(skill)
        assert skill.use_count == pytest.approx(0.0)

    async def test_a_skill_id_this_world_never_granted_is_ignored_rather_than_an_error(
        self,
        session: AsyncSession,
        crowd_engine: MotifEngine,
        actor: str,
        grant_skill: GrantSkillFactory,
    ) -> None:
        assert crowd_engine is not None
        skill = await grant_skill(actor, id="skill:tide-step", motif_id=CROWD)

        await link_service.ingest_events(session, [skills_fired_event(actor, ["skill:never-granted"])])

        await session.refresh(skill)
        assert skill.use_count == pytest.approx(0.0)

    async def test_a_replayed_events_skills_fired_does_not_double_credit(
        self,
        session: AsyncSession,
        crowd_engine: MotifEngine,
        actor: str,
        grant_skill: GrantSkillFactory,
    ) -> None:
        """The link buffer is at-least-once: a lost ack replays the identical
        batch. ``credited_events`` is what keeps the second delivery from paying
        out again, the same filter the teaching step above already relies on.
        """
        assert crowd_engine is not None
        skill = await grant_skill(actor, id="skill:tide-step", motif_id=CROWD)
        events = [skills_fired_event(actor, ["skill:tide-step"])]

        await link_service.ingest_events(session, events)
        await session.refresh(skill)
        after_first = skill.use_count

        await link_service.ingest_events(session, events)

        await session.refresh(skill)
        assert skill.use_count == pytest.approx(after_first)

    async def test_another_actors_grant_is_never_credited_by_this_actors_fire(
        self,
        session: AsyncSession,
        crowd_engine: MotifEngine,
        actor_factory: Callable[[], str],
        grant_skill: GrantSkillFactory,
    ) -> None:
        assert crowd_engine is not None
        mine, theirs = actor_factory(), actor_factory()
        my_skill = await grant_skill(mine, id="skill:mine", motif_id=CROWD)
        their_skill = await grant_skill(theirs, id="skill:theirs", motif_id=CROWD)

        await link_service.ingest_events(session, [skills_fired_event(mine, ["skill:mine", "skill:theirs"])])

        await session.refresh(my_skill)
        await session.refresh(their_skill)
        assert my_skill.use_count > 0.0
        assert their_skill.use_count == pytest.approx(0.0)

    async def test_naming_a_skill_the_firing_actor_does_not_own_credits_nothing(
        self,
        session: AsyncSession,
        crowd_engine: MotifEngine,
        actor_factory: Callable[[], str],
        grant_skill: GrantSkillFactory,
    ) -> None:
        """A fire is keyed on ``(actor, motif_id)``, so an id belonging to
        somebody else would otherwise resolve to *this* actor's own skill on the
        same motif -- crediting a fire that never happened.
        """
        assert crowd_engine is not None
        mine, theirs = actor_factory(), actor_factory()
        my_skill = await grant_skill(mine, id="skill:mine", motif_id=CROWD)
        await grant_skill(theirs, id="skill:theirs", motif_id=CROWD)

        await link_service.ingest_events(session, [skills_fired_event(mine, ["skill:theirs"])])

        await session.refresh(my_skill)
        assert my_skill.use_count == pytest.approx(0.0)

    # The push rule (#784): a credited fire marks its actor due for a skills
    # push when the displayed percent moves or the skill leaves zero.

    async def _fire_once(self, session: AsyncSession, actor: str, skill: GrantedSkill) -> tuple[float, float]:
        before = skill.proficiency
        await link_service.ingest_events(session, [skills_fired_event(actor, [skill.id])])
        await session.refresh(skill)
        return before, skill.proficiency

    async def test_a_fire_that_moves_the_displayed_percent_marks_the_actor_due(
        self, session: AsyncSession, crowd_engine: MotifEngine, actor: str, grant_skill: GrantSkillFactory
    ) -> None:
        assert crowd_engine is not None
        skill = await grant_skill(
            actor,
            id="skill:tide-step",
            motif_id=CROWD,
            proficiency=49.499,
            use_count=use_count_from_proficiency(49.499),
        )

        before, after = await self._fire_once(session, actor, skill)

        assert round_half_away_from_zero(before) == 49
        assert round_half_away_from_zero(after) >= 50
        assert link_service.actor_skills_due() == [actor]

    async def test_a_fire_that_leaves_the_displayed_percent_marks_nothing(
        self, session: AsyncSession, crowd_engine: MotifEngine, actor: str, grant_skill: GrantSkillFactory
    ) -> None:
        assert crowd_engine is not None
        skill = await grant_skill(
            actor, id="skill:tide-step", motif_id=CROWD, proficiency=1.0, use_count=use_count_from_proficiency(1.0)
        )

        before, after = await self._fire_once(session, actor, skill)

        assert after > before
        assert round_half_away_from_zero(before) == round_half_away_from_zero(after) == 1
        assert link_service.actor_skills_due() == []

    async def test_a_drained_skill_leaving_zero_is_due_though_its_percent_stays_zero(
        self, session: AsyncSession, crowd_engine: MotifEngine, actor: str, grant_skill: GrantSkillFactory
    ) -> None:
        """What a sacrifice leaves (D-SACRIFICE): 0.0, the curve's clamp, and dormant."""
        assert crowd_engine is not None
        skill = await grant_skill(
            actor,
            id="skill:tide-step",
            motif_id=CROWD,
            proficiency=0.0,
            use_count=use_count_from_proficiency(0.0),
            dormant=True,
        )

        before, after = await self._fire_once(session, actor, skill)

        assert 0.0 < after < 1e-5
        assert round_half_away_from_zero(before) == round_half_away_from_zero(after) == 0
        assert link_service.actor_skills_due() == [actor]

    async def test_a_fresh_grant_credited_to_about_a_fifth_is_due(
        self, session: AsyncSession, crowd_engine: MotifEngine, actor: str, grant_skill: GrantSkillFactory
    ) -> None:
        assert crowd_engine is not None
        skill = await grant_skill(
            actor, id="skill:tide-step", motif_id=CROWD, proficiency=0.0, use_count=use_count_from_proficiency(0.19)
        )

        before, after = await self._fire_once(session, actor, skill)

        assert before == 0.0
        assert 0.0 < after < 0.5
        assert round_half_away_from_zero(before) == round_half_away_from_zero(after) == 0
        assert link_service.actor_skills_due() == [actor]

    async def test_a_default_fresh_grant_is_due_by_its_percent(
        self, session: AsyncSession, crowd_engine: MotifEngine, actor: str, grant_skill: GrantSkillFactory
    ) -> None:
        """A row at 0.0 with ``use_count`` 0.0 jumps to about 6.6 on its first fire: both clauses hold."""
        assert crowd_engine is not None
        skill = await grant_skill(actor, id="skill:tide-step", motif_id=CROWD)

        _, after = await self._fire_once(session, actor, skill)

        assert round_half_away_from_zero(after) > 0
        assert link_service.actor_skills_due() == [actor]

    async def test_a_replayed_event_marks_nothing(
        self, session: AsyncSession, crowd_engine: MotifEngine, actor: str, grant_skill: GrantSkillFactory
    ) -> None:
        assert crowd_engine is not None
        await grant_skill(actor, id="skill:tide-step", motif_id=CROWD)
        events = [skills_fired_event(actor, ["skill:tide-step"])]
        await link_service.ingest_events(session, events)
        assert link_service.take_actor_skills_due() == [actor]

        await link_service.ingest_events(session, events)

        assert link_service.actor_skills_due() == []

    async def test_naming_another_actors_skill_marks_nothing(
        self,
        session: AsyncSession,
        crowd_engine: MotifEngine,
        actor_factory: Callable[[], str],
        grant_skill: GrantSkillFactory,
    ) -> None:
        assert crowd_engine is not None
        mine, theirs = actor_factory(), actor_factory()
        await grant_skill(theirs, id="skill:theirs", motif_id=CROWD)

        await link_service.ingest_events(session, [skills_fired_event(mine, ["skill:theirs"])])

        assert link_service.actor_skills_due() == []
