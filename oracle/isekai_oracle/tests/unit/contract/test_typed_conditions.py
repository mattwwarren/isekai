"""Typed conditions: a closed field enum with a value type per field, in two placements (RFC 0012 S3).

A condition leaf names one event-context or world field, an op that field
holds, and a value of that field's type. A motif's ``where`` is evaluated over a
recorded event's ``ctx``, so it admits the eleven pre-resolution event fields
plus the seven resolution fields (``RESOLUTION_CONDITION_FIELDS``); an effect's
``when`` is evaluated before the verb resolves, so it admits the eleven plus
the three world fields. Five codes
tell the failures apart: an unknown field, a wrong value type (or an op the
field does not hold), a threshold on ``hp_pct`` that is not a percent (D-PCT,
RFC 0013 S3), a world field under ``where`` and a resolution field under
``when``.

These tests sit beside ``test_fixtures.py``'s generic sweep rather than inside
it, as ``test_damage_type.py`` does: the sweep proves the schema and the models
agree on every fixture's verdict, and says nothing about which error a bad leaf
draws or whether the grid between the fixtures agrees too. The per-field value
table is private to this file: ``test_schema.py``'s table asserts the
model-facing schema, a different artifact.
"""

from __future__ import annotations

import copy
import json
from typing import Any

import pytest
from pydantic import JsonValue, TypeAdapter, ValidationError

from isekai_oracle.contract import validate
from isekai_oracle.contract.common import (
    CONDITION_PCT_THRESHOLD,
    CONDITION_RESOLUTION_FIELD_IN_WHEN,
    CONDITION_UNKNOWN_FIELD,
    CONDITION_VALUE_TYPE,
    CONDITION_WORLD_FIELD_IN_WHERE,
    EVENT_CONDITION_FIELDS,
    EVENT_CTX_FALLBACK_FIELD,
    EVENT_CTX_INFUSED_TYPE_FIELD,
    EVENT_CTX_MET_BY_FIELD,
    EVENT_CTX_OPENING_FIELD,
    EVENT_CTX_PRESSURE_FIELD,
    EVENT_CTX_STREAK_FIELD,
    RESOLUTION_CONDITION_FIELDS,
    WHEN_CONDITION_FIELDS,
    WHERE_CONDITION_FIELDS,
    WORLD_CONDITION_FIELDS,
    Condition,
    LeafCondition,
)
from isekai_oracle.contract.effect import SimpleEffect
from isekai_oracle.contract.event import EventCtx
from isekai_oracle.contract.motif import ContextMotif
from isekai_oracle.invention.schema import skill_output_schema
from isekai_oracle.motifs.loader import load_shipped_motifs
from isekai_oracle.tests.helpers.contract_fixtures import condition_refusals, doc_fixture
from isekai_oracle.tests.helpers.effects import make_aura, make_simple, make_skill
from isekai_oracle.tests.helpers.events import make_ctx

CONDITION_ADAPTER: TypeAdapter[Condition] = TypeAdapter(Condition)

SIMPLE_FIXTURE = "02_simple_mul_conditional.json"
AURA_FIXTURE = "06_aura.json"
MOTIF_FIXTURE = "02_context.json"

NUMBER_FIELDS = (
    "hp_pct",
    "mana_pct",
    "exhaustion",
    "distance",
    "enemies_in_range",
    "ms_since_last_verb",
    "telegraph_tier",
    "floor",
    "opponents_in_reach",
    EVENT_CTX_STREAK_FIELD,
    EVENT_CTX_PRESSURE_FIELD,
)
ORDERED_FIELDS = (*NUMBER_FIELDS, "target_will_pct")
ORDERING_OPS = ("lt", "le", "gt", "ge")
EQUALITY_OPS = ("eq", "ne")

RED_ROLL: dict[str, JsonValue] = {"deficit_pct": 12.5, "chance": 0.4, "success": True, "backlash_id": "surge:1"}

EQUALITY_VALUES: dict[str, JsonValue] = {
    **dict.fromkeys(NUMBER_FIELDS, 30),
    "target_kind": "hostile",
    "last_verbs": ["dodge", None, "strike"],
    "target_will_pct": None,
    "social_break": "yield",
    "red": RED_ROLL,
    "terrain": "heat",
    "last_damage_type": "shock",
    EVENT_CTX_INFUSED_TYPE_FIELD: "heat",
    EVENT_CTX_MET_BY_FIELD: "dodge",
    EVENT_CTX_OPENING_FIELD: True,
}
"""One legal ``eq``/``ne`` value per field; ``in`` wraps it in a list."""

