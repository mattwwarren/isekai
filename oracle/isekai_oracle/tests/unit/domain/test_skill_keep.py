"""Which skills a dying player keeps, and whether it bought a slot (RFC 0011 (proposed) A2, #546).

``decide_keep`` is pure, so the whole refusal matrix is exercised here without a
database: the service only locks, writes and broadcasts what this decides.
Prices are read from ``slot_price``, never written as literals, so E1 (#549)
can retune them.
"""

from __future__ import annotations

import pytest

from isekai_oracle.domain.skill_keep import KeepDecision, SlotRefusal, decide_keep
from isekai_oracle.domain.skill_progress import SLOT_MAX, slot_price

A, B, C, D, E, F = "skill:a", "skill:b", "skill:c", "skill:d", "skill:e", "skill:f"


def _held(*ids: str, proficiency: float = 10.0) -> dict[str, float]:
    return dict.fromkeys(ids, proficiency)


class TestNotBought:
    def test_two_slots_keep_both_named_ids_in_named_order(self) -> None:
        decision = decide_keep([B, A], bought_slot=False, slots=2, unlocked=False, held=_held(A, B, C))

        assert decision.kept == (B, A)
        assert decision.bought is False
        assert decision.refusal is None

    def test_fewer_named_than_slots_keeps_those_named(self) -> None:
        decision = decide_keep([A], bought_slot=False, slots=3, unlocked=True, held=_held(A, B))

        assert decision.kept == (A,)
        assert decision.refusal is None

    def test_an_over_long_list_is_cut_to_the_slots_and_refused_as_a_mismatch(self) -> None:
        decision = decide_keep([A, B, C], bought_slot=False, slots=2, unlocked=True, held=_held(A, B, C))

        assert decision.kept == (A, B)
        assert decision.refusal is SlotRefusal.MISMATCH
        assert decision.bought is False

    def test_an_unheld_id_inside_the_slots_is_dropped(self) -> None:
        decision = decide_keep([A, "skill:unknown"], bought_slot=False, slots=2, unlocked=False, held=_held(A))

        assert decision.kept == (A,)
        assert decision.refusal is None

    def test_an_unheld_first_id_at_one_slot_keeps_nothing(self) -> None:
        """No fall-through: a later held id never takes an unheld one's slot."""
        decision = decide_keep(["skill:unknown", A], bought_slot=False, slots=1, unlocked=False, held=_held(A))

        assert decision.kept == ()

    def test_no_fall_through_past_the_slots(self) -> None:
        decision = decide_keep(["skill:unknown", B, C], bought_slot=False, slots=2, unlocked=False, held=_held(B, C))

        assert decision.kept == (B,)


