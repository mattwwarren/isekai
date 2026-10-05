"""Completion-budget re-measure on widened skill prompts (#495).

A manual harness, deliberately outside pytest and every oracle gate (D-LLM): it
is the only thing in this directory that reaches a live model. Run it from the
repository root, the same way the 2026-09-19 harness runs:

    PYTHONPATH=oracle oracle/.venv/bin/python \\
        docs/evaluations/2026-10-05-completion-budget/capture.py --check

Modes:

- ``--check``   GET ``{base}/models`` and require the exact model id.
- ``--dry-run`` build the twelve prompts and print what would be sent; no I/O.
- ``--probe``   one cell-A POST at ``max_tokens`` 48, to confirm the server
                reports a cap hit as ``finish_reason == "length"`` with usage.
                Never written to ``capture.jsonl``.
- ``--run``     the twelve capture calls, sequentially, appended to
                ``capture.jsonl``. Resumable: a case already captured is skipped.
- ``--rerun-truncated`` each in-scope truncated case once more at 1024 tokens.
- ``--decide``  evaluate the pre-registered decision rule on ``capture.jsonl``.

The model address comes only from ``--base-url`` or ``ORACLE_MODEL_BASE_URL``;
there is no default. Every string written to ``capture.jsonl`` or
``progress.log`` is scrubbed, and ``base_url`` is always ``<lm-studio-host>``.
"""

from __future__ import annotations

import argparse
import asyncio
import dataclasses
import hashlib
import json
import logging
import os
import re
import sys
import time
from collections.abc import Mapping, Sequence
from datetime import UTC, datetime
from enum import StrEnum
from pathlib import Path
from typing import Any
from urllib.parse import urlsplit

import httpx
import jsonschema
from isekai_oracle.balance import check
from isekai_oracle.contract.skill import Provenance, Skill
from isekai_oracle.invention.client import SKILL_MODEL_OPTIONS, LiveModelClient, ModelOutputError, prompt_key
from isekai_oracle.invention.messages import chat_prompt, prompt_messages, prompt_response_format
from isekai_oracle.invention.parse import parse_skill_document
from isekai_oracle.invention.prompt import build_prompt
from isekai_oracle.invention.service import balance_tiers
from isekai_oracle.motifs.tracker import MotifCrossing
from isekai_oracle.skills.validator import validate
from isekai_oracle.tests.helpers.effects import make_aura, make_chain, make_simple, make_skill
from isekai_oracle.tests.helpers.invention import DODGE_THEN_STRIKE, WORLD_FLAVOR, make_prompt_input

ROOT = Path(__file__).resolve().parent
CAPTURE = ROOT / "capture.jsonl"
PROGRESS = ROOT / "progress.log"

MODEL = "qwen3.8-27b@q3_k_xl"
SNEAK_OBSERVE = "sneak_observe"
HOST_PLACEHOLDER = "<lm-studio-host>"
TIMEOUT_S = 900.0
CHECK_TIMEOUT_S = 10.0
PROBE_MAX_TOKENS = 48
RERUN_MAX_TOKENS = 1024
DIFFICULTY_TIER = 1
REPEATS = 3
CONSECUTIVE_TIMEOUT_LIMIT = 2


class Phase(StrEnum):
    CAPTURE = "capture"
    PROBE = "probe"
    RERUN = "rerun-1024"


IN_SCOPE_CELLS = ("A", "B", "C")
WIDENING_HEADING = "## Evaluation widening (harness only)"
WIDENING: dict[str, str] = {
    "C": (
        "Return exactly 4 effects. At least 2 of them must have a non-null when condition, "
        "and at least one of those conditions must use all or any."
    ),
    "D": (
        "Return exactly 8 effects. At least 5 of them must have a non-null when condition. "
        "Across those conditions, use at least one not, and at least one any nested inside an all. "
        "Include at least one chain, convert or aura effect."
    ),
}

