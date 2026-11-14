"""The roster answers to the cadence and the toughness curve (D-CADENCE, D-FODDER).

``generate_roster`` is the one place a hostile's numbers are minted, so the
sweep below is over a whole descent rather than a handful of pinned floors: a
cadence rule that holds on floor ten and fails on floor twenty is not a cadence.
"""

from __future__ import annotations

import random

import pytest

from isekai_oracle.contract.common import ActorKind, RoomKind
from isekai_oracle.contract.floor import BLOW_TYPE_FIELD
from isekai_oracle.contract.rotation import Answer
from isekai_oracle.floors import curves, layout, roster, stat_block

FLOORS = list(range(31))
SEEDS = (20260905, 7, 424242)


@pytest.mark.parametrize("seed", SEEDS)
@pytest.mark.parametrize("floor", FLOORS)
def test_a_boss_only_exists_on_a_boss_floor(floor: int, seed: int) -> None:
    graph = layout.generate_layout(floor, seed)

    _, boss = roster.generate_roster(floor, seed, graph)

    assert (boss is not None) == curves.is_boss_floor(floor)


@pytest.mark.parametrize("seed", SEEDS)
@pytest.mark.parametrize("floor", FLOORS)
def test_every_hostile_spawn_carries_the_floors_curve_toughness_and_telegraph(floor: int, seed: int) -> None:
    graph = layout.generate_layout(floor, seed)

    spawns, _ = roster.generate_roster(floor, seed, graph)

    assert bool(spawns) is not curves.is_boss_floor(floor)
    for spawn in spawns:
        assert spawn.actor_kind is ActorKind.HOSTILE
        assert spawn.hp_max == curves.hostile_hp_max(floor)
        assert spawn.strike_power == curves.hostile_strike_power(floor)
        assert spawn.telegraph_tier == curves.hostile_telegraph_tier(floor)
        assert spawn.count == curves.hostiles_per_room(floor)


@pytest.mark.parametrize("seed", SEEDS)
@pytest.mark.parametrize("floor", [10, 20, 30])
def test_a_boss_when_present_stands_in_the_layouts_boss_room(floor: int, seed: int) -> None:
    graph = layout.generate_layout(floor, seed)
    by_id = {room.id: room for room in graph.rooms}

    _, boss = roster.generate_roster(floor, seed, graph)

    assert boss is not None
    assert boss.room == graph.boss_room
    assert by_id[boss.room].kind is RoomKind.BOSS
    assert boss.hp_max == curves.boss_hp_max(floor)
    assert boss.will_max == curves.boss_will_max(floor)
    assert boss.telegraph_tier == curves.boss_telegraph_tier(floor)


@pytest.mark.parametrize("floor", [0, 4, 5, 10, 17])
def test_generation_is_deterministic_for_the_same_floor_and_seed(floor: int) -> None:
    graph = layout.generate_layout(floor, SEEDS[0])

    assert roster.generate_roster(floor, SEEDS[0], graph) == roster.generate_roster(floor, SEEDS[0], graph)


@pytest.mark.parametrize("floor", [floor for floor in FLOORS if not curves.is_boss_floor(floor)])
def test_boss_identity_raises_for_a_non_boss_floor(floor: int) -> None:
    with pytest.raises(ValueError, match="not a boss floor"):
        roster.boss_identity(SEEDS[0], floor)


@pytest.mark.parametrize("floor", [10, 20, 30])
def test_boss_identity_is_deterministic_for_the_same_seed_and_floor(floor: int) -> None:
    assert roster.boss_identity(SEEDS[0], floor) == roster.boss_identity(SEEDS[0], floor)


@pytest.mark.parametrize("seed", SEEDS)
@pytest.mark.parametrize("floor", [10, 20, 30])
def test_a_generated_bosss_name_and_archetype_match_the_pure_function(floor: int, seed: int) -> None:
    graph = layout.generate_layout(floor, seed)

    _, boss = roster.generate_roster(floor, seed, graph)

    assert boss is not None
    assert (boss.name, boss.archetype) == roster.boss_identity(seed, floor)


