"""``ContractModel`` drops an optional-None field rather than writing an explicit null.

The schema documents ``taught_by`` and ``costs.stamina`` as *absent* when unset
(no null branch, ``minLength: 1``), while ``when`` is required-nullable: present
and null. A blanket ``exclude_none`` at a call site cannot tell those apart, so
the rule lives on the shared base and is field-aware (#104).
"""

from __future__ import annotations

from typing import Any

from isekai_oracle.contract.common import ContractModel
from isekai_oracle.tests.helpers.effects import make_aura, make_simple, make_skill

TAUGHT_BY = "persona:tidewarden"
STAMINA = 5.0


def _dump(model: ContractModel) -> dict[str, Any]:
    dumped: dict[str, Any] = model.model_dump(mode="json", by_alias=True)
    return dumped


def test_skill_without_taught_by_or_stamina_serializes_without_those_keys() -> None:
    document = _dump(make_skill())

    assert "taught_by" not in document["provenance"]
    assert "stamina" not in document["costs"]


def test_skill_with_taught_by_and_stamina_keeps_them() -> None:
    skill = make_skill(
        costs={"stamina": STAMINA},
        provenance={
            "motif_id": "motif:dodge-then-strike",
            "event_ids": ["event:1"],
            "prompt_hash": "sha256:0000000000000000",
            "taught_by": TAUGHT_BY,
        },
    )

    document = _dump(skill)

    assert document["provenance"]["taught_by"] == TAUGHT_BY
    assert document["costs"]["stamina"] == STAMINA


def test_simple_effect_with_when_none_keeps_the_key() -> None:
    """``when`` has no default, so it is required-nullable, not optional."""
    document = _dump(make_simple(when=None))

    assert "when" in document
    assert document["when"] is None


def test_aura_effect_with_when_none_keeps_the_key() -> None:
    document = _dump(make_aura(when=None))

    assert "when" in document
    assert document["when"] is None
