"""Model imports for SQLModel metadata discovery.

Alembic autogenerate uses SQLModel.metadata. Importing this module registers all
table models by importing their modules, so keep new models listed here.
"""

from isekai_oracle.models.activity_log import ActivityLog, ActivityLogArchive
from isekai_oracle.models.document import Document
from isekai_oracle.models.membership import Membership
from isekai_oracle.models.organization import Organization
from isekai_oracle.models.user import User

__all__ = [
    "ActivityLog",
    "ActivityLogArchive",
    "Document",
    "Membership",
    "Organization",
    "User",
]
