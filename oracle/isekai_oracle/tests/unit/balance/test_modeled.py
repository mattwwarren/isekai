"""What the balance sim models of an effect's ``when``, and the round context it evaluates one over.

D-NET (ARCHITECTURE.md): the sim varies exactly
five event fields round to round (``hp_pct``, ``mana_pct``, ``exhaustion``,
``target_will_pct``, ``last_verbs``). Every other ``when`` field, and every
world field, is unmodeled: the sim holds it constant, so an effect gated on it
is applied always and priced at full.
"""

from __future__ import annotations

import dataclasses
import json
import subprocess
import sys
from typing import Any

import pytest

from isekai_oracle.balance import modeled
from isekai_oracle.contract.common import WHEN_CONDITION_FIELDS, WORLD_CONDITION_FIELDS, Verb, condition_leaves
from isekai_oracle.contract.effect import Effect
from isekai_oracle.tests.helpers.contract_fixtures import ConditionVector, condition_vectors
from isekai_oracle.tests.helpers.effects import make_aura, make_chain, make_convert, make_shape, make_simple
from isekai_oracle.tests.helpers.sim_history import condition, make_round_context, round_context_from_vector_ctx

UNMODELED_EVENT_FIELDS = frozenset(
    {"distance", "enemies_in_range", "ms_since_last_verb", "telegraph_tier", "floor", "target_kind"}
)
UNMODELED_EXPECTED = UNMODELED_EVENT_FIELDS | WORLD_CONDITION_FIELDS

HP_LOW = {"field": "hp_pct", "op": "lt", "value": 30}
TERRAIN_HEAT = {"field": "terrain", "op": "eq", "value": "heat"}
TELEGRAPH_FAST = {"field": "telegraph_tier", "op": "ge", "value": 2}

ABSENT_DATUM_ROWS = frozenset(
    {
        "target_will_pct_absent_ne_number_false",
        "target_will_pct_absent_eq_null_false",
        "target_will_pct_absent_not_eq_null_true",
    }
)


def test_the_modeled_set_is_exactly_the_five_fields_the_sim_varies() -> None:
    assert frozenset({"hp_pct", "mana_pct", "exhaustion", "target_will_pct", "last_verbs"}) == (
        modeled.MODELED_CONDITION_FIELDS
    )


def test_modeled_and_unmodeled_partition_every_when_field() -> None:
    """A new contract field fails here until somebody classifies it."""
    assert modeled.MODELED_CONDITION_FIELDS | UNMODELED_EXPECTED == WHEN_CONDITION_FIELDS
    assert modeled.MODELED_CONDITION_FIELDS.isdisjoint(UNMODELED_EXPECTED)


def test_a_round_context_carries_exactly_the_modeled_fields() -> None:
    names = {field.name for field in dataclasses.fields(modeled.RoundContext)}

    assert names == modeled.MODELED_CONDITION_FIELDS


def test_a_round_context_is_hashable_so_a_history_can_count_it() -> None:
    assert hash(make_round_context()) == hash(make_round_context())
    assert make_round_context() == make_round_context()


