"""The rumor pool's third category: what the previous run's record says about the last descender.

RFC 0010 D-MEMORY. From rotation
one a floor's pool carries ``about: player`` rumors minted from the run that
turned the wheel to it: how deep it got, a Rite the ones below named it, who
died on this floor and who is blamed, and which bravest here was bested. The
wording is the operator's decision, so every string is asserted as a literal.
Pure: no database, no model, no client. Facts go through the real fold
(``fold_facts``); no record JSON is hand-written.
"""

from __future__ import annotations

import json
import re
from collections.abc import Sequence

import pytest

from isekai_oracle.contract import validate
from isekai_oracle.contract.common import RumorAbout, Verb
from isekai_oracle.contract.floor import Floor
from isekai_oracle.contract.rumor import Rumor
from isekai_oracle.domain import run_record
from isekai_oracle.domain.run_record import Fact, RunRecord, VerbUsed
from isekai_oracle.floors import curves, layout, rumors
from isekai_oracle.floors.lost import StoredLost
from isekai_oracle.floors.persona_source import RecordedPersonaSource
from isekai_oracle.tests.helpers.persona_allotment import fixed_persona_count
from isekai_oracle.tests.helpers.run_records import (
    BRAVEST_FLOOR,
    DEATH_FLOOR,
    RITE_MOTIF,
    RITE_SKILL,
    bravest,
    death,
    make_previous_run,
    reached,
    rite,
)
from isekai_oracle.tests.unit.floors.conftest import SEED, _build, _build_remembered

FLOORS = list(range(31))
BESTED_FLOOR = 25
"""A floor whose built document names a bravest, so ``name_the_bravest_rumor`` fires there."""
BESTED_SEED = 2
"""A seed at which ``BESTED_FLOOR``'s document names one (asserted as a precondition where used)."""
LABELS = {run_record.KILLER_PLAYER, run_record.KILLER_ENEMY, run_record.KILLER_NPC}
ACTOR_ID = re.compile(r"(player|npc|enemy|persona):")


def _base(floor: int, seed: int = SEED) -> list[Rumor]:
    return rumors.generate_rumor_pool(floor, seed, None, layout.generate_layout(floor, seed).rooms)


ALL = 99
"""A ``count`` larger than any record has candidates: every candidate is minted."""


def _mint(floor: int, previous: run_record.PreviousRun | None, seed: int = SEED, count: int = ALL) -> list[Rumor]:
    return rumors.mint_record_rumors(_base(floor, seed), floor, seed, previous, count)


def _player(pool: Sequence[Rumor]) -> list[Rumor]:
    return [rumor for rumor in pool if rumor.about is RumorAbout.PLAYER]


def _texts(pool: Sequence[Rumor]) -> list[str]:
    return [rumor.text for rumor in _player(pool)]


def _reached_four_with_a_rite() -> run_record.PreviousRun:
    return make_previous_run([*reached(4), rite()], deepest_floor=4)


def _full(floor: int) -> run_record.PreviousRun:
    """Every candidate kind on ``floor``: three deaths, a Rite, the depth and a bested bravest."""
    facts: list[Fact] = [*reached(4), rite()]
    for index, victim in enumerate(("Ash", "Bryn", "Cole")):
        facts += death(victim, "Old Tam", floor=floor, persona_id=f"persona:{floor}:{index}")
    facts.append(bravest(run_record.PATH_KILL, floor=floor))
    return make_previous_run(facts, deepest_floor=4)


FULL_CANDIDATES = 6
"""``_full``'s candidates: three deaths, one Rite, one depth, one bravest."""


class TestTheWording:
    def test_the_templates_are_the_operators_strings(self) -> None:
        assert rumors.RECORD_TEMPLATE_DEPTH == "The last descender got as far as floor {n}"
        assert rumors.RECORD_TEMPLATE_RITE == "The ones below named the last descender {rite}"
        assert rumors.RECORD_TEMPLATE_DEATH_BLAMED == "{victim} died on floor {n}, and {killer} is blamed"
        assert rumors.RECORD_TEMPLATE_DEATH_UNSAID == "{victim} died on floor {n}, and nobody has said who"
        assert rumors.RECORD_TEMPLATE_DEATH_UNBLAMED == "{victim} died on floor {n}"
        assert rumors.RECORD_TEMPLATE_BRAVEST_BESTED == "{name}, the bravest on floor {n}, was bested"

    def test_no_shipped_name_collides_with_a_killer_label(self) -> None:
        assert {name.lower() for name in rumors.NAMES}.isdisjoint(LABELS)


