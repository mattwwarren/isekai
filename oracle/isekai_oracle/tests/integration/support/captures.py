"""Recorded model captures for the evolve and fuse suites: the fixture that routes jobs to them, and the writers."""

import json
from pathlib import Path

import pytest

from isekai_oracle.contract.skill import Skill
from isekai_oracle.core.config import settings
from isekai_oracle.invention import service as invention_service
from isekai_oracle.invention.client import RecordedModelClient
from isekai_oracle.invention.prompt import build_prompt
from isekai_oracle.models.skill import GrantedSkill
from isekai_oracle.tests.helpers.effects import OVER_BUDGET_EFFECTS, make_skill_doc
from isekai_oracle.tests.helpers.invention import (
    WORLD_FLAVOR,
    make_fusion_prompt_input,
    make_prompt_input,
    write_recorded_response,
)


@pytest.fixture
def capture_dir(tmp_path: Path, monkeypatch: pytest.MonkeyPatch) -> Path:
    """The model client every invention job resolves reads captures the test writes into ``tmp_path``."""
    monkeypatch.setattr(
        invention_service, "default_model_client", lambda *_a, **_kw: RecordedModelClient(directory=tmp_path)
    )
    return tmp_path


def pin_world_flavor(monkeypatch: pytest.MonkeyPatch) -> None:
    """Pin the world flavor the recorded prompts were captured under, so the rebuilt prompt matches."""
    monkeypatch.setattr(settings, "world_flavor", WORLD_FLAVOR)


def record_evolution_of(parent: GrantedSkill, directory: Path) -> None:
    """Write the capture that answers ``parent``'s evolution, keyed by the prompt the service will build.

    The same input ``_prompt_input_for`` rebuilds for an actor with no credit: the only skill held is
    the parent. A mismatch means no capture is found and the job is rejected, which is the sensor.
    """
    parent_skill = Skill.model_validate(parent.skill_json)
    prompt = build_prompt(
        make_prompt_input(motif_id=parent.motif_id, existing_skills=[parent_skill], parent=parent_skill)
    )
    write_recorded_response(directory, prompt, json.dumps(make_skill_doc(id=f"skill:child:{parent.id}")))


def record_fusion_of(elder: GrantedSkill, younger: GrantedSkill, directory: Path) -> None:
    """Write the capture that answers the pair's fusion, keyed by the prompt the service will build.

    The same input ``_prompt_input_for`` rebuilds for an actor holding only the pair, listed by id. A
    mismatch means no capture is found and the job is rejected, which is the sensor. The reply
    over-spends every budget, so the validator's scaling is exercised.
    """
    prompt = build_prompt(
        make_fusion_prompt_input(
            elder=Skill.model_validate(elder.skill_json),
            younger=Skill.model_validate(younger.skill_json),
            world_flavor=WORLD_FLAVOR,
        )
    )
    write_recorded_response(directory, prompt, json.dumps(make_skill_doc(OVER_BUDGET_EFFECTS, id="skill:fused")))
