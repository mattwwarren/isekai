"""A ``shape`` effect wrote cells on a floor: the ``world_shaped`` frame (RFC 0012 proposal, S4).

``world_shaped`` travels game-to-oracle only, and it is not an Event: an Event
is one resolved verb use and carries a ``verb``, and this frame never reaches
credit or motif detection;
the oracle folds it into the run's record as a bounded count (RFC 0012 proposal D-LEAN).
Only a ``shape`` effect emits it; ambient seeding does not. Its payload names the body whose effect it was, the
floor index the caster stands on, the ``damage_type`` the effect carried, the
count of cells actually written (0 legal, no maximum), ``t_ticks`` in an
Event's unit, and optionally the sending game process's ``epoch`` (#335),
absent rather than null.

Nothing emits it yet (B9 is the first emitter). These sit beside
``test_fixtures.py``'s sweep, which proves only that the schema and the models
agree on each fixture's verdict.
"""

from __future__ import annotations

from typing import get_args

import pytest
from pydantic import JsonValue, ValidationError

from isekai_oracle.contract import validate
from isekai_oracle.contract.common import DamageType
from isekai_oracle.contract.link_message import LINK_MESSAGE_ADAPTER, LinkMessage, WorldShapedMessage
from isekai_oracle.contract.link_report import WorldShapedPayload
from isekai_oracle.tests.helpers.contract_fixtures import (
    link_message_fixture,
    payload_of,
    world_shaped_frame,
)

WORLD_SHAPED_FIELDS = {"actor", "floor", "damage_type", "cell_count", "t_ticks", "epoch"}
WORLD_SHAPED_REQUIRED = {"actor", "floor", "damage_type", "cell_count", "t_ticks"}
VALID_WORLD_SHAPED = [
    "62_world_shaped.json",
    "63_world_shaped_without_epoch.json",
    "64_world_shaped_cell_count_zero.json",
]
INVALID_WORLD_SHAPED = [
    "90_world_shaped_unknown_damage_type.json",
    "91_world_shaped_cell_count_negative.json",
    "92_world_shaped_cell_count_fractional.json",
    "93_world_shaped_actor_missing.json",
    "94_world_shaped_unknown_key.json",
    "95_world_shaped_epoch_null.json",
    "96_world_shaped_damage_type_null.json",
    "97_world_shaped_t_ms_instead_of_t_ticks.json",
]
CELL_COUNT_SENTENCE = (
    "is the count of cells actually written, after any cap and after a failed roll, 0 legal, "
    "and not an attempted or requested count"
)
T_TICKS_SENTENCE = "is in the same unit as an Event's"
FLOOR_SENTENCE = "is the floor index the caster stands on, as the other floor-scoped frames use it"


def _world_shaped_schema() -> dict[str, JsonValue]:
    schema: dict[str, JsonValue] = validate.load_schema("link_message")["$defs"]["world_shaped"]
    return schema


def _property(name: str) -> dict[str, JsonValue]:
    properties = _world_shaped_schema()["properties"]
    assert isinstance(properties, dict)
    definition = properties[name]
    assert isinstance(definition, dict)
    return definition


def _flat(text: str) -> str:
    """A docstring with its line breaks and indentation folded to single spaces."""
    return " ".join(text.split())


def test_the_schema_and_the_model_name_the_same_fields() -> None:
    schema = _world_shaped_schema()
    properties = schema["properties"]
    required = schema["required"]
    assert isinstance(properties, dict)
    assert isinstance(required, list)

    assert set(properties) == set(WorldShapedPayload.model_fields) == WORLD_SHAPED_FIELDS
    assert set(required) == WORLD_SHAPED_REQUIRED, "epoch is optional"
    assert {name for name, field in WorldShapedPayload.model_fields.items() if field.is_required()} == (
        WORLD_SHAPED_REQUIRED
    )
    assert schema["additionalProperties"] is False


def test_world_shaped_is_a_link_message_type_and_a_union_member() -> None:
    schema = validate.load_schema("link_message")
    branches = [branch["if"]["properties"]["type"]["const"] for branch in schema["allOf"]]

    assert schema["properties"]["type"]["enum"][-1] == "grant_report"
    assert "world_shaped" in branches
    union = get_args(get_args(LinkMessage)[0])
    assert WorldShapedMessage in union
    assert len(union) == len(schema["properties"]["type"]["enum"]) == 17


