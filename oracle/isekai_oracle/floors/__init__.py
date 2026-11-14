"""Floor generation: a seeded room graph, roster, personas, rumors, and a boss.

The live oracle produces floor N+1 while the player is on floor N. Godot only
instantiates what arrives on that path; its offline sandbox has a deliberately
small deterministic mirror so local mechanic tuning can continue without the
service (RFC 0001 D-FLOOR).
"""

from isekai_oracle.floors.curves import (
    boss_hp_max,
    boss_telegraph_tier,
    boss_will_max,
    chamber_count,
    effective_chamber_count,
    extra_edges,
    heal_on_kill,
    hostile_hp_max,
    hostile_strike_power,
    hostile_telegraph_tier,
    hostiles_per_room,
    is_boss_floor,
    is_fodder_floor,
    is_miniboss_floor,
    is_test_floor,
    persona_count,
    persona_hp_max,
    persona_will_max,
    pool_on_defeat,
    rumor_count,
    telegraph_tier,
)
from isekai_oracle.floors.document import build_floor_document
from isekai_oracle.floors.document_migration import migrate_all_floor_documents
from isekai_oracle.floors.events import generate_events
from isekai_oracle.floors.fill import FloorMigrationRequiredError, read_floor
from isekai_oracle.floors.keyed_rng import keyed_random
from isekai_oracle.floors.layout import Layout, generate_layout, room_size
from isekai_oracle.floors.persona_source import PersonaFlavor, PersonaSource, RecordedPersonaSource
from isekai_oracle.floors.personas import generate_personas, persona_disposition
from isekai_oracle.floors.roster import boss_identity, generate_roster
from isekai_oracle.floors.rumors import assign_persona_rumors, generate_rumor_pool
from isekai_oracle.floors.service import (
    generate_floor,
    on_floor_entered,
    seed_for_rotation,
    seed_for_world,
)

__all__ = [
    "FloorMigrationRequiredError",
    "Layout",
    "PersonaFlavor",
    "PersonaSource",
    "RecordedPersonaSource",
    "assign_persona_rumors",
    "boss_hp_max",
    "boss_identity",
    "boss_telegraph_tier",
    "boss_will_max",
    "build_floor_document",
    "chamber_count",
    "effective_chamber_count",
    "extra_edges",
    "generate_events",
    "generate_floor",
    "generate_layout",
    "generate_personas",
    "generate_roster",
    "generate_rumor_pool",
    "heal_on_kill",
    "hostile_hp_max",
    "hostile_strike_power",
    "hostile_telegraph_tier",
    "hostiles_per_room",
    "is_boss_floor",
    "is_fodder_floor",
    "is_miniboss_floor",
    "is_test_floor",
    "keyed_random",
    "migrate_all_floor_documents",
    "on_floor_entered",
    "persona_count",
    "persona_disposition",
    "persona_hp_max",
    "persona_will_max",
    "pool_on_defeat",
    "read_floor",
    "room_size",
    "rumor_count",
    "seed_for_rotation",
    "seed_for_world",
    "telegraph_tier",
]
