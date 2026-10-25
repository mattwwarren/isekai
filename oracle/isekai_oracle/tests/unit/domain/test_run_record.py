"""The run's record, folded from facts (RFC 0010 D-MEMORY).

Pure: every case here builds facts, folds them into a plain record and reads it
back. What the service does with the record -- which row, which session -- is
``tests/integration/test_run_service.py``'s.
"""

from __future__ import annotations

import itertools
import json

import pytest

from isekai_oracle.contract.common import DamageType, SocialBreakState, Verb
from isekai_oracle.contract.floor import PERSONA_NAME_MAX_LEN, Floor, FloorEvent, Persona
from isekai_oracle.contract.link_death import DeathPayload
from isekai_oracle.contract.link_session import MAX_HELLO_ACTORS
from isekai_oracle.contract.skill import SKILL_NAME_MAX_LEN
from isekai_oracle.domain import run_record
from isekai_oracle.domain.run_record import (
    BravestBested,
    CellsShaped,
    Fact,
    FloorEntry,
    PersonaKilled,
    RiteGranted,
    RunRecord,
    VerbUsed,
    WeightedKill,
)
from isekai_oracle.services import teaching_service
from isekai_oracle.tests.helpers.events import make_ctx, make_event
from isekai_oracle.tests.helpers.run_records import fold_facts, make_previous_run

PLAYER = "player:1"
PERSONA_ID = "persona:2:0"
BRAVEST_EVENT_ID = "event:5:0"


def _canonical(record: RunRecord) -> str:
    return json.dumps(record, sort_keys=True)


class TestApply:
    def test_an_empty_record_is_versioned_and_holds_nothing(self) -> None:
        assert run_record.empty_record() == {"v": 1, "floors": {}, "rites": {}, "bravest": {}}

    def test_a_verb_is_counted_on_its_floor_and_a_break_by_its_state(self) -> None:
        record = fold_facts(
            [
                VerbUsed(floor=2, verb=Verb.STRIKE, break_state=None),
                VerbUsed(floor=2, verb=Verb.STRIKE, break_state=None),
                VerbUsed(floor=2, verb=Verb.PERSUADE, break_state=SocialBreakState.YIELD),
            ]
        )

        expected: dict[str, FloorEntry] = {
            "2": {"verbs": {"persuade": 1, "strike": 2}, "breaks": {"yield": 1}, "killed": {}},
        }
        assert record["floors"] == expected

    def test_a_killed_persona_is_named_with_its_killers(self) -> None:
        record = fold_facts(
            [
                PersonaKilled(floor=3, persona_id=PERSONA_ID, name="Mara", killer="player"),
                PersonaKilled(floor=3, persona_id=PERSONA_ID, name="Mara", killer="Old Tam"),
            ]
        )

        assert record["floors"]["3"]["killed"] == {PERSONA_ID: {"name": "Mara", "killers": ["Old Tam", "player"]}}

    def test_a_rite_is_named_with_its_motif(self) -> None:
        record = fold_facts([RiteGranted(skill_id="skill:a", name="Answering Step", motif="dodge_then_strike")])

        assert record["rites"] == {"skill:a": {"name": "Answering Step", "motif": "dodge_then_strike"}}
        assert record["floors"] == {}

    def test_a_bravest_records_every_path_it_was_bested_by(self) -> None:
        record = fold_facts(
            [
                BravestBested(floor=5, event_id=BRAVEST_EVENT_ID, name="Hesk", path="yield"),
                BravestBested(floor=5, event_id=BRAVEST_EVENT_ID, name=None, path=run_record.PATH_KILL),
            ]
        )

        assert record["bravest"] == {BRAVEST_EVENT_ID: {"floor": 5, "name": "Hesk", "paths": ["death", "yield"]}}
        # A bravest stood on a floor, so the floor was entered.
        assert "5" in record["floors"]

    @pytest.mark.parametrize(
        "fact",
        [
            PersonaKilled(floor=3, persona_id=PERSONA_ID, name="Mara", killer="player"),
            RiteGranted(skill_id="skill:a", name="Answering Step", motif="dodge_then_strike"),
            BravestBested(floor=5, event_id=BRAVEST_EVENT_ID, name="Hesk", path="follow"),
        ],
    )
    def test_folding_a_set_valued_fact_twice_changes_nothing(self, fact: Fact) -> None:
        once = fold_facts([fact])

        assert fold_facts([fact, fact]) == once

    def test_a_counted_fact_counts_every_arrival(self) -> None:
        fact = VerbUsed(floor=1, verb=Verb.DODGE, break_state=None)

        assert fold_facts([fact, fact, fact])["floors"]["1"]["verbs"] == {"dodge": 3}


