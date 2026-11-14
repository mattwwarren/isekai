"""add crossing_bank table

RFC 0017 A1 (#1061; D-ONEDOOR and D-TESTFLOOR, proposals, not yet in
ARCHITECTURE.md). A motif crossing no longer enqueues an invention job: a
player's or the boss's crossing on an ordinary floor writes one row here, with
its actor, motif, score, difficulty tier, floor, rotation and event ids. The
offer (A4) will build its candidates from these rows.

Additive: a new table, no backfill, no env var. Deploy order is migrate, then
route traffic: a new-code replica ingesting before this migration fails its
first crossing insert.

Revision ID: c1b4a7e92d30
Revises: a3f7d1c8e502
Create Date: 2026-11-13

"""

from collections.abc import Sequence

import sqlalchemy as sa
import sqlmodel.sql.sqltypes
from alembic import op
from sqlalchemy.dialects import postgresql

revision = "c1b4a7e92d30"
down_revision = "a3f7d1c8e502"
branch_labels: str | Sequence[str] | None = None
depends_on: str | Sequence[str] | None = None


def upgrade() -> None:
    op.create_table(
        "crossing_bank",
        sa.Column("actor", sqlmodel.sql.sqltypes.AutoString(), nullable=False),
        sa.Column("motif_id", sqlmodel.sql.sqltypes.AutoString(), nullable=False),
        sa.Column("score", sa.Float(), nullable=False),
        sa.Column("difficulty_tier", sa.Integer(), nullable=False),
        sa.Column("floor", sa.Integer(), nullable=False),
        sa.Column("rotation", sa.Integer(), server_default="0", nullable=False),
        sa.Column("event_ids", postgresql.JSONB(astext_type=sa.Text()), server_default="[]", nullable=False),
        sa.Column("id", sa.UUID(), server_default=sa.text("gen_random_uuid()"), nullable=False),
        sa.Column("created_at", sa.DateTime(timezone=True), server_default=sa.text("now()"), nullable=False),
        sa.Column("updated_at", sa.DateTime(timezone=True), server_default=sa.text("now()"), nullable=False),
        sa.PrimaryKeyConstraint("id"),
    )
    op.create_index(op.f("ix_crossing_bank_created_at"), "crossing_bank", ["created_at"], unique=False)
    op.create_index("ix_crossing_bank_actor_motif", "crossing_bank", ["actor", "motif_id"], unique=False)


def downgrade() -> None:
    op.drop_index("ix_crossing_bank_actor_motif", table_name="crossing_bank")
    op.drop_index(op.f("ix_crossing_bank_created_at"), table_name="crossing_bank")
    op.drop_table("crossing_bank")
