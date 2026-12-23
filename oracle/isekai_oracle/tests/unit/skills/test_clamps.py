"""Every legal target path carries a clamp, and ``set`` carries none (D-BUDGET, D-GEN)."""

from __future__ import annotations

from typing import cast

import pytest

from isekai_oracle.contract import common
from isekai_oracle.contract.common import WORLD_INTENSITY_MIN, WORLD_SCALE_MAX, EffectOp
from isekai_oracle.contract.effect import (
    SHAPE_DURATION_TICKS_MAX,
    SHAPE_DURATION_TICKS_MIN,
    SHAPE_RADIUS_MAX,
    SHAPE_RADIUS_MIN,
    Effect,
)
from isekai_oracle.skills import clamps, validator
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

VERB_PARAM_CASES: list[tuple[str, tuple[float, float], tuple[float, float]]] = [
    ("cost", (0.4, 1.5), (-15.0, 15.0)),
    ("range", (0.6, 2.0), (-40.0, 120.0)),
    ("cooldown_turns", (0.3, 1.5), (-1.0, 1.0)),
    ("power", (0.5, 2.5), (-8.0, 12.0)),
]

RESOURCE_STAT_CLAMP_BY_STAT: dict[str, tuple[tuple[float, float], tuple[float, float]]] = {
    "max": ((0.8, 1.6), (-20.0, 40.0)),
    "regen": ((0.5, 2.0), (-5.0, 10.0)),
}

RESOURCE_STAT_CASES: list[tuple[str, str]] = [
    (resource, stat) for resource, stats in common.RESOURCE_STATS_BY_RESOURCE.items() for stat in stats
]


def test_every_target_path_has_a_clamp() -> None:
    assert set(clamps.CLAMPS) == common.TARGET_PATHS


@pytest.mark.parametrize("verb", list(common.Verb), ids=lambda verb: verb.value)
@pytest.mark.parametrize("case", VERB_PARAM_CASES, ids=lambda case: case[0])
def test_verb_param_clamps(case: tuple[str, tuple[float, float], tuple[float, float]], verb: common.Verb) -> None:
    param, expected_mul, expected_add = case
    clamp = clamps.CLAMPS[f"verb.{verb}.{param}"]

    assert clamp.mul == expected_mul
    assert clamp.add == expected_add


@pytest.mark.parametrize("case", RESOURCE_STAT_CASES, ids=lambda case: f"{case[0]}.{case[1]}")
def test_resource_stat_clamps(case: tuple[str, str]) -> None:
    resource, stat = case
    expected_mul, expected_add = RESOURCE_STAT_CLAMP_BY_STAT[stat]
    clamp = clamps.CLAMPS[f"resource.{resource}.{stat}"]

    assert clamp.mul == expected_mul
    assert clamp.add == expected_add


def test_mana_has_no_regen_leg() -> None:
    """D-MANA: mana is restored by meditating, not by waiting, so no skill may move its regen."""
    assert "resource.mana.regen" not in common.TARGET_PATHS
    assert "resource.mana.regen" not in clamps.CLAMPS


def test_body_max_shares_the_mana_max_clamp() -> None:
    """RFC 0015 S1, R6: body reuses mana's max clamp; one line in RESOURCE_STATS_BY_RESOURCE."""
    assert clamps.CLAMPS["resource.body.max"] == clamps.CLAMPS["resource.mana.max"]
    assert clamps.CLAMPS["resource.body.max"].mul == (0.8, 1.6)
    assert clamps.CLAMPS["resource.body.max"].add == (-20, 40)


def test_body_has_no_regen_leg() -> None:
    """D-BODYFILL: the body's in-fight refill is a flat rate no skill modifies, so body has no regen target."""
    assert "resource.body.regen" not in common.TARGET_PATHS
    assert "resource.body.regen" not in clamps.CLAMPS


@pytest.mark.parametrize("attribute", common.ATTRIBUTES)
def test_attribute_clamps_forbid_mul(attribute: str) -> None:
    clamp = clamps.CLAMPS[f"attr.{attribute}"]

    assert clamp.mul is None
    assert clamp.add == (-5.0, 10.0)


@pytest.mark.parametrize("path", sorted(common.TARGET_PATHS))
def test_set_op_is_rejected_for_every_path(path: str) -> None:
    effect = make_simple(target=path, op="set", value=1.0)

    assert effect.op is EffectOp.SET
    assert clamps.allowed_range(path, effect.op) is None
    assert clamps.violation(effect) is not None