class TestOrderIndependence:
    FACTS: tuple[Fact, ...] = (
        VerbUsed(floor=2, verb=Verb.STRIKE, break_state=None),
        VerbUsed(floor=1, verb=Verb.SOOTHE, break_state=SocialBreakState.FOLLOW),
        PersonaKilled(floor=2, persona_id=PERSONA_ID, name="Mara", killer="player"),
        PersonaKilled(floor=2, persona_id=PERSONA_ID, name="Mara", killer="enemy"),
        RiteGranted(skill_id="skill:b", name="Second", motif="m2"),
        RiteGranted(skill_id="skill:a", name="First", motif="m1"),
        BravestBested(floor=5, event_id=BRAVEST_EVENT_ID, name=None, path="death"),
        BravestBested(floor=5, event_id=BRAVEST_EVENT_ID, name="Hesk", path="yield"),
        WeightedKill(floor=2, verb=Verb.STRIKE, damage_type="heat", overkill=1.1),
        WeightedKill(floor=2, verb=Verb.STRIKE, damage_type=None, overkill=2.2),
    )

    def test_any_permutation_folds_to_identical_json(self) -> None:
        expected = _canonical(fold_facts(list(self.FACTS)))

        for permutation in itertools.islice(itertools.permutations(self.FACTS), 0, None, 97):
            assert _canonical(fold_facts(list(permutation))) == expected

    def test_two_names_for_one_key_settle_on_the_smaller_either_way(self) -> None:
        first = RiteGranted(skill_id="skill:a", name="Zed", motif="m")
        second = RiteGranted(skill_id="skill:a", name="Abe", motif="m")

        assert fold_facts([first, second]) == fold_facts([second, first])
        assert fold_facts([first, second])["rites"]["skill:a"]["name"] == "Abe"


