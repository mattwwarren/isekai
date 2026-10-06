"""Golden contract fixtures, loaded by name the way the validators see them.

Lifted out of ``tests/unit/contract/test_link_message_calm.py``, which held the
only copy: a second contract suite wanting the same frame by name is what made
it shared rather than private. ``doc_fixture`` loads a fixture of any document
type -- the floor and rotation suites read theirs through it -- and
``link_message_fixture`` is the link-only spelling most suites already use.
Neither of the other fixture loaders in the tree belongs here --
``tests/unit/skills/test_validator.py`` resolves skill and effect documents by a
different signature, and ``test_fixtures.py``'s sweep already holds the path it
is iterating. ``payload_of`` narrows a loaded frame's payload for the same
suites, so none of them keeps a private copy.
"""

from __future__ import annotations

import json

from pydantic import JsonValue

from isekai_oracle.contract import validate

DOWNED_FIXTURE = "23_downed.json"
PANEL_FIXTURE = "25_panel_struggle.json"
DEATH_FIXTURE = "30_death_after_downed.json"


def doc_fixture(doc_type: str, kind: str, name: str) -> dict[str, JsonValue]:
    """One golden fixture of ``doc_type``, annotations stripped the way ``check_fixture`` strips them.

    ``_reason`` is a fixture annotation, and ``ContractModel`` forbids extra
    keys, so every document is stripped before it reaches a model -- the same
    two lines ``test_fixtures.py`` runs.
    """
    path = next(p for p in validate.iter_fixtures(doc_type, kind) if p.name == name)
    document = validate.strip_underscore_keys(json.loads(path.read_text()))
    assert isinstance(document, dict)
    return document


def link_message_fixture(kind: str, name: str) -> dict[str, JsonValue]:
    """One golden ``link_message`` fixture; ``doc_fixture`` for the link."""
    return doc_fixture("link_message", kind, name)


def payload_of(document: JsonValue) -> dict[str, JsonValue]:
    """The payload of one link frame, narrowed from ``JsonValue`` for the assertions."""
    assert isinstance(document, dict)
    payload = document["payload"]
    assert isinstance(payload, dict)
    return payload


def downed_sequence(option: str) -> list[dict[str, JsonValue]]:
    """The three frames one downed state produces: ``downed``, ``panel_resolved``, ``death``.

    The panel frame's ``option`` is replaced rather than a fixture being added
    per option, because the death that follows carries no option and would be
    byte-identical four times over. Every call re-reads the fixtures, so a case
    that mutates a frame cannot leak into the next one.
    """
    downed = link_message_fixture("valid", DOWNED_FIXTURE)
    panel = link_message_fixture("valid", PANEL_FIXTURE)
    death = link_message_fixture("valid", DEATH_FIXTURE)
    payload = panel["payload"]
    assert isinstance(payload, dict)
    payload["option"] = option
    return [downed, panel, death]