def test_unknown_target_path_has_no_allowed_range() -> None:
    assert clamps.allowed_range("verb.dodge.iframes", EffectOp.ADD) is None


def test_compositional_clamps_are_defined() -> None:
    assert clamps.CHAIN_WINDOW_TURNS_CLAMP == (1, 3)
    assert clamps.DURATION_TURNS_CLAMP == (1, 10)
    assert clamps.CONVERT_RATIO_CLAMP == (0.1, 0.75)
    assert clamps.AURA_RADIUS_CLAMP == (64.0, 320.0)
    assert clamps.AURA_DISPOSITION_DELTA_CLAMP == (-0.5, 0.5)


@pytest.mark.parametrize(
    "value",
    [0.4, 1.5],
    ids=["at-min", "at-max"],
)
def test_clamp_bounds_are_inclusive(value: float) -> None:
    assert clamps.violation(make_simple(target="verb.dodge.cost", op="mul", value=value)) is None


def test_value_outside_the_clamp_is_a_violation() -> None:
    assert clamps.violation(make_simple(target="verb.dodge.cost", op="mul", value=1.6)) is not None


@pytest.mark.parametrize(
    "value",
    [-1.0, 1.0],
    ids=["at-min", "at-max"],
)
def test_cooldown_turns_add_clamp_bounds_are_inclusive(value: float) -> None:
    assert clamps.violation(make_simple(target="verb.strike.cooldown_turns", op="add", value=value)) is None


def test_cooldown_turns_add_delta_below_the_lower_bound_is_a_violation() -> None:
    assert clamps.violation(make_simple(target="verb.strike.cooldown_turns", op="add", value=-1.1)) is not None


def test_cooldown_turns_add_delta_above_the_upper_bound_is_a_violation() -> None:
    assert clamps.violation(make_simple(target="verb.strike.cooldown_turns", op="add", value=1.1)) is not None


def test_mul_on_an_attribute_is_a_violation() -> None:
    assert clamps.violation(make_simple(target="attr.dex", op="mul", value=1.02)) is not None


@pytest.mark.parametrize(
    ("effect", "legal"),
    [
        (make_chain(window_turns=1), True),
        (make_chain(window_turns=3), True),
        # The contract refuses 0, so only an unvalidated copy can carry it.
        (make_chain().model_copy(update={"window_turns": 0}), False),
        (make_chain(window_turns=4), False),
        (make_chain(**{"from": "strike", "to": "strike"}), False),
        (make_chain(**{"from": "strike", "to": "dodge"}), False),
        (make_convert(ratio=0.35), True),
        (make_convert(ratio=0.05), False),
        (make_convert(ratio=0.9), False),
        (make_convert(**{"from": "hp", "to": "hp"}), False),
        (make_aura(radius=120.0, disposition_delta=0.2), True),
        (make_aura(radius=20.0), False),
        (make_aura(radius=400.0), False),
        (make_aura(disposition_delta=-12.0), False),
    ],
    ids=[
        "chain-legal-one-turn",
        "chain-legal-three-turns",
        "chain-window-too-short",
        "chain-window-too-long",
        "chain-same-verb",
        "chain-into-dodge",
        "convert-legal",
        "convert-ratio-too-small",
        "convert-ratio-too-large",
        "convert-same-pool",
        "aura-legal",
        "aura-radius-too-small",
        "aura-radius-too-large",
        "aura-disposition-too-large",
    ],
)
def test_compositional_effect_violations(effect: Effect, legal: bool) -> None:
    assert (clamps.violation(effect) is None) is legal


def test_a_four_turn_window_is_contract_legal_and_clamp_illegal() -> None:
    """RFC 0012 A6: the contract's minimum is 1 with no maximum; the oracle clamps to (1, 3)."""
    assert clamps.violation(make_chain(window_turns=4)) == "window_turns 4 is outside (1, 3)"


@pytest.mark.parametrize("turns", [1, 10], ids=["clamp-min", "clamp-max"])
def test_a_duration_inside_the_turn_clamp_has_no_violation(turns: int) -> None:
    assert clamps.violation(make_simple(duration={"turns": turns})) is None


@pytest.mark.parametrize("turns", [11, 100], ids=["one-past-clamp", "contract-max"])
def test_a_duration_past_the_turn_clamp_is_refused_naming_the_target(turns: int) -> None:
    """A contract-legal run longer than 10 turns is still refused: the clamp judges what a model wrote."""
    assert clamps.violation(make_simple(duration={"turns": turns})) == (
        f"duration turns {turns} on 'verb.strike.power' is outside (1, 10)"
    )


