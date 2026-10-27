"""Dropping a duplicated loop edge moves nothing else on the floor (#864, A7).

``_loop_edges`` excluded tree pairs through a string-sorted tuple, which is not
the generator's index order, so ``("room:2", "room:10")`` could be drawn as a
loop edge over a tree edge on any floor of 11 rooms or more. The fix drops the
duplicate after the sample and puts nothing in its place: a duplicate repeats
an adjacency, so no BFS depth, no ``boss_room`` and so no boss identity moves,
and the sample call is untouched, so the checkpoint draw after it is the same.

The pins below were captured from the generator before the fix, over seeds
0..399 (outer, ascending) and boss floors 10..60 (inner, ascending) at
rotation 0: 2400 floors, 218 of which drew 225 duplicate edges between them.
Tests 1 to 3 are pins and pass on both sides of the fix; 4 to 6 state what the
drop changes.
"""

from __future__ import annotations

import functools
import hashlib
import random
from typing import NamedTuple

import pytest

from isekai_oracle.floors import curves, layout, roster
from isekai_oracle.tests.helpers.floor_edges import edge_offenders

BOSS_SWEEP_SEEDS = 400
BOSS_SWEEP_FLOORS = (10, 20, 30, 40, 50, 60)


class Pin(NamedTuple):
    boss_room: str
    checkpoint_room: str
    boss_name: str
    boss_archetype: str
    edge_count: int
    """Before the fix: ``rooms - 1 + extra``, the duplicates included."""
    dropped: tuple[tuple[str, str], ...]


PRE_FIX_PINS: dict[tuple[int, int], Pin] = {
    (40, 0): Pin("room:25", "room:4", "Tallow", "the-warden", 29, (("room:3", "room:10"),)),
    (30, 3): Pin("room:18", "room:9", "Sowder", "the-choirmaster", 25, (("room:9", "room:10"), ("room:9", "room:11"))),
    (40, 3): Pin("room:21", "room:3", "Tallow", "the-warden", 29, (("room:5", "room:20"),)),
    (10, 4): Pin("room:6", "room:9", "Petrel", "the-warden", 13, (("room:9", "room:10"),)),
    (20, 6): Pin("room:15", "room:2", "Nim", "the-kennel-master", 20, (("room:2", "room:13"),)),
    (30, 7): Pin("room:18", "room:13", "Tallow", "the-warden", 25, (("room:3", "room:13"),)),
    (50, 7): Pin("room:23", "room:17", "Vess", "the-kennel-master", 29, (("room:8", "room:13"),)),
    (20, 8): Pin("room:16", "room:4", "Nim", "the-warden", 20, (("room:9", "room:10"),)),
    (60, 9): Pin("room:23", "room:17", "Halbrec", "the-first-descender", 29, (("room:8", "room:13"),)),
    (20, 13): Pin("room:16", "room:2", "Tallow", "the-warden", 20, (("room:3", "room:13"),)),
    (10, 16): Pin("room:11", "room:9", "Quill", "the-warden", 13, (("room:4", "room:10"),)),
    (60, 20): Pin("room:25", "room:4", "Ashgate", "the-first-descender", 29, (("room:3", "room:10"),)),
    (20, 21): Pin("room:15", "room:6", "Tallow", "the-kennel-master", 20, (("room:7", "room:10"),)),
    (30, 23): Pin("room:21", "room:1", "Oreni", "the-first-descender", 25, (("room:4", "room:16"),)),
    (60, 23): Pin("room:21", "room:3", "Tallow", "the-first-descender", 29, (("room:5", "room:20"),)),
    (30, 25): Pin("room:21", "room:11", "Halbrec", "the-kennel-master", 25, (("room:6", "room:19"),)),
    (50, 25): Pin("room:21", "room:3", "Sowder", "the-first-descender", 29, (("room:5", "room:20"),)),
    (50, 26): Pin("room:25", "room:4", "Sowder", "the-kennel-master", 29, (("room:3", "room:10"),)),
    (10, 27): Pin("room:11", "room:3", "Tallow", "the-first-descender", 13, (("room:2", "room:10"),)),
    (30, 29): Pin("room:20", "room:1", "Ashgate", "the-kennel-master", 25, (("room:5", "room:12"),)),
}
"""The first 20 duplicate-drawing floors of the sweep, in sweep order, as ``(floor, seed)``."""

BOSS_SWEEP_DIGEST = "4962a5476a608da757a1dc4d334fc375a09ae54902e4577fa180b8c38e496ecf"
"""sha256 of the sweep's ``floor:seed:boss_room:checkpoint_room:name:archetype`` lines, joined by newlines."""

