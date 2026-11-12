"""``vitals.body_max_bonus``: the optional body-pool bonus (RFC 0015 S1, proposal D-GROWPOOL).

Absent is the only way to omit the figure: never null, never negative. Beside
``test_link_message_calm.py``, for the same reason that file exists: the generic
sweep does not say which key came back.
"""

from __future__ import annotations

import pytest
from pydantic import JsonValue, ValidationError

from isekai_oracle.contract import validate
from isekai_oracle.contract.link_growth import Vitals
from isekai_oracle.tests.helpers.contract_fixtures import link_message_fixture

BODY_FIXTURE = "81_refresh_vitals_body_max_bonus.json"
NEGATIVE_FIXTURE = "128_refresh_vitals_body_max_bonus_negative.json"
NULL_FIXTURE = "129_refresh_vitals_body_max_bonus_null.json"
POOL_KEYS = {"hp_max_bonus", "will_max_bonus", "mana_max_bonus"}


def _vitals_def() -> dict[str, JsonValue]:
    definition = validate.load_schema("link_message")["$defs"]["vitals"]
    assert isinstance(definition, dict)
    return definition


def _vitals_properties() -> dict[str, JsonValue]:
    properties = _vitals_def()["properties"]
    assert isinstance(properties, dict)
    return properties


def _vitals_required() -> list[JsonValue]:
    required = _vitals_def()["required"]
    assert isinstance(required, list)
    return required


def test_the_schema_vitals_properties_equal_the_model_fields() -> None:
    assert set(_vitals_properties()) == set(Vitals.model_fields)


def test_required_stays_exactly_the_three_pool_bonuses() -> None:
    assert set(_vitals_required()) == POOL_KEYS


def test_body_max_bonus_schema_is_a_non_negative_number() -> None:
    assert _vitals_properties()["body_max_bonus"] == {"type": "number", "minimum": 0}


def test_a_refresh_carrying_body_max_bonus_round_trips_it() -> None:
    dumped = validate.round_trip("link_message", link_message_fixture("valid", BODY_FIXTURE))

    assert isinstance(dumped, dict)
    payload = dumped["payload"]
    assert isinstance(payload, dict)
    vitals = payload["vitals"]
    assert isinstance(vitals, dict)
    assert vitals["body_max_bonus"] == 6.0


def test_a_vitals_omitting_body_max_bonus_dumps_without_the_key() -> None:
    vitals = Vitals(hp_max_bonus=12.5, will_max_bonus=4.0, mana_max_bonus=0.0)

    assert "body_max_bonus" not in vitals.model_dump(mode="json", exclude_none=True)


@pytest.mark.parametrize(
    ("name", "fragment"),
    [(NEGATIVE_FIXTURE, "greater than or equal to 0"), (NULL_FIXTURE, "body_max_bonus must be omitted, not null")],
)
def test_negative_and_null_are_refused(name: str, fragment: str) -> None:
    document = link_message_fixture("invalid", name)

    with pytest.raises(ValidationError, match=fragment):
        validate.round_trip("link_message", document)


def test_a_negative_model_value_is_refused() -> None:
    with pytest.raises(ValidationError):
        Vitals(hp_max_bonus=0.0, will_max_bonus=0.0, mana_max_bonus=0.0, body_max_bonus=-1.0)