ALL_FIELDS = sorted(WHERE_CONDITION_FIELDS | WHEN_CONDITION_FIELDS)

ERROR_CODES = (
    CONDITION_UNKNOWN_FIELD,
    CONDITION_VALUE_TYPE,
    CONDITION_PCT_THRESHOLD,
    CONDITION_WORLD_FIELD_IN_WHERE,
    CONDITION_RESOLUTION_FIELD_IN_WHEN,
)


def _leaf(field: str, op: str, value: JsonValue) -> dict[str, JsonValue]:
    return {"field": field, "op": op, "value": value}


def _effect_doc(when: JsonValue) -> dict[str, JsonValue]:
    return doc_fixture("effect", "valid", SIMPLE_FIXTURE) | {"when": when}


def _aura_doc(when: JsonValue) -> dict[str, JsonValue]:
    return doc_fixture("effect", "valid", AURA_FIXTURE) | {"when": when}


def _motif_doc(where: JsonValue) -> dict[str, JsonValue]:
    document = doc_fixture("motif", "valid", MOTIF_FIXTURE)
    pattern = document["pattern"]
    assert isinstance(pattern, dict)
    pattern["where"] = where
    return document


def _legal_documents(field: str, leaf: dict[str, JsonValue]) -> list[tuple[str, dict[str, JsonValue]]]:
    documents: list[tuple[str, dict[str, JsonValue]]] = []
    if field in WHEN_CONDITION_FIELDS:
        documents += [("effect", _effect_doc(leaf)), ("effect", _aura_doc(leaf))]
    if field in WHERE_CONDITION_FIELDS:
        documents.append(("motif", _motif_doc(leaf)))
    return documents


def _error_types(exc: ValidationError) -> set[str]:
    return {error["type"] for error in exc.errors()}


def _strip_descriptions(value: object) -> object:
    if isinstance(value, dict):
        return {key: _strip_descriptions(item) for key, item in value.items() if key != "description"}
    if isinstance(value, list):
        return [_strip_descriptions(item) for item in value]
    return value


def _valid_cases() -> list[tuple[str, str, JsonValue]]:
    cases: list[tuple[str, str, JsonValue]] = []
    for field in ALL_FIELDS:
        value = EQUALITY_VALUES[field]
        cases += [(field, op, value) for op in EQUALITY_OPS]
        cases.append((field, "in", [value]))
        if field in ORDERED_FIELDS:
            cases += [(field, op, 30) for op in ORDERING_OPS]
    return cases


class TestTheEnumMirrorsTheSchema:
    def test_the_three_sets_mirror_the_three_schema_enums(self) -> None:
        defs = validate.load_schema("common")["$defs"]

        assert set(defs["event_condition_field"]["enum"]) == EVENT_CONDITION_FIELDS
        assert set(defs["resolution_condition_field"]["enum"]) == RESOLUTION_CONDITION_FIELDS
        assert set(defs["world_condition_field"]["enum"]) == WORLD_CONDITION_FIELDS

    def test_the_sets_are_disjoint_and_compose_the_two_placements(self) -> None:
        assert not EVENT_CONDITION_FIELDS & RESOLUTION_CONDITION_FIELDS
        assert not EVENT_CONDITION_FIELDS & WORLD_CONDITION_FIELDS
        assert not RESOLUTION_CONDITION_FIELDS & WORLD_CONDITION_FIELDS
        assert WHERE_CONDITION_FIELDS == EVENT_CONDITION_FIELDS | RESOLUTION_CONDITION_FIELDS
        assert WHEN_CONDITION_FIELDS == EVENT_CONDITION_FIELDS | WORLD_CONDITION_FIELDS

    def test_where_is_every_event_context_field(self) -> None:
        # body_pct (RFC 0015 S1, R4) is deliberately not legal in a where: the
        # game's when context carries no body_pct until B1. fallback (RFC 0015
        # S3, R5) is a ctx field but no condition field at all.
        assert set(EventCtx.model_fields) - {"body_pct", EVENT_CTX_FALLBACK_FIELD} == WHERE_CONDITION_FIELDS

    def test_body_pct_is_in_no_condition_set(self) -> None:
        assert "body_pct" not in WHERE_CONDITION_FIELDS
        assert "body_pct" not in WHEN_CONDITION_FIELDS
        assert "body_pct" not in EVENT_CONDITION_FIELDS

    def test_fallback_is_in_no_condition_set(self) -> None:
        assert EVENT_CTX_FALLBACK_FIELD not in WHERE_CONDITION_FIELDS
        assert EVENT_CTX_FALLBACK_FIELD not in WHEN_CONDITION_FIELDS
        assert EVENT_CTX_FALLBACK_FIELD not in EVENT_CONDITION_FIELDS
        assert EVENT_CTX_FALLBACK_FIELD not in RESOLUTION_CONDITION_FIELDS

    def test_the_event_set_is_the_required_event_context_fields(self) -> None:
        required = {name for name, field in EventCtx.model_fields.items() if field.is_required()}

        assert required == EVENT_CONDITION_FIELDS

    def test_the_red_roll_restates_the_event_ctx_red_shape(self) -> None:
        red_roll = validate.load_schema("common")["$defs"]["red_roll"]
        ctx_red = validate.load_schema("event")["$defs"]["event_ctx"]["properties"]["red"]

        assert _strip_descriptions(red_roll) == _strip_descriptions(ctx_red)

    def test_the_five_codes_are_pairwise_distinct(self) -> None:
        assert len(set(ERROR_CODES)) == len(ERROR_CODES)


