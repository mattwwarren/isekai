"""add world_record moves

RFC 0010 A5 (#533). ``world_record`` gains one nullable Text column,
``moves``: the rotation grammar's moves for the world's newest turn, stored as
JSON ``{"rotation": N, "moves": [...]}`` and written by a compare-and-set on
the rotation (``floors.turn.apply_moves``), exactly as ``account`` is. ``NULL``
means no moves, which is every existing row, so there is no data step.

Deploy order: a hard cutover -- migrate, then route traffic. The ORM selects
every mapped column, so code from this revision on cannot read a
``world_record`` row from a database without the column. Rolling the code back
needs no downgrade: older code never reads ``moves``. A downgrade drops the
column and every stored move with it; each move's provenance survives in its
job's ``generation_job.response_json``.

Revision ID: b7d2e4f19a83
Revises: e3a7b95d1c60
Create Date: 2026-10-11

"""

from collections.abc import Sequence

import sqlalchemy as sa
from alembic import op

revision = "b7d2e4f19a83"
down_revision = "e3a7b95d1c60"
branch_labels: str | Sequence[str] | None = None
depends_on: str | Sequence[str] | None = None


def upgrade() -> None:
    op.add_column("world_record", sa.Column("moves", sa.Text(), nullable=True))


def downgrade() -> None:
    op.drop_column("world_record", "moves")
