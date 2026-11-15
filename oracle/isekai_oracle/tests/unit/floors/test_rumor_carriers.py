"""A floor's rumors follow the people who can tell them (RFC 0019 A3, D-RUMORCARRY as proposed).

A floor's carriers are its adventurers (``curves.persona_count``) and its kin;
the lost carries only the record's rumors. No adventurer or kin carrier means no
generated rumor, so a persona-free rotation-zero floor holds none; otherwise the
pool is the existing ``curves.rumor_count`` curve, unchanged. Record rumors are
minted only for the lost, exactly ``min(candidates, lost.facts)`` of them, and an
adventurer never holds one. D-RUMORCARRY and D-WANDER are proposals, not yet in
ARCHITECTURE.md. No database, no model.
"""

from __future__ import annotations

import pytest

from isekai_oracle.contract.common import RumorAbout
from isekai_oracle.contract.floor import Floor, Persona
from isekai_oracle.floors import curves, layout, personas, rumors
from isekai_oracle.floors.lost import StoredLost
from isekai_oracle.floors.persona_source import RecordedPersonaSource
from isekai_oracle.floors.rotation_moves import FloorMoves
from isekai_oracle.tests.helpers.persona_allotment import fixed_persona_count
from isekai_oracle.tests.helpers.run_records import make_previous_run, reached, rich_facts
from isekai_oracle.tests.unit.floors.conftest import FLOOR_CORPUS, SEED, _build, _build_remembered

FLOOR = 12
KIN = FloorMoves(lineages=("Ashgate",))


def _stored(facts: int = curves.LOST_FACTS_MAX, floor: int = FLOOR) -> StoredLost:
    return StoredLost(rotation=1, floor=floor, name="Vess, who reached floor 12", facts=facts)


def _player(document: Floor) -> list[str]:
    return [rumor.id for rumor in document.rumors if rumor.about is RumorAbout.PLAYER]


def _adventurers(document: Floor) -> list[Persona]:
    return [persona for persona in document.personas if persona.kind == "adventurer"]


class TestNoCarrierNoRumor:
    @pytest.mark.parametrize("floor", FLOOR_CORPUS)
    def test_every_rotation_zero_floor_holds_no_rumor(self, source: RecordedPersonaSource, floor: int) -> None:
        document = _build(floor, source)

        assert document.personas == []
        assert document.rumors == []

    @pytest.mark.parametrize("floor", [0, 4, 12])
    def test_an_admitted_rotation_one_floor_with_no_persona_and_no_lost_holds_none(
        self, source: RecordedPersonaSource, monkeypatch: pytest.MonkeyPatch, floor: int
    ) -> None:
        fixed_persona_count(monkeypatch, 0)

        document = _build_remembered(floor, source, make_previous_run(rich_facts(floor), deepest_floor=floor + 11))

        assert document.personas == []
        assert document.rumors == []


class TestACarrierKeepsTheCurve:
    @pytest.mark.parametrize("floor", FLOOR_CORPUS)
    def test_one_adventurer_gets_the_unchanged_pool(
        self, source: RecordedPersonaSource, monkeypatch: pytest.MonkeyPatch, floor: int
    ) -> None:
        fixed_persona_count(monkeypatch, 1)

        document = _build(floor, source)

        expected = rumors.generate_rumor_pool(
            floor, SEED, document.boss.archetype if document.boss else None, layout.generate_layout(floor, SEED).rooms
        )
        assert len(document.rumors) == curves.rumor_count(floor)
        assert [(rumor.id, rumor.about, rumor.subject) for rumor in document.rumors] == [
            (rumor.id, rumor.about, rumor.subject) for rumor in expected
        ]

    def test_a_kin_only_floor_has_a_pool(self, source: RecordedPersonaSource) -> None:
        document = _build_remembered(FLOOR, source, None, moves=KIN)

        assert [persona.kind for persona in document.personas] == ["adventurer"]
        assert document.personas[0].lineage == "Ashgate"
        assert len(document.rumors) == curves.rumor_count(FLOOR)


