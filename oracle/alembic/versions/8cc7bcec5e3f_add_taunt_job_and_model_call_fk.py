"""add taunt_job and the taunt job FK on model_call

D-TAUNT (RFC 0008 A4). ``taunt_job`` is shaped like ``backfill_job`` and driven
by the same claim/terminal compare-and-swap. Its partial unique index on
``actor WHERE rearmed_at IS NULL`` is the "already fired this run" guard: the
oracle has no run, so a body may hold one unarmed taunt row until a ``death``
or ``returned`` for it stamps ``rearmed_at``.

``model_call`` gains a fifth provenance column. ``taunt`` is five characters,
so the ``kind`` column, widened to twelve for ``conversation``, needs nothing.

Revision ID: 8cc7bcec5e3f
Revises: 5e1c0a7d9b34
Create Date: 2026-09-28

"""

from collections.abc import Sequence

import sqlalchemy as sa
from alembic import op
from sqlalchemy.dialects import postgresql

revision = "8cc7bcec5e3f"
down_revision = "5e1c0a7d9b34"
branch_labels: str | Sequence[str] | None = None
depends_on: str | Sequence[str] | None = None

# Every JobStatus value, as models/taunt_job.py's non-native enum declares
# them, so the materialized VARCHAR is the width autogenerate expects.
_STATUS = sa.Enum(
    "queued",
    "running",
    "granted",
    "rejected",
    "failed",
    "offered",
    "declined",
    name="taunt_job_status",
    native_enum=False,
)


def upgrade() -> None:
    op.create_table(
        "taunt_job",
        sa.Column("world", sa.String(), nullable=False),
        sa.Column("floor", sa.Integer(), nullable=False),
        sa.Column("actor", sa.String(), nullable=False),
        sa.Column("bravest_actor", sa.String(), nullable=False),
        sa.Column("bravest_event_id", sa.String(), nullable=False),
        sa.Column("status", _STATUS, nullable=False),
        sa.Column("attempts", sa.Integer(), nullable=False),
        sa.Column("prompt_hash", sa.String(), nullable=True),
        sa.Column("response_json", postgresql.JSONB(astext_type=sa.Text()), nullable=True),
        sa.Column("error", sa.String(), nullable=True),
        sa.Column("boss_name", sa.String(), nullable=True),
        sa.Column("boss_archetype", sa.String(), nullable=True),
        sa.Column("text", sa.Text(), nullable=True),
        sa.Column("rearmed_at", sa.DateTime(timezone=True), nullable=True),
        sa.Column("id", sa.UUID(), server_default=sa.text("gen_random_uuid()"), nullable=False),
        sa.Column("created_at", sa.DateTime(timezone=True), server_default=sa.text("now()"), nullable=False),
        sa.Column("updated_at", sa.DateTime(timezone=True), server_default=sa.text("now()"), nullable=False),
        sa.PrimaryKeyConstraint("id"),
    )
    op.create_index(op.f("ix_taunt_job_created_at"), "taunt_job", ["created_at"], unique=False)
    op.create_index("ix_taunt_job_status", "taunt_job", ["status"], unique=False)
    op.create_index("ix_taunt_job_world", "taunt_job", ["world"], unique=False)
    op.create_index(
        "uq_taunt_job_actor_unarmed",
        "taunt_job",
        ["actor"],
        unique=True,
        postgresql_where=sa.text("rearmed_at IS NULL"),
    )

    op.add_column("model_call", sa.Column("taunt_job_id", sa.UUID(), nullable=True))
    op.create_foreign_key(
        "fk_model_call_taunt_job_id",
        "model_call",
        "taunt_job",
        ["taunt_job_id"],
        ["id"],
        ondelete="CASCADE",
    )
    op.create_index("ix_model_call_taunt_job_id", "model_call", ["taunt_job_id"], unique=False)
    op.drop_constraint("ck_model_call_exactly_one_job_ref", "model_call", type_="check")
    op.create_check_constraint(
        "ck_model_call_exactly_one_job_ref",
        "model_call",
        "num_nonnulls(job_id, mining_job_id, backfill_job_id, conversation_turn_id, taunt_job_id) = 1",
    )


def downgrade() -> None:
    # A taunt's model-call rows have no predecessor FK to move to, so they are
    # deleted before the four-reference CHECK returns, for the reason
    # c2d7f6a1e904's downgrade deletes the conversation rows.
    op.drop_constraint("ck_model_call_exactly_one_job_ref", "model_call", type_="check")
    op.execute(sa.text("DELETE FROM model_call WHERE taunt_job_id IS NOT NULL"))
    op.create_check_constraint(
        "ck_model_call_exactly_one_job_ref",
        "model_call",
        "num_nonnulls(job_id, mining_job_id, backfill_job_id, conversation_turn_id) = 1",
    )
    op.drop_index("ix_model_call_taunt_job_id", table_name="model_call")
    op.drop_constraint("fk_model_call_taunt_job_id", "model_call", type_="foreignkey")
    op.drop_column("model_call", "taunt_job_id")
    op.drop_index("uq_taunt_job_actor_unarmed", table_name="taunt_job", postgresql_where=sa.text("rearmed_at IS NULL"))
    op.drop_index("ix_taunt_job_world", table_name="taunt_job")
    op.drop_index("ix_taunt_job_status", table_name="taunt_job")
    op.drop_index(op.f("ix_taunt_job_created_at"), table_name="taunt_job")
    op.drop_table("taunt_job")
