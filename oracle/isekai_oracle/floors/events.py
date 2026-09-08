"""Seeded floor opportunities and complications."""

from __future__ import annotations

import random

from isekai_oracle.contract.common import FloorEventKind, RoomKind
from isekai_oracle.contract.floor import FloorEvent
from isekai_oracle.floors.layout import Layout

EVENT_SALT = 0x61B

_COPY = {
    FloorEventKind.SHOP: (
        "The Quiet Counter",
        "A shuttered counter opens when you arrive. It accepts a little of what you have become.",
    ),
    FloorEventKind.FIREPIT: (
        "The Blue Fire",
        "A fire burns without fuel. Rest here, and decide which part of you should grow next.",
    ),
    FloorEventKind.SOCIAL: (
        "The Listening Room",
        "Someone has made a room for conversation. The way through may be a question rather than a blow.",
    ),
    FloorEventKind.MINIBOSS: (
        "A Name in the Dark",
        "A smaller tyrant has claimed this room. Defeat it and the descent will remember you.",
    ),
}


def generate_events(floor: int, seed: int, graph: Layout) -> list[FloorEvent]:
    """Put one or two deterministic opportunities on deeper floors.

    The boss and entry rooms are never selected. The checkpoint is legal, and
    deliberately remains a useful risk/reward stop rather than a room that is
    only a teleport marker.
    """
    if floor <= 0:
        return []

    rng = random.Random(seed ^ floor ^ EVENT_SALT)
    candidates = [room for room in graph.rooms if room.kind is not RoomKind.ENTRY and room.kind is not RoomKind.BOSS]
    if not candidates:
        return []

    count = min(2, 1 + floor // 8)
    selected = rng.sample(candidates, min(count, len(candidates)))
    kinds = list(FloorEventKind)
    events: list[FloorEvent] = []
    for index, room in enumerate(selected):
        kind = rng.choice(kinds)
        title, text = _COPY[kind]
        events.append(
            FloorEvent(
                id=f"event:{floor}:{index}",
                room=room.id,
                kind=kind,
                title=title,
                text=text,
            )
        )
    return events
