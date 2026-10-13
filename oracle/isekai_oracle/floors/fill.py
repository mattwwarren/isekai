"""Serve a stored floor with the contract fields it predates filled in, in memory (D-FLOOR).

A stored document is immutable; this module never writes one. ``read_floor``
adds only the fields a legacy row is missing, each derived from its own key
through the same keyed functions generation calls, and leaves every field
already present byte-identical. The same fill is what
``floors.document_migration`` persists under an audit and what the writers in
``floors.writers`` apply before they move anything, which is why
``fill_missing_fields`` and ``fill_persona`` are public.
"""

from __future__ import annotations

import logging
from typing import Any

from sqlalchemy.ext.asyncio import AsyncSession

from isekai_oracle.contract.common import ActorKind, FloorEventKind, RoomKind
from isekai_oracle.contract.floor import RESPAWN_AFTER_TICKS_FIELD, Floor, Persona
from isekai_oracle.core.logging import get_logging_context
from isekai_oracle.floors import curves, layout, turn
from isekai_oracle.floors import events as events_module
from isekai_oracle.floors import personas as personas_module
from isekai_oracle.floors.store import read_record

LOGGER = logging.getLogger(__name__)

# The seconds-valued field `respawn_after_s` was replaced (RFC 0009 B3). It is
# read by the fill path, which `read_floor` serves in memory and
# `floors.document_migration` persists.
LEGACY_RESPAWN_AFTER_S = "respawn_after_s"


class FloorMigrationRequiredError(RuntimeError):
    """A stored floor must be migrated before the strict contract read can serve it."""

    def __init__(self, world: str, floor: int) -> None:
        super().__init__(f"floor {floor} in world {world} requires the explicit floor migration before it can be read")


def _fill_room(stored_room: dict[str, Any], seed: int, floor: int) -> tuple[dict[str, Any], bool]:
    """Fill ``w``/``h`` independently -- a room stored with only one must not have it clobbered."""
    missing_w = "w" not in stored_room
    missing_h = "h" not in stored_room
    if not missing_w and not missing_h:
        return stored_room, False
    room = dict(stored_room)
    derived_w, derived_h = layout.room_size(seed, floor, room["id"], RoomKind(room["kind"]))
    if missing_w:
        room["w"] = derived_w
    if missing_h:
        room["h"] = derived_h
    return room, True


def fill_persona(stored_persona: dict[str, Any], seed: int, floor: int) -> tuple[dict[str, Any], bool]:
    """Fill disposition/will_max/hp_max independently, each from its own presence check."""
    missing_disposition = "disposition" not in stored_persona
    missing_will_max = "will_max" not in stored_persona
    missing_hp_max = "hp_max" not in stored_persona
    if not (missing_disposition or missing_will_max or missing_hp_max):
        return stored_persona, False
    persona = dict(stored_persona)
    if missing_disposition:
        persona["disposition"] = personas_module.persona_disposition(seed, floor, persona["id"], persona["archetype"])
    if missing_will_max:
        persona["will_max"] = curves.persona_will_max(floor)
    if missing_hp_max:
        persona["hp_max"] = curves.persona_hp_max(floor)
    return persona, True


def _fill_boss(stored_boss: dict[str, Any], floor: int) -> tuple[dict[str, Any], bool]:
    """Fill hp_max/will_max independently, each from its own presence check."""
    missing_hp = "hp_max" not in stored_boss
    missing_will = "will_max" not in stored_boss
    if not missing_hp and not missing_will:
        return stored_boss, False
    boss = dict(stored_boss)
    if missing_hp:
        boss["hp_max"] = curves.boss_hp_max(floor)
    if missing_will:
        boss["will_max"] = curves.boss_will_max(floor)
    return boss, True


def _fill_spawn(stored_spawn: dict[str, Any], floor: int) -> tuple[dict[str, Any], bool]:
    """Fill hp_max/strike_power independently, each from its own presence check.

    A hostile's pair comes from the floor's D-FODDER curves, which is the same
    arithmetic ``roster.generate_roster`` runs; anything else keeps the flat
    numbers a persona's neutral spawn is generated with. Neither depends on the
    spawn's own key -- both are pure functions of ``floor`` -- so there is no
    stream to draw from and nothing for generation and fill to disagree about.
    """
    missing_hp = "hp_max" not in stored_spawn
    missing_strike = "strike_power" not in stored_spawn
    if not missing_hp and not missing_strike:
        return stored_spawn, False
    hostile = stored_spawn.get("actor_kind") == ActorKind.HOSTILE.value
    spawn = dict(stored_spawn)
    if missing_hp:
        spawn["hp_max"] = curves.hostile_hp_max(floor) if hostile else curves.HOSTILE_HP_MAX_DEFAULT
    if missing_strike:
        spawn["strike_power"] = curves.hostile_strike_power(floor) if hostile else curves.HOSTILE_STRIKE_POWER_DEFAULT
    return spawn, True


