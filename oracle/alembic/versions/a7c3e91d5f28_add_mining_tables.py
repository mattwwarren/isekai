"""add mined_motif, mining_job, actor_mining_state and the model_call mining FK

C3's persistence. ``mining_job`` is shaped like ``invention_job``/``backfill_job``
and driven by the same claim/terminal compare-and-swap, but keeps its own table
for the reason C4 gave: the rows carry different facts, and a shared table would
be mostly null in every direction with nothing able to say which part was
meaningful.

``mined_motif`` is uniqued only where uniqueness matters -- a partial unique
index on ``motif_id`` WHERE ``status = 'active'``. Two active motifs sharing an
id would fold into the same window key in ``motifs.engine`` and double-count
every hit; two dropped ones sharing an id are just the audit trail of a model
that proposed the same duplicate twice, which is exactly what the table is for.

``model_call.job_id`` becomes nullable and gains a sibling ``mining_job_id``.
Two nullable foreign keys rather than one id plus a discriminator column, so
each keeps a real FK and a row can never name a job that is not there. Existing
rows all belong to an invention job and are left alone: their ``job_id`` is
already set and their ``mining_job_id`` is correctly null.

Revision ID: a7c3e91d5f28
Revises: 30d902b74ba8
Create Date: 2026-09-07 14:40:00.000000

"""

import sqlalchemy as sa
import sqlmodel
from alembic import op
from sqlalchemy.dialects import postgresql

# revision identifiers, used by Alembic.
revision = "a7c3e91d5f28"
down_revision = "30d902b74ba8"
branch_labels = None
depends_on = None

# Mirrors models/mining_job.py's own enum column: non-native, so the five values
# live in a CHECK constraint rather than a Postgres type a second migration
# would have to ALTER.
MINING_JOB_STATUS = sa.Enum(
    "queued",
    "running",
    "accepted",
    "dropped",
    "failed",
    name="mining_job_status",
    native_enum=False,
)

MINED_MOTIF_STATUS = sa.Enum(
    "active",
    "dropped",
    name="mined_motif_status",
    native_enum=False,
)


