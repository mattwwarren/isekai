"""What a run's player killed, folded into its record by overkill weight (RFC 0013 A3, D-KILLS).

Pure: every case builds ``WeightedKill`` facts, folds them through
``run_record.apply`` and reads the record back. Which run row a death lands in,
and the claim that keeps a resent death from counting twice, are
``tests/integration/test_run_weighted_kills.py``'s.
"""

from __future__ import annotations

import functools
import itertools
import json
import math
import operator

import pytest
from pydantic import JsonValue

from isekai_oracle.contract.common import DamageType, Verb
from isekai_oracle.contract.link_message import DeathPayload
from isekai_oracle.domain import run_record
from isekai_oracle.domain.run_record import Fact, VerbUsed, WeightedKill
from isekai_oracle.tests.helpers.contract_fixtures import LEGACY_DEATH, link_message_fixture, payload_of
from isekai_oracle.tests.helpers.run_records import fold_facts, make_previous_run, weighted_kill

PLAYER = "player:1"

COUNTED: dict[str, JsonValue] = {
    "actor": "enemy:husk:1",
    "floor": 3,
    "killer": PLAYER,
    "t_ms": 318_920,
    "overkill": 2.5,
    "verb": "strike",
    "damage_type": "heat",
}
"""A player's typed kill of a hostile: the base every builder case varies one field of."""


def _death(**overrides: JsonValue) -> DeathPayload:
    fields: dict[str, JsonValue] = {**COUNTED, **overrides}
    return DeathPayload.model_validate(fields)


def _without(*names: str) -> DeathPayload:
    return DeathPayload.model_validate({key: value for key, value in COUNTED.items() if key not in names})


