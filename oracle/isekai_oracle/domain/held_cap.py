"""The held cap: how many skills a body may hold, a curve on the deepest floor (RFC 0017 S2).

Proposal D-HELDCAP, not yet in ARCHITECTURE.md. ``held_cap(deepest_floor)`` is
``HELD_CAP_BASE + ceil(max(0, deepest_floor - HELD_CAP_FLAT_FLOORS) /
HELD_CAP_STEP_FLOORS)``: three through floor 10, four on floors 11 to 20, one more
every ten floors after. Every number is a starting value, tuning, for the
operator's E1 report; none is a product ruling. It is integer-exact, so the
golden vectors in ``contract/fixtures/held_cap/`` are asserted for equality with
no tolerance.

What a body that fused holds at the floor-10 edge is the consumer's business, not
this curve's.

This is a deliberate twin of ``game/run/held_cap.gd`` (D-SPLIT). Both sides assert
the vectors, and a retune edits the vectors and both twins in one change.
``services.offer_service`` consumes it through ``domain.offer_mix`` (RFC 0017 A4);
A2 and B1 are still to come.
The word "slot" stays D-KEEP's and never names the held cap.

Pure, no I/O. Imported directly from this module, not re-exported.
"""

from __future__ import annotations

from typing import Final

HELD_CAP_BASE: Final[int] = 3
"""The cap through ``HELD_CAP_FLAT_FLOORS``. Starting value, tuning; a retune edits the vectors in the same change."""

HELD_CAP_FLAT_FLOORS: Final[int] = 10
"""Through this floor the cap is the base. Starting value, tuning; a retune edits the vectors in the same change."""

HELD_CAP_STEP_FLOORS: Final[int] = 10
"""Floors per extra held skill past the flat floors. Starting value, tuning; a retune edits the vectors too."""


def held_cap(deepest_floor: int) -> int:
    """Return the held cap at ``deepest_floor``, a floor of at least zero.

    Raises ``ValueError`` for a floor below zero, and for a ``bool`` (a subclass
    of ``int``, refused so ``True`` is never read as floor one).
    """
    if isinstance(deepest_floor, bool) or deepest_floor < 0:
        message = f"held_cap needs a deepest floor of at least 0, got {deepest_floor!r}"
        raise ValueError(message)
    over = max(0, deepest_floor - HELD_CAP_FLAT_FLOORS)
    return HELD_CAP_BASE + (over + HELD_CAP_STEP_FLOORS - 1) // HELD_CAP_STEP_FLOORS