H0_CEILING = 384
BASE_CAP = 512
H1_CAPS = (768, 1024)
H2_CAPS = (1024, 2048)
HEADROOM = 1.5
H1_R_CEILING = 682
LATENCY_GUARD_S = 300.0
MIN_IN_SCOPE_COMPLETED = 9
GATE_EFFECTS = 4
GATE_CALLS = 2

LOGGER_NAME = "isekai_oracle.invention.client"
_IPV4 = re.compile(r"\b\d{1,3}\.\d{1,3}\.\d{1,3}\.\d{1,3}\b")


@dataclasses.dataclass(frozen=True)
class Case:
    """One capture call: which cell it belongs to and the exact prompt it sends."""

    name: str
    cell: str
    motif_id: str
    prompt: str
    lineage: tuple[str, ...]
    widening: str | None


class Usage(logging.Handler):
    """Reads ``model_completion_usage`` off the client's own log line, as evaluate.py did."""

    def __init__(self) -> None:
        super().__init__()
        self.last: dict[str, Any] = {}

    def emit(self, record: logging.LogRecord) -> None:
        if record.msg == "model_completion_usage":
            self.last = {
                "usage": getattr(record, "usage", {}),
                "finish_reason": getattr(record, "finish_reason", None),
            }


class Scrubber:
    """Replaces the live address, and any IPv4-shaped token, with the placeholder."""

    def __init__(self, base_url: str | None) -> None:
        self._literals: list[str] = []
        if base_url:
            trimmed = base_url.rstrip("/")
            self._literals.append(trimmed)
            netloc = urlsplit(trimmed).netloc
            if netloc:
                self._literals.append(netloc)
            host = urlsplit(trimmed).hostname
            if host:
                self._literals.append(host)

    def text(self, value: str) -> str:
        for literal in self._literals:
            value = value.replace(literal, HOST_PLACEHOLDER)
        return _IPV4.sub(HOST_PLACEHOLDER, value)

    def deep(self, value: object) -> object:
        if isinstance(value, str):
            return self.text(value)
        if isinstance(value, Mapping):
            return {self.text(str(key)): self.deep(item) for key, item in value.items()}
        if isinstance(value, list | tuple):
            return [self.deep(item) for item in value]
        return value


def widen(prompt: str, text: str) -> str:
    """The same prompt with one harness-only section appended to its user message.

    ``build_prompt`` is never edited, so no recorded fixture is re-keyed; the
    system message and response schema are carried over unchanged.
    """
    messages = {message["role"]: message["content"] for message in prompt_messages(prompt)}
    response_format = prompt_response_format(prompt)
    if response_format is None:
        msg = "a skill prompt carries its response schema"
        raise ValueError(msg)
    user = f"{messages['user']}\n{WIDENING_HEADING}\n{text}\n"
    return chat_prompt(system=messages["system"], user=user, response_schema=response_format["json_schema"]["schema"])


def _five_kept() -> tuple[Skill, list[Skill]]:
    """Cell B's parent (five effects, three conditional) and the five skills the actor keeps."""
    parent = make_skill(
        [
            make_simple(
                target="verb.strike.power",
                op="mul",
                value=1.03,
                when={"field": "hp_pct", "op": "lt", "value": 40},
            ),
            make_simple(
                target="verb.dodge.cost",
                op="add",
                value=-1.0,
                when={
                    "all": [
                        {"field": "enemies_in_range", "op": "ge", "value": 2},
                        {"field": "exhaustion", "op": "lt", "value": 50},
                    ]
                },
            ),
            make_simple(
                target="verb.strike.range",
                op="add",
                value=8.0,
                when={
                    "any": [
                        {"field": "last_verbs", "op": "eq", "value": ["dodge", "strike", None]},
                        {"not": {"field": "target_kind", "op": "eq", "value": "neutral"}},
                    ]
                },
            ),
            make_chain(**{"from": "dodge", "to": "strike", "window_ms": 400}),
            make_aura(radius=96.0, disposition_delta=0.05, when={"field": "distance", "op": "le", "value": 120}),
        ],
        id="skill:parent-eval",
        name="Answering Lean",
        flavor="Every swing you slip leaves a door open; you learned to walk through it before it shuts.",
        lineage=["skill:ancestor-eval"],
        trigger=DODGE_THEN_STRIKE,
    )
    others = [
        make_skill(
            [make_simple(target="verb.sneak.cost", op="add", value=-1.0)],
            id="skill:kept-1",
            name="Ash-Footed",
            flavor="The dead taught your heels to land where the floor forgets them.",
        ),
        make_skill(
            [make_simple(target="verb.observe.range", op="add", value=16.0)],
            id="skill:kept-2",
            name="Long Look",
            flavor="You read the room the way a carried ghost reads its bearer: slowly, and all at once.",
        ),
        make_skill(
            [make_simple(target="verb.persuade.power", op="mul", value=1.02)],
            id="skill:kept-3",
            name="Borrowed Warmth",
            flavor="A voice that is not wholly yours, and is believed because of it.",
        ),
        make_skill(
            [make_simple(target="resource.will.regen", op="add", value=1.0)],
            id="skill:kept-4",
            name="Second Breath",
            flavor="Something you carried down from the last death breathes for you when you forget.",
        ),
    ]
    return parent, [parent, *others]


