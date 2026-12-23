"""The validator's verdict on a whole skill document (D-BUDGET, D-GEN)."""

from __future__ import annotations

import json
import logging
import math
from collections.abc import Callable, Sequence
from typing import Any

import pytest

from isekai_oracle.balance.modeled import RoundContext
from isekai_oracle.contract import common
from isekai_oracle.contract import validate as contract_validate
from isekai_oracle.contract.effect import (
    SHAPE_DURATION_OUTSIDE_RANGE,
    SHAPE_ERROR_TYPES,
    SHAPE_INTENSITY_OUTSIDE_SCALE,
    SHAPE_RADIUS_OUTSIDE_RANGE,
    Effect,
    ShapeEffect,
    SimpleEffect,
)
from isekai_oracle.contract.skill import SKILL_FLAVOR_MAX_LEN, SKILL_NAME_MAX_LEN, Skill
from isekai_oracle.invention.schema import UNEXPOSED_CONDITION_FIELDS
from isekai_oracle.skills import budget, clamps, validator
from isekai_oracle.tests.helpers.effects import (
    SHAPE_AT_CLAMP_MAX,
    SHAPE_AT_CLAMP_MIN,
    make_aura,
    make_chain,
    make_convert,
    make_shape,
    make_simple,
    make_skill_doc,
)
from isekai_oracle.tests.helpers.sim_history import make_round_context, patch_history

VALIDATOR_LOGGER = "isekai_oracle.skills.validator"

# tier 3 / depth 4 buys 3.5 power, enough that these cases are judged by clamp, not by budget.
HIGH_TIER = 3
HIGH_DEPTH = 4


def _fixture(doc_type: str, kind: str, name: str) -> dict[str, Any]:
    path = contract_validate.FIXTURE_DIR / doc_type / kind / name
    document = contract_validate.strip_underscore_keys(json.loads(path.read_text()))
    assert isinstance(document, dict)
    return document


def test_schema_violation_rejects() -> None:
    document = _fixture("skill", "invalid", "01_missing_trigger.json")

    result = validator.validate(document, difficulty_tier=0, lineage_depth=0)

    assert result.accepted is None
    assert result.errors
    assert {error.code for error in result.errors} == {"schema"}
    assert result.scaled_by == 1.0


def test_unknown_target_path_rejects() -> None:
    bad_effect = _fixture("effect", "invalid", "01_bad_target_path.json")
    document = make_skill_doc()
    document["effects"] = [bad_effect]

    result = validator.validate(document, difficulty_tier=0, lineage_depth=0)

    assert result.accepted is None
    assert {error.code for error in result.errors} == {"schema"}


def test_set_op_rejects() -> None:
    document = make_skill_doc([make_simple(target="resource.hp.regen", op="set", value=12.5)])

    result = validator.validate(document, difficulty_tier=0, lineage_depth=0)

    assert result.accepted is None
    assert [error.code for error in result.errors] == ["forbidden_op"]


def test_clamp_violation_after_scaling_rejects() -> None:
    """``mul`` is forbidden on an attribute, and this one is far too cheap for the budget to catch it."""
    document = make_skill_doc([make_simple(target="attr.dex", op="mul", value=1.02)])

    result = validator.validate(document, difficulty_tier=0, lineage_depth=0)

    assert result.accepted is None
    assert [error.code for error in result.errors] == ["clamp"]
    assert result.scaled_by == 1.0


def test_clamp_checked_before_scaling_catches_a_raw_violation_scaling_would_hide() -> None:
    """A combined scale factor can carry an individually clamp-illegal raw value back into range.

    ``mul=2.0`` on a ``(0.4, 1.5)``-clamped path plus ``mul=20.0`` on a
    ``(0.5, 2.5)``-clamped path, at ``budget=1.0``, bisects to a shared scale
    factor small enough to legalize the first effect (~1.08) -- so the clamp
    check must run on the raw submission, before budget resolution, or this
    slips through.
    """
    document = make_skill_doc(
        [
            make_simple(target="verb.dodge.cost", op="mul", value=2.0),
            make_simple(target="verb.strike.power", op="mul", value=20.0),
        ]
    )

    result = validator.validate(document, difficulty_tier=0, lineage_depth=0)

    assert result.accepted is None
    assert "clamp" in {error.code for error in result.errors}


def test_budget_overrun_scales_not_rejects() -> None:
    document = make_skill_doc(
        [
            make_simple(target="verb.strike.power", op="mul", value=2.4),
            make_simple(target="verb.block.cost", op="add", value=-10.0),
        ]
    )

    result = validator.validate(document, difficulty_tier=0, lineage_depth=0)

    assert result.accepted is not None
    assert result.errors == []
    assert 0.0 < result.scaled_by < 1.0
    assert result.power_total <= 1.0


