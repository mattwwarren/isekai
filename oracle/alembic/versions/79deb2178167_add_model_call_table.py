"""add model call table

C2's provenance table: one append-only row per model round-trip, carrying the
prompt, the reply, how long it took, how it ended, and the event window that
caused it (D-LLM).

Purely additive -- a new table and its two indexes, nothing existing altered --
so it applies to a populated database without a backfill.

``client_kind`` is non-nullable because every row has a determinable kind, and
rows are written in recorded and stubbed modes too. ``model`` and ``base_url``
are nullable because only a ``live`` row has an endpoint to name; a stub row
that named one would claim a call that never left the process.

Revision ID: 79deb2178167
Revises: b7e2145c9d38
Create Date: 2026-09-07 01:53:17.820861

"""

import sqlalchemy as sa
import sqlmodel
from alembic import op
from sqlalchemy.dialects import postgresql

# revision identifiers, used by Alembic.
revision = "79deb2178167"
down_revision = "b7e2145c9d38"
branch_labels = None
depends_on = None


def upgrade() -> None:
    op.create_table(
        "model_call",
        sa.Column("job_id", sa.UUID(), nullable=False),
        sa.Column(
            "client_kind",
            sa.Enum("live", "recorded", "stub", name="model_call_client_kind", native_enum=False),
            nullable=False,
        ),
        sa.Column("model", sqlmodel.sql.sqltypes.AutoString(), nullable=True),  # type: ignore[attr-defined]
        sa.Column("base_url", sqlmodel.sql.sqltypes.AutoString(), nullable=True),  # type: ignore[attr-defined]
        sa.Column("prompt_hash", sqlmodel.sql.sqltypes.AutoString(), nullable=False),  # type: ignore[attr-defined]
        sa.Column("prompt", sa.Text(), nullable=False),
        sa.Column("response", sa.Text(), nullable=True),
        sa.Column("latency_ms", sa.Float(), nullable=False),
        sa.Column(
            "outcome",
            sa.Enum("ok", "timeout", "http_error", "malformed", name="model_call_outcome", native_enum=False),
            nullable=False,
        ),
        sa.Column("attempt", sa.Integer(), nullable=False),
        sa.Column("motif_id", sqlmodel.sql.sqltypes.AutoString(), nullable=False),  # type: ignore[attr-defined]
        sa.Column("event_ids", postgresql.JSONB(astext_type=sa.Text()), server_default="[]", nullable=False),
        sa.Column("id", sa.UUID(), server_default=sa.text("gen_random_uuid()"), nullable=False),
        sa.Column("created_at", sa.DateTime(timezone=True), server_default=sa.text("now()"), nullable=False),
        sa.Column("updated_at", sa.DateTime(timezone=True), server_default=sa.text("now()"), nullable=False),
        sa.ForeignKeyConstraint(["job_id"], ["invention_job.id"], ondelete="CASCADE"),
        sa.PrimaryKeyConstraint("id"),
    )
    op.create_index(op.f("ix_model_call_created_at"), "model_call", ["created_at"], unique=False)
    op.create_index("ix_model_call_job_id", "model_call", ["job_id"], unique=False)


def downgrade() -> None:
    op.drop_index("ix_model_call_job_id", table_name="model_call")
    op.drop_index(op.f("ix_model_call_created_at"), table_name="model_call")
    op.drop_table("model_call")
