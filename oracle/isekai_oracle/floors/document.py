"""Assemble one floor document from its parts (RFC 0001 D-FLOOR)."""

from __future__ import annotations

from typing import TypedDict

from isekai_oracle.contract.floor import Boss, Floor
from isekai_oracle.floors import curves, events, layout, personas, roster, rumors
from isekai_oracle.floors.persona_source import PersonaSource


class _BossField(TypedDict, total=False):
    """An optional keyword ``Floor`` takes by omission rather than as null."""

    boss: Boss


class _RotationField(TypedDict, total=False):
    """``rotation``, omitted at rotation 0: the contract rejects an explicit null, and zero is its absence."""

    rotation: int


def build_floor_document(world: str, floor: int, seed: int, persona_source: PersonaSource, rotation: int) -> Floor:
    """Build ``floor``'s document in ``rotation``. Pure given a deterministic ``persona_source``.

    ``seed`` is the rotation's own seed (``floors.service.seed_for_rotation``);
    ``rotation`` only stamps the document and mints its persona ids
    (RFC 0010 D-WHEEL (proposed; ARCHITECTURE.md entry pending #538)). It has
    no default: a forgotten rotation must not silently build rotation zero.
    Rotation zero omits the key, so its documents are byte-identical to the
    ones built before the wheel.

    The rumor pool is built before the personas because a persona holds rumor
    ids drawn from its own floor's pool -- there is nothing else for it to hold.
    """
    graph = layout.generate_layout(floor, seed)
    hostiles, boss = roster.generate_roster(floor, seed, graph)
    # The descent ends at the farthest chamber either way; a boss floor just
    # has a boss standing in it (D-CADENCE).
    stairs_room = boss.room if boss is not None else graph.boss_room
    below_floor = curves.boss_floor_below(floor)
    boss_below = None
    if boss is None and below_floor is not None:
        name, _ = roster.boss_identity(seed, below_floor)
        boss_below = rumors.BossBelow(floor=below_floor, name=name)
    pool = rumors.generate_rumor_pool(
        floor, seed, boss.archetype if boss is not None else None, graph.rooms, boss_below=boss_below
    )
    people, persona_spawns = personas.generate_personas(
        personas.MintContext(floor, seed, rotation), graph.rooms, persona_source, pool
    )
    floor_events = events.generate_events(floor, seed, graph, stairs_room)
    floor_events = events.name_the_bravest(seed, floor, floor_events, people)
    bravest_names = [event.name for event in floor_events if event.name is not None]
    if bravest_names:
        pool = rumors.name_the_bravest_rumor(pool, floor, bravest_names[0])
    # A floor with no boss omits the key rather than naming it null: the schema
    # has no null branch for ``boss``, and neither does the model.
    boss_field: _BossField = {} if boss is None else {"boss": boss}
    rotation_field: _RotationField = {} if rotation == 0 else {"rotation": rotation}

    return Floor(
        id=f"floor:{world}:{floor}",
        world=world,
        floor=floor,
        **rotation_field,
        seed=seed,
        rooms=list(graph.rooms),
        edges=[list(edge) for edge in graph.edges],
        spawns=hostiles + persona_spawns,
        personas=people,
        rumors=pool,
        **boss_field,
        checkpoint=graph.checkpoint_room,
        heal_on_kill=curves.heal_on_kill(floor),
        stairs_room=stairs_room,
        respawn_after_ticks=curves.RESPAWN_AFTER_TICKS_DEFAULT,
        events=floor_events,
    )
