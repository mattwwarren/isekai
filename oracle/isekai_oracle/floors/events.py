"""Seeded floor opportunities and complications."""

from __future__ import annotations

import json
import random
from collections.abc import Sequence

from isekai_oracle.contract.common import FloorEventKind, RoomKind
from isekai_oracle.contract.floor import FloorEvent, Persona
from isekai_oracle.contract.validate import CONTRACT_ROOT
from isekai_oracle.floors import curves, personas
from isekai_oracle.floors.keyed_rng import keyed_random
from isekai_oracle.floors.layout import Layout

EVENT_SALT = 0x61B

_MOTIFS_PATH = CONTRACT_ROOT / "motifs" / "shipped.json"
MOTIF_IDS: tuple[str, ...] = tuple(json.loads(_MOTIFS_PATH.read_text()))

MINIBOSS_NAMED_TITLE = "{name}, the Bravest"
MINIBOSS_NAMED_TEXT = (
    "{name}, the bravest, has claimed this room. Defeat them and the descent will remember your name too."
)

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


def generate_events(floor: int, seed: int, graph: Layout, stairs_room: str) -> list[FloorEvent]:
    """Put one or two deterministic opportunities on deeper floors.

    The entry room and the stairs room are never selected: the way down is
    never also a shop, a fire or a fight. Naming ``stairs_room`` by id rather
    than by kind is what makes that true off a boss floor too, where the room
    holding the stairs is an ordinary chamber (D-CADENCE). The checkpoint is
    legal, and deliberately remains a useful risk/reward stop rather than a
    room that is only a teleport marker.
    """
    if floor <= 0:
        return []

    rng = random.Random(seed ^ floor ^ EVENT_SALT)
    candidates = [room for room in graph.rooms if room.kind is not RoomKind.ENTRY and room.id != stairs_room]
    if not candidates:
        return []

    count = min(2, 1 + floor // 8)
    selected = rng.sample(candidates, min(count, len(candidates)))
    # A miniboss is a cadence beat, not a die roll: it can only land on the
    # halfway floors D-CADENCE names.
    kinds = [kind for kind in FloorEventKind if kind is not FloorEventKind.MINIBOSS or curves.is_miniboss_floor(floor)]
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


def bravest_fields(seed: int, floor: int, event_id: str, existing_personas: Sequence[Persona]) -> dict[str, object]:
    """The bravest's name, will, figure and copy, each derived from the event's own key (D-BRAVEST).

    Keyed rather than drawn from ``generate_events``'s stream, so a stored
    miniboss that predates these fields fills to the same values on read that
    generation would have written.
    """
    name = personas.unused_persona_name(seed, floor, event_id, existing_personas)
    return {
        "name": name,
        "will_max": curves.miniboss_will_max(floor),
        "motif_id": keyed_random(seed, floor, "miniboss-motif", event_id).choice(MOTIF_IDS),
        "title": MINIBOSS_NAMED_TITLE.format(name=name),
        "text": MINIBOSS_NAMED_TEXT.format(name=name),
    }


def name_the_bravest(
    seed: int, floor: int, floor_events: Sequence[FloorEvent], existing_personas: Sequence[Persona]
) -> list[FloorEvent]:
    """Name every miniboss event after a body nobody on the floor is using; pass the rest through."""
    return [
        event.model_copy(update=bravest_fields(seed, floor, event.id, existing_personas))
        if event.kind is FloorEventKind.MINIBOSS
        else event
        for event in floor_events
    ]
