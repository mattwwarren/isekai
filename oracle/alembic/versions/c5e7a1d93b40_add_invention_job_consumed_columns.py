"""add invention_job consumed columns

RFC 0017 A5 (#1065). A bravest's banked rite is an ``invention_job`` row that
no offer owns; it is consumed once, at the resolution of an offer that showed
it, by one guarded ``UPDATE ... WHERE consumed_at IS NULL``
(``services.rite_bank_service.consume``). These three nullable columns are
that consume's durable record: ``consumed_by_offer`` (which offer),
``consumed_at`` (when) and ``consumed_reason`` (``picked``, ``declined`` or
``body_ended``). Additive and nullable with no backfill: ``NULL`` means never
consumed, which is every existing row.

Deploy order: a hard cutover -- migrate, then route traffic. The ORM selects
every mapped column, so code from this revision on cannot read an
``invention_job`` row from a database without the columns. Rolling the code
back needs no downgrade: older code never reads them. A downgrade drops the
columns and the audit they hold.

Revision ID: c5e7a1d93b40
Revises: e9c4a7b2d815
Create Date: 2026-11-15

"""

from collections.abc import Sequence

import sqlalchemy as sa
import sqlmodel.sql.sqltypes
from alembic import op

revision = "c5e7a1d93b40"
down_revision = "e9c4a7b2d815"
branch_labels: str | Sequence[str] | None = None
depends_on: str | Sequence[str] | None = None


def upgrade() -> None:
    op.add_column("invention_job", sa.Column("consumed_by_offer", sqlmodel.sql.sqltypes.AutoString(), nullable=True))
    op.add_column("invention_job", sa.Column("consumed_at", sa.DateTime(timezone=True), nullable=True))
    op.add_column("invention_job", sa.Column("consumed_reason", sqlmodel.sql.sqltypes.AutoString(), nullable=True))
    op.create_index(
        "ix_invention_job_actor_consumed_by_offer", "invention_job", ["actor", "consumed_by_offer"], unique=False
    )


def downgrade() -> None:
    op.drop_index("ix_invention_job_actor_consumed_by_offer", table_name="invention_job")
    op.drop_column("invention_job", "consumed_reason")
    op.drop_column("invention_job", "consumed_at")
    op.drop_column("invention_job", "consumed_by_offer")
