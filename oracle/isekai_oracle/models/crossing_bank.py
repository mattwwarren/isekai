"""One motif crossing banked as a candidate, never granted (RFC 0017 A1).

The durable half of D-ONEDOOR (RFC 0017, proposal, not yet in ARCHITECTURE.md):
a crossing no longer enqueues an ``invention_job``. A player's or the boss's
crossing on an ordinary floor writes one row here, and the offer (RFC 0017 A4)
is what will one day turn a banked row into a skill. A crossing on a boss or
miniboss floor writes none (D-TESTFLOOR, the same proposal).

Append-only, with no unique key: a repeat crossing of one ``(actor, motif)``
is a second row, because skill XP (A2) compares their scores. ``rotation`` is
the world's rotation at bank time (``turn.current_rotation``), not the run's.
``difficulty_tier`` and ``event_ids`` are kept for A2 and A4, which key on the
tier and cite the events.

Four things the row deliberately does not have:

- No consumed marker and no run or body scope. A4 adds the marker as a
  nullable column by its own migration; skill XP (A2) is run-owned in
  ``run.skill_xp`` and adds nothing here.
- No row lock. It is insert-only, like ``invention_job``'s producer side, so
  it is not in ``db/LOCK_ORDER.md``.
- No pruning. ``retention_cli`` never deletes these rows; only ``player:`` and
  ``enemy:boss`` actors write them.
- No foreign key to anything: the actor and motif ids are the game's.
"""

from __future__ import annotations

import sqlalchemy as sa
from sqlalchemy.dialects.postgresql import JSONB
from sqlmodel import Field, SQLModel

from isekai_oracle.models.base import TimestampedTable


class CrossingBankBase(SQLModel):
    actor: str = Field(nullable=False)
    motif_id: str = Field(nullable=False)
    score: float = Field(nullable=False)
    difficulty_tier: int = Field(nullable=False)
    floor: int = Field(nullable=False)
    """The floor of the event that completed the crossing (``Event.ctx.floor``)."""
    rotation: int = Field(default=0, nullable=False, sa_column_kwargs={"server_default": "0"})
    event_ids: list[str] = Field(
        default_factory=list,
        sa_column=sa.Column(JSONB, nullable=False, server_default="[]"),
    )


class CrossingBank(TimestampedTable, CrossingBankBase, table=True):
    __tablename__ = "crossing_bank"

    __table_args__ = (sa.Index("ix_crossing_bank_actor_motif", "actor", "motif_id"),)
