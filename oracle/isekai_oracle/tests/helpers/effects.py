"""Builders for contract ``Effect``/``Skill`` documents in tests.

Every required field carries a valid default so a test names only the fields it
cares about. Overrides are merged as raw values and validated by Pydantic, so a
bad override fails the same way a bad wire document would.

``opposed_arena`` is the one builder for a sim arena whose strike reads the
opposition (RFC 0013 A2): a body's ``str`` against an enemy's ``con``.
"""

from __future__ import annotations

from collections.abc import Mapping, Sequence
from typing import Any

from isekai_oracle.balance import stats
from isekai_oracle.contract.common import ATTRIBUTES, WORLD_SCALE_MAX, DamageType, EffectForm, EffectOp
from isekai_oracle.contract.effect import (
    SHAPE_DURATION_TICKS_MAX,
    SHAPE_RADIUS_MAX,
    AuraEffect,
    ChainEffect,
    ConvertEffect,
    Effect,
    ShapeEffect,
    SimpleEffect,
)
from isekai_oracle.contract.skill import Skill
from isekai_oracle.skills import clamps

SIMPLE_DEFAULTS: dict[str, Any] = {
    "target": "verb.strike.power",
    "op": EffectOp.MUL,
    "value": 1.2,
    "when": None,
    "duration": "instant",
}

CHAIN_DEFAULTS: dict[str, Any] = {
    "form": EffectForm.CHAIN,
    "from": "dodge",
    "to": "strike",
    "window_turns": 1,
}

CONVERT_DEFAULTS: dict[str, Any] = {
    "form": EffectForm.CONVERT,
    "from": "will",
    "to": "hp",
    "ratio": 0.35,
}

AURA_DEFAULTS: dict[str, Any] = {
    "form": EffectForm.AURA,
    "radius": 120.0,
    "disposition_delta": 0.2,
    "when": None,
}

SHAPE_DEFAULTS: dict[str, Any] = {
    "form": EffectForm.SHAPE,
    "verb": "strike",
    "damage_type": "heat",
    "radius": 3,
    "intensity": 40,
    "duration_ticks": 2100,
}
"""A shape inside every bound (RFC 0012 proposal); the invalid ``effect`` fixtures share this base.

It also sits inside the A7 clamps (``skills.clamps.SHAPE_*_CLAMP``), so it is
granted as written when its price fits.
"""

SHAPE_AT_CLAMP_MIN: dict[str, Any] = {
    "radius": clamps.SHAPE_RADIUS_CLAMP[0],
    "intensity": clamps.SHAPE_INTENSITY_CLAMP[0],
    "duration_ticks": clamps.SHAPE_DURATION_TICKS_CLAMP[0],
}
"""A shape's three magnitudes at the A7 clamps' lower bounds: its neutral (RFC 0012 A7)."""
SHAPE_AT_CLAMP_MAX: dict[str, Any] = {
    "radius": clamps.SHAPE_RADIUS_CLAMP[1],
    "intensity": clamps.SHAPE_INTENSITY_CLAMP[1],
    "duration_ticks": clamps.SHAPE_DURATION_TICKS_CLAMP[1],
}
"""A shape's three magnitudes at the A7 clamps' upper bounds: clamp-legal, and over tier 0's budget."""

SKILL_DEFAULTS: dict[str, Any] = {
    "id": "skill:test",
    "name": "Test Skill",
    "flavor": "A skill built for a test.",
    "lineage": [],
    "trigger": "motif:dodge-then-strike",
    "costs": {},
    "decay_class": "normal",
    "provenance": {
        "motif_id": "motif:dodge-then-strike",
        "event_ids": ["event:1"],
        "prompt_hash": "sha256:0000000000000000",
    },
    "proficiency": 0.0,
}


RESIST_HEAT_HALF: Mapping[DamageType, float] = {DamageType.HEAT: 0.5}
"""An enemy that takes half damage from a heat-typed strike (RFC 0012 A3)."""
RESIST_HEAT_STRONG: Mapping[DamageType, float] = {DamageType.HEAT: 0.75}
"""An enemy that takes a quarter of a heat-typed strike: the Monte Carlo table, wide enough not to flake."""
WEAK_TO_HEAT_HALF: Mapping[DamageType, float] = {DamageType.HEAT: -0.5}
"""An enemy that takes half again as much from a heat-typed strike."""
RESIST_CHILL_HALF: Mapping[DamageType, float] = {DamageType.CHILL: 0.5}
"""A table that names a type other than heat, so a heat-typed strike is unaffected by it."""

