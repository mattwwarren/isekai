"""What a floor generated under the world's answer does with it (RFC 0013 A5, #803).

Proposal D-ANSWER, not yet in ARCHITECTURE.md. The answer (A4,
``floors.answer``) reaches generation as ``FloorMoves.answer``. Under the
producer gate (``ISEKAI_SPAWN_ATTRIBUTES``, ``MintContext.stat_blocks``) it
tilts each chamber's archetype draw toward the archetypes that lean on the
answered attribute (one weighted draw per chamber, ``roster.archetype_weights``)
and raises that attribute and, for a typed answer, that resistance on every
hostile and the boss, after the keyed jitter draws (``stat_block.apply_answer``).
With the gate off no part of it applies, so the floor is byte-identical to one
built with no answer (R1). Personas never see it.

Pure: no database, no model (D-LLM).
"""

from __future__ import annotations

import inspect
import random
from types import SimpleNamespace

import pytest

from isekai_oracle.contract import validate
from isekai_oracle.contract.common import ATTRIBUTES, ActorKind, DamageType, RoomKind
from isekai_oracle.contract.floor import ATTRIBUTE_SCALE_MAX, RESIST_MAX, AttributeBlock, Boss, Floor
from isekai_oracle.contract.rotation import Answer
from isekai_oracle.floors import curves, layout, roster, stat_block
from isekai_oracle.floors.persona_source import RecordedPersonaSource
from isekai_oracle.floors.rotation_moves import NO_MOVES, FloorMoves
from isekai_oracle.tests.unit.floors.conftest import SEED, _build_remembered

SEEDS = (SEED, 7, 424242)
FLOORS = list(range(31))
STRENGTHS = (1, 3)
BOSS_FLOORS = (10, 20, 30)
ROOM = "room-a"
"""Any key: a block's stream is keyed on the string it is given, and these tests compare like with like."""


def _answer(attribute: str = "con", strength: int = 2, damage_type: str | None = None) -> Answer:
    document: dict[str, object] = {"op": "answer", "verb": "strike", "attribute": attribute, "strength": strength}
    if damage_type is not None:
        document["damage_type"] = damage_type
    return Answer.model_validate(document)


def _expected_weights(answer: Answer) -> tuple[int, ...]:
    """The flat tilt, read from the bias table: an E1 retune of the table moves this, not the test."""
    return tuple(
        1 + roster.ANSWER_TILT_STEP * answer.strength
        if stat_block.ATTRIBUTE_BIAS_BY_ARCHETYPE.get(archetype, {}).get(answer.attribute, 0) > 0
        else 1
        for archetype in roster.HOSTILE_ARCHETYPES
    )


def _chambers(graph: layout.Layout) -> int:
    return sum(1 for room in graph.rooms if room.kind is RoomKind.CHAMBER)


def _shared_stream(floor: int, seed: int) -> random.Random:
    return random.Random(seed ^ floor ^ roster.ROSTER_SALT)


class TestTheWeights:
    def test_the_shipped_tilt_step_is_one(self) -> None:
        """Tuning, E1 retunes it (#804): a retune fails here, in one place."""
        assert roster.ANSWER_TILT_STEP == 1

    @pytest.mark.parametrize("strength", STRENGTHS)
    @pytest.mark.parametrize("attribute", ATTRIBUTES)
    def test_every_archetype_leaning_on_the_attribute_is_raised_and_the_rest_stay_one(
        self, attribute: str, strength: int
    ) -> None:
        answer = _answer(attribute, strength)

        weights = roster.archetype_weights(answer)

        assert weights == _expected_weights(answer)
        assert all(weight >= 1 for weight in weights)
        assert any(weight > 1 for weight in weights)
        assert roster.archetype_weights(answer) == weights

    @pytest.mark.parametrize(("strength", "weight"), [(1, 2), (3, 4)])
    def test_under_con_only_the_pikeman_is_raised(self, strength: int, weight: int) -> None:
        weights = roster.archetype_weights(_answer("con", strength))

        raised = [archetype for archetype, value in zip(roster.HOSTILE_ARCHETYPES, weights, strict=True) if value > 1]
        assert raised == ["pikeman"]
        assert weights[roster.HOSTILE_ARCHETYPES.index("pikeman")] == 1 + roster.ANSWER_TILT_STEP * strength
        assert weights[roster.HOSTILE_ARCHETYPES.index("pikeman")] == weight