class TestTheFold:
    @pytest.mark.parametrize(
        ("overkill", "stored"),
        [
            (9.0, 5.0),
            (1.0, 1.0),
            (run_record.KILL_OVERKILL_CAP, run_record.KILL_OVERKILL_CAP),
            (3.7, 3.7),
            # Quantised to milli-units: the fourth decimal is gone.
            (2.5004, 2.5),
            (math.inf, run_record.KILL_OVERKILL_CAP),
        ],
    )
    def test_a_kill_adds_its_overkill_capped(self, overkill: float, stored: float) -> None:
        record = fold_facts(weighted_kill(3, overkill=overkill))

        assert record["weighted_kills"] == {"3": {"verbs": {"strike": stored}, "types": {}}}

    @pytest.mark.parametrize("overkill", [math.nan, 0.0, -1.0, -math.inf, 0.0004])
    def test_a_figure_that_weighs_nothing_folds_nothing(self, overkill: float) -> None:
        """The float guard runs before ``round``: ``round(nan * 1000)`` would raise, and 0.0004 rounds to zero."""
        record = fold_facts(weighted_kill(3, overkill=overkill))

        assert "weighted_kills" not in record
        assert record == run_record.empty_record()

    def test_a_weightless_kill_beside_a_counted_one_leaves_no_empty_floor(self) -> None:
        record = fold_facts([*weighted_kill(3, overkill=2.0), *weighted_kill(4, overkill=math.nan)])

        assert record["weighted_kills"] == {"3": {"verbs": {"strike": 2.0}, "types": {}}}

    def test_an_untyped_kill_weighs_its_verb_only(self) -> None:
        record = fold_facts(weighted_kill(3, Verb.STRIKE, overkill=4.2))

        assert record["weighted_kills"]["3"] == {"verbs": {"strike": 4.2}, "types": {}}

    def test_a_typed_kill_weighs_its_verb_and_its_type(self) -> None:
        record = fold_facts(weighted_kill(3, Verb.STRIKE, "heat", overkill=2.5))

        assert record["weighted_kills"]["3"] == {"verbs": {"strike": 2.5}, "types": {"heat": 2.5}}

    def test_weights_are_kept_per_floor_per_verb_and_per_type(self) -> None:
        record = fold_facts(
            [
                *weighted_kill(3, Verb.STRIKE, "heat", overkill=2.0),
                *weighted_kill(3, Verb.STRIKE, "chill", overkill=1.5),
                *weighted_kill(3, Verb.INTIMIDATE, overkill=1.25),
                *weighted_kill(5, Verb.STRIKE, "heat", overkill=1.0),
            ]
        )

        assert record["weighted_kills"] == {
            "3": {"verbs": {"strike": 3.5, "intimidate": 1.25}, "types": {"heat": 2.0, "chill": 1.5}},
            "5": {"verbs": {"strike": 1.0}, "types": {"heat": 1.0}},
        }
        for floor, entry in record["weighted_kills"].items():
            assert type(floor) is str
            assert all(type(name) is str for name in (*entry["verbs"], *entry["types"]))

    def test_a_kill_counts_every_arrival(self) -> None:
        """Counted, like ``VerbUsed``: replay safety is the claim's, so one fact folded twice weighs twice."""
        [fact] = weighted_kill(3, Verb.STRIKE, "shock", overkill=1.5)

        record = fold_facts([fact, fact])

        assert record["weighted_kills"]["3"] == {"verbs": {"strike": 3.0}, "types": {"shock": 3.0}}

    def test_a_weight_saturates_at_its_cap(self) -> None:
        record = fold_facts(weighted_kill(3, Verb.STRIKE, "heat"))
        record["weighted_kills"]["3"]["verbs"]["strike"] = run_record.MAX_KILL_WEIGHT - 0.001
        record["weighted_kills"]["3"]["types"]["heat"] = run_record.MAX_KILL_WEIGHT - 0.001

        for fact in weighted_kill(3, Verb.STRIKE, "heat", overkill=5.0):
            run_record.apply(record, fact)
        assert record["weighted_kills"]["3"] == {
            "verbs": {"strike": run_record.MAX_KILL_WEIGHT},
            "types": {"heat": run_record.MAX_KILL_WEIGHT},
        }

        for fact in weighted_kill(3, Verb.STRIKE, "heat", overkill=5.0, times=3):
            run_record.apply(record, fact)
        assert record["weighted_kills"]["3"]["verbs"]["strike"] == run_record.MAX_KILL_WEIGHT

    def test_past_the_floor_cap_the_shallowest_floors_survive(self) -> None:
        facts = [fact for floor in range(run_record.MAX_KILL_FLOORS + 3) for fact in weighted_kill(floor)]

        record = fold_facts(list(reversed(facts)))

        assert sorted(int(floor) for floor in record["weighted_kills"]) == list(range(run_record.MAX_KILL_FLOORS))

    def test_eviction_is_numeric_so_floor_ten_outranks_floor_nine(self, monkeypatch: pytest.MonkeyPatch) -> None:
        monkeypatch.setattr(run_record, "MAX_KILL_FLOORS", 2)

        for order in itertools.permutations((10, 9, 2)):
            record = fold_facts([fact for floor in order for fact in weighted_kill(floor)])
            assert sorted(record["weighted_kills"]) == ["2", "9"], order

    def test_an_evicted_floor_never_comes_back(self) -> None:
        record = fold_facts([fact for floor in range(run_record.MAX_KILL_FLOORS) for fact in weighted_kill(floor)])
        deeper = run_record.MAX_KILL_FLOORS

        for fact in weighted_kill(deeper, overkill=5.0, times=3):
            run_record.apply(record, fact)

        assert str(deeper) not in record["weighted_kills"]
        assert len(record["weighted_kills"]) == run_record.MAX_KILL_FLOORS


class TestOrderIndependence:
    def test_three_weights_sum_to_one_figure_in_every_order(self) -> None:
        """Plain float addition is not associative; the fold adds integer milli-units, so it is."""
        weights = (1.1, 2.2, 3.3)
        naive = {repr(functools.reduce(operator.add, order)) for order in itertools.permutations(weights)}
        assert len(naive) > 1, naive

        for order in itertools.permutations(weights):
            record = fold_facts([fact for weight in order for fact in weighted_kill(3, overkill=weight)])
            assert json.dumps(record["weighted_kills"]) == '{"3": {"verbs": {"strike": 6.6}, "types": {}}}', order

    def test_any_permutation_of_mixed_kills_folds_to_identical_json(self, monkeypatch: pytest.MonkeyPatch) -> None:
        monkeypatch.setattr(run_record, "MAX_KILL_FLOORS", 2)
        facts: tuple[Fact, ...] = (
            *weighted_kill(3, Verb.STRIKE, "heat", overkill=1.1),
            *weighted_kill(3, Verb.STRIKE, "chill", overkill=2.2),
            *weighted_kill(3, Verb.PARRY, overkill=3.3),
            *weighted_kill(10, Verb.STRIKE, "heat", overkill=9.0),
            *weighted_kill(9, Verb.DODGE, "shock", overkill=1.7),
            *weighted_kill(9, Verb.DODGE, "shock", overkill=4.4),
        )
        expected = json.dumps(fold_facts(facts), sort_keys=True)

        for permutation in itertools.permutations(facts):
            assert json.dumps(fold_facts(permutation), sort_keys=True) == expected

        assert sorted(fold_facts(facts)["weighted_kills"]) == ["3", "9"]