class TestRotationZeroIsUnchanged:
    @pytest.mark.parametrize("floor", FLOORS)
    def test_a_pool_with_no_previous_run_is_returned_unchanged(self, floor: int) -> None:
        assert _mint(floor, None) == _base(floor)

    @pytest.mark.parametrize("floor", FLOORS)
    def test_generate_rumor_pool_still_mints_no_player_rumor(self, floor: int) -> None:
        assert not _player(_base(floor))

    def test_a_run_with_only_a_deepest_floor_column_and_an_empty_record_mints_nothing(self) -> None:
        previous = make_previous_run(deepest_floor=3)

        assert _mint(DEATH_FLOOR, previous) == _base(DEATH_FLOOR)

    @pytest.mark.parametrize(
        "fact",
        [VerbUsed(floor=2, verb=Verb.DODGE, break_state=None), rite(), bravest(run_record.PATH_KILL)],
        ids=["floors", "rites", "bravest"],
    )
    def test_has_facts_is_true_for_floors_rites_or_bravest_alone(self, fact: Fact) -> None:
        previous = make_previous_run([fact])

        assert previous.has_facts
        assert _player(_mint(DEATH_FLOOR, previous))


class TestTheRiteAndTheDepth:
    @pytest.mark.parametrize("floor", [0, 4, 9, 12])
    def test_a_run_that_reached_four_with_a_rite_names_the_rite_and_the_depth(self, floor: int) -> None:
        texts = _texts(_mint(floor, _reached_four_with_a_rite()))

        assert "The ones below named the last descender Answering Step" in texts
        assert "The last descender got as far as floor 4" in texts

    def test_the_depth_takes_the_deeper_of_the_column_and_the_record(self) -> None:
        assert "The last descender got as far as floor 7" in _texts(
            _mint(0, make_previous_run(reached(2), deepest_floor=7))
        )
        assert "The last descender got as far as floor 6" in _texts(
            _mint(0, make_previous_run(reached(6), deepest_floor=1))
        )

    def test_no_record_rumor_contains_an_actor_id(self) -> None:
        previous = make_previous_run(
            [
                *reached(4),
                rite(),
                *death("Mara", "Old Tam", "player", persona_id="persona:r1:4:0"),
                bravest("yield", floor=DEATH_FLOOR),
            ],
            deepest_floor=4,
        )
        record = previous.record
        ids = {
            *record["floors"][str(DEATH_FLOOR)]["killed"],
            *record["rites"],
            *(rite["motif"] for rite in record["rites"].values()),
            *record["bravest"],
        }

        texts = _texts(_mint(DEATH_FLOOR, previous))

        assert texts
        for text in texts:
            assert not ACTOR_ID.search(text), text
            assert not any(key in text for key in ids), text

    @pytest.mark.parametrize("floor", [0, 4, 5, 12])
    def test_every_record_rumor_has_the_constant_player_subject_and_about_player(self, floor: int) -> None:
        pool = _mint(floor, _full(floor))
        minted = pool[len(pool) - len(_player(pool)) :]

        assert minted
        assert all(rumor.about is RumorAbout.PLAYER for rumor in minted)
        assert all(rumor.subject == "player" for rumor in minted)
        assert rumors.PLAYER_SUBJECT == "player"

    def test_the_rite_rumor_names_only_the_rite_name(self) -> None:
        [rite] = [text for text in _texts(_mint(0, _reached_four_with_a_rite())) if "named" in text]

        assert rite == "The ones below named the last descender Answering Step"
        assert RITE_MOTIF not in rite
        assert RITE_SKILL not in rite


