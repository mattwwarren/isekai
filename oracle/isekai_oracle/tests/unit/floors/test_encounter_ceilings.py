"""The floor-wide ceilings on heavy, rare and unique bodies (#1330), over real layouts.

Which bodies stay is pinned by the authored ``ceiling_vectors`` in
``contract/fixtures/point_pool/01_tables.json``
(``test_point_pool_parity.py``); here generated floors are held to the ceilings
and to the bodies they were drawn with.
"""

from __future__ import annotations

import hashlib
import json
from collections.abc import Sequence

import pytest

from isekai_oracle.contract.floor import RANK_POINTS, Spawn
from isekai_oracle.floors import encounters, roster
from isekai_oracle.floors.keyed_rng import keyed_random
from isekai_oracle.floors.rotation_moves import FloorMoves
from isekai_oracle.tests.helpers.point_pool import eligible_rooms, encounter_groups, member_ordinals

SEEDS = range(200)
SHALLOW = tuple(range(10))
LIMITS = {
    0: (2, 1),
    1: (3, 1),
    2: (4, 2),
    3: (5, 2),
    4: (6, 3),
    5: (7, 3),
    6: (8, 4),
    7: (9, 4),
    8: (10, 5),
    9: (11, 5),
    11: (13, 6),
    15: (17, 8),
    31: (33, 16),
    201: (203, 101),
}
"""Floor to the most non-grunts, and the most rares and uniques among them, written out by hand."""
EXPERIMENT_SEEDS = (*range(1, 21), 42)
EXPERIMENT_FLOORS = (0, 1)
EXPERIMENT_DIGEST = "1674e33fc82dd49cf52c43844a07ba3aa6f01449f787af076c32b7406dd6442c"
"""sha256 of the 755 spawns the #1291 playtest's capped floors stored, names left out; never of this code's output."""


def _drawn(floor: int, seed: int, stat_blocks: bool, shift: float) -> dict[str, list[Spawn]]:
    """The encounters as drawn, before any ceiling or chip raise."""
    draws = encounters._Draws(seed, floor, stat_blocks, None)
    placed, _ = encounters._tentative(draws, eligible_rooms(floor, seed), shift)
    return {f"encounter:{floor}:{n}": group for n, group in enumerate(placed.values())}


def _generated(floor: int, seed: int, stat_blocks: bool, shift: float = 0.0) -> list[Spawn]:
    rooms = eligible_rooms(floor, seed)
    return encounters.generate_encounters(floor, seed, rooms, stat_blocks=stat_blocks, moves=FloorMoves(shift=shift))


def _count(spawns: Sequence[Spawn], *ranks: str) -> int:
    return sum(spawn.count for spawn in spawns if spawn.rank in ranks)


def _points(spawns: Sequence[Spawn]) -> int:
    return sum(RANK_POINTS[spawn.rank] * spawn.count for spawn in spawns if spawn.rank is not None)


def _without_str(spawn: Spawn) -> dict[str, object]:
    dump = spawn.model_dump(mode="json")
    del dump["attributes"]["str"]
    return dump


class TestEveryGeneratedFloor:
    @pytest.mark.parametrize("shift", [-0.25, 0.0, 0.25])
    @pytest.mark.parametrize("stat_blocks", [False, True])
    @pytest.mark.parametrize("floor", LIMITS)
    def test_the_ceilings_hold_and_take_out_no_more_than_they_must(
        self, floor: int, stat_blocks: bool, shift: float
    ) -> None:
        most, most_rare = LIMITS[floor]
        for seed in SEEDS:
            drawn = _drawn(floor, seed, stat_blocks, shift)
            bodies = [spawn for group in drawn.values() for spawn in group]
            spawns = _generated(floor, seed, stat_blocks, shift)
            groups = encounter_groups(spawns)

            rares = _count(spawns, "rare", "unique")
            assert rares == min(most_rare, _count(bodies, "rare", "unique")), seed
            assert rares + _count(spawns, "heavy") == min(most, rares + _count(bodies, "heavy")), seed
            assert {name: _points(group) for name, group in groups.items()} == {
                name: _points(group) for name, group in drawn.items()
            }, seed
            assert all(_points(group) <= encounters.encounter_cap(floor) for group in groups.values()), seed
            assert {name: {spawn.room for spawn in group} for name, group in groups.items()} == {
                name: {group[0].room} for name, group in drawn.items()
            }, seed
            assert {spawn.room for spawn in spawns} <= set(eligible_rooms(floor, seed)), seed

    @pytest.mark.parametrize("floor", [10, 20])
    @pytest.mark.parametrize("stat_blocks", [False, True])
    def test_a_boss_floor_still_places_nothing(self, floor: int, stat_blocks: bool) -> None:
        assert all(_generated(floor, seed, stat_blocks) == [] for seed in SEEDS[:20])