@pytest.mark.parametrize("duration", ["instant", "while"])
def test_an_untimed_duration_is_never_checked(duration: str) -> None:
    assert clamps.violation(make_simple(duration=duration)) is None


@pytest.mark.parametrize(
    "overrides",
    [{}, SHAPE_AT_CLAMP_MIN, SHAPE_AT_CLAMP_MAX],
    ids=["shape-defaults", "clamp-minimum", "clamp-maximum"],
)
def test_a_shape_inside_the_a7_clamps_has_no_violation(overrides: dict[str, int]) -> None:
    """RFC 0012 A7: the clamps are a subset of the contract bounds, inclusive at both ends."""
    assert clamps.violation(make_shape(**overrides)) is None


SHAPE_ONE_PAST_CLAMP: list[tuple[dict[str, int], str]] = [
    ({"radius": 7}, "shape radius 7 on 'strike' is outside (1, 6)"),
    ({"intensity": 61}, "shape intensity 61 on 'strike' is outside (1, 60)"),
    ({"duration_ticks": 7001}, "shape duration_ticks 7001 on 'strike' is outside (700, 7000)"),
]


@pytest.mark.parametrize("case", SHAPE_ONE_PAST_CLAMP, ids=["radius", "intensity", "duration"])
def test_a_shape_one_past_its_clamp_is_a_violation(case: tuple[dict[str, int], str]) -> None:
    """Inside the contract, outside the clamp: the message interpolates the closed-enum verb, never model text."""
    overrides, message = case
    shape = make_shape(**overrides)

    assert clamps.violation(shape) == message

    result = validator.validate(make_skill_doc([shape]), difficulty_tier=3, lineage_depth=4)

    assert result.accepted is None
    assert [(error.code, error.path, error.message) for error in result.errors] == [("clamp", "effects.0", message)]


def test_only_the_first_shape_violation_is_reported_in_radius_intensity_duration_order() -> None:
    every_field = make_shape(radius=7, intensity=61, duration_ticks=7001)
    intensity_and_duration = make_shape(intensity=61, duration_ticks=7001)

    assert clamps.violation(every_field) == "shape radius 7 on 'strike' is outside (1, 6)"
    assert clamps.violation(intensity_and_duration) == "shape intensity 61 on 'strike' is outside (1, 60)"


def test_the_shape_message_names_the_verb_it_rides() -> None:
    assert clamps.violation(make_shape(verb="soothe", radius=7)) == "shape radius 7 on 'soothe' is outside (1, 6)"


def test_the_a7_shape_clamps_lie_within_the_contract_bounds() -> None:
    """Invariant 1: a strict subset, with the lower bounds equal (so neutral is contract-legal)."""
    radius_low, radius_high = clamps.SHAPE_RADIUS_CLAMP
    intensity_low, intensity_high = clamps.SHAPE_INTENSITY_CLAMP
    duration_low, duration_high = clamps.SHAPE_DURATION_TICKS_CLAMP

    assert SHAPE_RADIUS_MIN <= radius_low <= radius_high <= SHAPE_RADIUS_MAX
    assert WORLD_INTENSITY_MIN <= intensity_low <= intensity_high <= WORLD_SCALE_MAX
    assert SHAPE_DURATION_TICKS_MIN <= duration_low <= duration_high <= SHAPE_DURATION_TICKS_MAX
    assert (radius_low, intensity_low, duration_low) == (
        SHAPE_RADIUS_MIN,
        WORLD_INTENSITY_MIN,
        SHAPE_DURATION_TICKS_MIN,
    )
    for bounds in (clamps.SHAPE_RADIUS_CLAMP, clamps.SHAPE_INTENSITY_CLAMP, clamps.SHAPE_DURATION_TICKS_CLAMP):
        assert all(type(bound) is int for bound in bounds)


def test_a_shape_adds_no_target_path_clamp() -> None:
    """A shape rides a verb; it adds no ``verb.shape.*`` target and no ``CLAMPS`` row."""
    assert not any(key.startswith("verb.shape.") for key in clamps.CLAMPS)
    assert set(clamps.CLAMPS) == common.TARGET_PATHS


def test_an_effect_outside_the_union_raises() -> None:
    """Each form is matched explicitly; nothing falls through to the aura check."""
    with pytest.raises(TypeError, match="unhandled effect form object"):
        clamps.violation(cast("Effect", object()))