def build_cases() -> list[Case]:
    """The twelve calls, round-robin by repeat so cells share the same stretch of server load."""
    base_a = build_prompt(make_prompt_input(motif_id=DODGE_THEN_STRIKE, world_flavor=WORLD_FLAVOR))
    parent, kept = _five_kept()
    base_b = build_prompt(
        make_prompt_input(motif_id=DODGE_THEN_STRIKE, existing_skills=kept, parent=parent, world_flavor=WORLD_FLAVOR)
    )
    lineage_b = (*parent.lineage, parent.id)
    base_sneak = build_prompt(make_prompt_input(motif_id=SNEAK_OBSERVE, world_flavor=WORLD_FLAVOR))
    cells: list[tuple[str, str, str, tuple[str, ...], str | None]] = [
        ("A", DODGE_THEN_STRIKE, base_a, (), None),
        ("B", DODGE_THEN_STRIKE, base_b, lineage_b, None),
        ("C", SNEAK_OBSERVE, widen(base_sneak, WIDENING["C"]), (), WIDENING["C"]),
        ("D", SNEAK_OBSERVE, widen(base_sneak, WIDENING["D"]), (), WIDENING["D"]),
    ]
    return [
        Case(f"{cell}-{repeat}", cell, motif_id, prompt, lineage, widening)
        for repeat in range(1, REPEATS + 1)
        for cell, motif_id, prompt, lineage, widening in cells
    ]


def condition_depth(condition: object) -> int:
    if not isinstance(condition, Mapping):
        return 0
    for key in ("all", "any"):
        children = condition.get(key)
        if isinstance(children, list):
            return 1 + max((condition_depth(child) for child in children), default=0)
    if "not" in condition:
        return 1 + condition_depth(condition["not"])
    return 1


def shape_counts(document: object) -> dict[str, object]:
    """Achieved effect count, conditional-effect count and deepest condition, off the raw reply."""
    effects = document.get("effects") if isinstance(document, Mapping) else None
    if not isinstance(effects, list):
        return {"effect_count": None, "condition_count": None, "max_condition_depth": None, "forms": None}
    whens = [effect.get("when") for effect in effects if isinstance(effect, Mapping)]
    conditional = [when for when in whens if when is not None]
    forms = sorted(
        {str(effect.get("form", "simple")) for effect in effects if isinstance(effect, Mapping)},
    )
    return {
        "effect_count": len(effects),
        "condition_count": len(conditional),
        "max_condition_depth": max((condition_depth(when) for when in conditional), default=0),
        "forms": forms,
    }


