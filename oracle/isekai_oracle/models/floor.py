"""The generated floor document, persisted so generation happens once (D-FLOOR).

One row per ``(world, floor)``. The unique constraint is the idempotency
guarantee itself, not a hint: two concurrent triggers for the same floor race
to insert, one loses, and the loser reads the winner's document rather than
generating a second, different floor under the same id.
"""

from __future__ import annotations

from typing import Any

import sqlalchemy as sa
from sqlalchemy.dialects.postgresql import JSONB
from sqlmodel import Field, SQLModel

from isekai_oracle.models.base import TimestampedTable


class FloorRecordBase(SQLModel):
    world: str = Field(nullable=False)
    floor: int = Field(nullable=False)
    seed: int = Field(nullable=False)
    document: dict[str, Any] = Field(
        default_factory=dict,
        sa_column=sa.Column(JSONB, nullable=False, server_default="{}"),
    )


class FloorRecord(TimestampedTable, FloorRecordBase, table=True):
    __tablename__ = "floor_record"

    __table_args__ = (
        sa.UniqueConstraint("world", "floor", name="uq_floor_record_world_floor"),
        sa.Index("ix_floor_record_world", "world"),
    )
