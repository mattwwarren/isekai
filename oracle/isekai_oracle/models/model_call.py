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

Five job tables and the conversation table ask this model questions -- invention,
mining, backfill, taunt, generation (RFC 0010 S3: a persona's line, and the
later post-generation kinds) and conversation -- so a row names one of six
nullable FKs.
``kind`` is carried *beside* those, rather than derived from which one is set,
because ``job_id`` is shared by three pipeline kinds: an invention, a teaching
and an evolution are the same table and different pipelines, and "which
pipeline produced this" is the question an audit of the model's output actually
asks. The FK still says which row; ``kind`` says which pipeline. A DB CHECK holds
the exactly-one invariant, so no writer that skips
``invention.model_calls.CallProvenance`` can leave a row naming two provenance
parents or none.

Not in ``db/LOCK_ORDER.md``: the service only inserts, never updates, and each
insert is a single-row write in a session of its own. Migrations may still
derive a column across the table -- ``kind`` was backfilled that way for the
rows that predate it -- which is a one-off under a lock nothing else holds.
"""

from __future__ import annotations

import enum
from uuid import UUID

import sqlalchemy as sa
from sqlalchemy.dialects.postgresql import JSONB
from sqlmodel import Field, SQLModel

from isekai_oracle.models.base import TimestampedTable
from isekai_oracle.models.generation_job import lowercase_enum_values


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


class ModelCallKind(enum.StrEnum):
    """Which pipeline asked, which the foreign keys alone cannot say.

    ``INVENTION``, ``TEACHING``, ``EVOLUTION`` and ``OFFER`` all hang off
    ``job_id``: they are one table and one state machine, distinguished on
    ``invention_job`` only by whether ``parent_skill_id``,
    ``teacher_persona_id`` or ``offer_id`` is set. Derived from
    those at the call site rather than read back off the row, for the reason
    ``InventionJobBase.parent_skill_id`` gives -- a stored kind that disagreed
    with the columns would leave no way to tell which was lying -- and then
    written here so a reader of ``model_call`` alone does not have to join to
    find out.
    """

    INVENTION = "invention"
    TEACHING = "teaching"
    EVOLUTION = "evolution"
    OFFER = "offer"
    BACKFILL = "backfill"
    MINING = "mining"
    CONVERSATION = "conversation"
    TAUNT = "taunt"
    PERSONA = "persona"
    """A floor persona's live line (RFC 0010 S3), asked by a ``generation_job`` of kind ``persona``."""
    FLOOR_NAME = "floor_name"
    """A floor's name (RFC 0010 A3), asked by a ``generation_job`` of kind ``floor_name``."""
    ACCOUNT = "account"
    """The account from above (RFC 0010 A4), asked by a ``generation_job`` of kind ``account``."""
    ROTATION = "rotation"
    """The rotation grammar's moves (RFC 0010 A5), asked by a ``generation_job`` of kind ``rotation``."""
    TAUNT_LINE = "taunt_line"
    """A taunt prepared before the besting (#1256), asked by a ``generation_job``; ``TAUNT`` is the on-demand one."""


class ModelCallBase(SQLModel):
    kind: ModelCallKind = Field(
        sa_column=sa.Column(
            sa.Enum(
                ModelCallKind,
                name="model_call_kind",
                native_enum=False,
                values_callable=lowercase_enum_values,
            ),
            nullable=False,
        )
    )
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
    """The mining job this call belongs to, or ``None`` when another table asked."""
    backfill_job_id: UUID | None = Field(
        default=None,
        sa_column=sa.Column(
            sa.UUID(as_uuid=True),
            sa.ForeignKey("backfill_job.id", ondelete="CASCADE"),
            nullable=True,
        ),
    )
    """The backfill job this call belongs to, or ``None`` when another table asked.

    Three nullable FKs rather than one nullable job id plus ``kind`` alone: each
    column keeps a real foreign key, so a row can never name a job that is not
    there, and a single id column could not. Exactly one is set, held by
    ``ck_model_call_exactly_one_job_ref`` below as well as by
    ``invention.model_calls.CallProvenance`` -- the Python check gives the
    caller a readable error, the CHECK makes the invariant true of the table
    rather than of the one code path that happens to write it.
    """
    conversation_turn_id: UUID | None = Field(
        default=None,
        sa_column=sa.Column(
            sa.UUID(as_uuid=True),
            sa.ForeignKey("conversation_turn.id", ondelete="CASCADE"),
            nullable=True,
        ),
    )
    """The conversation turn this call answers, or ``None`` for a job call."""
    taunt_job_id: UUID | None = Field(
        default=None,
        sa_column=sa.Column(
            sa.UUID(as_uuid=True),
            sa.ForeignKey("taunt_job.id", ondelete="CASCADE"),
            nullable=True,
        ),
    )
    """The taunt job this call belongs to (D-TAUNT), or ``None`` when another table asked."""
    generation_job_id: UUID | None = Field(
        default=None,
        sa_column=sa.Column(
            sa.UUID(as_uuid=True),
            sa.ForeignKey("generation_job.id", ondelete="CASCADE"),
            nullable=True,
        ),
    )
    """The generation job this call belongs to (RFC 0010 S3), or ``None`` when another table asked."""
    client_kind: ModelCallClientKind = Field(
        sa_column=sa.Column(
            sa.Enum(
                ModelCallClientKind,
                name="model_call_client_kind",
                native_enum=False,
                values_callable=lowercase_enum_values,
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
                values_callable=lowercase_enum_values,
            ),
            nullable=False,
        )
    )
    attempt: int = Field(nullable=False)
    """1-based and monotonic across *both* retry rounds, so the rows for one job read in order."""
    motif_id: str | None = Field(default=None, nullable=True)
    """The motif that caused this call, or ``None`` when there is not one.

    An invention call always has one: it exists because that motif crossed. The
    other two kinds never do -- a mining call is trying to *produce* a motif, and
    a backfill call is asked about a death, not a pattern of play. For both, the
    provenance is ``event_ids``, the window they were asked about. Nullable
    rather than an empty string, so "no motif" is a value rather than a
    convention a reader has to know."""
    event_ids: list[str] = Field(
        default_factory=list,
        sa_column=sa.Column(JSONB, nullable=False, server_default="[]"),
    )


class ModelCall(TimestampedTable, ModelCallBase, table=True):
    __tablename__ = "model_call"

    __table_args__ = (
        sa.Index("ix_model_call_job_id", "job_id"),
        sa.Index("ix_model_call_mining_job_id", "mining_job_id"),
        sa.Index("ix_model_call_backfill_job_id", "backfill_job_id"),
        sa.Index("ix_model_call_conversation_turn_id", "conversation_turn_id"),
        sa.Index("ix_model_call_taunt_job_id", "taunt_job_id"),
        sa.Index("ix_model_call_generation_job_id", "generation_job_id"),
        sa.CheckConstraint(
            "num_nonnulls(job_id, mining_job_id, backfill_job_id, conversation_turn_id, taunt_job_id,"
            " generation_job_id) = 1",
            name="ck_model_call_exactly_one_job_ref",
        ),
    )
