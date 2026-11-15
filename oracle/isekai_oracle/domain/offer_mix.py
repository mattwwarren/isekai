"""How many of an offer's cards are upgrades and how many are new skills (RFC 0017 A4).

Proposal D-HELDCAP and D-OFFERGEN, not yet in ARCHITECTURE.md. The curves are
``domain.held_cap`` and ``domain.upgrade_share``; this module is their consumer's
rule, the one place the share becomes a count of cards:

- The share is ``upgrade_share(held, cap) * limit``, rounded half away from zero
  (``domain.rounding``, the rounding both runtimes agree on).
- At least one upgrade whenever one is available (the rule ``upgrade_share``
  leaves to its consumer).
- At or over the cap no new skill is offered: every card is an upgrade, and an
  offer with no upgrade available is empty.
- Below the cap a shortfall on either side is filled from the other, so a menu is
  never starved while a candidate of either kind exists.

Oracle-only, so it has no game twin and no golden vectors. Pure, no I/O.
Imported directly from this module, not re-exported.
"""

from __future__ import annotations

from typing import NamedTuple

from isekai_oracle.domain.rounding import round_half_away_from_zero
from isekai_oracle.domain.upgrade_share import upgrade_share


class OfferMix(NamedTuple):
    """The number of upgrade cards and new-skill cards one offer asks for."""

    upgrades: int
    news: int


def plan_mix(held: int, cap: int, *, limit: int, upgrades_available: int, news_available: int) -> OfferMix:
    """Split ``limit`` cards between upgrades and new skills for a body holding ``held`` of ``cap``.

    ``upgrades_available`` and ``news_available`` are how many options of each kind
    exist; neither count is ever exceeded, so the mix can be short of ``limit``.
    """
    wanted = round_half_away_from_zero(upgrade_share(held, cap) * limit)
    if upgrades_available > 0:
        wanted = max(1, wanted)
    upgrades = min(wanted, upgrades_available, limit)
    if held >= cap:
        return OfferMix(upgrades=upgrades, news=0)
    news = min(limit - upgrades, news_available)
    backfill = min(limit - upgrades - news, upgrades_available - upgrades)
    return OfferMix(upgrades=upgrades + backfill, news=news)
