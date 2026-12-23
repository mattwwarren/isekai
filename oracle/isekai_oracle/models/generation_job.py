"""One generated piece of a floor's text, persisted so a restart can finish it (RFC 0010 S3, #528).

Shaped like ``backfill_job`` and ``taunt_job`` and driven the same way --
queued, claimed into running, then exactly one terminal compare-and-swap -- but
one table *shared* by every kind of post-generation text rather than a table
per kind. A persona's line is the first kind; a floor's name, a rotation's
account and the record's other prose (RFC 0010 A3, A4, A5) follow it, and each
adds a ``GenerationJobKind`` member and a handler, not a table. That is why
``kind`` is a non-native enum with an explicit ``length=32``: a non-native enum
sizes its ``VARCHAR`` to its longest member when the column is created, so
declaring only ``persona`` would give ``VARCHAR(7)`` and the next kind a
widening migration (``c2d7f6a1e904`` is that migration for ``model_call.kind``).

``subject`` is what one job writes: the persona id for a persona job, the
floor document's id for a floor-name or a taunt-line job, and for an account job (RFC 0010
A4) ``account:<world>:r<rotation>:<run or "command">``, the turn that asked for
it, as a rotation job (A5) is ``rotation:<world>:r<rotation>:<run or
"command">``; an account or rotation job's ``floor`` is ``None``, since it
belongs to a rotation, not a floor. The unique key ``(world, rotation,
kind, subject)`` is the ``ON CONFLICT DO NOTHING`` target, so one subject of
one rotation is asked for at most once.

Adding a kind is a rolling-deployment boundary. Workers that predate the kind
must be drained before the producer gate is enabled, and a rollback to such a
worker is forbidden once a row of the new kind exists: its enum reader cannot
decode that value. A worker that boots beside such a row leaves it alone
(``generation_job_service.redrive_unfinished`` restarts only the kinds it
decodes), and the check before a rollback is a command, not a list written
here: ``uv run python -m isekai_oracle.services.kind_boundary_cli`` prints the
stored rows per kind and exits 1 when this build cannot decode one (see
``oracle/CLAUDE.md``, "Management commands").

Reuses ``JobStatus`` from ``models.invention_job``, because the state machine
is the same one; ``granted`` names text this job wrote, or text it found
already written.

Not in ``db/LOCK_ORDER.md``, for ``backfill_job``'s reason: every touch is a
single-row lock or write by primary key, never part of a sorted multi-key
batch. ``claim_job`` commits before the floor row is locked, and the terminal
write runs after the floor write has committed, so a job row and a floor row
are never held together.
"""

from __future__ import annotations

import enum
from typing import Any

import sqlalchemy as sa
from sqlalchemy.dialects.postgresql import JSONB
from sqlmodel import Field, SQLModel

from isekai_oracle.models.base import TimestampedTable
from isekai_oracle.models.invention_job import JobStatus

GENERATION_JOB_KIND_LENGTH = 32
"""The ``kind`` column's width, fixed up front so a later kind never needs a widening migration."""


class GenerationJobKind(enum.StrEnum):
    """Which text a generation job writes. One member per kind; each kind has one handler."""

    PERSONA = "persona"
    FLOOR_NAME = "floor_name"
    ACCOUNT = "account"
    """The account from above (RFC 0010 A4): one per turn, enqueued by the turn's own hook."""
    ROTATION = "rotation"
    """The rotation grammar's moves (RFC 0010 A5): one per turn, enqueued beside the account by the same hook."""
    TAUNT_LINE = "taunt_line"
    """The boss below's taunt (D-TAUNT), written before the bravest is bested: one per floor-five document (#1256)."""


def lowercase_enum_values(enum_cls: type[enum.Enum]) -> list[str]:
    """Return enum values in their lowercase contract form for SQLAlchemy."""
    return [str(member.value) for member in enum_cls]


class GenerationJobBase(SQLModel):
    kind: GenerationJobKind = Field(
        sa_column=sa.Column(
            sa.Enum(
                GenerationJobKind,
                name="generation_job_kind",
                native_enum=False,
                length=GENERATION_JOB_KIND_LENGTH,
                values_callable=lowercase_enum_values,
            ),
            nullable=False,
        )
    )
    world: str = Field(nullable=False)
    rotation: int = Field(default=0, nullable=False, sa_column_kwargs={"server_default": "0"})
    floor: int | None = Field(default=None, nullable=True)
    """The floor the text is for; ``None`` for a kind that belongs to a rotation, not a floor."""
    subject: str = Field(nullable=False)
    """What this job writes for: the persona id, the floor document's id, or for an account job the turn that asked."""
    status: JobStatus = Field(
        sa_column=sa.Column(
            sa.Enum(
                JobStatus,
                name="generation_job_status",
                native_enum=False,
                values_callable=lowercase_enum_values,
            ),
            nullable=False,
        )
    )
    attempts: int = Field(default=0, nullable=False)
    prompt_hash: str | None = Field(default=None, nullable=True)
    response_json: dict[str, Any] | None = Field(default=None, sa_column=sa.Column(JSONB, nullable=True))
    error: str | None = Field(default=None, nullable=True)
    text: str | None = Field(default=None, sa_column=sa.Column(sa.Text, nullable=True))
    """The text this job wrote, set when it ended ``granted`` by writing it."""


class GenerationJob(TimestampedTable, GenerationJobBase, table=True):
    __tablename__ = "generation_job"

    __table_args__ = (
        sa.UniqueConstraint(
            "world", "rotation", "kind", "subject", name="uq_generation_job_world_rotation_kind_subject"
        ),
        sa.Index("ix_generation_job_status", "status"),
        sa.Index("ix_generation_job_world", "world"),
    )
