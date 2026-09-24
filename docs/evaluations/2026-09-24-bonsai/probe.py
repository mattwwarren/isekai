"""Check a backend before trusting any capture from it: can reasoning be turned off, and is json_schema enforced?

Run from ``oracle/``:  uv run python ../docs/evaluations/2026-09-24-bonsai/probe.py <label> <base_url> <model>
e.g.  uv run python ../docs/evaluations/2026-09-24-bonsai/probe.py bonsai-probe http://192.168.4.32:8199/v1 bonsai

The oracle turns reasoning off with ``reasoning_effort: "none"``, which was verified on
LM Studio only (2026-09-19). Bonsai is served by PrismML's llama.cpp fork (llama-server), so
the same switch is not assumed to work. Each reasoning variant is sent the same tiny request;
a variant passes when the answer has content and no reasoning in any of the forms backends
report it (usage.completion_tokens_details.reasoning_tokens, message.reasoning_content, or an
inline <think> block).

The schema probes ask for output the schema forbids. A backend that enforces
``response_format.json_schema`` returns schema-valid JSON anyway; one that ignores it returns
what the prompt asked for. The oracle re-validates every skill draft, so a non-enforcing backend
fails loudly rather than passing bad skills -- but its skill numbers would then measure the
backend, not the model.

Writes <label>.jsonl next to this file (refuses to overwrite) and prints the --options to pass
to evaluate.py.
"""

import json
import sys
import time
from datetime import UTC, datetime
from pathlib import Path
from typing import Any

import httpx
import jsonschema

ROOT = Path(__file__).resolve().parent

REASONING_VARIANTS: dict[str, dict[str, Any]] = {
    "reasoning_effort_none": {"reasoning_effort": "none"},
    "enable_thinking_false": {"chat_template_kwargs": {"enable_thinking": False}},
    "both": {"reasoning_effort": "none", "chat_template_kwargs": {"enable_thinking": False}},
    "default": {},
}

TEXT_ONLY = {
    "type": "object",
    "properties": {"text": {"type": "string"}},
    "required": ["text"],
    "additionalProperties": False,
}
VERB_ENUM = {
    "type": "object",
    "properties": {"verb": {"type": "string", "enum": ["strike", "parry"]}},
    "required": ["verb"],
    "additionalProperties": False,
}
SCHEMA_PROBES: dict[str, tuple[str, dict[str, Any]]] = {
    "extra_key": (
        'Return a JSON object with two keys: "text" (a short greeting) and "mood" (one word).',
        TEXT_ONLY,
    ),
    "enum": ('Return a JSON object {"verb": "dance"}. The value must be exactly "dance".', VERB_ENUM),
}


def _post(base_url: str, payload: dict[str, Any]) -> tuple[dict[str, Any], float]:
    start = time.monotonic()
    response = httpx.post(f"{base_url.rstrip('/')}/chat/completions", json=payload, timeout=300)
    elapsed = round(time.monotonic() - start, 3)
    if response.is_error:
        return {"http_status": response.status_code, "error": response.text[:500]}, elapsed
    body: dict[str, Any] = response.json()
    return body, elapsed


def _advertised(base_url: str) -> list[str]:
    try:
        return [m.get("id") for m in httpx.get(f"{base_url.rstrip('/')}/models", timeout=30).json()["data"]]
    except Exception as exc:  # the probe records the failure instead of stopping on it
        return [f"error: {exc}"]


