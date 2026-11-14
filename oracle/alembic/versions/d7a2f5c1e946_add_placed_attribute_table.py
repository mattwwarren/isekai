"""add placed_attribute table

RFC 0017 A3 (#1063; D-PLACED, a proposal, not yet in ARCHITECTURE.md). The
placed attribute layer: one row per (actor, body ordinal, attribute), the
points a player spent on that attribute and this life's accounting for its
unspent balance. The first accepted placement writes all six rows of a body.

Additive: a new table, no backfill, no data pass, no env var. Deploy order is
migrate, then route traffic. A new-code replica reads this table on every
growth refresh, every hello snapshot and every player death, so it fails all
three until the migration runs, not only on a placement.

Revision ID: d7a2f5c1e946
Revises: c1b4a7e92d30
Create Date: 2026-11-14

"""

from collections.abc import Sequence

import sqlalchemy as sa
import sqlmodel.sql.sqltypes
from alembic import op

revision = "d7a2f5c1e946"
down_revision = "c1b4a7e92d30"
branch_labels: str | Sequence[str] | None = None
depends_on: str | Sequence[str] | None = None


def upgrade() -> None:
    op.create_table(
        "placed_attribute",
        sa.Column("actor", sqlmodel.sql.sqltypes.AutoString(), nullable=False),
        sa.Column("body_ordinal", sa.Integer(), nullable=False),
        sa.Column("attribute", sqlmodel.sql.sqltypes.AutoString(), nullable=False),
        sa.Column("points", sa.Integer(), server_default="0", nullable=False),
        sa.Column("life_spent", sa.Integer(), server_default="0", nullable=False),
        sa.Column("life_ordinal", sa.Integer(), server_default="0", nullable=False),
        sa.PrimaryKeyConstraint("actor", "body_ordinal", "attribute"),
        sa.CheckConstraint("body_ordinal >= 0", name="ck_placed_attribute_body_ordinal_non_negative"),
        sa.CheckConstraint("points >= 0", name="ck_placed_attribute_points_non_negative"),
        sa.CheckConstraint("life_spent >= 0", name="ck_placed_attribute_life_spent_non_negative"),
        sa.CheckConstraint("life_ordinal >= 0", name="ck_placed_attribute_life_ordinal_non_negative"),
    )


def downgrade() -> None:
    """Drop ``placed_attribute``: every body's placed layer goes with it.

    Every body then reads as having no placed layer, and ``placement`` replay
    claims stay in ``ingested_event``, inert: a resent frame after a
    re-upgrade is a duplicate and applies nothing.
    """
    op.drop_table("placed_attribute")