class TestNotAFloor:
    def test_a_kill_creates_no_floor_entry_and_says_nothing_to_the_next_rotation(self) -> None:
        previous = make_previous_run(weighted_kill(3, Verb.STRIKE, "heat", overkill=2.5, times=2))

        assert previous.record["floors"] == {}
        assert previous.touched(3) is False
        assert previous.has_facts is False
        assert previous.deepest == 0

    def test_aggregate_and_depth_are_unmoved_by_kills(self) -> None:
        plain: list[Fact] = [VerbUsed(floor=2, verb=Verb.STRIKE, break_state=None)]
        with_kills = [*plain, *weighted_kill(2, overkill=3.0), *weighted_kill(7, overkill=1.0)]

        assert run_record.aggregate(fold_facts(with_kills)) == run_record.aggregate(fold_facts(plain))
        assert run_record.deepest_floor(fold_facts(with_kills), 0) == 2
        assert fold_facts(with_kills)["floors"] == fold_facts(plain)["floors"]


class TestStorage:
    def test_load_round_trips_the_weighted_kills_key(self) -> None:
        record = fold_facts(
            [
                *weighted_kill(3, Verb.STRIKE, "heat", overkill=8.7),
                VerbUsed(floor=3, verb=Verb.STRIKE, break_state=None),
            ]
        )

        loaded = run_record.load(json.loads(json.dumps(record)))

        assert loaded == record
        assert loaded["weighted_kills"] == {"3": {"verbs": {"strike": 5.0}, "types": {"heat": 5.0}}}

    def test_a_record_without_the_key_still_loads(self) -> None:
        stored = {"v": 1, "floors": {}, "rites": {}, "bravest": {}}

        loaded = run_record.load(stored)

        assert "weighted_kills" not in loaded
        assert loaded == run_record.empty_record()

    def test_the_empty_record_is_unchanged(self) -> None:
        assert run_record.empty_record() == {"v": 1, "floors": {}, "rites": {}, "bravest": {}}

    def test_a_fold_with_no_kill_leaves_the_key_out(self) -> None:
        record = fold_facts([VerbUsed(floor=1, verb=Verb.STRIKE, break_state=None)])

        assert "weighted_kills" not in record


class TestTheAccessor:
    def test_weights_are_ascending_by_integer_floor_with_sorted_names(self) -> None:
        record = fold_facts(
            [
                *weighted_kill(10, Verb.STRIKE, "shock"),
                *weighted_kill(9, Verb.STRIKE, "heat"),
                *weighted_kill(9, Verb.DODGE, "chill"),
                *weighted_kill(2, Verb.SOOTHE),
            ]
        )

        kills = run_record.weighted_kills(record)

        assert list(kills) == [2, 9, 10]
        assert list(kills[9]["verbs"]) == ["dodge", "strike"]
        assert list(kills[9]["types"]) == ["chill", "heat"]
        assert kills == {
            2: {"verbs": {"soothe": 1.0}, "types": {}},
            9: {"verbs": {"dodge": 1.0, "strike": 1.0}, "types": {"chill": 1.0, "heat": 1.0}},
            10: {"verbs": {"strike": 1.0}, "types": {"shock": 1.0}},
        }

    def test_it_returns_a_copy(self) -> None:
        record = fold_facts(weighted_kill(3, Verb.STRIKE, "heat"))

        kills = run_record.weighted_kills(record)
        kills[3]["verbs"]["strike"] = 7.0
        kills[3]["types"]["chill"] = 1.0
        kills[4] = {"verbs": {}, "types": {}}

        assert record["weighted_kills"] == {"3": {"verbs": {"strike": 1.0}, "types": {"heat": 1.0}}}

    def test_no_key_is_no_kills(self) -> None:
        assert run_record.weighted_kills(run_record.empty_record()) == {}


