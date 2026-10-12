"""What the rotation grammar's moves do to a floor as it is built (RFC 0010 A5, #533).

``roster_mix`` scales a floor's hostile head-count by ``1 + shift`` and
``add_standing`` adds one persona per lineage. Both are pure post-steps on the
draws generation already makes: a floor no move names builds byte for byte
what it built before (``test_rotation_zero_golden.py`` pins rotation zero).
"""

from __future__ import annotations

import math

import pytest

from isekai_oracle.contract.common import ActorKind
from isekai_oracle.contract.floor import Floor, Persona, Spawn
from isekai_oracle.floors import curves, document, layout, roster, rumors
from isekai_oracle.floors import personas as personas_module
from isekai_oracle.floors.persona_source import RecordedPersonaSource
from isekai_oracle.floors.rotation_moves import FloorMoves
from isekai_oracle.tests.unit.floors.conftest import SEED, WORLD, _build_remembered

FLOOR = 3
ROTATION = 1


def _hostiles(floor: int = FLOOR) -> list[Spawn]:
    spawns, _ = roster.generate_roster(floor, SEED, layout.generate_layout(floor, SEED))
    return spawns


def _total(spawns: list[Spawn]) -> int:
    return sum(spawn.count for spawn in spawns)


def _round_half_up(value: float) -> int:
    return math.floor(value + 0.5)


class TestApplyRosterShift:
    @pytest.mark.parametrize("shift", [0.25, 0.2, 0.1, -0.1, -0.2, -0.25])
    def test_the_total_is_the_head_count_scaled_and_rounded_half_up(self, shift: float) -> None:
        hostiles = _hostiles()

        shifted = roster.apply_roster_shift(hostiles, shift)

        assert _total(shifted) == _round_half_up(_total(hostiles) * (1 + shift))

    @pytest.mark.parametrize("floor", [3, 12, 27])
    def test_rooms_take_their_share_by_cumulative_rounding(self, floor: int) -> None:
        hostiles = _hostiles(floor)
        factor = 1 + 0.2

        shifted = roster.apply_roster_shift(hostiles, 0.2)

        cumulative = 0
        expected: list[int] = []
        for spawn in hostiles:
            before = _round_half_up(cumulative * factor)
            cumulative += spawn.count
            expected.append(_round_half_up(cumulative * factor) - before)
        assert [spawn.count for spawn in shifted] == [count for count in expected if count > 0]

    def test_a_zero_shift_is_the_identity(self) -> None:
        hostiles = _hostiles()

        assert roster.apply_roster_shift(hostiles, 0.0) == hostiles

    def test_the_lower_edge_drops_a_spawn_whose_count_reaches_zero(self) -> None:
        hostiles = _hostiles()
        assert all(spawn.count == 1 for spawn in hostiles)

        shifted = roster.apply_roster_shift(hostiles, -0.25)

        assert len(shifted) < len(hostiles)
        assert all(spawn.count >= 1 for spawn in shifted)
        assert {spawn.room for spawn in shifted} < {spawn.room for spawn in hostiles}

    def test_only_the_count_moves(self) -> None:
        hostiles = _hostiles()

        shifted = roster.apply_roster_shift(hostiles, 0.25)

        by_room = {spawn.room: spawn for spawn in hostiles}
        for spawn in shifted:
            assert spawn.model_copy(update={"count": by_room[spawn.room].count}) == by_room[spawn.room]

    def test_it_is_deterministic(self) -> None:
        assert roster.apply_roster_shift(_hostiles(), 0.2) == roster.apply_roster_shift(_hostiles(), 0.2)


def _generate(lineages: tuple[str, ...] = ()) -> tuple[list[Persona], list[Spawn]]:
    graph = layout.generate_layout(FLOOR, SEED)
    pool = rumors.generate_rumor_pool(FLOOR, SEED, None, graph.rooms)
    return personas_module.generate_personas(
        personas_module.MintContext(FLOOR, SEED, ROTATION),
        graph.rooms,
        RecordedPersonaSource(),
        pool,
        lineages=lineages,
    )


class TestGeneratePersonasWithLineages:
    def test_one_extra_persona_per_lineage_after_the_base_ones(self) -> None:
        count = curves.persona_count(FLOOR)

        people, spawns = _generate(("Oreni",))

        assert len(people) == count + 1
        extra = people[-1]
        assert extra.id == f"persona:r{ROTATION}:{FLOOR}:{count}"
        assert extra.lineage == "Oreni"
        assert extra.name in rumors.NAMES
        assert extra.name != "Oreni"
        assert extra.name not in {persona.name for persona in people[:-1]}
        [placed] = [spawn for spawn in spawns if spawn.persona_id == extra.id]
        assert (placed.actor_kind, placed.count) == (ActorKind.NEUTRAL, 1)
        assert placed.room == extra.room

    def test_the_base_personas_are_byte_identical_to_a_call_with_no_lineage(self) -> None:
        base, base_spawns = _generate()

        people, spawns = _generate(("Oreni", "Mara"))

        assert people[: len(base)] == base
        assert spawns[: len(base_spawns)] == base_spawns
        assert [persona.model_dump(mode="json") for persona in people[: len(base)]] == [
            persona.model_dump(mode="json") for persona in base
        ]
        assert all("lineage" not in persona.model_dump(mode="json") for persona in base)

    def test_two_lineages_get_two_distinct_names_and_ids(self) -> None:
        count = curves.persona_count(FLOOR)

        people, _ = _generate(("Oreni", "Oreni"))

        extras = people[count:]
        assert [persona.id for persona in extras] == [
            f"persona:r{ROTATION}:{FLOOR}:{count}",
            f"persona:r{ROTATION}:{FLOOR}:{count + 1}",
        ]
        assert extras[0].name != extras[1].name
        assert [persona.lineage for persona in extras] == ["Oreni", "Oreni"]

    def test_it_is_deterministic(self) -> None:
        assert _generate(("Oreni",)) == _generate(("Oreni",))


def _grown(source: RecordedPersonaSource, moves: FloorMoves) -> Floor:
    """``_build_remembered``'s floor at rotation one with no record, built with ``moves``."""
    return document.build_remembered_floor_document(
        personas_module.MintContext(FLOOR, SEED, ROTATION), WORLD, source, None, moves=moves
    )


class TestTheBuiltFloor:
    def test_no_moves_builds_exactly_what_it_built_before(self, source: RecordedPersonaSource) -> None:
        assert _build_remembered(FLOOR, source, None) == _grown(source, FloorMoves())

    def test_a_shift_and_a_lineage_reach_the_document(self, source: RecordedPersonaSource) -> None:
        plain = _build_remembered(FLOOR, source, None)

        grown = _grown(source, FloorMoves(shift=0.2, lineages=("Oreni",)))

        def hostiles(document: Floor) -> int:
            return sum(spawn.count for spawn in document.spawns if spawn.actor_kind is ActorKind.HOSTILE)

        assert hostiles(grown) == _round_half_up(hostiles(plain) * 1.2)
        assert len(grown.personas) == len(plain.personas) + 1
        assert grown.personas[-1].lineage == "Oreni"
        assert grown.personas[: len(plain.personas)] == plain.personas
        assert grown.boss == plain.boss
        neutral = [spawn for spawn in grown.spawns if spawn.actor_kind is ActorKind.NEUTRAL]
        assert len(neutral) == len(grown.personas)
