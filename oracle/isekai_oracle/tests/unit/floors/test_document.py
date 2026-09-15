"""An assembled floor must satisfy the contract both processes validate against.

Pydantic accepting the object is only half the check: ``contract/schema/floor.json``
is the source of truth and Godot validates against it directly, so the assembled
document is round-tripped through JSON Schema here as well.
"""

from __future__ import annotations

import pytest

from isekai_oracle.contract import validate
from isekai_oracle.contract.common import ActorKind, RoomKind
from isekai_oracle.contract.floor import Floor
from isekai_oracle.floors import curves, layout, personas
from isekai_oracle.floors.document import build_floor_document
from isekai_oracle.floors.persona_source import RecordedPersonaSource

SEED = 20260905
WORLD = "world-1"
FLOORS = [0, 1, 7, 22]


@pytest.fixture
def source() -> RecordedPersonaSource:
    return RecordedPersonaSource()


def _build(floor: int, source: RecordedPersonaSource, seed: int = SEED) -> Floor:
    return build_floor_document(WORLD, floor, seed, source)


@pytest.mark.parametrize("floor", FLOORS)
def test_the_assembled_document_satisfies_the_json_schema(floor: int, source: RecordedPersonaSource) -> None:
    document = _build(floor, source)

    check = validate.check_document("floor", document.model_dump(mode="json"))

    assert check.schema_valid, check.detail
    assert check.pydantic_valid, check.detail


@pytest.mark.parametrize("floor", FLOORS)
def test_generation_is_deterministic_end_to_end(floor: int, source: RecordedPersonaSource) -> None:
    assert _build(floor, source) == _build(floor, source)


def test_a_different_seed_produces_a_different_floor(source: RecordedPersonaSource) -> None:
    assert _build(7, source) != _build(7, source, seed=SEED + 1)


@pytest.mark.parametrize("floor", FLOORS)
def test_the_document_reports_the_world_floor_and_seed_it_was_built_from(
    floor: int, source: RecordedPersonaSource
) -> None:
    document = _build(floor, source)

    assert document.world == WORLD
    assert document.floor == floor
    assert document.seed == SEED
    assert document.id == f"floor:{WORLD}:{floor}"


@pytest.mark.parametrize("floor", FLOORS)
def test_every_room_reference_points_at_a_room_on_this_floor(floor: int, source: RecordedPersonaSource) -> None:
    document = _build(floor, source)
    room_ids = {room.id for room in document.rooms}

    assert document.boss is not None
    assert document.checkpoint in room_ids
    assert document.stairs_room in room_ids
    assert document.boss.room in room_ids
    assert all(spawn.room in room_ids for spawn in document.spawns)
    assert all(persona.room in room_ids for persona in document.personas)
    assert all(left in room_ids and right in room_ids for left, right in document.edges)


@pytest.mark.parametrize("floor", FLOORS)
def test_the_checkpoint_and_boss_rooms_carry_their_kinds(floor: int, source: RecordedPersonaSource) -> None:
    document = _build(floor, source)
    by_id = {room.id: room for room in document.rooms}

    assert document.boss is not None
    assert by_id[document.checkpoint].kind is RoomKind.CHECKPOINT
    assert by_id[document.boss.room].kind is RoomKind.BOSS


@pytest.mark.parametrize("floor", FLOORS)
def test_depth_drives_the_telegraph_tiers(floor: int, source: RecordedPersonaSource) -> None:
    document = _build(floor, source)
    hostiles = [spawn for spawn in document.spawns if spawn.actor_kind is ActorKind.HOSTILE]

    assert hostiles
    assert all(spawn.telegraph_tier == curves.telegraph_tier(floor) for spawn in hostiles)
    assert all(spawn.count == curves.hostiles_per_room(floor) for spawn in hostiles)
    assert document.boss is not None
    assert document.boss.telegraph_tier == curves.boss_telegraph_tier(floor)


