"""An assembled floor must satisfy the contract both processes validate against.

Pydantic accepting the object is only half the check: ``contract/schema/floor.json``
is the source of truth and Godot validates against it directly, so the assembled
document is round-tripped through JSON Schema here as well.
"""

from __future__ import annotations

import pytest

from isekai_oracle.contract import validate
from isekai_oracle.contract.common import ActorKind, FloorEventKind, RoomKind, RumorAbout
from isekai_oracle.floors import curves, events, layout, personas, roster, rumors
from isekai_oracle.floors.persona_source import RecordedPersonaSource
from isekai_oracle.tests.helpers.persona_allotment import admitting_previous
from isekai_oracle.tests.helpers.stat_blocks import hostiles_of
from isekai_oracle.tests.unit.floors.conftest import (
    SEED,
    SEED_CORPUS,
    WORLD,
    _build,
    _build_remembered,
    _first_seed_with_a_miniboss,
)

FLOORS = [0, 1, 4, 5, 7, 10, 15, 22, 30]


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

    assert document.checkpoint in room_ids
    assert document.stairs_room in room_ids
    if document.boss is not None:
        assert document.boss.room in room_ids
    assert all(spawn.room in room_ids for spawn in document.spawns)
    assert all(persona.room in room_ids for persona in document.personas)
    assert all(left in room_ids and right in room_ids for left, right in document.edges)


@pytest.mark.parametrize("floor", FLOORS)
def test_the_checkpoint_and_boss_rooms_carry_their_kinds(floor: int, source: RecordedPersonaSource) -> None:
    document = _build(floor, source)
    by_id = {room.id: room for room in document.rooms}

    assert by_id[document.checkpoint].kind is RoomKind.CHECKPOINT
    if document.boss is not None:
        assert by_id[document.boss.room].kind is RoomKind.BOSS
        assert by_id[document.stairs_room].kind is RoomKind.BOSS
    else:
        assert by_id[document.stairs_room].kind is RoomKind.CHAMBER


@pytest.mark.parametrize("floor", FLOORS)
def test_depth_drives_the_telegraph_tiers(floor: int, source: RecordedPersonaSource) -> None:
    document = _build(floor, source)
    hostiles = hostiles_of(document)

    assert bool(hostiles) is not curves.is_boss_floor(floor)
    assert all(spawn.telegraph_tier == curves.hostile_telegraph_tier(floor) for spawn in hostiles)
    assert all(spawn.count == curves.hostiles_per_room(floor) for spawn in hostiles)
    if document.boss is not None:
        assert document.boss.telegraph_tier == curves.boss_telegraph_tier(floor)


@pytest.mark.parametrize("floor", FLOORS)
def test_rotation_zero_holds_no_persona_and_no_persona_spawn(floor: int, source: RecordedPersonaSource) -> None:
    """RFC 0019 A1 (#1094): rotation zero is never inhabited."""
    document = _build(floor, source)

    assert document.personas == []
    assert all(spawn.persona_id is None for spawn in document.spawns)


@pytest.mark.parametrize("floor", FLOORS)
def test_every_persona_has_a_neutral_spawn_that_names_it(floor: int, source: RecordedPersonaSource) -> None:
    """Under an admitting previous run, rotation one holds its draw, each persona placed by a neutral spawn."""
    document = _build_remembered(floor, source, admitting_previous(), rotation=1)
    persona_spawns = {spawn.persona_id: spawn for spawn in document.spawns if spawn.persona_id is not None}

    assert len(document.personas) == curves.persona_count(SEED, 1, floor, admitted=True)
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
def test_no_floors_entry_room_ever_gets_a_hostile_spawn(floor: int, source: RecordedPersonaSource) -> None:
    """Every floor's entry room holds no hostile spawn, so an arriving party is never ambushed on
    landing. General to every floor rather than hub-specific: the hub (D-HUB) is floor zero's entry
    room alone, and this rule covers the entry room of floor thirty just the same.
    """
    document = _build(floor, source)
    by_id = {room.id: room for room in document.rooms}

    assert all(
        by_id[spawn.room].kind is not RoomKind.ENTRY
        for spawn in document.spawns
        if spawn.actor_kind is ActorKind.HOSTILE
    )


def test_floor_zero_still_places_a_hostile_beyond_its_own_entry_room(source: RecordedPersonaSource) -> None:
    """D-HUB scopes safety to the entry room, not to the whole of floor zero (D-CADENCE): floor zero
    is an ordinary combat floor, and the first body a player meets is a husk in its second room.
    """
    document = _build(0, source)
    by_id = {room.id: room for room in document.rooms}

    beyond_the_entry = [
        spawn
        for spawn in document.spawns
        if spawn.actor_kind is ActorKind.HOSTILE and by_id[spawn.room].kind is not RoomKind.ENTRY
    ]

    assert beyond_the_entry


