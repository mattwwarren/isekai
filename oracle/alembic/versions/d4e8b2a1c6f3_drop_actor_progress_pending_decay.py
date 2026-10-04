"""drop actor_progress.pending_decay

#340. RFC 0007 A2 (#319) retired every reader and writer of
``actor_progress.pending_decay``: a death's vital decay is computed straight off
the floor now, and nothing has written the column since, so every row holds its
server default of 0. Dropping it loses nothing.

The downgrade restores the column's shape, not data: ``NOT NULL`` with a server
default of 0, exactly as ``b7e2145c9d38`` added it, so it succeeds over a
populated table.

Revision ID: d4e8b2a1c6f3
Revises: c7a5d92e1f38
Create Date: 2026-10-04

"""

from collections.abc import Sequence

import sqlalchemy as sa
from alembic import op

revision = "d4e8b2a1c6f3"
down_revision = "c7a5d92e1f38"
branch_labels: str | Sequence[str] | None = None
depends_on: str | Sequence[str] | None = None

PENDING_DECAY_COLUMN = "pending_decay"


def upgrade() -> None:
    actor_progress = sa.table("actor_progress", sa.column(PENDING_DECAY_COLUMN))
    non_zero_values = (
        op.get_bind()
        .execute(
            sa.select(sa.func.count()).select_from(actor_progress).where(actor_progress.c[PENDING_DECAY_COLUMN] != 0)
        )
        .scalar_one()
    )
    if non_zero_values:
        error_message = f"Cannot drop {PENDING_DECAY_COLUMN}: non-zero values exist"
        raise RuntimeError(error_message)
    op.drop_column("actor_progress", PENDING_DECAY_COLUMN)


def downgrade() -> None:
    op.add_column("actor_progress", sa.Column(PENDING_DECAY_COLUMN, sa.Float(), server_default="0", nullable=False))
