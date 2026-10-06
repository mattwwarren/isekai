"""add run table

RFC 0010 S2 (#527). The oracle's run (D-RUN, proposed; ARCHITECTURE.md entry
pending #538): one row per run the game names on ``hello.run``, closed once by
``run_ended`` or by the oracle's own ``abandoned``, and carrying the run's
bounded record (D-MEMORY, proposed). ``run_id`` is the game's own id and the
natural key, as ``skills.id`` is.

A pure ``create_table`` for ``run`` plus its append-only transition audit table
and one partial index on ``world WHERE ended_at IS NULL`` (the open runs a
frame is routed among). No data step and no env var: a populated database
upgrades as it stands, and the downgrade drops the audit table, index and then
the run table.

Revision ID: f17aa916b7e2
Revises: d4e8b2a1c6f3
Create Date: 2026-10-06

"""

from collections.abc import Sequence

import sqlalchemy as sa
from alembic import op
from sqlalchemy.dialects import postgresql

revision = "f17aa916b7e2"
down_revision = "d4e8b2a1c6f3"
branch_labels: str | Sequence[str] | None = None
depends_on: str | Sequence[str] | None = None

# Every RunReason value, as models/run.py's non-native enum declares them, so
# the materialized VARCHAR is the width autogenerate expects ("abandoned", 9).
_REASON = sa.Enum("death", "returned", "abandoned", name="run_reason", native_enum=False)


def upgrade() -> None:
    op.create_table(
        "run",
        sa.Column("run_id", sa.String(), nullable=False),
        sa.Column("world", sa.String(), nullable=False),
        sa.Column("actors", postgresql.JSONB(astext_type=sa.Text()), server_default="[]", nullable=False),
        sa.Column("started_at", sa.DateTime(timezone=True), server_default=sa.text("now()"), nullable=False),
        sa.Column("ended_at", sa.DateTime(timezone=True), nullable=True),
        sa.Column("reason", _REASON, nullable=True),
        sa.Column("deepest_floor", sa.Integer(), server_default="0", nullable=False),
        sa.Column("record", postgresql.JSONB(astext_type=sa.Text()), server_default="{}", nullable=False),
        sa.PrimaryKeyConstraint("run_id"),
    )
    op.create_index(
        "ix_run_world_open",
        "run",
        ["world"],
        unique=False,
        postgresql_where=sa.text("ended_at IS NULL"),
    )
    op.create_table(
        "run_transition",
        sa.Column(
            "id",
            postgresql.UUID(as_uuid=True),
            server_default=sa.text("gen_random_uuid()"),
            nullable=False,
        ),
        sa.Column("world", sa.String(), nullable=False),
        sa.Column("run_id", sa.String(), nullable=False),
        sa.Column("triggering_run_id", sa.String(), nullable=False),
        sa.Column("source_frame", sa.String(), nullable=False),
        sa.Column("prior_reason", sa.String(), nullable=True),
        sa.Column("new_reason", sa.String(), nullable=False),
        sa.Column("actor_match_basis", sa.String(), nullable=True),
        sa.Column("occurred_at", sa.DateTime(timezone=True), server_default=sa.text("now()"), nullable=False),
        sa.PrimaryKeyConstraint("id"),
    )


def downgrade() -> None:
    op.drop_table("run_transition")
    op.drop_index("ix_run_world_open", table_name="run", postgresql_where=sa.text("ended_at IS NULL"))
    op.drop_table("run")
