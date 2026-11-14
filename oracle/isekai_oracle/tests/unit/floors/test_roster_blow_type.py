"""The oracle derives a hostile spawn's blow type (RFC 0014 A2).

A hostile spawn of a tabled archetype (``stat_block.BLOW_TYPE_BY_ARCHETYPE``)
carries a ``blow_type``; every other body never does. The lookup rides the
producer gate (``ISEKAI_SPAWN_ATTRIBUTES``, through ``stat_blocks``) and draws
nothing, so the stream is the one it was. These are the generator-side pins:
the contract-level refusals live in ``test_floor_blow_type.py``, the table's
parity with the shared fixture in ``test_stat_block_parity.py``. No test hits a
model (D-LLM).
"""

from __future__ import annotations

import pytest

from isekai_oracle.contract import validate
from isekai_oracle.contract.common import ActorKind
from isekai_oracle.contract.floor import BLOW_TYPE_FIELD, Floor, Persona, Spawn
from isekai_oracle.contract.rotation import Answer
from isekai_oracle.core.config import settings
from isekai_oracle.floors import document, layout, personas, roster, stat_block
from isekai_oracle.floors.persona_source import RecordedPersonaSource
from isekai_oracle.tests.unit.floors.conftest import SEED, WORLD, _build

pytestmark = pytest.mark.usefixtures("two_personas_per_floor")

FLOORS = list(range(31))
SEEDS = (SEED, 7, 424242)
DOCUMENT_FLOORS = (3, 10, 20)
TYPED_DOCUMENT_FLOORS = (3, 9, 19)
"""Floors whose documents place hostile packs: a boss floor places none (D-CADENCE as amended by #1043)."""
BOSS_DOCUMENT_FLOORS = (10, 20)
ROTATIONS = (0, 1, 2)
MEASURED_SHARE = {0: (369, 1035), 1: (297, 1035), 2: (247, 1035), 3: (198, 1035)}
"""Typed and total hostile spawns over ``SEEDS`` x ``FLOORS``, by answer strength (0 is no answer).

Measured, and deterministic under the fixed seeds. Expected from the draw: two
of the six archetypes are tabled, so 1/3 with no answer; a ``con`` answer
tilts pikeman alone (weight ``1 + strength``), so 2/7 at strength 1 and 2/9 at
strength 3. A layout or roster retune moves the counts: re-measure them, and
the bound below is the invariant that must hold. Re-measured under #1043, when
the boss floors stopped placing hostile packs."""


def _roster(floor: int, seed: int, *, answer: Answer | None = None) -> list[Spawn]:
    spawns, _ = roster.generate_roster(
        floor, seed, layout.generate_layout(floor, seed), stat_blocks=True, answer=answer
    )
    return list(spawns)


def _answer(strength: int) -> Answer:
    return Answer.model_validate({"op": "answer", "verb": "strike", "attribute": "con", "strength": strength})


def _share(answer: Answer | None) -> tuple[int, int]:
    typed = total = 0
    for seed in SEEDS:
        for floor in FLOORS:
            spawns = _roster(floor, seed, answer=answer)
            total += len(spawns)
            typed += sum(spawn.blow_type is not None for spawn in spawns)
    return typed, total


class TestTheGeneratorSweep:
    def test_a_typed_spawn_is_a_tabled_unnamed_hostile_and_carries_its_archetypes_type(self) -> None:
        for seed in SEEDS:
            for floor in FLOORS:
                for spawn in _roster(floor, seed):
                    assert spawn.blow_type == stat_block.blow_type_for(spawn.archetype)
                    if spawn.blow_type is not None:
                        assert spawn.actor_kind is ActorKind.HOSTILE
                        assert spawn.persona_id is None
                        assert spawn.archetype in stat_block.BLOW_TYPE_BY_ARCHETYPE

    def test_the_typed_archetypes_seen_are_exactly_the_tables_keys(self) -> None:
        seen = {
            spawn.archetype
            for seed in SEEDS
            for floor in FLOORS
            for spawn in _roster(floor, seed)
            if spawn.blow_type is not None
        }

        assert seen == set(stat_block.BLOW_TYPE_BY_ARCHETYPE)

    def test_the_typed_share_of_hostile_spawns_is_inside_the_bound(self) -> None:
        typed, total = _share(None)

        assert 0 < typed / total < 1 / 2
        assert (typed, total) == MEASURED_SHARE[0]

    @pytest.mark.parametrize("strength", [1, 2, 3])
    def test_the_typed_share_stays_inside_the_bound_under_a_derivable_answer(self, strength: int) -> None:
        """``con`` is the only attribute a shipped derivation answers with; it tilts pikeman alone."""
        typed, total = _share(_answer(strength))

        assert 0 < typed / total < 1 / 2
        assert (typed, total) == MEASURED_SHARE[strength]

    @pytest.mark.parametrize("floor", [10, 20, 30])
    @pytest.mark.parametrize("seed", SEEDS)
    def test_a_boss_never_carries_a_blow_type(self, floor: int, seed: int) -> None:
        _, boss = roster.generate_roster(floor, seed, layout.generate_layout(floor, seed), stat_blocks=True)

        assert boss is not None
        assert BLOW_TYPE_FIELD not in boss.model_dump(mode="json")


