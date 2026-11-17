"""Floor events are deterministic, bounded and placed in real rooms."""

from __future__ import annotations

import random

import pytest

from isekai_oracle.contract.common import FloorEventKind, RoomKind
from isekai_oracle.contract.floor import FloorEvent
from isekai_oracle.floors import curves, events, layout, personas, rumors
from isekai_oracle.tests.unit.floors.conftest import _persona

FLOORS = list(range(31))
SEEDS = (20260905, 1, 7, 424242, 99991, 20260906)


def _graph_and_stairs(floor: int, seed: int) -> tuple[layout.Layout, str]:
    """``Layout.boss_room`` is the farthest chamber, which is where the stairs stand."""
    graph = layout.generate_layout(floor, seed)
    return graph, graph.boss_room


def _legacy_events(
    floor: int, seed: int, graph: layout.Layout, stairs_room: str
) -> list[tuple[str, str, FloorEventKind]]:
    """The draw as it stood before #1176: shop, firepit and social were rolled too.

    A frozen, test-only copy of ``generate_events`` before #1176 stopped
    emitting the retired kinds. Its miniboss slots are what the oracle must
    keep: same stream, same room, same slot-index id.
    """
    if floor <= 0:
        return []

    rng = random.Random(seed ^ floor ^ events.EVENT_SALT)
    candidates = [room for room in graph.rooms if room.kind is not RoomKind.ENTRY and room.id != stairs_room]
    if not candidates:
        return []

    count = min(2, 1 + floor // 8)
    selected = rng.sample(candidates, min(count, len(candidates)))
    kinds = [kind for kind in FloorEventKind if kind is not FloorEventKind.MINIBOSS or curves.is_miniboss_floor(floor)]
    return [(f"event:{floor}:{index}", room.id, rng.choice(kinds)) for index, room in enumerate(selected)]


def test_floor_zero_has_no_event_rooms() -> None:
    graph = layout.generate_layout(0, 20260905)

    assert events.generate_events(0, 20260905, graph, graph.boss_room) == []


@pytest.mark.parametrize("seed", SEEDS)
@pytest.mark.parametrize("floor", [5, 15, 25])
def test_deeper_events_are_deterministic_and_avoid_entry_and_boss(floor: int, seed: int) -> None:
    graph = layout.generate_layout(floor, seed)

    generated = events.generate_events(floor, seed, graph, graph.boss_room)
    repeated = events.generate_events(floor, seed, graph, graph.boss_room)
    by_id = {room.id: room for room in graph.rooms}

    assert generated == repeated
    assert len(generated) <= 2
    assert all(event.kind in set(FloorEventKind) for event in generated)
    assert all(by_id[event.room].kind not in {RoomKind.ENTRY, RoomKind.BOSS} for event in generated)


def test_a_different_seed_can_change_the_event_roll() -> None:
    rolls = set()
    for seed in range(40):
        graph = layout.generate_layout(15, seed)
        generated = events.generate_events(15, seed, graph, graph.boss_room)
        rolls.add(tuple((event.room, event.kind) for event in generated))

    assert len(rolls) > 1


@pytest.mark.parametrize("seed", SEEDS)
@pytest.mark.parametrize("floor", FLOORS)
def test_no_shop_firepit_or_social_event_is_ever_generated(floor: int, seed: int) -> None:
    """#1176: the retired kinds are no longer presented, so none is emitted, on any floor."""
    graph = layout.generate_layout(floor, seed)

    generated = events.generate_events(floor, seed, graph, graph.boss_room)

    assert all(event.kind is FloorEventKind.MINIBOSS for event in generated)


@pytest.mark.parametrize("seed", SEEDS)
@pytest.mark.parametrize("floor", FLOORS)
def test_the_miniboss_events_are_exactly_the_old_draws_miniboss_slots(floor: int, seed: int) -> None:
    """#1176: same room, same kind and same slot-index id as the old draw's miniboss slots."""
    graph = layout.generate_layout(floor, seed)

    generated = events.generate_events(floor, seed, graph, graph.boss_room)
    legacy = [
        (event_id, room, kind)
        for event_id, room, kind in _legacy_events(floor, seed, graph, graph.boss_room)
        if kind is FloorEventKind.MINIBOSS
    ]

    assert [(event.id, event.room, event.kind) for event in generated] == legacy


@pytest.mark.parametrize("floor", [5, 15, 25])
def test_the_miniboss_count_matches_the_old_draw_over_many_seeds(floor: int) -> None:
    legacy = 0
    new = 0
    for seed in range(40):
        graph = layout.generate_layout(floor, seed)
        legacy += sum(
            1 for _, _, kind in _legacy_events(floor, seed, graph, graph.boss_room) if kind is FloorEventKind.MINIBOSS
        )
        new += len(events.generate_events(floor, seed, graph, graph.boss_room))

    assert new == legacy
    assert new > 0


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
@pytest.mark.parametrize("floor", [floor for floor in FLOORS if floor % 10 != 5])
def test_miniboss_events_never_roll_off_a_miniboss_floor(floor: int, seed: int) -> None:
    """A miniboss is a cadence beat, not a die roll (D-CADENCE)."""
    graph = layout.generate_layout(floor, seed)

    generated = events.generate_events(floor, seed, graph, graph.boss_room)

    assert all(event.kind is not FloorEventKind.MINIBOSS for event in generated)


@pytest.mark.parametrize("seed", SEEDS)
@pytest.mark.parametrize("floor", FLOORS)
def test_no_event_ever_lands_in_the_stairs_room(floor: int, seed: int) -> None:
    """The way down is never also a shop, a fire or a fight -- on a boss floor or off one."""
    graph = layout.generate_layout(floor, seed)
    stairs_room = graph.boss_room

    generated = events.generate_events(floor, seed, graph, stairs_room)

    assert all(event.room != stairs_room for event in generated)
    assert curves.is_boss_floor(floor) == any(room.kind is RoomKind.BOSS for room in graph.rooms)


class TestNameTheBravest:
    """D-BRAVEST: the miniboss on the fives is a named body with one figure.

    Built from synthetic events so the assertions never depend on whether a
    given seed's probabilistic roll happened to land a miniboss.
    """

    SEED = 20260905
    FLOOR = 5

    @staticmethod
    def _event(event_id: str, kind: FloorEventKind) -> FloorEvent:
        return FloorEvent(id=event_id, room="room:1", kind=kind, title="Untitled", text="Unwritten.")

    def test_a_miniboss_is_named_and_every_other_event_passes_through(self) -> None:
        miniboss = self._event("event:5:0", FloorEventKind.MINIBOSS)
        shop = self._event("event:5:1", FloorEventKind.SHOP)

        named, untouched = events.name_the_bravest(self.SEED, self.FLOOR, [miniboss, shop], [])

        assert named.name is not None
        assert named.will_max is not None
        assert named.motif_id is not None
        assert named.title == events.MINIBOSS_NAMED_TITLE.format(name=named.name)
        assert named.text == events.MINIBOSS_NAMED_TEXT.format(name=named.name)
        assert (named.id, named.room, named.kind) == (miniboss.id, miniboss.room, miniboss.kind)
        assert untouched == shop

    def test_the_motif_is_drawn_from_the_shipped_catalogue(self) -> None:
        for seed in range(40):
            miniboss = self._event("event:5:0", FloorEventKind.MINIBOSS)

            [named] = events.name_the_bravest(seed, self.FLOOR, [miniboss], [])

            assert named.motif_id in events.MOTIF_IDS

    @pytest.mark.parametrize("floor", [5, 15, 25])
    def test_will_max_is_the_depth_curve_never_a_roll(self, floor: int) -> None:
        miniboss = self._event(f"event:{floor}:0", FloorEventKind.MINIBOSS)

        [named] = events.name_the_bravest(self.SEED, floor, [miniboss], [])

        assert named.will_max == curves.miniboss_will_max(floor)

    def test_the_same_key_names_the_same_bravest(self) -> None:
        existing = [_persona("persona:5:0", name="Oreni"), _persona("persona:5:1", name="Vess")]
        miniboss = self._event("event:5:0", FloorEventKind.MINIBOSS)

        [first] = events.name_the_bravest(self.SEED, self.FLOOR, [miniboss], existing)
        [second] = events.name_the_bravest(self.SEED, self.FLOOR, [miniboss], existing)

        assert (first.name, first.will_max, first.motif_id) == (second.name, second.will_max, second.motif_id)

    def test_the_bravest_never_shares_a_name_with_a_persona_on_the_floor(self) -> None:
        miniboss = self._event("event:5:0", FloorEventKind.MINIBOSS)
        unconstrained = personas.unused_persona_name(self.SEED, self.FLOOR, miniboss.id, [])
        others = [name for name in rumors.NAMES if name != unconstrained][:4]
        existing = [_persona(f"persona:5:{index}", name=name) for index, name in enumerate([unconstrained, *others])]

        [named] = events.name_the_bravest(self.SEED, self.FLOOR, [miniboss], existing)

        assert len(existing) == 5
        assert named.name not in {persona.name for persona in existing}

    def test_two_minibosses_are_each_keyed_on_their_own_id(self) -> None:
        """``1 + floor // 8`` selects two rooms from floor eight, so fifteen and twenty-five can roll two."""
        first = self._event("event:15:0", FloorEventKind.MINIBOSS)
        second = self._event("event:15:1", FloorEventKind.MINIBOSS)

        both = events.name_the_bravest(self.SEED, 15, [first, second], [])
        [alone_first] = events.name_the_bravest(self.SEED, 15, [first], [])
        [alone_second] = events.name_the_bravest(self.SEED, 15, [second], [])

        assert (both[0].name, both[0].motif_id) == (alone_first.name, alone_first.motif_id)
        assert (both[1].name, both[1].motif_id) == (alone_second.name, alone_second.motif_id)
