"""Judge a golden fixture twice -- by JSON Schema and by the Pydantic models.

Both verdicts are reported so a test can assert they agree; a disagreement means
the hand-written models have drifted from ``contract/schema/``.
"""

from __future__ import annotations

import json
from dataclasses import dataclass, replace
from functools import cache
from pathlib import Path
from typing import Any

from jsonschema import Draft202012Validator
from pydantic import JsonValue, TypeAdapter, ValidationError
from referencing import Registry, Resource

from isekai_oracle.contract.backlash import Backlash
from isekai_oracle.contract.decay import DecayDebt, DecayDistribution
from isekai_oracle.contract.effect import Effect
from isekai_oracle.contract.event import Event
from isekai_oracle.contract.floor import Floor
from isekai_oracle.contract.link_message import LINK_MESSAGE_ADAPTER
from isekai_oracle.contract.marks import Marks
from isekai_oracle.contract.motif import Motif
from isekai_oracle.contract.rotation import StoredRotation
from isekai_oracle.contract.rumor import Rumor
from isekai_oracle.contract.skill import Skill

CONTRACT_ROOT = Path(__file__).resolve().parents[3] / "contract"
SCHEMA_DIR = CONTRACT_ROOT / "schema"
FIXTURE_DIR = CONTRACT_ROOT / "fixtures"

SCHEMA_BASE_URI = "https://isekai.invalid/contract/"
DOC_TYPES = (
    "event",
    "motif",
    "effect",
    "skill",
    "backlash",
    "floor",
    "rumor",
    "decay_debt",
    "decay_distribution",
    "link_message",
    "rotation",
    "marks",
)
FIXTURE_KINDS = ("valid", "invalid")
SCHEMA_NAMES = ("common", *DOC_TYPES)

_ADAPTERS: dict[str, TypeAdapter[Any]] = {
    "event": TypeAdapter(Event),
    "motif": TypeAdapter(Motif),
    "effect": TypeAdapter(Effect),
    "skill": TypeAdapter(Skill),
    "backlash": TypeAdapter(Backlash),
    "floor": TypeAdapter(Floor),
    "rumor": TypeAdapter(Rumor),
    "decay_debt": TypeAdapter(DecayDebt),
    "decay_distribution": TypeAdapter(DecayDistribution),
    "link_message": LINK_MESSAGE_ADAPTER,
    "rotation": TypeAdapter(StoredRotation),
    "marks": TypeAdapter(Marks),
}


@dataclass(frozen=True)
class FixtureCheck:
    """One document's two verdicts, plus why it was refused.

    ``path`` is None for a document validated in memory rather than read off
    disk -- a test asserts the generator's output through the same code path
    the golden fixtures go through, so the two can never diverge in what a
    test would catch. Nothing calls this at runtime.
    """

    doc_type: str
    schema_valid: bool
    pydantic_valid: bool
    detail: str | None
    path: Path | None = None


@cache
def load_schema(name: str) -> dict[str, Any]:
    schema: dict[str, Any] = json.loads((SCHEMA_DIR / f"{name}.json").read_text())
    return schema


@cache
def _validator(doc_type: str) -> Draft202012Validator:
    registry = Registry().with_resources(
        (f"{SCHEMA_BASE_URI}{name}.json", Resource.from_contents(load_schema(name))) for name in SCHEMA_NAMES
    )
    return Draft202012Validator(load_schema(doc_type), registry=registry)


def strip_underscore_keys(value: JsonValue) -> JsonValue:
    """Drop fixture annotations (``_reason`` and friends) before validating."""
    if isinstance(value, dict):
        return {k: strip_underscore_keys(v) for k, v in value.items() if not k.startswith("_")}
    if isinstance(value, list):
        return [strip_underscore_keys(item) for item in value]
    return value


def iter_fixtures(doc_type: str, kind: str) -> list[Path]:
    directory = FIXTURE_DIR / doc_type / kind
    if not directory.is_dir():
        return []
    return sorted(directory.glob("*.json"))


def matrix_key(doc_type: str, kind: str, path: Path) -> str:
    return f"{doc_type}/{kind}/{path.name}"


def check_document(doc_type: str, document: JsonValue) -> FixtureCheck:
    """Judge an in-memory document by both validators."""
    adapter = _ADAPTERS[doc_type]
    details: list[str] = []

    schema_error = next(iter(_validator(doc_type).iter_errors(document)), None)
    if schema_error is not None:
        details.append(f"schema: {schema_error.message}")

    pydantic_valid = True
    try:
        adapter.validate_python(document)
    except ValidationError as exc:
        pydantic_valid = False
        details.append(f"pydantic: {exc.errors()[0]['msg']}")

    return FixtureCheck(
        doc_type=doc_type,
        schema_valid=schema_error is None,
        pydantic_valid=pydantic_valid,
        detail="; ".join(details) or None,
    )


def round_trip(doc_type: str, document: JsonValue) -> JsonValue:
    """Parse a document into its model and dump it back out the way the wire sees it.

    Reading a fixture only proves what the oracle will *accept*; a test that
    re-checks this dump proves what it *emits*, which is where #104's explicit
    nulls hid. Nothing calls this at runtime.
    """
    adapter = _ADAPTERS[doc_type]
    dumped: JsonValue = adapter.dump_python(adapter.validate_python(document), mode="json", by_alias=True)
    return dumped


def check_fixture(doc_type: str, path: Path) -> FixtureCheck:
    document = strip_underscore_keys(json.loads(path.read_text()))
    check = check_document(doc_type, document)
    return replace(check, path=path)


def build_matrix() -> dict[str, dict[str, bool]]:
    """The oracle's half of the CI drift check, keyed identically to the game's."""
    return {
        matrix_key(doc_type, kind, path): {"schema_valid": check_fixture(doc_type, path).schema_valid}
        for doc_type in DOC_TYPES
        for kind in FIXTURE_KINDS
        for path in iter_fixtures(doc_type, kind)
    }