class TestOneDrawPerChamber:
    @pytest.mark.parametrize("strength", STRENGTHS)
    @pytest.mark.parametrize("seed", SEEDS)
    @pytest.mark.parametrize("floor", [0, 3, 10, 17, 30])
    def test_the_shared_stream_makes_one_draw_per_chamber_under_an_answer(
        self, monkeypatch: pytest.MonkeyPatch, floor: int, seed: int, strength: int
    ) -> None:
        made: list[random.Random] = []

        def factory(value: int) -> random.Random:
            rng = random.Random(value)
            made.append(rng)
            return rng

        # Only ``roster``'s module name: ``keyed_random`` imports its own ``random``.
        monkeypatch.setattr(roster, "random", SimpleNamespace(Random=factory))
        graph = layout.generate_layout(floor, seed)
        answer = _answer("con", strength)

        spawns, _ = roster.generate_roster(floor, seed, graph, stat_blocks=True, answer=answer)

        [rng] = made
        chambers = _chambers(graph)
        advanced = _shared_stream(floor, seed)
        for _ in range(chambers):
            advanced.random()
        assert rng.getstate() == advanced.getstate()
        replay = _shared_stream(floor, seed)
        weights = roster.archetype_weights(answer)
        drawn = [replay.choices(roster.HOSTILE_ARCHETYPES, weights=weights)[0] for _ in range(chambers)]
        assert [spawn.archetype for spawn in spawns] == ([] if curves.is_boss_floor(floor) else drawn)

    @pytest.mark.parametrize("answered", [False, True], ids=["no-answer", "answer"])
    @pytest.mark.parametrize("seed", SEEDS)
    @pytest.mark.parametrize("floor", BOSS_FLOORS)
    def test_a_boss_floor_has_no_ordinary_hostile_but_still_draws_once_per_chamber(
        self, monkeypatch: pytest.MonkeyPatch, floor: int, seed: int, answered: bool
    ) -> None:
        """D-CADENCE as amended by #1043: no pack is placed, and every chamber's draw is still made."""
        made: list[random.Random] = []

        def factory(value: int) -> random.Random:
            rng = random.Random(value)
            made.append(rng)
            return rng

        monkeypatch.setattr(roster, "random", SimpleNamespace(Random=factory))
        graph = layout.generate_layout(floor, seed)
        answer = _answer("con", 3) if answered else None

        spawns, boss = roster.generate_roster(floor, seed, graph, stat_blocks=True, answer=answer)

        assert spawns == []
        assert boss is not None
        [rng] = made
        advanced = _shared_stream(floor, seed)
        for _ in range(_chambers(graph)):
            if answer is None:
                advanced.choice(roster.HOSTILE_ARCHETYPES)
            else:
                advanced.random()
        assert rng.getstate() == advanced.getstate()

    def test_the_tilt_draws_the_raised_archetype_more_often(self) -> None:
        def pikemen(answer: Answer | None) -> int:
            count = 0
            for seed in range(120):
                for floor in (1, 2, 3):
                    spawns, _ = roster.generate_roster(
                        floor, seed, layout.generate_layout(floor, seed), stat_blocks=True, answer=answer
                    )
                    count += sum(1 for spawn in spawns if spawn.archetype == "pikeman")
            return count

        assert pikemen(_answer("con", 3)) > pikemen(None)


