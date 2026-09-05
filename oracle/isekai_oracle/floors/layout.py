"""The seeded room graph (RFC 0001 D-FLOOR).

The graph is grown as a spanning tree first and only then given loop corridors,
so connectivity is a property of the construction rather than something a
retry loop has to rediscover: every room has a parent already in the graph, so
every room is reachable from the entry by definition.
"""

from __future__ import annotations

import random
from collections import deque
from dataclasses import dataclass

from isekai_oracle.contract.common import RoomKind
from isekai_oracle.contract.floor import Room
from isekai_oracle.floors import curves

# Mixed into the seed so the layout, roster, persona and rumor streams of one
# floor are independent: without it, two of them would draw the same numbers.
LAYOUT_SALT = 0x10F


@dataclass(frozen=True)
class Layout:
    """A floor's rooms and corridors, plus which room got which special role."""

    rooms: tuple[Room, ...]
    edges: tuple[tuple[str, str], ...]
    boss_room: str
    checkpoint_room: str


def _depths(room_ids: list[str], edges: list[tuple[str, str]]) -> dict[str, int]:
    adjacency: dict[str, list[str]] = {room_id: [] for room_id in room_ids}
    for left, right in edges:
        adjacency[left].append(right)
        adjacency[right].append(left)

    entry = room_ids[0]
    depths = {entry: 0}
    queue = deque([entry])
    while queue:
        current = queue.popleft()
        for neighbour in adjacency[current]:
            if neighbour not in depths:
                depths[neighbour] = depths[current] + 1
                queue.append(neighbour)
    return depths


def _loop_edges(
    rng: random.Random,
    room_ids: list[str],
    tree_edges: list[tuple[str, str]],
    wanted: int,
) -> list[tuple[str, str]]:
    taken = {tuple(sorted(edge)) for edge in tree_edges}
    candidates = [
        (left, right)
        for index, left in enumerate(room_ids)
        for right in room_ids[index + 1 :]
        if (left, right) not in taken
    ]
    return rng.sample(candidates, min(wanted, len(candidates)))


def generate_layout(floor: int, seed: int) -> Layout:
    """Build ``floor``'s room graph. Pure: equal ``(floor, seed)`` give an equal graph."""
    rng = random.Random(seed ^ floor ^ LAYOUT_SALT)  # noqa: S311 - world generation, not cryptography

    room_ids = [f"room:{index}" for index in range(curves.chamber_count(floor) + 1)]
    tree_edges = [(room_ids[rng.randrange(index)], room_ids[index]) for index in range(1, len(room_ids))]
    edges = tree_edges + _loop_edges(rng, room_ids, tree_edges, curves.extra_edges(floor))

    depths = _depths(room_ids, edges)
    chambers = room_ids[1:]
    # Ties broken by the later room so the pick stays a pure function of the
    # graph rather than of dict iteration order.
    boss_room = max(chambers, key=lambda room_id: (depths[room_id], chambers.index(room_id)))
    checkpoint_room = rng.choice([room_id for room_id in chambers if room_id != boss_room])

    kinds = dict.fromkeys(room_ids, RoomKind.CHAMBER)
    kinds[room_ids[0]] = RoomKind.ENTRY
    kinds[boss_room] = RoomKind.BOSS
    kinds[checkpoint_room] = RoomKind.CHECKPOINT

    return Layout(
        rooms=tuple(Room(id=room_id, kind=kinds[room_id], depth=depths[room_id]) for room_id in room_ids),
        edges=tuple(edges),
        boss_room=boss_room,
        checkpoint_room=checkpoint_room,
    )
