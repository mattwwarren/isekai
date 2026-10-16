"""What a run shaped, folded into its record (RFC 0012 proposal A8, D-LEAN).

Pure: every case builds ``CellsShaped`` facts, folds them through
``run_record.apply`` and reads the record back. Which run row a frame lands in,
and the claim that keeps a resent frame from counting twice, are
``tests/integration/test_run_shaped.py``'s.
"""

from __future__ import annotations

import dataclasses
import itertools
import json
from typing import cast

import pytest

from isekai_oracle.contract.common import DamageType, Verb
from isekai_oracle.contract.link_message import WorldShapedPayload
from isekai_oracle.domain import run_record
from isekai_oracle.domain.run_record import CellsShaped, Fact, VerbUsed
from isekai_oracle.tests.helpers.run_records import fold_facts, make_previous_run, shaped

PLAYER = "player:1"


def _payload(**overrides: object) -> WorldShapedPayload:
    fields: dict[str, object] = {
        "actor": PLAYER,
        "floor": 3,
        "damage_type": "heat",
        "cell_count": 9,
        "t_ticks": 4200,
        "epoch": "epoch:abc123",
    }
    fields.update(overrides)
    return WorldShapedPayload.model_validate(fields)


class TestTheFold:
    def test_two_shapings_of_one_type_on_one_floor_count_two(self) -> None:
        record = fold_facts(shaped(3, "heat", times=2))

        assert record["shaped"] == {"3": {"heat": 2}}

    def test_counts_are_kept_per_floor_and_per_type(self) -> None:
        record = fold_facts([*shaped(3, "heat"), *shaped(3, "chill", times=2), *shaped(5, "heat")])

        assert record["shaped"] == {"3": {"heat": 1, "chill": 2}, "5": {"heat": 1}}
        for floor, counts in record["shaped"].items():
            assert type(floor) is str
            assert all(type(name) is str for name in counts)

    def test_a_count_saturates_at_its_cap(self) -> None:
        record = fold_facts(shaped(3))
        record["shaped"]["3"]["heat"] = run_record.MAX_SHAPED_COUNT - 1

        for fact in shaped(3, times=3):
            run_record.apply(record, fact)

        assert record["shaped"]["3"]["heat"] == run_record.MAX_SHAPED_COUNT

    def test_past_the_floor_cap_the_smallest_floors_survive(self) -> None:
        record = fold_facts(
            [fact for floor in range(run_record.MAX_SHAPED_FLOORS + 3) for fact in shaped(floor)]
        )

        assert sorted(int(floor) for floor in record["shaped"]) == list(range(run_record.MAX_SHAPED_FLOORS))

    def test_eviction_is_numeric_across_a_digit_width_straddle(self) -> None:
        """String order would call ``"999999999"`` larger than ``"1000000000"`` and evict the shallower floor."""
        smallest = list(range(run_record.MAX_SHAPED_FLOORS - 1))
        facts = [fact for floor in [*smallest, 999_999_999, 1_000_000_000] for fact in shaped(floor)]

        record = fold_facts(facts)

        assert len(record["shaped"]) == run_record.MAX_SHAPED_FLOORS
        assert "999999999" in record["shaped"]
        assert "1000000000" not in record["shaped"]

    def test_every_insertion_order_keeps_the_same_smallest_floors(self, monkeypatch: pytest.MonkeyPatch) -> None:
        monkeypatch.setattr(run_record, "MAX_SHAPED_FLOORS", 3)
        floors = (11, 9, 2, 10, 8)
        expected = {"2": {"heat": 1}, "8": {"heat": 1}, "9": {"heat": 1}}

        for order in itertools.permutations(floors):
            record = fold_facts([fact for floor in order for fact in shaped(floor)])
            assert record["shaped"] == expected, order

    def test_an_evicted_floor_never_comes_back(self) -> None:
        record = fold_facts([fact for floor in range(run_record.MAX_SHAPED_FLOORS) for fact in shaped(floor)])
        deeper = run_record.MAX_SHAPED_FLOORS

        for fact in shaped(deeper, times=3):
            run_record.apply(record, fact)

        assert str(deeper) not in record["shaped"]
        assert len(record["shaped"]) == run_record.MAX_SHAPED_FLOORS

    def test_no_shaping_leaves_no_shaped_key_and_the_empty_record_unchanged(self) -> None:
        record = fold_facts([VerbUsed(floor=1, verb=Verb.STRIKE, break_state=None)])

        assert "shaped" not in record
        assert run_record.empty_record() == {"v": 1, "floors": {}, "rites": {}, "bravest": {}}

    def test_a_shaping_creates_no_floor_entry_and_says_nothing_to_the_next_rotation(self) -> None:
        previous = make_previous_run(shaped(3, "shock", times=2))

        assert previous.record["floors"] == {}
        assert previous.touched(3) is False
        assert previous.has_facts is False

    def test_an_unknown_fact_is_refused(self) -> None:
        with pytest.raises(AssertionError):
            run_record.apply(run_record.empty_record(), cast("Fact", object()))


