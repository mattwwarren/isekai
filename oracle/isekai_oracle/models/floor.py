"""The generated floor document, persisted so generation happens once (D-FLOOR).

One row per ``(world, rotation, floor)``. The unique constraint is the
idempotency guarantee itself, not a hint: two concurrent triggers for the same
floor race to insert, one loses, and the loser reads the winner's document
rather than generating a second, different floor under the same id.

``rotation`` is the world's place on the wheel when the floor was generated
(RFC 0010 D-WHEEL (proposed; ARCHITECTURE.md entry pending #538)). A turn
writes the next rotation's floors beside the old ones and never edits a stored
row; every row that predates the wheel is rotation 0 through the default.
"""

from __future__ import annotations

from typing import Any

import sqlalchemy as sa
from sqlalchemy.dialects.postgresql import JSONB
from sqlmodel import Field, SQLModel

from isekai_oracle.models.base import TimestampedTable


class FloorRecordBase(SQLModel):
    world: str = Field(nullable=False)
    rotation: int = Field(default=0, nullable=False, sa_column_kwargs={"server_default": "0"})
    floor: int = Field(nullable=False)
    seed: int = Field(nullable=False)
    document: dict[str, Any] = Field(
        default_factory=dict,
        sa_column=sa.Column(JSONB, nullable=False, server_default="{}"),
    )


class FloorRecord(TimestampedTable, FloorRecordBase, table=True):
    __tablename__ = "floor_record"

    __table_args__ = (
        sa.UniqueConstraint("world", "rotation", "floor", name="uq_floor_record_world_rotation_floor"),
        sa.Index("ix_floor_record_world", "world"),
    )
