"""The decay documents, judged twice like every other contract fixture.

Deliberately outside ``validate.DOC_TYPES``: that tuple feeds the oracle/game
CI drift matrix, and the Godot half of the loader is a later ticket (B4). Until
it lands, adding these there would fail the matrix diff on a key the game does
not yet know. The double verdict is still enforced -- just here rather than in
the shared matrix.
"""

from __future__ import annotations

import json
from pathlib import Path

import pytest
from jsonschema import Draft202012Validator
from pydantic import ValidationError

from isekai_oracle.contract import validate
from isekai_oracle.contract.common import ContractModel
from isekai_oracle.contract.decay import DECAY_DEBT_CAP, DecayDebt, DecayDistribution, SkillProficiencySnapshot
from isekai_oracle.domain import skill_progress

DOC_TYPES = ("decay_debt", "decay_distribution")

_MODELS: dict[str, type[ContractModel]] = {"decay_debt": DecayDebt, "decay_distribution": DecayDistribution}


def _cases() -> list[tuple[str, str, Path]]:
    return [
        (doc_type, kind, path)
        for doc_type in DOC_TYPES
        for kind in validate.FIXTURE_KINDS
        for path in validate.iter_fixtures(doc_type, kind)
    ]


def _case_id(case: tuple[str, str, Path]) -> str:
    doc_type, kind, path = case
    return f"{doc_type}/{kind}/{path.name}"


ALL_CASES = _cases()


def _schema_valid(doc_type: str, document: object) -> bool:
    validator = Draft202012Validator(validate.load_schema(doc_type))
    return next(iter(validator.iter_errors(document)), None) is None


def _pydantic_valid(doc_type: str, document: object) -> bool:
    try:
        _MODELS[doc_type].model_validate(document)
    except ValidationError:
        return False
    return True


@pytest.mark.parametrize("case", ALL_CASES, ids=_case_id)
def test_schema_and_pydantic_agree(case: tuple[str, str, Path]) -> None:
    doc_type, _kind, path = case
    document = validate.strip_underscore_keys(json.loads(path.read_text()))

    assert _schema_valid(doc_type, document) == _pydantic_valid(doc_type, document)


@pytest.mark.parametrize("case", ALL_CASES, ids=_case_id)
def test_verdict_matches_directory_label(case: tuple[str, str, Path]) -> None:
    doc_type, kind, path = case
    document = validate.strip_underscore_keys(json.loads(path.read_text()))
    expected = kind == "valid"

    assert _schema_valid(doc_type, document) is expected
    assert _pydantic_valid(doc_type, document) is expected


@pytest.mark.parametrize("doc_type", DOC_TYPES)
def test_invalid_fixtures_name_their_violation(doc_type: str) -> None:
    invalid = validate.iter_fixtures(doc_type, "invalid")
    assert invalid, f"{doc_type} has no invalid fixture"

    for path in invalid:
        reason = json.loads(path.read_text()).get("_reason")
        assert isinstance(reason, str), f"{path.name} carries no _reason string"
        assert reason.strip(), f"{path.name} carries an empty _reason"


@pytest.mark.parametrize("doc_type", DOC_TYPES)
def test_each_type_has_a_valid_fixture(doc_type: str) -> None:
    assert validate.iter_fixtures(doc_type, "valid")


class TestDecayDebt:
    def test_the_schema_cap_mirrors_the_domain_cap(self) -> None:
        """Restated by value rather than imported, following ``contract/skill.py``'s precedent."""
        assert pytest.approx(skill_progress.DECAY_CAP) == DECAY_DEBT_CAP

    def test_a_debt_above_the_cap_is_refused(self) -> None:
        with pytest.raises(ValidationError):
            DecayDebt(actor="player:1", floor=0, pending_decay=DECAY_DEBT_CAP + 1.0, skills=[])

    def test_a_negative_debt_is_refused(self) -> None:
        with pytest.raises(ValidationError):
            DecayDebt(actor="player:1", floor=0, pending_decay=-1.0, skills=[])

    def test_a_negative_floor_is_refused(self) -> None:
        with pytest.raises(ValidationError):
            DecayDebt(actor="player:1", floor=-1, pending_decay=10.0, skills=[])

    def test_an_actor_with_no_skills_is_allowed(self) -> None:
        debt = DecayDebt(actor="player:1", floor=0, pending_decay=10.0, skills=[])

        assert debt.skills == []

    def test_an_empty_actor_id_is_refused(self) -> None:
        with pytest.raises(ValidationError):
            DecayDebt(actor="", floor=0, pending_decay=10.0, skills=[])


class TestSkillProficiencySnapshot:
    def test_it_carries_the_pre_decay_proficiency(self) -> None:
        snapshot = SkillProficiencySnapshot(skill_id="skill:1", name="Answering Step", proficiency=42.0)

        assert snapshot.proficiency == pytest.approx(42.0)

    def test_a_negative_proficiency_is_refused(self) -> None:
        with pytest.raises(ValidationError):
            SkillProficiencySnapshot(skill_id="skill:1", name="Answering Step", proficiency=-1.0)

    def test_an_empty_name_is_refused(self) -> None:
        with pytest.raises(ValidationError):
            SkillProficiencySnapshot(skill_id="skill:1", name="", proficiency=1.0)


class TestDecayDistribution:
    def test_a_partial_distribution_is_accepted(self) -> None:
        document = DecayDistribution(actor="player:1", distribution={"skill:1": 4.0, "skill:2": 6.0})

        assert sum(document.distribution.values()) == pytest.approx(10.0)
        assert document.reset is False

    def test_reset_defaults_to_false(self) -> None:
        assert DecayDistribution(actor="player:1", distribution={}).reset is False

    def test_a_bare_reset_is_accepted(self) -> None:
        assert DecayDistribution(actor="player:1", reset=True).reset is True

    def test_reset_alongside_a_distribution_is_refused(self) -> None:
        """The two are alternatives, not a combination; accepting both hides which one won."""
        with pytest.raises(ValidationError):
            DecayDistribution(actor="player:1", distribution={"skill:1": 4.0}, reset=True)

    def test_a_negative_share_is_refused(self) -> None:
        with pytest.raises(ValidationError):
            DecayDistribution(actor="player:1", distribution={"skill:1": -1.0})

    def test_an_empty_skill_id_key_is_refused(self) -> None:
        with pytest.raises(ValidationError):
            DecayDistribution(actor="player:1", distribution={"": 1.0})

    def test_an_unknown_key_is_refused(self) -> None:
        with pytest.raises(ValidationError):
            DecayDistribution.model_validate({"actor": "player:1", "distribution": {}, "surprise": 1})