class TestTheAccessor:
    def test_counts_are_ascending_by_integer_floor_with_sorted_types(self) -> None:
        record = fold_facts([*shaped(10, "shock"), *shaped(9, "heat"), *shaped(9, "chill"), *shaped(2, "light")])

        counts = run_record.shaped_counts(record)

        assert list(counts) == [2, 9, 10]
        assert list(counts[9]) == ["chill", "heat"]
        assert counts == {2: {"light": 1}, 9: {"chill": 1, "heat": 1}, 10: {"shock": 1}}

    def test_it_returns_a_copy(self) -> None:
        record = fold_facts(shaped(3))

        counts = run_record.shaped_counts(record)
        counts[3]["heat"] = 7
        counts[4] = {"chill": 1}

        assert record["shaped"] == {"3": {"heat": 1}}

    def test_no_shaped_key_is_no_counts(self) -> None:
        assert run_record.shaped_counts(run_record.empty_record()) == {}


class TestStorage:
    def test_load_round_trips_the_shaped_key(self) -> None:
        record = fold_facts([*shaped(3, "heat", times=2), VerbUsed(floor=3, verb=Verb.STRIKE, break_state=None)])

        loaded = run_record.load(json.loads(json.dumps(record)))

        assert loaded == record
        assert loaded["shaped"] == {"3": {"heat": 2}}

    def test_a_record_without_the_key_still_loads(self) -> None:
        stored = {"v": 1, "floors": {}, "rites": {}, "bravest": {}}

        loaded = run_record.load(stored)

        assert "shaped" not in loaded
        assert loaded == run_record.empty_record()


class TestTheBuilder:
    def test_a_players_shaping_is_one_fact_of_its_floor_and_plain_type(self) -> None:
        [fact] = run_record.shaped_facts(_payload(damage_type="chill"))

        assert fact == CellsShaped(floor=3, damage_type="chill")
        assert type(fact.damage_type) is str

    @pytest.mark.parametrize("actor", ["enemy:husk:1", "npc:persona:2:0", "enemy:miniboss:event:5:0"])
    def test_nobody_but_a_player_shapes_the_record(self, actor: str) -> None:
        assert run_record.shaped_facts(_payload(actor=actor)) == []

    def test_a_shaping_that_wrote_no_cell_is_no_fact(self) -> None:
        assert run_record.shaped_facts(_payload(cell_count=0)) == []

    def test_every_damage_type_flows_through_as_its_value(self) -> None:
        for member in DamageType:
            assert run_record.shaped_facts(_payload(damage_type=member.value)) == [
                CellsShaped(floor=3, damage_type=member.value)
            ]

    def test_the_fact_stores_no_cells_ticks_or_actor(self) -> None:
        payload = _payload(cell_count=12_345, t_ticks=987_654)

        facts = run_record.shaped_facts(payload)
        record = fold_facts(facts)

        assert [field.name for field in dataclasses.fields(CellsShaped)] == ["floor", "damage_type"]
        stored = json.dumps(record)
        for absent in (PLAYER, "12345", "987654", "epoch"):
            assert absent not in stored
