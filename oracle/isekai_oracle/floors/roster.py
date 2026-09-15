"""The seeded enemy roster and the floor's boss (RFC 0001 D-FLOOR).

Depth reaches the roster through ``curves`` alone: every hostile on a floor
telegraphs at that floor's tier and arrives in that floor's pack size. The
checkpoint room is deliberately left empty -- a warp destination the player
cannot stand in is not a checkpoint (D-DEATH).
"""

from __future__ import annotations

import random

from isekai_oracle.contract.common import ActorKind, RoomKind
from isekai_oracle.contract.floor import Boss, Spawn
from isekai_oracle.floors import curves
from isekai_oracle.floors.layout import Layout

ROSTER_SALT = 0x2C3

HOSTILE_ARCHETYPES = (
    "husk",
    "pikeman",
    "censer-bearer",
    "kennel-hound",
    "stitched-choir",
    "lamp-thief",
)
BOSS_ARCHETYPES = (
    "the-warden",
    "the-choirmaster",
    "the-first-descender",
    "the-kennel-master",
)


def generate_roster(floor: int, seed: int, graph: Layout) -> tuple[list[Spawn], Boss]:
    """Populate ``graph``'s chambers and name its boss."""
    rng = random.Random(seed ^ floor ^ ROSTER_SALT)

    spawns = [
        Spawn(
            room=room.id,
            actor_kind=ActorKind.HOSTILE,
            archetype=rng.choice(HOSTILE_ARCHETYPES),
            telegraph_tier=curves.telegraph_tier(floor),
            count=curves.hostiles_per_room(floor),
            persona_id=None,
            hp_max=curves.HOSTILE_HP_MAX_DEFAULT,
            strike_power=curves.HOSTILE_STRIKE_POWER_DEFAULT,
        )
        for room in graph.rooms
        if room.kind is RoomKind.CHAMBER
    ]
    boss = Boss(
        room=graph.boss_room,
        archetype=rng.choice(BOSS_ARCHETYPES),
        telegraph_tier=curves.boss_telegraph_tier(floor),
        hp_max=curves.boss_hp_max(floor),
        will_max=curves.boss_will_max(floor),
    )
    return spawns, boss
