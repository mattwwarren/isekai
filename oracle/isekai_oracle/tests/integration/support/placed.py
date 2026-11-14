"""Readers and a seeder for the placed attribute layer and its two audits (RFC 0017 A3).

Three suites read or seed these rows -- the placement service suite, the link
suite and the death suite -- so they live here rather than as a private copy
in each, after ``support/crossing_bank.py``. The readers use a session of their
own, as ``support/bodies.py``'s ``body_rows`` does, so what they see is what
committed.
"""

from collections.abc import Mapping
from dataclasses import dataclass, field

from sqlalchemy import select
from sqlalchemy.dialects.postgresql import insert as pg_insert
from sqlalchemy.ext.asyncio import AsyncSession, async_sessionmaker
from sqlmodel import col

from isekai_oracle.contract.common import ATTRIBUTES
from isekai_oracle.models.activity_log import ActivityLog
from isekai_oracle.models.body import Body
from isekai_oracle.models.placed_attribute import PlacedAttribute
from isekai_oracle.services import body_service, placed_service


async def placed_rows(session_maker: async_sessionmaker[AsyncSession], actor: str) -> list[PlacedAttribute]:
    """Every committed ``placed_attribute`` row of ``actor``, ordered by ``(body_ordinal, attribute)``."""
    async with session_maker() as observer:
        result = await observer.execute(
            select(PlacedAttribute)
            .where(col(PlacedAttribute.actor) == actor)
            .order_by(col(PlacedAttribute.body_ordinal), col(PlacedAttribute.attribute))
        )
        return list(result.scalars().all())


def points_of(rows: list[PlacedAttribute], body_ordinal: int = 0) -> dict[str, int]:
    """One body's layer as ``{attribute: points}``, read off ``placed_rows``."""
    return {row.attribute: row.points for row in rows if row.body_ordinal == body_ordinal}


@dataclass(frozen=True, slots=True)
class LayerSeed:
    """What ``seed_layer`` writes: one body's six rows.

    ``points`` and ``life_spent`` are per attribute, 0 for any attribute not
    named; ``life_ordinal`` is the high-water on every row; ``body_ordinal``
    names the body, used for both the ``Body`` insert and the six rows.
    """

    points: Mapping[str, int] = field(default_factory=dict)
    life_spent: Mapping[str, int] = field(default_factory=dict)
    life_ordinal: int = 0
    body_ordinal: int = body_service.FIRST_ORDINAL


async def seed_layer(session: AsyncSession, actor: str, seed: LayerSeed | None = None) -> None:
    """All six committed rows of one body's layer, as ``seed`` says (an empty body-0 layer by default).

    The body row ``(actor, seed.body_ordinal)`` is inserted open when no row
    conflicts with it, so the layer has a body to be joined on. An earlier body
    row is left as the caller made it: a caller that wants body 0 closed and
    body 1 open ends body 0 itself (``end_current_body``) before seeding 1.
    """
    seed = seed or LayerSeed()
    await session.execute(pg_insert(Body).values(actor=actor, ordinal=seed.body_ordinal).on_conflict_do_nothing())
    for attribute in ATTRIBUTES:
        session.add(
            PlacedAttribute(
                actor=actor,
                body_ordinal=seed.body_ordinal,
                attribute=attribute,
                points=seed.points.get(attribute, 0),
                life_spent=seed.life_spent.get(attribute, 0),
                life_ordinal=seed.life_ordinal,
            )
        )
    await session.commit()


async def _audit_rows(
    session_maker: async_sessionmaker[AsyncSession], actor: str, resource_type: str
) -> list[ActivityLog]:
    async with session_maker() as observer:
        result = await observer.execute(
            select(ActivityLog)
            .where(col(ActivityLog.resource_type) == resource_type)
            .order_by(col(ActivityLog.created_at))
        )
        rows = list(result.scalars().all())
    return [row for row in rows if row.details.get("actor_ref") == body_service.actor_ref(actor)]


async def placement_audit_rows(session_maker: async_sessionmaker[AsyncSession], actor: str) -> list[ActivityLog]:
    """Every committed ``placement`` audit row of ``actor``, oldest first, matched on ``actor_ref``."""
    return await _audit_rows(session_maker, actor, placed_service.PLACEMENT_RESOURCE_TYPE)


async def decay_audit_rows(session_maker: async_sessionmaker[AsyncSession], actor: str) -> list[ActivityLog]:
    """Every committed ``placed_decay`` audit row of ``actor``, oldest first, matched on ``actor_ref``.

    The raw ``player:<peer_id>`` is never written to the audit, the rule
    ``support/bodies.py``'s ``slot_purchase_rows`` follows.
    """
    return await _audit_rows(session_maker, actor, placed_service.PLACED_DECAY_RESOURCE_TYPE)