class TestTheBuilder:
    def test_a_players_kill_of_a_hostile_is_one_fact_with_a_plain_type(self) -> None:
        [fact] = run_record.kill_facts(_death())

        assert fact == WeightedKill(floor=3, verb=Verb.STRIKE, damage_type="heat", overkill=2.5)
        assert isinstance(fact, WeightedKill)
        assert type(fact.damage_type) is str

    def test_the_fact_carries_the_raw_figure_and_the_fold_caps_it(self) -> None:
        [fact] = run_record.kill_facts(_death(overkill=9.0))

        assert isinstance(fact, WeightedKill)
        assert fact.overkill == 9.0
        assert fold_facts([fact])["weighted_kills"]["3"]["verbs"] == {"strike": run_record.KILL_OVERKILL_CAP}

    def test_an_untyped_kill_has_no_type(self) -> None:
        [fact] = run_record.kill_facts(_without("damage_type"))

        assert isinstance(fact, WeightedKill)
        assert fact.damage_type is None

    @pytest.mark.parametrize(
        ("fixture", "expected"),
        [
            (
                "70_death_overkill_untyped.json",
                WeightedKill(floor=3, verb=Verb.STRIKE, damage_type=None, overkill=4.2),
            ),
            (
                "71_death_overkill_typed.json",
                WeightedKill(floor=3, verb=Verb.STRIKE, damage_type="heat", overkill=2.5),
            ),
            ("72_death_overkill_exact.json", WeightedKill(floor=3, verb=Verb.STRIKE, damage_type=None, overkill=1.0)),
        ],
    )
    def test_every_golden_overkill_frame_is_a_kill(self, fixture: str, expected: WeightedKill) -> None:
        payload = DeathPayload.model_validate(payload_of(link_message_fixture("valid", fixture)))

        assert run_record.kill_facts(payload) == [expected]

    @pytest.mark.parametrize(
        ("killer", "victim"),
        [
            (PLAYER, "enemy:husk:1"),
            ("player:2", "enemy:husk:1"),
            (PLAYER, "npc:persona:3:0"),
            (PLAYER, "enemy:miniboss:event:5:0"),
            (PLAYER, "enemy:hollow-3"),
        ],
    )
    def test_a_players_kill_of_any_non_player_counts(self, killer: str, victim: str) -> None:
        assert len(run_record.kill_facts(_death(killer=killer, actor=victim))) == 1

    @pytest.mark.parametrize(
        ("killer", "victim"),
        [
            # A player's own death or downing is the run's close, not a kill.
            ("npc:persona:3:0", PLAYER),
            # Player on player is still a player death.
            (PLAYER, "player:2"),
            # Nobody but a player's kills are weighed.
            ("enemy:husk:1", "enemy:hollow-3"),
            ("npc:persona:3:0", "enemy:hollow-3"),
            # A follower is an ``npc:`` body.
            ("npc:guard:1", "enemy:hollow-3"),
            ("hazard:heat", "enemy:hollow-3"),
        ],
    )
    def test_no_other_death_counts(self, killer: str, victim: str) -> None:
        assert run_record.kill_facts(_death(killer=killer, actor=victim)) == []

    @pytest.mark.parametrize("missing", [("overkill",), ("verb",), ("overkill", "verb", "damage_type")])
    def test_a_death_without_its_figures_is_no_kill(self, missing: tuple[str, ...]) -> None:
        assert run_record.kill_facts(_without(*missing)) == []

    def test_a_legacy_death_is_no_kill(self) -> None:
        assert run_record.kill_facts(DeathPayload.model_validate(LEGACY_DEATH)) == []

    @pytest.mark.parametrize(
        "victim", ["enemy:husk:1", "npc:persona:3:0", "enemy:miniboss:event:5:0", PLAYER, "player:2"]
    )
    def test_the_figures_change_nothing_death_facts_builds(self, victim: str) -> None:
        with_figures = _death(actor=victim)
        without = _without("overkill", "verb", "damage_type").model_copy(update={"actor": victim})

        assert run_record.death_facts(with_figures) == run_record.death_facts(without)


class TestNoBuildInTheRecord:
    def test_a_record_with_kills_holds_no_skill_effect_proficiency_or_player(self) -> None:
        facts = [
            fact
            for victim in ("enemy:husk:1", "npc:persona:3:0")
            for fact in run_record.kill_facts(_death(actor=victim))
        ]
        record = fold_facts(facts)

        assert "weighted_kills" in record
        stored = json.dumps(record)
        for absent in ("skill_json", "effects", "proficiency", PLAYER, "enemy:husk:1", "persona"):
            assert absent not in stored

    def test_every_damage_type_is_stored_as_its_value(self) -> None:
        record = fold_facts([fact for member in DamageType for fact in weighted_kill(1, damage_type=member.value)])

        assert sorted(record["weighted_kills"]["1"]["types"]) == sorted(member.value for member in DamageType)