class TestDescriptionsArePinned:
    """The descriptions are contract surface mirrored to ``game/contract/``, as ``damage_type``'s is."""

    def test_condition_is_the_effect_when_grammar(self) -> None:
        description = validate.load_schema("common")["$defs"]["condition"]["description"]

        assert "Effect `when`" in description
        assert "world fields" in description
        assert (
            "`red`, `social_break`, `infused_type`, `streak`, `met_by`, `pressure` and `opening` are not legal here"
            in description
        )

    def test_where_condition_is_the_motif_where_grammar(self) -> None:
        description = validate.load_schema("common")["$defs"]["where_condition"]["description"]

        assert "Motif pattern `where`" in description
        assert "World fields are not legal here" in description
        assert (
            "`red`, `social_break`, `infused_type`, `streak`, `met_by`, `pressure` and `opening` are legal here"
            in description
        )

    def test_red_roll_mirrors_the_event_ctx_red(self) -> None:
        description = validate.load_schema("common")["$defs"]["red_roll"]["description"]

        assert "Mirrors `event.json`'s `ctx.red`" in description

    def test_hp_pct_threshold_is_a_percent(self) -> None:
        description = validate.load_schema("common")["$defs"]["hp_pct_threshold"]["description"]

        assert "a percent from 0 to 100" in description
        assert "exactly 0, or a number of at least 1" in description
        assert "D-PCT" in description


@pytest.mark.parametrize(("field", "op", "value"), _valid_cases(), ids=str)
def test_a_typed_leaf_is_accepted_in_each_legal_placement(field: str, op: str, value: JsonValue) -> None:
    leaf = _leaf(field, op, value)

    for doc_type, document in _legal_documents(field, leaf):
        check = validate.check_document(doc_type, document)
        assert check.schema_valid, check.detail
        assert check.pydantic_valid, check.detail
        dumped = validate.check_document(doc_type, validate.round_trip(doc_type, document))
        assert dumped.schema_valid, dumped.detail
        assert dumped.pydantic_valid, dumped.detail


WRONG_VALUE_TYPES: list[tuple[str, str, JsonValue]] = [
    ("hp_pct", "lt", "low"),
    ("hp_pct", "eq", True),
    ("opponents_in_reach", "ge", False),
    ("hp_pct", "in", 30),
    ("hp_pct", "in", "30"),
    ("target_kind", "eq", 3),
    ("target_kind", "lt", "hostile"),
    ("target_kind", "in", "hostile-and-friendly"),
    ("last_verbs", "eq", ["dodge", "strike"]),
    ("last_verbs", "in", ["dodge"]),
    ("last_verbs", "lt", ["dodge", None, None]),
    ("target_will_pct", "eq", 150),
    ("target_will_pct", "lt", None),
    ("social_break", "eq", "shatter"),
    ("social_break", "ge", "yield"),
    ("red", "eq", RED_ROLL | {"extra": 1}),
    ("red", "eq", {"deficit_pct": 12.5, "chance": 0.4}),
    ("red", "eq", RED_ROLL | {"chance": 2}),
    ("red", "ne", True),
    ("terrain", "eq", "magic"),
    ("last_damage_type", "eq", None),
    ("terrain", "gt", "heat"),
    (EVENT_CTX_MET_BY_FIELD, "eq", "parry"),
    (EVENT_CTX_MET_BY_FIELD, "eq", None),
    (EVENT_CTX_MET_BY_FIELD, "in", ["dodge", "parry"]),
    (EVENT_CTX_MET_BY_FIELD, "ge", "dodge"),
    (EVENT_CTX_PRESSURE_FIELD, "eq", "two"),
    (EVENT_CTX_PRESSURE_FIELD, "eq", None),
    (EVENT_CTX_OPENING_FIELD, "eq", False),
    (EVENT_CTX_OPENING_FIELD, "eq", 1),
    (EVENT_CTX_OPENING_FIELD, "eq", None),
    (EVENT_CTX_OPENING_FIELD, "in", [True, False]),
    (EVENT_CTX_OPENING_FIELD, "gt", True),
]


