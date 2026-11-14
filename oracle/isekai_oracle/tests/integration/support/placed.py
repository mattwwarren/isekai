"""Readers and a seeder for the placed attribute layer and its decay audit (RFC 0017 A3).

Three suites read or seed these rows -- the placement service suite, the link
suite and the death suite -- so they live here rather than as a private copy
in each, after ``support/crossing_bank.py``. The readers use a session of their
own, as ``support/bodies.py``'s ``body_rows`` does, so what they see is what
committed.
"""

from collections.abc import Mapping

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


async def seed_layer(
    session: AsyncSession,
    actor: str,
    layer: Mapping[str, int] | None = None,
    *,
    life_spent: Mapping[str, int] | None = None,
    life_ordinal: int = 0,
    **points: int,
) -> None:
    """All six committed rows of body 0's layer, at ``points`` (0 for any attribute not named).

    ``layer`` is the same points as a mapping, for a caller whose attribute is
    a variable; both may be given and ``points`` wins. ``life_spent`` sets
    that counter per attribute (0 when not named) and ``life_ordinal`` sets the
    high-water on every row. The body row ``(actor, 0)`` is inserted open when
    no row conflicts with it, so the layer has a body to be joined on. Every
    suite seeds the first body; a later body's layer is written by a placement.
    """
    spent = life_spent or {}
    points = {**(layer or {}), **points}
    await session.execute(
        pg_insert(Body).values(actor=actor, ordinal=body_service.FIRST_ORDINAL).on_conflict_do_nothing()
    )
    for attribute in ATTRIBUTES:
        session.add(
            PlacedAttribute(
                actor=actor,
                body_ordinal=body_service.FIRST_ORDINAL,
                attribute=attribute,
                points=points.get(attribute, 0),
                life_spent=spent.get(attribute, 0),
                life_ordinal=life_ordinal,
            )
        )
    await session.commit()


async def decay_audit_rows(session_maker: async_sessionmaker[AsyncSession], actor: str) -> list[ActivityLog]:
    """Every committed ``placed_decay`` audit row of ``actor``, oldest first, matched on ``actor_ref``.

    The raw ``player:<peer_id>`` is never written to the audit, the rule
    ``support/bodies.py``'s ``slot_purchase_rows`` follows.
    """
    async with session_maker() as observer:
        result = await observer.execute(
            select(ActivityLog)
            .where(col(ActivityLog.resource_type) == placed_service.PLACED_DECAY_RESOURCE_TYPE)
            .order_by(col(ActivityLog.created_at))
        )
        rows = list(result.scalars().all())
    return [row for row in rows if row.details.get("actor_ref") == body_service.actor_ref(actor)]
