"""One mining call's trip through the pipeline, persisted so a restart can finish it (C3).

The same durable-job shape ``invention_job`` and ``backfill_job`` keep, against
its own table for the same reason C4 gave: the three rows carry different
facts, and a shared table would be two-thirds null in every direction with
nothing able to say which third was meaningful.

Its terminal statuses are its own. A mining job does not grant or reject a
skill -- it accepts a motif, drops a candidate (unparseable, ungrammatical, or
a duplicate), or fails without the model ever answering. ``dropped`` and
``failed`` are deliberately distinct: one means the model said something
unusable, the other that it said nothing at all, and only the second is
evidence about the transport.

``window_json`` carries the whole event window rather than a list of ids
because a redrive after a restart has only this row to rebuild the prompt
from, and a prompt that rebuilt differently would not find its own capture.

Not in ``db/LOCK_ORDER.md``: every touch is a single ``SELECT ... FOR UPDATE``
by primary key, never part of a sorted multi-key batch.
"""

from __future__ import annotations

import enum
from typing import Any

import sqlalchemy as sa
from sqlalchemy.dialects.postgresql import JSONB
from sqlmodel import Field, SQLModel

from isekai_oracle.models.base import TimestampedTable


class MiningJobStatus(enum.StrEnum):
    QUEUED = "queued"
    RUNNING = "running"
    ACCEPTED = "accepted"
    DROPPED = "dropped"
    FAILED = "failed"


TERMINAL_STATUSES = frozenset({MiningJobStatus.ACCEPTED, MiningJobStatus.DROPPED, MiningJobStatus.FAILED})
UNFINISHED_STATUSES = frozenset({MiningJobStatus.QUEUED, MiningJobStatus.RUNNING})


class MiningJobBase(SQLModel):
    actor: str = Field(nullable=False)
    world: str = Field(nullable=False)
    window_json: list[dict[str, Any]] = Field(
        default_factory=list,
        sa_column=sa.Column(JSONB, nullable=False, server_default="[]"),
    )
    """The whole event window, as contract documents -- see the module docstring."""
    status: MiningJobStatus = Field(
        sa_column=sa.Column(
            sa.Enum(
                MiningJobStatus,
                name="mining_job_status",
                native_enum=False,
                values_callable=lambda enum_cls: [member.value for member in enum_cls],
            ),
            nullable=False,
        )
    )
    attempts: int = Field(default=0, nullable=False)
    prompt_hash: str | None = Field(default=None, nullable=True)
    response_json: dict[str, Any] | None = Field(default=None, sa_column=sa.Column(JSONB, nullable=True))
    motif_id: str | None = Field(default=None, nullable=True)
    """The id the model answered with, set on every terminal status that had a
    reply to read -- including a drop, where it is what names the duplicate."""
    error: str | None = Field(default=None, nullable=True)


class MiningJob(TimestampedTable, MiningJobBase, table=True):
    __tablename__ = "mining_job"

    __table_args__ = (
        sa.Index("ix_mining_job_status", "status"),
        sa.Index("ix_mining_job_actor", "actor"),
    )