def test_over_budget_skill_with_a_drawback_scales_buffs_and_keeps_the_drawback() -> None:
    """RFC 0012 proposal D-NET: the overrun scales the buff side only, and the drawback is kept as authored."""
    document = make_skill_doc(
        [
            make_simple(target="verb.strike.power", op="mul", value=2.4),
            make_simple(target="verb.parry.power", op="add", value=8.0),
            make_simple(target="verb.block.cost", op="add", value=6.0),
        ]
    )

    result = validator.validate(document, difficulty_tier=0, lineage_depth=0)

    assert result.accepted is not None
    assert result.errors == []
    assert 0.0 < result.scaled_by < 1.0
    assert result.power_total <= 1.0
    scaled_power, scaled_reach, drawback = result.accepted.effects
    assert isinstance(scaled_power, SimpleEffect)
    assert isinstance(scaled_reach, SimpleEffect)
    assert isinstance(drawback, SimpleEffect)
    assert 1.0 < scaled_power.value < 2.4
    assert 0.0 < scaled_reach.value < 8.0
    assert drawback.value == 6.0


def test_a_skill_of_only_a_drawback_is_accepted_and_priced_zero() -> None:
    document = make_skill_doc([make_simple(target="verb.dodge.cooldown_turns", op="add", value=1.0)])

    result = validator.validate(document, difficulty_tier=0, lineage_depth=0)

    assert result.accepted is not None
    assert result.errors == []
    assert result.scaled_by == 1.0
    assert result.power_total == 0.0
    assert isinstance(effect := result.accepted.effects[0], SimpleEffect)
    assert effect.value == 1.0


def test_budget_unreachable_rejects() -> None:
    effects = [
        make_chain(**{"from": "dodge", "to": "strike"}, window_turns=3),
        make_chain(**{"from": "strike", "to": "block"}, window_turns=3),
        make_chain(**{"from": "block", "to": "parry"}, window_turns=3),
    ]
    document = make_skill_doc(effects)

    result = validator.validate(document, difficulty_tier=0, lineage_depth=0)

    assert result.accepted is None
    assert [error.code for error in result.errors] == ["budget_unreachable"]
    assert result.scaled_by == 0.0
    assert result.power_total == pytest.approx(3 * (0.4 + 0.8 * (1 / 3)))


def test_name_and_flavor_truncated_not_rejected() -> None:
    document = make_skill_doc(name="N" * 60, flavor="F" * 300)

    result = validator.validate(document, difficulty_tier=0, lineage_depth=0)

    assert result.accepted is not None
    assert len(result.accepted.name) == SKILL_NAME_MAX_LEN
    assert len(result.accepted.flavor) == SKILL_FLAVOR_MAX_LEN
    assert result.errors == []


def test_chain_effect_normalization_and_clamp() -> None:
    legal = validator.validate(
        make_skill_doc([make_chain(window_turns=1)]), difficulty_tier=HIGH_TIER, lineage_depth=HIGH_DEPTH
    )
    illegal = validator.validate(
        make_skill_doc([make_chain(window_turns=4)]), difficulty_tier=HIGH_TIER, lineage_depth=HIGH_DEPTH
    )

    assert legal.accepted is not None
    assert legal.power_total == pytest.approx(0.4 + 0.8 * (1 / 3))
    assert illegal.accepted is None
    assert [error.code for error in illegal.errors] == ["clamp"]


def test_a_contract_legal_duration_past_the_turn_clamp_is_a_clamp_error() -> None:
    """RFC 0012 A6: 100 turns is the contract's bound; the oracle's clamp is (1, 10)."""
    result = validator.validate(
        make_skill_doc([make_simple(duration={"turns": 100})]), difficulty_tier=HIGH_TIER, lineage_depth=HIGH_DEPTH
    )

    assert result.accepted is None
    assert [(error.code, error.path) for error in result.errors] == [("clamp", "effects.0")]
    assert result.errors[0].message == "duration turns 100 on 'verb.strike.power' is outside (1, 10)"


def test_a_bare_integer_duration_is_a_schema_error_not_a_raise() -> None:
    """A stale millisecond duration is refused on its type and reported, never raised (RFC 0012 A6)."""
    document = make_skill_doc([make_simple()])
    document["effects"][0]["duration"] = 1500

    result = validator.validate(document, difficulty_tier=HIGH_TIER, lineage_depth=HIGH_DEPTH)

    assert result.accepted is None
    assert {error.code for error in result.errors} == {"schema"}
    assert "effects.0.SimpleEffect.duration.DurationTurns" in {error.path for error in result.errors}


def test_convert_effect_normalization_and_clamp() -> None:
    legal = validator.validate(
        make_skill_doc([make_convert(ratio=0.35)]), difficulty_tier=HIGH_TIER, lineage_depth=HIGH_DEPTH
    )
    illegal = validator.validate(
        make_skill_doc([make_convert(ratio=0.9)]), difficulty_tier=HIGH_TIER, lineage_depth=HIGH_DEPTH
    )

    assert legal.accepted is not None
    assert legal.power_total == pytest.approx(0.7)
    assert illegal.accepted is None
    assert [error.code for error in illegal.errors] == ["clamp"]


def test_aura_effect_normalization_and_clamp() -> None:
    legal = validator.validate(
        make_skill_doc([make_aura(radius=120.0, disposition_delta=0.2)]),
        difficulty_tier=HIGH_TIER,
        lineage_depth=HIGH_DEPTH,
    )
    illegal = validator.validate(
        make_skill_doc([make_aura(radius=350.0, disposition_delta=0.0)]),
        difficulty_tier=HIGH_TIER,
        lineage_depth=HIGH_DEPTH,
    )

    assert legal.accepted is not None
    assert legal.power_total == pytest.approx(120 / 100 + 0.2 / 10)
    assert illegal.accepted is None
    assert [error.code for error in illegal.errors] == ["clamp"]