@pytest.mark.parametrize(("field", "op", "value"), WRONG_VALUE_TYPES, ids=str)
def test_a_wrong_value_type_is_refused_by_both_validators(field: str, op: str, value: JsonValue) -> None:
    leaf = _leaf(field, op, value)

    with pytest.raises(ValidationError) as caught:
        LeafCondition.model_validate(leaf)
    assert _error_types(caught.value) == {CONDITION_VALUE_TYPE}
    for doc_type, document in _legal_documents(field, leaf):
        check = validate.check_document(doc_type, document)
        assert check.schema_valid is False, f"{doc_type}: {check.detail}"
        assert check.pydantic_valid is False, f"{doc_type}: {check.detail}"


def test_the_value_type_message_never_carries_the_value() -> None:
    with pytest.raises(ValidationError) as caught:
        LeafCondition.model_validate(_leaf("hp_pct", "lt", "a model-authored string"))
    (error,) = caught.value.errors()

    assert error["msg"] == "The value of a condition on hp_pct is not the type that field holds."


def test_the_op_message_names_the_op_and_the_field() -> None:
    with pytest.raises(ValidationError) as caught:
        LeafCondition.model_validate(_leaf("target_kind", "lt", "hostile"))
    (error,) = caught.value.errors()

    assert error["msg"] == "Op lt is not legal on condition field target_kind."


NUMBER_OPS = ("eq", "ne", "lt", "le", "gt", "ge")
PERCENT_THRESHOLDS: list[JsonValue] = [0, 0.0, 1, 1.0, 2.5, 100, 150]
"""Exactly 0 or at least 1, above 100 included: the contract sets no upper bound on a threshold."""
NOT_PERCENT_THRESHOLDS: list[JsonValue] = [0.5, 0.0001, 0.99, -5, -0.5]
"""A fraction strictly between 0 and 1, or a negative: neither 0 nor at least 1."""
PCT_THRESHOLD_MESSAGE = "A threshold on condition field hp_pct is a percent: exactly 0, or at least 1."
PCT_FIXTURES = (
    "28_when_hp_pct_fraction_lt.json",
    "29_when_hp_pct_fraction_in.json",
    "30_when_hp_pct_negative.json",
)
PCT_MOTIF_FIXTURE = "09_where_hp_pct_fraction.json"


def _all_placements(leaf: dict[str, JsonValue]) -> list[tuple[str, dict[str, JsonValue]]]:
    return [("effect", _effect_doc(leaf)), ("effect", _aura_doc(leaf)), ("motif", _motif_doc(leaf))]