@pytest.mark.parametrize("floor", FLOORS)
def test_every_persona_has_a_neutral_spawn_that_names_it(floor: int, source: RecordedPersonaSource) -> None:
    document = _build(floor, source)
    persona_spawns = {spawn.persona_id: spawn for spawn in document.spawns if spawn.persona_id is not None}

    assert len(document.personas) == curves.persona_count(floor)
    assert set(persona_spawns) == {persona.id for persona in document.personas}
    for persona in document.personas:
        spawn = persona_spawns[persona.id]
        assert spawn.actor_kind is ActorKind.NEUTRAL
        assert spawn.archetype == "npc"
        assert spawn.telegraph_tier == 0
        assert spawn.count == 1
        assert spawn.room == persona.room


@pytest.mark.parametrize("floor", FLOORS)
def test_a_hostile_spawn_never_claims_a_persona(floor: int, source: RecordedPersonaSource) -> None:
    document = _build(floor, source)

    assert all(spawn.persona_id is None for spawn in document.spawns if spawn.actor_kind is ActorKind.HOSTILE)


@pytest.mark.parametrize("floor", FLOORS)
def test_the_hub_the_entry_room_never_gets_a_hostile_spawn(floor: int, source: RecordedPersonaSource) -> None:
    """D-HUB: no hostile spawn exists in a floor's entry room, including floor zero's."""
    document = _build(floor, source)
    by_id = {room.id: room for room in document.rooms}

    assert all(
        by_id[spawn.room].kind is not RoomKind.ENTRY
        for spawn in document.spawns
        if spawn.actor_kind is ActorKind.HOSTILE
    )


@pytest.mark.parametrize("floor", FLOORS)
def test_personas_hold_only_rumors_from_this_floors_pool(floor: int, source: RecordedPersonaSource) -> None:
    document = _build(floor, source)
    pool_ids = {rumor.id for rumor in document.rumors}

    assert len(document.rumors) == curves.rumor_count(floor)
    for persona in document.personas:
        assert set(persona.rumors) <= pool_ids


@pytest.mark.parametrize("floor", FLOORS)
def test_every_room_carries_the_size_its_own_key_derives(floor: int, source: RecordedPersonaSource) -> None:
    """Assembly must not be a second place a size can come from (see floors.keyed_rng)."""
    document = _build(floor, source)

    for room in document.rooms:
        assert (room.w, room.h) == layout.room_size(SEED, floor, room.id, room.kind)


@pytest.mark.parametrize("floor", FLOORS)
def test_every_persona_carries_its_keyed_disposition_and_the_floors_stat_curves(
    floor: int, source: RecordedPersonaSource
) -> None:
    document = _build(floor, source)

    assert document.personas
    for persona in document.personas:
        assert -1 <= persona.disposition <= 1
        assert persona.disposition == personas.persona_disposition(SEED, floor, persona.id, persona.archetype)
        assert persona.will_max == curves.persona_will_max(floor)
        assert persona.hp_max == curves.persona_hp_max(floor)


@pytest.mark.parametrize("floor", FLOORS)
def test_the_boss_carries_the_floors_stat_curves(floor: int, source: RecordedPersonaSource) -> None:
    document = _build(floor, source)

    assert document.boss is not None
    assert document.boss.hp_max == curves.boss_hp_max(floor)
    assert document.boss.will_max == curves.boss_will_max(floor)


@pytest.mark.parametrize("floor", FLOORS)
def test_every_spawn_carries_the_flat_toughness_s1_ships(floor: int, source: RecordedPersonaSource) -> None:
    """S1 is contract-only: one number for every floor. A1 replaces these with the real curves."""
    document = _build(floor, source)

    assert document.spawns
    for spawn in document.spawns:
        assert spawn.hp_max == 100
        assert spawn.strike_power == 12


@pytest.mark.parametrize("floor", FLOORS)
def test_the_floor_carries_its_heal_setting_and_names_where_the_stairs_stand(
    floor: int, source: RecordedPersonaSource
) -> None:
    document = _build(floor, source)

    assert document.boss is not None
    assert document.heal_on_kill == 1.0
    assert document.stairs_room == document.boss.room
    assert document.respawn_after_s == curves.RESPAWN_AFTER_S_DEFAULT


def test_at_least_one_persona_ends_up_holding_a_rumor(source: RecordedPersonaSource) -> None:
    """Otherwise the shared-world seam would be structurally present but always empty."""
    document = _build(7, source)

    assert any(persona.rumors for persona in document.personas)
