"""Builders for the crossings and prompt inputs the invention pipeline runs on.

``PROMPT_INPUT_DEFAULTS`` derives its attribute profile and world flavor from
the same sources ``invention.service`` rebuilds them from, so a test's prompt
and the service's prompt hash the same and one recorded fixture serves both.
"""

from __future__ import annotations

from typing import Any

from isekai_oracle.contract.skill import Skill
from isekai_oracle.core.config import Settings, settings
from isekai_oracle.domain.credit import attribute_means
from isekai_oracle.invention.prompt import PromptInput
from isekai_oracle.motifs.compiler import AnyMotif
from isekai_oracle.motifs.loader import load_shipped_motifs
from isekai_oracle.motifs.tracker import MotifCrossing

DODGE_THEN_STRIKE = "dodge_then_strike"

WORLD_FLAVOR = str(Settings.model_fields["world_flavor"].default)
"""The shipped default, pinned so a developer's ``.env`` cannot restate every recorded capture."""

CROSSING_DEFAULTS: dict[str, Any] = {
    "actor": "player:1",
    "motif_id": DODGE_THEN_STRIKE,
    "score": 12.5,
    "difficulty_tier": 1,
    "event_ids": ("event:1", "event:2"),
}


def shipped_motif(motif_id: str) -> AnyMotif:
    for compiled in load_shipped_motifs():
        if compiled.motif.id == motif_id:
            return compiled.motif
    msg = f"{motif_id!r} is not a shipped motif"
    raise LookupError(msg)


def make_crossing(**overrides: object) -> MotifCrossing:
    return MotifCrossing(**{**CROSSING_DEFAULTS, **overrides})  # type: ignore[arg-type]


def make_prompt_input(
    *,
    motif_id: str = DODGE_THEN_STRIKE,
    existing_skills: list[Skill] | None = None,
    attribute_profile: dict[str, float] | None = None,
    world_flavor: str | None = None,
) -> PromptInput:
    return PromptInput(
        motif=shipped_motif(motif_id),
        existing_skills=existing_skills if existing_skills is not None else [],
        attribute_profile=attribute_profile if attribute_profile is not None else attribute_means({}),
        world_flavor=world_flavor if world_flavor is not None else settings.world_flavor,
    )