class TestAPercentThreshold:
    """D-PCT (RFC 0013 S3): a threshold on ``hp_pct`` is exactly 0 or at least 1, under every op and ``in`` item."""

    @pytest.mark.parametrize("op", NUMBER_OPS)
    @pytest.mark.parametrize("value", PERCENT_THRESHOLDS, ids=str)
    def test_a_percent_is_accepted_under_every_op_and_placement(self, op: str, value: JsonValue) -> None:
        leaf = _leaf("hp_pct", op, value)

        LeafCondition.model_validate(leaf)
        for doc_type, document in _all_placements(leaf):
            check = validate.check_document(doc_type, document)
            assert check.schema_valid, check.detail
            assert check.pydantic_valid, check.detail
            dumped = validate.check_document(doc_type, validate.round_trip(doc_type, document))
            assert dumped.schema_valid, dumped.detail
            assert dumped.pydantic_valid, dumped.detail

    def test_percents_are_accepted_as_in_items(self) -> None:
        leaf = _leaf("hp_pct", "in", PERCENT_THRESHOLDS)

        LeafCondition.model_validate(leaf)
        for doc_type, document in _all_placements(leaf):
            check = validate.check_document(doc_type, document)
            assert check.schema_valid, check.detail
            assert check.pydantic_valid, check.detail

    @pytest.mark.parametrize("op", NUMBER_OPS)
    @pytest.mark.parametrize("value", NOT_PERCENT_THRESHOLDS, ids=str)
    def test_a_fraction_or_a_negative_is_refused_with_its_own_code(self, op: str, value: JsonValue) -> None:
        self._assert_refused(_leaf("hp_pct", op, value))

    @pytest.mark.parametrize("items", [[10, 0.25], [0.5], [-5], [0, 1, -0.5]], ids=str)
    def test_one_bad_in_item_refuses_the_leaf(self, items: list[JsonValue]) -> None:
        self._assert_refused(_leaf("hp_pct", "in", items))

    def test_the_message_is_a_fixed_sentence_that_never_carries_the_value(self) -> None:
        with pytest.raises(ValidationError) as caught:
            LeafCondition.model_validate(_leaf("hp_pct", "ge", 0.4375))
        (error,) = caught.value.errors()

        assert error["msg"] == PCT_THRESHOLD_MESSAGE
        assert "0.4375" not in error["msg"]

    @pytest.mark.parametrize(("op", "value"), [("lt", "low"), ("eq", True), ("in", 30)], ids=str)
    def test_a_value_that_is_not_a_number_is_still_a_value_type_failure(self, op: str, value: JsonValue) -> None:
        with pytest.raises(ValidationError) as caught:
            LeafCondition.model_validate(_leaf("hp_pct", op, value))

        assert _error_types(caught.value) == {CONDITION_VALUE_TYPE}

    @pytest.mark.parametrize("field", ["mana_pct", "exhaustion", "target_will_pct"])
    def test_the_rule_is_hp_pct_only(self, field: str) -> None:
        leaf = _leaf(field, "lt", 0.5)

        LeafCondition.model_validate(leaf)
        for doc_type, document in _legal_documents(field, leaf):
            check = validate.check_document(doc_type, document)
            assert check.schema_valid, check.detail
            assert check.pydantic_valid, check.detail

    @pytest.mark.parametrize("name", PCT_FIXTURES)
    def test_each_effect_fixture_draws_exactly_the_pct_code_at_when(self, name: str) -> None:
        refusals = condition_refusals(SimpleEffect, "effect", name)

        assert len(refusals) == 1, refusals
        ((kind, loc),) = refusals
        assert kind == CONDITION_PCT_THRESHOLD
        assert loc[0] == "when"

    def test_the_motif_fixture_draws_exactly_the_pct_code_at_the_bad_leaf(self) -> None:
        refusals = condition_refusals(ContextMotif, "motif", PCT_MOTIF_FIXTURE)

        assert len(refusals) == 1, refusals
        ((kind, loc),) = refusals
        assert kind == CONDITION_PCT_THRESHOLD
        assert loc[:5] == ("pattern", "where", "AllCondition", "all", 0)

    def test_no_older_code_appears_for_the_pct_fixtures(self) -> None:
        older = set(ERROR_CODES) - {CONDITION_PCT_THRESHOLD}
        drawn = {kind for name in PCT_FIXTURES for kind, _ in condition_refusals(SimpleEffect, "effect", name)}
        drawn |= {kind for kind, _ in condition_refusals(ContextMotif, "motif", PCT_MOTIF_FIXTURE)}

        assert drawn == {CONDITION_PCT_THRESHOLD}
        assert not drawn & older

    @staticmethod
    def _assert_refused(leaf: dict[str, JsonValue]) -> None:
        with pytest.raises(ValidationError) as caught:
            LeafCondition.model_validate(leaf)
        assert _error_types(caught.value) == {CONDITION_PCT_THRESHOLD}
        for doc_type, document in _all_placements(leaf):
            check = validate.check_document(doc_type, document)
            assert check.schema_valid is False, f"{doc_type}: {check.detail}"
            assert check.pydantic_valid is False, f"{doc_type}: {check.detail}"


