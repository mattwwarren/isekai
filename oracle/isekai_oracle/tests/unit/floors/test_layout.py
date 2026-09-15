"""The room graph is a pure function of ``(floor, seed)`` (RFC 0001 A7, D-FLOOR)."""

from __future__ import annotations

from collections import deque

import pytest

from isekai_oracle.contract.common import RoomKind
from isekai_oracle.floors import curves, layout

SEED = 20260905
FLOORS = [0, 1, 5, 10, 12, 30]
BOSS_FLOORS = [10, 20, 30]


def _reachable(graph: layout.Layout) -> set[str]:
    adjacency: dict[str, list[str]] = {room.id: [] for room in graph.rooms}
    for left, right in graph.edges:
        adjacency[left].append(right)
        adjacency[right].append(left)

    entry = next(room.id for room in graph.rooms if room.kind is RoomKind.ENTRY)
    seen = {entry}
    queue = deque([entry])
    while queue:
        for neighbour in adjacency[queue.popleft()]:
            if neighbour not in seen:
                seen.add(neighbour)
                queue.append(neighbour)
    return seen


@pytest.mark.parametrize("floor", FLOORS)
def test_the_same_seed_and_floor_rebuild_an_identical_graph(floor: int) -> None:
    assert layout.generate_layout(floor, SEED) == layout.generate_layout(floor, SEED)


def test_a_different_seed_builds_a_different_graph() -> None:
    """Not a probabilistic claim: these two seeds are pinned to disagree."""
    assert layout.generate_layout(5, SEED) != layout.generate_layout(5, SEED + 1)


def test_a_different_floor_builds_a_different_graph() -> None:
    assert layout.generate_layout(5, SEED) != layout.generate_layout(6, SEED)


@pytest.mark.parametrize("floor", FLOORS)
def test_room_count_is_the_entry_plus_the_chamber_curve(floor: int) -> None:
    graph = layout.generate_layout(floor, SEED)

    assert len(graph.rooms) == curves.effective_chamber_count(floor) + 1


@pytest.mark.parametrize("floor", FLOORS)
def test_every_room_is_reachable_from_the_entry(floor: int) -> None:
    graph = layout.generate_layout(floor, SEED)

    assert _reachable(graph) == {room.id for room in graph.rooms}


@pytest.mark.parametrize("floor", FLOORS)
def test_edge_count_is_a_spanning_tree_plus_the_loop_curve(floor: int) -> None:
    graph = layout.generate_layout(floor, SEED)

    assert len(graph.edges) == len(graph.rooms) - 1 + curves.extra_edges(floor)


@pytest.mark.parametrize("floor", FLOORS)
def test_no_edge_is_duplicated_or_reflexive(floor: int) -> None:
    graph = layout.generate_layout(floor, SEED)
    normalised = {tuple(sorted(edge)) for edge in graph.edges}

    assert len(normalised) == len(graph.edges)
    assert all(left != right for left, right in graph.edges)


@pytest.mark.parametrize("floor", FLOORS)
def test_room_ids_are_unique(floor: int) -> None:
    graph = layout.generate_layout(floor, SEED)

    assert len({room.id for room in graph.rooms}) == len(graph.rooms)


@pytest.mark.parametrize("floor", FLOORS)
def test_exactly_one_entry_one_checkpoint_and_a_boss_only_on_a_boss_floor(floor: int) -> None:
    graph = layout.generate_layout(floor, SEED)
    kinds = [room.kind for room in graph.rooms]

    assert kinds.count(RoomKind.ENTRY) == 1
    assert kinds.count(RoomKind.BOSS) == (1 if curves.is_boss_floor(floor) else 0)
    assert kinds.count(RoomKind.CHECKPOINT) == 1
    assert graph.boss_room != graph.checkpoint_room


@pytest.mark.parametrize("floor", FLOORS)
def test_the_farthest_chamber_sits_at_the_deepest_room_and_is_boss_kind_only_on_a_boss_floor(floor: int) -> None:
    """``boss_room`` always names the farthest chamber; D-CADENCE decides whether a boss stands in it."""
    graph = layout.generate_layout(floor, SEED)
    by_id = {room.id: room for room in graph.rooms}

    assert by_id[graph.boss_room].depth == max(room.depth for room in graph.rooms)
    expected = RoomKind.BOSS if curves.is_boss_floor(floor) else RoomKind.CHAMBER
    assert by_id[graph.boss_room].kind is expected


