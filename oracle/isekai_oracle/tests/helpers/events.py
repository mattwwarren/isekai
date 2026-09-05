"""Builders for contract ``Event``/``EventCtx`` test fixtures.

Plain module-level functions (not pytest fixtures) so callers can build several
distinct events inside one test without a fixture-per-shape explosion. Defaults
mirror ``contract/fixtures/event/valid/02_dodge_success.json``: a healthy actor
dodging a single hostile at close range. Every field is overridable by keyword.
"""

from __future__ import annotations

from typing import Any
from uuid import uuid4

from isekai_oracle.contract.common import Outcome, TargetKind, Verb
from isekai_oracle.contract.event import Event, EventCtx


def make_ctx(**overrides: Any) -> EventCtx:  # noqa: ANN401
    """Build a valid ``EventCtx``; keyword arguments override the defaults."""
    defaults: dict[str, Any] = {
        "hp_pct": 100.0,
        "stamina_pct": 100.0,
        "target_kind": TargetKind.HOSTILE,
        "target_will_pct": None,
        "distance": 2.0,
        "enemies_in_range": 1,
        "ms_since_last_verb": 800,
        "last_verbs": [None, None, None],
        "telegraph_tier": 0,
        "floor": 1,
    }
    defaults.update(overrides)
    return EventCtx(**defaults)


def make_event(**overrides: Any) -> Event:  # noqa: ANN401
    """Build a valid ``Event``; keyword arguments override the defaults.

    ``ctx`` defaults to ``make_ctx()``. Pass ``ctx=make_ctx(...)`` to vary the
    context snapshot, or ``id=...`` to pin the idempotency key (it is a fresh
    uuid4 per call otherwise, so two calls are never accidentally duplicates).
    """
    defaults: dict[str, Any] = {
        "id": str(uuid4()),
        "t_ms": 1000,
        "actor": "player:1",
        "verb": Verb.DODGE,
        "outcome": Outcome.SUCCESS,
        "target": "enemy:hollow-1",
        "observers": [],
    }
    defaults.update(overrides)
    if "ctx" not in defaults:
        defaults["ctx"] = make_ctx()
    return Event(**defaults)
