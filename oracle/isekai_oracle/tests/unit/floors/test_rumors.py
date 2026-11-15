"""Rumors are persisted objects, not flavour text (D-SCOPE: the shared-world seam)."""

from __future__ import annotations

from typing import ClassVar

import pytest

from isekai_oracle.contract import floor as floor_module
from isekai_oracle.contract.common import RumorAbout
from isekai_oracle.contract.rumor import Rumor
from isekai_oracle.floors import curves, layout, rumors
from isekai_oracle.tests.helpers.run_records import make_previous_run, rich_facts

SEED = 20260905
BOSS_ARCHETYPE = "the-warden"
FLOORS = list(range(31))


def _pool(floor: int, seed: int = SEED) -> list[Rumor]:
    graph = layout.generate_layout(floor, seed)
    return rumors.generate_rumor_pool(floor, seed, BOSS_ARCHETYPE, graph.rooms)


@pytest.mark.parametrize("floor", FLOORS)
def test_pool_size_follows_the_documented_count_formula(floor: int) -> None:
    assert len(_pool(floor)) == curves.rumor_count(floor)


@pytest.mark.parametrize("floor", [0, 4, 17])
def test_the_same_seed_and_floor_rebuild_an_identical_pool(floor: int) -> None:
    assert _pool(floor) == _pool(floor)


def test_a_different_seed_builds_a_different_pool() -> None:
    assert _pool(6) != _pool(6, SEED + 1)


@pytest.mark.parametrize("floor", FLOORS)
def test_rumor_ids_are_unique_within_a_floor(floor: int) -> None:
    pool = _pool(floor)

    assert len({rumor.id for rumor in pool}) == len(pool)


@pytest.mark.parametrize("floor", FLOORS)
def test_generate_rumor_pool_never_mints_a_rumor_about_the_player(floor: int) -> None:
    """``generate_rumor_pool`` never mints one; the record's third category is ``mint_record_rumors``."""
    assert all(rumor.about is not RumorAbout.PLAYER for rumor in _pool(floor))


@pytest.mark.parametrize("floor", FLOORS)
def test_both_categories_appear_and_use_their_templates(floor: int) -> None:
    pool = _pool(floor)
    by_kind = {kind: [rumor for rumor in pool if rumor.about is kind] for kind in RumorAbout}

    assert by_kind[RumorAbout.FLOOR]
    assert by_kind[RumorAbout.PERSONA]
    for rumor in by_kind[RumorAbout.FLOOR]:
        assert rumor.text == rumors.FLOOR_TEMPLATE.format(n=floor, boss_archetype=BOSS_ARCHETYPE)
        assert rumor.subject == str(floor)
    for rumor in by_kind[RumorAbout.PERSONA]:
        assert rumor.text.startswith(f"{rumor.subject} keeps a door in room ")
        assert rumor.text.endswith(" closed")


@pytest.mark.parametrize("floor", [0, 4, 17])
def test_a_persona_rumor_names_a_room_that_exists_on_this_floor(floor: int) -> None:
    graph = layout.generate_layout(floor, SEED)
    room_ids = {room.id for room in graph.rooms}
    pool = rumors.generate_rumor_pool(floor, SEED, BOSS_ARCHETYPE, graph.rooms)

    for rumor in pool:
        if rumor.about is RumorAbout.PERSONA:
            named_room = rumor.text.removesuffix(" closed").rsplit(" ", 1)[-1]
            assert named_room in room_ids


@pytest.mark.parametrize("floor", [0, 4, 7, 17])
def test_a_bossless_floor_gets_the_no_boss_floor_rumor_template(floor: int) -> None:
    """Most floors carry no boss (D-CADENCE), and a rumor naming one would name nothing."""
    graph = layout.generate_layout(floor, SEED)

    pool = rumors.generate_rumor_pool(floor, SEED, None, graph.rooms)

    about_floor = [rumor for rumor in pool if rumor.about is RumorAbout.FLOOR]
    assert about_floor
    for rumor in about_floor:
        assert rumor.text == rumors.FLOOR_TEMPLATE_NO_BOSS.format(n=floor)
        assert rumor.subject == str(floor)


def test_a_boss_below_preview_names_it_by_name_on_the_floor_it_stands_on() -> None:
    graph = layout.generate_layout(5, SEED)

    pool = rumors.generate_rumor_pool(5, SEED, None, graph.rooms, boss_below=rumors.BossBelow(floor=10, name="Ossery"))

    about_floor = [rumor for rumor in pool if rumor.about is RumorAbout.FLOOR]
    assert about_floor
    for rumor in about_floor:
        assert rumor.text == rumors.FLOOR_TEMPLATE_BOSS_BELOW.format(n=10, boss_name="Ossery")
        assert rumor.subject == "10"


def test_boss_archetype_wins_over_boss_below_when_both_are_given() -> None:
    graph = layout.generate_layout(5, SEED)

    pool = rumors.generate_rumor_pool(
        5, SEED, BOSS_ARCHETYPE, graph.rooms, boss_below=rumors.BossBelow(floor=10, name="Ossery")
    )

    about_floor = [rumor for rumor in pool if rumor.about is RumorAbout.FLOOR]
    assert about_floor
    for rumor in about_floor:
        assert rumor.text == rumors.FLOOR_TEMPLATE.format(n=5, boss_archetype=BOSS_ARCHETYPE)
        assert rumor.subject == "5"


def test_a_bossless_pool_still_carries_both_rumor_categories() -> None:
    graph = layout.generate_layout(7, SEED)

    pool = rumors.generate_rumor_pool(7, SEED, None, graph.rooms)

    assert {rumor.about for rumor in pool} == {RumorAbout.FLOOR, RumorAbout.PERSONA}
    assert len(pool) == curves.rumor_count(7)