class TestCaps:
    def test_floors_keep_the_smallest_numbers_whatever_the_order(self) -> None:
        facts: list[Fact] = [
            VerbUsed(floor=floor, verb=Verb.DODGE, break_state=None) for floor in range(run_record.MAX_FLOORS + 5)
        ]

        forward = fold_facts(facts)
        backward = fold_facts(list(reversed(facts)))

        assert forward == backward
        assert sorted(int(floor) for floor in forward["floors"]) == list(range(run_record.MAX_FLOORS))

    def test_rites_keep_the_smallest_ids(self) -> None:
        facts: list[Fact] = [
            RiteGranted(skill_id=f"skill:{index:03d}", name="r", motif="m")
            for index in range(run_record.MAX_RITES + 3)
        ]

        record = fold_facts(list(reversed(facts)))

        assert sorted(record["rites"]) == [f"skill:{index:03d}" for index in range(run_record.MAX_RITES)]

    def test_kills_per_floor_and_killers_are_capped(self) -> None:
        facts: list[Fact] = [
            PersonaKilled(floor=1, persona_id=f"persona:1:{index:03d}", name="n", killer="player")
            for index in range(run_record.MAX_KILLED_PER_FLOOR + 2)
        ]
        facts += [
            PersonaKilled(floor=1, persona_id="persona:1:000", name="n", killer=f"killer {index}")
            for index in range(run_record.MAX_KILLERS + 2)
        ]

        record = fold_facts(facts)

        killed = record["floors"]["1"]["killed"]
        assert len(killed) == run_record.MAX_KILLED_PER_FLOOR
        assert len(killed["persona:1:000"]["killers"]) == run_record.MAX_KILLERS
        assert killed["persona:1:000"]["killers"] == sorted(killed["persona:1:000"]["killers"])

    def test_kills_are_capped_across_the_whole_record(self) -> None:
        facts: list[Fact] = [
            PersonaKilled(floor=floor, persona_id=f"persona:{floor}:{index:03d}", name="n", killer="player")
            for floor in range(1, 12)
            for index in range(run_record.MAX_KILLED_PER_FLOOR)
        ]

        forward = fold_facts(facts)
        backward = fold_facts(list(reversed(facts)))

        assert forward == backward
        total = sum(len(entry["killed"]) for entry in forward["floors"].values())
        assert total == run_record.MAX_KILLED_TOTAL
        # The shallowest floors keep their kills; the deepest lose theirs first.
        assert len(forward["floors"]["1"]["killed"]) == run_record.MAX_KILLED_PER_FLOOR

    def test_bravest_are_capped(self) -> None:
        facts: list[Fact] = [
            BravestBested(floor=5, event_id=f"event:{index:03d}", name=None, path="yield")
            for index in range(run_record.MAX_BRAVEST + 4)
        ]

        assert len(fold_facts(facts)["bravest"]) == run_record.MAX_BRAVEST

    def test_names_are_whitespace_collapsed_and_clipped(self) -> None:
        record = fold_facts(
            [
                RiteGranted(skill_id="skill:a", name="  Answering \n  Step " + "x" * 80, motif="m"),
                PersonaKilled(floor=1, persona_id=PERSONA_ID, name="Mara\t\tthe " + "y" * 80, killer="player"),
            ]
        )

        rite_name = record["rites"]["skill:a"]["name"]
        assert rite_name.startswith("Answering Step x")
        assert len(rite_name) == SKILL_NAME_MAX_LEN
        persona_name = record["floors"]["1"]["killed"][PERSONA_ID]["name"]
        assert persona_name is not None
        assert persona_name.startswith("Mara the y")
        assert len(persona_name) == PERSONA_NAME_MAX_LEN

    def test_ids_are_clipped(self) -> None:
        record = fold_facts([RiteGranted(skill_id="skill:" + "z" * 200, name="r", motif="m" * 200)])

        [(skill_id, rite)] = record["rites"].items()
        assert len(skill_id) == run_record.ID_MAX_LEN
        assert len(rite["motif"]) == run_record.ID_MAX_LEN

    def test_a_record_with_every_cap_full_stays_inside_the_named_bound(self) -> None:
        """The aggregate bound: every cap full, every string at its longest, still under ``MAX_RECORD_CHARS``.

        Every batch rewrites the whole JSONB value, so the bound is on the
        record as a whole rather than on any one list of it.
        """
        long_name = "n" * 200
        facts: list[Fact] = []
        for floor in range(run_record.MAX_FLOORS):
            facts += [VerbUsed(floor=floor, verb=verb, break_state=None) for verb in Verb]
            facts += [VerbUsed(floor=floor, verb=Verb.PERSUADE, break_state=state) for state in SocialBreakState]
        for index in range(run_record.MAX_KILLED_TOTAL):
            floor = index // run_record.MAX_KILLED_PER_FLOOR
            persona_id = f"persona:{floor}:{index:03d}" + "p" * 200
            facts += [
                PersonaKilled(floor=floor, persona_id=persona_id, name=long_name, killer=f"{killer}{long_name}")
                for killer in range(run_record.MAX_KILLERS)
            ]
        facts += [
            RiteGranted(skill_id=f"skill:{index:03d}" + "s" * 200, name=long_name, motif="m" * 200)
            for index in range(run_record.MAX_RITES)
        ]
        facts += [
            BravestBested(floor=index, event_id=f"event:{index:03d}" + "e" * 200, name=long_name, path=path)
            for index in range(run_record.MAX_BRAVEST)
            for path in ("yield", "follow", run_record.PATH_KILL)
        ]
        # Shaped floors past their cap, on the deepest (longest) floor keys the floor cap allows, by
        # every damage type: a future ``DamageType`` member re-prices this bound on its own.
        first_shaped = run_record.MAX_FLOORS - run_record.MAX_SHAPED_FLOORS - 3
        facts += [
            CellsShaped(floor=floor, damage_type=member.value)
            for floor in range(first_shaped, run_record.MAX_FLOORS)
            for member in DamageType
        ]
        # Kill floors past their cap the same way (RFC 0013 A3), by every verb and every type: a future
        # ``Verb`` or ``DamageType`` member re-prices this bound on its own.
        first_killed = run_record.MAX_FLOORS - run_record.MAX_KILL_FLOORS - 3
        facts += [
            WeightedKill(floor=floor, verb=verb, damage_type=member.value, overkill=run_record.KILL_OVERKILL_CAP)
            for floor in range(first_killed, run_record.MAX_FLOORS)
            for verb in Verb
            for member in DamageType
        ]

        record = fold_facts(facts)
        # Counts are the one unclipped number: price each at ten digits.
        for entry in record["floors"].values():
            for counts in (entry["verbs"], entry["breaks"]):
                for key in counts:
                    counts[key] = 10**10 - 1
        for counts in record["shaped"].values():
            for key in counts:
                counts[key] = 10**10 - 1
        # A weight is at most ``MAX_KILL_WEIGHT`` in milli-units: one under it has the longest repr.
        longest_weight = run_record.MAX_KILL_WEIGHT - 0.001
        for kills in record["weighted_kills"].values():
            kills["verbs"] = dict.fromkeys(kills["verbs"], longest_weight)
            kills["types"] = dict.fromkeys(kills["types"], longest_weight)
        assert len(record["rites"]) == run_record.MAX_RITES
        assert len(record["bravest"]) == run_record.MAX_BRAVEST
        assert len(record["floors"]) == run_record.MAX_FLOORS
        assert len(record["shaped"]) == run_record.MAX_SHAPED_FLOORS
        assert all(len(counts) == len(DamageType) for counts in record["shaped"].values())
        assert len(record["weighted_kills"]) == run_record.MAX_KILL_FLOORS
        assert all(len(kills["verbs"]) == len(Verb) for kills in record["weighted_kills"].values())
        assert all(len(kills["types"]) == len(DamageType) for kills in record["weighted_kills"].values())
        assert json.dumps(longest_weight) == "99998.999"

        assert len(json.dumps(record)) <= run_record.MAX_RECORD_CHARS


