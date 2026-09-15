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


def next_persona_id(floor: int, existing: Sequence[Persona]) -> str:
    """The next free ``persona:<floor>:<index>`` on this floor.

    Counted past every id the floor already carries, retired ones included: a
    retired persona is still in the document (a rumor may name them), so reusing
    their index would put two different people under one id.
    """
    taken = {persona.id for persona in existing}
    index = len(taken)
    while f"persona:{floor}:{index}" in taken:
        index += 1
    return f"persona:{floor}:{index}"


def unused_persona_name(seed: int, floor: int, persona_id: str, existing: Sequence[Persona]) -> str:
    """A name from the shared pool that nobody on this floor is using.

    Drawn from the persona's own key rather than a shared stream, the same rule
    ``persona_disposition`` follows and for the same reason: a name derived from
    generation order would change if the floor were ever rebuilt in a different
    order. Falls back to the keyed pick when every name is taken -- a floor with
    more personas than names has a duplicate name, which is cosmetic, where
    having no name at all would be a contract violation.
    """
    taken = {persona.name for persona in existing}
    rng = keyed_random(seed, floor, "backfill-name", persona_id)
    pool = list(rumors.NAMES)
    rng.shuffle(pool)
    return next((name for name in pool if name not in taken), pool[0])


def backfill_persona(
    *,
    floor: int,
    seed: int,
    room: str,
    text: str,
    existing: Sequence[Persona],
) -> Persona:
    """The body that takes a killed persona's place (C4).

    Everything but ``text`` is this module's own business, exactly as it is at
    generation: the id, the name, and the three numbers that come off the depth
    curves. ``text`` is the one field a model wrote, which is why it arrives as
    an argument rather than being fetched here -- ``floors/`` has never owned a
    model call and does not start now.

    The replacement holds no rumors. What the dead one knew died with them; the
    floor's pool is unchanged, and a rumor they were holding is simply no longer
    held by anyone.
    """
    persona_id = next_persona_id(floor, existing)
    archetype = keyed_random(seed, floor, "backfill-archetype", persona_id).choice(list(PERSONA_ARCHETYPES))
    return Persona(
        id=persona_id,
        name=unused_persona_name(seed, floor, persona_id, existing),
        room=room,
        archetype=archetype,
        text=text,
        rumors=[],
        disposition=persona_disposition(seed, floor, persona_id, archetype),
        will_max=curves.persona_will_max(floor),
        hp_max=curves.persona_hp_max(floor),
    )


def spawn_for(persona: Persona) -> Spawn:
    """The one neutral spawn a persona gets, the same shape ``generate_personas`` builds."""
    return Spawn(
        room=persona.room,
        actor_kind=ActorKind.NEUTRAL,
        archetype=NPC_ARCHETYPE,
        telegraph_tier=0,
        count=1,
        persona_id=persona.id,
        hp_max=curves.HOSTILE_HP_MAX_DEFAULT,
        strike_power=curves.HOSTILE_STRIKE_POWER_DEFAULT,
    )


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

    return personas, [spawn_for(persona) for persona in personas]
