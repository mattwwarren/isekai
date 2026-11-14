"""add invention_job.stack_code, stack_delta, stack_size and stack_unmodeled

RFC 0016 A1 (proposal D-STACK). After an offer is ready, each delivered
candidate is fought with the strongest held skills a body could arm beside it,
and the verdict is recorded on its job row: the verdict code, the win-rate
delta, the stack's size and whether any member was unmodeled. Recorded only;
nothing reads them to refuse a candidate.

Additive and nullable with no backfill: no existing job was ever priced, and
NULL is exactly that.

Revision ID: 028b834324f9
Revises: a3f7d1c8e502
Create Date: 2026-11-13

"""

from collections.abc import Sequence

import sqlalchemy as sa
import sqlmodel.sql.sqltypes
from alembic import op

revision = "028b834324f9"
down_revision = "c1b4a7e92d30"
branch_labels: str | Sequence[str] | None = None
depends_on: str | Sequence[str] | None = None


def upgrade() -> None:
    op.add_column("invention_job", sa.Column("stack_code", sqlmodel.sql.sqltypes.AutoString(), nullable=True))
    op.add_column("invention_job", sa.Column("stack_delta", sa.Float(), nullable=True))
    op.add_column("invention_job", sa.Column("stack_size", sa.Integer(), nullable=True))
    op.add_column("invention_job", sa.Column("stack_unmodeled", sa.Boolean(), nullable=True))


def downgrade() -> None:
    op.drop_column("invention_job", "stack_unmodeled")
    op.drop_column("invention_job", "stack_size")
    op.drop_column("invention_job", "stack_delta")
    op.drop_column("invention_job", "stack_code")
