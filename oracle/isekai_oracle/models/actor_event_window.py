"""One actor's recent events, so a restart does not drop a pattern mid-stride (issue #44).

``motif_tracker_state`` persists how close an actor is to a crossing; it says
nothing about the events still sitting in the engine's sliding window. A restart
between a dodge and its strike therefore lost the dodge for good, because a
sequence evaluator matches backwards through a window that came back empty.

One row per actor, not one per ``(actor, motif_id)``: the row holds the superset
window sized to the largest window, in each body's own turns, any loaded motif
derives (``motifs.window.window_turns``, #442), and the engine slices it per
motif on reload. Full event documents rather than ids --
``ingested_event`` stores only ``event_id``, and an evaluator needs the verb,
outcome, target and ctx to re-match a pattern.

Deliberately not a ``TimestampedTable``, for the same reason ``actor_progress``
is not: ``actor`` is the only identity this row has, and a UUID surrogate beside
it would let two windows exist for one actor.
"""

from __future__ import annotations

from datetime import datetime
from typing import Any

import sqlalchemy as sa
from sqlalchemy.dialects.postgresql import JSONB
from sqlmodel import Field, SQLModel


class ActorEventWindow(SQLModel, table=True):
    __tablename__ = "actor_event_window"

    actor: str = Field(primary_key=True)
    events: list[dict[str, Any]] = Field(
        default_factory=list,
        sa_column=sa.Column(JSONB, nullable=False, server_default="[]"),
    )
    updated_at: datetime = Field(
        sa_type=sa.DateTime(timezone=True),
        sa_column_kwargs={
            "server_default": sa.func.now(),
            "onupdate": sa.func.now(),
            "nullable": False,
        },
    )