class TestBodies:
    @pytest.mark.parametrize("floor", SHALLOW)
    def test_a_kept_body_is_as_drawn_and_a_new_one_is_a_keyed_grunt(self, floor: int) -> None:
        """Only the reserved encounter's first body may differ, by the ``str`` its chip raise gave it."""
        changed: set[str] = set()
        whole = 0
        for seed in SEEDS:
            drawn = _drawn(floor, seed, True, 0.0)
            groups = encounter_groups(_generated(floor, seed, True))
            ordinals = member_ordinals(floor, seed, eligible_rooms(floor, seed))
            added = 0
            for n, (name, group) in enumerate(drawn.items()):
                assert len(groups[name]) == len(ordinals[name])
                for place, (member, spawn) in enumerate(zip(ordinals[name], groups[name], strict=True)):
                    if member < len(group):
                        if n == place == 0:
                            assert _without_str(spawn) == _without_str(group[member])
                        else:
                            assert spawn == group[member]
                        continue
                    added += 1
                    rng = keyed_random(seed, floor, encounters.ARCHETYPE_KIND, f"encounter:{floor}:{n}:{member}")
                    assert spawn.archetype == roster.draw_archetype(rng, None)
                    assert spawn.rank == "grunt"
                    assert spawn.spends is not None
                    assert len(spawn.spends) == 1
                    assert spawn.name is None
            if added:
                changed.add(encounters.floor_bias(seed, floor))
            else:
                whole += 1

        # A floor that leans to grunts still passes a ceiling on the shallow floors, and never does by floor 8.
        assert changed >= ({"heavies", "rare"} if floor >= 8 else set(encounters.MIXES))
        assert whole > 0

    def test_a_unique_taken_out_leaves_no_name(self) -> None:
        taken_out = 0
        for seed in SEEDS:
            drawn = [spawn for group in _drawn(1, seed, True, 0.0).values() for spawn in group]
            spawns = encounters.name_uniques(_generated(1, seed, True), seed, 1, ())
            taken_out += _count(drawn, "unique") - _count(spawns, "unique")
            assert all((spawn.name is not None) == (spawn.rank == "unique") for spawn in spawns)

        assert taken_out > 0


class TestTheExperiment:
    def test_the_floors_are_the_ones_the_playtest_measured(self) -> None:
        """#1291's paired descents ran on these floors, so their results stand for what ships.

        The digest covers every field but the name, ``hp_max`` included, and
        the documents it came from are not in the repository. So a later retune
        of hp, strikes, spends, blocks or the ceilings themselves is meant to
        fail here, and there is nothing to recapture it from: the floors are no
        longer the ones that were measured. Delete this test in the retune's own
        change and say so there. Never replace the literal with this code's
        output. ``test_encounters.py``'s ``PLACEMENT_DIGEST`` and the authored
        ``ceiling_vectors`` go on pinning the draws and the ceilings.
        """
        lines = [
            json.dumps(spawn.model_dump(mode="json", exclude={"name"}), sort_keys=True)
            for seed in EXPERIMENT_SEEDS
            for floor in EXPERIMENT_FLOORS
            for spawn in _generated(floor, seed, True)
        ]

        assert len(lines) == 755
        assert hashlib.sha256("\n".join(lines).encode()).hexdigest() == EXPERIMENT_DIGEST
