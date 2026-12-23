"""The assembled floor document under ``ISEKAI_FLOOR_POINTS`` (RFC 0021 A1, A2).

Off, the documents are the golden ones (``test_rotation_zero_golden.py``,
unedited); on, only the hostile spawns and ``point_total`` may differ.
"""

from __future__ import annotations

from collections.abc import Collection, Sequence
from typing import Any, cast

import pytest

from isekai_oracle.contract import validate
from isekai_oracle.contract.common import DamageType, FloorEventKind, RoomKind
from isekai_oracle.contract.floor import RANK_POINTS, SPAWN_POINT_FIELDS, Floor, Spawn
from isekai_oracle.contract.rotation import Answer
from isekai_oracle.floors import document, encounters, roster
from isekai_oracle.floors.persona_source import RecordedPersonaSource
from isekai_oracle.floors.rotation_moves import FloorMoves
from isekai_oracle.tests.helpers.persona_allotment import admitting_previous
from isekai_oracle.tests.helpers.stat_blocks import hostile_dumps, hostiles_of
from isekai_oracle.tests.unit.floors.conftest import (
    SEED,
    SEED_CORPUS,
    WORLD,
    _build,
    _build_remembered,
    _first_seed_with_a_miniboss,
)

UNSHARED_KEYS = ("spawns", "point_total")


def _shared(floor: Floor) -> dict[str, Any]:
    """A dump without its hostile spawns and its total: what the setting must never move."""
    dump: dict[str, Any] = floor.model_dump(mode="json")
    hostiles = hostile_dumps(dump)
    neutral = [spawn for spawn in dump["spawns"] if spawn not in hostiles]
    return {key: value for key, value in dump.items() if key not in UNSHARED_KEYS} | {"neutral": neutral}


def _miniboss_rooms(floor: Floor) -> set[str]:
    return {event.room for event in floor.events if event.kind is FloorEventKind.MINIBOSS}


def _chambers(floor: Floor) -> set[str]:
    return {room.id for room in floor.rooms if room.kind is RoomKind.CHAMBER}


class TestTheGate:
    @pytest.mark.parametrize("floor", [0, 5, 10, 13])
    def test_off_no_point_field_is_written(self, source: RecordedPersonaSource, floor: int) -> None:
        dump = _build(floor, source, floor_points=False).model_dump(mode="json")

        assert "point_total" not in dump
        assert all(not set(SPAWN_POINT_FIELDS) & set(spawn) for spawn in dump["spawns"])

    @pytest.mark.usefixtures("two_personas_per_floor")
    @pytest.mark.parametrize("stat_blocks", [False, True])
    @pytest.mark.parametrize("floor", [0, 3, 5, 13, 31])
    def test_on_the_floor_is_valid_and_states_its_total(
        self, source: RecordedPersonaSource, floor: int, stat_blocks: bool
    ) -> None:
        for seed in SEED_CORPUS:
            built = _build(floor, source, seed, stat_blocks=stat_blocks, floor_points=True)
            hostiles = hostiles_of(built)

            check = validate.check_document("floor", built.model_dump(mode="json"))
            assert check.schema_valid, check.detail
            assert check.pydantic_valid, check.detail
            assert hostiles
            assert {spawn.room for spawn in hostiles} <= _chambers(built)
            assert built.point_total == sum(RANK_POINTS[spawn.rank] for spawn in hostiles if spawn.rank)
            assert all((spawn.resist is None) or stat_blocks for spawn in hostiles)
            assert _build(floor, source, seed, stat_blocks=stat_blocks, floor_points=True) == built

    @pytest.mark.usefixtures("two_personas_per_floor")
    @pytest.mark.parametrize("floor", [0, 3, 5, 10, 13, 15])
    def test_the_setting_moves_only_the_hostiles_and_the_total(
        self, source: RecordedPersonaSource, floor: int
    ) -> None:
        for seed in SEED_CORPUS:
            on = _build(floor, source, seed, floor_points=True)
            off = _build(floor, source, seed, floor_points=False)

            assert _shared(on) == _shared(off)
            assert floor == 10 or hostiles_of(on) != hostiles_of(off)

    @pytest.mark.parametrize("kwargs", [{"floor_points": 1}, {"stat_blocks": 1}, {"floor_pointz": True}])
    def test_a_gate_that_is_not_a_bool_or_not_known_is_refused(
        self, source: RecordedPersonaSource, kwargs: dict[str, object]
    ) -> None:
        with pytest.raises(TypeError):
            document.build_floor_document(WORLD, 3, SEED, source, 0, **cast(dict[str, bool], kwargs))


