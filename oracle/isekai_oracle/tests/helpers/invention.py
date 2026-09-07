"""Builders for the crossings and prompt inputs the invention pipeline runs on.

``PROMPT_INPUT_DEFAULTS`` derives its attribute profile and world flavor from
the same sources ``invention.service`` rebuilds them from, so a test's prompt
and the service's prompt hash the same and one recorded fixture serves both.
"""

from __future__ import annotations

import dataclasses
from typing import Any

from isekai_oracle.balance.check import BalanceVerdict
from isekai_oracle.contract.skill import Skill
from isekai_oracle.core.config import Settings, settings
from isekai_oracle.domain.credit import attribute_means
from isekai_oracle.invention.prompt import PromptInput
from isekai_oracle.motifs.loader import shipped_motif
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


NORMAL_BAND = (-0.02, 0.15)


def verdict(code: str, delta: float) -> BalanceVerdict:
    return BalanceVerdict(
        code=code,
        baseline_win_rate=0.5,
        skill_win_rate=0.5 + delta,
        delta=delta,
        band=NORMAL_BAND,
        policy="dodge_strike",
    )


class StubClient:
    """A model client that plays a scripted list of responses or exceptions."""

    def __init__(self, *script: str | Exception) -> None:
        self._script = list(script)
        self.calls = 0

    async def complete(self, _prompt: str) -> str:
        self.calls += 1
        step = self._script[min(self.calls - 1, len(self._script) - 1)]
        if isinstance(step, Exception):
            raise step
        return step


def make_crossing(**overrides: object) -> MotifCrossing:
    return MotifCrossing(**{**CROSSING_DEFAULTS, **overrides})


def make_prompt_input(
    *,
    motif_id: str = DODGE_THEN_STRIKE,
    existing_skills: list[Skill] | None = None,
    attribute_profile: dict[str, float] | None = None,
    world_flavor: str | None = None,
    parent: Skill | None = None,
) -> PromptInput:
    return PromptInput(
        motif=shipped_motif(motif_id),
        existing_skills=existing_skills if existing_skills is not None else [],
        attribute_profile=attribute_profile if attribute_profile is not None else attribute_means({}),
        world_flavor=world_flavor if world_flavor is not None else settings.world_flavor,
        parent=parent,
    )


TEACHER_TEXT = "The lamplighter keeps her hands where you can see them."


def make_teaching_prompt_input(*, teacher_text: str = TEACHER_TEXT, **overrides: object) -> PromptInput:
    """``make_prompt_input`` with a teacher attached (C4).

    A sibling rather than a sixth parameter: a teaching prompt differs from an
    ordinary one in exactly this field, and every other default is shared by
    construction because this delegates rather than restating them.
    """
    return dataclasses.replace(make_prompt_input(**overrides), teacher_text=teacher_text)  # type: ignore[arg-type]
