"""The lost persona on the floor generation builds her on (RFC 0019 A2).

``MintContext.lost`` is the descriptor the turn stored; ``generate_personas``
appends her after the base and kin personas, from keyed streams only, so every
other persona is byte for byte what a build without her makes. She carries the
floor's first record rumors as her facts, a neutral spawn, and no skill,
effect, proficiency or build. No database, no model.
"""

from __future__ import annotations

import pytest

from isekai_oracle.contract import validate
from isekai_oracle.contract.common import ActorKind, RoomKind, RumorAbout
from isekai_oracle.contract.floor import Floor, Persona
from isekai_oracle.domain.run_record import Fact, PreviousRun
from isekai_oracle.floors import curves, lost, personas, rumors, stat_block
from isekai_oracle.floors.lost import StoredLost
from isekai_oracle.floors.persona_source import RecordedPersonaSource
from isekai_oracle.floors.rotation_moves import FloorMoves
from isekai_oracle.tests.helpers.persona_allotment import fixed_persona_count
from isekai_oracle.tests.helpers.run_records import (
    RITE,
    RITE_MOTIF,
    RITE_SKILL,
    death,
    make_previous_run,
    reached,
    rich_facts,
    rite,
)
from isekai_oracle.tests.unit.floors.conftest import SEED, _build_remembered

FLOOR = 12
NAME = "Vess, who reached floor 12"
PERSONA_KEYS = set(Persona.model_fields)
FORBIDDEN_KEYS = {"skill", "skills", "skill_id", "effect", "effects", "proficiency", "motif", "build"}


def _previous(facts: list[Fact], depth: int = FLOOR) -> PreviousRun:
    return make_previous_run(facts, deepest_floor=depth)


def _stored(floor: int = FLOOR, facts: int = curves.LOST_FACTS_MAX, name: str = NAME) -> StoredLost:
    return StoredLost(rotation=1, floor=floor, name=name, facts=facts)


def _the_lost(document: Floor) -> Persona:
    [her] = [persona for persona in document.personas if persona.kind == "lost"]
    return her


class TestHerPlace:
    @pytest.mark.parametrize("base", [0, 1, 2])
    def test_she_is_appended_after_base_and_kin_with_the_next_id_and_one_neutral_spawn(
        self, source: RecordedPersonaSource, monkeypatch: pytest.MonkeyPatch, base: int
    ) -> None:
        fixed_persona_count(monkeypatch, base)
        moves = FloorMoves(lineages=("Ashgate",))
        document = _build_remembered(FLOOR, source, _previous(rich_facts(FLOOR)), lost=_stored(), moves=moves)

        her = _the_lost(document)
        others = document.personas[:-1]
        assert document.personas[-1] == her
        assert len(others) == base + 1
        assert her.id == f"persona:r1:{FLOOR}:{base + 1}"
        assert her.id == personas.next_persona_id(FLOOR, others, 1)
        assert len({persona.id for persona in document.personas}) == len(document.personas)
        [spawn] = [spawn for spawn in document.spawns if spawn.persona_id == her.id]
        assert spawn.actor_kind is ActorKind.NEUTRAL
        assert spawn.room == her.room

    def test_on_a_boss_floor_she_stands_outside_the_boss_room(self, source: RecordedPersonaSource) -> None:
        document = _build_remembered(20, source, _previous(reached(20), 20), lost=_stored(floor=20, facts=2))

        boss_rooms = {room.id for room in document.rooms if room.kind is RoomKind.BOSS}
        assert boss_rooms
        assert _the_lost(document).room not in boss_rooms

    @pytest.mark.parametrize("base", [0, 1, 2])
    def test_every_other_persona_and_spawn_is_byte_identical(
        self, source: RecordedPersonaSource, monkeypatch: pytest.MonkeyPatch, base: int
    ) -> None:
        fixed_persona_count(monkeypatch, base)
        moves = FloorMoves(lineages=("Ashgate",))
        previous = _previous(rich_facts(FLOOR))
        without = _build_remembered(FLOOR, source, previous, moves=moves).model_dump(mode="json")
        with_her = _build_remembered(FLOOR, source, previous, lost=_stored(), moves=moves).model_dump(mode="json")

        her_id = with_her["personas"][-1]["id"]
        assert with_her["personas"][:-1] == without["personas"]
        assert [spawn for spawn in with_her["spawns"] if spawn.get("persona_id") != her_id] == without["spawns"]
        for key in set(without) - {"personas", "spawns", "rumors"}:
            assert with_her[key] == without[key], key
        # RFC 0019 A3: her record rumors follow the base pool, which is whole and unmoved.
        assert with_her["rumors"][: len(without["rumors"])] == without["rumors"]
        assert len(with_her["rumors"]) > len(without["rumors"])