class TestNoAnswerIsByteIdentical:
    @pytest.mark.parametrize("stat_blocks", [False, True], ids=["gate-off", "gate-on"])
    @pytest.mark.parametrize("seed", SEEDS)
    @pytest.mark.parametrize("floor", FLOORS)
    def test_the_roster_is_the_uniform_draw(self, floor: int, seed: int, stat_blocks: bool) -> None:
        graph = layout.generate_layout(floor, seed)

        spawns, boss = roster.generate_roster(floor, seed, graph, stat_blocks=stat_blocks, answer=None)

        assert (spawns, boss) == roster.generate_roster(floor, seed, graph, stat_blocks=stat_blocks)
        replay = _shared_stream(floor, seed)
        drawn = [replay.choice(roster.HOSTILE_ARCHETYPES) for _ in range(_chambers(graph))]
        assert [spawn.archetype for spawn in spawns] == ([] if curves.is_boss_floor(floor) else drawn)

    @pytest.mark.parametrize("floor", [3, 10, 27])
    def test_the_field_functions_are_unchanged(self, floor: int) -> None:
        for archetype in roster.HOSTILE_ARCHETYPES:
            assert stat_block.hostile_fields(SEED, floor, ROOM, archetype, answer=None) == stat_block.hostile_fields(
                SEED, floor, ROOM, archetype
            )
        for archetype in roster.BOSS_ARCHETYPES:
            assert stat_block.boss_fields(SEED, floor, ROOM, archetype, answer=None) == stat_block.boss_fields(
                SEED, floor, ROOM, archetype
            )


class TestTheGate:
    """R1: with ``ISEKAI_SPAWN_ATTRIBUTES`` off no part of the answer applies, so the floor is byte-identical."""

    @pytest.mark.parametrize("damage_type", [None, "heat"], ids=["untyped", "typed"])
    @pytest.mark.parametrize("strength", STRENGTHS)
    @pytest.mark.parametrize("seed", SEEDS)
    @pytest.mark.parametrize("floor", FLOORS)
    def test_a_gate_off_roster_ignores_the_answer(
        self, floor: int, seed: int, strength: int, damage_type: str | None
    ) -> None:
        graph = layout.generate_layout(floor, seed)

        answered = roster.generate_roster(
            floor, seed, graph, stat_blocks=False, answer=_answer("con", strength, damage_type)
        )

        assert answered == roster.generate_roster(floor, seed, graph, stat_blocks=False)
        spawns, boss = answered
        bodies = [spawn.model_dump(mode="json") for spawn in spawns]
        if boss is not None:
            bodies.append(boss.model_dump(mode="json"))
        assert all("attributes" not in body and "resist" not in body for body in bodies)

    @pytest.mark.parametrize("floor", [1, 3, 10, 20])
    def test_a_gate_off_document_ignores_the_answer(self, source: RecordedPersonaSource, floor: int) -> None:
        answered = _build_remembered(
            floor, source, None, stat_blocks=False, moves=FloorMoves(answer=_answer("con", 3, "heat"))
        )

        plain = _build_remembered(floor, source, None, stat_blocks=False, moves=NO_MOVES)

        assert answered.model_dump(mode="json") == plain.model_dump(mode="json")


class TestTheAttributeRaise:
    @pytest.mark.parametrize("strength", STRENGTHS)
    @pytest.mark.parametrize("attribute", ATTRIBUTES)
    def test_a_hostile_and_a_boss_gain_the_step_on_the_answered_attribute_only(
        self, attribute: str, strength: int
    ) -> None:
        answer = _answer(attribute, strength)
        pairs = [
            (
                stat_block.hostile_fields(SEED, 3, ROOM, archetype),
                stat_block.hostile_fields(SEED, 3, ROOM, archetype, answer=answer),
            )
            for archetype in roster.HOSTILE_ARCHETYPES
        ] + [
            (
                stat_block.boss_fields(SEED, 10, ROOM, archetype),
                stat_block.boss_fields(SEED, 10, ROOM, archetype, answer=answer),
            )
            for archetype in roster.BOSS_ARCHETYPES
        ]

        for plain, answered in pairs:
            before = plain["attributes"].model_dump()
            after = answered["attributes"].model_dump()
            assert after[attribute] == min(
                ATTRIBUTE_SCALE_MAX, before[attribute] + stat_block.ANSWER_ATTRIBUTE_STEP * strength
            )
            assert {key: value for key, value in after.items() if key != attribute} == {
                key: value for key, value in before.items() if key != attribute
            }
            assert ("resist" in answered) == ("resist" in plain)
            assert answered.get("resist") == plain.get("resist")

    def test_the_shipped_steps(self) -> None:
        """Tuning, E1 retunes them (#804)."""
        assert stat_block.ANSWER_ATTRIBUTE_STEP == 3
        assert stat_block.ANSWER_RESIST_STEP == 0.125


