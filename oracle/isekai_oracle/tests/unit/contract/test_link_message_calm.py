"""``vitals.calm_bonus`` is the one optional figure the vitals object carries (D-CALM, RFC 0006 S1).

The three pool bonuses travel together because a vitals naming only what moved
could not be told apart from one reporting a zero. Calm is exempt from that
argument: it is a bonus over the base meditation depth, so an absent key and an
explicit ``0.0`` are the same answer -- the base depth -- and "zero depth" is
not expressible here at all.

These tests sit beside ``test_fixtures.py``'s generic sweep rather than inside
it: the sweep proves the schema and the models agree on every fixture's
verdict, and says nothing about *which* key came back, which is the whole
question for a field whose absence is meaningful.
"""

from __future__ import annotations

import json
from typing import Any

import pytest
from pydantic import JsonValue, ValidationError

from isekai_oracle.contract import validate
from isekai_oracle.contract.link_message import Vitals

POOL_KEYS = {"hp_max_bonus", "will_max_bonus", "mana_max_bonus"}
POOLS: dict[str, float] = {"hp_max_bonus": 12.5, "will_max_bonus": 4.0, "mana_max_bonus": 0.0}


def _fixture(kind: str, name: str) -> JsonValue:
    """One golden fixture, annotations stripped the way ``check_fixture`` strips them.

    ``_reason`` is a fixture annotation, and ``ContractModel`` forbids extra
    keys, so every document is stripped before it reaches a model -- the same
    two lines ``test_fixtures.py`` runs.
    """
    path = next(p for p in validate.iter_fixtures("link_message", kind) if p.name == name)
    return validate.strip_underscore_keys(json.loads(path.read_text()))


def _vitals_of(document: JsonValue) -> dict[str, JsonValue]:
    """The vitals object of a refresh frame, narrowed from ``JsonValue`` for the assertions."""
    assert isinstance(document, dict)
    payload = document["payload"]
    assert isinstance(payload, dict)
    vitals = payload["vitals"]
    assert isinstance(vitals, dict)
    return vitals


def test_the_schema_and_the_model_name_the_same_vitals_fields() -> None:
    schema_properties = set(validate.load_schema("link_message")["$defs"]["vitals"]["properties"])

    assert schema_properties == set(Vitals.model_fields), "the schema and the pydantic model disagree on vitals"


def test_only_the_three_pool_bonuses_are_required() -> None:
    vitals_schema = validate.load_schema("link_message")["$defs"]["vitals"]

    assert set(vitals_schema["required"]) == POOL_KEYS
    assert "calm_bonus" not in vitals_schema["required"], "calm is the optional figure; requiring it breaks old frames"


def test_calm_bonus_is_an_unbounded_non_negative_number() -> None:
    vitals_schema = validate.load_schema("link_message")["$defs"]["vitals"]

    assert vitals_schema["properties"]["calm_bonus"] == {"type": "number", "minimum": 0}


def test_a_refresh_carrying_calm_round_trips_it() -> None:
    document = _fixture("valid", "20_refresh_with_calm.json")

    vitals = _vitals_of(validate.round_trip("link_message", document))

    assert vitals["calm_bonus"] == 7.5
    assert POOL_KEYS <= set(vitals), "calm rides beside the three pools, it does not replace them"


def test_a_vitals_omitting_calm_dumps_without_the_key() -> None:
    """Absent must stay absent through the serializer, never become a ``0.0`` the game reads as a figure."""
    document = _fixture("valid", "21_refresh_vitals_omitting_calm.json")

    vitals = _vitals_of(validate.round_trip("link_message", document))

    assert set(vitals) == POOL_KEYS
    assert "calm_bonus" not in vitals


def test_an_explicit_zero_stays_a_present_zero() -> None:
    """0.0 and absent mean the same depth, but the wire keeps whichever one arrived."""
    document = _fixture("valid", "22_refresh_vitals_calm_zero.json")

    vitals = _vitals_of(validate.round_trip("link_message", document))

    assert vitals["calm_bonus"] == 0.0
    assert vitals["calm_bonus"] is not None


def test_a_vitals_parsed_from_an_omitted_calm_holds_none() -> None:
    document = _fixture("valid", "21_refresh_vitals_omitting_calm.json")
    assert isinstance(document, dict)
    payload = document["payload"]
    assert isinstance(payload, dict)

    vitals = Vitals.model_validate(payload["vitals"])

    assert vitals.calm_bonus is None


def test_a_vitals_built_without_calm_emits_no_calm_key() -> None:
    """The compatibility pin: nothing credits calm until A1, and the oracle must keep emitting the old shape."""
    vitals = Vitals(hp_max_bonus=12.5, will_max_bonus=4.0, mana_max_bonus=0.0)

    assert vitals.calm_bonus is None
    assert set(vitals.model_dump(mode="json")) == POOL_KEYS


def test_an_explicit_null_calm_is_refused() -> None:
    """Pydantic would accept a null into ``float | None``; the schema never would, so a validator closes the gap."""
    with pytest.raises(ValidationError, match="must be omitted, not null"):
        Vitals.model_validate({**POOLS, "calm_bonus": None})


@pytest.mark.parametrize("calm", [-1.0, "deep"], ids=["negative", "not_a_number"])
def test_an_out_of_grammar_calm_is_refused(calm: Any) -> None:
    with pytest.raises(ValidationError):
        Vitals.model_validate({**POOLS, "calm_bonus": calm})


def test_the_near_miss_key_calm_is_refused() -> None:
    """``calm`` is not ``calm_bonus``; vitals is closed, so a near miss is a rejection, not a silent drop."""
    with pytest.raises(ValidationError):
        Vitals.model_validate({**POOLS, "calm": 7.5})
