"""add actor event window table

Revision ID: c4b1a92f7d30
Revises: 740501193bae
Create Date: 2026-09-06 10:12:33.481902

"""

import sqlalchemy as sa
import sqlmodel
from alembic import op
from sqlalchemy.dialects import postgresql

# revision identifiers, used by Alembic.
revision = "c4b1a92f7d30"
down_revision = "740501193bae"
branch_labels = None
depends_on = None


def upgrade() -> None:
    op.create_table(
        "actor_event_window",
        sa.Column("actor", sqlmodel.sql.sqltypes.AutoString(), nullable=False),  # type: ignore[attr-defined]
        sa.Column("events", postgresql.JSONB(astext_type=sa.Text()), server_default="[]", nullable=False),
        sa.Column("updated_at", sa.DateTime(timezone=True), server_default=sa.text("now()"), nullable=False),
        sa.PrimaryKeyConstraint("actor"),
    )


def downgrade() -> None:
    op.drop_table("actor_event_window")
