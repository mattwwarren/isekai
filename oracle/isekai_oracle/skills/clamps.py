"""The legal range for every value a generated skill may write (D-BUDGET, D-GEN).

``set`` is rejected for every target path in v0, so this table only carries
``mul``/``add`` ranges. The compositional effects have no target path, so each
is bounded by its own constant instead, alongside the structural constraints
that keep a chain or a convert meaningful. A shape (RFC 0012 A7) rides a verb
rather than a target, adds no ``CLAMPS`` row, and is bounded by three integer
constants inside the contract's own shape bounds. A chain's window and a simple
effect's timed duration are whole turns (RFC 0012 A6), each bounded by its own
integer constant inside the contract's bound.
"""

from __future__ import annotations

from dataclasses import dataclass

from isekai_oracle.contract.common import (
    ATTRIBUTES,
    RESOURCE_STATS_BY_RESOURCE,
    VERB_PARAMS,
    DurationTurns,
    EffectOp,
    Verb,
)
from isekai_oracle.contract.effect import AuraEffect, ChainEffect, ConvertEffect, Effect, ShapeEffect, SimpleEffect

Range = tuple[float, float]


@dataclass(frozen=True)
class Clamp:
    """The legal range per operator; ``mul is None`` means multiplying that path is forbidden."""

    mul: Range | None
    add: Range


_VERB_PARAM_CLAMPS: dict[str, Clamp] = {
    "cost": Clamp(mul=(0.4, 1.5), add=(-15.0, 15.0)),
    "range": Clamp(mul=(0.6, 2.0), add=(-40.0, 120.0)),
    "cooldown_turns": Clamp(mul=(0.3, 1.5), add=(-1.0, 1.0)),
    "power": Clamp(mul=(0.5, 2.5), add=(-8.0, 12.0)),
}

_RESOURCE_STAT_CLAMPS: dict[str, Clamp] = {
    "max": Clamp(mul=(0.8, 1.6), add=(-20.0, 40.0)),
    "regen": Clamp(mul=(0.5, 2.0), add=(-5.0, 10.0)),
}

# Attributes are the character, not a knob: they may be nudged, never multiplied.
_ATTR_CLAMP = Clamp(mul=None, add=(-5.0, 10.0))

CLAMPS: dict[str, Clamp] = {
    **{f"verb.{verb}.{param}": _VERB_PARAM_CLAMPS[param] for verb in Verb for param in VERB_PARAMS},
    **{
        f"resource.{resource}.{stat}": _RESOURCE_STAT_CLAMPS[stat]
        for resource, stats in RESOURCE_STATS_BY_RESOURCE.items()
        for stat in stats
    },
    **{f"attr.{attribute}": _ATTR_CLAMP for attribute in ATTRIBUTES},
}

# A chain's window and a timed duration, in whole turns of the acting body's own
# (RFC 0012 A6). The window is the old (100, 1500) ms bound at 700 ms to the
# turn; the duration bound is new and sits well inside the contract's 1..100, so
# a contract-legal 100-turn run from a model is still refused. Tuning proposals,
# not standing values (RFC 0012 proposal D-TICKS, not yet in ARCHITECTURE.md).
CHAIN_WINDOW_TURNS_CLAMP: tuple[int, int] = (1, 3)
DURATION_TURNS_CLAMP: tuple[int, int] = (1, 10)
CONVERT_RATIO_CLAMP: Range = (0.1, 0.75)
# Pixels, matching the game's world units.
AURA_RADIUS_CLAMP: Range = (64.0, 320.0)
AURA_DISPOSITION_DELTA_CLAMP: Range = (-0.5, 0.5)
# A shape's three magnitudes (RFC 0012 A7): a strict subset of the contract's
# bounds (radius 1..12 tiles, intensity 1..100, duration 700..14000 ticks) with
# the same lower bounds, so the shape's neutral is contract-legal. Integers,
# because the contract fields are strict integers. A tuning proposal, not a
# standing value (RFC 0012 proposal D-NET, not yet in ARCHITECTURE.md).
SHAPE_RADIUS_CLAMP: tuple[int, int] = (1, 6)
SHAPE_INTENSITY_CLAMP: tuple[int, int] = (1, 60)
SHAPE_DURATION_TICKS_CLAMP: tuple[int, int] = (700, 7000)


