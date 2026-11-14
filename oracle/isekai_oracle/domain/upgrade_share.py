"""The upgrade share: what fraction of an offer's cards are upgrades (RFC 0017 S2).

Proposal D-HELDCAP, not yet in ARCHITECTURE.md. ``upgrade_share(held, cap)`` is
``held / cap``: linear in how full the body is, 0.0 with nothing held and exactly
1.0 at the cap (IEEE ``x / x``). A body over its cap saturates at exactly 1.0. The
linear shape is a starting value, tuning, for the operator's E1 report; it is not
a product ruling. It is never rounded to an integer, so
``domain.rounding.round_half_away_from_zero`` is not used.

"At least one upgrade when one is available" is a consumer rule, not part of this
curve. The golden vectors in ``contract/fixtures/upgrade_share/`` carry a
tolerance and a decimals count, as ``gap_curve`` does.

This is a deliberate twin of ``game/run/upgrade_share.gd`` (D-SPLIT). Both sides
assert the vectors, and a retune edits the vectors and both twins in one change.
Nothing consumes this function yet: RFC 0017 wires it in later (A2, B1, A4).
The word "slot" stays D-KEEP's.

Pure, no I/O. Imported directly from this module, not re-exported.
"""

from __future__ import annotations


def upgrade_share(held: int, cap: int) -> float:
    """Return the share of upgrade cards for a body holding ``held`` of ``cap``, in ``[0, 1]``.

    Raises ``ValueError`` for a ``held`` below zero or a ``cap`` below one, and
    for a ``bool`` in either place (a subclass of ``int``).
    """
    if isinstance(held, bool) or isinstance(cap, bool) or held < 0 or cap < 1:
        message = f"upgrade_share needs held >= 0 and cap >= 1, got held={held!r} cap={cap!r}"
        raise ValueError(message)
    if held > cap:
        return 1.0
    return held / cap
