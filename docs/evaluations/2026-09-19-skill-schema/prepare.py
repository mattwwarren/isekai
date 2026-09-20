import json
from pathlib import Path

from isekai_oracle.invention.client import SKILL_MODEL_OPTIONS, prompt_key
from isekai_oracle.invention.messages import prompt_response_format
from isekai_oracle.invention.prompt import build_prompt
from isekai_oracle.tests.helpers.effects import make_skill
from isekai_oracle.tests.helpers.invention import make_prompt_input, make_teaching_prompt_input


ROOT = Path(__file__).resolve().parent
ROOT.mkdir(parents=True, exist_ok=True)


def add_case(cases: list[dict[str, object]], name: str, kind: str, prompt_input: object, *, group: str) -> None:
    prompt = build_prompt(prompt_input)  # type: ignore[arg-type]
    motif = prompt_input.motif.id  # type: ignore[attr-defined]
    lineage = []
    if prompt_input.parent is not None:  # type: ignore[attr-defined]
        lineage = [*prompt_input.parent.lineage, prompt_input.parent.id]  # type: ignore[attr-defined]
    cases.append(
        {
            "case": name,
            "kind": kind,
            "group": group,
            "motif_id": motif,
            "difficulty_tier": 1,
            "event_ids": [f"eval:{name}"],
            "lineage": lineage,
            "taught_by": "persona:1:0" if kind == "teaching" else None,
            "prompt": prompt,
            "prompt_hash": prompt_key(prompt),
            "request_options": dict(SKILL_MODEL_OPTIONS),
            "response_format": prompt_response_format(prompt),
        }
    )


cases: list[dict[str, object]] = []

# Required fixture captures. The repeated base prompt checks that structured
# decoding has not collapsed generation into one canned answer.
for index in (1, 2):
    add_case(
        cases,
        f"base-dodge-{index}",
        "base",
        make_prompt_input(motif_id="dodge_then_strike"),
        group="base-dodge-repeat",
    )

# Holdout motif and offer-style options, repeated for diversity measurement.
for index in (1, 2):
    add_case(
        cases,
        f"offer-sneak-{index}",
        "offer",
        make_prompt_input(motif_id="sneak_observe"),
        group="offer-sneak-repeat",
    )

parent = make_skill(
    id="skill:parent-eval",
    name="Quiet Reversal",
    flavor="A held breath makes room for the answer.",
    lineage=["skill:ancestor-eval"],
    trigger="sneak_observe",
)
add_case(
    cases,
    "evolution-jump",
    "evolution",
    make_prompt_input(motif_id="jump_over_sweep", parent=parent),
    group="evolution-jump",
)

# This uses the exact teaching motif and teacher text carried by the recorded
# integration fixture migration.
add_case(
    cases,
    "teaching-observe-persuade",
    "teaching",
    make_teaching_prompt_input(motif_id="observe_then_persuade"),
    group="teaching-observe-persuade",
)

(ROOT / "cases-current.json").write_text(json.dumps(cases, indent=2, ensure_ascii=False) + "\n")
print(json.dumps({"cases": len(cases), "hashes": [(c["case"], c["prompt_hash"]) for c in cases]}, indent=2))
