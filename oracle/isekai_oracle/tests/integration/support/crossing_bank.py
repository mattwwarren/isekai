"""A reader and a seeder for the crossing bank (RFC 0017 A1, read by the offer since A4).

Several suites in two directories read or seed these rows -- the ``link_service``
bank suite, the offer suites, ``test_dominant_skip.py`` and
``test_demo_assert_grant.py`` -- so they live here rather than as a private copy
in each. The readers expire the
identity map first, as ``support/invention.py``'s ``_taught_jobs`` does, so a
row the write under test just committed is read from the database.
"""

from sqlalchemy import select
from sqlalchemy.ext.asyncio import AsyncSession
from sqlmodel import col

from isekai_oracle.models.crossing_bank import CrossingBank
from isekai_oracle.tests.helpers.invention import DODGE_BURST, SNEAK_OBSERVE


async def bank_rows(session: AsyncSession, actor: str) -> list[CrossingBank]:
    """Every banked crossing of ``actor``, oldest first."""
    session.expire_all()
    result = await session.execute(
        select(CrossingBank)
        .where(col(CrossingBank.actor) == actor)
        .order_by(col(CrossingBank.created_at), col(CrossingBank.id))
    )
    return list(result.scalars().all())


BANK_ROW_DEFAULTS: dict[str, object] = {"rotation": 0, "score": 7.0, "difficulty_tier": 1, "event_ids": ["e-1"]}
"""What a seeded row carries unless the caller overrides it (``make_crossing``'s defaults-dict shape)."""


async def seed_bank_row(
    session: AsyncSession, actor: str, motif_id: str, *, floor: int = 1, **overrides: object
) -> CrossingBank:
    """One committed bank row for ``actor`` on ``motif_id``; ``overrides`` set ``rotation``, ``score`` and the rest."""
    row = CrossingBank(**{**BANK_ROW_DEFAULTS, **overrides}, actor=actor, motif_id=motif_id, floor=floor)
    session.add(row)
    await session.commit()
    await session.refresh(row)
    return row


async def seed_bank_two(
    session: AsyncSession, actor: str, first: str = SNEAK_OBSERVE, second: str = DODGE_BURST
) -> None:
    """Two banked motifs of distinct primary verbs that no seeded skill holds: two new-skill options."""
    await seed_bank_row(session, actor, first, score=9.0)
    await seed_bank_row(session, actor, second, score=8.0)