DUPLICATE_DRAWING_FLOORS = 218
DUPLICATE_EDGES_TOTAL = 225

TREE_ROOMS = 12
TREE_PARENTS = (0, 0, 1, 1, 2, 3, 4, 5, 6, 2, 10)
"""The parent of ``room:1`` .. ``room:11``. ``room:10``'s is ``room:2``, so ``("room:2", "room:10")`` is a
tree pair the string-sorted ``taken`` set does not exclude."""

TREE_CANDIDATES = 56
"""What ``_loop_edges`` samples from on that tree: the 66 index-order pairs less the 11 tree pairs, plus
the one tree pair that slips through. The fix leaves this list, and so the draw, exactly as it was."""


@functools.cache
def _boss_sweep() -> tuple[tuple[int, int, layout.Layout], ...]:
    return tuple(
        (floor, seed, layout.generate_layout(floor, seed))
        for seed in range(BOSS_SWEEP_SEEDS)
        for floor in BOSS_SWEEP_FLOORS
    )


def _tree() -> tuple[list[str], list[tuple[str, str]]]:
    room_ids = [f"room:{index}" for index in range(TREE_ROOMS)]
    tree_edges = [(room_ids[parent], room_ids[index + 1]) for index, parent in enumerate(TREE_PARENTS)]
    return room_ids, tree_edges


@pytest.mark.parametrize(("floor", "seed"), list(PRE_FIX_PINS))
def test_a_duplicate_drawing_floor_keeps_its_boss_checkpoint_and_boss_identity(floor: int, seed: int) -> None:
    pin = PRE_FIX_PINS[floor, seed]
    graph = layout.generate_layout(floor, seed)

    assert (graph.boss_room, graph.checkpoint_room) == (pin.boss_room, pin.checkpoint_room)
    assert roster.boss_identity(seed, floor) == (pin.boss_name, pin.boss_archetype)


def test_the_boss_sweep_is_byte_identical_across_the_fix() -> None:
    lines = []
    for floor, seed, graph in _boss_sweep():
        name, archetype = roster.boss_identity(seed, floor)
        lines.append(f"{floor}:{seed}:{graph.boss_room}:{graph.checkpoint_room}:{name}:{archetype}")

    assert hashlib.sha256("\n".join(lines).encode()).hexdigest() == BOSS_SWEEP_DIGEST


def test_loop_edges_draws_the_same_rng_as_before() -> None:
    """The draw after ``_loop_edges`` is the draw after one ``sample`` of the unchanged candidate list."""
    room_ids, tree_edges = _tree()
    wanted = 4
    rng = random.Random(864)
    control = random.Random(864)

    layout._loop_edges(rng, room_ids, tree_edges, wanted)
    control.sample(range(TREE_CANDIDATES), wanted)

    assert rng.random() == control.random()


@pytest.mark.parametrize(("floor", "seed"), list(PRE_FIX_PINS))
def test_the_duplicate_is_dropped_and_nothing_replaces_it(floor: int, seed: int) -> None:
    pin = PRE_FIX_PINS[floor, seed]
    graph = layout.generate_layout(floor, seed)
    pairs = [frozenset(edge) for edge in graph.edges]

    assert edge_offenders([room.id for room in graph.rooms], graph.edges) == []
    assert len(graph.edges) == pin.edge_count - len(pin.dropped)
    assert len(graph.edges) == len(graph.rooms) - 1 + curves.extra_edges(floor) - len(pin.dropped)
    for dropped in pin.dropped:
        assert pairs.count(frozenset(dropped)) == 1


def test_the_sweep_drops_exactly_the_duplicates_the_audit_counted() -> None:
    short_floors = 0
    shortfall = 0
    for floor, _seed, graph in _boss_sweep():
        missing = len(graph.rooms) - 1 + curves.extra_edges(floor) - len(graph.edges)
        if missing > 0:
            short_floors += 1
            shortfall += missing

    assert (short_floors, shortfall) == (DUPLICATE_DRAWING_FLOORS, DUPLICATE_EDGES_TOTAL)


def test_loop_edges_filters_a_sampled_tree_pair() -> None:
    room_ids, tree_edges = _tree()
    tree_pairs = {frozenset(edge) for edge in tree_edges}
    every_pair = {frozenset((left, right)) for index, left in enumerate(room_ids) for right in room_ids[index + 1 :]}

    drawn = layout._loop_edges(random.Random(864), room_ids, tree_edges, 100)

    assert {frozenset(edge) for edge in drawn} == every_pair - tree_pairs
    assert len(drawn) == TREE_ROOMS * (TREE_ROOMS - 1) // 2 - (TREE_ROOMS - 1)
