"""Pins the deliberate joint calibration of ENEMY_BASE_POWER, DODGE_WINDOW_REFERENCE_MS,
and strike_hit_chance (operator-adjudicated on issue #12, not a port of any game/ constant).

If a future change to the fight model shifts these measured win rates outside the
tolerance below, that is a real calibration drift -- re-measure and re-adjudicate
before touching the tolerance or the expected values.
"""

from __future__ import annotations

import pytest

from isekai_oracle.balance import fight

SEED = 20260906
TRIALS = 1000
TOLERANCE = 0.03

EXPECTED_WIN_RATES = (0.967, 0.75, 0.436, 0.218)
"""Re-measured for RFC 0020 A2 (#1226): the enemy may dodge, block or counter a strike
that lands, at 0.05 each, and a dodge that resolves opens the next strike (it was 0.988,
0.841, 0.572, 0.276 before). Only tier 0 stayed within the tolerance.
``stats.ENEMY_BASE_POWER`` is not retuned, and the new values are not yet adjudicated by
the operator on #12.

Re-measured for #1258 (D-BODYFILL): every round now refills the body by one turn at
6 per second, so dodge_strike runs short of body far less often (it was 0.822, 0.603,
0.372, 0.167 before). Not yet re-adjudicated by the operator on #12.
``stats.ENEMY_BASE_POWER`` is not retuned.

Re-measured for #1171 (D-EXHAUST, as reworded by #1177): a landed enemy attack no
longer adds exhaustion, so the player's exhaustion climbs on failed red rolls alone (it
was 0.753, 0.59, 0.347, 0.178 before). Only tier 0 had left the tolerance; all four are
re-pinned from the one measurement so the tuple stays a single snapshot. Not yet
re-adjudicated by the operator on #12. ``stats.ENEMY_BASE_POWER`` is not retuned.

Re-measured for RFC 0015 A1 (#975): every verb now charges a body pool of 150
instead of the 100-mana pool, and a red reads the body's deficit over 150, so
dodge_strike reaches the red later and at gentler odds (it was 0.263, 0.151, 0.06,
0.023 after D-EXHAUST/RFC 0006 A2, #254). ``stats.ENEMY_BASE_POWER`` is deliberately
not retuned here: RFC 0015's E1 tuning ticket owns that. Measured the same way as
before -- ``fight.simulate(None, "dodge_strike", tier=<0..3>, seed=20260906, n=1000)``
-- against the finished implementation."""


@pytest.mark.slow
@pytest.mark.parametrize(("tier", "expected"), list(enumerate(EXPECTED_WIN_RATES)))
def test_dodge_strike_win_rate_is_calibrated(tier: int, expected: float) -> None:
    result = fight.simulate(None, "dodge_strike", tier=tier, seed=SEED, n=TRIALS)

    assert result.win_rate == pytest.approx(expected, abs=TOLERANCE)