def test_aura_below_clamp_floor_rejects_as_raw_clamp_violation() -> None:
    """Below-floor values are raw clamp violations; the pre-scale clamp check must reject them, not the
    budget's below-floor pinning silently rescue them into a legal-looking accepted skill."""
    document = make_skill_doc([make_aura(radius=20.0, disposition_delta=-12.0)])

    result = validator.validate(document, difficulty_tier=0, lineage_depth=0)

    assert result.accepted is None
    assert [error.code for error in result.errors] == ["clamp"]


def test_accepted_skill_carries_the_scaled_effects() -> None:
    document = make_skill_doc([make_simple(target="verb.strike.power", op="mul", value=2.4)])

    result = validator.validate(document, difficulty_tier=0, lineage_depth=0)

    assert result.accepted is not None
    effect = result.accepted.effects[0]
    assert isinstance(effect, SimpleEffect)
    assert effect.value == pytest.approx(2.4)
    assert result.power_total == pytest.approx(abs(math.log(2.4)))


def test_a_simple_effect_type_outside_the_enum_has_its_own_code() -> None:
    """RFC 0012 S1: a ``damage_type`` outside the five on a simple effect is named, not lumped into ``schema``."""
    document = make_skill_doc([make_simple()])
    document["effects"][0]["damage_type"] = "magic"

    result = validator.validate(document, difficulty_tier=HIGH_TIER, lineage_depth=HIGH_DEPTH)

    codes = {error.code for error in result.errors}
    assert result.accepted is None
    assert "damage_type_outside_enum" in codes
    assert any(
        error.code == "damage_type_outside_enum" and error.path.endswith("damage_type") for error in result.errors
    )
    assert codes - {"damage_type_outside_enum"} <= {"schema"}


@pytest.mark.parametrize("value", ["magic", "heat"])
@pytest.mark.parametrize("builder", [make_chain, make_convert, make_aura], ids=["chain", "convert", "aura"])
def test_a_composed_effect_carrying_a_type_keeps_the_schema_code(builder: Callable[[], Effect], value: str) -> None:
    """A chain, convert or aura document has no such key.

    The plain union's ``enum`` error on its simple member is not the named code.
    """
    document = make_skill_doc([builder()])
    document["effects"][0]["damage_type"] = value

    result = validator.validate(document, difficulty_tier=HIGH_TIER, lineage_depth=HIGH_DEPTH)

    codes = {error.code for error in result.errors}
    assert result.accepted is None
    assert "damage_type_outside_enum" not in codes
    assert "schema" in codes


def test_an_explicit_null_type_keeps_the_schema_code() -> None:
    document = make_skill_doc([make_simple()])
    document["effects"][0]["damage_type"] = None

    result = validator.validate(document, difficulty_tier=HIGH_TIER, lineage_depth=HIGH_DEPTH)

    codes = {error.code for error in result.errors}
    assert result.accepted is None
    assert "damage_type_outside_enum" not in codes
    assert "schema" in codes


@pytest.mark.parametrize("damage_type", ["heat", "chill", "shock"])
def test_a_typed_simple_effect_is_judged_as_an_untyped_one_plus_the_surcharge(damage_type: str) -> None:
    """RFC 0014 A1: accepted as its twin is, its total higher by ``RIDER_SURCHARGE`` and still unscaled."""
    typed = validator.validate(
        make_skill_doc([make_simple(damage_type=damage_type)]), difficulty_tier=HIGH_TIER, lineage_depth=HIGH_DEPTH
    )
    untyped = validator.validate(make_skill_doc([make_simple()]), difficulty_tier=HIGH_TIER, lineage_depth=HIGH_DEPTH)

    assert typed.accepted is not None
    assert untyped.accepted is not None
    assert isinstance(effect := typed.accepted.effects[0], SimpleEffect)
    assert effect.damage_type == damage_type
    assert typed.power_total == pytest.approx(untyped.power_total + budget.RIDER_SURCHARGE)
    assert typed.scaled_by == untyped.scaled_by == 1.0


@pytest.fixture(params=["typed_effects_off", "typed_effects_on"])
def either_setting(request: pytest.FixtureRequest) -> bool:
    """Both states of ``ISEKAI_TYPED_EFFECTS``: the disabled-type rejection is independent of it (Q-A)."""
    request.getfixturevalue(request.param)
    return bool(request.param == "typed_effects_on")


@pytest.fixture(params=["shape_effects_off", "shape_effects_on"])
def either_shape_setting(request: pytest.FixtureRequest) -> bool:
    """Both states of ``ISEKAI_SHAPE_EFFECTS``: the validator never reads it (RFC 0012 A7).

    Varies the shape setting only (the typed one stays at its autouse off), so
    it is a sibling of ``either_setting``, not a duplicate of it.
    """
    request.getfixturevalue(request.param)
    return bool(request.param == "shape_effects_on")