class TestRecordRumorsAreHerAlone:
    def test_a_lost_only_floor_holds_exactly_her_record_rumors(
        self, source: RecordedPersonaSource, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        fixed_persona_count(monkeypatch, 0)
        previous = make_previous_run(rich_facts(FLOOR), deepest_floor=FLOOR)
        candidates = len(rumors.mint_record_rumors([], FLOOR, SEED, previous, 99))
        stored = _stored(facts=3)

        document = _build_remembered(FLOOR, source, previous, lost=stored)

        [her] = document.personas
        assert candidates > stored.facts
        assert [rumor.about for rumor in document.rumors] == [RumorAbout.PLAYER] * min(candidates, stored.facts)
        assert her.rumors == [rumor.id for rumor in document.rumors]
        assert document.rumors[0].id == f"rumor:{FLOOR}:0"

    def test_a_lost_with_more_facts_than_the_record_holds_gets_what_there_is(
        self, source: RecordedPersonaSource, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        fixed_persona_count(monkeypatch, 0)
        previous = make_previous_run(reached(FLOOR), deepest_floor=FLOOR)
        candidates = len(rumors.mint_record_rumors([], FLOOR, SEED, previous, 99))

        document = _build_remembered(FLOOR, source, previous, lost=_stored(facts=4))

        assert candidates < 4
        assert len(document.rumors) == candidates
        assert document.personas[0].rumors == [rumor.id for rumor in document.rumors]

    def test_adventurers_and_kin_hold_no_player_rumor_and_she_holds_only_those(
        self, source: RecordedPersonaSource, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        fixed_persona_count(monkeypatch, 1)
        previous = make_previous_run(rich_facts(FLOOR), deepest_floor=FLOOR)

        document = _build_remembered(FLOOR, source, previous, lost=_stored(), moves=KIN)

        [her] = [persona for persona in document.personas if persona.kind == "lost"]
        player = set(_player(document))
        assert player
        assert len(_adventurers(document)) == 2
        for persona in _adventurers(document):
            assert not player & set(persona.rumors)
        assert set(her.rumors) == player
        assert [rumor.id for rumor in document.rumors] == [
            f"rumor:{FLOOR}:{index}" for index in range(len(document.rumors))
        ]
        assert len(document.rumors) - len(player) == curves.rumor_count(FLOOR)

    def test_a_remembered_floor_with_no_lost_carries_no_player_rumor(
        self, source: RecordedPersonaSource, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        fixed_persona_count(monkeypatch, 1)
        previous = make_previous_run(rich_facts(FLOOR), deepest_floor=FLOOR)

        document = _build_remembered(FLOOR, source, previous)

        assert not _player(document)
        assert len(document.rumors) == curves.rumor_count(FLOOR)

    def test_a_lost_floor_with_an_adventurer_matches_one_without_her_apart_from_her_rumors(
        self, source: RecordedPersonaSource, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        fixed_persona_count(monkeypatch, 1)
        previous = make_previous_run(rich_facts(FLOOR), deepest_floor=FLOOR)

        plain = _build_remembered(FLOOR, source, previous)
        with_her = _build_remembered(FLOOR, source, previous, lost=_stored())

        assert [p.rumors for p in _adventurers(with_her)] == [p.rumors for p in _adventurers(plain)]
        assert with_her.rumors[: curves.rumor_count(FLOOR)] == plain.rumors


def test_the_carrier_count_is_the_base_count_plus_kin(monkeypatch: pytest.MonkeyPatch) -> None:
    fixed_persona_count(monkeypatch, 1)
    context = personas.MintContext(FLOOR, SEED, 1)

    assert personas.adventurer_count(context, personas.PersonaDraw(admitted=True, lineages=("A", "B"))) == 3
    assert personas.adventurer_count(context, personas.PersonaDraw(admitted=True)) == 1
