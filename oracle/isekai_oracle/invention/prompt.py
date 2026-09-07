"""The one prompt the invention pipeline sends, built the same way every time.

A recorded capture is keyed by the hash of the prompt that produced it (D-LLM),
so determinism here is not tidiness -- it is what makes a fixture findable.
Every collection is sorted and every float is formatted, because dict order and
repr drift are both enough to invalidate every capture at once.

The model is asked for five fields and refused the other five: an id, a
trigger, a lineage, a provenance and a proficiency are facts about the play
that earned the skill, which the model has no way to know and no business
guessing.
"""

from __future__ import annotations

import json
from dataclasses import dataclass
from functools import cache
from typing import Any

from isekai_oracle.contract.common import ATTRIBUTES, EffectForm, EffectOp
from isekai_oracle.contract.floor import PERSONA_TEXT_MAX_LEN
from isekai_oracle.contract.skill import SKILL_FLAVOR_MAX_LEN, SKILL_NAME_MAX_LEN, Skill
from isekai_oracle.motifs.compiler import AnyMotif
from isekai_oracle.skills import clamps

MODEL_OWNED_FIELDS = ("name", "flavor", "effects", "costs", "decay_class")
PIPELINE_OWNED_FIELDS = ("id", "trigger", "lineage", "provenance", "proficiency")

NO_SKILLS_YET = "They have no skills yet."


@dataclass(frozen=True)
class PromptInput:
    """Everything the prompt conditions on. Two equal inputs must build one string.

    ``parent`` is set only for an evolution (A6) and ``teacher_text`` only for a
    teaching (C4). Both default to ``None`` so a first-generation grant builds
    the byte-identical prompt it always did -- every recorded capture is keyed
    by that prompt's hash, and a new section appearing unconditionally would
    invalidate all of them at once.
    """

    motif: AnyMotif
    existing_skills: list[Skill]
    attribute_profile: dict[str, float]
    world_flavor: str
    parent: Skill | None = None
    teacher_text: str | None = None
    """The broken persona's own line, set only for a teaching job (C4).

    Orthogonal to ``motif``, which stays required and real: a taught skill still
    comes out of a pattern somebody actually crossed (D-MOTIF), and this only
    says whose voice is teaching it. Defaults to ``None`` so every existing
    caller builds the byte-identical prompt it always did.
    """


@cache
def effect_grammar_excerpt() -> dict[str, Any]:
    """The Effect grammar with its real numeric ranges, which the JSON Schema does not carry.

    Cached because it is derived entirely from module constants. Callers read
    it into a prompt and must not mutate it -- one mutation would poison every
    later prompt and every fixture keyed off them.
    """
    return {
        "simple": {
            "shape": {
                "target": "one of the target paths below",
                "op": f"{EffectOp.ADD.value} | {EffectOp.MUL.value}",
                "value": "a number inside that path's range for that op",
                "when": "a condition object, or null",
                "duration": '"instant" | "while" | a whole number of milliseconds',
            },
            "targets": {
                target: (
                    {"add": list(clamp.add)} if clamp.mul is None else {"add": list(clamp.add), "mul": list(clamp.mul)}
                )
                for target, clamp in sorted(clamps.CLAMPS.items())
            },
        },
        EffectForm.CHAIN.value: {
            "shape": {"form": EffectForm.CHAIN.value, "from": "a verb", "to": "a different verb", "window_ms": "int"},
            "window_ms": list(clamps.CHAIN_WINDOW_MS_CLAMP),
            "refused": ["a chain may not link a verb to itself", "a chain may not open into dodge"],
        },
        EffectForm.CONVERT.value: {
            "shape": {"form": EffectForm.CONVERT.value, "from": "hp | will", "to": "the other pool", "ratio": "float"},
            "ratio": list(clamps.CONVERT_RATIO_CLAMP),
        },
        EffectForm.AURA.value: {
            "shape": {
                "form": EffectForm.AURA.value,
                "radius": "float",
                "disposition_delta": "float",
                "when": "a condition object, or null",
            },
            "radius": list(clamps.AURA_RADIUS_CLAMP),
            "disposition_delta": list(clamps.AURA_DISPOSITION_DELTA_CLAMP),
        },
        "refused_everywhere": [f"op {EffectOp.SET.value!r} is refused on every target path"],
    }


