"""add skill_pair_count and invention_job.second_parent_skill_id

RFC 0015 A5 (proposal D-FUSE). A level-up may offer two held skills for a
fusion once an event has paired them enough times, so each pair's count needs a
home: ``skill_pair_count``, one row per unordered pair of one actor's skills in
canonical elder-first order. A fusion is an invention job with two parents, so
``invention_job`` gains the younger parent's id; ``parent_skill_id`` stays the
elder, and the job's kind is still derived from it.

Both are additive and need no backfill: no skill has been paired yet, and no
job has had two parents.

Revision ID: a3f7d1c8e502
Revises: d8a2f4c6b150
Create Date: 2026-11-12

"""

from collections.abc import Sequence

import sqlalchemy as sa
import sqlmodel.sql.sqltypes
from alembic import op

revision = "a3f7d1c8e502"
down_revision = "d8a2f4c6b150"
branch_labels: str | Sequence[str] | None = None
depends_on: str | Sequence[str] | None = None


def upgrade() -> None:
    op.create_table(
        "skill_pair_count",
        sa.Column("actor", sqlmodel.sql.sqltypes.AutoString(), nullable=False),
        sa.Column("elder_id", sqlmodel.sql.sqltypes.AutoString(), nullable=False),
        sa.Column("younger_id", sqlmodel.sql.sqltypes.AutoString(), nullable=False),
        sa.Column("count", sa.Integer(), nullable=False),
        sa.PrimaryKeyConstraint("actor", "elder_id", "younger_id"),
    )
    op.add_column(
        "invention_job",
        sa.Column("second_parent_skill_id", sqlmodel.sql.sqltypes.AutoString(), nullable=True),
    )


def downgrade() -> None:
    op.drop_column("invention_job", "second_parent_skill_id")
    op.drop_table("skill_pair_count")
