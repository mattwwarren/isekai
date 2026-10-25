"""Rounding that agrees with the game's (D-SPLIT). Pure, no I/O.

Both runtimes derive some integers independently from the same float: the
hostile depth curves in ``floors/curves.py`` and the displayed proficiency
percent the link push rule compares (#784). Each must round the way Godot's
``roundi`` does, or the two sides disagree on an exact half.
"""

from __future__ import annotations

import math


def round_half_away_from_zero(value: float) -> int:
    """Round ``value`` the way Godot's ``roundi`` does, not the way Python's ``round`` does.

    Python rounds a tie to even, Godot rounds it away from zero, and both
    runtimes derive these figures independently (D-SPLIT). Floors 5, 9 and 13
    land exactly on a half, so the builtin would put a hostile's strike one
    point below the game's for the same floor. The displayed proficiency
    percent uses it too (#784): the oracle pushes a skill's proficiency when
    this figure changes, and ``contract/fixtures/proficiency_percent/01_vectors.json``
    holds it equal to the game's ``roundi``. Only correct over the
    non-negative domain both have.
    """
    return math.floor(value + 0.5)
