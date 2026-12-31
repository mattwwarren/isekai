"""A point-pool floor's rooms, encounters and member ordinals (RFC 0021 A1, #1330)."""

from __future__ import annotations

from collections.abc import Sequence
from functools import cache

from isekai_oracle.contract.common import FloorEventKind, RoomKind
from isekai_oracle.contract.floor import Rank, Spawn
from isekai_oracle.floors import encounters, events, layout


@cache
def eligible_rooms(floor: int, seed: int) -> tuple[str, ...]:
    """The rooms an encounter may stand in, in layout order: chambers no miniboss event claimed."""
    graph = layout.generate_layout(floor, seed)
    closed = {
        event.room
        for event in events.generate_events(floor, seed, graph, graph.boss_room)
        if event.kind is FloorEventKind.MINIBOSS
    }
    return tuple(room.id for room in graph.rooms if room.kind is RoomKind.CHAMBER and room.id not in closed)


def encounter_groups(spawns: Sequence[Spawn]) -> dict[str, list[Spawn]]:
    """``spawns`` by encounter id, each group in member order."""
    grouped: dict[str, list[Spawn]] = {}
    for spawn in spawns:
        assert spawn.encounter is not None
        grouped.setdefault(spawn.encounter, []).append(spawn)
    return grouped


@cache
def member_ordinals(floor: int, seed: int, rooms: tuple[str, ...], shift: float = 0.0) -> dict[str, list[int]]:
    """The member ordinal each body of each encounter is keyed on, in the order the bodies stand.

    A body's place in its group is not its ordinal once the ceilings have taken
    one out. No stat block or answer moves a rank, so neither is asked for.
    """
    placed, _ = encounters._tentative(encounters._Draws(seed, floor, stat_blocks=False, answer=None), rooms, shift)
    ranks: list[list[Rank]] = [[spawn.rank for spawn in group if spawn.rank is not None] for group in placed.values()]
    return {f"encounter:{floor}:{n}": members for n, members in enumerate(encounters.capped_members(ranks, floor))}
