"""The floor's rumor pool and who on the floor holds which rumor.

Rumors are persisted objects rather than dialogue strings because they are the
seam for a shared world (D-SCOPE) -- nothing travels between players in v0.1.0,
but the object that would travel exists from the first floor.

Rumors *about the player* are C4's; A7 mints only the two categories below.
"""

from __future__ import annotations

import random
from collections.abc import Sequence

from isekai_oracle.contract.common import RumorAbout
from isekai_oracle.contract.floor import Room, Rumor
from isekai_oracle.floors import curves

RUMOR_SALT = 0x3B7
ASSIGNMENT_SALT = 0x5D1
MAX_RUMORS_PER_PERSONA = 2

FLOOR_TEMPLATE = "Something on floor {n} answers to {boss_archetype}"
PERSONA_TEMPLATE = "{name} keeps a door in room {room} closed"

# Shared with personas.py so a rumor and the persona it names can draw from one
# vocabulary rather than two that drift apart.
NAMES = (
    "Oreni",
    "Vess",
    "Halbrec",
    "Nim",
    "Sowder",
    "Ashgate",
    "Petrel",
    "Quill",
    "Marrow",
    "Tallow",
)


def generate_rumor_pool(floor: int, seed: int, boss_archetype: str, rooms: Sequence[Room]) -> list[Rumor]:
    """Build ``floor``'s rumor pool. Pure in ``(floor, seed, boss_archetype, rooms)``."""
    rng = random.Random(seed ^ floor ^ RUMOR_SALT)  # noqa: S311 - world generation, not cryptography

    pool: list[Rumor] = []
    for index in range(curves.rumor_count(floor)):
        rumor_id = f"rumor:{floor}:{index}"
        # Alternating rather than randomly chosen: the count formula caps at
        # six, and a random split would let a whole floor come out with no
        # rumor of one category at all.
        if index % 2 == 0:
            pool.append(
                Rumor(
                    id=rumor_id,
                    about=RumorAbout.FLOOR,
                    subject=str(floor),
                    text=FLOOR_TEMPLATE.format(n=floor, boss_archetype=boss_archetype),
                )
            )
            continue
        name = rng.choice(NAMES)
        room = rng.choice(list(rooms))
        pool.append(
            Rumor(
                id=rumor_id,
                about=RumorAbout.PERSONA,
                subject=name,
                text=PERSONA_TEMPLATE.format(name=name, room=room.id),
            )
        )
    return pool


def assign_persona_rumors(seed: int, persona_ids: Sequence[str], pool: Sequence[Rumor]) -> dict[str, list[str]]:
    """Hand each persona nought to two of the floor's own rumors."""
    rng = random.Random(seed ^ ASSIGNMENT_SALT)  # noqa: S311 - world generation, not cryptography

    rumor_ids = [rumor.id for rumor in pool]
    return {
        persona_id: rng.sample(rumor_ids, min(rng.randint(0, MAX_RUMORS_PER_PERSONA), len(rumor_ids)))
        for persona_id in persona_ids
    }
