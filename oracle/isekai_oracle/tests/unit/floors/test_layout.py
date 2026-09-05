"""The room graph is a pure function of ``(floor, seed)`` (RFC 0001 A7, D-FLOOR)."""

from __future__ import annotations

from collections import deque

import pytest

from isekai_oracle.contract.common import RoomKind
from isekai_oracle.floors import curves, layout

SEED = 20260905
FLOORS = [0, 1, 5, 12, 30]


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

    assert len(graph.rooms) == curves.chamber_count(floor) + 1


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
def test_exactly_one_entry_one_boss_and_one_checkpoint(floor: int) -> None:
    graph = layout.generate_layout(floor, SEED)
    kinds = [room.kind for room in graph.rooms]

    assert kinds.count(RoomKind.ENTRY) == 1
    assert kinds.count(RoomKind.BOSS) == 1
    assert kinds.count(RoomKind.CHECKPOINT) == 1
    assert graph.boss_room != graph.checkpoint_room


@pytest.mark.parametrize("floor", FLOORS)
def test_the_boss_sits_at_the_deepest_room(floor: int) -> None:
    """A boss relabels the deepest chamber rather than adding a room of its own."""
    graph = layout.generate_layout(floor, SEED)
    by_id = {room.id: room for room in graph.rooms}

    assert by_id[graph.boss_room].kind is RoomKind.BOSS
    assert by_id[graph.boss_room].depth == max(room.depth for room in graph.rooms)


@pytest.mark.parametrize("floor", FLOORS)
def test_the_entry_is_the_only_room_at_depth_zero(floor: int) -> None:
    graph = layout.generate_layout(floor, SEED)

    at_surface = [room for room in graph.rooms if room.depth == 0]
    assert len(at_surface) == 1
    assert at_surface[0].kind is RoomKind.ENTRY