@pytest.mark.parametrize("floor", FLOORS)
def test_hostiles_fill_every_chamber_and_nothing_else(floor: int) -> None:
    """Including the stairs chamber off a boss floor, exactly as the game's offline mirror does.

    D-HUB keeps the entry clear and the checkpoint stays a warp destination; a
    bossless stairs room is an ordinary chamber, so it holds an ordinary pack.
    A boss floor holds no pack at all: the boss is its only hostile body
    (D-CADENCE as amended by #1043).
    """
    graph = layout.generate_layout(floor, SEEDS[0])
    chambers = {room.id for room in graph.rooms if room.kind is RoomKind.CHAMBER}

    spawns, _ = roster.generate_roster(floor, SEEDS[0], graph)

    if curves.is_boss_floor(floor):
        assert spawns == []
    else:
        assert {spawn.room for spawn in spawns} == chambers
    assert (graph.boss_room in chambers) is not curves.is_boss_floor(floor)


PRE_1043_ARCHETYPES = {
    5: [
        ("room:1", "kennel-hound"),
        ("room:2", "stitched-choir"),
        ("room:4", "husk"),
        ("room:5", "husk"),
        ("room:6", "stitched-choir"),
        ("room:7", "lamp-thief"),
        ("room:8", "lamp-thief"),
    ],
    10: [
        ("room:1", "pikeman"),
        ("room:2", "husk"),
        ("room:3", "kennel-hound"),
        ("room:4", "pikeman"),
        ("room:6", "censer-bearer"),
        ("room:7", "lamp-thief"),
        ("room:8", "husk"),
        ("room:9", "pikeman"),
        ("room:10", "pikeman"),
    ],
    15: [
        ("room:1", "censer-bearer"),
        ("room:2", "husk"),
        ("room:3", "censer-bearer"),
        ("room:5", "censer-bearer"),
        ("room:6", "stitched-choir"),
        ("room:7", "kennel-hound"),
        ("room:8", "kennel-hound"),
        ("room:9", "censer-bearer"),
        ("room:10", "lamp-thief"),
        ("room:11", "husk"),
        ("room:12", "stitched-choir"),
        ("room:13", "lamp-thief"),
    ],
}
"""``(room, archetype)`` per chamber at ``SEEDS[0]``, captured from the roster before #1043 changed it.

Captured on the unmodified tree, never hand-typed. Floor ten is a boss floor, so
its row is what the shared stream still draws there, not what it places."""


@pytest.mark.parametrize("floor", sorted(PRE_1043_ARCHETYPES))
def test_every_chamber_draws_the_archetype_it_drew_before_1043(floor: int) -> None:
    """The draws are untouched: a kept pack is the one drawn before, and a boss floor still makes every draw."""
    seed = SEEDS[0]
    graph = layout.generate_layout(floor, seed)
    rng = random.Random(seed ^ floor ^ roster.ROSTER_SALT)
    chambers = [room.id for room in graph.rooms if room.kind is RoomKind.CHAMBER]

    spawns, _ = roster.generate_roster(floor, seed, graph)

    assert [(room, rng.choice(roster.HOSTILE_ARCHETYPES)) for room in chambers] == PRE_1043_ARCHETYPES[floor]
    expected = [] if curves.is_boss_floor(floor) else PRE_1043_ARCHETYPES[floor]
    assert [(spawn.room, spawn.archetype) for spawn in spawns] == expected


@pytest.mark.parametrize("answered", [False, True], ids=["no-answer", "answer"])
@pytest.mark.parametrize("seed", SEEDS)
@pytest.mark.parametrize("floor", [1, 5, 15, 25])
def test_vacant_rooms_drop_only_their_own_pack(floor: int, seed: int, answered: bool) -> None:
    """A vacated room loses its pack after its draw, so every other pack is the one built without it."""
    graph = layout.generate_layout(floor, seed)
    answer = (
        Answer.model_validate({"op": "answer", "verb": "strike", "attribute": "con", "strength": 2})
        if answered
        else None
    )
    full, full_boss = roster.generate_roster(floor, seed, graph, stat_blocks=True, answer=answer)
    vacated = {full[0].room, full[-1].room}

    kept = roster.vacate_rooms(full, frozenset(vacated))

    assert kept == [spawn for spawn in full if spawn.room not in vacated]
    assert len(kept) == len(full) - len(vacated)
    assert [(spawn.attributes, spawn.resist, spawn.blow_type) for spawn in kept] == [
        (spawn.attributes, spawn.resist, spawn.blow_type) for spawn in full if spawn.room not in vacated
    ]
    assert roster.vacate_rooms(full, frozenset()) == full
    assert roster.generate_roster(floor, seed, graph, stat_blocks=True, answer=answer) == (full, full_boss)


