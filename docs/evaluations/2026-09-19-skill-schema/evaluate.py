import argparse
import asyncio
import dataclasses
import hashlib
import json
import logging
import os
import re
import time
import jsonschema
from collections.abc import Mapping
from datetime import UTC, datetime
from pathlib import Path
from typing import Any
from urllib.parse import urlsplit

from isekai_oracle.balance import check
from isekai_oracle.contract.skill import Provenance, Skill
from isekai_oracle.contract.event import EventCtx
from isekai_oracle.invention.client import LiveModelClient
from isekai_oracle.invention.parse import parse_skill_document, strip_wrapper
from isekai_oracle.invention.service import balance_tiers
from isekai_oracle.motifs.loader import shipped_motif
from isekai_oracle.motifs.tracker import MotifCrossing
from isekai_oracle.skills.validator import validate


ROOT = Path(__file__).resolve().parent
# An unmigrated private copy of the scrubber and usage reader. The maintained one is
# isekai_oracle.invention.evaluation, which 2026-10-05-completion-budget/capture.py now imports.
HOST_PLACEHOLDER = "<lm-studio-host>"
ORACLE_MODEL_BASE_URL = "ORACLE_MODEL_BASE_URL"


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


def _error_messages(errors: list[Any]) -> list[str]:
    return [str(error) for error in errors]


def _motif_verbs(motif_id: str) -> list[str]:
    motif = shipped_motif(motif_id)
    pattern = motif.pattern
    if hasattr(pattern, "verb"):
        return [pattern.verb.value]
    return [step.verb.value for step in pattern.steps]


def _condition_fields(document: Any) -> list[str]:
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


def _json_safe(value: Any) -> Any:
    if dataclasses.is_dataclass(value) and not isinstance(value, type):
        return dataclasses.asdict(value)
    if isinstance(value, Mapping):
        return {str(key): _json_safe(item) for key, item in value.items()}
    if isinstance(value, (list, tuple)):
        return [_json_safe(item) for item in value]
    return value


def _resolve_host(parser: argparse.ArgumentParser, arg: str | None) -> str:
    host = arg or os.environ.get(ORACLE_MODEL_BASE_URL)
    if not host:
        parser.error(
            f"no host argument and {ORACLE_MODEL_BASE_URL} is unset "
            "(the host is on DHCP; confirm it first); "
            "expected: label [host] model cases"
        )
    return host


def _scrub(text: str, host: str) -> str:
    # urlsplit().hostname is lowercased, so match case-insensitively.
    live_host = urlsplit(host).hostname or host
    return re.sub(re.escape(live_host), HOST_PLACEHOLDER, text, flags=re.IGNORECASE)