def upgrade() -> None:
    op.create_table(
        "mining_job",
        sa.Column("actor", sqlmodel.sql.sqltypes.AutoString(), nullable=False),  # type: ignore[attr-defined]
        sa.Column("world", sqlmodel.sql.sqltypes.AutoString(), nullable=False),  # type: ignore[attr-defined]
        sa.Column("window_json", postgresql.JSONB(astext_type=sa.Text()), server_default="[]", nullable=False),
        sa.Column("status", MINING_JOB_STATUS, nullable=False),
        sa.Column("attempts", sa.Integer(), nullable=False),
        sa.Column("prompt_hash", sqlmodel.sql.sqltypes.AutoString(), nullable=True),  # type: ignore[attr-defined]
        sa.Column("response_json", postgresql.JSONB(astext_type=sa.Text()), nullable=True),
        sa.Column("motif_id", sqlmodel.sql.sqltypes.AutoString(), nullable=True),  # type: ignore[attr-defined]
        sa.Column("error", sqlmodel.sql.sqltypes.AutoString(), nullable=True),  # type: ignore[attr-defined]
        sa.Column("id", sa.UUID(), server_default=sa.text("gen_random_uuid()"), nullable=False),
        sa.Column("created_at", sa.DateTime(timezone=True), server_default=sa.text("now()"), nullable=False),
        sa.Column("updated_at", sa.DateTime(timezone=True), server_default=sa.text("now()"), nullable=False),
        sa.PrimaryKeyConstraint("id"),
    )
    op.create_index(op.f("ix_mining_job_created_at"), "mining_job", ["created_at"], unique=False)
    op.create_index("ix_mining_job_status", "mining_job", ["status"], unique=False)
    op.create_index("ix_mining_job_actor", "mining_job", ["actor"], unique=False)

    op.create_table(
        "mined_motif",
        sa.Column("world", sqlmodel.sql.sqltypes.AutoString(), nullable=False),  # type: ignore[attr-defined]
        sa.Column("actor", sqlmodel.sql.sqltypes.AutoString(), nullable=False),  # type: ignore[attr-defined]
        sa.Column("motif_id", sqlmodel.sql.sqltypes.AutoString(), nullable=False),  # type: ignore[attr-defined]
        sa.Column("document", postgresql.JSONB(astext_type=sa.Text()), server_default="{}", nullable=False),
        sa.Column("source_window", postgresql.JSONB(astext_type=sa.Text()), server_default="[]", nullable=False),
        sa.Column("prompt_hash", sqlmodel.sql.sqltypes.AutoString(), nullable=False),  # type: ignore[attr-defined]
        sa.Column("status", MINED_MOTIF_STATUS, nullable=False),
        sa.Column("id", sa.UUID(), server_default=sa.text("gen_random_uuid()"), nullable=False),
        sa.Column("created_at", sa.DateTime(timezone=True), server_default=sa.text("now()"), nullable=False),
        sa.Column("updated_at", sa.DateTime(timezone=True), server_default=sa.text("now()"), nullable=False),
        sa.PrimaryKeyConstraint("id"),
    )
    op.create_index(op.f("ix_mined_motif_created_at"), "mined_motif", ["created_at"], unique=False)
    op.create_index("ix_mined_motif_actor", "mined_motif", ["actor"], unique=False)
    op.create_index(
        "uq_mined_motif_active_motif_id",
        "mined_motif",
        ["motif_id"],
        unique=True,
        postgresql_where=sa.text("status = 'active'"),
    )

    op.create_table(
        "actor_mining_state",
        sa.Column("actor", sqlmodel.sql.sqltypes.AutoString(), nullable=False),  # type: ignore[attr-defined]
        sa.Column("last_mined_t_ms", sa.BigInteger(), nullable=True),
        sa.Column("updated_at", sa.DateTime(timezone=True), server_default=sa.text("now()"), nullable=False),
        sa.PrimaryKeyConstraint("actor"),
    )

    op.alter_column("model_call", "job_id", existing_type=sa.UUID(), nullable=True)
    # A mining call has no causing motif -- a motif is what it produces -- so the
    # column becomes nullable rather than carrying a sentinel. Existing rows are
    # all invention calls and already have one.
    op.alter_column(
        "model_call",
        "motif_id",
        existing_type=sqlmodel.sql.sqltypes.AutoString(),  # type: ignore[attr-defined]
        nullable=True,
    )
    op.add_column("model_call", sa.Column("mining_job_id", sa.UUID(), nullable=True))
    op.create_foreign_key(
        "fk_model_call_mining_job_id",
        "model_call",
        "mining_job",
        ["mining_job_id"],
        ["id"],
        ondelete="CASCADE",
    )
    op.create_index("ix_model_call_mining_job_id", "model_call", ["mining_job_id"], unique=False)


def downgrade() -> None:
    # Scoped on both columns, not just job_id IS NULL, and run while
    # mining_job_id still exists to filter on: the exactly-one-set invariant
    # is enforced in Python only (CallProvenance.__post_init__), not by a DB
    # CHECK, so a row that is null in job_id for some other reason must not be
    # swept up by a migration that assumes it is a mining call.
    op.execute("DELETE FROM model_call WHERE job_id IS NULL AND mining_job_id IS NOT NULL")
    op.drop_index("ix_model_call_mining_job_id", table_name="model_call")
    op.drop_constraint("fk_model_call_mining_job_id", "model_call", type_="foreignkey")
    op.drop_column("model_call", "mining_job_id")
    op.alter_column("model_call", "job_id", existing_type=sa.UUID(), nullable=False)
    op.alter_column(
        "model_call",
        "motif_id",
        existing_type=sqlmodel.sql.sqltypes.AutoString(),  # type: ignore[attr-defined]
        nullable=False,
    )

    op.drop_table("actor_mining_state")
    op.drop_index("uq_mined_motif_active_motif_id", table_name="mined_motif")
    op.drop_index("ix_mined_motif_actor", table_name="mined_motif")
    op.drop_index(op.f("ix_mined_motif_created_at"), table_name="mined_motif")
    op.drop_table("mined_motif")
    op.drop_index("ix_mining_job_actor", table_name="mining_job")
    op.drop_index("ix_mining_job_status", table_name="mining_job")
    op.drop_index(op.f("ix_mining_job_created_at"), table_name="mining_job")
    op.drop_table("mining_job")