class TestStatBlocks:
    """RFC 0012 A2: with the producer gate on, every hostile and boss carries a block keyed on its room."""

    @pytest.mark.parametrize("seed", SEEDS)
    @pytest.mark.parametrize("floor", FLOORS)
    def test_every_hostile_carries_its_rooms_block_and_its_archetypes_resist(self, floor: int, seed: int) -> None:
        graph = layout.generate_layout(floor, seed)

        spawns, _ = roster.generate_roster(floor, seed, graph, stat_blocks=True)

        assert bool(spawns) is not curves.is_boss_floor(floor)
        for spawn in spawns:
            expected = stat_block.hostile_fields(seed, floor, spawn.room, spawn.archetype)
            assert spawn.attributes == expected["attributes"]
            assert (spawn.resist is not None) == (spawn.archetype in stat_block.RESIST_BY_ARCHETYPE)
            assert spawn.resist == expected.get("resist")

    @pytest.mark.parametrize("seed", SEEDS)
    @pytest.mark.parametrize("floor", FLOORS)
    def test_the_shared_stream_is_untouched(self, floor: int, seed: int) -> None:
        """Inserting the block shifts no existing draw: strip it and the gate-off roster is what is left.

        The stream still makes one draw per chamber on a boss floor; it just places none of them.
        """
        graph = layout.generate_layout(floor, seed)
        rng = random.Random(seed ^ floor ^ roster.ROSTER_SALT)
        drawn = [rng.choice(roster.HOSTILE_ARCHETYPES) for room in graph.rooms if room.kind is RoomKind.CHAMBER]

        blocked, blocked_boss = roster.generate_roster(floor, seed, graph, stat_blocks=True)
        plain, plain_boss = roster.generate_roster(floor, seed, graph)

        assert [
            spawn.model_copy(update={"attributes": None, "resist": None, BLOW_TYPE_FIELD: None}) for spawn in blocked
        ] == plain
        assert [spawn.archetype for spawn in blocked] == ([] if curves.is_boss_floor(floor) else drawn)
        if blocked_boss is not None:
            assert blocked_boss.model_copy(update={"attributes": None, "resist": None}) == plain_boss

    @pytest.mark.parametrize("seed", SEEDS)
    @pytest.mark.parametrize("floor", FLOORS)
    def test_the_default_roster_carries_no_block(self, floor: int, seed: int) -> None:
        spawns, boss = roster.generate_roster(floor, seed, layout.generate_layout(floor, seed))

        bodies = [spawn.model_dump(mode="json") for spawn in spawns]
        if boss is not None:
            bodies.append(boss.model_dump(mode="json"))
        for body in bodies:
            assert "attributes" not in body
            assert "resist" not in body
            assert BLOW_TYPE_FIELD not in body

    @pytest.mark.parametrize("seed", SEEDS)
    @pytest.mark.parametrize("floor", [10, 20, 30])
    def test_a_boss_carries_its_rooms_block_and_its_archetypes_resist(self, floor: int, seed: int) -> None:
        graph = layout.generate_layout(floor, seed)

        _, boss = roster.generate_roster(floor, seed, graph, stat_blocks=True)

        assert boss is not None
        expected = stat_block.boss_fields(seed, floor, graph.boss_room, boss.archetype)
        assert boss.attributes == expected["attributes"]
        assert boss.resist == expected.get("resist")
        assert (boss.resist is not None) == (boss.archetype in stat_block.RESIST_BY_ARCHETYPE)

    def test_a_roster_shift_keeps_each_spawns_block(self) -> None:
        floor = 7
        spawns, _ = roster.generate_roster(floor, SEEDS[0], layout.generate_layout(floor, SEEDS[0]), stat_blocks=True)
        by_room = {spawn.room: (spawn.attributes, spawn.resist, spawn.blow_type) for spawn in spawns}
        assert any(blow_type is not None for _, _, blow_type in by_room.values())

        shifted = roster.apply_roster_shift(spawns, 0.25)

        assert shifted
        for spawn in shifted:
            assert (spawn.attributes, spawn.resist, spawn.blow_type) == by_room[spawn.room]
