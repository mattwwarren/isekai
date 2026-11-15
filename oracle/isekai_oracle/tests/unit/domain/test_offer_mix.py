"""The offer's upgrade and new-skill split (RFC 0017 A4, ``domain/offer_mix.py``)."""

from __future__ import annotations

import pytest

from isekai_oracle.domain.held_cap import held_cap
from isekai_oracle.domain.offer_mix import OfferMix, plan_mix

LIMIT = 3


@pytest.mark.parametrize(
    ("held", "cap", "upgrades"),
    [
        (0, 3, 0),
        (1, 3, 1),
        (2, 3, 2),
        (3, 3, 3),
        (1, 4, 1),
        (2, 4, 2),  # 1.5 rounds half away from zero
        (3, 4, 2),  # 2.25
        (2, 5, 1),  # 1.2
        (1, 6, 1),  # 0.5, half away
        (7, 3, 3),  # over the cap, clamped
    ],
)
def test_the_pinned_share_table(held: int, cap: int, upgrades: int) -> None:
    mix = plan_mix(held, cap, limit=LIMIT, upgrades_available=held, news_available=LIMIT)

    assert mix.upgrades == upgrades
    assert mix.news == (0 if held >= cap else LIMIT - upgrades)


def test_at_least_one_upgrade_when_one_is_available() -> None:
    assert plan_mix(1, 10, limit=LIMIT, upgrades_available=1, news_available=LIMIT) == OfferMix(1, 2)


def test_no_upgrade_is_asked_for_when_none_is_available() -> None:
    assert plan_mix(2, 3, limit=LIMIT, upgrades_available=0, news_available=LIMIT) == OfferMix(0, 3)


def test_at_the_cap_every_card_is_an_upgrade_and_no_new_skill_is_offered() -> None:
    assert plan_mix(3, 3, limit=LIMIT, upgrades_available=5, news_available=LIMIT) == OfferMix(3, 0)


def test_at_the_cap_with_no_upgrade_the_offer_is_empty() -> None:
    assert plan_mix(3, 3, limit=LIMIT, upgrades_available=0, news_available=LIMIT) == OfferMix(0, 0)


def test_over_the_cap_is_all_upgrades_and_does_not_crash() -> None:
    assert plan_mix(9, 3, limit=LIMIT, upgrades_available=2, news_available=LIMIT) == OfferMix(2, 0)


def test_upgrades_short_of_the_share_are_filled_with_new_skills() -> None:
    assert plan_mix(2, 3, limit=LIMIT, upgrades_available=1, news_available=LIMIT) == OfferMix(1, 2)


def test_a_new_skill_shortfall_is_backfilled_with_upgrades() -> None:
    assert plan_mix(1, 3, limit=LIMIT, upgrades_available=3, news_available=0) == OfferMix(3, 0)


def test_both_kinds_short_leaves_the_menu_short() -> None:
    assert plan_mix(1, 3, limit=LIMIT, upgrades_available=1, news_available=1) == OfferMix(1, 1)


@pytest.mark.parametrize(
    ("deepest", "held", "expected"),
    [
        (0, 2, OfferMix(2, 1)),  # cap 3
        (10, 3, OfferMix(3, 0)),  # cap 3, at the cap
        (11, 2, OfferMix(2, 1)),  # cap 4, 1.5 -> 2
        (21, 2, OfferMix(1, 2)),  # cap 5, 1.2 -> 1
    ],
)
def test_through_the_real_held_cap(deepest: int, held: int, expected: OfferMix) -> None:
    assert plan_mix(held, held_cap(deepest), limit=LIMIT, upgrades_available=3, news_available=3) == expected
