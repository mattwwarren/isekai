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

from datetime import datetime
from typing import Any
from uuid import UUID

import sqlalchemy as sa
from sqlalchemy.dialects.postgresql import JSONB
from sqlalchemy.dialects.postgresql import UUID as PGUUID
from sqlmodel import Field, SQLModel


class WorldRecord(SQLModel, table=True):
    __tablename__ = "world_record"

    world: str = Field(primary_key=True)
    rotation: int = Field(default=0, nullable=False, sa_column_kwargs={"server_default": "0"})
    turning: bool = Field(default=False, nullable=False, sa_column_kwargs={"server_default": sa.false()})
    account: str | None = Field(default=None, sa_type=sa.Text, nullable=True)


class WorldTransition(SQLModel, table=True):
    """Append-only audit evidence for wheel turns and resets."""

    __tablename__ = "world_transition"

    id: UUID = Field(  # type: ignore[call-overload]
        primary_key=True,
        sa_type=PGUUID(as_uuid=True),
        sa_column_kwargs={"server_default": sa.text("gen_random_uuid()"), "nullable": False},
    )
    world: str = Field(nullable=False)
    previous_rotation: int = Field(nullable=False)
    rotation: int = Field(nullable=False)
    source: str = Field(nullable=False)
    run_id: str | None = Field(default=None, nullable=True)
    operator: str | None = Field(default=None, nullable=True)
    reset_reason: str | None = Field(default=None, nullable=True)
    occurred_at: datetime = Field(
        sa_column=sa.Column(sa.DateTime(timezone=True), server_default=sa.func.now(), nullable=False),
    )


class FloorRecordRotationDowngradeArchive(SQLModel, table=True):
    """Durable before-images retained when the rotation schema is downgraded."""

    __tablename__ = "floor_record_rotation_downgrade_archive"

    id: UUID = Field(
        sa_column=sa.Column(PGUUID(as_uuid=True), primary_key=True, nullable=False),
    )
    world: str = Field(nullable=False)
    rotation: int = Field(nullable=False)
    floor: int = Field(nullable=False)
    seed: int = Field(nullable=False)
    document: dict[str, Any] = Field(
        default_factory=dict,
        sa_column=sa.Column(JSONB, nullable=False),
    )
    created_at: datetime = Field(sa_column=sa.Column(sa.DateTime(timezone=True), nullable=False))
    updated_at: datetime = Field(sa_column=sa.Column(sa.DateTime(timezone=True), nullable=False))
    archived_at: datetime = Field(
        sa_column=sa.Column(sa.DateTime(timezone=True), server_default=sa.func.now(), nullable=False),
    )
    affected_count: int = Field(nullable=False)
