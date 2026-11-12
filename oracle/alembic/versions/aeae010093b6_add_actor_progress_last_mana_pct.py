"""add actor_progress last_mana_pct

Revision ID: aeae010093b6
Revises: d8a2f4c6b150
Create Date: 2026-11-12 06:58:02.850618

"""

import sqlalchemy as sa
import sqlmodel
from alembic import op
from sqlalchemy.dialects import postgresql

# revision identifiers, used by Alembic.
revision = "aeae010093b6"
down_revision = "d8a2f4c6b150"
branch_labels = None
depends_on = None


def upgrade() -> None:
    # Nullable, no backfill: an actor's next credited event records the
    # snapshot and credits nothing, as d91c4a70e8b2 did for last_hp_pct.
    # Runs over the whole single-tenant database by design.
    op.add_column("actor_progress", sa.Column("last_mana_pct", sa.Float(), nullable=True))


def downgrade() -> None:
    op.drop_column("actor_progress", "last_mana_pct")
