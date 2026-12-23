"""A floor dump with every attribute block, resist and blow type taken out (RFC 0012 A2, RFC 0014 A2).

Generation with ``ISEKAI_SPAWN_ATTRIBUTES`` on adds ``attributes`` and
``resist`` to bodies, and ``blow_type`` to a tabled hostile spawn, and must move
nothing else. Stripping those keys from a gate-on dump and digesting what is
left against the gate-off goldens is the proof that inserting the block shifted
no existing draw.
"""

from __future__ import annotations

import random
from copy import deepcopy
from typing import Any

from isekai_oracle.contract.common import ATTRIBUTES, ActorKind, RoomKind
from isekai_oracle.contract.floor import (
    ATTRIBUTE_SCALE_MAX,
    ATTRIBUTE_SCALE_MIN,
    POOL_ON_DEFEAT_FIELD,
    AttributeBlock,
    Floor,
    Spawn,
)
from isekai_oracle.floors import curves, layout, roster, stat_block
from isekai_oracle.floors.keyed_rng import keyed_random

ATTRIBUTES_KEY = "attributes"
RESIST_KEY = "resist"
BLOW_TYPE_KEY = "blow_type"
STAT_BLOCK_KEYS = frozenset({ATTRIBUTES_KEY, RESIST_KEY, BLOW_TYPE_KEY})


def expected_attributes(kind: str, seed: int, floor: int, key: str, archetype: str) -> AttributeBlock:
    """A block as the keyed draws define it, independent of ``stat_block``'s own code.

    Six ``randint(-ATTRIBUTE_JITTER, ATTRIBUTE_JITTER)`` draws in ``ATTRIBUTES``
    order from the entity's own stream, each added to the floor's base (the
    boss curve for a boss, the ordinary one otherwise) plus the archetype's
    bias, and clamped to the contract's scale. Only the tables and constants
    are read from the module, never its derivation.
    """
    base = curves.boss_attribute_base(floor) if kind == stat_block.BOSS_KIND else curves.attribute_base(floor)
    rng = keyed_random(seed, floor, kind, key)
    bias = stat_block.ATTRIBUTE_BIAS_BY_ARCHETYPE.get(archetype, {})
    jitter = stat_block.ATTRIBUTE_JITTER
    values = {
        attribute: max(
            ATTRIBUTE_SCALE_MIN,
            min(ATTRIBUTE_SCALE_MAX, base + bias.get(attribute, 0) + rng.randint(-jitter, jitter)),
        )
        for attribute in ATTRIBUTES
    }
    return AttributeBlock.model_validate(values)


def attribute_envelope(tables: dict[str, Any], floor: int, kind: str, archetype: str) -> dict[str, tuple[int, int]]:
    """The inclusive range each attribute may take, computed from the parity file alone (RFC 0012 B3).

    ``tables`` is the already-loaded ``contract/fixtures/stat_block/01_tables.json``;
    nothing here reads the oracle's constants, so a block that lies outside this
    envelope disagrees with the file, wherever the disagreement is.
    """
    base = int(tables["base"]) + int(tables["per_floor"]) * max(0, floor - int(tables["fodder_floor_max"]))
    if kind == stat_block.BOSS_KIND:
        base += int(tables["boss_lift"])
    bias: dict[str, int] = tables["bias_by_archetype"].get(archetype, {})
    jitter = int(tables["jitter"])
    low, high = int(tables["scale_min"]), int(tables["scale_max"])
    return {
        attribute: (
            max(low, min(high, base + bias.get(attribute, 0) - jitter)),
            max(low, min(high, base + bias.get(attribute, 0) + jitter)),
        )
        for attribute in tables["attribute_order"]
    }


def blockless(document: dict[str, Any]) -> bool:
    """Whether no spawn, persona or boss in a stored or served document carries a block or a blow type."""
    boss = [document["boss"]] if "boss" in document else []
    return all(not STAT_BLOCK_KEYS & set(body) for body in [*document["spawns"], *document["personas"], *boss])


def _strip(body: dict[str, Any]) -> None:
    for key in STAT_BLOCK_KEYS:
        body.pop(key, None)


def strip_stat_blocks(dump: dict[str, Any]) -> dict[str, Any]:
    """A deep copy of ``dump`` with no ``attributes``, ``resist`` or ``blow_type`` on any spawn, persona or boss."""
    stripped = deepcopy(dump)
    for body in [*stripped["spawns"], *stripped["personas"]]:
        _strip(body)
    if "boss" in stripped:
        _strip(stripped["boss"])
    return stripped


def strip_pool_on_defeat(dump: dict[str, Any]) -> dict[str, Any]:
    """A deep copy of ``dump`` with no ``pool_on_defeat`` (RFC 0015 A3).

    The pre-A3 golden digests predate the field; they are compared with it
    stripped, and the field is asserted separately.
    """
    stripped = deepcopy(dump)
    stripped.pop(POOL_ON_DEFEAT_FIELD, None)
    return stripped


def hostiles_of(document: Floor) -> list[Spawn]:
    """``document``'s spawns whose ``actor_kind`` is hostile, in document order."""
    return [spawn for spawn in document.spawns if spawn.actor_kind is ActorKind.HOSTILE]


def hostile_dumps(dump: dict[str, Any]) -> list[dict[str, Any]]:
    """A floor dump's spawns whose ``actor_kind`` is hostile, in document order."""
    return [spawn for spawn in dump["spawns"] if spawn["actor_kind"] == ActorKind.HOSTILE.value]


def with_pre_1043_hostiles(dump: dict[str, Any], floor: int, seed: int) -> dict[str, Any]:
    """A deep copy of a gate-off, no-answer floor dump with its hostiles replaced by the pre-#1043 roster.

    A frozen, test-only copy of the chamber loop as it stood before #1043 (D-CADENCE as amended): one
    hostile pack in every ``RoomKind.CHAMBER`` of ``layout.generate_layout(floor, seed)``, boss floor
    and miniboss room included, each archetype the shared stream's uniform draw in room order. The
    old roster goes at the front of ``spawns``, where the generator puts hostiles, ahead of the
    neutral spawns. Kept so the golden test can prove a built floor is the pre-#1043 floor with its
    removed spawns, and nothing else, taken out.
    """
    rebuilt = deepcopy(dump)
    rng = random.Random(seed ^ floor ^ roster.ROSTER_SALT)
    old = [
        roster._hostile_spawn(floor, room.id, roster.draw_archetype(rng, None), {}).model_dump(mode="json")
        for room in layout.generate_layout(floor, seed).rooms
        if room.kind is RoomKind.CHAMBER
    ]
    neutral = [spawn for spawn in rebuilt["spawns"] if spawn["actor_kind"] != ActorKind.HOSTILE.value]
    rebuilt["spawns"] = old + neutral
    return rebuilt
