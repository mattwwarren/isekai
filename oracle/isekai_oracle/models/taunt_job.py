"""One taunt's trip through the model, and the fired flag the oracle keeps in place of a run (D-TAUNT).

Shaped like ``backfill_job`` and driven the same way -- queued, claimed into
running, then exactly one terminal compare-and-swap -- but a table of its own:
a taunt names an owner, the bravest it names as fallen, and the boss who speaks
it, none of which a backfill row carries.

The row is also the "already fired this run" fact. The oracle has no run, so
D-TAUNT's "once per body per run" is held against the owning actor instead:
the partial unique index on ``actor WHERE rearmed_at IS NULL`` lets exactly one
unarmed row exist per body, and a ``death`` or ``returned`` for that body stamps
``rearmed_at``, which is what lets the next run's taunt insert at all. A job
that was rejected or failed still holds its body's slot until then: the taunt
fired and said nothing, which is not a reason to fire it twice.

Not in ``db/LOCK_ORDER.md``, for ``backfill_job``'s reason: every touch is a
single-row write by primary key or by one actor, never part of a sorted
multi-key batch.
"""

from __future__ import annotations

from datetime import datetime
from typing import Any

import sqlalchemy as sa
from sqlalchemy.dialects.postgresql import JSONB
from sqlmodel import Field, SQLModel

from isekai_oracle.models.base import TimestampedTable
from isekai_oracle.models.invention_job import JobStatus


class TauntJobBase(SQLModel):
    world: str = Field(nullable=False)
    floor: int = Field(nullable=False)
    actor: str = Field(nullable=False)
    """The body the taunt belongs to: whoever bested the bravest, by a strike or a verb."""
    bravest_actor: str = Field(nullable=False)
    """The raw ``enemy:miniboss:<event_id>`` id the frame carried, kept for ``BackfillJob.dead_actor``'s reason."""
    bravest_event_id: str = Field(nullable=False)
    status: JobStatus = Field(
        sa_column=sa.Column(
            sa.Enum(
                JobStatus,
                name="taunt_job_status",
                native_enum=False,
                values_callable=lambda enum_cls: [member.value for member in enum_cls],
            ),
            nullable=False,
        )
    )
    attempts: int = Field(default=0, nullable=False)
    prompt_hash: str | None = Field(default=None, nullable=True)
    response_json: dict[str, Any] | None = Field(default=None, sa_column=sa.Column(JSONB, nullable=True))
    error: str | None = Field(default=None, nullable=True)
    boss_name: str | None = Field(default=None, nullable=True)
    boss_archetype: str | None = Field(default=None, nullable=True)
    text: str | None = Field(default=None, sa_column=sa.Column(sa.Text, nullable=True))
    """The line itself, set exactly when ``status`` is ``granted``."""
    rearmed_at: datetime | None = Field(default=None, sa_type=sa.DateTime(timezone=True), nullable=True)
    """When a ``death`` or ``returned`` for ``actor`` ended the run this taunt fired in."""


class TauntJob(TimestampedTable, TauntJobBase, table=True):
    __tablename__ = "taunt_job"

    __table_args__ = (
        sa.Index("ix_taunt_job_status", "status"),
        sa.Index("ix_taunt_job_world", "world"),
        sa.Index(
            "uq_taunt_job_actor_unarmed",
            "actor",
            unique=True,
            postgresql_where=sa.text("rearmed_at IS NULL"),
        ),
    )