def allowed_range(target: str, op: EffectOp) -> Range | None:
    """The legal value range for ``op`` on ``target``, or ``None`` if that pairing is forbidden."""
    clamp = CLAMPS.get(target)
    if clamp is None or op is EffectOp.SET:
        return None
    return clamp.mul if op is EffectOp.MUL else clamp.add


def violation(effect: Effect) -> str | None:
    """Why the effect is out of balance range, or ``None`` if it is legal."""
    if isinstance(effect, SimpleEffect):
        return _simple_violation(effect)
    if isinstance(effect, ChainEffect):
        return _chain_violation(effect)
    if isinstance(effect, ConvertEffect):
        return _convert_violation(effect)
    if isinstance(effect, ShapeEffect):
        return _shape_violation(effect)
    if isinstance(effect, AuraEffect):
        return _aura_violation(effect)
    msg = f"unhandled effect form {type(effect).__name__}"
    raise TypeError(msg)


def _in_range(value: float, bounds: tuple[float, float]) -> bool:
    low, high = bounds
    return low <= value <= high


def _simple_violation(effect: SimpleEffect) -> str | None:
    bounds = allowed_range(effect.target, effect.op)
    if bounds is None:
        return f"op {effect.op.value!r} is not allowed on {effect.target!r}"
    if not _in_range(effect.value, bounds):
        return f"{effect.op.value} {effect.value} on {effect.target!r} is outside {bounds}"
    if isinstance(effect.duration, DurationTurns) and not _in_range(effect.duration.turns, DURATION_TURNS_CLAMP):
        return f"duration turns {effect.duration.turns} on {effect.target!r} is outside {DURATION_TURNS_CLAMP}"
    return None


def _chain_violation(effect: ChainEffect) -> str | None:
    if effect.from_ is effect.to:
        return "a chain must link two different verbs"
    if effect.to is Verb.DODGE:
        return "a chain may not open into dodge"
    if not _in_range(effect.window_turns, CHAIN_WINDOW_TURNS_CLAMP):
        return f"window_turns {effect.window_turns} is outside {CHAIN_WINDOW_TURNS_CLAMP}"
    return None


def _convert_violation(effect: ConvertEffect) -> str | None:
    if effect.from_ == effect.to:
        return "a convert must move between two different pools"
    if not _in_range(effect.ratio, CONVERT_RATIO_CLAMP):
        return f"ratio {effect.ratio} is outside {CONVERT_RATIO_CLAMP}"
    return None


def _shape_violation(effect: ShapeEffect) -> str | None:
    """The first of radius, intensity and duration outside its A7 clamp (RFC 0012 A7).

    A shape has no target, so the message names the verb it rides, a closed
    ``Verb`` member, where a simple effect's names its target: nothing
    model-authored reaches the text, which lands in ``invention_job.error``.
    A value past the contract's own bound never reaches here; S4's coded
    error refuses it first.
    """
    verb = effect.verb.value
    if not _in_range(effect.radius, SHAPE_RADIUS_CLAMP):
        return f"shape radius {effect.radius} on {verb!r} is outside {SHAPE_RADIUS_CLAMP}"
    if not _in_range(effect.intensity, SHAPE_INTENSITY_CLAMP):
        return f"shape intensity {effect.intensity} on {verb!r} is outside {SHAPE_INTENSITY_CLAMP}"
    if not _in_range(effect.duration_ticks, SHAPE_DURATION_TICKS_CLAMP):
        return f"shape duration_ticks {effect.duration_ticks} on {verb!r} is outside {SHAPE_DURATION_TICKS_CLAMP}"
    return None


def _aura_violation(effect: AuraEffect) -> str | None:
    if not _in_range(effect.radius, AURA_RADIUS_CLAMP):
        return f"radius {effect.radius} is outside {AURA_RADIUS_CLAMP}"
    if not _in_range(effect.disposition_delta, AURA_DISPOSITION_DELTA_CLAMP):
        return f"disposition_delta {effect.disposition_delta} is outside {AURA_DISPOSITION_DELTA_CLAMP}"
    return None
