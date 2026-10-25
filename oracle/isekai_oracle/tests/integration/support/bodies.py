"""Player bodies: seeded rows, committed readers and the row-lock probe."""

from dataclasses import dataclass
from datetime import UTC, datetime

from sqlalchemy import select
from sqlalchemy.exc import DBAPIError
from sqlalchemy.ext.asyncio import AsyncSession, async_sessionmaker
from sqlmodel import col

from isekai_oracle.models.activity_log import ActivityLog
from isekai_oracle.models.body import Body
from isekai_oracle.services import body_service

LOCK_NOT_AVAILABLE = "55P03"
"""The SQLSTATE a ``FOR UPDATE NOWAIT`` raises when another transaction holds the row."""


async def body_rows(session_maker: async_sessionmaker[AsyncSession], actor: str) -> list[Body]:
    """Every ``body`` row of ``actor`` as committed, in ordinal order, read through a session of its own.

    Not the test's own ``session``, for ``run_row``'s reason: the body is ended
    and marked by Core statements and committed by the death path, so the test's
    identity map would hand back whatever it last loaded.
    """
    async with session_maker() as fresh:
        result = await fresh.execute(select(Body).where(col(Body.actor) == actor).order_by(col(Body.ordinal)))
        return list(result.scalars().all())


async def slot_purchase_rows(session_maker: async_sessionmaker[AsyncSession], actor: str) -> list[ActivityLog]:
    """Every committed slot-purchase audit row of ``actor``, oldest first, read through a session of its own.

    Matched on the row's ``actor_ref``, the only actor the audit carries: the
    raw ``player:<peer_id>`` is never written to it.
    """
    async with session_maker() as observer:
        result = await observer.execute(
            select(ActivityLog)
            .where(col(ActivityLog.resource_type) == body_service.BODY_SLOT_PURCHASE_RESOURCE_TYPE)
            .order_by(col(ActivityLog.created_at))
        )
        rows = list(result.scalars().all())
    return [row for row in rows if row.details.get("actor_ref") == body_service.actor_ref(actor)]


@dataclass(frozen=True, slots=True)
class BodyStamps:
    """Which of a seeded body's moments are set, one argument so ``seed_body`` stays at five parameters.

    ``ended`` stamps ``ended_at`` and ``bested`` stamps ``bested_bravest_at``.
    """

    ended: bool = False
    bested: bool = False


OPEN = BodyStamps()
ENDED = BodyStamps(ended=True)
BESTED = BodyStamps(bested=True)
ENDED_AND_BESTED = BodyStamps(ended=True, bested=True)


async def seed_body(
    session: AsyncSession, actor: str, *, ordinal: int = 0, slots: int = 1, stamps: BodyStamps = OPEN
) -> Body:
    """One committed ``body`` row, columns set directly, the way ``seed_run`` seeds a run.

    ``started_at`` takes the server default, the one a lazy insert gets.
    """
    now = datetime.now(UTC)
    row = Body(
        actor=actor,
        ordinal=ordinal,
        slots=slots,
        ended_at=now if stamps.ended else None,
        bested_bravest_at=now if stamps.bested else None,
    )
    session.add(row)
    await session.commit()
    await session.refresh(row)
    return row


async def body_row_is_locked(session_maker: async_sessionmaker[AsyncSession], actor: str) -> bool:
    """Whether another transaction holds ``actor``'s open ``body`` row, asked with ``FOR UPDATE NOWAIT``.

    ``True`` only for SQLSTATE 55P03 (lock not available), which SQLAlchemy's
    asyncpg dialect carries on the translated error's ``orig``; any other
    error is re-raised. ``False`` when the lock was granted, and also when the
    actor has no open row at all (no row, no lock), so a caller seeds or lazily
    creates the row first. The probe's session is closed on the way out, so it
    holds nothing afterwards.
    """
    async with session_maker() as probe:
        try:
            await probe.execute(
                select(col(Body.actor))
                .where(col(Body.actor) == actor, col(Body.ended_at).is_(None))
                .with_for_update(nowait=True)
            )
        except DBAPIError as error:
            if getattr(error.orig, "sqlstate", None) == LOCK_NOT_AVAILABLE:
                return True
            raise
        return False