@pytest.mark.usefixtures("either_setting")
class TestDisabledDamageTypes:
    """RFC 0012 A3: ``dark`` and ``light`` are contract-valid and never granted while disabled."""

    @pytest.mark.parametrize("damage_type", ["dark", "light"])
    def test_a_disabled_type_is_rejected_with_its_own_code(self, damage_type: str) -> None:
        document = make_skill_doc([make_simple(), make_simple(damage_type=damage_type)])

        result = validator.validate(document, difficulty_tier=HIGH_TIER, lineage_depth=HIGH_DEPTH)

        assert result.accepted is None
        assert [(error.code, error.path) for error in result.errors] == [
            (validator.DAMAGE_TYPE_DISABLED, "effects.1.damage_type")
        ]
        assert result.scaled_by == 1.0
        assert result.power_total == 0.0
        Skill.model_validate(document)

    def test_two_disabled_effects_give_one_error_each(self) -> None:
        document = make_skill_doc([make_simple(damage_type="dark"), make_simple(damage_type="light")])

        result = validator.validate(document, difficulty_tier=HIGH_TIER, lineage_depth=HIGH_DEPTH)

        assert [(error.code, error.path) for error in result.errors] == [
            ("damage_type_disabled", "effects.0.damage_type"),
            ("damage_type_disabled", "effects.1.damage_type"),
        ]

    @pytest.mark.parametrize("damage_type", ["heat", "chill", "shock"])
    def test_an_enabled_type_is_accepted(self, damage_type: str) -> None:
        result = validator.validate(
            make_skill_doc([make_simple(damage_type=damage_type)]), difficulty_tier=HIGH_TIER, lineage_depth=HIGH_DEPTH
        )

        assert result.accepted is not None

    def test_an_over_budget_typed_skill_scales_and_keeps_its_type(self) -> None:
        document = make_skill_doc(
            [
                make_simple(target="verb.strike.power", op="mul", value=2.4, damage_type="heat"),
                make_simple(target="verb.persuade.power", op="mul", value=2.4),
            ]
        )

        result = validator.validate(document, difficulty_tier=0, lineage_depth=0)

        assert result.accepted is not None
        assert result.scaled_by < 1.0
        assert isinstance(effect := result.accepted.effects[0], SimpleEffect)
        assert effect.damage_type == "heat"
        assert effect.value < 2.4

    def test_a_forbidden_op_is_reported_before_a_disabled_type(self) -> None:
        document = make_skill_doc([make_simple(op="set", value=40.0, damage_type="dark")])

        result = validator.validate(document, difficulty_tier=HIGH_TIER, lineage_depth=HIGH_DEPTH)

        assert [error.code for error in result.errors] == ["forbidden_op"]

    def test_a_disabled_type_is_reported_before_a_clamp(self) -> None:
        document = make_skill_doc([make_simple(op="add", value=99.0, damage_type="light")])

        result = validator.validate(document, difficulty_tier=HIGH_TIER, lineage_depth=HIGH_DEPTH)

        assert [error.code for error in result.errors] == ["damage_type_disabled"]

    def test_enabling_a_reserved_type_is_one_constant(self, monkeypatch: pytest.MonkeyPatch) -> None:
        """The validator reads ``common.DISABLED_DAMAGE_TYPES`` at call time."""
        monkeypatch.setattr(common, "DISABLED_DAMAGE_TYPES", frozenset())

        result = validator.validate(
            make_skill_doc([make_simple(damage_type="dark")]), difficulty_tier=HIGH_TIER, lineage_depth=HIGH_DEPTH
        )

        assert result.accepted is not None

    def test_the_simple_effect_message_is_unchanged(self) -> None:
        result = validator.validate(
            make_skill_doc([make_simple(damage_type="dark")]), difficulty_tier=HIGH_TIER, lineage_depth=HIGH_DEPTH
        )

        assert [error.message for error in result.errors] == [
            "damage_type 'dark' is not granted yet (verb.strike.power)"
        ]


