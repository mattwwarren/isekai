"""The gap curve: one probability for how far ahead one side is of another (RFC 0012 D-GAP, A1).

One curve serves perception, interaction and shaping, so the three never grow
three private ones. It is a function of the *difference* of two attributes and
of nothing else: it reads no stat block, takes no identity and is not wired
into ``fight.red_chance`` -- D-RED's odds are untouched.

This is a deliberate copy of the game's twin. D-SPLIT keeps the two runtimes
independent, so ``contract/fixtures/gap_curve/`` holds the golden vectors both
sides assert against, and retuning ``GAP_SCALE`` edits that directory in the
same change.

Consumers import from this module directly; it is not re-exported from
``balance`` because a function ``gap`` there would shadow this submodule.
"""

from __future__ import annotations

import math
from typing import Final

GAP_SCALE: Final[float] = 25.0
"""Attribute points per unit of the logistic's argument.

A 10-point lead gives 0.5987, neutral 50 against 0 or 100 gives 0.8808, and the
whole 0..100 span gives 0.9820. A placeholder in the spirit of
``fight.RED_FLOOR_LIFT_PER_POINT``: tuned at hardening -- a D-SPLIT parity
requirement, with the vectors in the same change (RFC 0012 D-GAP).
"""


def gap(actor: float, opposition: float) -> float:
    """How far ahead ``actor`` is of ``opposition``, in the open interval (0, 1).

    The logistic of ``(actor - opposition) / GAP_SCALE``: 0.5 when the two are
    equal, rising with the actor and falling with the opposition. Total over
    finite reals and never clamped; a non-finite attribute raises
    ``ValueError`` rather than returning a number nobody can defend.

    Exact, not merely close: ``gap(a, a) == 0.5`` and ``gap(a, b) + gap(b, a)
    == 1.0``. Both orderings see the same ``favoured`` value in [0.5, 1], since
    ``a - b`` and ``b - a`` are exact negations and only ``abs`` of the lead
    reaches ``exp``, whose argument is never positive so it cannot overflow.
    The losing side is ``1.0 - favoured``, exact for a value in [0.5, 1]
    (Sterbenz).

    Past about 36 scales of lead (|lead| / ``GAP_SCALE``) the float saturates to
    exactly 0.0 or 1.0; the interval is open to float resolution only.
    """
    if not (math.isfinite(actor) and math.isfinite(opposition)):
        message = f"gap needs finite attributes, got actor={actor!r} opposition={opposition!r}"
        raise ValueError(message)
    lead = actor - opposition
    favoured = 1.0 / (1.0 + math.exp(-abs(lead) / GAP_SCALE))
    return favoured if lead > 0 else 1.0 - favoured