class TestWholeDocuments:
    @pytest.mark.parametrize("rotation", ROTATIONS)
    @pytest.mark.parametrize("floor", BOSS_DOCUMENT_FLOORS)
    def test_a_boss_floor_types_no_spawn(self, floor: int, rotation: int, source: RecordedPersonaSource) -> None:
        dump = _build(floor, source, SEED, rotation, stat_blocks=True).model_dump(mode="json")

        assert all(spawn["actor_kind"] != ActorKind.HOSTILE.value for spawn in dump["spawns"])
        assert all(BLOW_TYPE_FIELD not in body for body in dump["spawns"])
        assert BLOW_TYPE_FIELD not in dump["boss"]

    @pytest.mark.parametrize("rotation", ROTATIONS)
    @pytest.mark.parametrize("floor", TYPED_DOCUMENT_FLOORS)
    def test_only_a_hostile_spawn_is_typed(self, floor: int, rotation: int, source: RecordedPersonaSource) -> None:
        built = _build(floor, source, SEED, rotation, stat_blocks=True)

        dump = built.model_dump(mode="json")

        assert any(BLOW_TYPE_FIELD in body for body in dump["spawns"])
        for spawn in built.spawns:
            if spawn.persona_id is not None:
                assert spawn.actor_kind is ActorKind.NEUTRAL
                assert spawn.blow_type is None
            if spawn.blow_type is not None:
                assert spawn.actor_kind is ActorKind.HOSTILE
        assert all(BLOW_TYPE_FIELD not in persona for persona in dump["personas"])
        assert BLOW_TYPE_FIELD not in dump.get("boss", {})
        if rotation:
            assert all(persona.id.startswith(f"persona:r{rotation}:") for persona in built.personas)

    @pytest.mark.parametrize("rotation", ROTATIONS)
    @pytest.mark.parametrize("floor", DOCUMENT_FLOORS)
    def test_the_document_round_trips_and_validates(
        self, floor: int, rotation: int, source: RecordedPersonaSource
    ) -> None:
        dump = _build(floor, source, SEED, rotation, stat_blocks=True).model_dump(mode="json")

        assert Floor.model_validate(dump).model_dump(mode="json") == dump
        check = validate.check_document("floor", dump)
        assert check.schema_valid, check.detail
        assert check.pydantic_valid, check.detail

    @pytest.mark.parametrize("floor", DOCUMENT_FLOORS)
    def test_the_same_floor_and_seed_build_the_same_document(self, floor: int, source: RecordedPersonaSource) -> None:
        first = _build(floor, source, SEED, 0, stat_blocks=True).model_dump(mode="json")
        second = _build(floor, source, SEED, 0, stat_blocks=True).model_dump(mode="json")

        assert first == second


class TestNoStreamDraw:
    @pytest.mark.parametrize("seed", SEEDS)
    @pytest.mark.parametrize("floor", FLOORS)
    def test_a_gate_on_roster_without_its_blow_types_is_the_gate_on_roster_before_them(
        self, floor: int, seed: int
    ) -> None:
        """The lookup consumes no stream: the archetypes drawn are the gate-off ones, in room order."""
        graph = layout.generate_layout(floor, seed)
        on, _ = roster.generate_roster(floor, seed, graph, stat_blocks=True)
        off, _ = roster.generate_roster(floor, seed, graph)

        stripped = [
            spawn.model_copy(update={"attributes": None, "resist": None, BLOW_TYPE_FIELD: None}) for spawn in on
        ]
        assert stripped == off


@pytest.mark.usefixtures("spawn_attributes_off")
class TestTheGateOff:
    def test_the_shipped_gate_helper_reads_off(self) -> None:
        assert stat_block.derivation_enabled() is False
        assert settings.spawn_attributes is False

    @pytest.mark.parametrize("seed", SEEDS)
    @pytest.mark.parametrize("floor", FLOORS)
    def test_no_spawn_boss_or_persona_carries_a_blow_type(self, floor: int, seed: int) -> None:
        graph = layout.generate_layout(floor, seed)

        spawns, boss = roster.generate_roster(floor, seed, graph, stat_blocks=stat_block.derivation_enabled())

        assert all(BLOW_TYPE_FIELD not in spawn.model_dump(mode="json") for spawn in spawns)
        if boss is not None:
            assert BLOW_TYPE_FIELD not in boss.model_dump(mode="json")

    @pytest.mark.parametrize("floor", FLOORS)
    def test_an_explicit_false_yields_none(self, floor: int) -> None:
        graph = layout.generate_layout(floor, SEED)

        spawns, _ = roster.generate_roster(floor, SEED, graph, stat_blocks=False)

        assert all(spawn.blow_type is None for spawn in spawns)

    @pytest.mark.parametrize("floor", DOCUMENT_FLOORS)
    def test_a_built_document_has_no_blow_type_anywhere(self, floor: int, source: RecordedPersonaSource) -> None:
        built = document.build_floor_document(
            WORLD, floor, SEED, source, 0, stat_blocks=stat_block.derivation_enabled()
        )

        dump = built.model_dump(mode="json")

        assert all(BLOW_TYPE_FIELD not in body for body in dump["spawns"])
        assert all(BLOW_TYPE_FIELD not in body for body in dump["personas"])
        assert BLOW_TYPE_FIELD not in dump.get("boss", {})


class TestRosterShift:
    @pytest.mark.parametrize("shift", [0.25, -0.25])
    def test_a_shifted_spawn_keeps_its_source_spawns_blow_type(self, shift: float) -> None:
        for floor in (7, 12, 25):
            spawns = _roster(floor, SEED)
            by_room = {spawn.room: spawn.blow_type for spawn in spawns}
            assert any(blow is not None for blow in by_room.values())

            shifted = roster.apply_roster_shift(spawns, shift)

            assert shifted
            for spawn in shifted:
                assert spawn.blow_type == by_room[spawn.room]


class TestANeutralSpawn:
    def test_spawn_for_never_types_a_persona(self, source: RecordedPersonaSource) -> None:
        built = _build(3, source, SEED, 0, stat_blocks=True)
        persona: Persona = built.personas[0]

        spawn = personas.spawn_for(persona)

        assert spawn.blow_type is None
        assert BLOW_TYPE_FIELD not in spawn.model_dump(mode="json")