class TestAggregate:
    def test_the_split_puts_strikes_against_every_social_verb(self) -> None:
        record = fold_facts(
            [
                VerbUsed(floor=1, verb=Verb.STRIKE, break_state=None),
                VerbUsed(floor=2, verb=Verb.STRIKE, break_state=None),
                VerbUsed(floor=1, verb=Verb.PERSUADE, break_state=None),
                VerbUsed(floor=1, verb=Verb.SOOTHE, break_state=SocialBreakState.FOLLOW),
                VerbUsed(floor=2, verb=Verb.DODGE, break_state=None),
            ]
        )

        totals = run_record.aggregate(record)

        assert totals.verbs == {"dodge": 1, "persuade": 1, "soothe": 1, "strike": 2}
        assert (totals.strike, totals.social) == (2, 2)
        assert totals.breaks == {"follow": 1}

    def test_cleared_is_every_entered_floor_shallower_than_the_deepest(self) -> None:
        record = fold_facts([VerbUsed(floor=floor, verb=Verb.DODGE, break_state=None) for floor in (1, 2, 3)])

        totals = run_record.aggregate(record)

        assert totals.entered == (1, 2, 3)
        assert totals.cleared == (1, 2)
        assert totals.deepest == 3

    def test_a_floor_entered_again_on_the_way_up_does_not_change_what_is_cleared(self) -> None:
        record = fold_facts([VerbUsed(floor=floor, verb=Verb.DODGE, break_state=None) for floor in (1, 2, 3, 2)])

        assert run_record.aggregate(record).cleared == (1, 2)

    def test_an_empty_record_has_no_deepest_floor(self) -> None:
        totals = run_record.aggregate(run_record.empty_record())

        assert totals.entered == ()
        assert totals.cleared == ()
        assert totals.deepest is None


