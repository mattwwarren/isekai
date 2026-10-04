"""merge model_call and C4 heads

Revision ID: 30d902b74ba8
Revises: 79deb2178167, c81f4d23a6b7
Create Date: 2026-09-07 04:58:26.131751

"""

import sqlalchemy as sa
import sqlmodel
from alembic import op
from sqlalchemy.dialects import postgresql

# revision identifiers, used by Alembic.
revision = "30d902b74ba8"
down_revision = ("79deb2178167", "c81f4d23a6b7")
branch_labels = None
depends_on = None


def upgrade() -> None:
    pass


def downgrade() -> None:
    pass
