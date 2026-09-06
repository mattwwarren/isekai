"""A per-entity random stream, keyed on the entity rather than on the floor.

Every other generator in ``floors/`` draws from one shared stream per floor
(``random.Random(seed ^ floor ^ SALT)``), which is right for structural draws:
they are decisions about the floor as a whole. It is wrong for a field that
belongs to one room or one persona. Inserting a draw into a shared stream
shifts every draw after it, so adding a per-entity field would silently move
rooms and reroll personas on any floor with more than one of them -- including
floors a player is already standing on.

Keying the stream on the entity's own identity makes that structurally
impossible: nothing about the rest of the floor, its population, or the order
in which its entities were built can reach the value.
"""

from __future__ import annotations

import random
import zlib


def keyed_random(seed: int, floor: int, kind: str, entity_id: str) -> random.Random:
    """Return the stream belonging to one entity on one floor of one world.

    ``kind`` separates entity namespaces, so a room and a persona sharing an id
    do not share a stream. ``entity_id`` is the entity's own contract id
    (``room.id``, ``persona.id``); a ``Boss`` has no id of its own, so its key
    is its ``room`` -- there is exactly one boss per floor, which makes the
    boss room's id as unique as a boss id would have been.

    crc32 on a formatted string rather than ``hash()``: ``hash()`` of a str is
    salted per process (``PYTHONHASHSEED``), which would hand the same entity a
    different value on every run. Same reason ``persona_source`` uses crc32.
    """
    return random.Random(zlib.crc32(f"{seed}:{floor}:{kind}:{entity_id}".encode()))