def verdicts(case: Case, raw: str, schema: Mapping[str, Any]) -> dict[str, object]:
    """Each rubric layer separately; a lower layer's pass is never promoted."""
    record: dict[str, object] = {}
    try:
        raw_document = json.loads(raw)
    except json.JSONDecodeError as exc:
        record["generation_schema_valid"] = False
        record["parse_error"] = str(exc)
        return record
    record["generation_schema_valid"] = jsonschema.Draft202012Validator(schema).is_valid(raw_document)
    record.update(shape_counts(raw_document))
    provenance = Provenance(
        motif_id=case.motif_id, event_ids=[f"eval:{case.name}"], prompt_hash=prompt_key(case.prompt)
    )
    try:
        document = parse_skill_document(raw, provenance=provenance, lineage=case.lineage)
    except ValueError as exc:
        record["parse_ok"] = False
        record["parse_error"] = str(exc)
        return record
    record["parse_ok"] = True
    validation = validate(document, difficulty_tier=DIFFICULTY_TIER, lineage_depth=len(case.lineage))
    grouped: dict[str, list[str]] = {}
    for error in validation.errors:
        grouped.setdefault(error.code, []).append(f"{error.path}: {error.message}")
    record["engine_accepted"] = validation.accepted is not None
    record["engine_scaled_by"] = validation.scaled_by
    record["engine_power_total"] = validation.power_total
    record["engine_errors"] = grouped
    record["balance_sees_compositional_and_when"] = False
    if validation.accepted is None:
        record["balance_tiers"] = None
        record["balance_accepted"] = None
        return record
    crossing = MotifCrossing(
        actor=f"eval:{case.name}",
        motif_id=case.motif_id,
        score=12.5,
        difficulty_tier=DIFFICULTY_TIER,
        event_ids=(f"eval:{case.name}",),
    )
    tiers = [
        check.check_balance(validation.accepted, dataclasses.replace(crossing, difficulty_tier=tier))
        for tier in balance_tiers(crossing)
    ]
    record["balance_tiers"] = [dataclasses.asdict(verdict) for verdict in tiers]
    record["balance_accepted"] = all(verdict.accepted for verdict in tiers)
    return record


def is_truncated(row: Mapping[str, Any]) -> bool:
    """``finish_reason == length``, or the reply reached the request's cap (pre-registered)."""
    completion = row.get("completion_tokens")
    cap = row.get("max_tokens")
    at_cap = isinstance(completion, int) and isinstance(cap, int) and completion >= cap
    return row.get("finish_reason") == "length" or at_cap


async def call(case: Case, *, base_url: str, max_tokens: int, phase: Phase, usage: Usage) -> dict[str, Any]:
    """One live request and every verdict on what came back."""
    options = {**SKILL_MODEL_OPTIONS, "max_tokens": max_tokens}
    client = LiveModelClient(base_url=base_url, model=MODEL, timeout_s=TIMEOUT_S, request_options=options)
    response_format = prompt_response_format(case.prompt)
    if response_format is None:
        msg = f"{case.name}: a skill prompt carries its response schema"
        raise ValueError(msg)
    schema: Mapping[str, Any] = response_format["json_schema"]["schema"]
    row: dict[str, Any] = {
        "case": case.name,
        "cell": case.cell,
        "phase": phase,
        "in_scope": case.cell in IN_SCOPE_CELLS,
        "motif_id": case.motif_id,
        "lineage": list(case.lineage),
        "widening": case.widening,
        "prompt_hash": prompt_key(case.prompt),
        "prompt_chars": len(case.prompt),
        "model": MODEL,
        "base_url": HOST_PLACEHOLDER,
        "request_options": options,
        "max_tokens": max_tokens,
        "timeout_s": TIMEOUT_S,
        "temperature": client.temperature,
        "schema_name": response_format["json_schema"]["name"],
        "recorded_at": datetime.now(UTC).isoformat(),
    }
    usage.last = {}
    start = time.monotonic()
    raw: str | None = None
    try:
        raw = await client.complete(case.prompt)
    except ModelOutputError as exc:
        row["error_type"] = type(exc).__name__
        row["error"] = str(exc)
        row["partial_response"] = exc.response
        row["generation_schema_valid"] = False
        if isinstance(exc.response, str):
            row["response_hash"] = hashlib.sha256(exc.response.encode()).hexdigest()[:16]
    except (httpx.HTTPError, OSError) as exc:
        row["error_type"] = type(exc).__name__
        row["error"] = str(exc) or repr(exc)
        row["timed_out"] = isinstance(exc, httpx.TimeoutException)
    seconds = time.monotonic() - start
    row["seconds"] = round(seconds, 3)
    observed = usage.last.get("usage") or {}
    row["finish_reason"] = usage.last.get("finish_reason")
    row["usage"] = observed
    row["prompt_tokens"] = observed.get("prompt_tokens")
    row["completion_tokens"] = observed.get("completion_tokens")
    completion = row["completion_tokens"]
    row["tokens_per_second"] = round(completion / seconds, 3) if isinstance(completion, int) and seconds > 0 else None
    row["transport_completed"] = bool(usage.last)
    if raw is not None:
        row["response"] = raw
        row["response_hash"] = hashlib.sha256(raw.encode()).hexdigest()[:16]
        row.update(verdicts(case, raw, schema))
    row["truncated"] = is_truncated(row)
    return row


