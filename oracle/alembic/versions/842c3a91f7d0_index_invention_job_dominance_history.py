"""index invention_job dominance history (#930)

The dominant-skip query reads the latest verdicts for a motif and difficulty
tier (#931). Put both keys before the timestamp so each lookup can stop at
its limit without walking verdicts from other tiers. The tier expression
matches models.invention_job.DOMINANCE_TIER_SQL, including the legacy default.

The transactional index build takes a SHARE lock, blocking writes during
the build. A five-second lock timeout bounds the wait for that lock.

Revision ID: 842c3a91f7d0
Revises: c5e7a1d93b40
Create Date: 2026-12-03
"""

from collections.abc import Sequence

import sqlalchemy as sa
from alembic import op

revision = "842c3a91f7d0"
down_revision = "c5e7a1d93b40"
branch_labels: str | Sequence[str] | None = None
depends_on: str | Sequence[str] | None = None

INDEX_NAME = "ix_invention_job_dominance_history"


def upgrade() -> None:
    op.execute("SET LOCAL lock_timeout = '5s'")
    op.create_index(
        INDEX_NAME,
        "invention_job",
        [
            "motif_id",
            sa.text("COALESCE((crossing_json ->> 'difficulty_tier'::text)::integer, 1)"),
            sa.text("created_at DESC"),
        ],
        postgresql_where=sa.text(
            "balance_code IS NOT NULL AND parent_skill_id IS NULL AND teacher_persona_id IS NULL"
        ),
    )


def downgrade() -> None:
    op.drop_index(INDEX_NAME, table_name="invention_job")