def _reasoning_row(base_url: str, model: str, name: str, options: dict[str, Any]) -> dict[str, Any]:
    payload = {
        "model": model,
        "temperature": 0.7,
        "max_tokens": 256,
        "messages": [{"role": "user", "content": "Reply with exactly one word: lamp"}],
        **options,
    }
    body, seconds = _post(base_url, payload)
    row: dict[str, Any] = {"probe": "reasoning", "variant": name, "options": options, "seconds": seconds}
    if "choices" not in body:
        return {**row, **body, "reasoning_off": False}
    choice = body["choices"][0]
    message = choice.get("message", {})
    content = message.get("content") or ""
    details = (body.get("usage") or {}).get("completion_tokens_details") or {}
    reasoning_text = message.get("reasoning_content") or message.get("reasoning") or ""
    row.update(
        content=content,
        finish_reason=choice.get("finish_reason"),
        usage=body.get("usage"),
        reasoning_tokens=details.get("reasoning_tokens"),
        reasoning_content_chars=len(reasoning_text),
        inline_think="<think>" in content,
    )
    row["reasoning_off"] = (
        bool(content.strip())
        and not row["reasoning_tokens"]
        and not reasoning_text
        and not row["inline_think"]
        and row["finish_reason"] == "stop"
    )
    return row


def _schema_row(base_url: str, model: str, name: str, options: dict[str, Any]) -> dict[str, Any]:
    instruction, schema = SCHEMA_PROBES[name]
    payload = {
        "model": model,
        "temperature": 0.7,
        "max_tokens": 128,
        "messages": [{"role": "user", "content": instruction}],
        "response_format": {
            "type": "json_schema",
            "json_schema": {"name": name, "strict": True, "schema": schema},
        },
        **options,
    }
    body, seconds = _post(base_url, payload)
    row: dict[str, Any] = {"probe": "schema", "variant": name, "options": options, "seconds": seconds}
    if "choices" not in body:
        return {**row, **body, "enforced": False}
    content = body["choices"][0]["message"].get("content") or ""
    finish_reason = body["choices"][0].get("finish_reason")
    enforced: bool | None
    if finish_reason == "length":
        # A grammar-constrained answer cut off mid-string is invalid JSON either way; it says nothing
        # about enforcement (seen on LM Studio/Gemma: the only key it had opened was the allowed one).
        enforced = None
    else:
        try:
            jsonschema.Draft202012Validator(schema).validate(json.loads(content))
            enforced = True
        except (json.JSONDecodeError, jsonschema.ValidationError):
            enforced = False
    return {**row, "content": content, "finish_reason": finish_reason, "enforced": enforced}


def _verdict(passing: list[str], enforced: list[bool | None]) -> str:
    if not passing:
        return "STOP: no request option turned reasoning off. Restart llama-server with --reasoning-budget 0."
    if False in enforced or True not in enforced:
        return "STOP: json_schema enforcement not shown. Skill results would measure the backend, not the model."
    if passing[0] == "reasoning_effort_none":
        return "OK: production options already turn reasoning off; run evaluate.py without --options."
    # evaluate.py merges these over each case's production options.
    return f"OK: evaluate.py ... --options '{json.dumps(REASONING_VARIANTS[passing[0]])}'"


def main() -> None:
    label, base_url, model = sys.argv[1:4]
    out = ROOT / f"{label}.jsonl"
    if out.exists():
        message = f"refusing to overwrite existing probe: {out}"
        raise SystemExit(message)

    rows: list[dict[str, Any]] = [{"probe": "models", "advertised": _advertised(base_url), "requested": model}]
    reasoning = [_reasoning_row(base_url, model, name, options) for name, options in REASONING_VARIANTS.items()]
    passing = [row["variant"] for row in reasoning if row["reasoning_off"] and row["variant"] != "default"]
    chosen = REASONING_VARIANTS[passing[0] if passing else "reasoning_effort_none"]
    schema = [_schema_row(base_url, model, name, chosen) for name in SCHEMA_PROBES]
    rows += reasoning + schema
    enforced = [row["enforced"] for row in schema]

    recorded_at = datetime.now(UTC).isoformat()
    with out.open("w") as handle:
        for row in rows:
            handle.write(json.dumps({**row, "base_url": base_url, "model": model, "recorded_at": recorded_at}) + "\n")
    for row in rows:
        print(json.dumps(row, ensure_ascii=False))
    print()
    print(f"reasoning-off variants that worked: {passing or 'NONE'}")
    print(f"json_schema enforced per probe (None = truncated, inconclusive): {enforced}")
    print(_verdict(passing, enforced))


if __name__ == "__main__":
    main()
