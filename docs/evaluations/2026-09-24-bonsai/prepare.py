"""Build the case file for the Bonsai 2 27B vs Qwen3.8 vs Gemma comparison.

Run from ``oracle/``:  uv run python ../docs/evaluations/2026-09-24-bonsai/prepare.py [--repeats 3]

Every prompt is rebuilt with the *current* production builders, so the capture
measures the prompts the game sends today. The 2026-09-19 captures are not
comparable: the skill prompts changed in c6aed5d (con and luck attributes), and
their hashes no longer match. The NPC inputs are recovered from the 2026-09-19
Qwen capture and rebuilt; ``matches_2026_09_19`` records whether the rebuilt
prompt is byte-identical to the one captured then.
"""

import argparse
import json
from pathlib import Path
from typing import Any

from isekai_oracle.core.config import settings
from isekai_oracle.invention.client import (
    BACKFILL_MODEL_OPTIONS,
    NON_THINKING_MODEL_OPTIONS,
    SKILL_MODEL_OPTIONS,
    prompt_key,
)
from isekai_oracle.invention.messages import prompt_messages, prompt_response_format
from isekai_oracle.invention.prompt import (
    BackfillPromptInput,
    ConversationPromptInput,
    PromptInput,
    build_backfill_prompt,
    build_conversation_prompt,
    build_prompt,
)
from isekai_oracle.tests.helpers.effects import make_skill
from isekai_oracle.tests.helpers.invention import make_prompt_input, make_teaching_prompt_input

ROOT = Path(__file__).resolve().parent
NPC_SOURCE = ROOT.parent / "2026-09-19-llm" / "qwen-final.jsonl"


def _skill_case(name: str, kind: str, prompt_input: PromptInput) -> dict[str, Any]:
    prompt = build_prompt(prompt_input)
    lineage: list[str] = []
    if prompt_input.parent is not None:
        lineage = [*prompt_input.parent.lineage, prompt_input.parent.id]
    return {
        "case": name,
        "kind": kind,
        "motif_id": prompt_input.motif.id,
        "difficulty_tier": 1,
        "event_ids": [f"eval:{name}"],
        "lineage": lineage,
        "taught_by": "persona:1:0" if kind == "teaching" else None,
        "prompt": prompt,
        "prompt_hash": prompt_key(prompt),
        "request_options": dict(SKILL_MODEL_OPTIONS),
        "response_format": prompt_response_format(prompt),
    }


def skill_cases() -> list[dict[str, Any]]:
    """The four distinct prompts of the 2026-09-19 skill-schema evaluation."""
    parent = make_skill(
        id="skill:parent-eval",
        name="Quiet Reversal",
        flavor="A held breath makes room for the answer.",
        lineage=["skill:ancestor-eval"],
        trigger="sneak_observe",
    )
    return [
        _skill_case("base-dodge", "base", make_prompt_input(motif_id="dodge_then_strike")),
        _skill_case("offer-sneak", "offer", make_prompt_input(motif_id="sneak_observe")),
        _skill_case("evolution-jump", "evolution", make_prompt_input(motif_id="jump_over_sweep", parent=parent)),
        _skill_case(
            "teaching-observe-persuade", "teaching", make_teaching_prompt_input(motif_id="observe_then_persuade")
        ),
    ]


def _json_section(text: str, heading: str) -> dict[str, Any]:
    body = text.split(f"## {heading}\n", 1)[1]
    end = body.find("\n\n## ")
    body = body if end == -1 else body[:end]
    # A section is one indented JSON document; anything after its closing brace is prose.
    document: dict[str, Any] = json.loads(body[: body.rindex("}") + 1])
    return document


def npc_cases() -> list[dict[str, Any]]:
    """The seven NPC prompts of the 2026-09-19 LLM evaluation, rebuilt with today's builders."""
    cases: list[dict[str, Any]] = []
    for line in NPC_SOURCE.read_text().splitlines():
        old = json.loads(line)
        if old["kind"] not in {"backfill", "conversation"}:
            continue
        user = prompt_messages(old["prompt"])[-1]["content"]
        if old["kind"] == "backfill":
            died, speaker = _json_section(user, "Who died"), _json_section(user, "Who is speaking")
            prompt = build_backfill_prompt(
                BackfillPromptInput(
                    dead_name=died["name"],
                    archetype=died["archetype"],
                    room_kind=died["room_kind"],
                    killer=died["killer"],
                    world_flavor=settings.world_flavor,
                    replacement_name=speaker["name"],
                    replacement_archetype=speaker["archetype"],
                    replacement_disposition=speaker["disposition"],
                )
            )
            options: dict[str, Any] = dict(BACKFILL_MODEL_OPTIONS)
            facts = {"dead_name": died["name"], "speaker_name": speaker["name"], "max_chars": 400}
        else:
            npc = _json_section(user, "The NPC")
            turns = _json_section(user, "Conversation so far")["turns"]
            prompt = build_conversation_prompt(
                ConversationPromptInput(
                    world_flavor=settings.world_flavor,
                    floor=npc["floor"],
                    npc_name=npc["name"],
                    archetype=npc["archetype"],
                    persona_text=npc["persona"],
                    disposition=npc["disposition"],
                    rumors=npc["rumors_they_know"],
                    history=turns[:-1],
                    player_message=turns[-1]["content"],
                )
            )
            options = dict(NON_THINKING_MODEL_OPTIONS)
            facts = {"speaker_name": npc["name"], "rumors": npc["rumors_they_know"], "max_chars": 800}
        cases.append(
            {
                "case": f"npc-{old['case']}",
                "kind": old["kind"],
                "prompt": prompt,
                "prompt_hash": prompt_key(prompt),
                "matches_2026_09_19": prompt_key(prompt) == old["prompt_hash"],
                "request_options": options,
                "facts": facts,
            }
        )
    return cases


def main() -> None:
    parser = argparse.ArgumentParser()
    parser.add_argument("--repeats", type=int, default=3, help="samples per distinct prompt (default 3)")
    args = parser.parse_args()
    distinct = skill_cases() + npc_cases()
    cases = [
        {**case, "case": f"{case['case']}-{index}", "group": case["case"]}
        for case in distinct
        for index in range(1, args.repeats + 1)
    ]
    (ROOT / "cases.json").write_text(json.dumps(cases, indent=2, ensure_ascii=False) + "\n")
    print(
        json.dumps(
            {
                "cases": len(cases),
                "distinct": [
                    {"group": c["case"], "hash": c["prompt_hash"], "matches_2026_09_19": c.get("matches_2026_09_19")}
                    for c in distinct
                ],
            },
            indent=2,
        )
    )


if __name__ == "__main__":
    main()