class TestADeathOnThisFloor:
    def _death_texts(self, *killers: str, victim: str | None = "Mara") -> list[str]:
        previous = make_previous_run([*reached(4), *death(victim, *killers)], deepest_floor=4)
        return [text for text in _texts(_mint(DEATH_FLOOR, previous)) if "died" in text]

    def test_a_persona_death_on_this_floor_names_the_victim_and_the_persona_killer(self) -> None:
        assert self._death_texts("Old Tam") == ["Mara died on floor 4, and Old Tam is blamed"]

    def test_a_player_killer_says_nobody_has_said_who(self) -> None:
        assert self._death_texts("player") == ["Mara died on floor 4, and nobody has said who"]

    def test_an_enemy_killer_has_no_blame_clause(self) -> None:
        assert self._death_texts("enemy") == ["Mara died on floor 4"]

    def test_an_unresolved_npc_killer_has_no_blame_clause(self) -> None:
        assert self._death_texts("npc") == ["Mara died on floor 4"]

    def test_a_persona_killer_wins_over_player_in_a_mixed_killers_list(self) -> None:
        assert self._death_texts("player", "Old Tam") == ["Mara died on floor 4, and Old Tam is blamed"]

    def test_the_first_persona_killer_sorted_is_blamed(self) -> None:
        assert self._death_texts("Wren", "Old Tam") == ["Mara died on floor 4, and Old Tam is blamed"]

    def test_enemy_and_player_killers_say_nobody_has_said_who(self) -> None:
        assert self._death_texts("enemy", "player") == ["Mara died on floor 4, and nobody has said who"]

    def test_enemy_and_npc_killers_have_no_blame_clause(self) -> None:
        assert self._death_texts("enemy", "npc") == ["Mara died on floor 4"]

    def test_an_unnamed_victim_mints_nothing(self) -> None:
        assert self._death_texts("Old Tam", victim=None) == []

    def test_a_death_on_another_floor_mints_nothing_here(self) -> None:
        previous = make_previous_run([*reached(4), *death("Mara", "Old Tam", floor=3)], deepest_floor=4)

        assert not [text for text in _texts(_mint(DEATH_FLOOR, previous)) if "died" in text]


class TestTheBravest:
    @pytest.mark.parametrize("path", ["death", "yield", "follow"])
    def test_a_bravest_bested_by_death_yield_or_follow_is_named_on_its_floor(self, path: str) -> None:
        previous = make_previous_run([bravest(path)])

        assert "Bram, the bravest on floor 5, was bested" in _texts(_mint(BRAVEST_FLOOR, previous))

    def test_the_bested_paths_are_death_yield_and_follow(self) -> None:
        assert {"death", "yield", "follow"} == rumors.BESTED_PATHS

    def test_a_bravest_entry_with_no_bested_path_mints_nothing(self) -> None:
        previous = make_previous_run([bravest("flee")])

        assert not [text for text in _texts(_mint(BRAVEST_FLOOR, previous)) if "bravest" in text]

    @pytest.mark.parametrize(
        "fact",
        [bravest(run_record.PATH_KILL, floor=BRAVEST_FLOOR + 1), bravest(run_record.PATH_KILL, name=None)],
        ids=["another-floor", "no-name"],
    )
    def test_a_bravest_on_another_floor_or_with_no_name_mints_nothing_here(self, fact: Fact) -> None:
        previous = make_previous_run([fact])

        assert not [text for text in _texts(_mint(BRAVEST_FLOOR, previous)) if "bravest" in text]