class TestUnmodeledFields:
    def test_names_are_sorted_deduped_and_only_when_fields(self) -> None:
        effects: list[Effect] = [
            make_simple(when=TERRAIN_HEAT),
            make_simple(when={"all": [TELEGRAPH_FAST, TERRAIN_HEAT, HP_LOW]}),
        ]

        assert modeled.unmodeled_fields(effects) == ("telegraph_tier", "terrain")

    def test_a_leaf_counts_at_any_depth(self) -> None:
        nested = {"not": {"any": [HP_LOW, {"all": [{"not": TELEGRAPH_FAST}]}]}}

        assert modeled.unmodeled_fields([make_simple(when=nested)]) == ("telegraph_tier",)

    def test_chain_and_convert_contribute_nothing(self) -> None:
        assert modeled.unmodeled_fields([make_chain(), make_convert()]) == ()

    def test_a_shape_contributes_the_shape_sentinel(self) -> None:
        """RFC 0012 A7: the sim never sees a shape, so its form names itself, once, sorted with the ``when`` fields.

        The default shape is heat, so it also carries a rider (RFC 0014 A1); a
        dark shape has no rider row and names the shape alone.
        """
        assert modeled.unmodeled_fields([make_shape()]) == ("rider", "shape")
        assert modeled.unmodeled_fields([make_shape(), make_shape(verb="soothe")]) == ("rider", "shape")
        assert modeled.unmodeled_fields([make_chain(), make_shape(), make_simple(when=TERRAIN_HEAT)]) == (
            "rider",
            "shape",
            "terrain",
        )
        assert modeled.unmodeled_fields([make_shape(damage_type="dark")]) == ("shape",)
        assert modeled.unmodeled_form_names([make_shape(), make_simple()]) == (
            modeled.RIDER_UNMODELED,
            modeled.SHAPE_UNMODELED,
        )
        assert modeled.unmodeled_form_names([make_chain(), make_convert(), make_aura(), make_simple()]) == ()

    def test_the_unmodeled_names_are_a_closed_set(self) -> None:
        """The sentinels are code constants outside the ``when`` fields, so no model-authored string is ever named."""
        assert modeled.SHAPE_UNMODELED == "shape"
        assert modeled.SHAPE_UNMODELED not in WHEN_CONDITION_FIELDS
        assert modeled.RIDER_UNMODELED == "rider"
        assert modeled.RIDER_UNMODELED not in WHEN_CONDITION_FIELDS
        assert WHEN_CONDITION_FIELDS | {modeled.SHAPE_UNMODELED, modeled.RIDER_UNMODELED} == modeled.UNMODELED_NAMES

    def test_an_auras_when_counts_but_the_aura_form_does_not(self) -> None:
        assert modeled.unmodeled_fields([make_aura(when=TERRAIN_HEAT)]) == ("terrain",)
        assert modeled.unmodeled_fields([make_aura()]) == ()


class TestRiderUnmodeled:
    """RFC 0014 A1: the sim never models a rider, so an effect carrying one names ``"rider"``."""

    @pytest.mark.parametrize("damage_type", ["heat", "chill", "shock"])
    def test_a_typed_simple_effect_names_the_rider(self, damage_type: str) -> None:
        assert modeled.unmodeled_fields([make_simple(damage_type=damage_type)]) == ("rider",)

    @pytest.mark.parametrize(
        "effect",
        [make_simple(), make_simple(damage_type="dark"), make_chain(), make_convert(), make_aura()],
        ids=["untyped", "dark", "chain", "convert", "aura"],
    )
    def test_an_effect_without_a_rider_names_nothing(self, effect: Effect) -> None:
        assert modeled.unmodeled_fields([effect]) == ()

    def test_two_typed_effects_name_the_rider_once(self) -> None:
        effects: list[Effect] = [make_simple(damage_type="heat"), make_simple(damage_type="chill")]

        assert modeled.unmodeled_fields(effects) == ("rider",)

    def test_the_rider_sorts_beside_an_unmodeled_when(self) -> None:
        effects: list[Effect] = [make_simple(damage_type="heat"), make_simple(when=TERRAIN_HEAT)]

        assert modeled.unmodeled_fields(effects) == ("rider", "terrain")

    def test_the_when_fields_alone_leave_the_form_names_out(self) -> None:
        """``unmodeled_when_fields`` is the ``when`` half, which the evaluation's condition count reads."""
        effects: list[Effect] = [make_shape(), make_simple(damage_type="heat", when=TERRAIN_HEAT)]

        assert modeled.unmodeled_when_fields(effects) == ("terrain",)
        assert modeled.unmodeled_when_fields([make_simple(damage_type="heat")]) == ()
        assert modeled.unmodeled_fields(effects) == ("rider", "shape", "terrain")

    def test_a_modeled_when_contributes_nothing(self) -> None:
        assert modeled.unmodeled_fields([make_simple(when=HP_LOW), make_simple()]) == ()

    def test_a_mixed_any_is_unmodeled_and_names_only_the_unmodeled_leaf(self) -> None:
        mixed = condition({"any": [HP_LOW, TERRAIN_HEAT]})

        assert modeled.is_modeled(mixed) is False
        assert modeled.unmodeled_leaf_fields(mixed) == frozenset({"terrain"})
        assert modeled.condition_fields(mixed) == frozenset({"hp_pct", "terrain"})
        assert modeled.unmodeled_fields([make_simple(when={"any": [HP_LOW, TERRAIN_HEAT]})]) == ("terrain",)


class TestLeaflessConditions:
    def test_an_empty_all_is_modeled_has_no_leaves_and_always_holds(self) -> None:
        vacuous = condition({"all": []})

        assert modeled.is_modeled(vacuous) is True
        assert modeled.condition_fields(vacuous) == frozenset()
        assert modeled.evaluate_round(vacuous, make_round_context()) is True

    @pytest.mark.parametrize(
        "context",
        [make_round_context(), make_round_context(hp_pct=0.0, mana_pct=-40.0, exhaustion=100.0, target_will_pct=1.0)],
    )
    def test_an_empty_any_is_modeled_and_never_holds(self, context: modeled.RoundContext) -> None:
        empty = condition({"any": []})

        assert modeled.is_modeled(empty) is True
        assert modeled.evaluate_round(empty, context) is False


