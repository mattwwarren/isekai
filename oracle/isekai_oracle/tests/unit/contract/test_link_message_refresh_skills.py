"""A ``refresh`` may carry the proficiency of the skills the body it names holds (#784).

``skills`` is growth on one body, like ``vitals`` and ``slots``: not floor
state, so a re-fetch could not recover it, and it obliges the refresh to name
its ``actor``. It is a list of ``{id, proficiency}`` objects, absolute and
update-only, with at least one entry (absent is how a refresh carries none)
and each ``proficiency`` a percent in [0, 100]. An explicit ``null`` is refused
on both sides the way ``slots: null`` already is.

Each ``id`` appears at most once. JSON Schema cannot compare items by a key, so
the schema accepts a repeat and only the validators refuse it, by name
(``skills_duplicate_id``). That frame therefore lives in the flat
``fixtures/skills_duplicate_id/`` directory, not under ``link_message/invalid``,
whose matrix requires the schema to refuse every fixture too.
"""

from __future__ import annotations

import pytest
from pydantic import ValidationError

from isekai_oracle.contract import validate
from isekai_oracle.contract.link_growth import SKILLS_DUPLICATE_ID, SKILLS_FIELD, RefreshPayload, SkillProficiency
from isekai_oracle.contract.link_message import RefreshMessage
from isekai_oracle.tests.helpers.contract_fixtures import (
    SKILLS_DUPLICATE_ID_DIR,
    SKILLS_DUPLICATE_ID_FILE,
    link_message_fixture,
    payload_of,
    skills_duplicate_id_fixture,
)

VALID_FIXTURE = "73_refresh_with_skills.json"
BOUNDS_FIXTURE = "75_refresh_skills_at_bounds.json"
FLOOR_REFRESH_FIXTURE = "06_refresh.json"
SKILLS_LOC = ("payload", SKILLS_FIELD)


def test_the_schema_holds_one_skills_entry_as_a_closed_id_and_percent() -> None:
    entry = validate.load_schema("link_message")["$defs"]["skill_proficiency"]

    assert set(entry["required"]) == {"id", "proficiency"}
    assert set(entry["properties"]) == set(SkillProficiency.model_fields)
    assert entry["additionalProperties"] is False
    assert entry["properties"]["id"] == {"type": "string", "minLength": 1}
    assert entry["properties"]["proficiency"]["type"] == "number"
    assert entry["properties"]["proficiency"]["minimum"] == 0
    assert entry["properties"]["proficiency"]["maximum"] == 100


def test_the_refresh_carries_skills_as_optional_growth_of_at_least_one_entry() -> None:
    refresh = validate.load_schema("link_message")["$defs"]["refresh"]
    skills = refresh["properties"][SKILLS_FIELD]

    assert skills["type"] == "array"
    assert skills["items"] == {"$ref": "#/$defs/skill_proficiency"}
    assert skills["minItems"] == 1
    assert SKILLS_FIELD not in refresh["required"]
    assert refresh["dependentRequired"][SKILLS_FIELD] == ["actor"]
    assert SKILLS_FIELD in RefreshPayload.model_fields
    assert not RefreshPayload.model_fields[SKILLS_FIELD].is_required()


def test_the_model_refuses_skills_without_an_actor() -> None:
    payload = payload_of(link_message_fixture("valid", VALID_FIXTURE))
    del payload["actor"]

    with pytest.raises(ValidationError, match="names the actor they grew on"):
        RefreshPayload.model_validate(payload)


@pytest.mark.parametrize("name", [VALID_FIXTURE, BOUNDS_FIXTURE])
def test_a_refresh_carrying_skills_round_trips_unchanged(name: str) -> None:
    document = link_message_fixture("valid", name)

    assert validate.round_trip("link_message", document) == document


def test_a_refresh_without_skills_dumps_no_skills_key() -> None:
    """Absent goes out absent: a floor refresh is every refresh without one."""
    dumped = validate.round_trip("link_message", link_message_fixture("valid", FLOOR_REFRESH_FIXTURE))

    assert SKILLS_FIELD not in payload_of(dumped)


def test_an_explicit_null_skills_is_refused_on_both_sides() -> None:
    document = link_message_fixture("valid", VALID_FIXTURE)
    payload_of(document)[SKILLS_FIELD] = None

    check = validate.check_document("link_message", document)

    assert check.schema_valid is False
    assert check.pydantic_valid is False
    assert "must be omitted, not null" in (check.detail or "")