def read_rows() -> list[dict[str, Any]]:
    if not CAPTURE.exists():
        return []
    return [json.loads(line) for line in CAPTURE.read_text().splitlines() if line.strip()]


def append(row: Mapping[str, Any], scrub: Scrubber) -> None:
    clean = scrub.deep(dict(row))
    with CAPTURE.open("a") as handle:
        handle.write(json.dumps(clean, ensure_ascii=False, default=str) + "\n")
        handle.flush()
    summary = (
        f"{datetime.now(UTC).isoformat()} {row['phase']} {row['case']} finish={row.get('finish_reason')} "
        f"prompt={row.get('prompt_tokens')} completion={row.get('completion_tokens')} "
        f"cap={row.get('max_tokens')} seconds={row.get('seconds')} effects={row.get('effect_count')} "
        f"truncated={row.get('truncated')} error={row.get('error_type')}"
    )
    progress(summary, scrub)


def progress(line: str, scrub: Scrubber) -> None:
    clean = scrub.text(line)
    with PROGRESS.open("a") as handle:
        handle.write(clean + "\n")
        handle.flush()
    print(clean, flush=True)


@dataclasses.dataclass
class Session:
    base_url: str
    scrub: Scrubber
    usage: Usage
    max_calls: int | None


async def run_all(session: Session, todo: Sequence[tuple[Case, int, Phase]]) -> int:
    """Sequential calls; stops after two consecutive timeouts or ``--max-calls``."""
    consecutive = _trailing_timeouts(read_rows())
    made = 0
    for case, max_tokens, phase in todo:
        if consecutive >= CONSECUTIVE_TIMEOUT_LIMIT:
            progress(f"stopping: {consecutive} consecutive timeouts", session.scrub)
            return 3
        if session.max_calls is not None and made >= session.max_calls:
            break
        progress(f"start {phase} {case.name} cap={max_tokens}", session.scrub)
        row = await call(case, base_url=session.base_url, max_tokens=max_tokens, phase=phase, usage=session.usage)
        append(row, session.scrub)
        made += 1
        consecutive = consecutive + 1 if row.get("timed_out") else 0
    remaining = len(todo) - made
    progress(f"made {made} call(s); {remaining} remaining in this mode", session.scrub)
    return 0


def _trailing_timeouts(rows: Sequence[Mapping[str, Any]]) -> int:
    count = 0
    for row in reversed(rows):
        if not row.get("timed_out"):
            break
        count += 1
    return count


def capture_todo(cases: Sequence[Case]) -> list[tuple[Case, int, Phase]]:
    done = {row["case"] for row in read_rows() if row.get("phase") == Phase.CAPTURE}
    return [(case, BASE_CAP, Phase.CAPTURE) for case in cases if case.name not in done]


def rerun_todo(cases: Sequence[Case]) -> list[tuple[Case, int, Phase]]:
    rows = read_rows()
    truncated = {
        row["case"]
        for row in rows
        if row.get("phase") == Phase.CAPTURE and row.get("in_scope") and row.get("truncated")
    }
    done = {row["case"] for row in rows if row.get("phase") == Phase.RERUN}
    return [(case, RERUN_MAX_TOKENS, Phase.RERUN) for case in cases if case.name in truncated - done]