async def main() -> None:
    parser = argparse.ArgumentParser(
        description="Replay a cases file against a live model and write a capture.",
        epilog=(
            "cases resolves against this directory, e.g. cases-current.json "
            "(written by prepare.py) or cases-typed.json (the final-revision inputs)."
        ),
    )
    parser.add_argument("label", help="capture name; writes <label>.jsonl here")
    parser.add_argument(
        "host",
        nargs="?",
        help=f"OpenAI-compatible base URL; else {ORACLE_MODEL_BASE_URL}",
    )
    parser.add_argument("model", help="model id")
    parser.add_argument("cases", help="cases file, relative to this directory")
    args = parser.parse_args()
    label, host, model = args.label, _resolve_host(parser, args.host), args.model
    cases_path = ROOT / args.cases
    out = ROOT / f"{label}.jsonl"
    if out.exists():
        raise SystemExit(f"refusing to append to existing capture: {out}")
    metrics = Metrics()
    logger = logging.getLogger("isekai_oracle.invention.client")
    logger.setLevel(logging.INFO)
    logger.addHandler(metrics)
    cases = json.loads(cases_path.read_text())

    for case in cases:
        metrics.last = {}
        start = time.monotonic()
        client = LiveModelClient(
            base_url=host,
            model=model,
            request_options=case["request_options"],
            timeout_s=180,
        )
        prompt = case["prompt"]
        record: dict[str, Any] = {
            "case": case["case"],
            "kind": case["kind"],
            "group": case["group"],
            "model": model,
            "base_url": _scrub(host, host),
            "motif_id": case["motif_id"],
            "motif_verbs": _motif_verbs(case["motif_id"]),
            "difficulty_tier": case["difficulty_tier"],
            "event_ids": case["event_ids"],
            "lineage": case["lineage"],
            "taught_by": case["taught_by"],
            "prompt": prompt,
            "prompt_hash": case["prompt_hash"],
            "request_options": case["request_options"],
            "response_format": case["response_format"],
            "recorded_at": datetime.now(UTC).isoformat(),
        }
        raw: str | None = None
        try:
            raw = await client.complete(prompt)
            record["model_seconds"] = round(time.monotonic() - start, 3)
            record["response"] = raw
            record["response_hash"] = hashlib.sha256(raw.encode()).hexdigest()[:16]
            raw_document = json.loads(raw)
            record["generation_schema_valid"] = jsonschema.Draft202012Validator(case["response_format"]["json_schema"]["schema"]).is_valid(raw_document)
            record["raw_document"] = raw_document
            record["raw_top_level_keys"] = sorted(raw_document) if isinstance(raw_document, dict) else None
            provenance = Provenance(
                motif_id=case["motif_id"],
                event_ids=case["event_ids"],
                prompt_hash=case["prompt_hash"],
                taught_by=case["taught_by"],
            )
            document = parse_skill_document(
                raw,
                provenance=provenance,
                lineage=case["lineage"],
            )
            record["parse_ok"] = True
            record["parsed_document"] = document
            condition_fields = sorted(set(_condition_fields(document.get("effects", []))))
            record["condition_fields"] = condition_fields
            record["unknown_condition_fields"] = sorted(
                field for field in condition_fields if field not in EventCtx.model_fields
            )
            record["conditions_valid"] = not record["unknown_condition_fields"]
            try:
                Skill.model_validate(document)
            except Exception as exc:  # pydantic's concrete exception is intentionally summarized
                record["direct_schema_valid"] = False
                record["direct_schema_error"] = str(exc)
            else:
                record["direct_schema_valid"] = True

            validation = validate(
                document,
                difficulty_tier=case["difficulty_tier"],
                lineage_depth=len(case["lineage"]),
            )
            grouped: dict[str, list[str]] = {}
            for error in validation.errors:
                grouped.setdefault(error.code, []).append(f"{error.path}: {error.message}")
            record["validator_accepted"] = validation.accepted is not None
            record["validator_scaled_by"] = validation.scaled_by
            record["validator_power_total"] = validation.power_total
            record["validator_errors"] = grouped
            record["schema_valid"] = not grouped.get("schema")
            record["clamp_valid"] = not grouped.get("clamp")
            record["budget_valid"] = not grouped.get("budget_unreachable")
            record["forbidden_ops_valid"] = not grouped.get("forbidden_op")

            if validation.accepted is not None:
                crossing = MotifCrossing(
                    actor=f"eval:{case['case']}",
                    motif_id=case["motif_id"],
                    score=12.5,
                    difficulty_tier=case["difficulty_tier"],
                    event_ids=tuple(case["event_ids"]),
                )
                verdicts = []
                for tier in balance_tiers(crossing):
                    verdict = check.check_balance(validation.accepted, dataclasses.replace(crossing, difficulty_tier=tier))
                    verdicts.append(_json_safe(verdict))
                record["balance_tiers"] = verdicts
                record["balance_accepted"] = all(item["code"] == "balance_accepted" for item in verdicts)
            else:
                record["balance_tiers"] = None
                record["balance_accepted"] = None
        except Exception as exc:
            record["parse_ok"] = False if raw is None else record.get("parse_ok", False)
            record["error"] = str(exc)
            response = getattr(exc, "response", None)
            if isinstance(response, str):
                record["partial_response"] = response
                record["generation_schema_valid"] = False
                record["model_seconds"] = round(time.monotonic() - start, 3)
        record.update(metrics.last)
        record["seconds"] = round(time.monotonic() - start, 3)
        with out.open("a") as handle:
            handle.write(_scrub(json.dumps(record, ensure_ascii=False, default=str), host) + "\n")
        summary = {
            key: value
            for key, value in record.items()
            if key not in {"prompt", "response_format", "raw_document", "parsed_document", "response"}
        }
        print(_scrub(json.dumps(summary, ensure_ascii=False, default=str), host), flush=True)


asyncio.run(main())
