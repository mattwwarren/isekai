"""Run cases.json against one endpoint through the production client and grade every layer.

Run from ``oracle/`` (this makes live model calls; nothing in the test suite does):
    uv run python ../docs/evaluations/2026-09-24-bonsai/evaluate.py <label> <base_url> <model> \
        [--options JSON] [--only skill|npc]

``--options`` is merged over each case's production request options. Use it only for the
backend knob probe.py selected (for example turning reasoning off on llama-server); the
merged options are recorded on every row, so a capture never hides that it differed from
production.

Skill rows are graded exactly as the 2026-09-19 skill-schema evaluation graded them: generation
schema, engine schema, validator (clamps, budget), live conditions, balance at both required
tiers. NPC rows get the mechanical checks of the 2026-09-19 NPC evaluation plus heuristic flags
for manual review (stage directions, name prefix). A flag is a pointer for the reviewer, never
a verdict (see ../README.md).
"""

import argparse
import asyncio
import dataclasses
import hashlib
import json
import logging
import re
import time
from collections.abc import Mapping
from datetime import UTC, datetime
from pathlib import Path
from typing import Any

import jsonschema
from isekai_oracle.balance import check
from isekai_oracle.contract.event import EventCtx
from isekai_oracle.contract.skill import Provenance, Skill
from isekai_oracle.core.config import settings
from isekai_oracle.invention.client import LiveModelClient
from isekai_oracle.invention.parse import parse_skill_document
from isekai_oracle.invention.service import balance_tiers
from isekai_oracle.motifs.tracker import MotifCrossing
from isekai_oracle.skills.validator import validate

ROOT = Path(__file__).resolve().parent
LAST_VERBS_LEN = 3
STAGE_DIRECTION = re.compile(r"\*[^*]+\*|^\s*\(|\[[^\]]+\]")


class Metrics(logging.Handler):
    def __init__(self) -> None:
        super().__init__()
        self.last: dict[str, Any] = {}

    def emit(self, record: logging.LogRecord) -> None:
        if record.msg == "model_completion_usage":
            self.last = {
                "usage": getattr(record, "usage", {}),
                "finish_reason": getattr(record, "finish_reason", None),
            }


def _condition_fields(document: object) -> list[str]:
    fields: list[str] = []
    if isinstance(document, Mapping):
        if isinstance(document.get("field"), str):
            fields.append(document["field"])
        for value in document.values():
            fields.extend(_condition_fields(value))
    elif isinstance(document, list):
        for value in document:
            fields.extend(_condition_fields(value))
    return fields


def _live_conditions(document: object) -> bool:
    """False when a ``last_verbs`` leaf compares the verb history with something it can never equal."""
    if isinstance(document, Mapping):
        if document.get("field") == "last_verbs":
            value = document.get("value")
            op = document.get("op")
            if op in {"eq", "ne"} and not (isinstance(value, list) and len(value) == LAST_VERBS_LEN):
                return False
            if op == "in" and not (
                isinstance(value, list)
                and all(isinstance(item, list) and len(item) == LAST_VERBS_LEN for item in value)
            ):
                return False
        return all(_live_conditions(value) for value in document.values())
    if isinstance(document, list):
        return all(_live_conditions(value) for value in document)
    return True


def _json_safe(value: object) -> object:
    if dataclasses.is_dataclass(value) and not isinstance(value, type):
        return dataclasses.asdict(value)
    if isinstance(value, Mapping):
        return {str(key): _json_safe(item) for key, item in value.items()}
    if isinstance(value, (list, tuple)):
        return [_json_safe(item) for item in value]
    return value


def grade_skill(case: dict[str, Any], raw: str, record: dict[str, Any]) -> None:
    raw_document = json.loads(raw)
    record["generation_schema_valid"] = jsonschema.Draft202012Validator(
        case["response_format"]["json_schema"]["schema"]
    ).is_valid(raw_document)
    record["raw_document"] = raw_document
    provenance = Provenance(
        motif_id=case["motif_id"],
        event_ids=case["event_ids"],
        prompt_hash=case["prompt_hash"],
        taught_by=case["taught_by"],
    )
    document = parse_skill_document(raw, provenance=provenance, lineage=case["lineage"])
    record["parsed_document"] = document
    fields = sorted(set(_condition_fields(document.get("effects", []))))
    record["condition_fields"] = fields
    record["conditions_valid"] = all(field in EventCtx.model_fields for field in fields)
    record["conditions_live"] = _live_conditions(document.get("effects", []))
    try:
        Skill.model_validate(document)
    except Exception as exc:  # pydantic's concrete exception is summarized, not re-raised
        record["direct_schema_valid"] = False
        record["direct_schema_error"] = str(exc)
    else:
        record["direct_schema_valid"] = True

    validation = validate(document, difficulty_tier=case["difficulty_tier"], lineage_depth=len(case["lineage"]))
    grouped: dict[str, list[str]] = {}
    for error in validation.errors:
        grouped.setdefault(error.code, []).append(f"{error.path}: {error.message}")
    record["validator_accepted"] = validation.accepted is not None
    record["validator_errors"] = grouped
    record["balance_accepted"] = None
    if validation.accepted is not None:
        crossing = MotifCrossing(
            actor=f"eval:{case['case']}",
            motif_id=case["motif_id"],
            score=12.5,
            difficulty_tier=case["difficulty_tier"],
            event_ids=tuple(case["event_ids"]),
        )
        verdicts = [
            check.check_balance(validation.accepted, dataclasses.replace(crossing, difficulty_tier=tier))
            for tier in balance_tiers(crossing)
        ]
        record["balance_tiers"] = [_json_safe(verdict) for verdict in verdicts]
        record["balance_accepted"] = all(verdict.code == "balance_accepted" for verdict in verdicts)


