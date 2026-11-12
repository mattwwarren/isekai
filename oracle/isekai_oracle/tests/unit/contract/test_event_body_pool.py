"""The body pool on the event: ``ctx.body_pct`` and ``ctx.red.pool`` (RFC 0015 S1, proposal D-POOLS).

Both are optional and never null, and a red roll that names no pool is a mana
roll. Beside ``test_event_resist_applied.py``, for the same reason: the sweep in
``test_fixtures.py`` proves the schema and the models agree on each fixture's
verdict, not which key a refusal names or what an emitted event dumps.
"""

from __future__ import annotations

import json
from pathlib import Path

import pytest
from pydantic import ValidationError

from isekai_oracle.contract import validate
from isekai_oracle.contract.common import RedPool
from isekai_oracle.contract.event import EventCtx, RedRoll
from isekai_oracle.tests.helpers.contract_fixtures import doc_fixture
from isekai_oracle.tests.helpers.events import make_ctx, make_event

FIXTURES = Path(__file__).resolve().parents[2] / "fixtures"

BODY_FIXTURE = "13_body_pct_only.json"
RED_BODY_FIXTURE = "14_red_pool_body.json"
RED_MANA_FIXTURE = "15_red_pool_mana.json"
RED_UNKNOWN_FIXTURE = "12_red_pool_unknown.json"
RED_NULL_FIXTURE = "13_red_pool_null.json"
BODY_OUT_OF_RANGE_FIXTURE = "14_body_pct_out_of_range.json"
BODY_NULL_FIXTURE = "15_body_pct_null.json"
RED_STAMINA_MOTIF_FIXTURE = "10_where_red_unknown_pool.json"


def _red(**overrides: object) -> dict[str, object]:
    red: dict[str, object] = {"deficit_pct": 8.5, "chance": 0.79, "success": True}
    red.update(overrides)
    return red


def test_body_pct_is_optional_and_not_required() -> None:
    schema = validate.load_schema("event")["$defs"]["event_ctx"]

    assert "body_pct" in schema["properties"]
    assert "body_pct" not in schema["required"]


def test_body_pct_bounds_match_mana_pct_in_the_schema_and_the_model() -> None:
    schema = validate.load_schema("event")["$defs"]["event_ctx"]["properties"]["body_pct"]

    assert schema["minimum"] == -100
    assert schema["maximum"] == 100
    assert EventCtx.model_fields["body_pct"].is_required() is False


def test_an_event_without_body_pct_dumps_without_the_key() -> None:
    dumped = make_event().model_dump(mode="json", exclude_none=False)

    assert "body_pct" not in dumped["ctx"]


def test_a_null_body_pct_is_refused_as_absent_not_null() -> None:
    with pytest.raises(ValidationError, match="body_pct must be omitted, not null"):
        make_ctx(body_pct=None)


@pytest.mark.parametrize("value", [-100.0, -12.0, 0.0, 62.5, 100.0])
def test_body_pct_accepts_the_closed_share_range(value: float) -> None:
    assert make_ctx(body_pct=value).body_pct == value


@pytest.mark.parametrize("value", [-100.5, 100.5])
def test_body_pct_refuses_values_outside_the_share_range(value: float) -> None:
    with pytest.raises(ValidationError):
        make_ctx(body_pct=value)


@pytest.mark.parametrize("pool", ["body", "mana"])
def test_red_roll_accepts_each_pool(pool: str) -> None:
    assert RedRoll.model_validate(_red(pool=pool)).pool == RedPool(pool)


@pytest.mark.parametrize("pool", ["stamina", "", "Body"])
def test_red_roll_refuses_an_unknown_pool(pool: str) -> None:
    with pytest.raises(ValidationError):
        RedRoll.model_validate(_red(pool=pool))


def test_red_roll_refuses_a_null_pool_as_absent_not_null() -> None:
    with pytest.raises(ValidationError, match="pool must be omitted, not null"):
        RedRoll.model_validate(_red(pool=None))


def test_an_absent_pool_dumps_absent_and_means_mana() -> None:
    dumped = RedRoll.model_validate(_red()).model_dump(mode="json")

    assert "pool" not in dumped


def test_the_pool_enum_is_equal_in_event_common_and_the_model() -> None:
    event_pool = set(
        validate.load_schema("event")["$defs"]["event_ctx"]["properties"]["red"]["properties"]["pool"]["enum"]
    )
    common_pool = set(validate.load_schema("common")["$defs"]["red_roll"]["properties"]["pool"]["enum"])
    model_pool = {member.value for member in RedPool}

    assert event_pool == common_pool == model_pool == {"body", "mana"}


def test_the_red_roll_restates_the_event_pool_identically() -> None:
    event_pool = validate.load_schema("event")["$defs"]["event_ctx"]["properties"]["red"]["properties"]["pool"]
    common_pool = validate.load_schema("common")["$defs"]["red_roll"]["properties"]["pool"]

    assert event_pool == common_pool


@pytest.mark.parametrize(
    "name",
    [BODY_FIXTURE, RED_BODY_FIXTURE, RED_MANA_FIXTURE],
)
def test_new_valid_event_fixtures_round_trip(name: str) -> None:
    document = doc_fixture("event", "valid", name)
    dumped = validate.round_trip("event", document)

    assert isinstance(dumped, dict)
    assert dumped["ctx"] == document["ctx"]


@pytest.mark.parametrize(
    "name",
    [RED_UNKNOWN_FIXTURE, RED_NULL_FIXTURE, BODY_OUT_OF_RANGE_FIXTURE, BODY_NULL_FIXTURE],
)
def test_new_invalid_event_fixtures_are_refused_by_the_model(name: str) -> None:
    document = doc_fixture("event", "invalid", name)

    with pytest.raises(ValidationError):
        validate.round_trip("event", document)


def test_the_red_body_fixture_keeps_its_pool_and_its_negative_share() -> None:
    ctx = doc_fixture("event", "valid", RED_BODY_FIXTURE)["ctx"]

    assert isinstance(ctx, dict)
    assert ctx["body_pct"] == -12.0
    assert isinstance(ctx["red"], dict)
    assert ctx["red"]["pool"] == "body"


def test_a_motif_where_on_a_stamina_pool_is_refused() -> None:
    document = doc_fixture("motif", "invalid", RED_STAMINA_MOTIF_FIXTURE)

    with pytest.raises(ValidationError):
        validate.round_trip("motif", document)


def test_the_replay_events_validate_and_carry_no_body_pct() -> None:
    replay = json.loads((FIXTURES / "motif_replay" / "events.json").read_text(encoding="utf-8"))

    assert replay
    for event in replay:
        assert "body_pct" not in event["ctx"]
        validate.check_document("event", event)