def decide(rows: Sequence[Mapping[str, Any]]) -> dict[str, object]:
    """The pre-registered rule, applied mechanically. Repetition loops are a manual H3 check."""
    capture = [row for row in rows if row.get("phase") == Phase.CAPTURE]
    in_scope = [row for row in capture if row.get("in_scope") and row.get("transport_completed")]
    reruns = {row["case"]: row for row in rows if row.get("phase") == Phase.RERUN}
    truncated = [row for row in in_scope if row.get("truncated")]
    t = len(truncated)
    m = max((int(row["completion_tokens"]) for row in in_scope if row.get("completion_tokens") is not None), default=0)
    cell_c = [row for row in capture if row.get("cell") == "C"]
    widened = sum(1 for row in cell_c if (row.get("effect_count") or 0) >= GATE_EFFECTS)
    gate = widened >= GATE_CALLS
    rates = [float(row["tokens_per_second"]) for row in rows if row.get("tokens_per_second")]
    slowest = min(rates) if rates else None
    stop_at_cap = [row["case"] for row in rows if row.get("finish_reason") == "stop" and is_truncated(row)]
    result: dict[str, object] = {
        "in_scope_completed": len(in_scope),
        "T": t,
        "truncated_cases": [row["case"] for row in truncated],
        "M": m,
        "cell_c_widened_calls": widened,
        "validity_gate": gate,
        "slowest_tokens_per_second": slowest,
        "stop_at_cap_rows": stop_at_cap,
    }
    if len(in_scope) < MIN_IN_SCOPE_COMPLETED:
        result["outcome"] = "Insufficient"
    elif t == 0 and not gate:
        result["outcome"] = "INCONCLUSIVE"
    elif t == 0 and m <= H0_CEILING:
        result["outcome"] = "H0"
    elif t == 0:
        result["outcome"] = _sized_outcome(result, m, slowest)
    else:
        missing = [row["case"] for row in truncated if row["case"] not in reruns]
        rerun_rows = [reruns[row["case"]] for row in truncated if row["case"] in reruns]
        if missing:
            result["outcome"] = "PENDING_RERUN"
            result["rerun_missing"] = missing
        elif any(is_truncated(row) or not row.get("transport_completed") for row in rerun_rows):
            result["outcome"] = "H3"
        else:
            r = max(m, *(int(row["completion_tokens"]) for row in rerun_rows))
            result["outcome"] = _sized_outcome(result, r, slowest)
    return result


def _sized_outcome(result: dict[str, object], r: int, slowest: float | None) -> str:
    """H1 if a cap of 768 or 1024 gives 1.5x headroom over R within the latency guard; else H2."""
    result["R"] = r
    if r <= H1_R_CEILING:
        cap = next(value for value in H1_CAPS if value >= HEADROOM * r)
        latency = cap / slowest if slowest else None
        result["h1_cap"] = cap
        result["h1_cap_latency_s"] = round(latency, 1) if latency is not None else None
        if latency is not None and latency <= LATENCY_GUARD_S:
            return "H1"
    retry = next((value for value in H2_CAPS if value >= HEADROOM * r), None)
    result["h2_retry_cap"] = retry
    return "H2" if retry is not None else "NO_RULE_BRANCH"


async def check_models(base_url: str) -> int:
    try:
        async with httpx.AsyncClient(timeout=CHECK_TIMEOUT_S) as client:
            response = await client.get(f"{base_url.rstrip('/')}/models")
        response.raise_for_status()
        served = [str(item.get("id")) for item in response.json().get("data", [])]
    except (httpx.HTTPError, ValueError) as exc:
        print(f"unreachable: {type(exc).__name__}", file=sys.stderr)
        return 2
    if MODEL not in served:
        print(f"model {MODEL} is not served; served: {served}", file=sys.stderr)
        return 2
    print(f"ok: {MODEL} served ({len(served)} model(s) listed)")
    return 0