PINNED_INVALID: list[tuple[str, tuple[str | int, ...], str, str]] = [
    ("108_refresh_skills_without_actor.json", (), "is a dependency of", "names the actor they grew on"),
    ("109_refresh_skills_null.json", (SKILLS_FIELD,), "None is not of type 'array'", "must be omitted, not null"),
    ("110_refresh_skills_empty.json", (SKILLS_FIELD,), "should be non-empty", "at least 1 item"),
    (
        "111_refresh_skills_entry_missing_proficiency.json",
        (SKILLS_FIELD, 0, "proficiency"),
        "'proficiency' is a required property",
        "Field required",
    ),
    (
        "112_refresh_skills_proficiency_above_100.json",
        (SKILLS_FIELD, 0, "proficiency"),
        "is greater than the maximum of 100",
        "less than or equal to 100",
    ),
    (
        "113_refresh_skills_proficiency_negative.json",
        (SKILLS_FIELD, 0, "proficiency"),
        "is less than the minimum of 0",
        "greater than or equal to 0",
    ),
    (
        "114_refresh_skills_entry_unknown_key.json",
        (SKILLS_FIELD, 0, "name"),
        "Additional properties are not allowed",
        "Extra inputs are not permitted",
    ),
    ("115_refresh_skills_entry_id_empty.json", (SKILLS_FIELD, 0, "id"), "should be non-empty", "at least 1 character"),
]


@pytest.mark.parametrize(("name", "loc", "schema_fragment", "pydantic_fragment"), PINNED_INVALID)
def test_a_pinned_invalid_refresh_is_refused_for_its_own_reason_on_each_side(
    name: str, loc: tuple[str | int, ...], schema_fragment: str, pydantic_fragment: str
) -> None:
    document = link_message_fixture("invalid", name)

    check = validate.check_document("link_message", document)

    assert check.schema_valid is False
    assert check.pydantic_valid is False
    schema_detail, _, pydantic_detail = (check.detail or "").partition("; pydantic: ")
    assert schema_fragment in schema_detail, f"{name}: the schema refused it for the wrong reason ({check.detail})"
    assert pydantic_fragment in pydantic_detail, f"{name}: the model refused it for the wrong reason ({check.detail})"

    with pytest.raises(ValidationError) as payload_error:
        RefreshPayload.model_validate(payload_of(document))
    assert payload_error.value.errors()[0]["loc"] == loc


class TestDuplicateIds:
    """``skills_duplicate_id``: a rule JSON Schema cannot say, held by both validators."""

    def test_the_flat_fixture_draws_the_named_error_at_the_skills_list(self) -> None:
        with pytest.raises(ValidationError) as caught:
            RefreshMessage.model_validate(skills_duplicate_id_fixture(SKILLS_DUPLICATE_ID_FILE))

        assert [(error["type"], tuple(error["loc"])) for error in caught.value.errors()] == [
            (SKILLS_DUPLICATE_ID, SKILLS_LOC)
        ]

    def test_the_schema_accepts_the_frame_and_only_the_model_refuses_it(self) -> None:
        """Why the fixture is flat: under ``link_message/invalid`` the matrix would need the schema to refuse it."""
        check = validate.check_document("link_message", skills_duplicate_id_fixture(SKILLS_DUPLICATE_ID_FILE))

        assert check.schema_valid is True, check.detail
        assert check.pydantic_valid is False
        assert check.detail == "pydantic: skills must not repeat a skill id"

    def test_a_repeat_at_the_same_proficiency_is_still_a_repeat(self) -> None:
        payload = payload_of(link_message_fixture("valid", VALID_FIXTURE))
        payload[SKILLS_FIELD] = [{"id": "skill:tide-step", "proficiency": 4.0}] * 2

        with pytest.raises(ValidationError) as caught:
            RefreshPayload.model_validate(payload)

        assert [error["type"] for error in caught.value.errors()] == [SKILLS_DUPLICATE_ID]

    def test_ids_that_differ_only_by_case_are_distinct(self) -> None:
        payload = payload_of(link_message_fixture("valid", VALID_FIXTURE))
        payload[SKILLS_FIELD] = [
            {"id": "skill:tide-step", "proficiency": 4.0},
            {"id": "skill:Tide-Step", "proficiency": 4.0},
        ]

        refresh = RefreshPayload.model_validate(payload)

        assert refresh.skills is not None
        assert [entry.id for entry in refresh.skills] == ["skill:tide-step", "skill:Tide-Step"]

    def test_the_directory_holds_only_the_one_frame(self) -> None:
        assert sorted(path.name for path in SKILLS_DUPLICATE_ID_DIR.iterdir()) == [SKILLS_DUPLICATE_ID_FILE]

    def test_the_error_name_is_pinned_and_stated_in_the_schema(self) -> None:
        description = validate.load_schema("link_message")["$defs"]["refresh"]["properties"][SKILLS_FIELD][
            "description"
        ]

        assert SKILLS_DUPLICATE_ID == "skills_duplicate_id"
        assert SKILLS_DUPLICATE_ID in description