class TestPreviousRun:
    """A run's record as the next rotation reads it: whether it has facts, and how deep it went."""

    def test_an_empty_record_has_no_facts(self) -> None:
        assert not make_previous_run().has_facts

    @pytest.mark.parametrize(
        "fact",
        [
            VerbUsed(floor=2, verb=Verb.STRIKE, break_state=None),
            RiteGranted(skill_id="skill:a", name="Answering Step", motif="dodge_then_strike"),
            BravestBested(floor=5, event_id=BRAVEST_EVENT_ID, name="Bram", path=run_record.PATH_KILL),
        ],
        ids=["floors", "rites", "bravest"],
    )
    def test_floors_rites_or_bravest_alone_are_facts(self, fact: Fact) -> None:
        assert make_previous_run([fact]).has_facts

    def test_a_rite_alone_has_facts_with_no_floor_entered(self) -> None:
        previous = make_previous_run([RiteGranted(skill_id="skill:a", name="Answering Step", motif="m")])

        assert previous.record["floors"] == {}
        assert previous.has_facts

    def test_an_empty_record_with_a_deepest_column_still_has_no_facts(self) -> None:
        previous = make_previous_run(deepest_floor=3)

        assert not previous.has_facts
        assert previous.deepest == 3

    def test_deepest_takes_the_column_when_it_is_deeper_than_the_record(self) -> None:
        previous = make_previous_run([VerbUsed(floor=2, verb=Verb.DODGE, break_state=None)], deepest_floor=4)

        assert previous.deepest == 4

    def test_deepest_takes_the_record_when_it_is_deeper_than_the_column(self) -> None:
        previous = make_previous_run([VerbUsed(floor=6, verb=Verb.DODGE, break_state=None)], deepest_floor=4)

        assert previous.deepest == 6

    def test_deepest_is_zero_for_a_run_that_never_left_floor_zero(self) -> None:
        previous = make_previous_run([VerbUsed(floor=0, verb=Verb.DODGE, break_state=None)])

        assert previous.has_facts
        assert previous.deepest == 0

    @pytest.mark.parametrize(
        "fact",
        [
            VerbUsed(floor=3, verb=Verb.STRIKE, break_state=None),
            PersonaKilled(floor=3, persona_id="persona:3:0", name="Mara", killer=run_record.KILLER_PLAYER),
            BravestBested(floor=3, event_id=BRAVEST_EVENT_ID, name="Bram", path=run_record.PATH_KILL),
        ],
        ids=["verb", "kill", "bravest"],
    )
    def test_a_floor_a_fact_touched_is_touched(self, fact: Fact) -> None:
        """RFC 0010 A3: a floor is touched exactly when the record has an entry for it."""
        assert make_previous_run([fact]).touched(3)

    def test_a_rite_alone_touches_no_floor(self) -> None:
        previous = make_previous_run([RiteGranted(skill_id="skill:a", name="Answering Step", motif="m")])

        assert previous.has_facts
        assert not previous.touched(0)

    def test_an_empty_record_touches_no_floor(self) -> None:
        assert not make_previous_run(deepest_floor=3).touched(3)

    def test_a_floor_the_record_never_reached_is_not_touched(self) -> None:
        previous = make_previous_run([VerbUsed(floor=2, verb=Verb.DODGE, break_state=None)], deepest_floor=4)

        assert previous.touched(2)
        assert not previous.touched(3)


class TestNoBuildInTheRecord:
    def test_the_record_never_holds_a_skill_document_an_effect_or_a_player_id(self) -> None:
        record = fold_facts(
            [
                RiteGranted(skill_id="skill:a", name="Answering Step", motif="dodge_then_strike"),
                *run_record.event_facts(make_event(actor=PLAYER, verb=Verb.STRIKE)),
                *run_record.death_facts(DeathPayload(actor=f"npc:{PERSONA_ID}", floor=2, killer=PLAYER, t_ms=1)),
            ]
        )

        text = json.dumps(record)
        for forbidden in ("skill_json", "effects", "proficiency", PLAYER):
            assert forbidden not in text