class TestHerFacts:
    def test_she_carries_the_floors_first_record_rumors(self, source: RecordedPersonaSource) -> None:
        document = _build_remembered(FLOOR, source, _previous(rich_facts(FLOOR)), lost=_stored(facts=3))
        player = [rumor.id for rumor in document.rumors if rumor.about is RumorAbout.PLAYER]

        assert _the_lost(document).rumors == player[:3]

    def test_she_carries_no_more_than_the_floor_has(self, source: RecordedPersonaSource) -> None:
        document = _build_remembered(FLOOR, source, _previous(reached(FLOOR)), lost=_stored(facts=4))
        player = [rumor.id for rumor in document.rumors if rumor.about is RumorAbout.PLAYER]

        assert len(player) < curves.LOST_FACTS_MAX
        assert _the_lost(document).rumors == player

    def test_a_deeper_rich_run_carries_at_least_as_many(self, source: RecordedPersonaSource) -> None:
        counts = []
        for depth in (11, 16, 21, 26, 31):
            stored = lost.mint(_previous(rich_facts(depth), depth), 1)
            assert stored is not None
            counts.append(
                len(
                    _the_lost(
                        _build_remembered(depth, source, _previous(rich_facts(depth), depth), lost=stored)
                    ).rumors
                )
            )

        assert counts == sorted(counts)
        assert counts[-1] == curves.LOST_FACTS_MAX


class TestHerName:
    def test_her_name_is_the_stored_one_and_nobody_shares_it(
        self, source: RecordedPersonaSource, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        fixed_persona_count(monkeypatch, 2)
        document = _build_remembered(FLOOR, source, _previous(rich_facts(FLOOR)), lost=_stored())

        assert _the_lost(document).name == NAME
        assert [persona.name for persona in document.personas].count(NAME) == 1
        assert NAME not in {event.name for event in document.events}


class TestNoSkillOrBuild:
    def test_her_keys_are_the_contracts_and_she_carries_no_lineage_source_or_block(
        self, source: RecordedPersonaSource
    ) -> None:
        document = _build_remembered(FLOOR, source, _previous(rich_facts(FLOOR)), lost=_stored())
        dump = _the_lost(document).model_dump(mode="json", exclude_none=True)

        assert set(dump) <= PERSONA_KEYS
        assert not set(dump) & {"lineage", "retired", "source", "attributes", "resist"}
        assert not set(dump) & FORBIDDEN_KEYS
        assert dump["kind"] == "lost"

    def test_with_the_producer_gate_on_her_block_is_keyed_on_her_id_not_the_record(
        self, source: RecordedPersonaSource
    ) -> None:
        stored = _stored(facts=1)
        one = _the_lost(_build_remembered(FLOOR, source, _previous(rich_facts(FLOOR)), lost=stored, stat_blocks=True))
        other = _the_lost(_build_remembered(FLOOR, source, _previous(reached(FLOOR)), lost=stored, stat_blocks=True))

        expected = stat_block.persona_fields(SEED, FLOOR, one.id, one.archetype)["attributes"]
        assert one.attributes == expected
        assert one.id == other.id
        assert one.attributes == other.attributes

    def test_a_rite_reaches_her_only_as_the_rite_rumor(self, source: RecordedPersonaSource) -> None:
        facts: list[Fact] = [*rich_facts(FLOOR), rite()]
        document = _build_remembered(FLOOR, source, _previous(facts), lost=_stored())
        her = _the_lost(document)
        texts = {rumor.id: rumor.text for rumor in document.rumors}
        carried = [texts[rumor_id] for rumor_id in her.rumors]

        rite_text = rumors.RECORD_TEMPLATE_RITE.format(rite=RITE)
        assert [text for text in carried if RITE in text] == [rite_text]
        assert len([text for text in carried if text != rite_text]) <= curves.LOST_FACTS_MAX - 1
        dump = str(her.model_dump(mode="json")) + str(
            [spawn.model_dump(mode="json") for spawn in document.spawns if spawn.persona_id == her.id]
        )
        assert RITE_SKILL not in dump
        assert RITE_MOTIF not in dump
        assert not set(her.model_dump(mode="json")) & FORBIDDEN_KEYS

    def test_her_texts_are_record_templates(self, source: RecordedPersonaSource) -> None:
        facts: list[Fact] = [*reached(FLOOR), *death("Nim", "Old Tam", floor=FLOOR)]
        document = _build_remembered(FLOOR, source, _previous(facts), lost=_stored())
        texts = {rumor.id: rumor.text for rumor in document.rumors}

        assert set(_the_lost(document).rumors) == {
            rumor.id for rumor in document.rumors if rumor.about is RumorAbout.PLAYER
        }
        assert {texts[rumor_id] for rumor_id in _the_lost(document).rumors} == {
            "Nim died on floor 12, and Old Tam is blamed",
            "The last descender got as far as floor 12",
        }


class TestTheDocument:
    @pytest.mark.parametrize("stat_blocks", [False, True])
    def test_it_round_trips_and_satisfies_the_schema(self, source: RecordedPersonaSource, stat_blocks: bool) -> None:
        document = _build_remembered(
            FLOOR, source, _previous(rich_facts(FLOOR)), lost=_stored(), stat_blocks=stat_blocks
        )
        dump = document.model_dump(mode="json")

        assert Floor.model_validate(dump) == document
        check = validate.check_document("floor", dump)
        assert check.schema_valid, check.detail
        assert check.pydantic_valid, check.detail

    def test_no_lost_builds_what_it_built_before(self, source: RecordedPersonaSource) -> None:
        previous = _previous(rich_facts(FLOOR))
        document = _build_remembered(FLOOR, source, previous)

        assert not [persona for persona in document.personas if persona.kind == "lost"]
        assert document == _build_remembered(FLOOR, source, previous, lost=None)
        assert personas.MintContext(FLOOR, SEED, 1).lost is None
