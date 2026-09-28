"""How far into an actor's play the miner has already looked (C3).

Deliberately not a ``TimestampedTable``, for the reason ``actor_progress``
gives: the natural key ``actor`` is the only identity this row has, and a UUID
surrogate beside it would let two rows exist for one actor -- which is exactly
the state the "mine each window once" guarantee cannot survive.

``last_mined_t_ms`` is a watermark, not a count. An actor's window slides
forward continuously, so "have I mined this yet" cannot be answered by how many
events there are; it is answered by whether anything newer than the last mined
event has happened since.
"""

from __future__ import annotations

from datetime import datetime

import sqlalchemy as sa
from sqlmodel import Field, SQLModel


class ActorMiningState(SQLModel, table=True):
    __tablename__ = "actor_mining_state"

    actor: str = Field(primary_key=True)
    last_mined_t_ms: int | None = Field(default=None, sa_column=sa.Column(sa.BigInteger, nullable=True))
    """The ``t_ticks`` of the newest event in the last window mined for this actor.
    ``None`` means never mined, which is not the same as mined at zero."""
    updated_at: datetime = Field(
        sa_type=sa.DateTime(timezone=True),
        sa_column_kwargs={
            "server_default": sa.func.now(),
            "onupdate": sa.func.now(),
            "nullable": False,
        },
    )
