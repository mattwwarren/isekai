"""Builders for contract ``Event``/``EventCtx`` objects in tests.

Every required field carries a valid default so a test names only the fields it
cares about. Overrides are merged as raw values and validated by Pydantic, so a
bad override fails the same way a bad wire document would.
"""

from __future__ import annotations

from typing import Any
from uuid import uuid4

from isekai_oracle.contract.common import Outcome, TargetKind, Verb
from isekai_oracle.contract.event import EVENT_ACTOR_TURN_FIELD, EVENT_TICKS_FIELD, Event, EventCtx

CTX_DEFAULTS: dict[str, Any] = {
    "hp_pct": 80.0,
    "mana_pct": 70.0,
    "exhaustion": 0.0,
    "target_kind": TargetKind.HOSTILE,
    "target_will_pct": 100.0,
    "distance": 1.5,
    "enemies_in_range": 1,
    "ms_since_last_verb": 300,
    "last_verbs": [None, None, None],
    "telegraph_tier": 1,
    "floor": 1,
}

EVENT_DEFAULTS: dict[str, Any] = {
    EVENT_TICKS_FIELD: 0,
    EVENT_ACTOR_TURN_FIELD: 0,
    "actor": "player",
    "verb": Verb.DODGE,
    "outcome": Outcome.SUCCESS,
    "target": "boss-1",
    "observers": [],
}


BASE_INTERVAL_TICKS = 700
"""One turn's worth of ticks at speed 1.0: ``TimelineClock.BASE_INTERVAL_TICKS``."""

LONG_GAP_MS = 400_000
"""An idle gap long enough for a latched crossing's score to decay below ``threshold * RE_ARM_FACTOR``."""


def make_ctx(**overrides: object) -> EventCtx:
    return EventCtx.model_validate(CTX_DEFAULTS | overrides)


def make_event(**overrides: object) -> Event:
    payload: dict[str, Any] = {**EVENT_DEFAULTS, "id": uuid4().hex, "ctx": make_ctx(), **overrides}
    return Event.model_validate(payload)


def interval_ticks(speed: float) -> int:
    """How many ticks one of a body's turns spans at ``speed`` (``TimelineClock.interval``)."""
    return round(BASE_INTERVAL_TICKS / speed)


def make_turn_event(turn: int, *, speed: float = 1.0, **overrides: object) -> Event:
    """An event on the body's own ``turn``, stamped on the clock where that turn falls at ``speed``.

    A slow body's turns are further apart on the clock, so the same decisions
    land on different ``t_ticks`` at different speeds and on the same
    ``actor_turn`` at every speed -- the pairing every turn-counted window test
    needs, since ``EVENT_DEFAULTS`` puts every event on turn 0.
    """
    return make_event(**{EVENT_ACTOR_TURN_FIELD: turn, EVENT_TICKS_FIELD: turn * interval_ticks(speed), **overrides})