class TestReservedRooms:
    @pytest.mark.parametrize("stat_blocks", [False, True])
    @pytest.mark.parametrize("floor", [10, 20])
    def test_a_boss_floor_holds_only_its_unchanged_boss(
        self, source: RecordedPersonaSource, floor: int, stat_blocks: bool
    ) -> None:
        on = _build(floor, source, stat_blocks=stat_blocks, floor_points=True)

        assert hostiles_of(on) == []
        assert "point_total" not in on.model_dump(mode="json")
        assert on.boss is not None
        assert on == _build(floor, source, stat_blocks=stat_blocks, floor_points=False)

    @pytest.mark.parametrize("floor", [5, 15])
    def test_a_bravests_room_is_left_empty_before_the_pool_is_spent(
        self, source: RecordedPersonaSource, floor: int
    ) -> None:
        claimed = 0
        for seed in range(40):
            built = _build(floor, source, seed, floor_points=True)
            taken = _miniboss_rooms(built) & _chambers(built)
            if not taken:
                continue
            claimed += 1
            hostiles = hostiles_of(built)
            capacity = encounters.encounter_cap(floor) * len(_chambers(built) - taken)
            assert not {spawn.room for spawn in hostiles} & taken
            assert built.point_total == min(encounters.floor_pool(floor), capacity)
            chip = [spawn for spawn in hostiles if spawn.encounter == f"encounter:{floor}:0"]
            assert encounters.encounter_pressure(chip) >= encounters.CHIP_PRESSURE

        assert claimed > 0


class TestMoves:
    @pytest.mark.parametrize(("shift", "total"), [(0.25, 33), (-0.25, 20)])
    def test_a_roster_shift_scales_the_pool_and_moves_only_the_hostiles(
        self, source: RecordedPersonaSource, shift: float, total: int
    ) -> None:
        for seed in SEED_CORPUS:
            shifted = _build_remembered(3, source, None, seed=seed, moves=FloorMoves(shift=shift), floor_points=True)

            assert shifted.point_total == total
            check = validate.check_document("floor", shifted.model_dump(mode="json"))
            assert check.schema_valid, check.detail
            assert check.pydantic_valid, check.detail
            assert _shared(shifted) == _shared(_build_remembered(3, source, None, seed=seed, floor_points=True))

    @pytest.mark.parametrize(("floor", "total"), [(1, 28), (61, 168)])
    def test_the_rooms_hold_what_they_can_of_a_raised_pool(
        self, source: RecordedPersonaSource, floor: int, total: int
    ) -> None:
        """Floor 1's 28 just fits its seven rooms of 4; floor 61's 178 does not fit its 24 of 7."""
        built = _build_remembered(floor, source, None, moves=FloorMoves(shift=0.25), floor_points=True)

        assert encounters.encounter_cap(floor) * len(_chambers(built)) == total
        assert built.point_total == total

    def test_a_bravests_room_stays_empty_under_a_raised_pool(self, source: RecordedPersonaSource) -> None:
        claimed = 0
        for seed in range(40):
            built = _build_remembered(5, source, None, seed=seed, moves=FloorMoves(shift=0.25), floor_points=True)
            taken = _miniboss_rooms(built) & _chambers(built)
            if not taken:
                continue
            claimed += 1
            hostiles = hostiles_of(built)
            capacity = encounters.encounter_cap(5) * len(_chambers(built) - taken)
            assert built.point_total == min(38, capacity)
            assert not {spawn.room for spawn in hostiles} & taken
            chip = [spawn for spawn in hostiles if spawn.encounter == "encounter:5:0"]
            assert encounters.encounter_pressure(chip) >= encounters.CHIP_PRESSURE

        assert claimed > 0

    @pytest.mark.parametrize("shift", [0.25, -0.25])
    def test_a_boss_floor_has_no_pool_to_shift(self, source: RecordedPersonaSource, shift: float) -> None:
        shifted = _build_remembered(10, source, None, moves=FloorMoves(shift=shift), floor_points=True)

        assert "point_total" not in shifted.model_dump(mode="json")
        assert shifted == _build_remembered(10, source, None, floor_points=True)

    def test_a_shift_and_an_answer_apply_together(self, source: RecordedPersonaSource) -> None:
        answer = Answer.model_validate(
            {"op": "answer", "verb": "strike", "attribute": "con", "strength": 3, "damage_type": "heat"}
        )

        def _built(moves: FloorMoves, stat_blocks: bool) -> Floor:
            return _build_remembered(3, source, None, moves=moves, floor_points=True, stat_blocks=stat_blocks)

        both, shift_only = FloorMoves(shift=0.25, answer=answer), FloorMoves(shift=0.25)
        built = _built(both, stat_blocks=True)

        assert built.point_total == 33
        assert built != _built(shift_only, stat_blocks=True)
        assert built != _built(FloorMoves(answer=answer), stat_blocks=True)
        assert all(spawn.resist is not None and DamageType.HEAT in spawn.resist for spawn in hostiles_of(built))
        assert _built(both, stat_blocks=False) == _built(shift_only, stat_blocks=False)

    def test_the_answer_reaches_the_bodies_only_with_stat_blocks(self, source: RecordedPersonaSource) -> None:
        answer = Answer.model_validate({"op": "answer", "verb": "strike", "attribute": "con", "strength": 3})
        moves = FloorMoves(answer=answer)

        off = _build_remembered(3, source, None, moves=moves, floor_points=True)
        on = _build_remembered(3, source, None, moves=moves, floor_points=True, stat_blocks=True)

        assert off == _build_remembered(3, source, None, floor_points=True)
        assert on != _build_remembered(3, source, None, floor_points=True, stat_blocks=True)


