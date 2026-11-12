"""How deep each actor has been, so entering a floor can trigger the next one.

Deliberately not a ``TimestampedTable``: the natural key ``actor`` is the only
identity this row has, and a UUID surrogate beside it would let two rows exist
for one actor -- exactly the state the "generate floor N+1 once" guarantee
cannot survive. There is no ``created_at`` for the same reason: nothing reads
when an actor first appeared, and an unread column still has to be maintained.
"""

from __future__ import annotations

from datetime import datetime

import sqlalchemy as sa
from sqlmodel import Field, SQLModel


class ActorProgress(SQLModel, table=True):
    __tablename__ = "actor_progress"

    actor: str = Field(primary_key=True)
    last_seen_floor: int = Field(default=0, nullable=False)
    last_hp_pct: float | None = Field(default=None, nullable=True)
    """The actor's HP at its most recently credited event (A2). Vitality is the
    *drop* between two readings, so the first event for an actor has nothing to
    measure against and only records this. ``None`` means exactly that."""
    last_target_will_pct: float | None = Field(default=None, nullable=True)
    """The will reading this actor's most recently credited event reported for
    its target (A2). Resolve is read off the same successive-snapshot shape
    ``last_hp_pct`` is, and ``None`` means no reading has landed yet."""
    last_mana_pct: float | None = Field(default=None, nullable=True)
    """The mana reading this actor's most recently credited event reported (RFC 0015 A2).

    Spending is the drop between two readings, as vitality's is for HP, so the
    first event for an actor only records this. ``None`` means no reading yet."""
    updated_at: datetime = Field(
        sa_type=sa.DateTime(timezone=True),
        sa_column_kwargs={
            "server_default": sa.func.now(),
            "onupdate": sa.func.now(),
            "nullable": False,
        },
    )
