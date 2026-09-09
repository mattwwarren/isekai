"""Floor events are deterministic, bounded and placed in real rooms."""

from isekai_oracle.contract.common import FloorEventKind, RoomKind
from isekai_oracle.floors import events, layout


def test_floor_zero_has_no_event_rooms() -> None:
    graph = layout.generate_layout(0, 20260905)

    assert events.generate_events(0, 20260905, graph) == []


def test_deeper_events_are_deterministic_and_avoid_entry_and_boss() -> None:
    graph = layout.generate_layout(12, 20260905)

    generated = events.generate_events(12, 20260905, graph)
    repeated = events.generate_events(12, 20260905, graph)
    by_id = {room.id: room for room in graph.rooms}

    assert generated == repeated
    assert 1 <= len(generated) <= 2
    assert all(event.kind in set(FloorEventKind) for event in generated)
    assert all(by_id[event.room].kind not in {RoomKind.ENTRY, RoomKind.BOSS} for event in generated)


def test_a_different_seed_can_change_the_event_roll() -> None:
    graph_a = layout.generate_layout(9, 20260905)
    graph_b = layout.generate_layout(9, 20260906)

    assert events.generate_events(9, 20260905, graph_a) != events.generate_events(9, 20260906, graph_b)
