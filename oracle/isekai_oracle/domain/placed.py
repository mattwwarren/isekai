"""The placed attribute layer's math (RFC 0017 A3, proposal D-PLACED, not yet in ARCHITECTURE.md). Pure, no I/O.

A body's attributes grow from use (D-ATTR). The placed layer is the points a
player spends from its level-ups on top of that: one placed point is one unit
on the neutral scale, added after ``vitals.full_attribute_profile`` has put the
use-derived part there (``add_placed``), and the sum is clamped at the scale's
maximum.

A placement is refused when it would carry one attribute's layer past
``contract.link_placed.PLACED_CEILING`` (``over_ceiling``), or spend more than
the body's unspent points (``past_unspent``). The unspent balance is
body-wide: a life's award is ``POINTS_PER_LEVEL_UP`` per level-up up to the
highest ordinal the body has claimed in it, and every attribute's spending in
that life counts against it (``unspent_points``). The oracle trusts the
game's ``level_up_ordinal`` (D-AUTH: the game owns the run level).
``not_a_player`` and ``body_moved`` are the service's refusals, decided before
this module is asked.

A death decays the layer on all six attributes evenly (D-DEATH, operator
resolution R3): the proficiency amount it takes off a vital pool, converted
through the neutral scale's own slope above the baseline, so a placed point
drops as far as a ``con`` or ``lck`` above its baseline does from the same
death. The decay is never refunded to the unspent balance.
"""

from __future__ import annotations

from collections.abc import Mapping
from dataclasses import dataclass
from enum import StrEnum

from isekai_oracle.contract.floor import ATTRIBUTE_NEUTRAL, ATTRIBUTE_SCALE_MAX
from isekai_oracle.contract.link_placed import PLACED_CEILING
from isekai_oracle.domain.credit import PCT_SCALE
from isekai_oracle.domain.rounding import round_half_away_from_zero
from isekai_oracle.domain.vitals import UNTRAINED_PROFICIENCY

POINTS_PER_LEVEL_UP = 3
"""Points one level-up awards, an E1 placeholder (operator resolution R1; E1 sets the real number)."""

NEUTRAL_POINTS_PER_PROFICIENCY: float = (ATTRIBUTE_SCALE_MAX - ATTRIBUTE_NEUTRAL) / (PCT_SCALE - UNTRAINED_PROFICIENCY)
"""The neutral scale's slope above the untrained baseline (``vitals.attribute_on_neutral_scale``), about 0.509."""


class PlacementRefusal(StrEnum):
    """Why a placement changed nothing, as ``placement_refused`` logs it. Never sent on the wire."""

    OVER_CEILING = "over_ceiling"
    PAST_UNSPENT = "past_unspent"
    NOT_A_PLAYER = "not_a_player"
    BODY_MOVED = "body_moved"


@dataclass(frozen=True, slots=True)
class LayerState:
    """One attribute row of a body's layer: its points, this life's spending, and this life's ordinal high-water."""

    points: int
    life_spent: int
    life_ordinal: int


def unspent_points(layer: Mapping[str, LayerState], level_up_ordinal: int) -> int:
    """The body's unspent points in this life, once ``level_up_ordinal`` is claimed.

    Body-wide: the award reaches the highest ordinal over all six rows or the
    claimed one, whichever is higher, and every row's ``life_spent`` is spent
    against it. Points carried over a death are not this life's spending.
    """
    high_water = max((row.life_ordinal for row in layer.values()), default=0)
    awarded = POINTS_PER_LEVEL_UP * max(high_water, level_up_ordinal)
    return awarded - sum(row.life_spent for row in layer.values())


def refusal_for(
    layer: Mapping[str, LayerState], attribute: str, points: int, level_up_ordinal: int
) -> PlacementRefusal | None:
    """Why placing ``points`` on ``attribute`` would be refused, or ``None`` when it is accepted.

    The ceiling is checked first, against the attribute's own current layer;
    then the body-wide balance.
    """
    current = layer.get(attribute)
    held = 0 if current is None else current.points
    if held + points > PLACED_CEILING:
        return PlacementRefusal.OVER_CEILING
    if points > unspent_points(layer, level_up_ordinal):
        return PlacementRefusal.PAST_UNSPENT
    return None


def add_placed(profile: Mapping[str, float], placed: Mapping[str, int]) -> dict[str, float]:
    """``profile`` with each attribute's placed points added, clamped at ``ATTRIBUTE_SCALE_MAX``.

    An attribute absent from ``placed`` adds nothing, so an empty layer
    returns the profile unchanged.
    """
    return {
        attribute: min(ATTRIBUTE_SCALE_MAX, value + placed.get(attribute, 0)) for attribute, value in profile.items()
    }


def decay_placed(points: int, proficiency_decay: float) -> int:
    """The placed points a death takes off ``points``, given the proficiency it takes off a vital pool (R3).

    The amount through the neutral slope, rounded half away from zero (the
    game's ``roundi``), clamped to the points held. One formula for all six
    attributes.
    """
    return min(points, round_half_away_from_zero(proficiency_decay * NEUTRAL_POINTS_PER_PROFICIENCY))
