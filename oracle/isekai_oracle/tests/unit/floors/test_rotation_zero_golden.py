"""Rotation zero builds exactly the floors it built before the wheel existed (AC1, build level).

RFC 0010 D-WHEEL. The digests
below were captured at commit ``b82814f`` -- before ``rotation`` reached any
floor code -- from ``build_floor_document("world-1", floor, 20260905,
RecordedPersonaSource())``, as the sha256 of the document's JSON dump with
sorted keys and compact separators. Rotation zero must reproduce them byte for
byte: no ``rotation`` key, the same persona and event ids, the same draws. The
stored-row counterpart, through ``generate_floor``, is in
``tests/integration/test_floor_rotation.py``.
"""

from __future__ import annotations

import hashlib
import json
import re

import pytest

from isekai_oracle.contract import validate
from isekai_oracle.contract.common import DamageType, Verb
from isekai_oracle.contract.rotation import Answer
from isekai_oracle.floors.document import build_floor_document, build_remembered_floor_document
from isekai_oracle.floors.persona_source import RecordedPersonaSource
from isekai_oracle.floors.personas import MintContext
from isekai_oracle.floors.rotation_moves import FloorMoves
from isekai_oracle.tests.helpers.stat_blocks import strip_pool_on_defeat, strip_stat_blocks
from isekai_oracle.tests.unit.floors.conftest import SEED, WORLD

GOLDEN_BUILD_DIGESTS = {
    0: "d841d03a4a124b89209d1de851d36aa2bd1086d96bf2332941be4adfd1bd875e",
    1: "946e251c0f25551c85778a15cd56287729eabc37a56463efc0d7e45e00e131b0",
    4: "52591f6ee64203efd1f1767c9f8603130f514c68b098af54aa5265aa17c6e57c",
    5: "e12247551a48110602762a0fba80933aa162d96b84c0791f4dc58bd2eea5bbb1",
    7: "90a8d292dc9e71fec86880c0d55ebd8282b212ff7fdd70b32fbcdadef66bee5b",
    10: "b87c2fbd0d84f1537ff4f5d09de039e691d16e99d5009a1e22617981eb1159ca",
    15: "36e23ab5a0abfb35503e3cd7a102d49aef2982aba7c20875d9edf26c3f833c74",
    22: "a71fd03f117b0984a6bdd78e77252a168bf6871d4d27d47d0af3621ce595a8b6",
    30: "70a926d1f17d1e3ef96c604ab774c99f25fa50c3ea303b9551c796992e9599d4",
}
"""Captured at ``b82814f`` (world ``world-1``, seed ``20260905``), before this ticket touched floor code.

The golden predates RFC 0015 A3's ``pool_on_defeat``: each digest is compared
with that key stripped, and the key is asserted separately.
"""


def _digest(dump: object) -> str:
    return hashlib.sha256(json.dumps(dump, sort_keys=True, separators=(",", ":")).encode()).hexdigest()


@pytest.mark.parametrize(("floor", "golden"), sorted(GOLDEN_BUILD_DIGESTS.items()))
def test_rotation_zero_builds_the_golden_document(floor: int, golden: str) -> None:
    document = build_floor_document(WORLD, floor, SEED, RecordedPersonaSource(), 0)
    dump = document.model_dump(mode="json")

    assert "pool_on_defeat" in dump
    assert _digest(strip_pool_on_defeat(dump)) == golden
    assert "rotation" not in dump
    assert all(re.fullmatch(rf"persona:{floor}:\d+", persona.id) for persona in document.personas)
    assert all(re.fullmatch(rf"event:{floor}:\d+", event.id) for event in document.events)
    check = validate.check_document("floor", dump)
    assert check.schema_valid, check.detail
    assert check.pydantic_valid, check.detail


@pytest.mark.parametrize(("floor", "golden"), sorted(GOLDEN_BUILD_DIGESTS.items()))
def test_a_view_with_no_answer_builds_the_golden_document(floor: int, golden: str) -> None:
    """RFC 0013 A5: ``FloorMoves.answer`` defaulting to ``None`` moves no byte."""
    document = build_remembered_floor_document(
        MintContext(floor, SEED, 0), WORLD, RecordedPersonaSource(), None, moves=FloorMoves(answer=None)
    )

    assert _digest(strip_pool_on_defeat(document.model_dump(mode="json"))) == golden


@pytest.mark.parametrize(("floor", "golden"), sorted(GOLDEN_BUILD_DIGESTS.items()))
def test_a_gate_off_answer_builds_the_golden_document(floor: int, golden: str) -> None:
    """R1: with ``ISEKAI_SPAWN_ATTRIBUTES`` off no part of the answer applies, so the golden bytes survive it."""
    answer = Answer(op="answer", verb=Verb.STRIKE, attribute="con", strength=3, damage_type=DamageType.HEAT)

    document = build_remembered_floor_document(
        MintContext(floor, SEED, 0, stat_blocks=False),
        WORLD,
        RecordedPersonaSource(),
        None,
        moves=FloorMoves(answer=answer),
    )

    assert _digest(strip_pool_on_defeat(document.model_dump(mode="json"))) == golden


@pytest.mark.parametrize(("floor", "golden"), sorted(GOLDEN_BUILD_DIGESTS.items()))
def test_a_gate_on_build_is_the_golden_document_plus_its_blocks(floor: int, golden: str) -> None:
    """RFC 0012 A2: inserting the block shifts no existing draw, so stripping it restores the golden bytes."""
    document = build_remembered_floor_document(
        MintContext(floor, SEED, 0, stat_blocks=True), WORLD, RecordedPersonaSource(), None
    )
    dump = document.model_dump(mode="json")

    hostiles = [spawn for spawn in dump["spawns"] if spawn["persona_id"] is None]
    neutral = [spawn for spawn in dump["spawns"] if spawn["persona_id"] is not None]
    assert hostiles
    assert all("attributes" in body for body in [*hostiles, *neutral, *dump["personas"]])
    if "boss" in dump:
        assert "attributes" in dump["boss"]
    assert _digest(strip_pool_on_defeat(strip_stat_blocks(dump))) == golden
    check = validate.check_document("floor", dump)
    assert check.schema_valid, check.detail
    assert check.pydantic_valid, check.detail
