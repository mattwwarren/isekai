"""add world_record lost

RFC 0019 A2 (#1095). ``world_record`` gains one nullable Text column,
``lost``: the lost persona's descriptor for the world's newest turn, stored as
JSON ``{"rotation": N, "floor": F, "name": ..., "facts": K}``
(``floors.lost.dump_lost``) and written by the death close's turn with a
compare-and-set on the rotation (``floors.turn._settle_lost``), as ``moves``
is. ``NULL`` means no lost persona, which is every existing row, so there is
no data step.

Deploy order: a hard cutover -- migrate, then route traffic. The ORM selects
every mapped column, so code from this revision on cannot read a
``world_record`` row from a database without the column. Rolling the code back
needs no downgrade: older code never reads ``lost``. A downgrade drops the
column and the stored descriptor with it; a floor already generated with her
keeps her (stored floors are never edited).

Revision ID: e9c4a7b2d815
Revises: d7a2f5c1e946
Create Date: 2026-11-14

"""

from collections.abc import Sequence

import sqlalchemy as sa
from alembic import op

revision = "e9c4a7b2d815"
down_revision = "d7a2f5c1e946"
branch_labels: str | Sequence[str] | None = None
depends_on: str | Sequence[str] | None = None


def upgrade() -> None:
    op.add_column("world_record", sa.Column("lost", sa.Text(), nullable=True))


def downgrade() -> None:
    op.drop_column("world_record", "lost")