@pytest.mark.parametrize("floor", FLOORS)
@pytest.mark.usefixtures("two_personas_per_floor")
def test_personas_hold_only_rumors_from_this_floors_pool(floor: int, source: RecordedPersonaSource) -> None:
    document = _build(floor, source)
    pool_ids = {rumor.id for rumor in document.rumors}

    assert len(document.rumors) == curves.rumor_count(floor)
    for persona in document.personas:
        assert set(persona.rumors) <= pool_ids


@pytest.mark.parametrize("floor", FLOORS)
def test_a_persona_free_floor_holds_no_rumor(floor: int, source: RecordedPersonaSource) -> None:
    """Rumors follow their carriers (RFC 0019 A3): rotation zero holds no adventurer, so no rumor."""
    document = _build(floor, source)

    assert document.personas == []
    assert document.rumors == []


@pytest.mark.parametrize("floor", FLOORS)
def test_every_room_carries_the_size_its_own_key_derives(floor: int, source: RecordedPersonaSource) -> None:
    """Assembly must not be a second place a size can come from (see floors.keyed_rng)."""
    document = _build(floor, source)

    for room in document.rooms:
        assert (room.w, room.h) == layout.room_size(SEED, floor, room.id, room.kind)


@pytest.mark.parametrize("floor", FLOORS)
@pytest.mark.usefixtures("two_personas_per_floor")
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
def test_the_boss_carries_the_floors_stat_curves_only_on_a_boss_floor(
    floor: int, source: RecordedPersonaSource
) -> None:
    document = _build(floor, source)

    if curves.is_boss_floor(floor):
        assert document.boss is not None
        assert document.boss.hp_max == curves.boss_hp_max(floor)
        assert document.boss.will_max == curves.boss_will_max(floor)
    else:
        assert document.boss is None


@pytest.mark.parametrize("floor", FLOORS)
def test_every_hostile_spawn_carries_the_fodder_curve_toughness_and_telegraph(
    floor: int, source: RecordedPersonaSource
) -> None:
    """D-FODDER reaches the assembled document, not just ``curves``."""
    document = _build(floor, source)
    hostiles = hostiles_of(document)

    assert bool(hostiles) is not curves.is_boss_floor(floor)
    for spawn in hostiles:
        assert spawn.hp_max == curves.hostile_hp_max(floor)
        assert spawn.strike_power == curves.hostile_strike_power(floor)
        assert spawn.telegraph_tier == curves.hostile_telegraph_tier(floor)
        if floor <= curves.FODDER_FLOOR_MAX:
            assert (spawn.hp_max, spawn.strike_power, spawn.telegraph_tier) == (30, 9, 0)


@pytest.mark.parametrize("floor", FLOORS)
def test_floors_zero_to_four_carry_two_more_chambers_than_the_base_curve(
    floor: int, source: RecordedPersonaSource
) -> None:
    document = _build(floor, source)

    assert len(document.rooms) - 1 == curves.effective_chamber_count(floor)


@pytest.mark.parametrize("floor", FLOORS)
def test_the_floor_carries_its_heal_setting_and_names_where_the_stairs_stand(
    floor: int, source: RecordedPersonaSource
) -> None:
    document = _build(floor, source)
    by_id = {room.id: room for room in document.rooms}

    assert document.heal_on_kill == curves.heal_on_kill(floor)
    assert (document.boss is not None) == curves.is_boss_floor(floor)
    assert document.respawn_after_ticks == curves.RESPAWN_AFTER_TICKS_DEFAULT
    if document.boss is not None:
        assert document.stairs_room == document.boss.room
    else:
        stairs = by_id[document.stairs_room]
        assert stairs.depth == max(room.depth for room in document.rooms)
        assert stairs.kind is RoomKind.CHAMBER


@pytest.mark.parametrize("floor", FLOORS)
def test_no_floor_event_ever_lands_in_the_stairs_room(floor: int, source: RecordedPersonaSource) -> None:
    document = _build(floor, source)

    assert all(event.room != document.stairs_room for event in document.events)


@pytest.mark.parametrize("floor", [floor for floor in FLOORS if floor % 10 != 5])
def test_a_miniboss_never_appears_off_a_miniboss_floor(floor: int, source: RecordedPersonaSource) -> None:
    document = _build(floor, source)

    assert all(event.kind is not FloorEventKind.MINIBOSS for event in document.events)


