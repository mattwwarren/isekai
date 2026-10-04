"""add invention job and skills tables

Revision ID: f0a3c81b5d24
Revises: c4b1a92f7d30
Create Date: 2026-09-06 14:02:11.000000

"""

import sqlalchemy as sa
import sqlmodel
from alembic import op
from sqlalchemy.dialects import postgresql

# revision identifiers, used by Alembic.
revision = "f0a3c81b5d24"
down_revision = "c4b1a92f7d30"
branch_labels = None
depends_on = None


def upgrade() -> None:
    op.create_table(
        "invention_job",
        sa.Column("actor", sqlmodel.sql.sqltypes.AutoString(), nullable=False),  # type: ignore[attr-defined]
        sa.Column("motif_id", sqlmodel.sql.sqltypes.AutoString(), nullable=False),  # type: ignore[attr-defined]
        sa.Column("crossing_json", postgresql.JSONB(astext_type=sa.Text()), server_default="{}", nullable=False),
        sa.Column(
            "status",
            sa.Enum(
                "queued", "running", "granted", "rejected", "failed", name="invention_job_status", native_enum=False
            ),
            nullable=False,
        ),
        sa.Column("attempts", sa.Integer(), nullable=False),
        sa.Column("prompt_hash", sqlmodel.sql.sqltypes.AutoString(), nullable=True),  # type: ignore[attr-defined]
        sa.Column("response_json", postgresql.JSONB(astext_type=sa.Text()), nullable=True),
        sa.Column("error", sqlmodel.sql.sqltypes.AutoString(), nullable=True),  # type: ignore[attr-defined]
        sa.Column("balance_delta", sa.Float(), nullable=True),
        sa.Column("balance_code", sqlmodel.sql.sqltypes.AutoString(), nullable=True),  # type: ignore[attr-defined]
        sa.Column("skill_id", sqlmodel.sql.sqltypes.AutoString(), nullable=True),  # type: ignore[attr-defined]
        sa.Column("id", sa.UUID(), server_default=sa.text("gen_random_uuid()"), nullable=False),
        sa.Column("created_at", sa.DateTime(timezone=True), server_default=sa.text("now()"), nullable=False),
        sa.Column("updated_at", sa.DateTime(timezone=True), server_default=sa.text("now()"), nullable=False),
        sa.PrimaryKeyConstraint("id"),
    )
    op.create_index(op.f("ix_invention_job_created_at"), "invention_job", ["created_at"], unique=False)
    op.create_index("ix_invention_job_actor", "invention_job", ["actor"], unique=False)
    op.create_index("ix_invention_job_status", "invention_job", ["status"], unique=False)
    op.create_table(
        "skills",
        sa.Column("id", sqlmodel.sql.sqltypes.AutoString(), nullable=False),  # type: ignore[attr-defined]
        sa.Column("actor", sqlmodel.sql.sqltypes.AutoString(), nullable=False),  # type: ignore[attr-defined]
        sa.Column("skill_json", postgresql.JSONB(astext_type=sa.Text()), server_default="{}", nullable=False),
        sa.Column("motif_id", sqlmodel.sql.sqltypes.AutoString(), nullable=False),  # type: ignore[attr-defined]
        sa.Column("crossing_json", postgresql.JSONB(astext_type=sa.Text()), server_default="{}", nullable=False),
        sa.Column("prompt_hash", sqlmodel.sql.sqltypes.AutoString(), nullable=False),  # type: ignore[attr-defined]
        sa.Column("granted_at", sa.DateTime(timezone=True), server_default=sa.text("now()"), nullable=False),
        sa.Column("proficiency", sa.Float(), nullable=False),
        sa.Column("dormant", sa.Boolean(), nullable=False),
        sa.PrimaryKeyConstraint("id"),
    )
    op.create_index("ix_skills_actor", "skills", ["actor"], unique=False)


def downgrade() -> None:
    op.drop_index("ix_skills_actor", table_name="skills")
    op.drop_table("skills")
    op.drop_index("ix_invention_job_status", table_name="invention_job")
    op.drop_index("ix_invention_job_actor", table_name="invention_job")
    op.drop_index(op.f("ix_invention_job_created_at"), table_name="invention_job")
    op.drop_table("invention_job")