_BRAVEST_FIELDS = ("name", "will_max", "motif_id")


def _missing_bravest_fields(stored_event: dict[str, Any]) -> list[str]:
    """The D-BRAVEST fields a stored miniboss predates; always none for any other kind."""
    if stored_event["kind"] != FloorEventKind.MINIBOSS.value:
        return []
    return [field for field in _BRAVEST_FIELDS if field not in stored_event]


def _fill_bravest(
    stored_event: dict[str, Any], missing: list[str], seed: int, floor: int, existing: list[Persona]
) -> dict[str, Any]:
    """Fill each missing field independently; the copy is rewritten only alongside a newly drawn name."""
    derived = events_module.bravest_fields(seed, floor, stored_event["id"], existing)
    event = dict(stored_event)
    for field in missing:
        event[field] = derived[field]
    if "name" in missing:
        event["title"] = derived["title"]
        event["text"] = derived["text"]
    return event


def _fill_events(
    stored_events: list[dict[str, Any]], people: list[dict[str, Any]], seed: int, floor: int
) -> tuple[list[dict[str, Any]], list[str]]:
    """Fill every stored miniboss that predates D-BRAVEST, naming each filled event's id for the audit log."""
    floor_events = []
    filled_ids: list[str] = []
    # Validated lazily: only a miniboss needing a fill needs the collision check.
    existing_personas: list[Persona] | None = None
    for stored_event in stored_events:
        missing = _missing_bravest_fields(stored_event)
        if not missing:
            floor_events.append(stored_event)
            continue
        if existing_personas is None:
            existing_personas = [Persona.model_validate(persona) for persona in people]
        floor_events.append(_fill_bravest(stored_event, missing, seed, floor, existing_personas))
        filled_ids.append(stored_event["id"])
    return floor_events, filled_ids


def fill_missing_fields(
    document: dict[str, Any], seed: int, floor: int
) -> tuple[dict[str, Any], bool, dict[str, Any]]:
    """Add only the contract fields a stored document predates, deriving each from its own key.

    Keys already present are copied through untouched: a stored floor wins,
    as ``generate_floor`` treats a stored seed. Presence is checked key by key
    rather than by catching a ``ValidationError``, so a document that is
    invalid for some unrelated reason surfaces as an error instead of being
    silently "repaired". An entity needing no fill is appended by reference,
    not copied, so the steady-state (already-filled) case -- the common one on
    this GET hot path -- does no extra per-request allocation.

    The third return value names which entities were actually filled, for the
    caller's audit log -- a bare "something changed" boolean can't tell a
    future reader which rooms or personas gained values. Spawns are named by
    position rather than by id, because a spawn entry has none.
    """
    changed = False
    events_missing = "events" not in document
    changed = changed or events_missing
    filled_room_ids: list[str] = []
    filled_persona_ids: list[str] = []

    rooms = []
    for stored_room in document["rooms"]:
        room, room_changed = _fill_room(stored_room, seed, floor)
        if room_changed:
            changed = True
            filled_room_ids.append(room["id"])
        rooms.append(room)

    people = []
    for stored_persona in document["personas"]:
        persona, persona_changed = fill_persona(stored_persona, seed, floor)
        if persona_changed:
            changed = True
            filled_persona_ids.append(persona["id"])
        people.append(persona)

    floor_events, filled_miniboss_event_ids = _fill_events(document.get("events", []), people, seed, floor)
    changed = changed or bool(filled_miniboss_event_ids)

    spawns = []
    filled_spawn_indices: list[int] = []
    for index, stored_spawn in enumerate(document["spawns"]):
        spawn, spawn_changed = _fill_spawn(stored_spawn, floor)
        if spawn_changed:
            changed = True
            filled_spawn_indices.append(index)
        spawns.append(spawn)

    # A floor off the boss cadence carries no `boss` at all (D-CADENCE), and an
    # absent boss stays absent: there is nothing to fill and nothing to invent.
    has_boss = "boss" in document
    boss, boss_filled = _fill_boss(document["boss"], floor) if has_boss else ({}, False)
    changed = changed or boss_filled

    heal_on_kill_missing = "heal_on_kill" not in document
    stairs_room_missing = "stairs_room" not in document
    respawn_after_ticks_missing = RESPAWN_AFTER_TICKS_FIELD not in document
    # RFC 0009 B3 renamed the field from seconds to ticks; the old key is not in
    # the contract any more, so a document still carrying it has to lose it.
    legacy_respawn_present = LEGACY_RESPAWN_AFTER_S in document
    changed = (
        changed or heal_on_kill_missing or stairs_room_missing or respawn_after_ticks_missing or legacy_respawn_present
    )

    if not changed:
        return document, False, {}

    delta = {
        "filled_room_ids": filled_room_ids,
        "filled_persona_ids": filled_persona_ids,
        "filled_spawn_indices": filled_spawn_indices,
        "boss_filled": boss_filled,
        "events_filled": events_missing,
        "filled_miniboss_event_ids": filled_miniboss_event_ids,
        "heal_on_kill_filled": heal_on_kill_missing,
        "stairs_room_filled": stairs_room_missing,
        "respawn_after_ticks_filled": respawn_after_ticks_missing,
        "legacy_respawn_after_s_migrated": legacy_respawn_present,
    }
    # The already-filled boss, so a document predating both fields still lands
    # the stairs on a room that exists rather than on a missing key. A bossless
    # document has no such fallback and never needs one: it is generated with a
    # `stairs_room` from the start, so only a legacy boss floor can reach here
    # short of one. A document with neither key is not a legacy shape at all --
    # nothing generates or backfills into that state -- so it is named as a
    # violation here instead of falling through to `boss["room"]`'s KeyError.
    if stairs_room_missing and not has_boss:
        msg = f"floor {floor} document is missing both 'boss' and 'stairs_room' -- cannot backfill stairs_room"
        raise ValueError(msg)
    stairs_room = boss["room"] if stairs_room_missing else document["stairs_room"]
    filled = {
        **document,
        "rooms": rooms,
        "personas": people,
        "spawns": spawns,
        "heal_on_kill": document.get("heal_on_kill", curves.heal_on_kill(floor)),
        "stairs_room": stairs_room,
        RESPAWN_AFTER_TICKS_FIELD: document.get(RESPAWN_AFTER_TICKS_FIELD, _legacy_respawn_after_ticks(document)),
        "events": floor_events,
    }
    filled.pop(LEGACY_RESPAWN_AFTER_S, None)
    if has_boss:
        filled["boss"] = boss
    return filled, True, delta


