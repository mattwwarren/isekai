"""A persona carries an optional ``kind``, ``adventurer`` or ``lost`` (RFC 0019 S1).

``kind`` is optional and never null, like ``lineage`` and ``source``: absent
means written before the field. S1 reads it on neither side and generates it
nowhere, so the only behaviour pinned here is the contract: the set, the
refusal of anything outside it, and the absent-not-null rule.
"""

from __future__ import annotations

import typing

import pytest
from pydantic import ValidationError

from isekai_oracle.contract import validate
from isekai_oracle.contract.floor import Floor, Persona, PersonaKind
from isekai_oracle.tests.helpers.contract_fixtures import doc_fixture, refusal
from isekai_oracle.tests.unit.contract.test_floor_rotation import PERSONA, _floor_with


def test_the_schema_enum_is_the_model_set_and_kind_is_optional() -> None:
    persona = validate.load_schema("floor")["$defs"]["persona"]

    assert set(persona["properties"]["kind"]["enum"]) == set(typing.get_args(PersonaKind))
    assert "kind" not in persona["required"], "kind is optional"


@pytest.mark.parametrize("kind", ["adventurer", "lost"])
def test_each_kind_is_valid_on_both_sides_and_round_trips(kind: str) -> None:
    document = _floor_with(personas=[{**PERSONA, "kind": kind}])

    check = validate.check_document("floor", document)
    assert check.schema_valid, check.detail
    assert check.pydantic_valid, check.detail
    assert Floor.model_validate(document).personas[0].kind == kind


def test_the_golden_fixture_with_kind_on_some_personas_is_valid_on_both_sides() -> None:
    check = validate.check_document("floor", doc_fixture("floor", "valid", "19_persona_kind_adventurer_and_lost.json"))

    assert check.schema_valid, check.detail
    assert check.pydantic_valid, check.detail


def test_a_kind_outside_the_set_is_refused_at_the_kind_key() -> None:
    assert ("literal_error", ("personas", 0, "kind")) in refusal(Floor, "floor", "52_persona_kind_unknown.json")

    check = validate.check_document("floor", doc_fixture("floor", "invalid", "52_persona_kind_unknown.json"))
    assert not check.schema_valid, "the schema accepted wanderer"


def test_a_null_kind_is_refused_on_the_model_by_the_absent_not_null_rule() -> None:
    with pytest.raises(ValidationError, match="must be omitted, not null"):
        Persona.model_validate({**PERSONA, "kind": None})


def test_a_persona_without_kind_dumps_without_the_key() -> None:
    dumped = Persona.model_validate(PERSONA).model_dump(mode="json", exclude_none=True)

    assert "kind" not in dumped
