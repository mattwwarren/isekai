"""The ``evolve`` and ``fuse`` entries of a level-up offer and the four-way pick (RFC 0015 S4).

An ``offer`` may carry ``evolve``, the held skill ids the menu may evolve, and
``fuse``, the held ``[elder, younger]`` pairs it may fuse (proposals
D-EVOLVEPICK and D-FUSE, not yet in ARCHITECTURE.md). Each is optional, never
null, absent when empty, at most ``MAX_OFFER_CANDIDATES`` entries, with no
repeated id or pair and no pair naming one skill twice. ``exhausted`` is true
exactly when candidates, ``evolve`` and ``fuse`` are all empty or absent, so an
offer with no candidate but an entry is valid with ``exhausted: false``. The
``offer_choice`` pick names exactly one of ``skill_id``, ``evolve_id``,
``fuse_ids`` or ``declined``.

These sit beside ``test_fixtures.py``'s sweep, which proves only that the
schema and the models agree on each fixture's verdict, not why.
"""

from __future__ import annotations

import itertools

import pytest
from pydantic import JsonValue, ValidationError

from isekai_oracle.contract import validate
from isekai_oracle.contract.link_message import LINK_MESSAGE_ADAPTER, OfferChoiceMessage, OfferMessage
from isekai_oracle.contract.link_offer import (
    FUSE_PAIR_REPEATS_SKILL,
    MAX_OFFER_CANDIDATES,
    OFFER_ENTRY_DUPLICATE,
    OfferChoicePayload,
    OfferPayload,
    offer_exhausted,
)
from isekai_oracle.tests.helpers.contract_fixtures import link_message_def, link_message_fixture, payload_of, refusal

OFFER = "10_offer.json"
OFFER_EXHAUSTED = "11_offer_exhausted.json"
PICK = "12_offer_choice.json"
OFFER_ID = "9b1f2c7a-0d64-4d1e-8a3b-5c7e2f409a11"
PAIR: list[JsonValue] = ["skill:riptide", "skill:answering-cut"]
VALID_OFFERS = [
    "130_offer_with_evolve.json",
    "131_offer_with_fuse.json",
    "132_offer_with_evolve_and_fuse.json",
    "133_offer_evolve_only_not_exhausted.json",
    "134_offer_fuse_only_not_exhausted.json",
]
VALID_PICKS = ["135_offer_choice_evolve.json", "136_offer_choice_fuse.json"]
INVALID_OFFERS: dict[str, tuple[str, tuple[int | str, ...]]] = {
    "139_offer_evolve_empty.json": ("too_short", ("payload", "evolve")),
    "140_offer_fuse_empty.json": ("too_short", ("payload", "fuse")),
    "141_offer_evolve_null.json": ("value_error", ("payload", "evolve")),
    "142_offer_fuse_null.json": ("value_error", ("payload", "fuse")),
    "143_offer_evolve_duplicate_id.json": (OFFER_ENTRY_DUPLICATE, ("payload",)),
    "144_offer_evolve_over_cap.json": ("too_long", ("payload", "evolve")),
    "145_offer_evolve_id_empty_string.json": ("string_too_short", ("payload", "evolve", 0)),
    "146_offer_fuse_pair_of_one.json": ("too_short", ("payload", "fuse", 0)),
    "147_offer_fuse_pair_of_three.json": ("too_long", ("payload", "fuse", 0)),
    "148_offer_fuse_self_pair.json": (FUSE_PAIR_REPEATS_SKILL, ("payload", "fuse", 0)),
    "149_offer_fuse_duplicate_pair.json": (OFFER_ENTRY_DUPLICATE, ("payload",)),
    "150_offer_fuse_over_cap.json": ("too_long", ("payload", "fuse")),
    "151_offer_unknown_key.json": ("extra_forbidden", ("payload", "merge")),
    "152_offer_exhausted_true_with_evolve.json": ("value_error", ("payload",)),
    "153_offer_exhausted_false_nothing_offered.json": ("value_error", ("payload",)),
}
INVALID_PICKS: dict[str, tuple[str, tuple[int | str, ...]]] = {
    "154_offer_choice_evolve_and_skill.json": ("value_error", ("payload",)),
    "155_offer_choice_fuse_and_evolve.json": ("value_error", ("payload",)),
    "156_offer_choice_evolve_and_declined.json": ("value_error", ("payload",)),
    "157_offer_choice_none.json": ("value_error", ("payload",)),
    "158_offer_choice_evolve_id_null.json": ("value_error", ("payload", "evolve_id")),
    "159_offer_choice_fuse_ids_null.json": ("value_error", ("payload", "fuse_ids")),
    "160_offer_choice_evolve_id_empty.json": ("string_too_short", ("payload", "evolve_id")),
    "161_offer_choice_fuse_ids_pair_of_one.json": ("too_short", ("payload", "fuse_ids")),
    "162_offer_choice_fuse_ids_pair_of_three.json": ("too_long", ("payload", "fuse_ids")),
    "163_offer_choice_fuse_ids_self_pair.json": (FUSE_PAIR_REPEATS_SKILL, ("payload", "fuse_ids")),
    "169_offer_choice_unknown_key.json": ("extra_forbidden", ("payload", "merge_ids")),
}
PICK_KEYS: dict[str, JsonValue] = {
    "skill_id": "skill:tide-step",
    "evolve_id": "skill:riptide",
    "fuse_ids": PAIR,
    "declined": True,
}


