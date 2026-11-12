"""The bots the balance check plays a candidate skill against (D-SIM).

Three shipped policies, each a pure function of the round it can see, so a
simulation's only source of randomness is the seeded roll in ``fight``. A policy
names an intent; the round loop is what decides whether a pool can pay for it
(the body for every verb, mana for a fired skill's pour, RFC 0015 A1).
"""

from __future__ import annotations

from collections.abc import Callable
from dataclasses import dataclass

from isekai_oracle.contract.common import Verb


@dataclass(frozen=True, slots=True)
class FightObservation:
    """What a bot is allowed to know when it picks its next verb."""

    round_index: int
    telegraphed: bool
    body: float
    mana: float
    player_hp: float
    enemy_hp: float
    enemy_will: float
    observed: bool
    social_uses: int


PolicyFn = Callable[[FightObservation], Verb]

DODGE_STRIKE = "dodge_strike"
RECKLESS = "reckless"
TALKER = "talker"


def dodge_strike(obs: FightObservation) -> Verb:
    """The motif the whole game is named after: punish the opening a dodge buys."""
    return Verb.DODGE if obs.telegraphed else Verb.STRIKE


def reckless(_obs: FightObservation) -> Verb:
    """Never defends. The floor a skill has to beat to look like it does anything."""
    return Verb.STRIKE


def talker(obs: FightObservation) -> Verb:
    """Reads the target once, then works its will down, dodging only when it must.

    Alternates rather than spamming the stronger verb: intimidate lands harder on
    a hostile square, but persuade is what keeps the disposition from being the
    only thing that decides the fight.
    """
    if obs.telegraphed:
        return Verb.DODGE
    if not obs.observed:
        return Verb.OBSERVE
    return Verb.PERSUADE if obs.social_uses % 2 == 0 else Verb.INTIMIDATE


POLICIES: dict[str, PolicyFn] = {
    DODGE_STRIKE: dodge_strike,
    RECKLESS: reckless,
    TALKER: talker,
}
