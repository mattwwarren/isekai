"""Model-level edge cases for the two decay documents.

The fixture matrix itself is not here: ``decay_debt`` and ``decay_distribution``
are members of ``validate.DOC_TYPES``, so ``test_fixtures.py``'s generic,
DOC_TYPES-driven checks already judge every golden document of both types twice
and diff the two verdicts against the game's. What is left is the set of shapes
that are not fixture files on disk -- cap enforcement, the reset/distribution
exclusion, unknown-key rejection -- which no fixture matrix can reach.
"""

from __future__ import annotations

import pytest
from pydantic import ValidationError

from isekai_oracle.contract.decay import DECAY_DEBT_CAP, DecayDebt, DecayDistribution, SkillProficiencySnapshot
from isekai_oracle.domain import skill_progress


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
