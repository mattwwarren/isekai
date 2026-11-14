"""add run.skill_xp

RFC 0017 A2 (#1062; proposal D-SKILLXP, not yet in ARCHITECTURE.md). Skill XP
fills from new patterns: each body's skill XP in its open run, its next offer's
ordinal and the best score it has banked per motif, keyed by actor, in one
JSONB column on the run. It is run-owned, so it resets with the run, and it is
not in ``run.record``, whose size cap and game mirror it must not touch. No
foreign key: a ``KEY SHARE`` lock would collide with the fold's ``FOR UPDATE``.

Additive and metadata-only: one NOT NULL column with a constant server default
``{}``, so every existing run reads as having earned nothing. No backfill, no
env var. Deploy order is migrate, then route traffic: every ``select(Run)``
names the column, so a new-code replica on the old schema fails its first read
of a run, which is wider than the bank's first insert in ``c1b4a7e92d30``. The
downgrade drops the column and every stored skill XP with it; an older oracle
ignores the column, so running one against the upgraded schema is safe.

Revision ID: e4a9c2f81b36
Revises: c1b4a7e92d30
Create Date: 2026-11-14

"""

from collections.abc import Sequence

import sqlalchemy as sa
from alembic import op
from sqlalchemy.dialects import postgresql

revision = "e4a9c2f81b36"
down_revision = "c1b4a7e92d30"
branch_labels: str | Sequence[str] | None = None
depends_on: str | Sequence[str] | None = None


def upgrade() -> None:
    op.add_column(
        "run",
        sa.Column("skill_xp", postgresql.JSONB(astext_type=sa.Text()), server_default="{}", nullable=False),
    )


def downgrade() -> None:
    op.drop_column("run", "skill_xp")