@pytest.mark.parametrize("floor", FLOORS)
def test_the_entry_is_the_only_room_at_depth_zero(floor: int) -> None:
    graph = layout.generate_layout(floor, SEED)

    at_surface = [room for room in graph.rooms if room.depth == 0]
    assert len(at_surface) == 1
    assert at_surface[0].kind is RoomKind.ENTRY


@pytest.mark.parametrize(
    ("kind", "expected"),
    [
        (RoomKind.ENTRY, layout.ENTRY_SIZE),
        (RoomKind.CHECKPOINT, layout.CHECKPOINT_SIZE),
    ],
)
@pytest.mark.parametrize("floor", FLOORS)
def test_a_fixed_kind_room_is_always_its_documented_size(
    floor: int, kind: RoomKind, expected: tuple[int, int]
) -> None:
    """Entry and checkpoint rooms are authored spaces, not seeded ones."""
    graph = layout.generate_layout(floor, SEED)
    room = next(room for room in graph.rooms if room.kind is kind)

    assert (room.w, room.h) == expected
    assert layout.room_size(SEED, floor, room.id, kind) == expected


@pytest.mark.parametrize("floor", BOSS_FLOORS)
def test_the_boss_room_is_always_its_documented_size(floor: int) -> None:
    """Split out from the fixed-size sweep above: only a boss floor has a boss room to measure."""
    graph = layout.generate_layout(floor, SEED)
    room = next(room for room in graph.rooms if room.kind is RoomKind.BOSS)

    assert (room.w, room.h) == layout.BOSS_SIZE
    assert layout.room_size(SEED, floor, room.id, RoomKind.BOSS) == layout.BOSS_SIZE


@pytest.mark.parametrize("floor", FLOORS)
def test_chamber_sizes_stay_within_the_seeded_range(floor: int) -> None:
    graph = layout.generate_layout(floor, SEED)
    chambers = [room for room in graph.rooms if room.kind is RoomKind.CHAMBER]

    assert chambers
    for room in chambers:
        assert layout.CHAMBER_WIDTH_MIN <= room.w <= layout.CHAMBER_WIDTH_MAX
        assert layout.CHAMBER_HEIGHT_MIN <= room.h <= layout.CHAMBER_HEIGHT_MAX


def test_room_size_is_deterministic_for_the_same_seed_floor_and_room_id() -> None:
    first = layout.room_size(SEED, 5, "room:3", RoomKind.CHAMBER)
    second = layout.room_size(SEED, 5, "room:3", RoomKind.CHAMBER)

    assert first == second


def test_two_chambers_on_one_floor_are_not_forced_to_the_same_size() -> None:
    """Otherwise the field would be a floor-level constant wearing a per-room name."""
    sizes = {layout.room_size(SEED, 5, f"room:{index}", RoomKind.CHAMBER) for index in range(6)}

    assert len(sizes) > 1


@pytest.mark.parametrize("chambers", [6, 9, 14])
def test_a_rooms_size_does_not_depend_on_how_many_other_rooms_the_floor_has(
    monkeypatch: pytest.MonkeyPatch, chambers: int
) -> None:
    """The direct regression test for drawing sizes from the shared stream.

    Widening the floor moves every draw in ``generate_layout``'s shared
    ``rng``, so which room ends up the boss or the checkpoint legitimately
    changes. A room's size must not: it has to stay exactly what the public
    keyed function returns for that room's own id and kind, which is only true
    if the draw never touched the shared stream.
    """
    monkeypatch.setattr(curves, "chamber_count", lambda _floor: chambers)
    graph = layout.generate_layout(5, SEED)

    assert len(graph.rooms) == chambers + 1
    for room in graph.rooms:
        assert (room.w, room.h) == layout.room_size(SEED, 5, room.id, room.kind)