def _leaf_fields(vector: ConditionVector) -> frozenset[str]:
    return frozenset(leaf.field for leaf in condition_leaves(condition(vector.condition)))


ALL_MODELED_VECTORS = tuple(
    vector for vector in condition_vectors() if _leaf_fields(vector) <= modeled.MODELED_CONDITION_FIELDS
)
SELECTED_VECTORS = tuple(vector for vector in ALL_MODELED_VECTORS if _leaf_fields(vector) <= set(vector.ctx))


def test_the_vector_selection_is_pinned() -> None:
    """53 shared vectors read only modeled fields; 50 carry every field they read.

    The three left out name a modeled leaf their ctx lacks (an absent datum),
    which a round context cannot express: it always carries every modeled key.
    An empty selection would make the parametrized test below skip silently.
    """
    assert len(ALL_MODELED_VECTORS) == 53
    assert len(SELECTED_VECTORS) == 50
    assert {vector.id for vector in ALL_MODELED_VECTORS} - {vector.id for vector in SELECTED_VECTORS} == (
        ABSENT_DATUM_ROWS
    )
    nulls = [vector for vector in SELECTED_VECTORS if "target_will_pct" in vector.ctx]
    assert sum(1 for vector in nulls if vector.ctx["target_will_pct"] is None) == 8


@pytest.mark.parametrize("vector", SELECTED_VECTORS, ids=lambda vector: vector.id)
def test_evaluate_round_agrees_with_the_shared_vectors(vector: ConditionVector) -> None:
    context = round_context_from_vector_ctx(vector.ctx)

    assert modeled.evaluate_round(condition(vector.condition), context) is vector.expect


class TestAsMapping:
    def test_it_carries_only_the_five_modeled_keys_and_no_world_key(self) -> None:
        mapping = make_round_context().as_mapping()

        assert set(mapping) == modeled.MODELED_CONDITION_FIELDS
        assert set(mapping).isdisjoint(WORLD_CONDITION_FIELDS)

    def test_last_verbs_is_a_list_of_strings_or_none(self) -> None:
        """A tuple would never ``eq`` a contract list."""
        mapping = make_round_context(last_verbs=(Verb.DODGE, Verb.STRIKE, None)).as_mapping()

        assert mapping["last_verbs"] == ["dodge", "strike", None]
        assert type(mapping["last_verbs"]) is list
        assert all(entry is None or type(entry) is str for entry in mapping["last_verbs"])

    def test_a_last_verbs_eq_holds_over_the_mapping(self) -> None:
        context = make_round_context(last_verbs=(Verb.DODGE, Verb.STRIKE, Verb.STRIKE))

        assert modeled.evaluate_round(
            condition({"field": "last_verbs", "op": "eq", "value": ["dodge", "strike", "strike"]}), context
        )
        assert modeled.evaluate_round(
            condition({"field": "last_verbs", "op": "in", "value": [["dodge", "strike", "strike"]]}), context
        )

    def test_a_world_leaf_is_absent_hence_false_and_its_negation_true(self) -> None:
        context = make_round_context()

        assert modeled.evaluate_round(condition(TERRAIN_HEAT), context) is False
        assert modeled.evaluate_round(condition({"not": TERRAIN_HEAT}), context) is True


_CLOSURE_PROBE = (
    "import json, sys\n"
    "import isekai_oracle.balance\n"
    "print(json.dumps(sorted(name for name in sys.modules if name.startswith('isekai_oracle'))))\n"
)


def test_the_balance_import_closure_contains_no_skills_module() -> None:
    """``skills`` -> ``balance`` is the one new edge (Decisions R-B); this keeps it one-way.

    A fresh interpreter, not this process's ``sys.modules``: other tests in the
    same worker import ``skills``.
    """
    completed = subprocess.run(
        [sys.executable, "-I", "-c", _CLOSURE_PROBE],
        check=True,
        capture_output=True,
        text=True,
        timeout=120,
    )
    loaded: list[Any] = json.loads(completed.stdout)

    assert "isekai_oracle.balance.check" in loaded
    assert [name for name in loaded if name.startswith("isekai_oracle.skills")] == []