@pytest.mark.usefixtures("either_shape_setting")
class TestShapeValidation:
    """RFC 0012 A7: a shape is judged by its clamps and its price, whichever way the setting is."""

    @pytest.mark.parametrize(
        ("name", "damage_type"),
        [("16_shape_dark_reserved.json", "dark"), ("17_shape_light_reserved.json", "light")],
    )
    def test_a_reserved_shape_is_refused_as_a_disabled_type(self, name: str, damage_type: str) -> None:
        shape = ShapeEffect.model_validate(_fixture("effect", "valid", name))

        result = validator.validate(make_skill_doc([shape]), difficulty_tier=HIGH_TIER, lineage_depth=HIGH_DEPTH)

        assert result.accepted is None
        assert [(error.code, error.path) for error in result.errors] == [
            (validator.DAMAGE_TYPE_DISABLED, "effects.0.damage_type")
        ]
        assert result.scaled_by == 1.0
        assert result.power_total == 0.0

    @pytest.mark.parametrize("damage_type", ["dark", "light"])
    def test_the_reserved_shape_message_names_the_verb_not_model_text(self, damage_type: str) -> None:
        document = make_skill_doc([make_simple(), make_shape(damage_type=damage_type)])

        result = validator.validate(document, difficulty_tier=HIGH_TIER, lineage_depth=HIGH_DEPTH)

        assert [(error.code, error.path, error.message) for error in result.errors] == [
            (
                validator.DAMAGE_TYPE_DISABLED,
                "effects.1.damage_type",
                f"damage_type {damage_type!r} is not granted yet (shape on strike)",
            )
        ]

    @pytest.mark.parametrize(
        "overrides",
        [{}, SHAPE_AT_CLAMP_MIN, {"damage_type": "shock", "verb": "soothe"}],
        ids=["defaults", "min", "shock"],
    )
    def test_a_shape_inside_its_clamps_is_accepted(self, overrides: dict[str, Any]) -> None:
        document = make_skill_doc([make_shape(**overrides)])
        assert contract_validate.check_document("skill", document).pydantic_valid

        result = validator.validate(document, difficulty_tier=0, lineage_depth=0)

        assert result.accepted is not None
        assert result.errors == []
        assert result.scaled_by == 1.0
        assert result.accepted.effects == [make_shape(**overrides)]
        assert math.isfinite(result.power_total)

    @pytest.mark.parametrize(
        ("overrides", "code"),
        [
            ({"radius": 13}, SHAPE_RADIUS_OUTSIDE_RANGE),
            ({"intensity": 101}, SHAPE_INTENSITY_OUTSIDE_SCALE),
            ({"duration_ticks": 14001}, SHAPE_DURATION_OUTSIDE_RANGE),
            ({"radius": 7}, "clamp"),
            ({"intensity": 61}, "clamp"),
            ({"duration_ticks": 7001}, "clamp"),
        ],
        ids=[
            "radius-contract",
            "intensity-contract",
            "duration-contract",
            "radius-clamp",
            "intensity-clamp",
            "duration-clamp",
        ],
    )
    def test_past_the_contract_bound_is_s4s_code_and_between_is_a_clamp(
        self, overrides: dict[str, int], code: str
    ) -> None:
        document = make_skill_doc([make_shape()])
        document["effects"][0].update(overrides)

        result = validator.validate(document, difficulty_tier=HIGH_TIER, lineage_depth=HIGH_DEPTH)

        assert result.accepted is None
        assert [error.code for error in result.errors] == [code]

    def test_an_over_budget_shape_is_accepted_and_scaled(self) -> None:
        document = make_skill_doc([make_shape(**SHAPE_AT_CLAMP_MAX)])

        result = validator.validate(document, difficulty_tier=0, lineage_depth=0)

        assert result.accepted is not None
        assert 0.0 < result.scaled_by < 1.0
        assert result.power_total <= budget.compute_budget(0, 0)
        assert isinstance(scaled := result.accepted.effects[0], ShapeEffect)
        assert clamps.violation(scaled) is None
        assert scaled.radius <= SHAPE_AT_CLAMP_MAX["radius"]

    def test_enabling_the_reserved_types_accepts_a_reserved_shape(self, monkeypatch: pytest.MonkeyPatch) -> None:
        monkeypatch.setattr(common, "DISABLED_DAMAGE_TYPES", frozenset())

        result = validator.validate(
            make_skill_doc([make_shape(damage_type="dark")]), difficulty_tier=HIGH_TIER, lineage_depth=HIGH_DEPTH
        )

        assert result.accepted is not None

    def test_a_forbidden_op_is_reported_before_a_reserved_shape(self) -> None:
        document = make_skill_doc([make_simple(op="set", value=40.0), make_shape(damage_type="dark")])

        result = validator.validate(document, difficulty_tier=HIGH_TIER, lineage_depth=HIGH_DEPTH)

        assert [error.code for error in result.errors] == ["forbidden_op"]

    def test_a_reserved_shape_is_reported_before_a_clamp(self) -> None:
        document = make_skill_doc([make_shape(damage_type="light", radius=7)])

        result = validator.validate(document, difficulty_tier=HIGH_TIER, lineage_depth=HIGH_DEPTH)

        assert [error.code for error in result.errors] == [validator.DAMAGE_TYPE_DISABLED]


def _skill_with_when(when: dict[str, Any], *, aura: bool = False) -> dict[str, Any]:
    document = make_skill_doc([make_aura() if aura else make_simple()])
    document["effects"][0]["when"] = when
    return document


CONDITION_CODE_CASES: list[tuple[str, dict[str, Any]]] = [
    ("condition_unknown_field", {"field": "mood", "op": "eq", "value": "angry"}),
    ("condition_unknown_field", {"field": "attr.dex", "op": "ge", "value": 3}),
    ("condition_value_type", {"field": "hp_pct", "op": "lt", "value": "low"}),
    ("condition_value_type", {"field": "target_kind", "op": "lt", "value": "hostile"}),
    ("condition_pct_threshold", {"field": "hp_pct", "op": "ge", "value": 0.5}),
    ("condition_resolution_field_in_when", {"field": "social_break", "op": "eq", "value": "yield"}),
    ("condition_resolution_field_in_when", {"field": "red", "op": "ne", "value": None}),
    ("condition_resolution_field_in_when", {"field": "infused_type", "op": "eq", "value": "heat"}),
    ("condition_resolution_field_in_when", {"field": "streak", "op": "ge", "value": 1}),
    ("condition_resolution_field_in_when", {"field": "met_by", "op": "eq", "value": "counter"}),
    ("condition_resolution_field_in_when", {"field": "pressure", "op": "ge", "value": 1.2}),
    ("condition_resolution_field_in_when", {"field": "opening", "op": "eq", "value": True}),
]


