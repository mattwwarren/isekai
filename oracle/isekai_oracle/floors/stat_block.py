"""The attribute block and resistance a generated body carries (RFC 0012 A2).

Three kinds of body get one: an ordinary hostile spawn, keyed on its room,
or on its encounter entry under ``ISEKAI_FLOOR_POINTS`` (``encounters``); the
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

The world's answer (RFC 0013 A5, proposal D-ANSWER, not yet in ARCHITECTURE.md)
is a post-step on a hostile's or the boss's fields (``apply_answer``), after the
six keyed draws: it raises the answered attribute by ``ANSWER_ATTRIBUTE_STEP``
per strength and, for a typed answer, that type's resistance by
``ANSWER_RESIST_STEP`` per strength, each clamped to the contract's range. It
draws nothing, so every stream is the one it was. ``persona_fields`` takes no
answer: personas never see one. Whether an answer reaches these functions at
all is the roster's call, made on the gate (``roster.generate_roster``).

A spawn's blow type (RFC 0014 A2, proposal D-BLOWTYPE, not yet in
ARCHITECTURE.md) is a static per-archetype lookup too, ``blow_type_for``, not
drawn, so it moves no stream. Only a hostile spawn gets one -- never a persona,
her neutral spawn or a boss -- and an archetype with no entry carries no
``blow_type`` key at all, never null. It is not part of ``StatBlockFields``
(a ``Persona`` and a ``Boss`` forbid the key); ``roster._hostile_spawn`` sets
it, under the same gate as the block (``ISEKAI_SPAWN_ATTRIBUTES``).

The field functions are pure and ungated: callers decide whether to call them.
``derivation_enabled`` is the one reader of ``ISEKAI_SPAWN_ATTRIBUTES``, read at
the two production sites that build a ``MintContext`` (``floors.service`` and
``services.backfill_service``), once per build. Fill-on-read and the writers
never derive a block.

Twin (R3): B3 (#696) re-types the bias and resist tables and the curve
constants in the game's offline floor mirror
(``game/floors/local_floor_generator.gd``), gated by the game's
``--spawn-attributes`` switch, default off. ``random.Random(...).randint`` is
not bit-portable to Godot, so only the tables and constants port, never the
draws. Their parity vectors are ``contract/fixtures/stat_block/01_tables.json``,
held to this module's and ``curves``' constants by
``tests/unit/floors/test_stat_block_parity.py``; a retune edits the three
together. The blow type table is in the same file (``blow_type_by_archetype``);
its game half is B5 (RFC 0014), until which the file is its only twin.
"""

from __future__ import annotations

import random
from typing import TypedDict

from isekai_oracle.contract.common import ATTRIBUTES, DamageType
from isekai_oracle.contract.floor import (
    ATTRIBUTE_SCALE_MAX,
    ATTRIBUTE_SCALE_MIN,
    RESIST_MAX,
    AttributeBlock,
    Resist,
)
from isekai_oracle.contract.rotation import Answer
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

ANSWER_ATTRIBUTE_STEP = 3
"""Points an answer adds to its attribute per strength (RFC 0013 A5): +3 at strength 1, +9 at 3.

Starting tuning, reversible; E1 (#804) retunes it. Oracle-only: the game's
offline mirror derives no answer, so there is no parity vector to move."""
ANSWER_RESIST_STEP = 0.125
"""Resistance a typed answer adds to its type per strength (RFC 0013 A5): +0.125 at 1, +0.375 at 3.

Binary-exact, so the sums land exactly. Starting tuning, reversible; E1 (#804)
retunes it."""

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

# A tuning proposal E1 retunes (RFC 0014 A2, D-BLOWTYPE). Hostile archetypes
# only -- no boss, persona or ``npc`` key -- and heat and shock only, as
# ``dark`` and ``light`` are never derived. Deliberately not derived from
# ``RESIST_BY_ARCHETYPE``: that would also type ``lamp-thief``, and
# ``kennel-hound``'s only entry is a weakness. An archetype left out blows
# untyped and carries no ``blow_type`` key.
BLOW_TYPE_BY_ARCHETYPE: dict[str, DamageType] = {
    "censer-bearer": DamageType.HEAT,
    "stitched-choir": DamageType.SHOCK,
}


class StatBlockFields(TypedDict, total=False):
    """The keywords a ``Spawn``, ``Persona`` or ``Boss`` takes by omission rather than as null."""

    attributes: AttributeBlock
    resist: Resist


class SpawnOnlyFields(TypedDict, total=False):
    """The keyword only a hostile ``Spawn`` takes by omission, not as null; ``Persona`` and ``Boss`` forbid it."""

    blow_type: DamageType


def blow_type_for(archetype: str) -> DamageType | None:
    """The type a hostile archetype's blows carry, or ``None`` for an untabled name: pure, ungated, draws nothing."""
    return BLOW_TYPE_BY_ARCHETYPE.get(archetype)


def derivation_enabled() -> bool:
    """Whether generation derives blocks: ``ISEKAI_SPAWN_ATTRIBUTES``, read at call time."""
    return settings.spawn_attributes


def hostile_fields(
    seed: int, floor: int, entity_id: str, archetype: str, answer: Answer | None = None
) -> StatBlockFields:
    """An ordinary hostile's block and resistance, keyed on its room or encounter entry, raised by any ``answer``."""
    fields = _fields(keyed_random(seed, floor, HOSTILE_KIND, entity_id), archetype, curves.attribute_base(floor))
    return fields if answer is None else apply_answer(fields, answer)


def boss_fields(
    seed: int, floor: int, boss_room: str, archetype: str, answer: Answer | None = None
) -> StatBlockFields:
    """The boss's block and resistance, keyed on its room, lifted onto the boss curve and raised by ``answer``."""
    fields = _fields(keyed_random(seed, floor, BOSS_KIND, boss_room), archetype, curves.boss_attribute_base(floor))
    return fields if answer is None else apply_answer(fields, answer)


def apply_answer(fields: StatBlockFields, answer: Answer) -> StatBlockFields:
    """``fields`` raised by the world's answer (RFC 0013 A5), a copy; ``fields`` itself is left as it was.

    The answered attribute gains ``ANSWER_ATTRIBUTE_STEP`` per strength,
    clamped to the attribute scale. A typed answer adds ``ANSWER_RESIST_STEP``
    per strength to that type's resistance, creating the key when the
    archetype resisted nothing of it and clamping at ``RESIST_MAX``; a raise
    only goes up, so there is no lower clamp. An untyped answer leaves
    ``resist`` exactly as it was, an absent key included. A hand-written
    ``dark`` or ``light`` answer raises like any other type: ``Resist``
    accepts all five, and ``floors.answer`` never derives one. ``fields``
    must carry ``attributes``, which every gate-on hostile and boss does.
    """
    raised = fields.copy()
    values = fields["attributes"].model_dump()
    values[answer.attribute] = _clamp(values[answer.attribute] + answer.strength * ANSWER_ATTRIBUTE_STEP)
    raised["attributes"] = AttributeBlock.model_validate(values)
    if answer.damage_type is not None:
        resist = dict(fields.get("resist", {}))
        resist[answer.damage_type] = min(
            RESIST_MAX, resist.get(answer.damage_type, 0.0) + answer.strength * ANSWER_RESIST_STEP
        )
        raised["resist"] = resist
    return raised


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
