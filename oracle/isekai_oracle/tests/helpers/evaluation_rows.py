"""Synthetic evaluation rows shared by the evaluation report and traits tests.

Rows here are built by hand; none is evidence and none reaches a model (D-LLM).
``judged_row`` is a live sweep row that passed every layer, ``engine_rejected``
one the engine refused, and ``offer_row(named(...))`` an offer candidate whose
``response`` is a parseable skill document. ``verdict_stream`` and
``candidate_batch`` build stamped call streams and three-candidate offer menus
for the call-spend replay (#862).
"""

from __future__ import annotations

import json
import re
from collections.abc import Iterator, Mapping, Sequence
from datetime import UTC, datetime, timedelta
from pathlib import Path
from typing import Any

from isekai_oracle.balance import check
from isekai_oracle.contract.effect import Effect
from isekai_oracle.invention.client import SKILL_MODEL_OPTIONS
from isekai_oracle.tests.helpers.effects import make_skill_doc

MOTIF_A, MOTIF_B = "dodge_then_strike", "sneak_observe"
IPV4 = re.compile(r"\b\d{1,3}\.\d{1,3}\.\d{1,3}\.\d{1,3}\b")
IDENTITY = re.compile(r"\b(player|npc|persona):")
VERDICTS = ("grant", "dominant", "harmful", "engine_rejected", "no_reply", "unparsed")
VERDICT_LETTERS = dict(zip("ADHENU", VERDICTS, strict=True))
"""``verdict_stream``'s letters: A grant, D dominant, H harmful, E engine-rejected, N no reply, U unparsed."""
STAMP_EPOCH = datetime(2026, 10, 26, tzinfo=UTC)
MENU_MOTIFS = (MOTIF_A, MOTIF_B, "crowd_intimidate")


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


def accepted_verdict(**keys: object) -> dict[str, Any]:
    """The verdict keys of a balance-accepted row, overridden by ``keys``."""
    return {"balance_code": check.ACCEPTED, "balance_dominant": False, **keys}


def dominant_verdict(**keys: object) -> dict[str, Any]:
    """The verdict keys of a ``balance_dominant`` row, overridden by ``keys``."""
    return {"balance_code": check.DOMINANT, "balance_dominant": True, "balance_accepted": False, **keys}


def write_jsonl(path: Path, rows: Sequence[Mapping[str, Any]]) -> Path:
    """``rows`` as one JSON object per line at ``path``; returns ``path``."""
    path.write_text("".join(json.dumps(row) + "\n" for row in rows), encoding="utf-8")
    return path


def stamp(index: int) -> str:
    """A ``recorded_at`` stamp ``index`` seconds after a fixed UTC epoch; increasing and lexically sortable."""
    return (STAMP_EPOCH + timedelta(seconds=index)).isoformat()


def harmful_row(motif_id: str = MOTIF_A, **keys: object) -> dict[str, Any]:
    """A judged row whose balance verdict is ``balance_harmful``, overridden by ``keys``."""
    return judged_row(
        motif_id,
        balance_accepted=False,
        balance_code=check.HARMFUL,
        balance_tier_codes=[check.HARMFUL, check.HARMFUL],
        balance_harmful=True,
        balance_dominant=False,
        balance_delta=-0.3,
    ) | dict(keys)


_JUDGE_NONE = dict.fromkeys(
    (
        "generation_schema_valid",
        "parse_ok",
        "engine_accepted",
        "balance_accepted",
        "balance_code",
        "balance_tier_codes",
        "balance_delta",
        "balance_dominant",
        "balance_harmful",
        "balance_inert_pass",
    )
)


def _verdict_keys(motif_id: str, verdict: str) -> dict[str, Any]:
    if verdict == "grant":
        return judged_row(motif_id, **accepted_verdict(balance_accepted=True))
    if verdict == "dominant":
        return judged_row(
            motif_id,
            **dominant_verdict(balance_tier_codes=[check.DOMINANT, check.DOMINANT], balance_delta=0.6),
        )
    if verdict == "harmful":
        return harmful_row(motif_id)
    if verdict == "engine_rejected":
        return engine_rejected(motif_id=motif_id)
    if verdict == "no_reply":
        return judged_row(motif_id, **_JUDGE_NONE, reply_received=False, transport_completed=False, response=None)
    if verdict == "unparsed":
        return judged_row(motif_id, **_JUDGE_NONE) | {"generation_schema_valid": False, "parse_ok": False}
    msg = f"verdict_row: unknown verdict {verdict!r}; expected one of {VERDICTS}"
    raise ValueError(msg)


def verdict_row(motif_id: str, verdict: str, at: int = 0, **keys: object) -> dict[str, Any]:
    """One call on ``motif_id`` ending in ``verdict`` (one of ``VERDICTS``), stamped ``stamp(at)``."""
    return _verdict_keys(motif_id, verdict) | {"recorded_at": stamp(at)} | dict(keys)


def verdict_stream(motif_id: str, codes: str, start: int = 0) -> list[dict[str, Any]]:
    """One call per letter of ``codes`` (``VERDICT_LETTERS``), stamped ``start``, ``start + 1``, ..."""
    return [verdict_row(motif_id, VERDICT_LETTERS[code], at=start + index) for index, code in enumerate(codes)]


def candidate_batch(batch: int, codes: str, motif_ids: Sequence[str] = MENU_MOTIFS) -> list[dict[str, Any]]:
    """A three-candidate sweep offer menu, one candidate per letter of ``codes``, in recorded order.

    The menu's candidates share ``batch`` and ``offer_key``, as the committed E1
    offer rows do (``offer:sweep:<seed>:<batch>``).
    """
    if len(codes) != len(MENU_MOTIFS) or len(motif_ids) != len(codes):
        msg = (
            f"candidate_batch: a menu has {len(MENU_MOTIFS)} candidates, "
            f"got codes {codes!r} and {len(motif_ids)} motif ids"
        )
        raise ValueError(msg)
    menu = {"batch": batch, "offer_key": f"offer:sweep:0:{batch:03d}"}
    return [
        offer_row("{}") | verdict_row(motif_ids[index], VERDICT_LETTERS[code], at=batch * 3 + index) | menu
        for index, code in enumerate(codes)
    ]
