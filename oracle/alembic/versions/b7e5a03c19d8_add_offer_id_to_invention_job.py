"""add offer_id to invention_job

Revision ID: b7e5a03c19d8
Revises: c2d7f6a1e904
Create Date: 2026-09-13

The two new ``JobStatus`` values (``offered``, ``declined``) need no DDL of
their own: ``invention_job.status`` is a non-native enum with no CHECK
constraint, materialized as VARCHAR(8), and ``declined`` is exactly eight
characters. Only the new column and its index are schema.
"""

from collections.abc import Sequence

import sqlalchemy as sa
import sqlmodel
from alembic import op

revision = "b7e5a03c19d8"
down_revision = "c2d7f6a1e904"
branch_labels: str | Sequence[str] | None = None
depends_on: str | Sequence[str] | None = None


def upgrade() -> None:
    op.add_column(
        "invention_job",
        sa.Column("offer_id", sqlmodel.sql.sqltypes.AutoString(), nullable=True),  # type: ignore[attr-defined]
    )
    op.create_index("ix_invention_job_offer_id", "invention_job", ["offer_id"], unique=False)


def downgrade() -> None:
    op.drop_index("ix_invention_job_offer_id", table_name="invention_job")
    op.drop_column("invention_job", "offer_id")