UNKNOWN_FIELDS = [
    "mood",
    "attr.dex",
    "dex",
    "",
    "verb",
    "outcome",
    "actor_turn",
    "damage_type",
    EVENT_CTX_FALLBACK_FIELD,
]


@pytest.mark.parametrize("field", UNKNOWN_FIELDS)
def test_an_unknown_field_is_refused_with_its_own_code(field: str) -> None:
    leaf = _leaf(field, "eq", 1)

    with pytest.raises(ValidationError) as caught:
        LeafCondition.model_validate(leaf)
    assert _error_types(caught.value) == {CONDITION_UNKNOWN_FIELD}
    (error,) = caught.value.errors()
    assert error["msg"] == "A condition names a field the contract does not have."
    for doc_type, document in (
        ("effect", _effect_doc(leaf)),
        ("effect", _aura_doc(leaf)),
        ("motif", _motif_doc(leaf)),
    ):
        check = validate.check_document(doc_type, document)
        assert check.schema_valid is False, f"{doc_type}: {check.detail}"
        assert check.pydantic_valid is False, f"{doc_type}: {check.detail}"


def _nestings(leaf: dict[str, JsonValue]) -> list[JsonValue]:
    return [
        leaf,
        {"all": [_leaf("hp_pct", "lt", 25), leaf]},
        {"any": [leaf]},
        {"not": leaf},
        {"all": [{"not": {"any": [_leaf("hp_pct", "lt", 25), leaf]}}]},
    ]


@pytest.mark.parametrize("field", sorted(WORLD_CONDITION_FIELDS))
class TestAWorldFieldIsLegalUnderWhenOnly:
    def test_it_is_refused_under_where_at_any_depth(self, field: str) -> None:
        for where in _nestings(_leaf(field, "eq", EQUALITY_VALUES[field])):
            document = _motif_doc(where)

            check = validate.check_document("motif", document)
            assert check.schema_valid is False, check.detail
            assert check.pydantic_valid is False, check.detail
            with pytest.raises(ValidationError) as caught:
                ContextMotif.model_validate(document)
            assert _error_types(caught.value) == {CONDITION_WORLD_FIELD_IN_WHERE}
            assert caught.value.errors()[0]["msg"] == (
                f"Condition field {field} reads the world and is legal under an effect's when only."
            )

    def test_it_is_accepted_under_a_simple_and_an_aura_when_at_any_depth(self, field: str) -> None:
        for when in _nestings(_leaf(field, "eq", EQUALITY_VALUES[field])):
            for document in (_effect_doc(when), _aura_doc(when)):
                check = validate.check_document("effect", document)
                assert check.schema_valid, check.detail
                assert check.pydantic_valid, check.detail
            make_simple(when=when)
            make_aura(when=when)


@pytest.mark.parametrize("field", sorted(RESOLUTION_CONDITION_FIELDS))
class TestAResolutionFieldIsLegalUnderWhereOnly:
    def test_it_is_accepted_under_where_at_any_depth(self, field: str) -> None:
        for where in _nestings(_leaf(field, "ne", EQUALITY_VALUES[field])):
            document = _motif_doc(where)

            check = validate.check_document("motif", document)
            assert check.schema_valid, check.detail
            assert check.pydantic_valid, check.detail
            ContextMotif.model_validate(document)

    def test_it_is_refused_under_both_when_sites_at_any_depth(self, field: str) -> None:
        for when in _nestings(_leaf(field, "ne", EQUALITY_VALUES[field])):
            for builder, document in ((make_simple, _effect_doc(when)), (make_aura, _aura_doc(when))):
                check = validate.check_document("effect", document)
                assert check.schema_valid is False, check.detail
                assert check.pydantic_valid is False, check.detail
                with pytest.raises(ValidationError) as caught:
                    builder(when=when)
                assert _error_types(caught.value) == {CONDITION_RESOLUTION_FIELD_IN_WHEN}
                assert caught.value.errors()[0]["msg"] == (
                    f"Condition field {field} is known only after the verb resolves "
                    "and is legal under a motif's where only."
                )


GRID_VALUES: list[JsonValue] = [
    0,
    0.5,
    1,
    100,
    30,
    2.5,
    -5,
    150,
    True,
    None,
    "hostile",
    "heat",
    "yield",
    "dodge",
    ["dodge", None, None],
    ["dodge", None],
    [30],
    ["hostile"],
    ["heat"],
    [None],
    [["dodge", None, None]],
    RED_ROLL,
    {"deficit_pct": 1, "chance": 0, "success": False},
    {"x": 1},
    [RED_ROLL],
]
GRID_OPS = ("lt", "le", "gt", "ge", "eq", "ne", "in")


