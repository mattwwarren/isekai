"""Synthetic evaluation rows shared by the evaluation report and traits tests.

Rows here are built by hand; none is evidence and none reaches a model (D-LLM).
``judged_row`` is a live sweep row that passed every layer, ``engine_rejected``
one the engine refused, and ``offer_row(named(...))`` an offer candidate whose
``response`` is a parseable skill document.
"""

from __future__ import annotations

import json
import re
from collections.abc import Iterator, Mapping, Sequence
from typing import Any

from isekai_oracle.balance import check
from isekai_oracle.contract.effect import Effect
from isekai_oracle.invention.client import SKILL_MODEL_OPTIONS
from isekai_oracle.tests.helpers.effects import make_skill_doc

MOTIF_A, MOTIF_B = "dodge_then_strike", "sneak_observe"
IPV4 = re.compile(r"\b\d{1,3}\.\d{1,3}\.\d{1,3}\.\d{1,3}\b")
IDENTITY = re.compile(r"\b(player|npc|persona):")


def judged_row(motif_id: str = MOTIF_A, **keys: object) -> dict[str, Any]:
    """A live sweep row that reached every layer and passed each one, overridden by ``keys``."""
    base: dict[str, Any] = {
        "case": f"run-{motif_id}",
        "phase": "capture",
        "motif_id": motif_id,
        "request_options": dict(SKILL_MODEL_OPTIONS),
        "widening": None,
        "transport_completed": True,
        "reply_received": True,
        "response": "{}",
        "finish_reason": "stop",
        "usage": {"prompt_tokens": 100, "completion_tokens": 50},
        "prompt_tokens": 100,
        "completion_tokens": 50,
        "tokens_per_second": 10.0,
        "seconds": 5.0,
        "generation_schema_valid": True,
        "parse_ok": True,
        "engine_accepted": True,
        "engine_power_total": 1.0,
        "engine_scaled_by": 1.0,
        "engine_budget": 1.5,
        "engine_errors": {},
        "balance_accepted": True,
        "balance_code": check.ACCEPTED,
        "balance_tier_codes": [check.ACCEPTED, check.ACCEPTED],
        "balance_delta": 0.05,
        "balance_dominant": False,
        "balance_harmful": False,
        "balance_inert_pass": False,
    }
    return base | keys


def engine_rejected(**keys: object) -> dict[str, Any]:
    return (
        judged_row(
            engine_accepted=False,
            engine_power_total=0.0,
            engine_errors={"schema": ["effects: bad"]},
            balance_accepted=None,
            balance_code=None,
            balance_tier_codes=None,
            balance_delta=None,
            balance_dominant=None,
            balance_harmful=None,
            balance_inert_pass=None,
        )
        | keys
    )


def walk_keys(value: object) -> Iterator[str]:
    """Every mapping key anywhere inside ``value``, depth first."""
    if isinstance(value, Mapping):
        for key, item in value.items():
            yield str(key)
            yield from walk_keys(item)
    elif isinstance(value, list):
        for item in value:
            yield from walk_keys(item)


def offer_row(response: str, **keys: object) -> dict[str, Any]:
    """An offer candidate row of batch 0, overridden by ``keys``."""
    base: dict[str, Any] = {
        "offer_key": "offer:sweep:0:000",
        "batch": 0,
        "slot_priority": "offer",
        "batch_wall_s": 20.0,
        "existing_stems": ["01_basic"],
    }
    return judged_row(response=response) | base | keys


def named(effects: Sequence[Effect] | None, name: str) -> str:
    """A parseable skill-document reply carrying ``effects`` under ``name``."""
    return json.dumps(make_skill_doc(effects, name=name))
