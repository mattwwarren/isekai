"""The death-to-refresh pair against ``decide_keep`` (#587, RFC 0011 (proposed) A2).

``contract/fixtures/death_to_refresh/`` holds one refused and one accepted
bought slot, each with the skills held, the body row, the death frame, the
refresh the oracle sends and the ids it kept. The game infers a refusal from
``held`` not rising and forgets the ids named at index ``held`` or later
(``SkillLedger.trim_keep``); this suite pins that the oracle's own rule keeps
exactly the scenario's ``kept`` and reports exactly its ``held``, so the two
sides cannot drift apart while each passes its own tests. The refusal matrix
itself lives in ``test_skill_keep.py``; the database path in
``tests/integration/test_link_slots.py``'s ``TestGoldenDeathToRefresh``.
"""

from __future__ import annotations

import pytest

from isekai_oracle.contract import validate
from isekai_oracle.domain.skill_keep import SlotRefusal, decide_keep
from isekai_oracle.domain.skill_progress import slot_price
from isekai_oracle.tests.helpers.contract_fixtures import (
    DEATH_TO_REFRESH_DIR,
    DEATH_TO_REFRESH_SCENARIOS,
    DeathToRefresh,
    death_to_refresh_scenario,
    payload_of,
)


def _refresh_held(scenario: DeathToRefresh) -> int:
    """The ``held`` the scenario's refresh reports."""
    slots = payload_of(scenario.refresh)["slots"]
    assert isinstance(slots, dict)
    held = slots["held"]
    assert isinstance(held, int)
    return held


def test_the_directory_holds_exactly_the_named_scenarios() -> None:
    """A stray or missing file fails here, not as a silently shrunken parametrize."""
    on_disk = sorted(path.name for path in DEATH_TO_REFRESH_DIR.glob("*.json"))

    assert on_disk
    assert on_disk == sorted(DEATH_TO_REFRESH_SCENARIOS)


def test_the_pair_covers_a_refusal_and_an_acceptance() -> None:
    scenarios = [death_to_refresh_scenario(name) for name in DEATH_TO_REFRESH_SCENARIOS]

    assert [scenario.name for scenario in scenarios if scenario.kept != scenario.named] == ["01_buy_refused.json"]
    assert [scenario.name for scenario in scenarios if scenario.kept == scenario.named] == ["02_buy_accepted.json"]


@pytest.mark.parametrize("name", DEATH_TO_REFRESH_SCENARIOS)
def test_the_scenario_is_well_formed(name: str) -> None:
    scenario = death_to_refresh_scenario(name)

    for frame in (scenario.death, scenario.refresh):
        check = validate.check_document("link_message", frame)
        assert check.schema_valid, scenario.why(f"schema refused {frame['type']}: {check.detail}")
        assert check.pydantic_valid, scenario.why(f"pydantic refused {frame['type']}: {check.detail}")
    assert scenario.death["type"] == "death", scenario.why("the death frame is not a death")
    assert scenario.refresh["type"] == "refresh", scenario.why("the refresh frame is not a refresh")
    assert scenario.bought_slot is True, scenario.why("the death does not buy a slot")
    assert payload_of(scenario.refresh)["actor"] == scenario.actor, scenario.why("the refresh names another actor")
    assert set(scenario.named) <= set(scenario.skills), scenario.why("the death names a skill the body does not hold")
    assert set(scenario.kept) <= set(scenario.skills), scenario.why("kept names a skill the body does not hold")


@pytest.mark.parametrize("name", DEATH_TO_REFRESH_SCENARIOS)
def test_decide_keep_keeps_what_the_scenario_kept_and_reports_its_held(name: str) -> None:
    scenario = death_to_refresh_scenario(name)

    decision = decide_keep(scenario.named, scenario.bought_slot, scenario.slots, scenario.unlocked, scenario.skills)

    assert decision.kept == scenario.kept, scenario.why(f"decide_keep kept {decision.kept}")
    held_after = scenario.slots + (1 if decision.bought else 0)
    assert held_after == _refresh_held(scenario), scenario.why(f"the body would hold {held_after}")
    refused = scenario.kept != scenario.named
    assert (decision.refusal is not None) == refused, scenario.why(f"refusal {decision.refusal}")
    assert decision.price == slot_price(scenario.slots), scenario.why(f"price {decision.price}")
    assert decision.discarded is not None, scenario.why("the price check was never reached")
    assert decision.price is not None
    if refused:
        assert decision.refusal is SlotRefusal.UNAFFORDABLE, scenario.why(f"refusal {decision.refusal}")
        assert decision.discarded < decision.price, scenario.why(f"discarded {decision.discarded} covers the price")
    else:
        assert decision.discarded >= decision.price, scenario.why(f"discarded {decision.discarded} is short")