@pytest.mark.parametrize("aura", [False, True], ids=["simple", "aura"])
@pytest.mark.parametrize("case", CONDITION_CODE_CASES, ids=lambda case: f"{case[0]}-{case[1]['field']}")
def test_a_bad_condition_has_its_own_code_reported_once(case: tuple[str, dict[str, Any]], aura: bool) -> None:
    """RFC 0012 S3: the plain effect union reports a bad ``when`` once per member; it is named once."""
    code, when = case

    for nested in (when, {"all": [{"field": "hp_pct", "op": "lt", "value": 50}, {"not": when}]}):
        result = validator.validate(
            _skill_with_when(nested, aura=aura), difficulty_tier=HIGH_TIER, lineage_depth=HIGH_DEPTH
        )

        assert result.accepted is None
        assert [error.code for error in result.errors] == [code]
        (error,) = result.errors
        assert error.path.startswith("effects.0.when")
        assert "mood" not in error.message
        assert "low" not in error.message


def test_the_normalised_path_drops_union_members_and_validator_segments() -> None:
    result = validator.validate(
        _skill_with_when({"not": {"field": "mood", "op": "eq", "value": 1}}),
        difficulty_tier=HIGH_TIER,
        lineage_depth=HIGH_DEPTH,
    )

    assert [error.path for error in result.errors] == ["effects.0.when.not"]


def test_a_condition_error_hides_the_other_schema_errors_on_the_same_skill() -> None:
    """Documented choice: the reply is refused and never retried either way (D-SCHEMA); the cause survives."""
    document = _skill_with_when({"field": "mood", "op": "eq", "value": 1})
    del document["trigger"]

    result = validator.validate(document, difficulty_tier=HIGH_TIER, lineage_depth=HIGH_DEPTH)

    assert {error.code for error in result.errors} == {"condition_unknown_field"}


@pytest.mark.parametrize("builder", [make_chain, make_convert], ids=["chain", "convert"])
def test_a_chain_or_convert_error_keeps_the_schema_code(builder: Callable[[], Effect]) -> None:
    document = make_skill_doc([builder()])
    document["effects"][0]["window_turns" if builder is make_chain else "ratio"] = "soon"

    result = validator.validate(document, difficulty_tier=HIGH_TIER, lineage_depth=HIGH_DEPTH)

    assert result.accepted is None
    assert {error.code for error in result.errors} == {"schema"}


@pytest.mark.parametrize(
    "when",
    [
        {"field": "terrain", "op": "eq", "value": "heat"},
        {"field": "last_damage_type", "op": "in", "value": ["chill", "shock"]},
        {"field": "opponents_in_reach", "op": "lt", "value": 2},
    ],
    ids=lambda when: when["field"],
)
def test_a_world_field_when_is_accepted_and_priced_at_full(when: dict[str, Any]) -> None:
    """D-NET (ARCHITECTURE.md): the sim models no world field, so A5 prices it at full.

    Asserting the hold-back first means exposing the fields (#725) forces this
    test to be revisited.
    """
    assert when["field"] in UNEXPOSED_CONDITION_FIELDS
    world = validator.validate(_skill_with_when(when), difficulty_tier=HIGH_TIER, lineage_depth=HIGH_DEPTH)
    twin = validator.validate(make_skill_doc([make_simple()]), difficulty_tier=HIGH_TIER, lineage_depth=HIGH_DEPTH)

    assert world.accepted is not None
    assert twin.accepted is not None
    assert world.errors == []
    assert world.power_total == twin.power_total
    assert world.power_total == budget.normalize_effect(make_simple())


LOW_HP_ROUND = make_round_context(hp_pct=30.0)
FRESH_ROUND = make_round_context()
HP_LOW_WHEN = {"field": "hp_pct", "op": "lt", "value": 40}


@pytest.mark.parametrize(
    ("history", "factor"),
    [
        ({LOW_HP_ROUND: 1, FRESH_ROUND: 1}, 0.5),
        ({LOW_HP_ROUND: 1, FRESH_ROUND: 9}, 0.25),
        ({FRESH_ROUND: 1}, 1.0),
    ],
    ids=["measured", "floored", "never-held"],
)
def test_a_modeled_when_is_priced_by_its_hold_fraction_at_the_validators_tier(
    monkeypatch: pytest.MonkeyPatch, history: dict[RoundContext, int], factor: float
) -> None:
    """``max(f, 0.25)`` of the twin for ``0 < f``; the whole twin for a condition no bot ever holds."""
    patch_history(monkeypatch, {}, by_tier={HIGH_TIER: {"dodge_strike": history}})
    conditional = validator.validate(
        _skill_with_when(HP_LOW_WHEN), difficulty_tier=HIGH_TIER, lineage_depth=HIGH_DEPTH
    )
    twin = validator.validate(make_skill_doc([make_simple()]), difficulty_tier=HIGH_TIER, lineage_depth=HIGH_DEPTH)

    assert conditional.accepted is not None
    assert twin.accepted is not None
    assert conditional.power_total == pytest.approx(twin.power_total * factor)


def test_the_validator_prices_at_its_own_difficulty_tier(monkeypatch: pytest.MonkeyPatch) -> None:
    asked: list[int | None] = []
    real = budget.resolve_budget

    def spy(effects: Sequence[Effect], allowance: float, *, tier: int | None) -> budget.BudgetResolution:
        asked.append(tier)
        return real(effects, allowance, tier=tier)

    monkeypatch.setattr(budget, "resolve_budget", spy)

    validator.validate(_skill_with_when(HP_LOW_WHEN), difficulty_tier=HIGH_TIER, lineage_depth=HIGH_DEPTH)

    assert asked == [HIGH_TIER]


