"""One row per model round-trip, so a call and the events that caused it stay together.

D-LLM requires every live call to be logged with the event window behind it, as
provenance. A log line is not that: it rotates, it is not queryable, and it
cannot be replayed into a fixture. The row is, which is what
``invention.record`` reads to build one.

Rows are written in every mode, not only ``live``. A recorded or stubbed call
is not provenance for anything -- but writing it anyway is what keeps the
persistence path exercised by a suite that is forbidden from reaching a model,
and ``client_kind`` is what stops the two being confused afterwards.
``model``/``base_url`` are therefore nullable and populated only when
``client_kind`` is ``live``: a stub has no endpoint, and naming one would make
the row claim a call that never left the process.

Not in ``db/LOCK_ORDER.md``: rows are only ever inserted, never updated, and
each insert is a single-row write in a session of its own.
"""

from __future__ import annotations

import enum
from uuid import UUID

import sqlalchemy as sa
from sqlalchemy.dialects.postgresql import JSONB
from sqlmodel import Field, SQLModel

from isekai_oracle.models.base import TimestampedTable


def _lowercase_values(enum_cls: type[enum.Enum]) -> list[str]:
    """``values_callable``, as in ``InventionJobBase.status``: a row read raw out of
    Postgres should say ``timeout``, not ``TIMEOUT``."""
    return [str(member.value) for member in enum_cls]


class ModelCallOutcome(enum.StrEnum):
    """How one attempt ended.

    ``MALFORMED`` is not a transport failure and is deliberately not one of the
    retryable errors: the model answered, it simply did not answer in the shape
    that was asked for. It earns its own single retry round in
    ``invention.service``, not a place in the transport backoff.
    """

    OK = "ok"
    TIMEOUT = "timeout"
    HTTP_ERROR = "http_error"
    MALFORMED = "malformed"


class ModelCallClientKind(enum.StrEnum):
    """Which concrete client answered, which is the only thing that makes a row a capture."""

    LIVE = "live"
    RECORDED = "recorded"
    STUB = "stub"


class ModelCallBase(SQLModel):
    job_id: UUID | None = Field(
        default=None,
        sa_column=sa.Column(
            sa.UUID(as_uuid=True),
            sa.ForeignKey("invention_job.id", ondelete="CASCADE"),
            nullable=True,
        ),
    )
    """The invention job this call belongs to, or ``None`` for a mining call."""
    mining_job_id: UUID | None = Field(
        default=None,
        sa_column=sa.Column(
            sa.UUID(as_uuid=True),
            sa.ForeignKey("mining_job.id", ondelete="CASCADE"),
            nullable=True,
        ),
    )
    """The mining job this call belongs to, or ``None`` for an invention call.

    Two nullable FKs rather than one nullable job id plus a discriminator: each
    column keeps a real foreign key, so a row can never name a job that is not
    there. Exactly one of the two is set, and that invariant is enforced in
    Python (``invention.model_calls.CallProvenance``) rather than as a DB CHECK,
    matching the convention the rest of this schema keeps -- ``model``/``base_url``
    are nulled the same way.
    """
    client_kind: ModelCallClientKind = Field(
        sa_column=sa.Column(
            sa.Enum(
                ModelCallClientKind,
                name="model_call_client_kind",
                native_enum=False,
                values_callable=_lowercase_values,
            ),
            nullable=False,
        )
    )
    model: str | None = Field(default=None, nullable=True)
    """The model name, for a ``live`` call only. ``None`` says no model was reached."""
    base_url: str | None = Field(default=None, nullable=True)
    """The endpoint called, for a ``live`` call only."""
    prompt_hash: str = Field(nullable=False)
    prompt: str = Field(sa_column=sa.Column(sa.Text, nullable=False))
    response: str | None = Field(default=None, sa_column=sa.Column(sa.Text, nullable=True))
    latency_ms: float = Field(nullable=False)
    outcome: ModelCallOutcome = Field(
        sa_column=sa.Column(
            sa.Enum(
                ModelCallOutcome,
                name="model_call_outcome",
                native_enum=False,
                values_callable=_lowercase_values,
            ),
            nullable=False,
        )
    )
    attempt: int = Field(nullable=False)
    """1-based and monotonic across *both* retry rounds, so the rows for one job read in order."""
    motif_id: str | None = Field(default=None, nullable=True)
    """The motif that caused this call, or ``None`` when there is not one.

    An invention call always has one: it exists because that motif crossed. A
    mining call never does -- a motif is what it is trying to *produce*, and its
    provenance is ``event_ids``, the window it was asked about. Nullable rather
    than an empty string, so "no motif" is a value rather than a convention a
    reader has to know."""
    event_ids: list[str] = Field(
        default_factory=list,
        sa_column=sa.Column(JSONB, nullable=False, server_default="[]"),
    )


class ModelCall(TimestampedTable, ModelCallBase, table=True):
    __tablename__ = "model_call"

    __table_args__ = (
        sa.Index("ix_model_call_job_id", "job_id"),
        sa.Index("ix_model_call_mining_job_id", "mining_job_id"),
    )