class TestNameTheBravestRumor:
    """One floor rumor names the bravest (D-BRAVEST); the pool itself never grows."""

    NAME = "Halbrec"

    def test_exactly_one_floor_rumor_is_rewritten_to_name_the_bravest(self) -> None:
        before = _pool(5)

        after = rumors.name_the_bravest_rumor(before, 5, self.NAME)

        changed = [(old, new) for old, new in zip(before, after, strict=True) if old != new]
        assert len(changed) == 1
        [(old, new)] = changed
        assert old.about is RumorAbout.FLOOR
        assert new.text == rumors.FLOOR_TEMPLATE_BRAVEST.format(n=5, name=self.NAME)
        assert (new.id, new.about, new.subject) == (old.id, old.about, old.subject)

    def test_pool_size_ids_and_subjects_are_unchanged(self) -> None:
        before = _pool(5)

        after = rumors.name_the_bravest_rumor(before, 5, self.NAME)

        assert len(after) == len(before)
        assert [(rumor.id, rumor.subject) for rumor in after] == [(rumor.id, rumor.subject) for rumor in before]

    def test_a_pool_with_no_floor_rumor_is_returned_unchanged(self) -> None:
        only_personas = [rumor for rumor in _pool(5) if rumor.about is RumorAbout.PERSONA]

        assert rumors.name_the_bravest_rumor(only_personas, 5, self.NAME) == only_personas


class TestAssignPersonaRumors:
    PERSONA_IDS: ClassVar[list[str]] = ["persona:4:0", "persona:4:1", "persona:4:2"]

    def test_every_persona_gets_between_zero_and_two_rumors(self) -> None:
        assignments = rumors.assign_persona_rumors(SEED, self.PERSONA_IDS, _pool(4))

        assert set(assignments) == set(self.PERSONA_IDS)
        assert all(0 <= len(held) <= rumors.MAX_RUMORS_PER_PERSONA for held in assignments.values())

    def test_assignments_are_deterministic_for_a_fixed_seed(self) -> None:
        pool = _pool(4)

        assert rumors.assign_persona_rumors(SEED, self.PERSONA_IDS, pool) == rumors.assign_persona_rumors(
            SEED, self.PERSONA_IDS, pool
        )

    def test_a_persona_only_ever_holds_this_floors_own_rumors(self) -> None:
        pool = _pool(4)
        pool_ids = {rumor.id for rumor in pool}

        assignments = rumors.assign_persona_rumors(SEED, self.PERSONA_IDS, pool)

        for held in assignments.values():
            assert set(held) <= pool_ids
            assert len(set(held)) == len(held)

    def test_no_personas_yields_no_assignments(self) -> None:
        assert rumors.assign_persona_rumors(SEED, [], _pool(4)) == {}

    def test_an_empty_pool_leaves_every_persona_empty_handed(self) -> None:
        assignments = rumors.assign_persona_rumors(SEED, self.PERSONA_IDS, [])

        assert all(held == [] for held in assignments.values())


def _with_player_rumors(pool: list[Rumor]) -> list[Rumor]:
    return rumors.mint_record_rumors(pool, 4, SEED, make_previous_run(rich_facts(4), deepest_floor=4), 3)


class TestAdventurersTellNoPlayerRumor:
    """RFC 0019 A3, D-RUMORCARRY as proposed: only the lost carries a rumor about the player."""

    PERSONA_IDS: ClassVar[list[str]] = ["persona:4:0", "persona:4:1", "persona:4:2"]

    def test_adventurer_rumors_is_the_pool_less_its_player_rumors(self) -> None:
        pool = _with_player_rumors(_pool(4))

        assert rumors.adventurer_rumors(pool) == _pool(4)
        assert rumors.adventurer_rumors(_pool(4)) == _pool(4)
        assert rumors.adventurer_rumors([]) == []

    def test_assignment_never_hands_out_a_player_rumor(self) -> None:
        pool = _with_player_rumors(_pool(4))
        player = {rumor.id for rumor in pool if rumor.about is RumorAbout.PLAYER}

        for seed in range(SEED, SEED + 20):
            for held in rumors.assign_persona_rumors(seed, self.PERSONA_IDS, pool).values():
                assert not player & set(held)

    def test_on_a_base_only_pool_the_draw_is_the_one_it_always_was(self) -> None:
        pool = _pool(4)

        assert rumors.assign_persona_rumors(SEED, self.PERSONA_IDS, _with_player_rumors(pool)) == (
            rumors.assign_persona_rumors(SEED, self.PERSONA_IDS, pool)
        )

    def test_a_pool_of_only_player_rumors_leaves_every_persona_empty_handed(self) -> None:
        pool = _with_player_rumors([])

        assert pool
        assert all(held == [] for held in rumors.assign_persona_rumors(SEED, self.PERSONA_IDS, pool).values())


class TestRumorIsItsOwnContractDocument:
    """R4: ``Rumor`` is promoted out of ``floor.json`` into a top-level doc type.

    The same promotion ``Effect`` already had: a standalone schema the floor
    references, so the seam for a shared world (D-SCOPE) is a document in its
    own right rather than a shape only a floor can carry.
    """

    def test_a_generated_rumor_round_trips_through_its_own_model(self) -> None:
        for rumor in _pool(4):
            assert Rumor.model_validate(rumor.model_dump(mode="json")) == rumor

    def test_the_promoted_model_is_the_one_the_floor_carries(self) -> None:
        """One class, not two: a second definition would drift from the schema silently."""
        assert floor_module.Rumor is Rumor
