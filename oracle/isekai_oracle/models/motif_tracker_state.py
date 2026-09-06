"""Per-actor, per-motif tracker state: the persisted side of the motif engine (issue #33).

One row per ``(actor, motif_id)``, mirroring ``verb_proficiency``'s shape.
``actor`` is the opaque contract-side id, not an ``app_user`` foreign key.
``motif_id`` is the motif document's own id (``_MotifBase.id``), a plain string
rather than an enum -- motifs are data, and model-mined ones are not known at
schema time.
"""

from __future__ import annotations

import sqlalchemy as sa
from sqlmodel import Field, SQLModel

from isekai_oracle.models.base import TimestampedTable


class MotifTrackerStateBase(SQLModel):
    """One pair's decayed score, the time it last scored, and its latch."""

    actor: str = Field(nullable=False)
    motif_id: str = Field(nullable=False)
    score: float = Field(default=0.0, nullable=False)
    # BigInteger, not the Integer SQLModel infers for `int`: the contract's
    # Milliseconds is unbounded, and a 32-bit column silently caps t_ms at
    # ~24.8 days of stream time.
    last_hit_t: int | None = Field(default=None, sa_type=sa.BigInteger, nullable=True)
    crossed: bool = Field(default=False, nullable=False)


class MotifTrackerState(TimestampedTable, MotifTrackerStateBase, table=True):
    __tablename__ = "motif_tracker_state"

    __table_args__ = (
        sa.UniqueConstraint("actor", "motif_id", name="uq_motif_tracker_state_actor_motif"),
        sa.Index("ix_motif_tracker_state_actor", "actor"),
    )
