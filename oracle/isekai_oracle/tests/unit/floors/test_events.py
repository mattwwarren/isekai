"""Floor events are deterministic, bounded and placed in real rooms."""

from __future__ import annotations

import pytest

from isekai_oracle.contract.common import FloorEventKind, RoomKind
from isekai_oracle.floors import curves, events, layout

FLOORS = list(range(31))
SEEDS = (20260905, 1, 7, 424242, 99991, 20260906)


def _graph_and_stairs(floor: int, seed: int) -> tuple[layout.Layout, str]:
    """``Layout.boss_room`` is the farthest chamber, which is where the stairs stand."""
    graph = layout.generate_layout(floor, seed)
    return graph, graph.boss_room


def test_floor_zero_has_no_event_rooms() -> None:
    graph = layout.generate_layout(0, 20260905)

    assert events.generate_events(0, 20260905, graph, graph.boss_room) == []


def test_deeper_events_are_deterministic_and_avoid_entry_and_boss() -> None:
    graph = layout.generate_layout(12, 20260905)

    generated = events.generate_events(12, 20260905, graph, graph.boss_room)
    repeated = events.generate_events(12, 20260905, graph, graph.boss_room)
    by_id = {room.id: room for room in graph.rooms}

    assert generated == repeated
    assert 1 <= len(generated) <= 2
    assert all(event.kind in set(FloorEventKind) for event in generated)
    assert all(by_id[event.room].kind not in {RoomKind.ENTRY, RoomKind.BOSS} for event in generated)


def test_a_different_seed_can_change_the_event_roll() -> None:
    graph_a = layout.generate_layout(9, 20260905)
    graph_b = layout.generate_layout(9, 20260906)

    assert events.generate_events(9, 20260905, graph_a, graph_a.boss_room) != events.generate_events(
        9, 20260906, graph_b, graph_b.boss_room
    )


@pytest.mark.parametrize("seed", SEEDS)
@pytest.mark.parametrize("floor", [floor for floor in FLOORS if floor % 10 != 5])
def test_miniboss_events_never_roll_off_a_miniboss_floor(floor: int, seed: int) -> None:
    """A miniboss is a cadence beat, not a die roll (D-CADENCE)."""
    graph = layout.generate_layout(floor, seed)

    generated = events.generate_events(floor, seed, graph, graph.boss_room)

    assert all(event.kind is not FloorEventKind.MINIBOSS for event in generated)


@pytest.mark.parametrize("floor", [5, 15, 25])
def test_miniboss_events_are_reachable_on_a_miniboss_floor(floor: int) -> None:
    """The gate must admit as well as exclude, or it is indistinguishable from deleting the kind."""
    rolled = [
        event.kind
        for seed in range(40)
        for event in events.generate_events(floor, seed, *_graph_and_stairs(floor, seed))
    ]

    assert FloorEventKind.MINIBOSS in rolled


@pytest.mark.parametrize("seed", SEEDS)
@pytest.mark.parametrize("floor", FLOORS)
def test_no_event_ever_lands_in_the_stairs_room(floor: int, seed: int) -> None:
    """The way down is never also a shop, a fire or a fight -- on a boss floor or off one."""
    graph = layout.generate_layout(floor, seed)
    stairs_room = graph.boss_room

    generated = events.generate_events(floor, seed, graph, stairs_room)

    assert all(event.room != stairs_room for event in generated)
    assert curves.is_boss_floor(floor) == any(room.kind is RoomKind.BOSS for room in graph.rooms)
