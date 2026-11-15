"""The bank reader an offer selects new skills from (RFC 0017 A4, ``crossing_bank_service.best_banked``)."""

from collections.abc import Callable
from datetime import UTC, datetime, timedelta

from sqlalchemy.ext.asyncio import AsyncSession

from isekai_oracle.services import crossing_bank_service, skill_service
from isekai_oracle.services.crossing_bank_service import BankedMotif
from isekai_oracle.tests.integration.support.crossing_bank import seed_bank_row
from isekai_oracle.tests.integration.support.skills import GrantSkillFactory

T0 = datetime(2026, 1, 1, tzinfo=UTC)


async def test_one_row_per_motif_with_the_best_score(session: AsyncSession, actor: str) -> None:
    await seed_bank_row(session, actor, "motif:a", score=4.0, difficulty_tier=1, event_ids=["e-low"])
    await seed_bank_row(session, actor, "motif:a", score=9.0, difficulty_tier=3, event_ids=["e-high"])
    await seed_bank_row(session, actor, "motif:b", score=5.0)

    banked = await crossing_bank_service.best_banked(session, actor)

    assert banked == [
        BankedMotif(motif_id="motif:a", score=9.0, difficulty_tier=3, event_ids=("e-high",)),
        BankedMotif(motif_id="motif:b", score=5.0, difficulty_tier=1, event_ids=("e-1",)),
    ]


async def test_a_tied_score_takes_the_latest_row(session: AsyncSession, actor: str) -> None:
    await seed_bank_row(session, actor, "motif:a", score=6.0, event_ids=["e-old"], created_at=T0)
    await seed_bank_row(session, actor, "motif:a", score=6.0, event_ids=["e-new"], created_at=T0 + timedelta(hours=1))

    (banked,) = await crossing_bank_service.best_banked(session, actor)

    assert banked.event_ids == ("e-new",)


async def test_other_actors_rows_are_excluded(session: AsyncSession, actor_factory: Callable[[], str]) -> None:
    mine, theirs = actor_factory(), actor_factory()
    await seed_bank_row(session, theirs, "motif:a", score=9.0)

    assert await crossing_bank_service.best_banked(session, mine) == []


async def test_held_skill_count_counts_dormant_rows_and_excludes_other_actors(
    session: AsyncSession, actor_factory: Callable[[], str], grant_skill: GrantSkillFactory
) -> None:
    mine, theirs = actor_factory(), actor_factory()
    await grant_skill(mine)
    await grant_skill(mine, proficiency=0.0, dormant=True)
    await grant_skill(theirs)

    assert await skill_service.held_skill_count(session, mine) == 2