async def probe(session: Session, case: Case) -> int:
    """The deferred-premise check; prints, never writes ``capture.jsonl``."""
    row = await call(
        case, base_url=session.base_url, max_tokens=PROBE_MAX_TOKENS, phase=Phase.PROBE, usage=session.usage
    )
    completion = row.get("completion_tokens")
    raised_with_partial = row.get("error_type") == "ModelOutputError" and isinstance(row.get("partial_response"), str)
    report = {
        "finish_reason": row.get("finish_reason"),
        "usage": row.get("usage"),
        "raised_model_output_error_with_partial": raised_with_partial,
        "partial_response_chars": len(row["partial_response"]) if raised_with_partial else None,
        "seconds": row.get("seconds"),
    }
    print(json.dumps(session.scrub.deep(report), ensure_ascii=False))
    holds = row.get("finish_reason") == "length" and isinstance(completion, int) and raised_with_partial
    print("premise holds" if holds else "premise MISMATCH")
    return 0 if holds else 4


def dry_run(cases: Sequence[Case]) -> int:
    for case in cases:
        messages = {message["role"]: message["content"] for message in prompt_messages(case.prompt)}
        print(
            json.dumps(
                {
                    "case": case.name,
                    "cell": case.cell,
                    "motif_id": case.motif_id,
                    "prompt_key": prompt_key(case.prompt),
                    "prompt_chars": len(case.prompt),
                    "system_chars": len(messages["system"]),
                    "user_chars": len(messages["user"]),
                    "lineage": list(case.lineage),
                    "widening": case.widening,
                },
                ensure_ascii=False,
            )
        )
    return 0


def _parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    mode = parser.add_mutually_exclusive_group(required=True)
    for flag in ("--check", "--dry-run", "--probe", "--run", "--rerun-truncated", "--decide"):
        mode.add_argument(flag, action="store_true")
    parser.add_argument("--base-url", help="OpenAI-compatible base URL; else ORACLE_MODEL_BASE_URL")
    parser.add_argument("--max-calls", type=int, help="stop after this many live calls (resume later)")
    return parser


def _attach_usage() -> Usage:
    usage = Usage()
    logger = logging.getLogger(LOGGER_NAME)
    logger.setLevel(logging.INFO)
    logger.addHandler(usage)
    return usage


async def preflight(session: Session, cases: Sequence[Case]) -> int:
    """Require the model check and deferred-premise probe before live work."""
    check_status = await check_models(session.base_url)
    if check_status != 0:
        return check_status
    probe_case = next(case for case in cases if case.cell == "A")
    return await probe(session, probe_case)


async def gated_run(session: Session, cases: Sequence[Case], todo: Sequence[tuple[Case, int, Phase]]) -> int:
    """Run live capture only after the model check and deferred-premise probe pass."""
    preflight_status = await preflight(session, cases)
    if preflight_status != 0:
        return preflight_status
    return await run_all(session, todo)


def main(argv: Sequence[str] | None = None) -> int:
    args = _parser().parse_args(argv)
    cases = build_cases()
    if args.dry_run:
        return dry_run(cases)
    if args.decide:
        print(json.dumps(decide(read_rows()), indent=2))
        return 0
    base_url: str | None = args.base_url or os.environ.get("ORACLE_MODEL_BASE_URL")
    if not base_url:
        print(
            "needs operator: host is DHCP; set ORACLE_MODEL_BASE_URL or pass --base-url to a reachable model",
            file=sys.stderr,
        )
        return 2
    if args.check:
        return asyncio.run(check_models(base_url))
    session = Session(base_url=base_url, scrub=Scrubber(base_url), usage=_attach_usage(), max_calls=args.max_calls)
    if args.probe:
        return asyncio.run(preflight(session, cases))
    todo = capture_todo(cases) if args.run else rerun_todo(cases)
    return asyncio.run(gated_run(session, cases, todo))


if __name__ == "__main__":
    raise SystemExit(main())
