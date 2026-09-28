"""A ``refresh`` may carry a taunt just stored for the body it names (D-TAUNT, RFC 0008 A4).

``taunts`` on a refresh is the live push, not ``hello``'s resend: it rides one
refresh, once, at the moment the taunt is stored. It is self-scoping -- every
``Taunt`` names its own ``actor`` -- so unlike the four growth fields it needs
no top-level ``actor`` beside it. Absent is the ordinary case, and an explicit
``null`` is refused on both sides the way ``backlashes: null`` already is.
"""

from __future__ import annotations

import inspect

from pydantic import JsonValue

from isekai_oracle.contract import validate
from isekai_oracle.contract.link_message import HelloPayload, RefreshPayload, Taunt
from isekai_oracle.tests.helpers.contract_fixtures import link_message_fixture

VALID_FIXTURE = "45_refresh_with_taunt.json"
MISSING_BOSS_NAME_FIXTURE = "54_refresh_taunt_missing_boss_name.json"
HELLO_RESEND_PHRASE = "fired for each actor this run"


def _payload_of(document: JsonValue) -> dict[str, JsonValue]:
    assert isinstance(document, dict)
    payload = document["payload"]
    assert isinstance(payload, dict)
    return payload


def test_the_schema_and_the_model_both_carry_refresh_taunts_shaped_like_hellos() -> None:
    defs = validate.load_schema("link_message")["$defs"]

    assert defs["refresh"]["properties"]["taunts"] == defs["hello"]["properties"]["taunts"]
    assert "taunts" not in defs["refresh"]["required"]
    assert "taunts" in RefreshPayload.model_fields
    assert HelloPayload.model_fields["taunts"].annotation == list[Taunt]
    assert RefreshPayload.model_fields["taunts"].annotation == list[Taunt] | None


def test_taunts_needs_no_top_level_actor() -> None:
    """A ``Taunt`` names its own body, so requiring ``actor`` beside it would be a second copy of one fact."""
    defs = validate.load_schema("link_message")["$defs"]

    assert "taunts" not in defs["refresh"]["dependentRequired"]
    payload = _payload_of(link_message_fixture("valid", VALID_FIXTURE))
    assert "actor" not in payload
    assert RefreshPayload.model_validate(payload).actor is None


def test_a_refresh_carrying_a_taunt_round_trips_it() -> None:
    fixture = link_message_fixture("valid", VALID_FIXTURE)

    payload = _payload_of(validate.round_trip("link_message", fixture))

    assert payload["taunts"] == _payload_of(fixture)["taunts"]


def test_a_refresh_without_taunts_dumps_no_taunts_key() -> None:
    """Absent goes out absent, unlike ``hello``'s list: a floor refresh is every refresh without one."""
    dumped = validate.round_trip("link_message", link_message_fixture("valid", "06_refresh.json"))

    assert "taunts" not in _payload_of(dumped)


def test_a_taunt_missing_its_boss_name_is_refused_on_both_sides() -> None:
    check = validate.check_document("link_message", link_message_fixture("invalid", MISSING_BOSS_NAME_FIXTURE))

    assert not check.schema_valid
    assert not check.pydantic_valid


def test_an_explicit_null_taunts_is_refused_on_both_sides() -> None:
    fixture = link_message_fixture("valid", "06_refresh.json")
    _payload_of(fixture)["taunts"] = None

    check = validate.check_document("link_message", fixture)

    assert not check.schema_valid
    assert not check.pydantic_valid


def test_the_schema_description_states_the_one_shot_push_not_hellos_resend() -> None:
    defs = validate.load_schema("link_message")["$defs"]
    description = defs["refresh"]["description"]

    assert "`taunts` is a live push" in description
    assert "sent exactly once" in description
    assert "never resent on a later refresh" in description
    assert HELLO_RESEND_PHRASE not in description
    assert HELLO_RESEND_PHRASE in defs["hello"]["description"]


def test_the_model_docstring_states_the_one_shot_push_not_hellos_resend() -> None:
    refresh_doc = inspect.getdoc(RefreshPayload)
    hello_doc = inspect.getdoc(HelloPayload)
    assert refresh_doc is not None
    assert hello_doc is not None

    assert "pushed once" in refresh_doc
    assert "not ``hello``'s resend" in refresh_doc
    assert HELLO_RESEND_PHRASE not in refresh_doc
    assert HELLO_RESEND_PHRASE in hello_doc
