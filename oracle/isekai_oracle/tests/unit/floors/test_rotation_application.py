"""What the rotation grammar's moves do to a floor as it is built (RFC 0010 A5, #533).

``roster_mix`` scales a floor's hostile head-count by ``1 + shift`` and
``add_standing`` adds one persona per lineage. Both are pure post-steps on the
draws generation already makes: a floor no move names builds byte for byte
what it built before (``test_rotation_zero_golden.py`` pins rotation zero).
A ``lean`` (D-LEAN in ARCHITECTURE.md) sets the
document's ``ambient`` and ``resilience`` and draws nothing. The world's
``answer`` (RFC 0013 A5) tilts and raises the hostiles and the boss, and only
under the producer gate; ``test_answer_application.py`` pins it in full.
"""

from __future__ import annotations

import math

import pytest

from isekai_oracle.contract.common import ActorKind, DamageType, Verb
from isekai_oracle.contract.floor import Ambient, Floor, Persona, Spawn
from isekai_oracle.contract.rotation import Answer
from isekai_oracle.floors import curves, document, layout, roster, rumors
from isekai_oracle.floors import personas as personas_module
from isekai_oracle.floors.fill import fill_missing_fields
from isekai_oracle.floors.persona_source import RecordedPersonaSource
from isekai_oracle.floors.rotation_moves import FloorMoves
from isekai_oracle.tests.helpers.stat_blocks import hostiles_of
from isekai_oracle.tests.unit.floors.conftest import SEED, WORLD, _build_remembered

HEAT_20 = Ambient(damage_type=DamageType.HEAT, intensity=20)

pytestmark = pytest.mark.usefixtures("two_personas_per_floor")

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
        hostiles = _hostiles(5)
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
        personas_module.PersonaDraw(admitted=True, lineages=lineages),
    )


class TestGeneratePersonasWithLineages:
    def test_one_extra_persona_per_lineage_after_the_base_ones(self) -> None:
        count = curves.persona_count(SEED, ROTATION, FLOOR, admitted=True)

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
        count = curves.persona_count(SEED, ROTATION, FLOOR, admitted=True)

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


def _grown(
    source: RecordedPersonaSource, moves: FloorMoves, *, stat_blocks: bool = False, floor: int = FLOOR
) -> Floor:
    """``_build_remembered``'s floor at rotation one with no record, built with ``moves``.

    ``stat_blocks`` is the producer gate (``ISEKAI_SPAWN_ATTRIBUTES``): an
    answer applies only with it on (RFC 0013 A5, R1).
    """
    return document.build_remembered_floor_document(
        personas_module.MintContext(floor, SEED, ROTATION, stat_blocks), WORLD, source, None, moves=moves
    )


CON_HEAT = Answer(op="answer", verb=Verb.STRIKE, attribute="con", strength=3, damage_type=DamageType.HEAT)
"""A typed answer at full strength: a con raise and a heat raise (RFC 0013 A5)."""
ANSWER_BOSS_FLOOR = 10


