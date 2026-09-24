"""``death.epoch`` and ``panel_resolved.epoch`` name the sending game process (#335).

The game's outbound ``seq`` lives in memory only and restarts at 1 with the
process, so a replay key built from a frame's content and ``seq`` alone can
mistake a restarted process's frame for an earlier one. The game stamps its own
process-lifetime epoch on the two frames the oracle dedups, and the oracle folds
it into their replay keys. It rides the frame itself, never a hello or a
connection, so a resend carries the identical value whichever socket it lands on.

It is optional: a game from before #335 sends none, and "none" is spelled by
leaving the key out, never by a ``null`` -- the way every other optional on
this link is absent rather than null (#104). These tests sit beside
``test_fixtures.py``'s generic sweep for ``test_link_message_kept_skill.py``'s
reason: the sweep proves the schema and the models agree on every fixture's
verdict, and says nothing about *which* key came back.
"""

from __future__ import annotations

import pytest
from pydantic import JsonValue, ValidationError

from isekai_oracle.contract import validate
from isekai_oracle.contract.link_message import DeathPayload, PanelResolvedPayload
from isekai_oracle.tests.helpers.contract_fixtures import link_message_fixture

EPOCH = "epoch:abc123"
DEATH_REQUIRED_FIELDS = {"actor", "floor", "killer", "t_ms"}
PANEL_REQUIRED_FIELDS = {"actor", "floor", "option", "outcome", "cost", "hp_max", "t_ms"}
DEATH: dict[str, JsonValue] = {"actor": "player:1", "floor": 3, "killer": "npc:persona:3:0", "t_ms": 428000}
PANEL: dict[str, JsonValue] = {
    "actor": "player:1",
    "floor": 3,
    "option": "escape",
    "outcome": "fail",
    "cost": 5.0,
    "hp_max": 88.0,
    "t_ms": 424900,
}


def _payload_of(document: JsonValue) -> dict[str, JsonValue]:
    """The payload of a frame, narrowed from ``JsonValue`` for the assertions."""
    assert isinstance(document, dict)
    payload = document["payload"]
    assert isinstance(payload, dict)
    return payload


@pytest.mark.parametrize(
    ("definition", "model"),
    [("death", DeathPayload), ("panel_resolved", PanelResolvedPayload)],
)
def test_the_schema_and_the_model_both_name_an_optional_epoch(
    definition: str, model: type[DeathPayload] | type[PanelResolvedPayload]
) -> None:
    schema = validate.load_schema("link_message")["$defs"][definition]

    assert set(schema["properties"]) == set(model.model_fields), f"the schema and the model disagree on {definition}"
    assert "epoch" in schema["properties"]
    assert "epoch" not in schema["required"], "epoch is optional; requiring it breaks a game from before #335"


def test_hello_carries_no_epoch() -> None:
    """The epoch rides the frames it keys, never the connection: nothing would read a hello-carried one."""
    hello_schema = validate.load_schema("link_message")["$defs"]["hello"]

    assert "epoch" not in hello_schema["properties"]


def test_a_death_carrying_epoch_round_trips_it() -> None:
    payload = _payload_of(
        validate.round_trip("link_message", link_message_fixture("valid", "39_death_with_epoch.json"))
    )

    assert payload["epoch"] == EPOCH
    assert set(payload) == DEATH_REQUIRED_FIELDS | {"epoch"}


def test_a_panel_resolved_carrying_epoch_round_trips_it() -> None:
    payload = _payload_of(
        validate.round_trip("link_message", link_message_fixture("valid", "40_panel_resolved_with_epoch.json"))
    )

    assert payload["epoch"] == EPOCH
    assert set(payload) == PANEL_REQUIRED_FIELDS | {"paid_with", "skill_id", "epoch"}


@pytest.mark.parametrize("name", ["05_death.json", "34_panel_paid_with_skill.json"])
def test_a_frame_omitting_epoch_dumps_without_the_key(name: str) -> None:
    """Absent must stay absent through the serializer, never become a ``null``."""
    payload = _payload_of(validate.round_trip("link_message", link_message_fixture("valid", name)))

    assert "epoch" not in payload


def test_a_frame_parsed_without_epoch_holds_none() -> None:
    assert DeathPayload.model_validate(DEATH).epoch is None
    assert PanelResolvedPayload.model_validate(PANEL).epoch is None


@pytest.mark.parametrize(
    ("model", "payload"),
    [(DeathPayload, DEATH), (PanelResolvedPayload, PANEL)],
)
def test_an_explicit_null_epoch_is_refused(
    model: type[DeathPayload] | type[PanelResolvedPayload], payload: dict[str, JsonValue]
) -> None:
    """Pydantic would accept a null into ``str | None``; the schema never would, so a validator closes the gap."""
    with pytest.raises(ValidationError, match="must be omitted, not null"):
        model.model_validate({**payload, "epoch": None})


@pytest.mark.parametrize("name", ["39_death_epoch_empty_string.json", "41_panel_resolved_epoch_empty_string.json"])
def test_an_empty_epoch_is_refused(name: str) -> None:
    """Refused for being empty, not for being an unknown key -- or the fixture proves nothing about the grammar."""
    check = validate.check_document("link_message", link_message_fixture("invalid", name))

    assert not check.schema_valid, "the schema accepted an empty epoch"
    assert not check.pydantic_valid, "the model accepted an empty epoch"
    assert check.detail is not None
    assert "should be non-empty" in check.detail
    assert "at least 1 character" in check.detail


@pytest.mark.parametrize("name", ["40_death_epoch_null.json", "42_panel_resolved_epoch_null.json"])
def test_a_null_epoch_fixture_is_refused_on_both_sides(name: str) -> None:
    check = validate.check_document("link_message", link_message_fixture("invalid", name))

    assert not check.schema_valid, "the schema accepted a null epoch"
    assert not check.pydantic_valid, "the model accepted a null epoch"
    assert check.detail is not None
    assert "must be omitted, not null" in check.detail
