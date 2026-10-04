"""add skill progression columns

Adds A6's four columns: the ``use_count`` half of the skills proficiency pair,
the ``evolved_at`` at-most-once evolution gate, the actor's undistributed decay
debt, and the parent pointer that makes an invention job an evolution.

Every column is nullable or carries a server default, so the migration applies
to a populated table without a backfill: an existing skill has fired zero times
under the new accounting and has never evolved, which is exactly what the
defaults say.

Revision ID: b7e2145c9d38
Revises: f0a3c81b5d24
Create Date: 2026-09-06 18:40:00.000000

"""

import sqlalchemy as sa
import sqlmodel
from alembic import op

# revision identifiers, used by Alembic.
revision = "b7e2145c9d38"
down_revision = "f0a3c81b5d24"
branch_labels = None
depends_on = None


def upgrade() -> None:
    op.add_column("skills", sa.Column("use_count", sa.Float(), server_default="0", nullable=False))
    op.add_column("skills", sa.Column("evolved_at", sa.DateTime(timezone=True), nullable=True))
    op.add_column("actor_progress", sa.Column("pending_decay", sa.Float(), server_default="0", nullable=False))
    op.add_column(
        "invention_job",
        sa.Column("parent_skill_id", sqlmodel.sql.sqltypes.AutoString(), nullable=True),  # type: ignore[attr-defined]
    )


def downgrade() -> None:
    op.drop_column("invention_job", "parent_skill_id")
    op.drop_column("actor_progress", "pending_decay")
    op.drop_column("skills", "evolved_at")
    op.drop_column("skills", "use_count")
