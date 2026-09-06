"""The three shipped bot policies: deterministic given the round they can see."""

from __future__ import annotations

import pytest

from isekai_oracle.balance import policies
from isekai_oracle.contract.common import Verb

FULL_POOL = 100.0


def observation(
    *,
    round_index: int = 0,
    telegraphed: bool = False,
    stamina: float = FULL_POOL,
    observed: bool = False,
    social_uses: int = 0,
) -> policies.FightObservation:
    """A policy only ever reads these five; the pools are along for the ride."""
    return policies.FightObservation(
        round_index=round_index,
        telegraphed=telegraphed,
        stamina=stamina,
        player_hp=FULL_POOL,
        enemy_hp=FULL_POOL,
        enemy_will=FULL_POOL,
        observed=observed,
        social_uses=social_uses,
    )


def test_every_shipped_policy_is_registered_under_its_own_name() -> None:
    assert set(policies.POLICIES) == {"dodge_strike", "reckless", "talker"}


@pytest.mark.parametrize("name", ["dodge_strike", "reckless", "talker"])
def test_a_policy_is_a_pure_function_of_the_observation(name: str) -> None:
    obs = observation(round_index=4, telegraphed=False, observed=True, social_uses=1)
    policy = policies.POLICIES[name]

    assert policy(obs) == policy(obs)


@pytest.mark.parametrize(
    ("telegraphed", "expected"),
    [(True, Verb.DODGE), (False, Verb.STRIKE)],
)
def test_dodge_strike_dodges_only_on_a_telegraph_round(telegraphed: bool, expected: Verb) -> None:
    assert policies.dodge_strike(observation(telegraphed=telegraphed)) is expected


@pytest.mark.parametrize("telegraphed", [True, False])
def test_reckless_always_strikes(telegraphed: bool) -> None:
    assert policies.reckless(observation(telegraphed=telegraphed)) is Verb.STRIKE


def test_talker_observes_before_it_talks() -> None:
    assert policies.talker(observation(observed=False)) is Verb.OBSERVE


@pytest.mark.parametrize(
    ("social_uses", "expected"),
    [(0, Verb.PERSUADE), (1, Verb.INTIMIDATE), (2, Verb.PERSUADE), (3, Verb.INTIMIDATE)],
)
def test_talker_alternates_persuade_and_intimidate_once_it_has_observed(social_uses: int, expected: Verb) -> None:
    assert policies.talker(observation(observed=True, social_uses=social_uses)) is expected


def test_talker_dodges_on_a_telegraph_round_even_before_observing() -> None:
    assert policies.talker(observation(telegraphed=True, observed=False)) is Verb.DODGE