def test_cell_count_has_a_floor_of_zero_and_no_maximum() -> None:
    cell_count = _property("cell_count")

    assert cell_count["type"] == "integer"
    assert cell_count["minimum"] == 0
    assert "maximum" not in cell_count
    metadata = WorldShapedPayload.model_fields["cell_count"].metadata
    assert not any(hasattr(constraint, "le") or hasattr(constraint, "lt") for constraint in metadata)
    assert WorldShapedPayload.model_validate({**payload_of(world_shaped_frame()), "cell_count": 10**9}).cell_count


def test_the_damage_type_is_the_closed_vocabulary() -> None:
    assert _property("damage_type")["$ref"] == "common.json#/$defs/damage_type"


@pytest.mark.parametrize("damage_type", [member.value for member in DamageType])
def test_every_damage_type_is_accepted(damage_type: str) -> None:
    check = validate.check_document("link_message", world_shaped_frame(damage_type=damage_type))

    assert check.schema_valid, check.detail
    assert check.pydantic_valid, check.detail


@pytest.mark.parametrize("name", VALID_WORLD_SHAPED)
def test_a_world_shaped_frame_round_trips(name: str) -> None:
    fixture = link_message_fixture("valid", name)

    assert isinstance(LINK_MESSAGE_ADAPTER.validate_python(fixture), WorldShapedMessage)
    assert validate.round_trip("link_message", fixture) == fixture


def test_a_frame_without_epoch_dumps_without_the_key() -> None:
    """Absent goes out as absent, never as a null: a game from before #335."""
    payload = payload_of(
        validate.round_trip("link_message", link_message_fixture("valid", "63_world_shaped_without_epoch.json"))
    )

    assert "epoch" not in payload


def test_an_explicit_null_epoch_is_refused() -> None:
    with pytest.raises(ValidationError, match="must be omitted, not null"):
        WorldShapedPayload.model_validate({**payload_of(world_shaped_frame()), "epoch": None})


@pytest.mark.parametrize("name", INVALID_WORLD_SHAPED)
def test_an_invalid_world_shaped_fixture_is_refused_on_both_sides(name: str) -> None:
    check = validate.check_document("link_message", link_message_fixture("invalid", name))

    assert not check.schema_valid, f"the schema accepted {name}"
    assert not check.pydantic_valid, f"the model accepted {name}"


@pytest.mark.parametrize("value", [-1, 2.5], ids=["negative", "fractional"])
def test_a_cell_count_that_is_not_a_count_is_refused_by_both_validators(value: JsonValue) -> None:
    check = validate.check_document("link_message", world_shaped_frame(cell_count=value))

    assert not check.schema_valid
    assert not check.pydantic_valid


@pytest.mark.parametrize("field", ["floor", "cell_count", "t_ticks"])
def test_a_whole_float_is_accepted_as_the_game_may_send_one(field: str) -> None:
    """Lax on purpose: the game's ``is_integer`` accepts ``5.0``, and a strict field would close the socket on it."""
    check = validate.check_document("link_message", world_shaped_frame(**{field: 5.0}))

    assert check.schema_valid, check.detail
    assert check.pydantic_valid, check.detail


def test_the_schema_carries_the_semantic_sentences() -> None:
    description = _world_shaped_schema()["description"]
    assert isinstance(description, str)

    assert f"`cell_count` {CELL_COUNT_SENTENCE}" in description
    assert f"`t_ticks` {T_TICKS_SENTENCE} `t_ticks`" in description
    assert f"`floor` {FLOOR_SENTENCE}" in description
    assert "Only a `shape` effect emits it; ambient seeding does not." in description
    assert "not an Event" in description
    cell_count = _property("cell_count")["description"]
    assert isinstance(cell_count, str)
    assert "0 legal, and not an attempted or requested count" in cell_count
    t_ticks = _property("t_ticks")["description"]
    assert isinstance(t_ticks, str)
    assert "Not `t_ms`" in t_ticks


def test_the_model_docstring_carries_the_semantic_sentences() -> None:
    assert WorldShapedPayload.__doc__ is not None
    docstring = _flat(WorldShapedPayload.__doc__)

    assert f"``cell_count`` {CELL_COUNT_SENTENCE}" in docstring
    assert f"``t_ticks`` {T_TICKS_SENTENCE} ``t_ticks``" in docstring
    assert f"``floor`` {FLOOR_SENTENCE}" in docstring
