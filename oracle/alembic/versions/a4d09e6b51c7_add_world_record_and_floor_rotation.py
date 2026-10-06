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
from sqlalchemy.dialects import postgresql

revision = "a4d09e6b51c7"
down_revision = "f17aa916b7e2"
branch_labels: str | Sequence[str] | None = None
depends_on: str | Sequence[str] | None = None


def upgrade() -> None:
    op.add_column("floor_record", sa.Column("rotation", sa.Integer(), server_default="0", nullable=False))
    op.drop_constraint("uq_floor_record_world_floor", "floor_record", type_="unique")
    op.create_unique_constraint("uq_floor_record_world_rotation_floor", "floor_record", ["world", "rotation", "floor"])
    bind = op.get_bind()
    inspector = sa.inspect(bind)
    if not inspector.has_table("world_record"):
        op.create_table(
            "world_record",
            sa.Column("world", sa.String(), nullable=False),
            sa.Column("rotation", sa.Integer(), server_default="0", nullable=False),
            sa.Column("turning", sa.Boolean(), server_default=sa.false(), nullable=False),
            sa.Column("account", sa.Text(), nullable=True),
            sa.PrimaryKeyConstraint("world"),
        )
    if not inspector.has_table("world_transition"):
        op.create_table(
            "world_transition",
            sa.Column(
                "id",
                postgresql.UUID(as_uuid=True),
                server_default=sa.text("gen_random_uuid()"),
                nullable=False,
            ),
            sa.Column("world", sa.String(), nullable=False),
            sa.Column("previous_rotation", sa.Integer(), nullable=False),
            sa.Column("rotation", sa.Integer(), nullable=False),
            sa.Column("source", sa.String(), nullable=False),
            sa.Column("run_id", sa.String(), nullable=True),
            sa.Column("operator", sa.String(), nullable=True),
            sa.Column("reset_reason", sa.String(), nullable=True),
            sa.Column("occurred_at", sa.DateTime(timezone=True), server_default=sa.text("now()"), nullable=False),
            sa.PrimaryKeyConstraint("id"),
        )
    if not inspector.has_table("floor_record_rotation_downgrade_archive"):
        op.create_table(
            "floor_record_rotation_downgrade_archive",
            sa.Column("id", postgresql.UUID(as_uuid=True), nullable=False),
            sa.Column("world", sa.String(), nullable=False),
            sa.Column("rotation", sa.Integer(), nullable=False),
            sa.Column("floor", sa.Integer(), nullable=False),
            sa.Column("seed", sa.Integer(), nullable=False),
            sa.Column("document", postgresql.JSONB(astext_type=sa.Text()), nullable=False),
            sa.Column("created_at", sa.DateTime(timezone=True), nullable=False),
            sa.Column("updated_at", sa.DateTime(timezone=True), nullable=False),
            sa.Column("archived_at", sa.DateTime(timezone=True), server_default=sa.text("now()"), nullable=False),
            sa.Column("affected_count", sa.Integer(), nullable=False),
            sa.PrimaryKeyConstraint("id"),
        )


def downgrade() -> None:
    """Drop ``world_record`` and archive every rotated floor before deletion.

    The old ``(world, floor)`` unique key cannot hold two rotations of one floor,
    so every turned floor is copied to the durable archive table with its
    affected-world count before it is deleted; rotation 0's rows survive
    untouched. The archived rows can be exported or restored before a future
    re-upgrade. This is also the hazard: conversation history, backfill jobs and
    run records keyed on ``persona:r1:...`` ids survive this downgrade, and after
    a re-upgrade and a turn the same ids are minted again and the old history
    reattaches to them -- the same id reuse as ``floors.turn --reset``.
    """
    op.execute(
        sa.text(
            """
            INSERT INTO floor_record_rotation_downgrade_archive
                (id, world, rotation, floor, seed, document, created_at, updated_at, affected_count)
            SELECT id, world, rotation, floor, seed, document, created_at, updated_at,
                   count(*) OVER (PARTITION BY world)
            FROM floor_record
            WHERE rotation > 0
            ON CONFLICT (id) DO NOTHING
            """
        )
    )
    op.drop_table("world_record")
    op.execute("DELETE FROM floor_record WHERE rotation > 0")
    op.drop_constraint("uq_floor_record_world_rotation_floor", "floor_record", type_="unique")
    op.drop_column("floor_record", "rotation")
    op.create_unique_constraint("uq_floor_record_world_floor", "floor_record", ["world", "floor"])
