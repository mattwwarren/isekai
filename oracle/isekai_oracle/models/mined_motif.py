"""A motif the model found in an actor's play, active or refused (C3, R6).

Every candidate is written, not only the ones that survive -- a refused motif is
the audit trail for a model that keeps proposing the same duplicate, and
dropping it on the floor would leave nothing to read afterwards. That is why
the row carries a surrogate key and ``motif_id`` as an ordinary column: two
rejected candidates may legitimately share an id, so the semantic id cannot be
the primary key.

Uniqueness is therefore enforced only where it actually matters, by a partial
unique index over ``motif_id`` where ``status = 'active'``. Two motifs sharing
an id and both scoring would fold into the same window key in
``motifs.engine`` and double-count every hit; two dropped rows sharing one are
just history.

Not in ``db/LOCK_ORDER.md``: rows are inserted once; the only update is a
single-row ``active`` to ``dropped`` retire (``motifs/retire.py``), never part
of a multi-key batch.
"""

from __future__ import annotations

import enum
from typing import Any

import sqlalchemy as sa
from sqlalchemy.dialects.postgresql import JSONB
from sqlmodel import Field, SQLModel

from isekai_oracle.models.base import TimestampedTable


class MinedMotifStatus(enum.StrEnum):
    """Whether this candidate is scoring, or is kept only as a record of a refusal,
    or retired because it no longer compiles."""

    ACTIVE = "active"
    DROPPED = "dropped"


class MinedMotifBase(SQLModel):
    world: str = Field(nullable=False)
    actor: str = Field(nullable=False)
    motif_id: str = Field(nullable=False)
    """The motif's own id, as the model named it and the engine keys windows by.
    Unique among ``active`` rows only -- see the module docstring."""
    document: dict[str, Any] = Field(
        default_factory=dict,
        sa_column=sa.Column(JSONB, nullable=False, server_default="{}"),
    )
    """The whole motif document, exactly as it compiled. Stored rather than
    reassembled from columns: ``compile_motif`` validates a document, and a
    row that had to be rebuilt into one could rebuild it differently."""
    source_window: list[str] = Field(
        default_factory=list,
        sa_column=sa.Column(JSONB, nullable=False, server_default="[]"),
    )
    """The event ids this motif was mined from, as provenance (D-LLM)."""
    prompt_hash: str = Field(nullable=False)
    status: MinedMotifStatus = Field(
        sa_column=sa.Column(
            # values_callable, as in InventionJobBase.status: a row read raw out
            # of Postgres should say "active", not "ACTIVE".
            sa.Enum(
                MinedMotifStatus,
                name="mined_motif_status",
                native_enum=False,
                values_callable=lambda enum_cls: [member.value for member in enum_cls],
            ),
            nullable=False,
        )
    )


class MinedMotif(TimestampedTable, MinedMotifBase, table=True):
    __tablename__ = "mined_motif"

    __table_args__ = (
        sa.Index("ix_mined_motif_actor", "actor"),
        sa.Index(
            "uq_mined_motif_active_motif_id",
            "motif_id",
            unique=True,
            postgresql_where=sa.text("status = 'active'"),
        ),
    )