def _offer(*, candidates: int, evolve: bool, fuse: bool, exhausted: bool) -> dict[str, JsonValue]:
    """The golden ``10_offer`` frame reshaped: its first ``candidates`` skills, and the entries asked for."""
    frame = link_message_fixture("valid", OFFER)
    payload = payload_of(frame)
    skills = payload["candidates"]
    assert isinstance(skills, list)
    payload["candidates"] = skills[:candidates]
    payload["exhausted"] = exhausted
    if evolve:
        payload["evolve"] = ["skill:riptide"]
    if fuse:
        payload["fuse"] = [PAIR]
    return frame


def _pick(*keys: str, declined_false: bool = False) -> dict[str, JsonValue]:
    payload: dict[str, JsonValue] = {"offer_id": OFFER_ID}
    payload.update({key: PICK_KEYS[key] for key in keys})
    if declined_false:
        payload["declined"] = False
    return {"type": "offer_choice", "seq": 45, "payload": payload}


def _verdicts(frame: dict[str, JsonValue]) -> tuple[bool, bool]:
    check = validate.check_document("link_message", frame)
    return check.schema_valid, check.pydantic_valid


@pytest.mark.parametrize("name", VALID_OFFERS)
def test_the_valid_offers_parse_and_round_trip_byte_for_byte(name: str) -> None:
    fixture = link_message_fixture("valid", name)

    LINK_MESSAGE_ADAPTER.validate_python(fixture)
    round_tripped = validate.round_trip("link_message", fixture)
    check = validate.check_document("link_message", round_tripped)

    assert check.schema_valid, check.detail
    assert check.pydantic_valid, check.detail
    assert round_tripped == fixture


def test_an_offer_with_no_entries_is_unchanged() -> None:
    for name in (OFFER, OFFER_EXHAUSTED):
        fixture = link_message_fixture("valid", name)
        dumped = payload_of(validate.round_trip("link_message", fixture))

        assert "evolve" not in dumped
        assert "fuse" not in dumped
        assert dumped == payload_of(fixture)


@pytest.mark.parametrize(
    "name", ["133_offer_evolve_only_not_exhausted.json", "134_offer_fuse_only_not_exhausted.json"]
)
def test_an_entry_only_offer_has_no_candidates_and_is_not_exhausted(name: str) -> None:
    payload = payload_of(link_message_fixture("valid", name))

    assert payload["candidates"] == []
    assert payload["exhausted"] is False


@pytest.mark.parametrize(("name", "expected"), list(INVALID_OFFERS.items()))
def test_an_invalid_offer_is_refused_on_both_sides_and_the_model_says_why(
    name: str, expected: tuple[str, tuple[int | str, ...]]
) -> None:
    assert refusal(OfferMessage, "link_message", name) == [expected]
    assert _verdicts(link_message_fixture("invalid", name)) == (False, False)


@pytest.mark.parametrize(("name", "expected"), list(INVALID_PICKS.items()))
def test_an_invalid_pick_is_refused_on_both_sides_and_the_model_says_why(
    name: str, expected: tuple[str, tuple[int | str, ...]]
) -> None:
    assert refusal(OfferChoiceMessage, "link_message", name) == [expected]
    assert _verdicts(link_message_fixture("invalid", name)) == (False, False)


def test_the_offer_model_and_schema_name_the_same_fields_and_require_the_same_ones() -> None:
    schema = link_message_def("offer")
    properties = schema["properties"]
    required = schema["required"]
    assert isinstance(properties, dict)
    assert isinstance(required, list)

    assert (
        set(properties) == set(OfferPayload.model_fields) == {"offer_id", "candidates", "evolve", "fuse", "exhausted"}
    )
    assert set(required) == {name for name, field in OfferPayload.model_fields.items() if field.is_required()}
    assert set(required) == {"offer_id", "candidates", "exhausted"}
    assert schema["additionalProperties"] is False


