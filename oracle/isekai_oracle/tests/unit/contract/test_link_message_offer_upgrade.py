"""An offer candidate can be an evolution or a fusion (RFC 0017 S1).

An ``offer`` candidate is a Skill with one optional addition, ``upgrade``
(proposal D-OFFERGEN, not yet in ARCHITECTURE.md): ``{"kind": "evolve" | "fuse",
"parents": [...]}``, one parent for an evolve and an ``[elder, younger]`` pair
for a fuse. Without it the candidate is a new skill, exactly as before.
``upgrade`` is optional and never null, lives on the offer candidate only (a
``grant``'s skill refuses it), counts as a candidate for ``exhausted``, and is
picked by an ordinary ``skill_id``. The schema restates skill's ten properties
by reference in ``$defs/offer_candidate``, so a parity test pins them to
``skill.json``.

These sit beside ``test_fixtures.py``'s sweep, which proves only that the
schema and the models agree on each fixture's verdict, not why.
"""

from __future__ import annotations

import pytest
from pydantic import JsonValue, ValidationError

from isekai_oracle.contract import validate
from isekai_oracle.contract.link_message import (
    LINK_MESSAGE_ADAPTER,
    GrantMessage,
    OfferChoiceMessage,
    OfferMessage,
)
from isekai_oracle.contract.link_offer import (
    FUSE_PAIR_REPEATS_SKILL,
    UPGRADE_KINDS,
    EvolveUpgrade,
    FuseUpgrade,
    OfferCandidate,
    OfferPayload,
)
from isekai_oracle.contract.skill import Skill
from isekai_oracle.tests.helpers.contract_fixtures import link_message_def, link_message_fixture, payload_of, refusal

ACCEPTANCE = "172_offer_with_evolve_and_fuse_upgrades.json"
EVOLVE_ONLY = "173_offer_with_evolve_upgrade_only.json"
FUSE_ONLY = "174_offer_with_fuse_upgrade_only.json"
PICK = "175_offer_choice_upgrade_candidate.json"
GRANT_WITH_UPGRADE = "190_grant_skill_with_upgrade.json"
VALID_OFFERS = [ACCEPTANCE, EVOLVE_ONLY, FUSE_ONLY]
UP: tuple[int | str, ...] = ("payload", "candidates", 0, "upgrade")
INVALID_OFFERS: dict[str, tuple[str, tuple[int | str, ...]]] = {
    "177_offer_upgrade_kind_unknown.json": ("union_tag_invalid", UP),
    "178_offer_upgrade_kind_missing.json": ("union_tag_not_found", UP),
    "179_offer_upgrade_kind_null.json": ("union_tag_invalid", UP),
    "180_offer_upgrade_evolve_two_parents.json": ("too_long", (*UP, "evolve", "parents")),
    "181_offer_upgrade_evolve_no_parents.json": ("too_short", (*UP, "evolve", "parents")),
    "182_offer_upgrade_fuse_one_parent.json": ("too_short", (*UP, "fuse", "parents")),
    "183_offer_upgrade_fuse_three_parents.json": ("too_long", (*UP, "fuse", "parents")),
    "184_offer_upgrade_fuse_self_pair.json": (FUSE_PAIR_REPEATS_SKILL, (*UP, "fuse", "parents")),
    "185_offer_upgrade_parents_missing.json": ("missing", (*UP, "evolve", "parents")),
    "186_offer_upgrade_null.json": ("value_error", UP),
    "187_offer_upgrade_unknown_key.json": ("extra_forbidden", (*UP, "evolve", "merge")),
    "188_offer_upgrade_parent_empty_string.json": ("string_too_short", (*UP, "evolve", "parents", 0)),
    "189_offer_exhausted_true_with_upgrade_candidate.json": ("value_error", ("payload",)),
}


def _verdict(frame: JsonValue) -> tuple[bool, bool]:
    check = validate.check_document("link_message", frame)
    return check.schema_valid, check.pydantic_valid


def _candidates(frame: dict[str, JsonValue]) -> list[JsonValue]:
    candidates = payload_of(frame)["candidates"]
    assert isinstance(candidates, list)
    return candidates


def _first_candidate(frame: dict[str, JsonValue]) -> dict[str, JsonValue]:
    candidate = _candidates(frame)[0]
    assert isinstance(candidate, dict)
    return candidate


