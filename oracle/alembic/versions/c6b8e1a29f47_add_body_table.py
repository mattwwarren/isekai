"""add body table

RFC 0011 (proposed) A1 (#545). A player's body: one row per ``(actor,
ordinal)``, at most one of them open per actor (the partial unique index
``uq_body_actor_open`` on ``actor WHERE ended_at IS NULL``), with ``slots``
(at least one) and ``bested_bravest_at``, the unlock RFC 0011 A2 reads.

No data step and no env var: rows are lazy. An actor's ordinal 0 is created by
the first read after this revision, never by this migration, so no existing row
in any table is touched and ``bested_bravest_at`` starts null everywhere.

Deploy order: migrate, then route traffic. A hard cutover is not needed: code
from before this revision never reads ``body``, so rolling the code back needs
no downgrade; code from after it needs the table.

Revision ID: c6b8e1a29f47
Revises: a4d09e6b51c7
Create Date: 2026-10-06

"""

from collections.abc import Sequence

import sqlalchemy as sa
from alembic import op

revision = "c6b8e1a29f47"
down_revision = "a4d09e6b51c7"
branch_labels: str | Sequence[str] | None = None
depends_on: str | Sequence[str] | None = None


def upgrade() -> None:
    op.create_table(
        "body",
        sa.Column("actor", sa.String(), nullable=False),
        sa.Column("ordinal", sa.Integer(), nullable=False),
        sa.Column("slots", sa.Integer(), server_default="1", nullable=False),
        sa.Column("started_at", sa.DateTime(timezone=True), server_default=sa.text("now()"), nullable=False),
        sa.Column("ended_at", sa.DateTime(timezone=True), nullable=True),
        sa.Column("bested_bravest_at", sa.DateTime(timezone=True), nullable=True),
        sa.PrimaryKeyConstraint("actor", "ordinal"),
        sa.CheckConstraint("ordinal >= 0", name="ck_body_ordinal_non_negative"),
        sa.CheckConstraint("slots >= 1", name="ck_body_slots_at_least_one"),
    )
    op.create_index(
        "uq_body_actor_open",
        "body",
        ["actor"],
        unique=True,
        postgresql_where=sa.text("ended_at IS NULL"),
    )


def downgrade() -> None:
    """Drop ``body``: every body, every slot and every ``bested_bravest_at`` goes with it.

    Every actor reads as body zero again, unlocked (no slot was bought before
    A2). Bravest claims written at ordinal 1 or higher stay in
    ``ingested_event``, inert; after a re-upgrade they re-match once a body
    reaches that ordinal again, the same id-reuse hazard ``a4d09e6b51c7``'s
    downgrade names. Claims at ordinal 0 are the keys from before this
    revision and are unaffected.
    """
    op.drop_index("uq_body_actor_open", table_name="body", postgresql_where=sa.text("ended_at IS NULL"))
    op.drop_table("body")
