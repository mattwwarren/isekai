"""add durable NPC conversation turns and their model-call provenance

Revision ID: c2d7f6a1e904
Revises: e8b4c1f70d92
Create Date: 2026-09-11

"""

from collections.abc import Sequence

import sqlalchemy as sa
from alembic import op

revision = "c2d7f6a1e904"
down_revision = "e8b4c1f70d92"
branch_labels: str | Sequence[str] | None = None
depends_on: str | Sequence[str] | None = None

_STATUS = sa.Enum("pending", "completed", "failed", name="conversation_turn_status", native_enum=False)
_MODEL_CALL_KIND_BEFORE_LENGTH = 9
_MODEL_CALL_KIND_LENGTH = 12


def upgrade() -> None:
    # The predecessor's longest kind was ``backfill`` (8 characters), so its
    # non-native enum was materialized as VARCHAR(9). ``conversation`` is the
    # first 12-character kind; widen the existing column before any new audit
    # row can use it.
    op.alter_column(
        "model_call",
        "kind",
        existing_type=sa.String(length=_MODEL_CALL_KIND_BEFORE_LENGTH),
        type_=sa.String(length=_MODEL_CALL_KIND_LENGTH),
        existing_nullable=False,
    )
    op.create_table(
        "conversation_turn",
        sa.Column("world", sa.String(), nullable=False),
        sa.Column("floor", sa.Integer(), nullable=False),
        sa.Column("actor", sa.String(), nullable=False),
        sa.Column("persona_id", sa.String(), nullable=False),
        sa.Column("player_message", sa.Text(), nullable=False),
        sa.Column("npc_response", sa.Text(), nullable=True),
        sa.Column("status", _STATUS, nullable=False),
        sa.Column("prompt_hash", sa.String(), nullable=True),
        sa.Column("attempts", sa.Integer(), nullable=False),
        sa.Column("error", sa.String(), nullable=True),
        sa.Column("id", sa.UUID(), server_default=sa.text("gen_random_uuid()"), nullable=False),
        sa.Column("created_at", sa.DateTime(timezone=True), server_default=sa.text("now()"), nullable=False),
        sa.Column("updated_at", sa.DateTime(timezone=True), server_default=sa.text("now()"), nullable=False),
        sa.PrimaryKeyConstraint("id"),
    )
    op.create_index(op.f("ix_conversation_turn_created_at"), "conversation_turn", ["created_at"], unique=False)
    op.create_index(
        "ix_conversation_turn_world_actor_persona",
        "conversation_turn",
        ["world", "actor", "persona_id"],
        unique=False,
    )

    op.add_column("model_call", sa.Column("conversation_turn_id", sa.UUID(), nullable=True))
    op.create_foreign_key(
        "fk_model_call_conversation_turn_id",
        "model_call",
        "conversation_turn",
        ["conversation_turn_id"],
        ["id"],
        ondelete="CASCADE",
    )
    op.create_index("ix_model_call_conversation_turn_id", "model_call", ["conversation_turn_id"], unique=False)
    op.drop_constraint("ck_model_call_exactly_one_job_ref", "model_call", type_="check")
    op.create_check_constraint(
        "ck_model_call_exactly_one_job_ref",
        "model_call",
        "num_nonnulls(job_id, mining_job_id, backfill_job_id, conversation_turn_id) = 1",
    )


def downgrade() -> None:
    # Conversation model-call rows have no predecessor FK to move them to. The
    # explicit delete makes the otherwise impossible three-reference CHECK
    # honest during a deliberate downgrade, rather than leaving invalid audit
    # rows behind to fail the next migration step.
    op.drop_constraint("ck_model_call_exactly_one_job_ref", "model_call", type_="check")
    op.execute(sa.text("DELETE FROM model_call WHERE conversation_turn_id IS NOT NULL"))
    op.alter_column(
        "model_call",
        "kind",
        existing_type=sa.String(length=_MODEL_CALL_KIND_LENGTH),
        type_=sa.String(length=_MODEL_CALL_KIND_BEFORE_LENGTH),
        existing_nullable=False,
    )
    op.create_check_constraint(
        "ck_model_call_exactly_one_job_ref",
        "model_call",
        "num_nonnulls(job_id, mining_job_id, backfill_job_id) = 1",
    )
    op.drop_index("ix_model_call_conversation_turn_id", table_name="model_call")
    op.drop_constraint("fk_model_call_conversation_turn_id", "model_call", type_="foreignkey")
    op.drop_column("model_call", "conversation_turn_id")
    op.drop_index("ix_conversation_turn_world_actor_persona", table_name="conversation_turn")
    op.drop_index(op.f("ix_conversation_turn_created_at"), table_name="conversation_turn")
    op.drop_table("conversation_turn")
