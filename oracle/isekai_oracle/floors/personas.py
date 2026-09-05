"""The floor's NPC personas and the spawns that place them.

Every persona gets exactly one neutral spawn (D-SOCIAL: an NPC is a target for
social verbs, not scenery), so Godot never has to infer where a persona stands.
"""

from __future__ import annotations

import random
from collections.abc import Sequence

from isekai_oracle.contract.common import ActorKind, RoomKind
from isekai_oracle.contract.floor import Persona, Room, Rumor, Spawn
from isekai_oracle.floors import curves, rumors
from isekai_oracle.floors.persona_source import PersonaFlavor, PersonaSource

PERSONA_SALT = 0x4A9
NPC_ARCHETYPE = "npc"

PERSONA_ARCHETYPES = (
    "lamplighter",
    "ledger-keeper",
    "gate-warden",
    "bell-carrier",
    "wall-listener",
)


def generate_personas(
    floor: int,
    seed: int,
    rooms: Sequence[Room],
    persona_source: PersonaSource,
    rumor_pool: Sequence[Rumor],
) -> tuple[list[Persona], list[Spawn]]:
    """Build ``floor``'s personas and the neutral spawns that place them."""
    rng = random.Random(seed ^ floor ^ PERSONA_SALT)  # noqa: S311 - world generation, not cryptography

    # A persona standing in the boss room would be in the arena when the fight
    # starts, so they are placed anywhere else on the floor.
    habitable = [room for room in rooms if room.kind is not RoomKind.BOSS]
    count = curves.persona_count(floor)
    names = rng.sample(rumors.NAMES, count)
    persona_ids = [f"persona:{floor}:{index}" for index in range(count)]
    held = rumors.assign_persona_rumors(seed, persona_ids, rumor_pool)

    personas: list[Persona] = []
    for index, persona_id in enumerate(persona_ids):
        room = rng.choice(habitable)
        archetype = rng.choice(PERSONA_ARCHETYPES)
        flavor = PersonaFlavor(
            floor=floor,
            room_kind=room.kind.value,
            archetype=archetype,
            rumor_hints=tuple(rumor.text for rumor in rumor_pool),
        )
        personas.append(
            Persona(
                id=persona_id,
                name=names[index],
                room=room.id,
                archetype=archetype,
                text=persona_source.personas(seed=seed ^ index, count=1, flavor=flavor)[0],
                rumors=held[persona_id],
            )
        )

    spawns = [
        Spawn(
            room=persona.room,
            actor_kind=ActorKind.NEUTRAL,
            archetype=NPC_ARCHETYPE,
            telegraph_tier=0,
            count=1,
            persona_id=persona.id,
        )
        for persona in personas
    ]
    return personas, spawns
