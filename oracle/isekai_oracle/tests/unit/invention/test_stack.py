"""Which held skills share a hand with an offered candidate, and the gate that serializes the sims (RFC 0016 A1).

``select_stack`` ranks the actor's held skills by D-BUDGET power at the
crossing's tier and keeps the strongest ``armed_cap(level) - 1``, so the stack
with the candidate is at most a hand the body could really arm.
"""

from __future__ import annotations

import asyncio
from collections.abc import Sequence

import pytest

from isekai_oracle.contract.skill import Skill
from isekai_oracle.domain.armed_cap import armed_cap
from isekai_oracle.invention import stack
from isekai_oracle.skills import budget
from isekai_oracle.tests.helpers.effects import make_simple, make_skill

TIER = 1


def held_skill(skill_id: str, value: float) -> Skill:
    return make_skill([make_simple(target="verb.strike.power", op="mul", value=value)], id=skill_id)


def ids(skills: Sequence[Skill]) -> list[str]:
    return [skill.id for skill in skills]


CANDIDATE = held_skill("skill:candidate", 1.1)


class TestSelectStack:
    def test_the_strongest_held_by_power_fill_the_cap_less_the_candidate(self) -> None:
        weak, middle, strong = held_skill("skill:a", 1.05), held_skill("skill:b", 1.15), held_skill("skill:c", 1.3)
        assert (
            budget.power_total(weak.effects, tier=TIER)
            < budget.power_total(middle.effects, tier=TIER)
            < budget.power_total(strong.effects, tier=TIER)
        )

        chosen = stack.select_stack(CANDIDATE, [weak, middle, strong], level=6, tier=TIER, exclude_ids=frozenset())

        assert armed_cap(6) == 3
        assert ids(chosen) == ["skill:b", "skill:c"]

    def test_level_one_has_a_cap_of_two_so_exactly_one_held_skill(self) -> None:
        held = [held_skill("skill:a", 1.05), held_skill("skill:b", 1.3), held_skill("skill:c", 1.15)]

        chosen = stack.select_stack(CANDIDATE, held, level=1, tier=TIER, exclude_ids=frozenset())

        assert armed_cap(1) == 2
        assert ids(chosen) == ["skill:b"]

    def test_the_chosen_are_returned_in_id_order_not_power_order(self) -> None:
        held = [held_skill("skill:z", 1.3), held_skill("skill:y", 1.2), held_skill("skill:x", 1.05)]

        chosen = stack.select_stack(CANDIDATE, held, level=6, tier=TIER, exclude_ids=frozenset())

        assert ids(chosen) == ["skill:y", "skill:z"]

    def test_ties_break_by_id_ascending(self) -> None:
        held = [held_skill("skill:b", 1.2), held_skill("skill:a", 1.2), held_skill("skill:c", 1.2)]

        chosen = stack.select_stack(CANDIDATE, held, level=1, tier=TIER, exclude_ids=frozenset())

        assert ids(chosen) == ["skill:a"]

    def test_fewer_held_than_the_room_takes_them_all(self) -> None:
        held = [held_skill("skill:a", 1.05)]

        chosen = stack.select_stack(CANDIDATE, held, level=11, tier=TIER, exclude_ids=frozenset())

        assert ids(chosen) == ["skill:a"]

    def test_nothing_held_is_an_empty_selection(self) -> None:
        assert stack.select_stack(CANDIDATE, [], level=3, tier=TIER, exclude_ids=frozenset()) == ()

    def test_every_excluded_id_is_dropped_before_ranking(self) -> None:
        strongest = held_skill("skill:strongest", 1.4)
        parent = held_skill("skill:parent", 1.35)
        sibling = held_skill("skill:sibling", 1.3)
        plain = held_skill("skill:plain", 1.05)

        chosen = stack.select_stack(
            CANDIDATE,
            [strongest, parent, sibling, plain],
            level=11,
            tier=TIER,
            exclude_ids=frozenset({"skill:parent", "skill:sibling"}),
        )

        assert ids(chosen) == ["skill:plain", "skill:strongest"]

    def test_the_candidates_own_id_is_never_chosen(self) -> None:
        twin = held_skill(CANDIDATE.id, 1.4)

        chosen = stack.select_stack(CANDIDATE, [twin], level=6, tier=TIER, exclude_ids=frozenset())

        assert chosen == ()

    @pytest.mark.parametrize("level", [1, 5, 6, 10, 11, 30])
    def test_the_stack_with_the_candidate_never_exceeds_the_armed_cap(self, level: int) -> None:
        held = [held_skill(f"skill:{index:02d}", 1.01 + index / 100) for index in range(40)]

        chosen = stack.select_stack(CANDIDATE, held, level=level, tier=TIER, exclude_ids=frozenset())

        assert len(chosen) + 1 == armed_cap(level)

    def test_the_inputs_are_not_mutated(self) -> None:
        held = [held_skill("skill:b", 1.3), held_skill("skill:a", 1.05)]
        before = list(held)

        stack.select_stack(CANDIDATE, held, level=6, tier=TIER, exclude_ids=frozenset())

        assert held == before


class TestTheGate:
    @pytest.mark.asyncio
    async def test_one_loop_has_one_gate_of_width_one(self) -> None:
        gate = stack._stack_gate()

        assert stack._stack_gate() is gate
        async with gate:
            assert gate.locked()
        assert not gate.locked()

    def test_a_new_loop_gets_a_new_gate(self) -> None:
        async def current() -> asyncio.Semaphore:
            return stack._stack_gate()

        first = asyncio.run(current())
        second = asyncio.run(current())

        assert first is not second