def test_jsonschema_and_pydantic_agree_over_the_field_op_value_grid() -> None:
    """Every (field, op, value) in both placements: the two validators reach the same verdict."""
    disagreements: list[str] = []
    for field in [*ALL_FIELDS, "mood"]:
        for op in GRID_OPS:
            for value in GRID_VALUES:
                leaf = _leaf(field, op, value)
                for doc_type, document in (("effect", _effect_doc(leaf)), ("motif", _motif_doc(leaf))):
                    check = validate.check_document(doc_type, document)
                    if check.schema_valid != check.pydantic_valid:
                        disagreements.append(f"{doc_type} {json.dumps(leaf)}: {check.detail}")

    assert disagreements == []


def test_every_shipped_motif_where_compiles() -> None:
    compiled = load_shipped_motifs()

    with_where = sorted(
        motif.motif.id for motif in compiled if isinstance(motif.motif, ContextMotif) and motif.motif.pattern.where
    )
    assert with_where == ["crowd_intimidate", "dodge_low_hp", "jump_over_sweep"]


def test_a_resolution_where_evaluates_over_what_the_evaluator_is_handed() -> None:
    """The resolution fields are present in the dumped ctx exactly when set, so a ``where`` on them works."""
    ctx = make_ctx(
        social_break="yield",
        red={"deficit_pct": 10, "chance": 0.5, "success": True},
        **{
            EVENT_CTX_INFUSED_TYPE_FIELD: "heat",
            EVENT_CTX_STREAK_FIELD: 1,
            EVENT_CTX_MET_BY_FIELD: "counter",
            EVENT_CTX_PRESSURE_FIELD: 1.3,
            EVENT_CTX_OPENING_FIELD: True,
        },
    )

    assert set(ctx.model_dump(mode="json")) == WHERE_CONDITION_FIELDS


def _model_samples(schema: dict[str, Any], defs: dict[str, Any]) -> list[JsonValue]:
    """Sample values the model-facing schema allows, branch by branch."""
    if "$ref" in schema:
        return list(defs[schema["$ref"].rsplit("/", 1)[-1]]["enum"])
    if "anyOf" in schema:
        return [sample for branch in schema["anyOf"] for sample in _model_samples(branch, defs)]
    kind = schema.get("type")
    if kind == "null":
        return [None]
    if kind == "number":
        low = schema.get("minimum", -3)
        high = schema.get("maximum", 250.5)
        return [low, high, (low + high) / 2]
    assert kind == "array", schema
    items = _model_samples(schema["items"], defs)
    samples: list[JsonValue] = []
    size = schema.get("minItems")
    if size is not None and size == schema.get("maxItems"):
        non_null = [item for item in items if item is not None]
        samples += [[item] * size for item in items]
        samples.append([non_null[0], *([None] * (size - 1))])
        return samples
    samples += [[item] for item in items]
    samples.append(items)
    return samples


def test_every_value_the_model_schema_allows_is_a_legal_contract_leaf() -> None:
    """R8: a reply the model was paid for is never refused by the contract for its condition's value type.

    Enumerates every branch of the derived ``LeafCondition``; a Python-only
    bridge, since the three-runtime evaluator vectors are B7's (#691).
    """
    schema = skill_output_schema()
    defs = schema["$defs"]
    refused: list[str] = []
    seen_fields: set[str] = set()
    for branch in defs["LeafCondition"]["anyOf"]:
        properties = branch["properties"]
        for value in _model_samples(properties["value"], defs):
            for field in properties["field"]["enum"]:
                seen_fields.add(field)
                for op in properties["op"]["enum"]:
                    leaf = _leaf(field, op, value)
                    try:
                        CONDITION_ADAPTER.validate_python(leaf)
                        make_skill([make_simple(when=leaf)])
                    except ValidationError as exc:
                        refused.append(f"pydantic {json.dumps(leaf)}: {exc.errors()[0]['msg']}")
                    check = validate.check_document("effect", _effect_doc(copy.deepcopy(leaf)))
                    if not check.schema_valid:
                        refused.append(f"schema {json.dumps(leaf)}: {check.detail}")

    assert refused == []
    assert seen_fields == EVENT_CONDITION_FIELDS
