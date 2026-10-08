"""add generation_job table

RFC 0010 S3 (#528). ``generation_job`` is the one table every kind of
post-generation text is driven through -- a persona's live line first, and
RFC 0010 A3, A4 and A5 after it -- shaped like ``backfill_job`` and driven by
the same claim/terminal compare-and-swap. ``kind`` is a non-native enum with
an explicit width of 32, so a later kind adds a member and a handler and never
a widening migration (``c2d7f6a1e904`` is that migration for
``model_call.kind``). ``(world, rotation, kind, subject)`` is unique: it is the
``ON CONFLICT DO NOTHING`` target that lets only a floor's winning insert
enqueue.

``model_call`` gains a sixth provenance column, ``generation_job_id``, and the
exactly-one CHECK is rewritten to count it. ``persona`` is seven characters, so
``model_call.kind`` (twelve since ``c2d7f6a1e904``) needs nothing.

Deploy order: migrate, then route traffic. Code from before this revision
never reads ``generation_job``, and the persona jobs are off in ``recorded``
mode, so rolling the code back needs no downgrade. The ``ADD CONSTRAINT ...
CHECK`` on ``model_call`` scans the table under an ACCESS EXCLUSIVE lock, as
``8cc7bcec5e3f`` did; migrating before routing traffic covers it.

Revision ID: e3a7b95d1c60
Revises: c6b8e1a29f47
Create Date: 2026-10-07

"""

from collections.abc import Sequence

import sqlalchemy as sa
from alembic import op
from sqlalchemy.dialects import postgresql

revision = "e3a7b95d1c60"
down_revision = "c6b8e1a29f47"
branch_labels: str | Sequence[str] | None = None
depends_on: str | Sequence[str] | None = None

# models/generation_job.py's non-native enum, at its explicit width.
_KIND = sa.Enum("persona", name="generation_job_kind", native_enum=False, length=32)

# Every JobStatus value, as models/generation_job.py's non-native enum declares
# them, so the materialized VARCHAR is the width autogenerate expects.
_STATUS = sa.Enum(
    "queued",
    "running",
    "granted",
    "rejected",
    "failed",
    "offered",
    "declined",
    name="generation_job_status",
    native_enum=False,
)

_FIVE_REFS = "num_nonnulls(job_id, mining_job_id, backfill_job_id, conversation_turn_id, taunt_job_id) = 1"
_SIX_REFS = (
    "num_nonnulls(job_id, mining_job_id, backfill_job_id, conversation_turn_id, taunt_job_id, generation_job_id) = 1"
)


def upgrade() -> None:
    op.create_table(
        "generation_job",
        sa.Column("kind", _KIND, nullable=False),
        sa.Column("world", sa.String(), nullable=False),
        sa.Column("rotation", sa.Integer(), server_default="0", nullable=False),
        sa.Column("floor", sa.Integer(), nullable=True),
        sa.Column("subject", sa.String(), nullable=False),
        sa.Column("status", _STATUS, nullable=False),
        sa.Column("attempts", sa.Integer(), nullable=False),
        sa.Column("prompt_hash", sa.String(), nullable=True),
        sa.Column("response_json", postgresql.JSONB(astext_type=sa.Text()), nullable=True),
        sa.Column("error", sa.String(), nullable=True),
        sa.Column("text", sa.Text(), nullable=True),
        sa.Column("id", sa.UUID(), server_default=sa.text("gen_random_uuid()"), nullable=False),
        sa.Column("created_at", sa.DateTime(timezone=True), server_default=sa.text("now()"), nullable=False),
        sa.Column("updated_at", sa.DateTime(timezone=True), server_default=sa.text("now()"), nullable=False),
        sa.PrimaryKeyConstraint("id"),
        sa.UniqueConstraint(
            "world", "rotation", "kind", "subject", name="uq_generation_job_world_rotation_kind_subject"
        ),
    )
    op.create_index(op.f("ix_generation_job_created_at"), "generation_job", ["created_at"], unique=False)
    op.create_index("ix_generation_job_status", "generation_job", ["status"], unique=False)
    op.create_index("ix_generation_job_world", "generation_job", ["world"], unique=False)

    op.add_column("model_call", sa.Column("generation_job_id", sa.UUID(), nullable=True))
    op.create_foreign_key(
        "fk_model_call_generation_job_id",
        "model_call",
        "generation_job",
        ["generation_job_id"],
        ["id"],
        ondelete="CASCADE",
    )
    op.create_index("ix_model_call_generation_job_id", "model_call", ["generation_job_id"], unique=False)
    op.drop_constraint("ck_model_call_exactly_one_job_ref", "model_call", type_="check")
    op.create_check_constraint("ck_model_call_exactly_one_job_ref", "model_call", _SIX_REFS)


def downgrade() -> None:
    """Drop ``generation_job`` and ``model_call.generation_job_id``.

    A generation job's model-call rows have no predecessor FK to move to, so
    they are deleted before the five-reference CHECK returns, as
    ``8cc7bcec5e3f``'s downgrade deletes the taunt rows. Persona text a job
    already rewrote into a stored floor document stays in that document, and
    the deleted ``model_call`` rows were the only provenance for it.
    """
    op.drop_constraint("ck_model_call_exactly_one_job_ref", "model_call", type_="check")
    op.execute(sa.text("DELETE FROM model_call WHERE generation_job_id IS NOT NULL"))
    op.create_check_constraint("ck_model_call_exactly_one_job_ref", "model_call", _FIVE_REFS)
    op.drop_index("ix_model_call_generation_job_id", table_name="model_call")
    op.drop_constraint("fk_model_call_generation_job_id", "model_call", type_="foreignkey")
    op.drop_column("model_call", "generation_job_id")
    op.drop_index("ix_generation_job_world", table_name="generation_job")
    op.drop_index("ix_generation_job_status", table_name="generation_job")
    op.drop_index(op.f("ix_generation_job_created_at"), table_name="generation_job")
    op.drop_table("generation_job")