class TestUniqueNames:
    @pytest.mark.usefixtures("two_personas_per_floor")
    def test_a_unique_shares_no_name_with_anyone_else_on_the_floor(self, source: RecordedPersonaSource) -> None:
        """Few enough names are taken on floor five that the ten in the pool never run out."""
        beside: dict[str, int] = {"persona": 0, "lineage": 0, "bravest": 0, "boss below": 0, "rumor": 0}
        for seed in range(60):
            built = _build_remembered(
                5,
                source,
                admitting_previous(),
                seed=seed,
                floor_points=True,
                moves=FloorMoves(lineages=("Mara",)),
            )
            uniques = [spawn.name for spawn in hostiles_of(built) if spawn.rank == "unique"]
            assert all(uniques)
            assert len(set(uniques)) == len(uniques)
            others = {
                "persona": {persona.name for persona in built.personas},
                "lineage": {persona.lineage for persona in built.personas if persona.lineage},
                "bravest": {event.name for event in built.events if event.name},
                "boss below": {roster.boss_identity(seed, 10)[0]},
                "rumor": {rumor.subject for rumor in built.rumors},
            }
            for who, names in others.items():
                assert not names & set(uniques), who
                beside[who] += bool(uniques)

        assert min(beside.values()) > 0

    @pytest.mark.usefixtures("two_personas_per_floor")
    def test_every_name_on_the_floor_is_passed_as_taken(
        self, source: RecordedPersonaSource, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        """Each source of names on its own: a chance collision above would miss a source left out."""
        passed: list[set[str]] = []
        name_uniques = encounters.name_uniques

        def _spy(spawns: Sequence[Spawn], seed: int, floor: int, taken: Collection[str]) -> list[Spawn]:
            passed.append(set(taken))
            return name_uniques(spawns, seed, floor, taken)

        monkeypatch.setattr(encounters, "name_uniques", _spy)
        moves = FloorMoves(lineages=("A Lineage Of No One Else",))
        rumored_only = 0
        for seed in SEED_CORPUS:
            built = _build_remembered(5, source, admitting_previous(), seed=seed, floor_points=True, moves=moves)
            taken = passed.pop()
            subjects = {rumor.subject for rumor in built.rumors}
            assert "A Lineage Of No One Else" in taken
            assert {persona.name for persona in built.personas} <= taken
            assert subjects <= taken
            rumored_only += bool(subjects - {persona.name for persona in built.personas})

        assert rumored_only > 0

    def test_a_bravest_nobody_tells_of_is_still_taken(
        self, source: RecordedPersonaSource, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        """Rotation zero holds no persona, so no rumor names the bravest and only the event does."""
        passed: list[set[str]] = []

        def _spy(spawns: Sequence[Spawn], _seed: int, _floor: int, taken: Collection[str]) -> list[Spawn]:
            passed.append(set(taken))
            return list(spawns)

        monkeypatch.setattr(encounters, "name_uniques", _spy)
        built = _build(5, source, _first_seed_with_a_miniboss(5, source), floor_points=True)

        (bravest,) = {event.name for event in built.events if event.name}
        assert built.rumors == []
        assert bravest in passed[-1]
