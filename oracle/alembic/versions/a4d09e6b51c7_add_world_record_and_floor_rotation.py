"""add world record and floor rotation

RFC 0010 A1 (#529). The wheel (D-WHEEL, proposed; ARCHITECTURE.md entry
pending #538): a ``world_record`` row per world holding its rotation, its
turning flag and its account, and ``floor_record`` keyed on
``(world, rotation, floor)`` instead of ``(world, floor)``, so a turn writes the
next rotation's floors beside the old ones and never edits a stored row.

No data step and no env var: every existing ``floor_record`` row lands at
rotation 0 through the column's server default, and a world with no
``world_record`` row reads as rotation 0 until its first turn creates one.

Deploy order: migrate, then route traffic, a hard cutover. Code from before this
revision cannot generate a floor against it (its ``ON CONFLICT (world, floor)``
names no unique constraint any more), and code from after it needs the new
column and table.

Revision ID: a4d09e6b51c7
Revises: f17aa916b7e2
Create Date: 2026-10-06

"""

from collections.abc import Sequence

import sqlalchemy as sa
from alembic import op

revision = "a4d09e6b51c7"
down_revision = "f17aa916b7e2"
branch_labels: str | Sequence[str] | None = None
depends_on: str | Sequence[str] | None = None


def upgrade() -> None:
    op.add_column("floor_record", sa.Column("rotation", sa.Integer(), server_default="0", nullable=False))
    op.drop_constraint("uq_floor_record_world_floor", "floor_record", type_="unique")
    op.create_unique_constraint("uq_floor_record_world_rotation_floor", "floor_record", ["world", "rotation", "floor"])
    op.create_table(
        "world_record",
        sa.Column("world", sa.String(), nullable=False),
        sa.Column("rotation", sa.Integer(), server_default="0", nullable=False),
        sa.Column("turning", sa.Boolean(), server_default=sa.false(), nullable=False),
        sa.Column("account", sa.Text(), nullable=True),
        sa.PrimaryKeyConstraint("world"),
    )


def downgrade() -> None:
    """Drop ``world_record`` and DELETE every ``floor_record`` row with ``rotation > 0``.

    The old ``(world, floor)`` unique key cannot hold two rotations of one floor,
    so every turned floor is deleted before it is restored; rotation 0's rows
    survive untouched. This is data loss, but regenerable: the seeds are
    deterministic, so a re-upgrade and a turn build the same rotation-1 floors
    again. That is also the hazard: conversation history, backfill jobs and run
    records keyed on ``persona:r1:...`` ids survive this downgrade, and after a
    re-upgrade and a turn the same ids are minted again and the old history
    reattaches to them -- the same id reuse as ``floors.turn --reset``.
    """
    op.drop_table("world_record")
    op.execute("DELETE FROM floor_record WHERE rotation > 0")
    op.drop_constraint("uq_floor_record_world_rotation_floor", "floor_record", type_="unique")
    op.drop_column("floor_record", "rotation")
    op.create_unique_constraint("uq_floor_record_world_floor", "floor_record", ["world", "floor"])
