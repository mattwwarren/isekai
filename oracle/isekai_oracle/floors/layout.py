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
from isekai_oracle.floors.keyed_rng import keyed_random

# Mixed into the seed so the layout, roster, persona and rumor streams of one
# floor are independent: without it, two of them would draw the same numbers.
LAYOUT_SALT = 0x10F

# Entry, checkpoint and boss rooms are authored spaces, not seeded ones: the
# player is warped into two of them and fights in the third, so their
# dimensions are a design decision rather than a draw. Off a boss floor the
# farthest chamber keeps a seeded size like any other chamber -- it holds the
# stairs, not an arena.
ENTRY_SIZE = (6, 6)
CHECKPOINT_SIZE = (5, 5)
BOSS_SIZE = (12, 10)

CHAMBER_WIDTH_MIN = 6
CHAMBER_WIDTH_MAX = 12
CHAMBER_HEIGHT_MIN = 5
CHAMBER_HEIGHT_MAX = 9

_FIXED_SIZES = {
    RoomKind.ENTRY: ENTRY_SIZE,
    RoomKind.CHECKPOINT: CHECKPOINT_SIZE,
    RoomKind.BOSS: BOSS_SIZE,
}


@dataclass(frozen=True)
class Layout:
    """A floor's rooms and corridors, plus which room got which special role."""

    rooms: tuple[Room, ...]
    edges: tuple[tuple[str, str], ...]
    boss_room: str
    """Always the chamber farthest from the entry, which is where the descent ends.

    It is relabelled ``RoomKind.BOSS`` only on a boss floor (D-CADENCE);
    elsewhere it stays an ordinary chamber holding nothing but the stairs down.
    """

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
    # `taken` is keyed in string order, not index order, so a tree pair such as
    # ("room:2", "room:10") is not excluded and can be sampled as a loop edge
    # over its own tree edge (#864). Correcting the key would shrink the list,
    # change the sample and the checkpoint draw after it, and move every floor
    # that sampled no duplicate; dropping a sampled tree pair after the sample
    # moves nothing else. Nothing replaces it: a duplicate repeats an adjacency,
    # so no depth, `boss_room` or boss identity depends on it.
    taken = {tuple(sorted(edge)) for edge in tree_edges}
    candidates = [
        (left, right)
        for index, left in enumerate(room_ids)
        for right in room_ids[index + 1 :]
        if (left, right) not in taken
    ]
    sampled = rng.sample(candidates, min(wanted, len(candidates)))
    tree_pairs = {frozenset(edge) for edge in tree_edges}
    return [edge for edge in sampled if frozenset(edge) not in tree_pairs]


def room_size(seed: int, floor: int, room_id: str, kind: RoomKind) -> tuple[int, int]:
    """Return ``(w, h)`` for one room, from that room's own key alone.

    Deliberately not a draw from ``generate_layout``'s shared ``rng``: a room's
    size must not change when the floor around it gains or loses rooms. That
    independence is what lets a floor stored before this field existed be
    filled in on read (``floors.fill.read_floor``) rather than regenerated.
    """
    fixed = _FIXED_SIZES.get(kind)
    if fixed is not None:
        return fixed

    rng = keyed_random(seed, floor, "room", room_id)
    return (
        rng.randint(CHAMBER_WIDTH_MIN, CHAMBER_WIDTH_MAX),
        rng.randint(CHAMBER_HEIGHT_MIN, CHAMBER_HEIGHT_MAX),
    )


def generate_layout(floor: int, seed: int) -> Layout:
    """Build ``floor``'s room graph. Pure: equal ``(floor, seed)`` give an equal graph."""
    rng = random.Random(seed ^ floor ^ LAYOUT_SALT)

    room_ids = [f"room:{index}" for index in range(curves.effective_chamber_count(floor) + 1)]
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
    if curves.is_boss_floor(floor):
        kinds[boss_room] = RoomKind.BOSS
    kinds[checkpoint_room] = RoomKind.CHECKPOINT

    sizes = {room_id: room_size(seed, floor, room_id, kinds[room_id]) for room_id in room_ids}

    return Layout(
        rooms=tuple(
            Room(
                id=room_id,
                kind=kinds[room_id],
                depth=depths[room_id],
                w=sizes[room_id][0],
                h=sizes[room_id][1],
            )
            for room_id in room_ids
        ),
        edges=tuple(edges),
        boss_room=boss_room,
        checkpoint_room=checkpoint_room,
    )