class TestPoolSize:
    """RFC 0019 A3: the base pool is kept whole and ``count`` bounds the record rumors, never ``RUMOR_COUNT_MAX``."""

    @pytest.mark.parametrize("floor", FLOORS)
    @pytest.mark.parametrize(("build", "candidates"), [("rite-and-depth", 2), ("full", FULL_CANDIDATES)])
    def test_the_pool_grows_by_every_record_rumor_uncapped(self, floor: int, build: str, candidates: int) -> None:
        previous = _reached_four_with_a_rite() if build == "rite-and-depth" else _full(floor)

        pool = _mint(floor, previous)

        assert len(pool) == curves.rumor_count(floor) + candidates

    @pytest.mark.parametrize("floor", FLOORS)
    def test_the_base_pool_is_kept_whole_and_the_record_rumors_follow(self, floor: int) -> None:
        pool = _mint(floor, _full(floor))
        kept = len(pool) - len(_player(pool))

        assert pool[:kept] == _base(floor)
        assert all(rumor.about is not RumorAbout.PLAYER for rumor in pool[:kept])
        assert all(rumor.about is RumorAbout.PLAYER for rumor in pool[kept:])

    @pytest.mark.parametrize("floor", FLOORS)
    def test_ids_are_unique_and_consecutive(self, floor: int) -> None:
        pool = _mint(floor, _full(floor))

        assert [rumor.id for rumor in pool] == [f"rumor:{floor}:{index}" for index in range(len(pool))]

    def test_the_count_truncates_from_the_end_of_the_priority_order(self) -> None:
        facts: list[Fact] = [*reached(4), rite()]
        for index, victim in enumerate(("Ash", "Bryn", "Cole")):
            facts += death(victim, "enemy", floor=0, persona_id=f"persona:0:{index}")

        texts = _texts(_mint(0, make_previous_run(facts, deepest_floor=4), count=4))

        assert texts == [
            "Ash died on floor 0",
            "The ones below named the last descender Answering Step",
            "The last descender got as far as floor 4",
            "Bryn died on floor 0",
        ]

    @pytest.mark.parametrize("floor", [0, 12])
    def test_a_count_of_zero_returns_the_pool_unchanged(self, floor: int) -> None:
        assert _mint(floor, _full(floor), count=0) == _base(floor)

    @pytest.mark.parametrize("floor", [0, 12])
    def test_a_count_above_the_candidates_mints_only_the_candidates(self, floor: int) -> None:
        assert len(_player(_mint(floor, _full(floor), count=FULL_CANDIDATES + 5))) == FULL_CANDIDATES
        assert len(_player(_mint(floor, _full(floor), count=2))) == 2

    @pytest.mark.parametrize("floor", [0, 12])
    def test_an_empty_pool_takes_the_record_rumors_from_id_zero(self, floor: int) -> None:
        pool = rumors.mint_record_rumors([], floor, SEED, _full(floor), 3)

        assert [rumor.id for rumor in pool] == [f"rumor:{floor}:{index}" for index in range(3)]
        assert all(rumor.about is RumorAbout.PLAYER for rumor in pool)

    @pytest.mark.parametrize("floor", [0, 12])
    def test_the_record_rumors_start_at_the_pools_own_length(self, floor: int) -> None:
        pool = _mint(floor, _full(floor), count=2)

        assert [rumor.id for rumor in _player(pool)] == [
            f"rumor:{floor}:{len(_base(floor))}",
            f"rumor:{floor}:{len(_base(floor)) + 1}",
        ]


class TestDeterminism:
    @pytest.mark.parametrize("floor", [0, 4, 9, 12])
    @pytest.mark.parametrize("seed", [SEED, SEED + 1])
    def test_the_pool_is_byte_identical_across_builds(self, floor: int, seed: int) -> None:
        first = _mint(floor, _full(floor), seed)
        again = _mint(floor, _full(floor), seed)

        assert json.dumps([rumor.model_dump(mode="json") for rumor in first]) == json.dumps(
            [rumor.model_dump(mode="json") for rumor in again]
        )

    def test_the_rite_choice_does_not_depend_on_record_dict_order(self) -> None:
        previous = make_previous_run([rite(f"Rite {index}", f"skill:{index}") for index in range(8)])
        record = previous.record
        reordered = run_record.PreviousRun(
            run_id=previous.run_id,
            deepest_floor=previous.deepest_floor,
            record=RunRecord(
                v=record["v"],
                floors=record["floors"],
                rites=dict(reversed(record["rites"].items())),
                bravest=record["bravest"],
            ),
        )

        assert list(reordered.record["rites"]) != list(record["rites"])
        for floor in (0, 4, 9):
            assert _mint(floor, reordered) == _mint(floor, previous)

    def test_a_different_seed_may_choose_a_different_rite(self) -> None:
        previous = make_previous_run([rite(f"Rite {index}", f"skill:{index}") for index in range(8)])

        chosen = {
            text for seed in range(SEED, SEED + 20) for text in _texts(_mint(0, previous, seed)) if "named" in text
        }

        assert len(chosen) > 1


