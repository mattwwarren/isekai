"""Every golden fixture is judged twice: by JSON Schema and by the Pydantic models.

The two verdicts must agree with each other and with the fixture's directory
label, so a drift between the schema and the hand-written models is a test
failure rather than a mystery (RFC 0001, Epic I).
"""

from __future__ import annotations

import enum
import json
from pathlib import Path

import pytest

from isekai_oracle.contract import common, dump_matrix, validate

MIN_FIXTURES_PER_TYPE = 3


def _all_fixtures() -> list[tuple[str, str, Path]]:
    return [
        (doc_type, kind, path)
        for doc_type in validate.DOC_TYPES
        for kind in validate.FIXTURE_KINDS
        for path in validate.iter_fixtures(doc_type, kind)
    ]


def _fixture_id(case: tuple[str, str, Path]) -> str:
    doc_type, kind, path = case
    return f"{doc_type}/{kind}/{path.name}"


ALL_FIXTURES = _all_fixtures()


@pytest.mark.parametrize("case", ALL_FIXTURES, ids=_fixture_id)
def test_schema_and_pydantic_agree(case: tuple[str, str, Path]) -> None:
    doc_type, _kind, path = case
    check = validate.check_fixture(doc_type, path)

    assert check.schema_valid == check.pydantic_valid, (
        f"{_fixture_id(case)}: JSON Schema says {check.schema_valid}, "
        f"Pydantic says {check.pydantic_valid} ({check.detail})"
    )


@pytest.mark.parametrize("case", ALL_FIXTURES, ids=_fixture_id)
def test_verdict_matches_directory_label(case: tuple[str, str, Path]) -> None:
    doc_type, kind, path = case
    check = validate.check_fixture(doc_type, path)
    expected = kind == "valid"

    assert check.schema_valid is expected, f"{_fixture_id(case)}: schema verdict {check.schema_valid} ({check.detail})"
    assert check.pydantic_valid is expected, (
        f"{_fixture_id(case)}: pydantic verdict {check.pydantic_valid} ({check.detail})"
    )


VALID_FIXTURES = [(doc_type, kind, path) for doc_type, kind, path in ALL_FIXTURES if kind == "valid"]


@pytest.mark.parametrize("case", VALID_FIXTURES, ids=_fixture_id)
def test_valid_fixtures_round_trip_through_the_serializer(case: tuple[str, str, Path]) -> None:
    """A fixture the models accept must still validate after the models dump it back.

    Reading a fixture proves the schema and the models agree on what may arrive;
    it says nothing about what the oracle *emits*. #104 was exactly that gap: a
    document parsed fine, then serialized ``taught_by``/``costs.mana`` as
    explicit nulls the schema rejects. Dump and re-validate closes it.
    """
    doc_type, _kind, path = case
    document = validate.strip_underscore_keys(json.loads(path.read_text()))

    check = validate.check_document(doc_type, validate.round_trip(doc_type, document))

    assert check.schema_valid, f"{_fixture_id(case)} fails schema after a round trip: {check.detail}"
    assert check.pydantic_valid, f"{_fixture_id(case)} fails pydantic after a round trip: {check.detail}"


@pytest.mark.parametrize("doc_type", validate.DOC_TYPES)
def test_invalid_fixtures_name_their_violation(doc_type: str) -> None:
    invalid = validate.iter_fixtures(doc_type, "invalid")
    assert invalid, f"{doc_type} has no invalid fixture"

    for path in invalid:
        doc = json.loads(path.read_text())
        reason = doc.get("_reason")
        assert isinstance(reason, str), f"{path.name} carries no _reason string"
        assert reason.strip(), f"{path.name} carries an empty _reason"


@pytest.mark.parametrize("doc_type", validate.DOC_TYPES)
def test_at_least_three_golden_documents_per_type(doc_type: str) -> None:
    total = sum(len(validate.iter_fixtures(doc_type, kind)) for kind in validate.FIXTURE_KINDS)
    assert total >= MIN_FIXTURES_PER_TYPE


def test_underscore_keys_are_stripped_recursively() -> None:
    stripped = validate.strip_underscore_keys(
        {"_reason": "x", "keep": 1, "nested": {"_note": "y", "deep": [{"_skip": True, "ok": 2}]}}
    )

    assert stripped == {"keep": 1, "nested": {"deep": [{"ok": 2}]}}


def test_target_paths_mirror_the_schema_enum() -> None:
    """The oracle builds TARGET_PATHS by cartesian product; common.json lists them literally."""
    schema_paths = set(validate.load_schema("common")["$defs"]["target_path"]["enum"])

    assert schema_paths == common.TARGET_PATHS
    # RFC 0015 S1: 52 + 4 + 2 + 6 = 64 (verb params, mana/hp/will max+regen, body max, attributes)
    assert len(schema_paths) == 64


def test_verb_enum_mirrors_the_schema_enum() -> None:
    schema_verbs = set(validate.load_schema("common")["$defs"]["verb"]["enum"])

    assert {v.value for v in common.Verb} == schema_verbs


MIRRORED_ENUMS = [
    (common.Outcome, "outcome"),
    (common.TargetKind, "target_kind"),
    (common.DecayClass, "decay_class"),
    (common.EffectOp, "effect_op"),
    (common.EffectForm, "effect_form"),
    (common.BacklashOp, "backlash_op"),
    (common.MotifKind, "motif_kind"),
    (common.ConditionOp, "condition_op"),
    (common.RoomKind, "room_kind"),
    (common.FloorEventKind, "floor_event_kind"),
    (common.ActorKind, "actor_kind"),
    (common.RumorAbout, "rumor_about"),
    (common.DownedOption, "downed_option"),
    (common.PaidWith, "paid_with"),
    (common.DamageType, "damage_type"),
]


@pytest.mark.parametrize("case", MIRRORED_ENUMS, ids=lambda case: case[1])
def test_enum_mirrors_the_schema_enum(case: tuple[type[enum.StrEnum], str]) -> None:
    enum_cls, defs_key = case
    schema_values = set(validate.load_schema("common")["$defs"][defs_key]["enum"])

    assert {member.value for member in enum_cls} == schema_values


def test_unknown_doc_type_is_rejected() -> None:
    with pytest.raises(KeyError):
        validate.check_document("nonexistent", {})


def test_matrix_covers_every_fixture() -> None:
    matrix = validate.build_matrix()

    assert set(matrix) == {_fixture_id(case) for case in ALL_FIXTURES}
    assert all(set(entry) == {"schema_valid"} for entry in matrix.values())


def test_dump_matrix_writes_the_agreed_shape(tmp_path: Path) -> None:
    out = tmp_path / "contract-results.json"

    dump_matrix.main(["--out", str(out)])

    written = json.loads(out.read_text())
    assert written == validate.build_matrix()
