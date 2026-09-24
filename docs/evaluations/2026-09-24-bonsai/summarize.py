"""Roll captures up per layer so no layer's pass is read as a higher layer's.

Run from anywhere:  python3 summarize.py qwen.jsonl bonsai.jsonl gemma.jsonl
"""

import json
import statistics
import sys
from pathlib import Path
from typing import Any

SKILL_LAYERS = (
    ("answered", lambda r: "response" in r),
    ("generation schema", lambda r: r.get("generation_schema_valid") is True),
    ("engine schema", lambda r: r.get("direct_schema_valid") is True),
    ("validator (clamps, budget)", lambda r: r.get("validator_accepted") is True),
    ("known condition fields", lambda r: r.get("conditions_valid") is True),
    ("live conditions", lambda r: r.get("conditions_live") is True),
    ("balance, both tiers", lambda r: r.get("balance_accepted") is True),
)
NPC_LAYERS = (
    ("answered", lambda r: "response" in r),
    ("mechanical checks", lambda r: r.get("valid") is True),
    ("flagged: stage direction", lambda r: r.get("flag_stage_direction") is True),
    ("flagged: name prefix", lambda r: r.get("flag_name_prefix") is True),
)


def _median(values: list[float]) -> str:
    return f"{statistics.median(values):.2f}" if values else "-"


def _block(title: str, rows: list[dict[str, Any]], layers: tuple[tuple[str, Any], ...]) -> list[str]:
    if not rows:
        return []
    lines = [f"  {title} ({len(rows)} requests)"]
    lines += [f"    {name}: {sum(1 for r in rows if test(r))}/{len(rows)}" for name, test in layers]
    seconds = [r["model_seconds"] for r in rows if "response" in r]
    completion = [r["usage"]["completion_tokens"] for r in rows if (r.get("usage") or {}).get("completion_tokens")]
    reasoning = sum(
        ((r.get("usage") or {}).get("completion_tokens_details") or {}).get("reasoning_tokens") or 0 for r in rows
    )
    lines.append(f"    median seconds: {_median(seconds)} | median completion tokens: {_median(completion)}")
    length_stops = sum(r.get("finish_reason") == "length" for r in rows)
    lines.append(f"    reasoning tokens, total: {reasoning} | length stops: {length_stops}")
    errors = sorted({r["error"].split(":")[0] for r in rows if "error" in r})
    if errors:
        lines.append(f"    errors: {', '.join(errors)}")
    groups: dict[str, set[str]] = {}
    for r in rows:
        if "response_hash" in r:
            groups.setdefault(r.get("group", r["case"]), set()).add(r["response_hash"])
    lines.append("    distinct answers per prompt: " + ", ".join(f"{g}={len(h)}" for g, h in sorted(groups.items())))
    return lines


def main() -> None:
    for name in sys.argv[1:]:
        rows = [json.loads(line) for line in Path(name).read_text().splitlines() if line.strip()]
        models = sorted({r["model"] for r in rows})
        overrides = sorted({json.dumps(r.get("options_override") or {}) for r in rows})
        print(f"{name}: model {', '.join(models)} | option overrides {', '.join(overrides)}")
        skills = [r for r in rows if r["kind"] in {"base", "offer", "evolution", "teaching"}]
        npcs = [r for r in rows if r["kind"] in {"backfill", "conversation"}]
        for line in _block("skills", skills, SKILL_LAYERS) + _block("NPC lines", npcs, NPC_LAYERS):
            print(line)
        print()


if __name__ == "__main__":
    main()