class TestAnAnswerOnTheBuiltFloor:
    """RFC 0013 A5 (#803): the answer moves the hostiles and the boss only, and only under the gate."""

    @pytest.mark.parametrize("floor", [FLOOR, ANSWER_BOSS_FLOOR])
    def test_it_changes_the_hostiles_and_the_boss_and_nothing_else(
        self, source: RecordedPersonaSource, floor: int
    ) -> None:
        plain = _grown(source, FloorMoves(), stat_blocks=True, floor=floor)

        answered = _grown(source, FloorMoves(answer=CON_HEAT), stat_blocks=True, floor=floor)

        if curves.is_boss_floor(floor):
            assert hostiles_of(answered) == hostiles_of(plain) == []
        else:
            assert hostiles_of(answered) != hostiles_of(plain)
        assert [spawn.room for spawn in hostiles_of(answered)] == [spawn.room for spawn in hostiles_of(plain)]
        assert [spawn.count for spawn in hostiles_of(answered)] == [spawn.count for spawn in hostiles_of(plain)]
        assert [spawn.telegraph_tier for spawn in hostiles_of(answered)] == [
            spawn.telegraph_tier for spawn in hostiles_of(plain)
        ]
        assert (answered.rooms, answered.edges, answered.personas, answered.rumors, answered.events) == (
            plain.rooms,
            plain.edges,
            plain.personas,
            plain.rumors,
            plain.events,
        )
        assert [spawn for spawn in answered.spawns if spawn.actor_kind is ActorKind.NEUTRAL] == [
            spawn for spawn in plain.spawns if spawn.actor_kind is ActorKind.NEUTRAL
        ]
        for spawn in hostiles_of(answered):
            assert spawn.resist is not None
            assert DamageType.HEAT in spawn.resist
        if curves.is_boss_floor(floor):
            assert answered.boss is not None
            assert plain.boss is not None
            assert answered.boss.archetype == plain.boss.archetype
            assert answered.boss != plain.boss

    def test_it_composes_with_a_shift(self, source: RecordedPersonaSource) -> None:
        answered = _grown(source, FloorMoves(answer=CON_HEAT), stat_blocks=True)

        both = _grown(source, FloorMoves(shift=0.2, answer=CON_HEAT), stat_blocks=True)

        assert hostiles_of(both) == roster.apply_roster_shift(hostiles_of(answered), 0.2)
        assert both.personas == answered.personas

    def test_with_the_gate_off_it_changes_nothing(self, source: RecordedPersonaSource) -> None:
        plain = _grown(source, FloorMoves(shift=0.2))

        answered = _grown(source, FloorMoves(shift=0.2, answer=CON_HEAT))

        assert answered.model_dump(mode="json") == plain.model_dump(mode="json")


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

    def test_a_lean_sets_the_ambient_and_the_resilience(self, source: RecordedPersonaSource) -> None:
        grown = _grown(source, FloorMoves(ambient=HEAT_20, resilience=30))

        assert grown.ambient == HEAT_20
        assert grown.resilience == 30
        dumped = grown.model_dump(mode="json")
        assert dumped["ambient"] == {"damage_type": "heat", "intensity": 20}
        assert dumped["resilience"] == 30

    def test_with_no_lean_both_keys_are_absent_never_null(self, source: RecordedPersonaSource) -> None:
        dumped = _grown(source, FloorMoves(shift=0.2)).model_dump(mode="json")

        assert "ambient" not in dumped
        assert "resilience" not in dumped

    def test_a_resilience_of_zero_is_present(self, source: RecordedPersonaSource) -> None:
        dumped = _grown(source, FloorMoves(resilience=0)).model_dump(mode="json")

        assert dumped["resilience"] == 0
        assert "ambient" not in dumped

    def test_an_ambient_only_lean_leaves_resilience_absent(self, source: RecordedPersonaSource) -> None:
        dumped = _grown(source, FloorMoves(ambient=HEAT_20)).model_dump(mode="json")

        assert dumped["ambient"] == {"damage_type": "heat", "intensity": 20}
        assert "resilience" not in dumped

    def test_a_lean_and_a_shift_act_independently(self, source: RecordedPersonaSource) -> None:
        shifted = _grown(source, FloorMoves(shift=0.2))

        both = _grown(source, FloorMoves(shift=0.2, ambient=HEAT_20, resilience=30))

        assert both.model_copy(update={"ambient": None, "resilience": None}) == shifted
        assert (both.ambient, both.resilience) == (HEAT_20, 30)

    def test_a_lean_draws_nothing(self, source: RecordedPersonaSource) -> None:
        """No RNG is added: every generated part is byte-identical to the floor built with no lean."""
        plain = _grown(source, FloorMoves())

        leaned = _grown(source, FloorMoves(ambient=HEAT_20, resilience=70))

        expected = plain.model_dump(mode="json")
        actual = leaned.model_dump(mode="json")
        assert {key: value for key, value in actual.items() if key not in {"ambient", "resilience"}} == expected
        assert actual["spawns"] == expected["spawns"]
        assert actual["personas"] == expected["personas"]
        assert actual["rumors"] == expected["rumors"]


class TestFillOnReadNeverDerivesALean:
    """``ambient`` and ``resilience`` come only from a lean at generation, never from fill-on-read."""

    def test_a_stored_document_without_them_stays_without_them(self, source: RecordedPersonaSource) -> None:
        stored = _grown(source, FloorMoves()).model_dump(mode="json")

        filled, changed, _ = fill_missing_fields(stored, SEED, FLOOR)

        assert not changed
        assert "ambient" not in filled
        assert "resilience" not in filled

    def test_a_stored_lean_is_kept_as_it_is(self, source: RecordedPersonaSource) -> None:
        stored = _grown(source, FloorMoves(ambient=HEAT_20, resilience=0)).model_dump(mode="json")

        filled, changed, _ = fill_missing_fields(stored, SEED, FLOOR)

        assert not changed
        assert filled["ambient"] == {"damage_type": "heat", "intensity": 20}
        assert filled["resilience"] == 0
