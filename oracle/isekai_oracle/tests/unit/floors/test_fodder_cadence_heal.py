"""D-FODDER, D-CADENCE and D-HEAL asserted over a seed corpus, not a pinned floor.

The three rules in RFC 0004 that this ticket lands are properties of *every*
generated floor, and a pinned example cannot tell a rule from a coincidence:
floor three happens to satisfy the old flat defaults numerically, which is
exactly how a fodder curve could ship broken and still look green. So each
test below sweeps a whole descent against several seeds.
"""

from __future__ import annotations

import pytest

from isekai_oracle.contract.common import FloorEventKind, RoomKind
from isekai_oracle.floors import curves
from isekai_oracle.floors.persona_source import RecordedPersonaSource
from isekai_oracle.tests.helpers.stat_blocks import hostiles_of
from isekai_oracle.tests.unit.floors.conftest import FLOOR_CORPUS, SEED_CORPUS, _build

FODDER_FLOORS = tuple(range(5))


@pytest.mark.parametrize("seed", SEED_CORPUS)
@pytest.mark.parametrize("floor", FODDER_FLOORS)
def test_fodder_floors_ship_flat_toughness_tier_zero_and_two_extra_chambers(
    floor: int, seed: int, source: RecordedPersonaSource
) -> None:
    document = _build(floor, source, seed=seed)
    hostiles = hostiles_of(document)

    assert hostiles
    for spawn in hostiles:
        assert (spawn.hp_max, spawn.strike_power, spawn.telegraph_tier) == (10, 9, 0)
        assert spawn.count == 3
    assert len(document.rooms) == curves.effective_chamber_count(floor) + 1
    assert len(document.rooms) == curves.chamber_count(floor) + curves.FODDER_EXTRA_CHAMBERS + 1


def test_floor_ten_meets_or_exceeds_the_players_starting_numbers() -> None:
    """The acceptance criterion the fodder band exists to lead up to, read off the curve.

    Floor ten is a boss floor and places no ordinary hostile (D-CADENCE as amended
    by #1043), so the curve is asserted directly and through floor eleven's packs.
    """
    assert curves.hostile_hp_max(10) >= 100
    assert curves.hostile_strike_power(10) >= 12


@pytest.mark.parametrize("seed", SEED_CORPUS)
def test_floor_eleven_meets_or_exceeds_the_players_starting_numbers(seed: int, source: RecordedPersonaSource) -> None:
    document = _build(11, source, seed=seed)
    hostiles = hostiles_of(document)

    assert hostiles
    assert all(spawn.hp_max >= 100 for spawn in hostiles)
    assert all(spawn.strike_power >= 12 for spawn in hostiles)


@pytest.mark.parametrize("seed", SEED_CORPUS)
def test_floor_ten_holds_no_ordinary_hostile(seed: int, source: RecordedPersonaSource) -> None:
    document = _build(10, source, seed=seed)

    assert hostiles_of(document) == []
    assert document.boss is not None


@pytest.mark.parametrize("seed", SEED_CORPUS)
@pytest.mark.parametrize("floor", FLOOR_CORPUS)
def test_cadence_gates_boss_entries_and_rooms_and_correctly_names_stairs_room(
    floor: int, seed: int, source: RecordedPersonaSource
) -> None:
    document = _build(floor, source, seed=seed)
    by_id = {room.id: room for room in document.rooms}
    boss_rooms = [room for room in document.rooms if room.kind is RoomKind.BOSS]

    assert (document.boss is not None) == curves.is_boss_floor(floor)
    assert len(boss_rooms) == (1 if curves.is_boss_floor(floor) else 0)
    if document.boss is not None:
        assert document.stairs_room == document.boss.room
        assert by_id[document.stairs_room].kind is RoomKind.BOSS
    else:
        stairs = by_id[document.stairs_room]
        assert stairs.kind is RoomKind.CHAMBER
        assert stairs.depth == max(room.depth for room in document.rooms)


@pytest.mark.parametrize("seed", SEED_CORPUS)
@pytest.mark.parametrize("floor", FLOOR_CORPUS)
def test_minibosses_only_ever_appear_on_five_modulo_ten_floors(
    floor: int, seed: int, source: RecordedPersonaSource
) -> None:
    document = _build(floor, source, seed=seed)

    rolled = [event for event in document.events if event.kind is FloorEventKind.MINIBOSS]
    assert not rolled or curves.is_miniboss_floor(floor)


@pytest.mark.parametrize("seed", SEED_CORPUS)
@pytest.mark.parametrize("floor", FLOOR_CORPUS)
def test_heal_on_kill_matches_its_tier_for_every_generated_floor(
    floor: int, seed: int, source: RecordedPersonaSource
) -> None:
    document = _build(floor, source, seed=seed)

    expected = 1.0 if floor <= 4 else (0.25 if curves.is_boss_floor(floor) else 0.5)
    assert document.heal_on_kill == expected
    assert document.heal_on_kill == curves.heal_on_kill(floor)


@pytest.mark.parametrize("seed", SEED_CORPUS)
@pytest.mark.parametrize("floor", FLOOR_CORPUS)
def test_no_event_lands_in_the_stairs_room_for_every_generated_floor(
    floor: int, seed: int, source: RecordedPersonaSource
) -> None:
    document = _build(floor, source, seed=seed)

    assert all(event.room != document.stairs_room for event in document.events)
