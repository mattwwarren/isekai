"""Floor generation: a seeded room graph, roster, personas, rumors, and a boss.

The oracle produces floor N+1 while the player is on floor N; Godot only
instantiates what arrives (RFC 0001 D-FLOOR).
"""

from isekai_oracle.floors.curves import (
    boss_telegraph_tier,
    chamber_count,
    extra_edges,
    hostiles_per_room,
    persona_count,
    rumor_count,
    telegraph_tier,
)
from isekai_oracle.floors.document import build_floor_document
from isekai_oracle.floors.layout import Layout, generate_layout
from isekai_oracle.floors.persona_source import PersonaFlavor, PersonaSource, RecordedPersonaSource
from isekai_oracle.floors.personas import generate_personas
from isekai_oracle.floors.roster import generate_roster
from isekai_oracle.floors.rumors import assign_persona_rumors, generate_rumor_pool
from isekai_oracle.floors.service import generate_floor, on_floor_entered, seed_for_world

__all__ = [
    "Layout",
    "PersonaFlavor",
    "PersonaSource",
    "RecordedPersonaSource",
    "assign_persona_rumors",
    "boss_telegraph_tier",
    "build_floor_document",
    "chamber_count",
    "extra_edges",
    "generate_floor",
    "generate_layout",
    "generate_personas",
    "generate_roster",
    "generate_rumor_pool",
    "hostiles_per_room",
    "on_floor_entered",
    "persona_count",
    "rumor_count",
    "seed_for_world",
    "telegraph_tier",
]
