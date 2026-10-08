"""Which skills a dying player keeps, and whether it buys a slot (RFC 0011 (proposed) A2, #546). Pure, no I/O.

A body keeps as many of the skills a death frame names as it holds slots,
first to last, each one only if the player still holds it: an unheld id is
dropped and a later id never takes its place (no fall-through). A frame with
``bought_slot`` names one id more than the slots and asks to pay for the extra
slot out of the skills it does not keep.

The purchase is checked in one fixed order, so every refusal code stays
reachable inside ``DeathPayload``'s five-id cap:

1. ``slot_locked`` -- the body has not bested floor five's bravest (D-BRAVEST);
2. ``slot_at_max`` -- the body already holds ``SLOT_MAX`` slots;
3. ``slot_mismatch`` -- the list is not one longer than the slots, or names a
   skill the player does not hold (log-only: the game never shows it);
4. ``slot_unaffordable`` -- the proficiency of the skills not kept is below
   ``slot_price``, compared with ``>=`` and no epsilon, as the game's own
   ``DownedKeep.accepts`` compares it.

Any refusal refuses the whole purchase and keeps only the first ids up to the
slots already held -- never the extra one. ``skill_service.apply_player_death``
locks, writes and broadcasts what this decides; ``body_service.buy_slot`` is
the compare-and-set that makes an accepted purchase real, and a miss there is
``KeepDecision.downgraded``: a ``slot_mismatch`` that keeps the fallback.
"""

from __future__ import annotations

import math
from collections.abc import Mapping, Sequence
from dataclasses import dataclass, replace
from enum import StrEnum

from isekai_oracle.domain.skill_progress import SLOT_MAX, slot_price


class SlotRefusal(StrEnum):
    """Why a death's keep was cut back, as logged (``player_death_slot_refused``'s ``code``)."""

    LOCKED = "slot_locked"
    AT_MAX = "slot_at_max"
    MISMATCH = "slot_mismatch"
    UNAFFORDABLE = "slot_unaffordable"


@dataclass(frozen=True)
class KeepDecision:
    """What one death keeps, and whether it bought a slot.

    ``kept`` is in the order the player named, every id held. ``fallback`` is
    the first ``slots`` named ids the player holds: what a refused or missed
    purchase keeps. ``bought`` is true only for an accepted purchase, before
    the compare-and-set. ``refusal`` is ``None`` unless something was refused,
    including an over-long list cut to the slots. ``price`` is
    ``slot_price(slots)`` once the price check was reached, and ``discarded``
    the summed proficiency of the held skills not named, once computed; both
    are ``None`` before that.
    """

    kept: tuple[str, ...]
    fallback: tuple[str, ...]
    bought: bool
    refusal: SlotRefusal | None
    price: float | None
    discarded: float | None

    def downgraded(self) -> KeepDecision:
        """The same decision after its compare-and-set missed: a ``slot_mismatch`` that keeps the fallback."""
        return replace(self, kept=self.fallback, bought=False, refusal=SlotRefusal.MISMATCH)


def decide_keep(
    named: Sequence[str], bought_slot: bool, slots: int, unlocked: bool, held: Mapping[str, float]
) -> KeepDecision:
    """Decide what a death keeps from the ids it ``named``, the body's ``slots`` and the skills ``held``.

    ``held`` maps each skill the player holds to its proficiency. Called only
    when ``named`` is non-empty: a frame naming nothing ends the body instead,
    and that is ``skill_service``'s to decide (R8).
    """
    fallback = tuple(skill_id for skill_id in named[:slots] if skill_id in held)
    if not bought_slot:
        refusal = SlotRefusal.MISMATCH if len(named) > slots else None
        return KeepDecision(fallback, fallback, bought=False, refusal=refusal, price=None, discarded=None)

    refusal = _structural_refusal(named, slots, unlocked=unlocked, held=held)
    if refusal is not None:
        return KeepDecision(fallback, fallback, bought=False, refusal=refusal, price=None, discarded=None)

    price = slot_price(slots)
    named_ids = set(named)
    discarded = math.fsum(proficiency for skill_id, proficiency in held.items() if skill_id not in named_ids)
    if discarded < price:
        return KeepDecision(
            fallback, fallback, bought=False, refusal=SlotRefusal.UNAFFORDABLE, price=price, discarded=discarded
        )
    return KeepDecision(tuple(named), fallback, bought=True, refusal=None, price=price, discarded=discarded)


def _structural_refusal(
    named: Sequence[str], slots: int, *, unlocked: bool, held: Mapping[str, float]
) -> SlotRefusal | None:
    """Every refusal that needs no price, in precedence order: locked, at the cap, then a frame that disagrees."""
    if not unlocked:
        return SlotRefusal.LOCKED
    if slots >= SLOT_MAX:
        return SlotRefusal.AT_MAX
    if len(named) != slots + 1 or any(skill_id not in held for skill_id in named):
        return SlotRefusal.MISMATCH
    return None