class TestBought:
    def test_an_affordable_unlocked_purchase_keeps_every_named_id(self) -> None:
        price = slot_price(1)
        decision = decide_keep([A, B], bought_slot=True, slots=1, unlocked=True, held={A: 5.0, B: 5.0, C: price})

        assert decision.kept == (A, B)
        assert decision.bought is True
        assert decision.refusal is None
        assert decision.price == price
        assert decision.discarded == price

    def test_exactly_the_price_is_enough(self) -> None:
        """``>=`` with no epsilon, matching the game's own ``DownedKeep.accepts``."""
        price = slot_price(2)
        held = {A: 1.0, B: 1.0, C: 1.0, D: price / 2, E: price / 2}

        decision = decide_keep([A, B, C], bought_slot=True, slots=2, unlocked=True, held=held)

        assert decision.bought is True
        assert decision.discarded == price

    def test_one_under_the_price_is_unaffordable(self) -> None:
        price = slot_price(1)

        decision = decide_keep([A, B], bought_slot=True, slots=1, unlocked=True, held={A: 1.0, B: 1.0, C: price - 1})

        assert decision.refusal is SlotRefusal.UNAFFORDABLE
        assert decision.bought is False
        assert decision.kept == (A,)
        assert decision.price == price
        assert decision.discarded == price - 1

    def test_discarded_counts_only_held_skills_not_named(self) -> None:
        decision = decide_keep(
            [A, B], bought_slot=True, slots=1, unlocked=True, held={A: 500.0, B: 500.0, C: 0.3, D: 0.4}
        )

        assert decision.discarded == pytest.approx(0.7)
        assert decision.refusal is SlotRefusal.UNAFFORDABLE

    def test_a_locked_body_is_refused(self) -> None:
        decision = decide_keep([A, B], bought_slot=True, slots=1, unlocked=False, held=_held(A, B, C, proficiency=99))

        assert decision.refusal is SlotRefusal.LOCKED
        assert decision.kept == (A,)
        assert decision.price is None
        assert decision.discarded is None

    def test_a_body_at_the_most_slots_is_refused(self) -> None:
        """The only shape ``DeathPayload``'s ``max_length`` allows at the cap: five named, five held."""
        named = [A, B, C, D, E]

        decision = decide_keep(named, bought_slot=True, slots=SLOT_MAX, unlocked=True, held=_held(*named, F))

        assert decision.refusal is SlotRefusal.AT_MAX
        assert decision.kept == tuple(named)
        assert decision.bought is False

    def test_a_list_as_long_as_the_slots_is_a_mismatch(self) -> None:
        decision = decide_keep([A, B], bought_slot=True, slots=2, unlocked=True, held=_held(A, B, C, proficiency=99))

        assert decision.refusal is SlotRefusal.MISMATCH
        assert decision.kept == (A, B)

    def test_an_unheld_named_id_is_a_mismatch(self) -> None:
        decision = decide_keep(
            [A, "skill:unknown"], bought_slot=True, slots=1, unlocked=True, held=_held(A, C, proficiency=99)
        )

        assert decision.refusal is SlotRefusal.MISMATCH
        assert decision.kept == (A,)

    def test_a_refusal_never_keeps_the_extra_id(self) -> None:
        decision = decide_keep([A, B], bought_slot=True, slots=1, unlocked=False, held=_held(A, B))

        assert B not in decision.kept
        assert decision.kept == decision.fallback


class TestPrecedence:
    def test_locked_beats_at_max_and_unaffordable(self) -> None:
        named = [A, B, C, D, E]

        decision = decide_keep(named, bought_slot=True, slots=SLOT_MAX, unlocked=False, held=_held(*named))

        assert decision.refusal is SlotRefusal.LOCKED

    def test_at_max_beats_a_length_mismatch_and_unaffordable(self) -> None:
        decision = decide_keep([A], bought_slot=True, slots=SLOT_MAX, unlocked=True, held=_held(A))

        assert decision.refusal is SlotRefusal.AT_MAX

    def test_a_mismatch_beats_unaffordable(self) -> None:
        decision = decide_keep([A, "skill:unknown"], bought_slot=True, slots=1, unlocked=True, held=_held(A))

        assert decision.refusal is SlotRefusal.MISMATCH
        assert decision.price is None

    def test_unaffordable_is_reached_only_when_everything_else_holds(self) -> None:
        decision = decide_keep([A, B], bought_slot=True, slots=1, unlocked=True, held=_held(A, B))

        assert decision.refusal is SlotRefusal.UNAFFORDABLE


class TestDowngraded:
    def test_a_missed_compare_and_set_keeps_the_fallback_as_a_mismatch(self) -> None:
        decision = decide_keep([A, B], bought_slot=True, slots=1, unlocked=True, held={A: 1.0, B: 1.0, C: 999.0})
        assert decision.bought is True

        missed = decision.downgraded()

        assert missed.kept == decision.fallback == (A,)
        assert missed.bought is False
        assert missed.refusal is SlotRefusal.MISMATCH
        assert missed.price == decision.price


class TestFieldTypes:
    def test_kept_and_fallback_are_tuples(self) -> None:
        decision = decide_keep([A], bought_slot=False, slots=1, unlocked=False, held=_held(A))

        assert isinstance(decision, KeepDecision)
        assert isinstance(decision.kept, tuple)
        assert isinstance(decision.fallback, tuple)

    def test_price_and_discarded_are_floats_once_reached(self) -> None:
        decision = decide_keep([A, B], bought_slot=True, slots=1, unlocked=True, held={A: 1.0, B: 1.0, C: 2})

        assert isinstance(decision.price, float)
        assert isinstance(decision.discarded, float)

    def test_codes_are_their_wire_strings(self) -> None:
        assert [code.value for code in SlotRefusal] == [
            "slot_locked",
            "slot_at_max",
            "slot_mismatch",
            "slot_unaffordable",
        ]
