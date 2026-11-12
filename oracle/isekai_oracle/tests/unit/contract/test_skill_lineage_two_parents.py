"""A fused skill's ``lineage`` names two parents (RFC 0015 S4, R5).

``skill.json`` has never capped ``lineage``, so two parents already validate;
what changed is the description, which now says an evolved skill's last id is
its one parent and a fused skill's last two ids are its two parents, elder then
younger, after the elder's own ancestry. The two shapes are held by fixtures
that already exist: ``skill/valid/02_with_lineage.json`` (two ids of ancestry)
and the fused child embedded in ``link_message/valid/138``, whose last two ids
are the two held parents its grant retires.
"""

from __future__ import annotations

from isekai_oracle.contract import validate
from isekai_oracle.contract.link_message import GrantMessage
from isekai_oracle.contract.skill import Skill
from isekai_oracle.tests.helpers.contract_fixtures import doc_fixture, link_message_fixture, payload_of

GRANT_WITH_RETIRES = "138_grant_retires_both_parents.json"


def test_a_skill_with_two_lineage_ids_validates_on_both_sides() -> None:
    fixture = doc_fixture("skill", "valid", "02_with_lineage.json")

    check = validate.check_document("skill", fixture)

    assert check.schema_valid, check.detail
    assert check.pydantic_valid, check.detail
    assert len(Skill.model_validate(fixture).lineage) == 2


def test_the_fused_child_ends_its_lineage_with_the_two_parents_its_grant_retires() -> None:
    frame = link_message_fixture("valid", GRANT_WITH_RETIRES)
    payload = payload_of(frame)
    skill = payload["skill"]
    assert isinstance(skill, dict)

    check = validate.check_document("skill", skill)
    message = GrantMessage.model_validate(frame)

    assert check.schema_valid, check.detail
    assert check.pydantic_valid, check.detail
    assert message.payload.retires is not None
    elder, younger = message.payload.retires
    assert message.payload.skill.lineage[-2:] == [elder, younger]
    assert message.payload.skill.id not in message.payload.retires


def test_the_lineage_description_says_oldest_first_and_names_two_parents() -> None:
    properties = validate.load_schema("skill")["properties"]
    assert isinstance(properties, dict)
    lineage = properties["lineage"]
    assert isinstance(lineage, dict)
    description = lineage["description"]
    assert isinstance(description, str)

    assert "oldest first" in description
    assert "two parents" in description
    assert "elder" in description
    assert "maxItems" not in lineage