def build_prompt(prompt_input: PromptInput) -> str:
    sections = [
        (
            "You invent one skill for a player descending through 異世界. The skill must come out of "
            "the pattern below, which is something they actually did, repeatedly, without being told to."
        ),
        _section("The world", prompt_input.world_flavor),
        _section("The pattern they played", _as_json(prompt_input.motif.model_dump(mode="json", by_alias=True))),
        _section("Their derived attributes", _attributes(prompt_input.attribute_profile)),
        _section("Skills they already have", _existing_skills(prompt_input.existing_skills)),
    ]
    if prompt_input.parent is not None:
        sections.append(_section("The skill you are evolving", _parent_section(prompt_input.parent)))
    if prompt_input.teacher_text is not None:
        sections.append(_section("Who is teaching you", _teacher_section(prompt_input.teacher_text)))
    sections += [
        _section("The effect grammar you may speak", _as_json(effect_grammar_excerpt())),
        _section("Your answer", _instruction()),
    ]
    return "\n\n".join(sections) + "\n"


def _section(heading: str, body: str) -> str:
    return f"## {heading}\n{body}"


def _as_json(document: dict[str, Any]) -> str:
    return json.dumps(document, indent=2, sort_keys=True, ensure_ascii=False)


def _attributes(profile: dict[str, float]) -> str:
    known = [attribute for attribute in ATTRIBUTES if attribute in profile]
    extra = sorted(key for key in profile if key not in ATTRIBUTES)
    return "\n".join(f"{key}: {profile[key]:.4f}" for key in [*known, *extra])


def _parent_section(parent: Skill) -> str:
    """The parent skill's whole document, plus what the model is being asked to do with it.

    Whole rather than summarised: the model is writing a successor to these
    exact effects, and a paraphrase would hide the numbers it has to grow from.
    """
    return (
        "This skill has been played to mastery and is evolving. Invent its successor: "
        "the same idea, grown -- not an unrelated skill, and not a copy.\n"
        f"{_as_json(parent.model_dump(mode='json', by_alias=True))}"
    )


def _teacher_section(teacher_text: str) -> str:
    """The persona who gave in, in their own words.

    Their line rather than a description of them: the model is being asked for
    a skill that sounds like it came from this particular body, and a summary
    would launder out the voice that is the whole point of a taught skill.
    """
    return (
        "You did not work this out alone. Somebody on this floor gave in to you and showed you "
        "how they do it. Invent the skill they taught, in something like their register.\n"
        f"{teacher_text}"
    )


def build_backfill_prompt(*, dead_name: str, archetype: str, room_kind: str, killer: str) -> str:
    """The prompt for a replacement persona's text, after one of them was killed (C4, R5).

    A prompt of its own rather than a branch of ``build_prompt``: nothing about
    it is a skill. It shares the hashing and the recorded-capture lookup, which
    is what lets "the replacement names the death" be asserted against a fixture
    instead of a live model (D-LLM).

    Keyword-only, because four bare strings in a row is exactly the signature a
    caller silently transposes.
    """
    return (
        "\n\n".join(
            [
                (
                    "Somebody who stood on this floor of \u7570\u4e16\u754c is dead, and somebody else has "
                    "taken their place. Write the new one's single line."
                ),
                _section(
                    "Who died",
                    _as_json({"name": dead_name, "archetype": archetype, "room_kind": room_kind, "killer": killer}),
                ),
                _section(
                    "Your answer",
                    (
                        "Reply with one JSON object and nothing else -- no prose, no code fence, no "
                        "explanation.\n"
                        'It carries exactly one key: "text".\n'
                        f'"text" is at most {PERSONA_TEXT_MAX_LEN} characters, is what this new body says '
                        "for itself, and names the one who died.\n"
                        "Do not invent a name, a room or numbers for the new body. Those are set for you."
                    ),
                ),
            ]
        )
        + "\n"
    )


def _existing_skills(skills: list[Skill]) -> str:
    if not skills:
        return NO_SKILLS_YET
    return "\n".join(f"- {skill.name}: {skill.flavor}" for skill in skills)


def _instruction() -> str:
    owned = ", ".join(f'"{field}"' for field in MODEL_OWNED_FIELDS)
    refused = ", ".join(f'"{field}"' for field in PIPELINE_OWNED_FIELDS)
    return (
        f"Reply with one JSON object and nothing else -- no prose, no code fence, no explanation.\n"
        f"It carries exactly these keys: {owned}.\n"
        f'"name" is at most {SKILL_NAME_MAX_LEN} characters and "flavor" at most {SKILL_FLAVOR_MAX_LEN}.\n'
        f'"effects" is a non-empty list drawn only from the grammar above.\n'
        f'"costs" is an object, optionally carrying "stamina".\n'
        f'"decay_class" is one of "fast", "normal", "slow" -- how fast the skill fades when unused.\n'
        f"Do not invent {refused}. Those describe the play that earned the skill, not the skill, "
        f"and they are set for you."
    )
