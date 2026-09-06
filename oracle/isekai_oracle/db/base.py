"""Model imports for SQLModel metadata discovery.

Alembic autogenerate uses SQLModel.metadata. Importing this module registers all
table models by importing their modules, so keep new models listed here.
"""

from isekai_oracle.models.activity_log import ActivityLog, ActivityLogArchive
from isekai_oracle.models.document import Document
from isekai_oracle.models.ingested_event import IngestedEvent
from isekai_oracle.models.membership import Membership
from isekai_oracle.models.motif_tracker_state import MotifTrackerState
from isekai_oracle.models.organization import Organization
from isekai_oracle.models.user import User
from isekai_oracle.models.verb_proficiency import VerbProficiency

__all__ = [
    "ActivityLog",
    "ActivityLogArchive",
    "Document",
    "IngestedEvent",
    "Membership",
    "MotifTrackerState",
    "Organization",
    "User",
    "VerbProficiency",
]
