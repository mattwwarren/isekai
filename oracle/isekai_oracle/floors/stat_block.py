"""The attribute block and resistance a generated body carries (RFC 0012 A2).

Three kinds of body get one: an ordinary hostile spawn, keyed on its room; the
floor's boss, keyed on its room too (a ``Boss`` has no id of its own, see
``keyed_rng``); and a persona, keyed on her id, whose neutral spawn carries the
same values (``personas.spawn_for`` copies them). Each kind draws from its own
``keyed_random`` namespace -- ``spawn-attributes``, ``boss-attributes``,
``persona-attributes`` -- never from a module's shared per-floor stream and
never from the existing ``boss`` or ``persona`` streams, so adding a block
shifts no draw a floor already makes (D-FLOOR).

A block is the floor's attribute base (``curves.attribute_base``, or
``curves.boss_attribute_base`` for a boss), plus a small per-archetype bias
that sums to zero, plus six jitter draws taken in ``ATTRIBUTES`` order, each
clamped to the contract's scale. Resistance is not drawn: it is a static
per-archetype table over ``heat``, ``chill`` and ``shock`` only. ``dark`` and
``light`` are reserved and never derived. An archetype with no entry gets no
``resist`` key at all, never ``{}``; and the field functions return only the
keys they derive, because the contract refuses an explicit null.

The field functions are pure and ungated: callers decide whether to call them.
``derivation_enabled`` is the one reader of ``ISEKAI_SPAWN_ATTRIBUTES``, read at
the two production sites that build a ``MintContext`` (``floors.service`` and
``services.backfill_service``), once per build. Fill-on-read and the writers
never derive a block.

Owed twin (R3): B3 (#696) re-types the bias and resist tables and the curve
constants in the game's offline floor mirror
(``game/floors/local_floor_generator.gd``). ``random.Random(...).randint`` is
not bit-portable to Godot, so only the tables and constants port, never the
draws; any parity vectors belong under ``contract/fixtures/`` and are B3's.
This module adds none.
"""

from __future__ import annotations

import random
from typing import TypedDict

from isekai_oracle.contract.common import ATTRIBUTES, DamageType
from isekai_oracle.contract.floor import ATTRIBUTE_SCALE_MAX, ATTRIBUTE_SCALE_MIN, AttributeBlock, Resist
from isekai_oracle.core.config import settings
from isekai_oracle.floors import curves
from isekai_oracle.floors.keyed_rng import keyed_random

HOSTILE_KIND = "spawn-attributes"
BOSS_KIND = "boss-attributes"
PERSONA_KIND = "persona-attributes"

ATTRIBUTE_JITTER = 4
"""Each attribute is drawn uniformly within this many points either side of base plus bias."""
ATTRIBUTE_BIAS_MAX = 3
"""The largest single bias, so any one value sits within ``ATTRIBUTE_BIAS_MAX + ATTRIBUTE_JITTER`` (7) of base."""

# Starting tuning values, reversible: each entry sums to zero, so an archetype
# leans without being stronger overall. Deliberately not restricted to the
# generator's archetype tuples, the stance ``personas.DISPOSITION_BY_ARCHETYPE``
# takes: a table is a contract about what a name means wherever it comes from.
ATTRIBUTE_BIAS_BY_ARCHETYPE: dict[str, dict[str, int]] = {
    "husk": {"str": 3, "dex": -3},
    "pikeman": {"con": 3, "dex": -3},
    "censer-bearer": {"wis": 3, "str": -3},
    "kennel-hound": {"dex": 3, "wis": -3},
    "stitched-choir": {"cha": 3, "con": -3},
    "lamp-thief": {"dex": 2, "lck": 1, "str": -3},
    "the-warden": {"con": 3, "dex": -3},
    "the-choirmaster": {"cha": 3, "str": -3},
    "the-kennel-master": {"dex": 3, "wis": -3},
}

# Heat, chill and shock only (operator comment 1). An archetype left out --
# husk, pikeman, the-first-descender, the-kennel-master and every persona
# archetype -- resists nothing and carries no ``resist`` key.
RESIST_BY_ARCHETYPE: dict[str, dict[DamageType, float]] = {
    "censer-bearer": {DamageType.HEAT: 0.5, DamageType.CHILL: -0.25},
    "kennel-hound": {DamageType.SHOCK: -0.25},
    "stitched-choir": {DamageType.SHOCK: 0.25},
    "lamp-thief": {DamageType.HEAT: 0.25},
    "the-warden": {DamageType.HEAT: 0.75, DamageType.CHILL: -0.25},
    "the-choirmaster": {DamageType.SHOCK: 0.5},
}


class StatBlockFields(TypedDict, total=False):
    """The keywords a ``Spawn``, ``Persona`` or ``Boss`` takes by omission rather than as null."""

    attributes: AttributeBlock
    resist: Resist


def derivation_enabled(world: str) -> bool:
    """Whether generation derives blocks for ``world``, read at call time."""
    if not settings.spawn_attributes:
        return False
    if world is None:
        return True
    configured = {entry.strip() for entry in settings.spawn_attributes_worlds.split(",") if entry.strip()}
    return "*" in configured or world in configured


def hostile_fields(seed: int, floor: int, room_id: str, archetype: str) -> StatBlockFields:
    """An ordinary hostile's block and resistance, keyed on its room."""
    return _fields(keyed_random(seed, floor, HOSTILE_KIND, room_id), archetype, curves.attribute_base(floor))


def boss_fields(seed: int, floor: int, boss_room: str, archetype: str) -> StatBlockFields:
    """The boss's block and resistance, keyed on its room and lifted onto the boss curve."""
    return _fields(keyed_random(seed, floor, BOSS_KIND, boss_room), archetype, curves.boss_attribute_base(floor))


def persona_fields(seed: int, floor: int, persona_id: str, archetype: str) -> StatBlockFields:
    """A persona's block, keyed on her id; no persona archetype resists anything."""
    return _fields(keyed_random(seed, floor, PERSONA_KIND, persona_id), archetype, curves.attribute_base(floor))


def _fields(rng: random.Random, archetype: str, base: int) -> StatBlockFields:
    """``rng`` is the entity's own keyed stream; nothing else ever draws from it."""
    fields: StatBlockFields = {"attributes": _attributes(rng, archetype, base)}
    resist = RESIST_BY_ARCHETYPE.get(archetype)
    if resist is not None:
        fields["resist"] = dict(resist)
    return fields


def _attributes(rng: random.Random, archetype: str, base: int) -> AttributeBlock:
    """Exactly six draws, in ``ATTRIBUTES`` order, each over base plus the archetype's bias."""
    bias = ATTRIBUTE_BIAS_BY_ARCHETYPE.get(archetype, {})
    values = {
        attribute: _clamp(base + bias.get(attribute, 0) + rng.randint(-ATTRIBUTE_JITTER, ATTRIBUTE_JITTER))
        for attribute in ATTRIBUTES
    }
    return AttributeBlock.model_validate(values)


def _clamp(value: int) -> int:
    return max(ATTRIBUTE_SCALE_MIN, min(ATTRIBUTE_SCALE_MAX, value))