class TestTheDocument:
    @pytest.mark.parametrize("floor", [0, 4, 5, 12])
    @pytest.mark.parametrize("rotation", [0, 1])
    def test_build_floor_document_equals_remembered_build_with_no_previous_run(
        self, source: RecordedPersonaSource, floor: int, rotation: int
    ) -> None:
        built = _build(floor, source, rotation=rotation)

        assert _build_remembered(floor, source, None, rotation=rotation) == built
        assert _build_remembered(floor, source, make_previous_run(deepest_floor=3), rotation=rotation) == built

    @pytest.mark.parametrize("floor", [0, 4, 5, 12])
    @pytest.mark.usefixtures("two_personas_per_floor")
    def test_personas_hold_only_ids_from_the_pool_and_only_the_lost_holds_a_record_rumor(
        self, source: RecordedPersonaSource, floor: int
    ) -> None:
        stored = StoredLost(rotation=1, floor=floor, name="Vess, who reached floor 12", facts=2)
        document = _build_remembered(floor, source, _full(floor), lost=stored)
        pool_ids = {rumor.id for rumor in document.rumors}
        player_ids = {rumor.id for rumor in _player(document.rumors)}

        assert len(player_ids) == 2
        for persona in document.personas:
            assert set(persona.rumors) <= pool_ids
            assert bool(player_ids & set(persona.rumors)) == (persona.kind == "lost")

    @pytest.mark.parametrize("floor", [0, 4, 5, 12])
    @pytest.mark.usefixtures("two_personas_per_floor")
    def test_a_record_with_no_lost_mints_no_record_rumor(self, source: RecordedPersonaSource, floor: int) -> None:
        assert not _player(_build_remembered(floor, source, _full(floor)).rumors)

    def test_name_the_bravest_rewrites_the_first_floor_rumor_and_leaves_player_rumors(self) -> None:
        pool = rumors.mint_record_rumors(
            _base(BRAVEST_FLOOR), BRAVEST_FLOOR, SEED, make_previous_run([bravest("yield")]), ALL
        )

        rewritten = rumors.name_the_bravest_rumor(pool, BRAVEST_FLOOR, "Hesk")

        assert rewritten[0].text == "The bravest on floor 5 is Hesk"
        assert _player(rewritten) == _player(pool)
        assert "Bram, the bravest on floor 5, was bested" in _texts(rewritten)

    def test_name_the_bravest_still_rewrites_the_first_floor_rumor_and_leaves_player_rumors(
        self, source: RecordedPersonaSource, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        fixed_persona_count(monkeypatch, 1)
        previous = make_previous_run([*reached(4), rite(), bravest("follow", floor=BESTED_FLOOR)], deepest_floor=4)

        stored = StoredLost(rotation=1, floor=BESTED_FLOOR, name="Vess, who reached floor 25", facts=4)
        document = _build_remembered(BESTED_FLOOR, source, previous, seed=BESTED_SEED, lost=stored)

        [name, *_] = [event.name for event in document.events if event.name is not None]
        floor_rumors = [rumor for rumor in document.rumors if rumor.about is RumorAbout.FLOOR]
        assert floor_rumors[0].text == f"The bravest on floor {BESTED_FLOOR} is {name}"
        # The bravest's fact entered floor 25, so the record, deeper than the column, sets the depth.
        assert _texts(document.rumors) == [
            "The ones below named the last descender Answering Step",
            "The last descender got as far as floor 25",
            "Bram, the bravest on floor 25, was bested",
        ]

    @pytest.mark.parametrize("floor", [0, 4, 5, 12, BESTED_FLOOR])
    def test_a_remembered_document_is_schema_and_pydantic_valid(
        self, source: RecordedPersonaSource, floor: int
    ) -> None:
        dump = _build_remembered(floor, source, _full(floor)).model_dump(mode="json")

        check = validate.check_document("floor", dump)

        assert check.schema_valid, check.detail
        assert check.pydantic_valid, check.detail

    @pytest.mark.parametrize("floor", [0, 4, 5, 12])
    def test_the_rotation_key_and_persona_ids_are_unchanged_by_a_record(
        self, source: RecordedPersonaSource, floor: int
    ) -> None:
        plain = _without_rumors(_build_remembered(floor, source, None))
        remembered = _without_rumors(_build_remembered(floor, source, _full(floor)))

        assert remembered == plain
        assert remembered["rotation"] == 1


def _without_rumors(document: Floor) -> dict[str, object]:
    dump = document.model_dump(mode="json")
    dump.pop("rumors")
    for persona in dump["personas"]:
        persona.pop("rumors")
    return dump


class TestRecordFactIds:
    """The ids the lost persona carries (RFC 0019 A2): the pool's first ``about: player`` rumors, in pool order."""

    def test_only_player_rumors_in_pool_order(self) -> None:
        pool = _mint(12, _full(12))
        player = [rumor.id for rumor in _player(pool)]

        assert rumors.record_fact_ids(pool, 2) == player[:2]
        assert set(rumors.record_fact_ids(pool, len(pool))) == set(player)

    def test_a_count_larger_than_available_returns_all(self) -> None:
        pool = _mint(12, _full(12))

        assert rumors.record_fact_ids(pool, 99) == [rumor.id for rumor in _player(pool)]

    def test_count_zero_and_a_pool_without_player_rumors_return_none(self) -> None:
        assert rumors.record_fact_ids(_mint(12, _full(12)), 0) == []
        assert rumors.record_fact_ids(_base(12), 4) == []
