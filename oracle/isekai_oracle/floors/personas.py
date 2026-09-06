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
from isekai_oracle.floors.keyed_rng import keyed_random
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

# Archetypes whose disposition is a fixed authored value rather than a draw.
# Deliberately not restricted to PERSONA_ARCHETYPES: the anchors are a contract
# about what these names mean wherever an archetype comes from, including a
# document stored before the generator drew any of them.
DISPOSITION_BY_ARCHETYPE = {
    "warden": -0.4,
    "hermit": 0.0,
    "pilgrim": 0.3,
}
DISPOSITION_VARIANCE = 0.2


def persona_disposition(seed: int, floor: int, persona_id: str, archetype: str) -> float:
    """How one persona leans toward the player before any social verb lands (D-SOCIAL).

    Drawn from the persona's own key, never from ``generate_personas``'s shared
    stream: a persona's disposition must not move when the floor gains or loses
    a neighbour, which is also what lets a stored floor be filled in on read
    (``floors.service.read_floor``) rather than regenerated.
    """
    anchored = DISPOSITION_BY_ARCHETYPE.get(archetype)
    if anchored is not None:
        return anchored

    rng = keyed_random(seed, floor, "persona", persona_id)
    return rng.uniform(-DISPOSITION_VARIANCE, DISPOSITION_VARIANCE)


def generate_personas(
    floor: int,
    seed: int,
    rooms: Sequence[Room],
    persona_source: PersonaSource,
    rumor_pool: Sequence[Rumor],
) -> tuple[list[Persona], list[Spawn]]:
    """Build ``floor``'s personas and the neutral spawns that place them."""
    rng = random.Random(seed ^ floor ^ PERSONA_SALT)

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
                disposition=persona_disposition(seed, floor, persona_id, archetype),
                will_max=curves.persona_will_max(floor),
                hp_max=curves.persona_hp_max(floor),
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
