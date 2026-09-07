"""One dead persona's trip through the replacement pipeline, persisted so a restart can finish it.

Shaped like ``invention_job`` and driven the same way (C4, R3), but a separate
table rather than a discriminator column on that one: the two rows carry
different facts entirely -- a world, a floor and who died, against a motif, a
crossing and a parent skill. A shared table would be half-null in both
directions with no column able to say which half was meaningful.

Reuses ``JobStatus`` from ``models.invention_job``, because the state machine
*is* the same one: queued, claimed into running, then exactly one terminal
compare-and-swap. ``granted`` names a written replacement here rather than a
granted skill, which is the one place the shared vocabulary reads oddly and is
still cheaper than a second five-value enum meaning the same five things.

Not in ``db/LOCK_ORDER.md``, for the same reason ``invention_job`` is not:
every touch is a single ``SELECT ... FOR UPDATE`` by primary key, never part of
a sorted multi-key batch, so a job row cannot be half of a circular wait.
"""

from __future__ import annotations

from typing import Any

import sqlalchemy as sa
from sqlalchemy.dialects.postgresql import JSONB
from sqlmodel import Field, SQLModel

from isekai_oracle.models.base import TimestampedTable
from isekai_oracle.models.invention_job import JobStatus


class BackfillJobBase(SQLModel):
    world: str = Field(nullable=False)
    floor: int = Field(nullable=False)
    dead_persona_id: str = Field(nullable=False)
    dead_actor: str = Field(nullable=False)
    """The raw actor id the death frame carried, kept alongside the persona id it
    resolved to: the two are derivable from each other today, and a stored row
    that recorded only the derived half could not be audited against the frame."""
    killer: str = Field(nullable=False)
    t_ms: int = Field(default=0, sa_type=sa.BigInteger, nullable=False)
    status: JobStatus = Field(
        sa_column=sa.Column(
            # values_callable, as in InventionJobBase.status: a row read raw out
            # of Postgres should say "queued", not "QUEUED".
            sa.Enum(
                JobStatus,
                name="backfill_job_status",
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
    new_persona_id: str | None = Field(default=None, nullable=True)


class BackfillJob(TimestampedTable, BackfillJobBase, table=True):
    __tablename__ = "backfill_job"

    __table_args__ = (
        sa.Index("ix_backfill_job_status", "status"),
        sa.Index("ix_backfill_job_world", "world"),
    )
