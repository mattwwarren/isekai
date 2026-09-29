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


def make_ctx(**overrides: object) -> EventCtx:
    return EventCtx.model_validate(CTX_DEFAULTS | overrides)


def make_event(**overrides: object) -> Event:
    payload: dict[str, Any] = {**EVENT_DEFAULTS, "id": uuid4().hex, "ctx": make_ctx(), **overrides}
    return Event.model_validate(payload)
