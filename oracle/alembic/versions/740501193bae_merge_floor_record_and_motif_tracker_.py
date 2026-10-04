"""merge floor record and motif tracker heads

Revision ID: 740501193bae
Revises: a1f0c7b93e42, e3d4af71eec6
Create Date: 2026-09-05 22:50:47.379801

"""

import sqlalchemy as sa
import sqlmodel
from alembic import op
from sqlalchemy.dialects import postgresql

# revision identifiers, used by Alembic.
revision = "740501193bae"
down_revision = ("a1f0c7b93e42", "e3d4af71eec6")
branch_labels = None
depends_on = None


def upgrade() -> None:
    pass


def downgrade() -> None:
    pass