SHAPE_CODE_CASES = [
    ("09_shape_radius_above_clamp.json", SHAPE_RADIUS_OUTSIDE_RANGE, "radius"),
    ("10_shape_radius_below_clamp.json", SHAPE_RADIUS_OUTSIDE_RANGE, "radius"),
    ("11_shape_intensity_above_scale.json", SHAPE_INTENSITY_OUTSIDE_SCALE, "intensity"),
    ("12_shape_intensity_zero.json", SHAPE_INTENSITY_OUTSIDE_SCALE, "intensity"),
    ("13_shape_duration_above_clamp.json", SHAPE_DURATION_OUTSIDE_RANGE, "duration_ticks"),
    ("14_shape_duration_below_clamp.json", SHAPE_DURATION_OUTSIDE_RANGE, "duration_ticks"),
]
SHAPE_OUT_OF_RANGE = {"radius": 100, "intensity": 0, "duration_ticks": 1}
"""Every shape bound broken at once, carried by a document of another form."""


def _skill_with_effect(effect: dict[str, Any]) -> dict[str, Any]:
    document = make_skill_doc()
    document["effects"] = [effect]
    return document


@pytest.mark.parametrize(("name", "code", "field"), SHAPE_CODE_CASES)
def test_a_shape_bound_broken_has_its_own_code_reported_once(name: str, code: str, field: str) -> None:
    """RFC 0012 proposal: the plain effect union reports the shape member's error once; it is named, at its key."""
    result = validator.validate(
        _skill_with_effect(_fixture("effect", "invalid", name)), difficulty_tier=HIGH_TIER, lineage_depth=HIGH_DEPTH
    )

    assert result.accepted is None
    assert [(error.code, error.path) for error in result.errors] == [(code, f"effects.0.{field}")]


def test_every_shape_error_type_is_a_code_the_validator_reports() -> None:
    assert {code for _name, code, _field in SHAPE_CODE_CASES} == SHAPE_ERROR_TYPES


def test_a_shape_with_an_unknown_type_keeps_the_schema_code() -> None:
    """The document carries ``form``, so it is not a simple effect's ``damage_type_outside_enum``."""
    result = validator.validate(
        _skill_with_effect(_fixture("effect", "invalid", "15_shape_unknown_damage_type.json")),
        difficulty_tier=HIGH_TIER,
        lineage_depth=HIGH_DEPTH,
    )

    assert result.accepted is None
    assert {error.code for error in result.errors} == {"schema"}


@pytest.mark.parametrize("builder", [make_aura, make_chain, make_convert], ids=["aura", "chain", "convert"])
def test_another_form_carrying_shape_keys_out_of_range_keeps_the_schema_code(builder: Callable[[], Effect]) -> None:
    """``aura_effect.radius`` shares a key name with a shape's; no shape code may surface for another form."""
    document = make_skill_doc([builder()])
    document["effects"][0].update(SHAPE_OUT_OF_RANGE)

    result = validator.validate(document, difficulty_tier=HIGH_TIER, lineage_depth=HIGH_DEPTH)

    assert result.accepted is None
    assert {error.code for error in result.errors} == {"schema"}


def test_a_shape_never_reaches_the_aura_branches() -> None:
    """An implicit aura tail would read a shape's missing ``disposition_delta`` or attach one."""
    shape = make_shape()

    assert clamps.violation(shape) is None
    scaled = budget.scale_toward_neutral(shape, 0.5)
    assert isinstance(scaled, ShapeEffect)
    assert "disposition_delta" not in scaled.model_dump()
    assert set(scaled.model_dump()) == set(shape.model_dump())
    assert not budget._crosses_neutral(shape)


REJECTION_CASES: list[tuple[str, dict[str, Any]]] = [
    ("schema", _fixture("skill", "invalid", "01_missing_trigger.json")),
    ("forbidden_op", make_skill_doc([make_simple(target="resource.hp.regen", op="set", value=12.5)])),
    (
        "budget_unreachable",
        make_skill_doc(
            [
                make_chain(**{"from": "dodge", "to": "strike"}, window_turns=3),
                make_chain(**{"from": "strike", "to": "block"}, window_turns=3),
                make_chain(**{"from": "block", "to": "parry"}, window_turns=3),
            ]
        ),
    ),
    ("clamp", make_skill_doc([make_simple(target="attr.dex", op="mul", value=1.02)])),
]


@pytest.mark.parametrize("case", REJECTION_CASES, ids=lambda case: case[0])
def test_rejection_is_logged_with_skill_doc(
    case: tuple[str, dict[str, Any]], caplog: pytest.LogCaptureFixture
) -> None:
    expected_code, document = case

    with caplog.at_level(logging.WARNING, logger=VALIDATOR_LOGGER):
        result = validator.validate(document, difficulty_tier=0, lineage_depth=0)

    assert result.accepted is None
    assert {error.code for error in result.errors} == {expected_code}

    records = [record for record in caplog.records if record.name == VALIDATOR_LOGGER]
    assert len(records) == 1
    assert records[0].__dict__["skill_doc"] == document
    assert len(records[0].__dict__["errors"]) == len(result.errors)