@pytest.mark.parametrize("floor", [0, 1, 4, 7, 22])
@pytest.mark.usefixtures("two_personas_per_floor")
def test_a_bossless_floor_reaches_the_no_boss_rumor_template(floor: int, source: RecordedPersonaSource) -> None:
    document = _build(floor, source)

    assert document.boss is None
    about_floor = [rumor for rumor in document.rumors if rumor.about is RumorAbout.FLOOR]
    assert about_floor
    assert all(rumor.text == rumors.FLOOR_TEMPLATE_NO_BOSS.format(n=floor) for rumor in about_floor)


@pytest.mark.parametrize("floor", [5, 15])
@pytest.mark.usefixtures("two_personas_per_floor")
def test_a_miniboss_floors_rumor_names_the_boss_below_by_name(floor: int, source: RecordedPersonaSource) -> None:
    document = _build(floor, source)
    below_floor = floor + (curves.BOSS_FLOOR_INTERVAL - curves.MINIBOSS_FLOOR_OFFSET)
    name, _ = roster.boss_identity(SEED, below_floor)

    about_floor = [rumor for rumor in document.rumors if rumor.about is RumorAbout.FLOOR]
    assert about_floor
    for rumor in about_floor:
        assert rumor.text == rumors.FLOOR_TEMPLATE_BOSS_BELOW.format(n=below_floor, boss_name=name)
        assert rumor.subject == str(below_floor)


@pytest.mark.usefixtures("two_personas_per_floor")
def test_at_least_one_persona_ends_up_holding_a_rumor(source: RecordedPersonaSource) -> None:
    """Otherwise the shared-world seam would be structurally present but always empty."""
    document = _build(7, source)

    assert any(persona.rumors for persona in document.personas)


@pytest.mark.usefixtures("two_personas_per_floor")
def test_a_rolled_miniboss_is_the_named_bravest_end_to_end(source: RecordedPersonaSource) -> None:
    """D-BRAVEST: a name nobody on the floor holds, a will off the curve, a shipped figure."""
    seed = _first_seed_with_a_miniboss(5, source)
    document = _build(5, source, seed=seed)

    [bravest] = [event for event in document.events if event.kind is FloorEventKind.MINIBOSS]

    assert bravest.name is not None
    assert bravest.name not in {persona.name for persona in document.personas}
    assert bravest.will_max is not None
    assert bravest.will_max > 0
    assert bravest.will_max == curves.miniboss_will_max(5)
    assert bravest.motif_id in events.MOTIF_IDS
    assert any(bravest.name in rumor.text for rumor in document.rumors)


def test_a_floor_with_the_bravest_is_deterministic_end_to_end(source: RecordedPersonaSource) -> None:
    seed = _first_seed_with_a_miniboss(5, source)

    assert _build(5, source, seed=seed) == _build(5, source, seed=seed)


@pytest.mark.parametrize("seed", SEED_CORPUS)
@pytest.mark.parametrize("floor", [10, 20, 30])
def test_a_boss_floor_document_carries_no_hostile_spawn_and_keeps_its_neutral_bodies(
    floor: int, seed: int, source: RecordedPersonaSource
) -> None:
    """D-CADENCE as amended by #1043: the boss is a boss floor's only hostile body."""
    document = _build(floor, source, seed=seed)
    admitted = _build_remembered(floor, source, admitting_previous(), rotation=1, seed=seed)
    persona_spawns = [spawn for spawn in admitted.spawns if spawn.persona_id is not None]

    assert hostiles_of(document) == []
    assert document.boss is not None
    assert document.personas == []
    assert all(spawn.actor_kind is ActorKind.NEUTRAL for spawn in document.spawns)
    assert hostiles_of(admitted) == []
    assert len(persona_spawns) == len(admitted.personas) == curves.persona_count(seed, 1, floor, admitted=True)
    assert all(spawn.actor_kind is ActorKind.NEUTRAL for spawn in admitted.spawns)


MINIBOSS_SWEEP_SEEDS = tuple(range(40))


@pytest.mark.parametrize("floor", [5, 15, 25])
def test_a_miniboss_events_room_carries_no_hostile(floor: int, source: RecordedPersonaSource) -> None:
    """D-CADENCE as amended by #1043: the miniboss's room is vacated, and every other chamber keeps its pack.

    A room holding a shop, firepit or social event is an ordinary chamber here and
    keeps its pack. Since #1176 only a stored floor can carry one.
    """
    landed = 0
    for seed in MINIBOSS_SWEEP_SEEDS:
        document = _build(floor, source, seed=seed)
        vacated = {event.room for event in document.events if event.kind is FloorEventKind.MINIBOSS}
        landed += bool(vacated)
        chambers = {room.id for room in document.rooms if room.kind is RoomKind.CHAMBER}
        hostile_rooms = [spawn.room for spawn in hostiles_of(document)]

        assert not vacated & set(hostile_rooms), seed
        assert sorted(hostile_rooms) == sorted(chambers - vacated), seed
    assert landed > 0
