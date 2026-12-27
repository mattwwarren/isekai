"""The odds that a struck enemy reacts, and the draw of one reaction (RFC 0020 A2).

The rules are ARCHITECTURE.md's D-CLASH, D-ODDS and D-OPENING. A chance is a
base rate times twice the gap curve, held to ``CEILING``; one sample is walked
over the three chances in ``REACTIONS`` order. The higher rates of a rare or
unique ordinary body (RFC 0021 B1) are D-ODDS's too; no caller passes a rank yet.

This is a deliberate copy of ``game/combat/clash.gd`` (D-SPLIT). Which two
attributes a reaction is read off is contract, and is read from
``contract.clash.clash_table``. The factor and the ceiling are tuning held to
``contract/fixtures/clash_vectors/``; the base rates, the block column and the
opening's length are tuning held to the game's own files by
``tests/unit/balance/test_clash.py``. A retune of any of them edits both sides.

Only the odds are here. When the clash draws, and what a reaction does to the
strike, is ``fight``'s. Consumers import from this module directly; it is not
re-exported from ``balance``, as ``gap`` is not.
"""

from __future__ import annotations

from collections.abc import Mapping
from types import MappingProxyType
from typing import Final

from isekai_oracle.balance import gap, stats
from isekai_oracle.contract.clash import clash_table
from isekai_oracle.contract.common import MetBy

GAP_FACTOR: Final[float] = 2.0
"""Twice the gap is exactly 1.0 between equals, so a base rate is the chance between equals.

Not ``fight.STRIKE_OPPOSITION_FACTOR``: that is damage tuning, and a retune of
it must not move what a base rate means here.
"""

CEILING: Final[float] = 0.9
"""The most any one reaction's chance can be."""

REACTIONS: Final[tuple[MetBy, ...]] = (MetBy.DODGE, MetBy.BLOCK, MetBy.COUNTER)
"""The draw order over one sample; ``MetBy.NONE`` takes the remainder."""

BLOCK_DAMAGE_MULTIPLIER: Final[float] = 0.7
"""What a blocked strike's damage is multiplied by: ``block``'s ``power`` in ``game/resources/verb_params.gd``."""

OPENING_ROUNDS: Final[int] = 2
"""How many player decisions a dodge's opening lasts: ``OpeningComponent.OPENING_TURNS``."""


def _row(dodge: float, block: float, counter: float) -> Mapping[str, float]:
    return MappingProxyType({MetBy.DODGE: dodge, MetBy.BLOCK: block, MetBy.COUNTER: counter})


BASE_RATES: Mapping[str, Mapping[str, float]] = MappingProxyType(
    {
        "husk": _row(0.03, 0.05, 0.07),
        "pikeman": _row(0.03, 0.08, 0.04),
        "censer-bearer": _row(0.04, 0.07, 0.04),
        "kennel-hound": _row(0.08, 0.02, 0.05),
        "stitched-choir": _row(0.07, 0.03, 0.05),
        "lamp-thief": _row(0.09, 0.02, 0.04),
        "the-bravest": _row(0.09, 0.09, 0.12),
        "the-warden": _row(0.08, 0.22, 0.15),
        "the-choirmaster": _row(0.20, 0.10, 0.15),
        "the-first-descender": _row(0.13, 0.12, 0.20),
        "the-kennel-master": _row(0.22, 0.08, 0.15),
    }
)
"""Each archetype's chances between equals.

A row sums to at most 0.5: the gap at most doubles it, so the chances never sum
past 1.0 and need no normalising.
"""

DEFAULT_BASE_RATES: Mapping[str, float] = _row(0.05, 0.05, 0.05)
"""For a body with no row of its own, which is every enemy a production caller simulates."""

RARE_RANKS: Final[tuple[str, ...]] = ("rare", "unique")
"""The ranks that raise an ordinary body's leading reaction (D-ODDS)."""

RARE_LEAD_FACTOR: Final[float] = 2.0
"""What a rare row multiplies the leading reaction's rate by."""

RARE_OTHER_FACTOR: Final[float] = 1.0
"""What a rare row multiplies every other rate by, and all three of a flat row."""

UNSCALED_ROWS: Final[tuple[str, ...]] = (
    "the-bravest",
    "the-warden",
    "the-choirmaster",
    "the-first-descender",
    "the-kennel-master",
)
"""The special bodies, which keep their own rows at any rank.

``balance`` imports nothing from ``floors``, so a test ties the bosses here to
``floors.roster.BOSS_ARCHETYPES``.
"""


def _leading_reaction(rates: Mapping[str, float]) -> MetBy | None:
    """The reaction with the highest rate, the first in ``REACTIONS`` on a tie, or none when all are equal."""
    if len({rates[reaction] for reaction in REACTIONS}) == 1:
        return None
    return max(REACTIONS, key=lambda reaction: rates[reaction])


def base_rates(archetype: str, rank: str | None = None) -> Mapping[str, float]:
    """``archetype``'s row, or the default for one the table does not name, scaled for a rare or unique ``rank``."""
    rates = BASE_RATES.get(archetype, DEFAULT_BASE_RATES)
    if rank not in RARE_RANKS or archetype in UNSCALED_ROWS:
        return rates
    leading = _leading_reaction(rates)
    dodge, block, counter = (
        rates[reaction] * (RARE_LEAD_FACTOR if reaction is leading else RARE_OTHER_FACTOR) for reaction in REACTIONS
    )
    return _row(dodge, block, counter)


def chance(base_rate: float, target_value: float, striker_value: float) -> float:
    """One reaction's chance, in ``[0, CEILING]``: exactly ``base_rate`` between equals.

    The factor is applied to the gap first, as the game does, which is what
    makes the even case exact. A non-finite attribute raises ``ValueError``
    (``gap.gap``).
    """
    factor = GAP_FACTOR * gap.gap(target_value, striker_value)
    return min(max(base_rate * factor, 0.0), CEILING)


def chances(
    rates: Mapping[str, float], target: Mapping[str, float] | None, striker: Mapping[str, float]
) -> dict[str, float]:
    """``{dodge, block, counter, none}`` for ``striker``'s blow on ``target``, summing to 1.0.

    A ``target`` with no attribute block, and an attribute either block lacks,
    reads ``stats.NEUTRAL_ATTRIBUTE_VALUE``, as an unstamped body does in the
    game. That differs from ``fight.strike_opposition_multiplier``, for which no
    block means no opposition: here a strong striker still moves the odds.
    """
    body = target if target is not None else stats.NEUTRAL_ATTRIBUTES
    table = clash_table()
    odds: dict[str, float] = {}
    total = 0.0
    for reaction in REACTIONS:
        pair = table[reaction]
        odd = chance(
            rates[reaction],
            body.get(pair.target, stats.NEUTRAL_ATTRIBUTE_VALUE),
            striker.get(pair.striker, stats.NEUTRAL_ATTRIBUTE_VALUE),
        )
        odds[reaction] = odd
        total += odd
    odds[MetBy.NONE] = 1.0 - total
    return odds


def pick(odds: Mapping[str, float], sample: float) -> MetBy:
    """The outcome ``sample`` in ``[0, 1]`` lands on, walking ``REACTIONS`` in order.

    ``odds["none"]`` is not read: none is whatever the reactions leave.
    """
    total = 0.0
    for reaction in REACTIONS:
        total += odds[reaction]
        if sample < total:
            return reaction
    return MetBy.NONE
