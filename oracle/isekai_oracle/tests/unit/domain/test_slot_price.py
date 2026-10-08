"""The price of one more slot (RFC 0011 (proposed) A2, #546).

Asserted against the constants, never against literals: the base and the growth
factor are placeholders E1 (#549) evaluates, and a retune must be one edit in
``domain/skill_progress.py``, not a sweep of this file.
"""

from __future__ import annotations

from itertools import pairwise

import pytest

from isekai_oracle.contract.link_message import MAX_KEPT_SKILLS
from isekai_oracle.domain.skill_progress import SLOT_MAX, SLOT_PRICE_BASE, SLOT_PRICE_GROWTH, slot_price

BUYABLE = range(1, SLOT_MAX)
"""Every slot count a body can buy from: one, up to one below the most there are."""


class TestSlotMax:
    def test_the_most_slots_a_body_holds_is_five(self) -> None:
        assert SLOT_MAX == 5

    def test_a_full_body_can_name_every_slot_in_one_death_frame(self) -> None:
        """A death frame names at most ``MAX_KEPT_SKILLS`` ids, so a cap above it could never be kept whole."""
        assert SLOT_MAX <= MAX_KEPT_SKILLS


class TestSlotPrice:
    def test_the_first_purchase_costs_the_base(self) -> None:
        assert slot_price(1) == float(round(SLOT_PRICE_BASE))

    @pytest.mark.parametrize("slots", BUYABLE)
    def test_every_price_is_integral(self, slots: int) -> None:
        """The game shows a price with ``%.0f``, so a fractional price would be shown as something it is not."""
        price = slot_price(slots)
        assert isinstance(price, float)
        assert price == int(price)

    def test_prices_strictly_increase(self) -> None:
        prices = [slot_price(slots) for slots in BUYABLE]
        assert all(earlier < later for earlier, later in pairwise(prices))

    @pytest.mark.parametrize("slots", BUYABLE)
    def test_each_price_grows_from_the_base_by_the_growth_factor(self, slots: int) -> None:
        """Rounded once from the closed form, so a retune never compounds a rounding step."""
        assert slot_price(slots) == float(round(SLOT_PRICE_BASE * SLOT_PRICE_GROWTH ** (slots - 1)))

    @pytest.mark.parametrize("slots", [0, -1, SLOT_MAX, SLOT_MAX + 1])
    def test_a_slot_count_with_nothing_to_buy_has_no_price(self, slots: int) -> None:
        with pytest.raises(ValueError, match="slot"):
            slot_price(slots)