def test_acceptance_is_not_logged(caplog: pytest.LogCaptureFixture) -> None:
    with caplog.at_level(logging.WARNING, logger=VALIDATOR_LOGGER):
        result = validator.validate(make_skill_doc(), difficulty_tier=0, lineage_depth=0)

    assert result.accepted is not None
    assert [record for record in caplog.records if record.name == VALIDATOR_LOGGER] == []


def _at_cap_records(caplog: pytest.LogCaptureFixture) -> list[logging.LogRecord]:
    return [
        record
        for record in caplog.records
        if record.name == VALIDATOR_LOGGER and record.getMessage() == "skill_prose_at_cap"
    ]


def test_a_flavor_at_the_cap_is_accepted_and_logged_at_info(caplog: pytest.LogCaptureFixture) -> None:
    document = make_skill_doc(flavor="F" * SKILL_FLAVOR_MAX_LEN)

    with caplog.at_level(logging.INFO, logger=VALIDATOR_LOGGER):
        result = validator.validate(document, difficulty_tier=0, lineage_depth=0)

    assert result.accepted is not None
    assert len(result.accepted.flavor) == SKILL_FLAVOR_MAX_LEN
    records = [record for record in caplog.records if record.name == VALIDATOR_LOGGER]
    assert len(records) == 1
    assert records[0].getMessage() == "skill_prose_at_cap"
    assert records[0].levelno == logging.INFO
    assert records[0].__dict__["field"] == "flavor"
    assert records[0].__dict__["length"] == SKILL_FLAVOR_MAX_LEN
    assert records[0].__dict__["limit"] == SKILL_FLAVOR_MAX_LEN
    assert records[0].__dict__["skill_id"] == "skill:test"


def test_a_flavor_one_under_the_cap_logs_nothing_at_info(caplog: pytest.LogCaptureFixture) -> None:
    document = make_skill_doc(flavor="F" * (SKILL_FLAVOR_MAX_LEN - 1))

    with caplog.at_level(logging.INFO, logger=VALIDATOR_LOGGER):
        result = validator.validate(document, difficulty_tier=0, lineage_depth=0)

    assert result.accepted is not None
    assert [record for record in caplog.records if record.name == VALIDATOR_LOGGER] == []


def test_an_overlong_flavor_is_truncated_and_logs_its_full_length(caplog: pytest.LogCaptureFixture) -> None:
    document = make_skill_doc(flavor="F" * 300)

    with caplog.at_level(logging.INFO, logger=VALIDATOR_LOGGER):
        result = validator.validate(document, difficulty_tier=0, lineage_depth=0)

    assert result.accepted is not None
    assert len(result.accepted.flavor) == SKILL_FLAVOR_MAX_LEN
    records = _at_cap_records(caplog)
    assert len(records) == 1
    assert records[0].__dict__["field"] == "flavor"
    assert records[0].__dict__["length"] == 300
    assert records[0].__dict__["limit"] == SKILL_FLAVOR_MAX_LEN


def test_a_name_at_the_cap_logs_the_name_field(caplog: pytest.LogCaptureFixture) -> None:
    document = make_skill_doc(name="N" * SKILL_NAME_MAX_LEN)

    with caplog.at_level(logging.INFO, logger=VALIDATOR_LOGGER):
        result = validator.validate(document, difficulty_tier=0, lineage_depth=0)

    assert result.accepted is not None
    records = _at_cap_records(caplog)
    assert len(records) == 1
    assert records[0].__dict__["field"] == "name"
    assert records[0].__dict__["length"] == SKILL_NAME_MAX_LEN
    assert records[0].__dict__["limit"] == SKILL_NAME_MAX_LEN


def test_a_rejected_skill_with_a_flavor_at_the_cap_logs_both(caplog: pytest.LogCaptureFixture) -> None:
    document = make_skill_doc(
        [make_simple(target="attr.dex", op="mul", value=1.02)], flavor="F" * SKILL_FLAVOR_MAX_LEN
    )

    with caplog.at_level(logging.INFO, logger=VALIDATOR_LOGGER):
        result = validator.validate(document, difficulty_tier=0, lineage_depth=0)

    assert result.accepted is None
    records = [record for record in caplog.records if record.name == VALIDATOR_LOGGER]
    assert [(record.getMessage(), record.levelno) for record in records] == [
        ("skill_prose_at_cap", logging.INFO),
        ("skill_rejected", logging.WARNING),
    ]


def test_at_cap_acceptance_is_silent_at_warning(caplog: pytest.LogCaptureFixture) -> None:
    document = make_skill_doc(flavor="F" * SKILL_FLAVOR_MAX_LEN)

    with caplog.at_level(logging.WARNING, logger=VALIDATOR_LOGGER):
        result = validator.validate(document, difficulty_tier=0, lineage_depth=0)

    assert result.accepted is not None
    assert [record for record in caplog.records if record.name == VALIDATOR_LOGGER] == []


def test_default_acceptance_is_silent_at_info(caplog: pytest.LogCaptureFixture) -> None:
    with caplog.at_level(logging.INFO, logger=VALIDATOR_LOGGER):
        result = validator.validate(make_skill_doc(), difficulty_tier=0, lineage_depth=0)

    assert result.accepted is not None
    assert [record for record in caplog.records if record.name == VALIDATOR_LOGGER] == []
