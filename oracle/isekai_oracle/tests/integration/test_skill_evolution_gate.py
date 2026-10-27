"""Only a player body and the boss evolve a skill through the model (#869, R1).

A refused holder still earns proficiency and use count on every fire. What it
never does is reach ``invention_service.enqueue_evolution``, which is where
``evolved_at`` is claimed, so its skill is never marked evolved by a call that
never ran. Skills a refused body already holds stay as stored.

Every job here is parked (``parked_invention_jobs``), so no model client is
ever resolved (D-LLM).

Integration rather than unit because every step is a write:
``tests/unit/conftest`` refuses a database session.
"""

from __future__ import annotations

import logging

import pytest
from sqlalchemy.ext.asyncio import AsyncSession

from isekai_oracle.domain.skill_progress import EVOLUTION_THRESHOLD, use_count_from_proficiency
from isekai_oracle.invention import service as invention_service
from isekai_oracle.models.skill import GrantedSkill
from isekai_oracle.motifs.engine import SkillFire
from isekai_oracle.services import invention_gate, skill_service
from isekai_oracle.tests.helpers.invention_actors import ADMITTED_ACTORS, WIRE_REFUSED_ACTORS
from isekai_oracle.tests.helpers.logs import capture_logs, logged_named, logged_text
from isekai_oracle.tests.integration.support.credit import _fire
from isekai_oracle.tests.integration.support.invention import _job_count
from isekai_oracle.tests.integration.support.skills import GrantSkillFactory

pytestmark = pytest.mark.usefixtures("parked_invention_jobs")

JUST_BELOW = EVOLUTION_THRESHOLD - 1.0
"""One fire carries a skill granted here over the threshold, as ``TestEvolutionThreshold`` does."""


async def _at_the_threshold(grant_skill: GrantSkillFactory, actor: str) -> GrantedSkill:
    return await grant_skill(actor, proficiency=JUST_BELOW, use_count=use_count_from_proficiency(JUST_BELOW))


@pytest.fixture
def evolution_calls(monkeypatch: pytest.MonkeyPatch) -> list[str]:
    """Every holder ``enqueue_evolution`` was handed, passing through to the real (parked) call."""
    called: list[str] = []
    real = invention_service.enqueue_evolution

    async def spy(session: AsyncSession, parent: GrantedSkill, fire: SkillFire) -> object:
        called.append(fire.actor)
        return await real(session, parent, fire)

    monkeypatch.setattr(invention_service, "enqueue_evolution", spy)
    return called


def _gated(records: list[logging.LogRecord]) -> list[logging.LogRecord]:
    return logged_named(records, invention_gate.INVENTION_GATED)


class TestWhoseSkillEvolves:
    @pytest.mark.parametrize(("kind", "actor"), WIRE_REFUSED_ACTORS)
    async def test_a_refused_body_is_credited_but_never_enqueued_or_marked_evolved(
        self,
        session: AsyncSession,
        grant_skill: GrantSkillFactory,
        evolution_calls: list[str],
        kind: str,
        actor: str,
    ) -> None:
        skill = await _at_the_threshold(grant_skill, actor)

        with capture_logs(invention_gate.LOGGER, logging.INFO) as records:
            await skill_service.credit_fires(session, [_fire(actor)])

        await session.refresh(skill)
        assert skill.proficiency >= EVOLUTION_THRESHOLD
        assert skill.evolved_at is None
        assert await _job_count(session, actor) == 0
        assert evolution_calls == []
        [gated] = _gated(records)
        assert logged_text(gated, "actor_kind") == kind

    @pytest.mark.parametrize("actor", ADMITTED_ACTORS)
    async def test_a_player_or_the_boss_still_evolves(
        self, session: AsyncSession, grant_skill: GrantSkillFactory, evolution_calls: list[str], actor: str
    ) -> None:
        skill = await _at_the_threshold(grant_skill, actor)

        with capture_logs(invention_gate.LOGGER, logging.INFO) as records:
            await skill_service.credit_fires(session, [_fire(actor)])

        await session.refresh(skill)
        assert skill.evolved_at is not None
        assert await _job_count(session, actor) == 1
        assert evolution_calls == [actor]
        assert _gated(records) == []


class TestARefusedHolderAcrossFires:
    async def test_it_stays_unclaimed_and_logs_once(
        self, session: AsyncSession, grant_skill: GrantSkillFactory, evolution_calls: list[str]
    ) -> None:
        actor = "enemy:room:1:0:0"
        skill = await _at_the_threshold(grant_skill, actor)

        with capture_logs(invention_gate.LOGGER, logging.INFO) as records:
            for _ in range(6):
                await skill_service.credit_fires(session, [_fire(actor)])

        await session.refresh(skill)
        assert skill.evolved_at is None
        assert await _job_count(session, actor) == 0
        assert evolution_calls == []
        [gated] = _gated(records)
        assert gated.levelno == logging.INFO
        assert logged_text(gated, "source") == invention_gate.SOURCE_EVOLUTION
        assert logged_text(gated, "actor") == actor
        assert logged_text(gated, "motif_id") == skill.motif_id
        assert gated.__dict__["score"] is None
        assert logged_text(gated, "actor_kind") == "enemy"
        assert logged_text(gated, "reason") == invention_gate.REASON_ACTOR_KIND

    async def test_unidentified_bodies_share_a_kind_and_a_malformed_id_gets_its_own(
        self, session: AsyncSession, grant_skill: GrantSkillFactory
    ) -> None:
        actors = ("actor:123", "actor:456", "Player:1")
        for actor in actors:
            await _at_the_threshold(grant_skill, actor)

        with capture_logs(invention_gate.LOGGER, logging.INFO) as records:
            for actor in actors:
                await skill_service.credit_fires(session, [_fire(actor)])

        assert [(logged_text(r, "actor"), logged_text(r, "actor_kind")) for r in _gated(records)] == [
            ("actor:123", "unidentified"),
            ("Player:1", "other"),
        ]

    async def test_the_evolution_log_is_independent_of_the_crossing_log(
        self, session: AsyncSession, grant_skill: GrantSkillFactory
    ) -> None:
        actor = "enemy:room:1:0:0"
        await _at_the_threshold(grant_skill, actor)

        with capture_logs(invention_gate.LOGGER, logging.INFO) as records:
            invention_gate.log_withheld_once(invention_gate.SOURCE_CROSSING, "enemy", actor, "crowd_intimidate", 7.0)
            await skill_service.credit_fires(session, [_fire(actor)])

        assert [(logged_text(r, "source"), logged_text(r, "actor_kind")) for r in _gated(records)] == [
            (invention_gate.SOURCE_CROSSING, "enemy"),
            (invention_gate.SOURCE_EVOLUTION, "enemy"),
        ]
