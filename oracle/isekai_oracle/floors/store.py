"""Read one stored floor row, with or without the row lock a writer needs.

The shared reader of ``floor_record`` for every module in ``floors/`` that
touches a stored document -- generation, fill-on-read, the operator migration
and the post-serve writers -- so none of them has to import another to reach
the row. It imports nothing from ``floors``.
"""

from __future__ import annotations

from sqlalchemy import select
from sqlalchemy.ext.asyncio import AsyncSession
from sqlmodel import col

from isekai_oracle.models.floor import FloorRecord


async def read_record(session: AsyncSession, world: str, floor: int, rotation: int) -> FloorRecord | None:
    result = await session.execute(
        select(FloorRecord).where(
            col(FloorRecord.world) == world, col(FloorRecord.rotation) == rotation, col(FloorRecord.floor) == floor
        )
    )
    record: FloorRecord | None = result.scalar_one_or_none()
    return record


async def read_record_for_update(session: AsyncSession, world: str, floor: int, rotation: int) -> FloorRecord | None:
    """``_read_record`` with the row lock a read-modify-write of the document needs.

    ``populate_existing`` refreshes a row already in the session's identity
    map. Sessions use ``expire_on_commit=False`` (``db/session.py``), so
    ``FOR UPDATE`` alone returns the locked row's *stale* ``record.document``
    to a session that loaded it earlier and still holds it, and that writer
    would put its change on top of the old document, wiping whatever landed in
    between -- a sibling persona's line, or a backfill. The identity map holds
    a row weakly, so whether a session still has it depends on who kept a
    reference; a lock that is only correct when nobody did is not one.
    """
    result = await session.execute(
        select(FloorRecord)
        .where(col(FloorRecord.world) == world, col(FloorRecord.rotation) == rotation, col(FloorRecord.floor) == floor)
        .with_for_update()
        .execution_options(populate_existing=True)
    )
    record: FloorRecord | None = result.scalar_one_or_none()
    return record