def grade_npc(case: dict[str, Any], raw: str, record: dict[str, Any]) -> None:
    facts = case["facts"]
    text = raw
    if case["kind"] == "backfill":
        try:
            document = json.loads(raw)
        except json.JSONDecodeError:
            document = None
        record["json_one_text_key"] = isinstance(document, dict) and sorted(document) == ["text"]
        text = document["text"] if record["json_one_text_key"] and isinstance(document, dict) else raw
        record["names_deceased"] = facts["dead_name"] in text
    record["text"] = text
    record["chars"] = len(text)
    record["within_length"] = 0 < len(text.strip()) <= facts["max_chars"]
    record["valid"] = record["within_length"] and all(
        record.get(key, True) for key in ("json_one_text_key", "names_deceased")
    )
    # Heuristics for the manual pass; they never change "valid".
    record["flag_stage_direction"] = bool(STAGE_DIRECTION.search(text))
    record["flag_name_prefix"] = text.lstrip().startswith(f"{facts['speaker_name']}:")


async def main() -> None:
    parser = argparse.ArgumentParser()
    parser.add_argument("label")
    parser.add_argument("base_url")
    parser.add_argument("model")
    parser.add_argument("--options", default="{}", help="JSON merged over each case's request options")
    parser.add_argument("--only", choices=["skill", "npc"])
    parser.add_argument("--cases", default="cases.json")
    args = parser.parse_args()

    out = ROOT / f"{args.label}.jsonl"
    if out.exists():
        message = f"refusing to append to existing capture: {out}"
        raise SystemExit(message)
    override: dict[str, Any] = json.loads(args.options)
    metrics = Metrics()
    logger = logging.getLogger("isekai_oracle.invention.client")
    logger.setLevel(logging.INFO)
    logger.addHandler(metrics)

    cases: list[dict[str, Any]] = json.loads((ROOT / args.cases).read_text())
    for case in cases:
        is_skill = "response_format" in case
        if args.only and args.only != ("skill" if is_skill else "npc"):
            continue
        options = {**case["request_options"], **override}
        client = LiveModelClient(
            base_url=args.base_url,
            model=args.model,
            request_options=options,
            timeout_s=300,
            temperature=settings.oracle_model_temperature,
        )
        record: dict[str, Any] = {
            key: case[key] for key in ("case", "group", "kind", "prompt_hash") if key in case
        } | {
            "model": args.model,
            "base_url": args.base_url,
            "request_options": options,
            "options_override": override,
            "temperature": settings.oracle_model_temperature,
            "prompt": case["prompt"],
            "recorded_at": datetime.now(UTC).isoformat(),
        }
        metrics.last = {}
        start = time.monotonic()
        try:
            raw = await client.complete(case["prompt"])
            record["model_seconds"] = round(time.monotonic() - start, 3)
            record["response"] = raw
            record["response_hash"] = hashlib.sha256(raw.encode()).hexdigest()[:16]
            (grade_skill if is_skill else grade_npc)(case, raw, record)
        except Exception as exc:  # every failure is a result to record, not a reason to stop the batch
            record["model_seconds"] = round(time.monotonic() - start, 3)
            record["error"] = f"{type(exc).__name__}: {exc}"
            partial = getattr(exc, "response", None)
            if isinstance(partial, str):
                record["partial_response"] = partial
        record.update(metrics.last)
        with out.open("a") as handle:
            handle.write(json.dumps(record, ensure_ascii=False, default=str) + "\n")
        shown = {k: v for k, v in record.items() if k not in {"prompt", "raw_document", "parsed_document", "response"}}
        print(json.dumps(shown, ensure_ascii=False, default=str), flush=True)


asyncio.run(main())
