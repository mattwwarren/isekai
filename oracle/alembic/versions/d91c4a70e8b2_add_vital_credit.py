"""add vital credit table and actor pool snapshots

A2's persistence: one ``vital_credit`` row per ``(actor, kind)``, and the two
nullable snapshot columns ``actor_progress`` needs to read a pool *movement*
off successive events rather than a single reading.

Both new columns are nullable with no backfill, and mean it: an actor whose
history predates this migration has no prior reading, so its next credited
event records a snapshot and credits nothing, exactly as a first-ever event
does.

The ``vital_kind`` enum is non-native and carries the contract's own lowercase
values, matching ``verb_proficiency.verb`` -- the autogenerator compares the
resulting VARCHAR shape but never the values, so the values are written here by
hand.

Revision ID: d91c4a70e8b2
Revises: b7e5a03c19d8
Create Date: 2026-09-15 09:30:00.000000

"""

import sqlalchemy as sa
import sqlmodel
from alembic import op

# revision identifiers, used by Alembic.
revision = "d91c4a70e8b2"
down_revision = "b7e5a03c19d8"
branch_labels = None
depends_on = None


def upgrade() -> None:
    op.create_table(
        "vital_credit",
        sa.Column("actor", sqlmodel.sql.sqltypes.AutoString(), nullable=False),
        sa.Column(
            "kind",
            sa.Enum("vitality", "resolve", name="vital_kind", native_enum=False),
            nullable=False,
        ),
        sa.Column("use_count", sa.Float(), nullable=False),
        sa.Column("proficiency", sa.Float(), nullable=False),
        sa.Column("id", sa.UUID(), server_default=sa.text("gen_random_uuid()"), nullable=False),
        sa.Column("created_at", sa.DateTime(timezone=True), server_default=sa.text("now()"), nullable=False),
        sa.Column("updated_at", sa.DateTime(timezone=True), server_default=sa.text("now()"), nullable=False),
        sa.PrimaryKeyConstraint("id"),
        sa.UniqueConstraint("actor", "kind", name="uq_vital_credit_actor_kind"),
    )
    op.create_index("ix_vital_credit_actor", "vital_credit", ["actor"], unique=False)
    op.create_index(op.f("ix_vital_credit_created_at"), "vital_credit", ["created_at"], unique=False)
    op.add_column("actor_progress", sa.Column("last_hp_pct", sa.Float(), nullable=True))
    op.add_column("actor_progress", sa.Column("last_target_will_pct", sa.Float(), nullable=True))


def downgrade() -> None:
    op.drop_column("actor_progress", "last_target_will_pct")
    op.drop_column("actor_progress", "last_hp_pct")
    op.drop_index(op.f("ix_vital_credit_created_at"), table_name="vital_credit")
    op.drop_index("ix_vital_credit_actor", table_name="vital_credit")
    op.drop_table("vital_credit")