class TestTheResistRaise:
    @pytest.mark.parametrize(("strength", "heat"), [(1, 0.625), (3, 0.875)])
    def test_a_censer_bearers_heat_rises_and_its_chill_stays(self, strength: int, heat: float) -> None:
        fields = stat_block.hostile_fields(SEED, 3, ROOM, "censer-bearer", answer=_answer("wis", strength, "heat"))

        assert fields["resist"] == {DamageType.HEAT: heat, DamageType.CHILL: -0.25}

    @pytest.mark.parametrize(("strength", "heat"), [(1, 0.125), (3, 0.375)])
    def test_a_husk_that_resisted_nothing_gains_the_key(self, strength: int, heat: float) -> None:
        assert "resist" not in stat_block.hostile_fields(SEED, 3, ROOM, "husk")

        fields = stat_block.hostile_fields(SEED, 3, ROOM, "husk", answer=_answer("str", strength, "heat"))

        assert fields["resist"] == {DamageType.HEAT: heat}

    def test_a_different_existing_type_keeps_its_key_beside_the_new_one(self) -> None:
        fields = stat_block.hostile_fields(SEED, 3, ROOM, "censer-bearer", answer=_answer("wis", 1, "shock"))

        assert fields["resist"] == {DamageType.HEAT: 0.5, DamageType.CHILL: -0.25, DamageType.SHOCK: 0.125}

    def test_a_kennel_hounds_weakness_lands_on_a_present_zero(self) -> None:
        fields = stat_block.hostile_fields(SEED, 3, ROOM, "kennel-hound", answer=_answer("dex", 2, "shock"))

        assert fields["resist"] == {DamageType.SHOCK: 0.0}
        assert "shock" in fields["resist"]

    @pytest.mark.parametrize("damage_type", ["dark", "light"])
    def test_a_hand_written_reserved_type_raises_uniformly(self, damage_type: str) -> None:
        """``derive_answer`` cannot produce one; ``Resist`` accepts all five, so no special case."""
        fields = stat_block.hostile_fields(SEED, 3, ROOM, "husk", answer=_answer("str", 2, damage_type))

        assert fields["resist"] == {DamageType(damage_type): 0.25}

    def test_an_untyped_answer_leaves_resist_exactly_as_it_was(self) -> None:
        for archetype in roster.HOSTILE_ARCHETYPES:
            plain = stat_block.hostile_fields(SEED, 3, ROOM, archetype)
            answered = stat_block.hostile_fields(SEED, 3, ROOM, archetype, answer=_answer("con", 3))
            assert ("resist" in answered) == ("resist" in plain)
            assert answered.get("resist") == plain.get("resist")


