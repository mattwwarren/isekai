"""Scale a granted skill's effects by how well its owner actually knows it (A6).

A skill's stored document is what the model authored and the budget resolved --
its full strength. What the player expresses is that document seen through
their proficiency, and this is the one function that makes that reduction.

The arithmetic is ``budget.scale_toward_neutral`` at a fixed factor rather than
a second per-form implementation. That reuse is what makes the result
clamp-safe without a re-check: neutral is the least powerful legal value for
every form, so a factor inside ``[0, 1]`` cannot walk a value out of its range.
A shape's neutral is its clamps' lower bounds, ``(1, 1, 700)`` (RFC 0012 A7).

Nothing calls this yet. Applying it is Godot's job under D-SPLIT, and the route
the scaled effects take to get there is a later ticket; the function and its
tests land here because the math is the oracle's to own.
"""

from __future__ import annotations

from collections.abc import Sequence

from isekai_oracle.contract.effect import Effect
from isekai_oracle.domain.skill_progress import effect_scale_for_proficiency
from isekai_oracle.skills import budget


def scale_by_proficiency(effects: Sequence[Effect], proficiency: float) -> list[Effect]:
    """``effects`` as a skill at ``proficiency`` expresses them, weakest at zero."""
    factor = effect_scale_for_proficiency(proficiency)
    return [budget.scale_toward_neutral(effect, factor) for effect in effects]
