"""add backfill_job table and the invention_job teaching columns

C4's persistence. ``backfill_job`` is shaped like ``invention_job`` and driven
by the same claim/terminal compare-and-swap, but keeps its own table: the two
rows carry different facts, and a shared table would be half-null in both
directions with nothing able to say which half was meaningful.

The two ``invention_job`` columns are nullable with no backfill, because an
existing job genuinely had no teacher -- that is what the null says, not a gap
waiting to be filled.

Revision ID: c81f4d23a6b7
Revises: b7e2145c9d38
Create Date: 2026-09-07 09:15:00.000000

"""

import sqlalchemy as sa
import sqlmodel
from alembic import op
from sqlalchemy.dialects import postgresql

# revision identifiers, used by Alembic.
revision = "c81f4d23a6b7"
down_revision = "b7e2145c9d38"
branch_labels = None
depends_on = None

# Mirrors models/invention_job.py's own enum column: non-native, so the five
# values live in a CHECK constraint rather than a Postgres type a second
# migration would have to ALTER.
JOB_STATUS = sa.Enum(
    "queued",
    "running",
    "granted",
    "rejected",
    "failed",
    name="backfill_job_status",
    native_enum=False,
)


def upgrade() -> None:
    op.create_table(
        "backfill_job",
        sa.Column("world", sqlmodel.sql.sqltypes.AutoString(), nullable=False),  # type: ignore[attr-defined]
        sa.Column("floor", sa.Integer(), nullable=False),
        sa.Column("dead_persona_id", sqlmodel.sql.sqltypes.AutoString(), nullable=False),  # type: ignore[attr-defined]
        sa.Column("dead_actor", sqlmodel.sql.sqltypes.AutoString(), nullable=False),  # type: ignore[attr-defined]
        sa.Column("killer", sqlmodel.sql.sqltypes.AutoString(), nullable=False),  # type: ignore[attr-defined]
        sa.Column("t_ms", sa.BigInteger(), nullable=False),
        sa.Column("status", JOB_STATUS, nullable=False),
        sa.Column("attempts", sa.Integer(), nullable=False),
        sa.Column("prompt_hash", sqlmodel.sql.sqltypes.AutoString(), nullable=True),  # type: ignore[attr-defined]
        sa.Column("response_json", postgresql.JSONB(astext_type=sa.Text()), nullable=True),
        sa.Column("error", sqlmodel.sql.sqltypes.AutoString(), nullable=True),  # type: ignore[attr-defined]
        sa.Column("new_persona_id", sqlmodel.sql.sqltypes.AutoString(), nullable=True),  # type: ignore[attr-defined]
        sa.Column("id", sa.UUID(), server_default=sa.text("gen_random_uuid()"), nullable=False),
        sa.Column("created_at", sa.DateTime(timezone=True), server_default=sa.text("now()"), nullable=False),
        sa.Column("updated_at", sa.DateTime(timezone=True), server_default=sa.text("now()"), nullable=False),
        sa.PrimaryKeyConstraint("id"),
    )
    op.create_index(op.f("ix_backfill_job_created_at"), "backfill_job", ["created_at"], unique=False)
    op.create_index("ix_backfill_job_status", "backfill_job", ["status"], unique=False)
    op.create_index("ix_backfill_job_world", "backfill_job", ["world"], unique=False)
    op.add_column(
        "invention_job",
        sa.Column("teacher_persona_id", sqlmodel.sql.sqltypes.AutoString(), nullable=True),  # type: ignore[attr-defined]
    )
    op.add_column(
        "invention_job",
        sa.Column("teacher_text", sqlmodel.sql.sqltypes.AutoString(), nullable=True),  # type: ignore[attr-defined]
    )


def downgrade() -> None:
    op.drop_column("invention_job", "teacher_text")
    op.drop_column("invention_job", "teacher_persona_id")
    op.drop_index("ix_backfill_job_world", table_name="backfill_job")
    op.drop_index("ix_backfill_job_status", table_name="backfill_job")
    op.drop_index(op.f("ix_backfill_job_created_at"), table_name="backfill_job")
    op.drop_table("backfill_job")
