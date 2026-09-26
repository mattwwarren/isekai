"""The seeded enemy roster and, on a boss floor, the floor's boss (RFC 0001 D-FLOOR).

Depth reaches the roster through ``curves`` alone: every hostile on a floor
telegraphs at that floor's tier, hits and takes damage on that floor's D-FODDER
curve, and arrives in that floor's pack size. The checkpoint room is
deliberately left empty -- a warp destination the player cannot stand in is not
a checkpoint (D-DEATH).
"""

from __future__ import annotations

import random

from isekai_oracle.contract.common import ActorKind, RoomKind
from isekai_oracle.contract.floor import Boss, Spawn
from isekai_oracle.floors import curves, layout, rumors
from isekai_oracle.floors.keyed_rng import keyed_random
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


def generate_roster(floor: int, seed: int, graph: Layout) -> tuple[list[Spawn], Boss | None]:
    """Populate ``graph``'s chambers, and name a boss if the cadence puts one here.

    Most floors return ``None`` for the boss: D-CADENCE stands one on every
    tenth floor, and the descent ends at the stairs everywhere else.
    """
    rng = random.Random(seed ^ floor ^ ROSTER_SALT)

    spawns = [
        Spawn(
            room=room.id,
            actor_kind=ActorKind.HOSTILE,
            archetype=rng.choice(HOSTILE_ARCHETYPES),
            telegraph_tier=curves.hostile_telegraph_tier(floor),
            count=curves.hostiles_per_room(floor),
            persona_id=None,
            hp_max=curves.hostile_hp_max(floor),
            strike_power=curves.hostile_strike_power(floor),
        )
        for room in graph.rooms
        if room.kind is RoomKind.CHAMBER
    ]
    if not curves.is_boss_floor(floor):
        return spawns, None
    name, archetype = _boss_identity(seed, floor, graph.boss_room)
    boss = Boss(
        name=name,
        room=graph.boss_room,
        archetype=archetype,
        telegraph_tier=curves.boss_telegraph_tier(floor),
        hp_max=curves.boss_hp_max(floor),
        will_max=curves.boss_will_max(floor),
    )
    return spawns, boss


def boss_identity(seed: int, floor: int) -> tuple[str, str]:
    """The boss's name and archetype -- a pure function of ``(seed, floor)`` (D-TAUNT, RFC 0008).

    Callable before the floor exists: floor five names the boss it is
    taunted by long before floor ten is generated. ``generate_roster`` draws
    the identical pair over the same layout it already built, so a floor's
    boss always carries exactly what this returns for its floor. Raises for a
    floor off D-CADENCE's boss cadence: asking a bossless floor who its boss
    is is a caller error, not an absent value.
    """
    if not curves.is_boss_floor(floor):
        msg = f"floor {floor} is not a boss floor"
        raise ValueError(msg)
    boss_room = layout.generate_layout(floor, seed).boss_room
    return _boss_identity(seed, floor, boss_room)


def _boss_identity(seed: int, floor: int, boss_room: str) -> tuple[str, str]:
    """``boss_identity``'s draw, keyed on a boss room already in hand (keyed_rng.py)."""
    rng = keyed_random(seed, floor, "boss", boss_room)
    return rng.choice(rumors.NAMES), rng.choice(BOSS_ARCHETYPES)