def _legacy_respawn_after_ticks(document: dict[str, Any]) -> int:
    """A document written in seconds keeps its own wait, converted; one with no wait gets the default."""
    if LEGACY_RESPAWN_AFTER_S not in document:
        return curves.RESPAWN_AFTER_TICKS_DEFAULT
    return round(float(document[LEGACY_RESPAWN_AFTER_S]) * curves.TICKS_PER_LEGACY_SECOND)


async def read_floor(session: AsyncSession, world: str, floor: int, rotation: int | None = None) -> Floor | None:
    """Return ``(world, rotation, floor)``'s document, filling in-memory anything a legacy row predates.

    ``rotation`` of ``None`` is the world's current rotation
    (``floors.turn.current_rotation``, which never waits) -- the contract for a
    reader that resolves by event id, which carries no rotation. A reader that
    resolves by persona id passes the rotation the id carries. Never generates:
    a miss is ``None``.

    The fill is served, never written back here -- the player may already be
    standing on this floor, and a read is not the place to take a row lock or
    grow the audit log. ``migrate_floor_document``/``migrate_all_floor_documents``
    (fronted by ``python -m isekai_oracle.floors.migrate``) are the only path
    that persists a fill, each under its own durable before/after audit a read
    has no reason to create. A document that is invalid for a reason the fill
    cannot repair (missing both ``boss`` and ``stairs_room``, or otherwise not
    shaped like a floor at all) still raises ``FloorMigrationRequiredError``,
    since serving a guess there would be inventing state, not filling it.
    """
    served = rotation if rotation is not None else await turn.current_rotation(session, world)
    record = await read_record(session, world, floor, served)
    if record is None:
        return None
    try:
        filled, changed, delta = fill_missing_fields(record.document, record.seed, floor)
        if not changed:
            return Floor.model_validate(record.document)
        validated = Floor.model_validate(filled)
    except (KeyError, TypeError, ValueError) as exc:
        raise FloorMigrationRequiredError(world, floor) from exc
    LOGGER.warning(
        "floor_document_filled",
        extra={
            **get_logging_context(),
            "world": world,
            "floor": floor,
            "rotation": record.rotation,
            "seed": record.seed,
            **delta,
        },
    )
    return validated