class TestEventFacts:
    def test_a_player_event_becomes_one_verb_on_its_floor(self) -> None:
        event = make_event(actor=PLAYER, verb=Verb.STRIKE, ctx=make_ctx(floor=4))

        assert run_record.event_facts(event) == [VerbUsed(floor=4, verb=Verb.STRIKE, break_state=None)]

    @pytest.mark.parametrize("actor", ["enemy:husk:1", f"npc:{PERSONA_ID}", "actor:abc"])
    def test_anybody_but_a_player_folds_nothing(self, actor: str) -> None:
        assert run_record.event_facts(make_event(actor=actor, verb=Verb.STRIKE)) == []

    @pytest.mark.parametrize("state", [SocialBreakState.YIELD, SocialBreakState.FOLLOW])
    def test_talking_down_the_bravest_also_bests_it(self, state: SocialBreakState) -> None:
        event = make_event(
            actor=PLAYER,
            verb=Verb.PERSUADE,
            target=f"enemy:miniboss:{BRAVEST_EVENT_ID}",
            ctx=make_ctx(floor=5, social_break=state),
        )

        assert run_record.event_facts(event) == [
            VerbUsed(floor=5, verb=Verb.PERSUADE, break_state=state),
            BravestBested(floor=5, event_id=BRAVEST_EVENT_ID, name=None, path=state.value),
        ]

    @pytest.mark.parametrize("state", [SocialBreakState.FLEE, SocialBreakState.EXTRACT, SocialBreakState.BETRAY])
    def test_a_bravest_that_is_not_bested_is_only_a_break(self, state: SocialBreakState) -> None:
        event = make_event(
            actor=PLAYER,
            verb=Verb.PERSUADE,
            target=f"enemy:miniboss:{BRAVEST_EVENT_ID}",
            ctx=make_ctx(floor=5, social_break=state),
        )

        assert run_record.event_facts(event) == [VerbUsed(floor=5, verb=Verb.PERSUADE, break_state=state)]


def _floor_document() -> Floor:
    """Just enough of a floor for the name lookups: one persona and one bravest."""
    persona = Persona.model_construct(id=PERSONA_ID, name="Mara")
    killer = Persona.model_construct(id="persona:2:1", name="Old Tam")
    bravest = FloorEvent.model_construct(id=BRAVEST_EVENT_ID, name="Hesk")
    return Floor.model_construct(personas=[persona, killer], events=[bravest])