def _properties(definition: dict[str, JsonValue]) -> dict[str, JsonValue]:
    properties = definition["properties"]
    assert isinstance(properties, dict)
    return properties


@pytest.mark.parametrize("name", VALID_OFFERS)
def test_the_valid_offers_parse_and_round_trip_byte_for_byte(name: str) -> None:
    fixture = link_message_fixture("valid", name)

    LINK_MESSAGE_ADAPTER.validate_python(fixture)
    round_tripped = validate.round_trip("link_message", fixture)
    check = validate.check_document("link_message", round_tripped)

    assert check.schema_valid, check.detail
    assert check.pydantic_valid, check.detail
    assert round_tripped == fixture


def test_the_acceptance_offer_carries_a_new_skill_an_evolution_and_a_fusion() -> None:
    message = OfferMessage.model_validate(link_message_fixture("valid", ACCEPTANCE))

    new, evolved, fused = message.payload.candidates
    assert new.upgrade is None
    assert isinstance(evolved.upgrade, EvolveUpgrade)
    assert evolved.upgrade.parents == evolved.lineage[-1:] == ["skill:held-look"]
    assert isinstance(fused.upgrade, FuseUpgrade)
    assert fused.upgrade.parents == fused.lineage[-2:] == ["skill:tide-step", "skill:answering-cut"]
    assert message.payload.exhausted is False


@pytest.mark.parametrize("name", [EVOLVE_ONLY, FUSE_ONLY])
def test_an_upgrade_only_offer_is_not_exhausted(name: str) -> None:
    fixture = link_message_fixture("valid", name)
    payload = payload_of(fixture)

    assert len(_candidates(fixture)) == 1
    assert payload["exhausted"] is False
    assert "evolve" not in payload
    assert "fuse" not in payload


def test_the_pick_of_an_upgrade_candidate_is_an_ordinary_skill_id() -> None:
    fixture = link_message_fixture("valid", PICK)
    offered = link_message_fixture("valid", ACCEPTANCE)

    message = OfferChoiceMessage.model_validate(fixture)
    dumped = payload_of(validate.round_trip("link_message", fixture))

    assert message.payload.skill_id == "skill:undertow"
    assert payload_of(fixture)["offer_id"] == payload_of(offered)["offer_id"]
    offered_ids = [candidate["id"] for candidate in _candidates(offered) if isinstance(candidate, dict)]
    assert message.payload.skill_id in offered_ids
    # The model dumps its default ``declined: false``, as it does for 12_offer_choice.json.
    assert dumped == {**payload_of(fixture), "declined": False}
    assert None not in dumped.values()


@pytest.mark.parametrize(("name", "expected"), list(INVALID_OFFERS.items()))
def test_an_invalid_upgrade_is_refused_on_both_sides_and_the_model_says_why(
    name: str, expected: tuple[str, tuple[int | str, ...]]
) -> None:
    assert refusal(OfferMessage, "link_message", name) == [expected]
    assert _verdict(link_message_fixture("invalid", name)) == (False, False)


def test_a_grant_skill_refuses_upgrade_on_both_sides() -> None:
    assert refusal(GrantMessage, "link_message", GRANT_WITH_UPGRADE) == [
        ("extra_forbidden", ("payload", "skill", "upgrade"))
    ]
    assert _verdict(link_message_fixture("invalid", GRANT_WITH_UPGRADE)) == (False, False)


def test_skill_itself_still_refuses_upgrade() -> None:
    candidate = _first_candidate(link_message_fixture("valid", EVOLVE_ONLY))

    with pytest.raises(ValidationError) as caught:
        Skill.model_validate(candidate)

    assert [(error["type"], tuple(error["loc"])) for error in caught.value.errors()] == [
        ("extra_forbidden", ("upgrade",))
    ]


def test_a_candidate_with_upgrade_still_gets_full_skill_validation() -> None:
    frame = link_message_fixture("valid", EVOLVE_ONLY)
    _first_candidate(frame)["costs"] = {"mana": -1}

    # The schema refusing it proves ``skill.json#/properties/costs`` resolves its nested ``#/$defs/costs``.
    assert _verdict(frame) == (False, False)


