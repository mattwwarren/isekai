"""A world's place on the wheel (RFC 0010 D-WHEEL (proposed; ARCHITECTURE.md entry pending #538)).

One row per world, created lazily by the first turn or reset and never by a
read or a generation: a world with no row reads as rotation 0, which is every
world until its first wipe. ``world`` is the natural key, the way ``run_id`` is
``Run``'s, so no surrogate id and no timestamps (``TimestampedTable`` wants a
UUID key this row has no use for).

``rotation`` is the ordinal a ``death`` close raises by one
(``floors/turn.py``); ``floor_record`` is keyed on ``(world, rotation, floor)``
so a turn never edits a stored floor. ``turning`` is set and cleared inside the
turn's single transaction, so A1's own writers never expose it; A4 (#532) owns
how it ever becomes visible. ``account`` is the turn's account of the run that
ended it -- A4's to write; nothing in A1 does.

``world_record`` is rank 8 in ``db/LOCK_ORDER.md``, taken after ``run``.
"""

from __future__ import annotations

import sqlalchemy as sa
from sqlmodel import Field, SQLModel


class WorldRecord(SQLModel, table=True):
    __tablename__ = "world_record"

    world: str = Field(primary_key=True)
    rotation: int = Field(default=0, nullable=False, sa_column_kwargs={"server_default": "0"})
    turning: bool = Field(default=False, nullable=False, sa_column_kwargs={"server_default": sa.false()})
    account: str | None = Field(default=None, sa_type=sa.Text, nullable=True)