STR_ATTRIBUTE = ATTRIBUTES[1]
"""The contract's canonical name for strength, used by opposed-arena test builders."""
CON_ATTRIBUTE = ATTRIBUTES[4]
"""The contract's canonical name for constitution, used by opposed-arena test builders."""


def make_simple(**overrides: object) -> SimpleEffect:
    return SimpleEffect.model_validate(SIMPLE_DEFAULTS | overrides)


def typed_and_untyped(damage_type: str = "heat", **overrides: object) -> tuple[SimpleEffect, SimpleEffect]:
    """A typed simple effect and its untyped twin, equal in every other field (RFC 0012 A3)."""
    return make_simple(damage_type=damage_type, **overrides), make_simple(**overrides)


def opposed_arena(
    str_: float,
    con: float | None,
    effects: Sequence[Effect] | None = None,
    *,
    tier: int = 0,
    enemy_resist: Mapping[DamageType, float] | None = None,
) -> stats.Arena:
    """A fight of a body with ``str_`` against an enemy with ``con`` (RFC 0013 A2); ``con=None`` is no attribute block.

    Both blocks are the neutral six with the one attribute overridden, so the
    real opposition lookup runs over a whole body, built through
    ``stats.arena_for`` as a direct caller builds one.
    """
    return stats.arena_for(
        effects,
        tier,
        attributes={**stats.NEUTRAL_ATTRIBUTES, STR_ATTRIBUTE: str_},
        enemy_resist=enemy_resist,
        enemy_attributes=None if con is None else {**stats.NEUTRAL_ATTRIBUTES, CON_ATTRIBUTE: con},
    )


def make_chain(**overrides: object) -> ChainEffect:
    return ChainEffect.model_validate(CHAIN_DEFAULTS | overrides)


def make_convert(**overrides: object) -> ConvertEffect:
    return ConvertEffect.model_validate(CONVERT_DEFAULTS | overrides)


def make_aura(**overrides: object) -> AuraEffect:
    return AuraEffect.model_validate(AURA_DEFAULTS | overrides)


def make_shape(**overrides: object) -> ShapeEffect:
    return ShapeEffect.model_validate(SHAPE_DEFAULTS | overrides)


def bare_shape_price(shape: ShapeEffect) -> float:
    """The independent expected price for a shape's A7 product formula."""
    return (
        20.0
        * (shape.intensity / WORLD_SCALE_MAX)
        * (shape.radius / SHAPE_RADIUS_MAX) ** 2
        * (shape.duration_ticks / SHAPE_DURATION_TICKS_MAX)
        * 0.8
    )


OVER_BUDGET_EFFECTS: list[Effect] = [
    make_simple(target="verb.strike.power", op="mul", value=2.5),
    make_simple(target="verb.block.cost", op="add", value=-10.0),
    make_simple(target="verb.parry.power", op="add", value=8.0),
    make_simple(target="verb.dodge.cost", op="add", value=-8.0),
    make_simple(target="verb.sprint.power", op="mul", value=2.4),
    make_simple(target="verb.dodge.power", op="mul", value=2.4),
]
"""An effect set spending more than any fusion test budget allows (tier 3, depth 2 is 3.0), so scaling runs."""


def make_skill_doc(effects: Sequence[Effect] | None = None, **overrides: object) -> dict[str, Any]:
    """A raw skill document, shaped as it arrives off the wire."""
    chosen = list(effects) if effects is not None else [make_simple()]
    document: dict[str, Any] = {
        **SKILL_DEFAULTS,
        "effects": [effect.model_dump(by_alias=True, mode="json") for effect in chosen],
    }
    return document | overrides


def make_skill(effects: Sequence[Effect] | None = None, **overrides: object) -> Skill:
    return Skill.model_validate(make_skill_doc(effects, **overrides))