class TestTheClamps:
    @pytest.mark.parametrize("value", [98, 100])
    def test_an_attribute_near_the_top_clamps_at_the_scale(self, value: int) -> None:
        crafted: stat_block.StatBlockFields = {
            "attributes": AttributeBlock.model_validate({**dict.fromkeys(ATTRIBUTES, 50), "con": value})
        }

        raised = stat_block.apply_answer(crafted, _answer("con", 1))

        assert raised["attributes"].con == ATTRIBUTE_SCALE_MAX
        assert crafted["attributes"].con == value

    def test_a_deep_floor_stays_at_the_top(self) -> None:
        answer = _answer("con", 3)

        hostile = stat_block.hostile_fields(SEED, 100, ROOM, "pikeman", answer=answer)
        boss = stat_block.boss_fields(SEED, 100, ROOM, "the-warden", answer=answer)

        assert hostile["attributes"].con == ATTRIBUTE_SCALE_MAX
        assert boss["attributes"].con == ATTRIBUTE_SCALE_MAX

    @pytest.mark.parametrize(("strength", "heat"), [(1, 0.875), (2, 1.0), (3, 1.0)])
    @pytest.mark.parametrize("floor", BOSS_FLOORS)
    def test_the_wardens_heat_clamps_at_full_resistance(self, floor: int, strength: int, heat: float) -> None:
        fields = stat_block.boss_fields(SEED, floor, ROOM, "the-warden", answer=_answer("con", strength, "heat"))

        assert fields["resist"][DamageType.HEAT] == heat
        assert fields["resist"][DamageType.HEAT] <= RESIST_MAX
        boss = Boss(
            name="Warden",
            room=ROOM,
            archetype="the-warden",
            telegraph_tier=curves.boss_telegraph_tier(floor),
            hp_max=curves.boss_hp_max(floor),
            will_max=curves.boss_will_max(floor),
            **fields,
        )
        assert Boss.model_validate(boss.model_dump(mode="json")) == boss


@pytest.mark.usefixtures("two_personas_per_floor")
class TestPersonasNeverSeeIt:
    def test_persona_fields_takes_no_answer(self) -> None:
        assert "answer" not in inspect.signature(stat_block.persona_fields).parameters

    @pytest.mark.parametrize("floor", [3, 10])
    def test_only_the_hostiles_and_the_boss_differ(self, source: RecordedPersonaSource, floor: int) -> None:
        plain = _build_remembered(floor, source, None, stat_blocks=True)

        answered = _build_remembered(
            floor, source, None, stat_blocks=True, moves=FloorMoves(answer=_answer("con", 3, "heat"))
        )

        assert answered.personas == plain.personas
        assert [spawn for spawn in answered.spawns if spawn.persona_id is not None] == [
            spawn for spawn in plain.spawns if spawn.persona_id is not None
        ]
        assert (answered.events, answered.rumors, answered.rooms, answered.edges) == (
            plain.events,
            plain.rumors,
            plain.rooms,
            plain.edges,
        )
        if not curves.is_boss_floor(floor):
            assert [spawn for spawn in answered.spawns if spawn.actor_kind is ActorKind.HOSTILE] != [
                spawn for spawn in plain.spawns if spawn.actor_kind is ActorKind.HOSTILE
            ]
        if curves.is_boss_floor(floor):
            assert answered.boss is not None
            assert plain.boss is not None
            assert answered.boss != plain.boss
            assert answered.boss.model_copy(update={"attributes": None, "resist": None}) == plain.boss.model_copy(
                update={"attributes": None, "resist": None}
            )


class TestTheShape:
    @pytest.mark.parametrize(
        "damage_type", [None, "heat", "chill", "shock"], ids=["untyped", "heat", "chill", "shock"]
    )
    @pytest.mark.parametrize("strength", STRENGTHS)
    @pytest.mark.parametrize("seed", SEEDS)
    @pytest.mark.parametrize("floor", [1, 5, 10, 20, 30])
    def test_every_answered_floor_is_a_valid_document(
        self, source: RecordedPersonaSource, floor: int, seed: int, strength: int, damage_type: str | None
    ) -> None:
        built = _build_remembered(
            floor,
            source,
            None,
            seed=seed,
            stat_blocks=True,
            moves=FloorMoves(answer=_answer("con", strength, damage_type)),
        )
        dump = built.model_dump(mode="json")

        assert Floor.model_validate(dump) == built
        check = validate.check_document("floor", dump)
        assert check.schema_valid, check.detail
        assert check.pydantic_valid, check.detail
        bodies = [spawn for spawn in dump["spawns"] if spawn["persona_id"] is None]
        if "boss" in dump:
            bodies.append(dump["boss"])
        assert bodies
        for body in bodies:
            assert "attributes" in body
            # Absent, or a non-empty table: never ``{}`` and never null.
            assert "resist" not in body or body["resist"]
