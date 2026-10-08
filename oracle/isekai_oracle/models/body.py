"""A player's body: one run of lives between two keep-nothing deaths (RFC 0011 (proposed) A1, #545).

A body is what a death that keeps nothing ends. The actor's first body is
ordinal 0, created lazily by the first read (``body_service.current_body``),
never by a migration's data pass; a keep-nothing death closes the open row
(``ended_at``) and opens ordinal + 1 in the death's own transaction. ``actor``
and ``ordinal`` are the natural key, the way ``run_id`` is ``Run``'s: a
surrogate beside them would let two rows claim one body. At most one row per
actor is open, which the partial unique index ``uq_body_actor_open`` enforces,
so ordinals run contiguously from 0.

``slots`` is how many skills the body may carry through a death; every body
starts with one (``body_service.DEFAULT_SLOTS``), and ``body_service.buy_slot``
(A2, #546) raises it by one per purchase, at most to ``SLOT_MAX``.
``bested_bravest_at`` is set once the body bests floor five's bravest and is
the unlock ``buy_slot`` pins on. It lives on the row, not on a floor document, so it
survives a wheel turn; a new body starts with it null, and the closed row
keeps its own timestamp as history that nothing reads again.

Only ``player:`` actors have a body, and a body is keyed on
``player:<peer_id>``. A2's (#546) slot purchase belongs to that key (#499,
#503): a reconnect may not preserve the peer id, so until identity survives a
reconnect a bought slot is only as durable as the peer id.

No ``TimestampedTable`` and no ``updated_at``, after ``Run``: the row's moments
are ``started_at``, ``ended_at`` and ``bested_bravest_at``. Never pruned -- see
the retention clause in ``oracle/CLAUDE.md``.

``body`` is rank 9 in ``db/LOCK_ORDER.md``, locked last; no transaction holds
it together with ``run`` or ``world_record``.
"""

from __future__ import annotations

from datetime import datetime

import sqlalchemy as sa
from sqlmodel import Field, SQLModel


class Body(SQLModel, table=True):
    __tablename__ = "body"

    actor: str = Field(primary_key=True)
    ordinal: int = Field(primary_key=True)
    slots: int = Field(default=1, nullable=False, sa_column_kwargs={"server_default": "1"})
    started_at: datetime = Field(
        sa_type=sa.DateTime(timezone=True),
        sa_column_kwargs={
            "server_default": sa.func.now(),
            "nullable": False,
        },
    )
    ended_at: datetime | None = Field(default=None, sa_type=sa.DateTime(timezone=True), nullable=True)
    bested_bravest_at: datetime | None = Field(default=None, sa_type=sa.DateTime(timezone=True), nullable=True)

    __table_args__ = (
        sa.CheckConstraint("ordinal >= 0", name="ck_body_ordinal_non_negative"),
        sa.CheckConstraint("slots >= 1", name="ck_body_slots_at_least_one"),
        sa.Index(
            "uq_body_actor_open",
            "actor",
            unique=True,
            postgresql_where=sa.text("ended_at IS NULL"),
        ),
    )