def test_the_entry_cap_is_the_candidates_cap_on_both_sides() -> None:
    properties = link_message_def("offer")["properties"]
    assert isinstance(properties, dict)
    evolve, fuse, candidates = properties["evolve"], properties["fuse"], properties["candidates"]
    assert isinstance(evolve, dict)
    assert isinstance(fuse, dict)
    assert isinstance(candidates, dict)

    assert evolve["maxItems"] == fuse["maxItems"] == candidates["maxItems"] == MAX_OFFER_CANDIDATES
    assert evolve["minItems"] == fuse["minItems"] == 1
    assert evolve["uniqueItems"] is True
    assert fuse["uniqueItems"] is True
    for field in ("evolve", "fuse"):
        info = OfferPayload.model_fields[field]
        assert not info.is_required()
        assert info.default is None


def test_a_fuse_pair_repeated_in_reverse_order_is_not_a_repeat() -> None:
    frame = _offer(candidates=0, evolve=False, fuse=False, exhausted=False)
    payload_of(frame)["fuse"] = [PAIR, list(reversed(PAIR))]

    assert _verdicts(frame) == (True, True)


@pytest.mark.parametrize(
    ("candidates", "evolve", "fuse"),
    list(itertools.product([0, 1, 3], [False, True], [False, True])),
)
def test_exhausted_is_true_exactly_when_candidates_evolve_and_fuse_are_all_empty(
    candidates: int, evolve: bool, fuse: bool
) -> None:
    empty = candidates == 0 and not evolve and not fuse

    right = _offer(candidates=candidates, evolve=evolve, fuse=fuse, exhausted=empty)
    wrong = _offer(candidates=candidates, evolve=evolve, fuse=fuse, exhausted=not empty)

    assert _verdicts(right) == (True, True)
    assert _verdicts(wrong) == (False, False)
    assert offer_exhausted([None] * candidates, ["e"] if evolve else (), [("a", "b")] if fuse else ()) is empty


def test_offer_exhausted_is_the_one_definition() -> None:
    assert offer_exhausted([]) is True
    assert offer_exhausted([], (), ()) is True
    assert offer_exhausted(["skill"]) is False
    assert offer_exhausted([], ["skill"]) is False
    assert offer_exhausted([], (), [("a", "b")]) is False


def test_an_offer_entry_is_absent_not_null_in_the_model() -> None:
    for field in ("evolve", "fuse"):
        frame = _offer(candidates=1, evolve=False, fuse=False, exhausted=False)
        payload_of(frame)[field] = None

        with pytest.raises(ValidationError) as caught:
            OfferMessage.model_validate(frame)

        assert "must be omitted, not null" in caught.value.errors()[0]["msg"]


@pytest.mark.parametrize("keys", [[], ["declined"]])
def test_a_pick_of_nothing_or_of_declined_alone_is_judged_by_the_declined_rule(keys: list[str]) -> None:
    frame = _pick(*keys)

    assert _verdicts(frame) == ((True, True) if keys else (False, False))


def test_the_pick_accepts_each_single_outcome_and_refuses_every_combination_of_two_or_more() -> None:
    names = list(PICK_KEYS)
    for size in range(1, len(names) + 1):
        for keys in itertools.combinations(names, size):
            expected = size == 1
            assert _verdicts(_pick(*keys)) == (expected, expected), keys


@pytest.mark.parametrize("key", ["skill_id", "evolve_id", "fuse_ids"])
def test_declined_false_beside_a_pick_key_stays_valid(key: str) -> None:
    assert _verdicts(_pick(key, declined_false=True)) == (True, True)


def test_the_pick_model_and_schema_name_the_same_fields() -> None:
    schema = link_message_def("offer_choice")
    properties = schema["properties"]
    assert isinstance(properties, dict)

    assert set(properties) == set(OfferChoicePayload.model_fields)
    assert set(properties) == {"offer_id", "skill_id", "evolve_id", "fuse_ids", "declined"}
    assert schema["required"] == ["offer_id"]
    assert schema["additionalProperties"] is False


@pytest.mark.parametrize("name", VALID_PICKS)
def test_a_valid_pick_parses_and_dumps_the_outcome_it_names_and_nothing_null(name: str) -> None:
    fixture = link_message_fixture("valid", name)

    LINK_MESSAGE_ADAPTER.validate_python(fixture)
    dumped = payload_of(validate.round_trip("link_message", fixture))

    # The model dumps its default ``declined: false``, as it does for 12_offer_choice.json.
    assert dumped == {**payload_of(fixture), "declined": False}
    assert None not in dumped.values()
    assert _verdicts({"type": "offer_choice", "seq": 1, "payload": dumped}) == (True, True)