class TestDeathFacts:
    def test_a_persona_killed_by_a_player_is_labelled_player(self) -> None:
        facts = run_record.death_facts(DeathPayload(actor=f"npc:{PERSONA_ID}", floor=2, killer=PLAYER, t_ms=1))

        assert facts == [PersonaKilled(floor=2, persona_id=PERSONA_ID, name=None, killer="player")]

    @pytest.mark.parametrize(
        ("killer", "label"),
        [("enemy:husk:3", "enemy"), ("npc:room:4", "npc"), ("something-else", "enemy")],
    )
    def test_a_killer_is_labelled_by_its_kind(self, killer: str, label: str) -> None:
        [fact] = run_record.death_facts(DeathPayload(actor=f"npc:{PERSONA_ID}", floor=2, killer=killer, t_ms=1))

        assert isinstance(fact, PersonaKilled)
        assert fact.killer == label

    def test_a_bravest_death_is_a_besting_by_death(self) -> None:
        facts = run_record.death_facts(
            DeathPayload(actor=f"enemy:miniboss:{BRAVEST_EVENT_ID}", floor=5, killer=PLAYER, t_ms=1)
        )

        assert facts == [BravestBested(floor=5, event_id=BRAVEST_EVENT_ID, name=None, path=run_record.PATH_KILL)]

    @pytest.mark.parametrize("victim", [PLAYER, "npc:room:4", "enemy:husk:1"])
    def test_any_other_death_folds_nothing(self, victim: str) -> None:
        assert run_record.death_facts(DeathPayload(actor=victim, floor=2, killer=PLAYER, t_ms=1)) == []

    def test_names_resolve_from_the_floor_document(self) -> None:
        [killed] = run_record.death_facts(
            DeathPayload(actor=f"npc:{PERSONA_ID}", floor=2, killer="npc:persona:2:1", t_ms=1)
        )
        [bested] = run_record.death_facts(
            DeathPayload(actor=f"enemy:miniboss:{BRAVEST_EVENT_ID}", floor=5, killer=PLAYER, t_ms=1)
        )

        assert run_record.name_floor(killed) == 2
        assert run_record.resolve_names(killed, _floor_document()) == PersonaKilled(
            floor=2, persona_id=PERSONA_ID, name="Mara", killer="Old Tam", killer_persona_id="persona:2:1"
        )
        assert run_record.resolve_names(bested, _floor_document()) == BravestBested(
            floor=5, event_id=BRAVEST_EVENT_ID, name="Hesk", path=run_record.PATH_KILL
        )

    def test_an_unresolved_name_stays_unnamed(self) -> None:
        [killed] = run_record.death_facts(
            DeathPayload(actor=f"npc:{PERSONA_ID}", floor=2, killer="npc:persona:9:9", t_ms=1)
        )

        resolved = run_record.resolve_names(killed, None)

        assert isinstance(resolved, PersonaKilled)
        assert (resolved.name, resolved.killer) == (None, "npc")

    def test_a_verb_and_a_rite_need_no_floor_document(self) -> None:
        assert run_record.name_floor(VerbUsed(floor=1, verb=Verb.DODGE, break_state=None)) is None
        assert run_record.name_floor(RiteGranted(skill_id="skill:a", name="r", motif="m")) is None
        named = BravestBested(floor=5, event_id=BRAVEST_EVENT_ID, name="Hesk", path="yield")
        assert run_record.name_floor(named) is None


class TestLoad:
    def test_an_empty_stored_value_loads_as_an_empty_record(self) -> None:
        assert run_record.load({}) == run_record.empty_record()

    def test_a_stored_record_round_trips_through_json(self) -> None:
        record = fold_facts(list(TestOrderIndependence.FACTS))

        assert run_record.load(json.loads(json.dumps(record))) == record

    def test_loading_copies_rather_than_aliases(self) -> None:
        stored = json.loads(json.dumps(fold_facts([VerbUsed(floor=1, verb=Verb.DODGE, break_state=None)])))

        loaded = run_record.load(stored)
        run_record.apply(loaded, VerbUsed(floor=1, verb=Verb.DODGE, break_state=None))

        assert stored["floors"]["1"]["verbs"] == {"dodge": 1}


class TestMergeActors:
    def test_the_union_is_sorted_and_unique(self) -> None:
        assert run_record.merge_actors(["player:2", "player:1"], ["player:1", "player:3"]) == [
            "player:1",
            "player:2",
            "player:3",
        ]

    def test_the_union_is_order_independent(self) -> None:
        assert run_record.merge_actors(["b", "a"], ["c"]) == run_record.merge_actors(["c"], ["a", "b"])

    def test_the_union_is_capped_at_the_smallest_ids(self) -> None:
        incoming = [f"player:{index:03d}" for index in range(run_record.MAX_RUN_ACTORS + 5)]

        merged = run_record.merge_actors([], list(reversed(incoming)))

        assert merged == incoming[: run_record.MAX_RUN_ACTORS]

    def test_a_run_can_outgrow_one_hello(self) -> None:
        """One run spans reconnects whose player ids may differ (#503, #499): it holds more than one frame's worth."""
        assert run_record.MAX_RUN_ACTORS > MAX_HELLO_ACTORS


def test_the_kill_path_is_the_teaching_service_death_state() -> None:
    assert run_record.PATH_KILL == teaching_service.DEATH_BREAK_STATE
