"""A floor's ``respawn_after_ticks`` is optional and never null (RFC 0019 S1).

Absence is legal on both sides and no consumer may require it. A present
field is still validated and still dumped: S1 changes what may be absent, not
what a present field means. The refill it arms is removed by RFC 0019 B1.
"""

from __future__ import annotations

import pytest
from pydantic import ValidationError

from isekai_oracle.contract import validate
from isekai_oracle.contract.floor import Floor
from isekai_oracle.tests.helpers.contract_fixtures import doc_fixture, refusal
from isekai_oracle.tests.unit.contract.test_floor_rotation import _floor_with


def test_respawn_after_ticks_is_not_required_on_either_side() -> None:
    schema = validate.load_schema("floor")

    assert "respawn_after_ticks" not in schema["required"]
    assert not Floor.model_fields["respawn_after_ticks"].is_required()


def test_a_floor_without_the_field_is_valid_on_both_sides_and_round_trips_without_it() -> None:
    document = doc_fixture("floor", "valid", "18_floor_without_respawn_after_ticks.json")

    check = validate.check_document("floor", document)
    assert check.schema_valid, check.detail
    assert check.pydantic_valid, check.detail

    dumped = Floor.model_validate(document).model_dump(mode="json", exclude_none=True)
    assert "respawn_after_ticks" not in dumped


def test_a_null_respawn_after_ticks_is_refused_by_the_absent_not_null_rule() -> None:
    with pytest.raises(ValidationError, match="omitted, not null"):
        Floor.model_validate(_floor_with(respawn_after_ticks=None))

    check = validate.check_document("floor", _floor_with(respawn_after_ticks=None))
    assert not check.schema_valid, "the schema accepted a null respawn_after_ticks"


def test_a_negative_respawn_after_ticks_is_refused_at_its_key() -> None:
    assert ("greater_than_equal", ("respawn_after_ticks",)) in refusal(
        Floor, "floor", "55_floor_respawn_after_ticks_negative.json"
    )


def test_a_present_respawn_after_ticks_is_still_dumped() -> None:
    dumped = Floor.model_validate(_floor_with(respawn_after_ticks=300_000)).model_dump(mode="json", exclude_none=True)

    assert dumped["respawn_after_ticks"] == 300_000