def test_a_candidate_without_upgrade_dumps_no_key_and_no_null() -> None:
    fixture = link_message_fixture("valid", ACCEPTANCE)
    round_tripped = validate.round_trip("link_message", fixture)
    assert isinstance(round_tripped, dict)
    dumped = _candidates(round_tripped)

    first, evolved, fused = dumped
    assert isinstance(first, dict)
    assert isinstance(evolved, dict)
    assert isinstance(fused, dict)
    assert "upgrade" not in first
    assert evolved["upgrade"] == {"kind": "evolve", "parents": ["skill:held-look"]}
    assert fused["upgrade"] == {"kind": "fuse", "parents": ["skill:tide-step", "skill:answering-cut"]}


def test_a_null_upgrade_is_refused_as_absent_not_null() -> None:
    with pytest.raises(ValidationError) as caught:
        OfferMessage.model_validate(link_message_fixture("invalid", "186_offer_upgrade_null.json"))

    assert "upgrade must be omitted, not null" in caught.value.errors()[0]["msg"]


def test_the_offer_candidate_restates_skill_by_reference_and_adds_only_upgrade() -> None:
    candidate = link_message_def("offer_candidate")
    skill = validate.load_schema("skill")
    properties = _properties(candidate)
    skill_properties = skill["properties"]
    assert isinstance(skill_properties, dict)

    assert set(properties) - {"upgrade"} == set(skill_properties) == set(Skill.model_fields)
    for key in skill_properties:
        assert properties[key] == {"$ref": f"skill.json#/properties/{key}"}, key
    assert properties["upgrade"] == {"$ref": "#/$defs/upgrade"}
    assert candidate["required"] == skill["required"]
    assert candidate["additionalProperties"] is False


def test_the_offer_candidate_model_is_skill_plus_an_optional_upgrade() -> None:
    assert set(OfferCandidate.model_fields) == {*Skill.model_fields, "upgrade"}
    info = OfferCandidate.model_fields["upgrade"]
    assert not info.is_required()
    assert info.default is None
    assert {name for name, field in OfferCandidate.model_fields.items() if field.is_required()} == {
        name for name, field in Skill.model_fields.items() if field.is_required()
    }


def test_the_offer_candidates_are_offer_candidates_on_both_sides() -> None:
    candidates = _properties(link_message_def("offer"))["candidates"]
    assert isinstance(candidates, dict)

    assert candidates["items"] == {"$ref": "#/$defs/offer_candidate"}
    assert candidates["maxItems"] == 3
    assert OfferPayload.model_fields["candidates"].annotation == list[OfferCandidate]


def test_the_upgrade_kinds_are_the_same_on_both_sides() -> None:
    upgrade = link_message_def("upgrade")
    properties = _properties(upgrade)
    kind = properties["kind"]
    assert isinstance(kind, dict)

    assert kind["enum"] == list(UPGRADE_KINDS) == ["evolve", "fuse"]
    assert upgrade["required"] == ["kind", "parents"]
    assert upgrade["additionalProperties"] is False
    assert set(EvolveUpgrade.model_fields) == set(FuseUpgrade.model_fields) == set(properties)


@pytest.mark.parametrize(
    ("upgrade", "expected"),
    [
        ({"kind": "evolve", "parents": ["skill:held-look"]}, True),
        ({"kind": "fuse", "parents": ["skill:tide-step", "skill:answering-cut"]}, True),
        ({"kind": "evolve", "parents": ["skill:held-look", "skill:tide-step"]}, False),
        ({"kind": "fuse", "parents": ["skill:tide-step"]}, False),
        ({"kind": "fuse", "parents": ["skill:tide-step", "skill:tide-step"]}, False),
    ],
)
def test_the_parent_count_follows_the_kind_on_both_sides(upgrade: dict[str, JsonValue], expected: bool) -> None:
    frame = link_message_fixture("valid", EVOLVE_ONLY)
    _first_candidate(frame)["upgrade"] = upgrade

    assert _verdict(frame) == (expected, expected)


def test_the_deprecated_entry_picks_still_validate() -> None:
    for name in ("135_offer_choice_evolve.json", "136_offer_choice_fuse.json", "12_offer_choice_skill.json"):
        assert _verdict(link_message_fixture("valid", name)) == (True, True), name
