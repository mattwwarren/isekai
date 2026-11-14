"""Model imports for SQLModel metadata discovery.

Alembic autogenerate uses SQLModel.metadata. Importing this module registers all
table models by importing their modules, so keep new models listed here.
"""

from isekai_oracle.models.activity_log import ActivityLog, ActivityLogArchive
from isekai_oracle.models.actor_event_window import ActorEventWindow
from isekai_oracle.models.actor_mining_state import ActorMiningState
from isekai_oracle.models.actor_progress import ActorProgress
from isekai_oracle.models.backfill_job import BackfillJob
from isekai_oracle.models.body import Body
from isekai_oracle.models.conversation_turn import ConversationTurn
from isekai_oracle.models.crossing_bank import CrossingBank
from isekai_oracle.models.document import Document
from isekai_oracle.models.floor import FloorRecord
from isekai_oracle.models.generation_job import GenerationJob
from isekai_oracle.models.ingested_event import IngestedEvent
from isekai_oracle.models.invention_job import InventionJob
from isekai_oracle.models.membership import Membership
from isekai_oracle.models.mined_motif import MinedMotif
from isekai_oracle.models.mining_job import MiningJob
from isekai_oracle.models.model_call import ModelCall
from isekai_oracle.models.motif_tracker_state import MotifTrackerState
from isekai_oracle.models.motif_turns_migration_audit import MotifTurnsMigrationAudit
from isekai_oracle.models.organization import Organization
from isekai_oracle.models.placed_attribute import PlacedAttribute
from isekai_oracle.models.run import Run, RunTransition
from isekai_oracle.models.skill import GrantedSkill
from isekai_oracle.models.skill_migration_quarantine import SkillMigrationQuarantine
from isekai_oracle.models.skill_pair import SkillPairCount
from isekai_oracle.models.taunt_job import TauntJob
from isekai_oracle.models.user import User
from isekai_oracle.models.verb_proficiency import VerbProficiency
from isekai_oracle.models.vital_credit import VitalCredit
from isekai_oracle.models.world_record import WorldRecord

__all__ = [
    "ActivityLog",
    "ActivityLogArchive",
    "ActorEventWindow",
    "ActorMiningState",
    "ActorProgress",
    "BackfillJob",
    "Body",
    "ConversationTurn",
    "CrossingBank",
    "Document",
    "FloorRecord",
    "GenerationJob",
    "GrantedSkill",
    "IngestedEvent",
    "InventionJob",
    "Membership",
    "MinedMotif",
    "MiningJob",
    "ModelCall",
    "MotifTrackerState",
    "MotifTurnsMigrationAudit",
    "Organization",
    "PlacedAttribute",
    "Run",
    "RunTransition",
    "SkillMigrationQuarantine",
    "SkillPairCount",
    "TauntJob",
    "User",
    "VerbProficiency",
    "VitalCredit",
    "WorldRecord",
]
