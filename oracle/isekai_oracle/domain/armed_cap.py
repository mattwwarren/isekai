"""The armed cap: how many skills a body may have armed, a fixed curve on run level (RFC 0016 S1).

Proposal D-ARMCAP, not yet in ARCHITECTURE.md. ``armed_cap(level)`` is
``ARMED_CAP_BASE + floor((level - 1) / ARMED_CAP_STEP)``: two at level one, one
more every five levels. It is integer-exact, so the golden vectors in
``contract/fixtures/armed_cap/`` are asserted for equality with no tolerance.

This is a deliberate twin of ``game/run/armed_cap.gd`` (D-SPLIT). Both sides
assert the vectors, and a retune edits the vectors and both twins in one change.
Nothing consumes this function yet: RFC 0016 wires it in later (A1, B1, B2).
The word "slot" stays D-KEEP's and never names the armed count.

Pure, no I/O. Imported directly from this module, not re-exported.
"""

from __future__ import annotations

from typing import Final

ARMED_CAP_BASE: Final[int] = 2
"""The cap at level one. Starting value, tuning; a retune edits the vectors in the same change."""

ARMED_CAP_STEP: Final[int] = 5
"""Levels per extra armed skill. Starting value, tuning; a retune edits the vectors in the same change."""


def armed_cap(level: int) -> int:
    """Return the armed cap at ``level``, a run level of at least one.

    Raises ``ValueError`` for a level below one, and for a ``bool`` (a subclass
    of ``int``, refused so ``True`` is never read as level one).
    """
    if isinstance(level, bool) or level < 1:
        message = f"armed_cap needs a level of at least 1, got {level!r}"
        raise ValueError(message)
    return ARMED_CAP_BASE + (level - 1) // ARMED_CAP_STEP
