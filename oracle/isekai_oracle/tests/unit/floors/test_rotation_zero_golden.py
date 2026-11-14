"""Rotation zero builds exactly the floors it built before the wheel existed (AC1, build level).

RFC 0010 D-WHEEL. The digests
below were captured at commit ``b82814f`` -- before ``rotation`` reached any
floor code -- from ``build_floor_document("world-1", floor, 20260905,
RecordedPersonaSource())``, as the sha256 of the document's JSON dump with
sorted keys and compact separators. Rotation zero must reproduce them byte for
byte: no ``rotation`` key, the same persona and event ids, the same draws. The
stored-row counterpart, through ``generate_floor``, is in
``tests/integration/test_floor_rotation.py``.

#1043 (D-CADENCE as amended) took the hostile packs off a boss floor and out of
a miniboss event's room, so the boss floors' digests were re-captured then; the
rest are still the ``b82814f`` ones. ``PRE_1043_BUILD_DIGESTS`` keeps every
digest as it stood before, and the pre-#1043 roster put back
(``with_pre_1043_hostiles``) must reproduce it: the floor is the old floor minus
its removed spawns, and nothing else moved.
"""

from __future__ import annotations

import hashlib
import json
import re
from typing import Any

import pytest

from isekai_oracle.contract import validate
from isekai_oracle.contract.common import DamageType, FloorEventKind, RoomKind, Verb
from isekai_oracle.contract.rotation import Answer
from isekai_oracle.floors import curves, layout
from isekai_oracle.floors.document import build_floor_document, build_remembered_floor_document
from isekai_oracle.floors.persona_source import RecordedPersonaSource
from isekai_oracle.floors.personas import MintContext
from isekai_oracle.floors.rotation_moves import FloorMoves
from isekai_oracle.tests.helpers.stat_blocks import (
    hostile_dumps,
    strip_pool_on_defeat,
    strip_stat_blocks,
    with_pre_1043_hostiles,
)
from isekai_oracle.tests.unit.floors.conftest import SEED, WORLD

GOLDEN_BUILD_DIGESTS = {
    0: "d841d03a4a124b89209d1de851d36aa2bd1086d96bf2332941be4adfd1bd875e",
    1: "946e251c0f25551c85778a15cd56287729eabc37a56463efc0d7e45e00e131b0",
    4: "52591f6ee64203efd1f1767c9f8603130f514c68b098af54aa5265aa17c6e57c",
    5: "e12247551a48110602762a0fba80933aa162d96b84c0791f4dc58bd2eea5bbb1",
    7: "90a8d292dc9e71fec86880c0d55ebd8282b212ff7fdd70b32fbcdadef66bee5b",
    10: "51506d4ce20f428e51c6bdb42cf7cc1aaf99116e3eeac9fa0dbc44bbb1f1917e",
    15: "36e23ab5a0abfb35503e3cd7a102d49aef2982aba7c20875d9edf26c3f833c74",
    22: "a71fd03f117b0984a6bdd78e77252a168bf6871d4d27d47d0af3621ce595a8b6",
    30: "63628c81c6687200888afa2bed17b3a01be1b70f6d04b09fa0c96c3b10f46ad5",
}
"""Captured at ``b82814f`` (world ``world-1``, seed ``20260905``), before this ticket touched floor code.

The golden predates RFC 0015 A3's ``pool_on_defeat``: each digest is compared
with that key stripped, and the key is asserted separately. Floors 10 and 30 were
re-captured under #1043: a boss floor holds no hostile pack. Seed ``20260905``
rolls no miniboss on floors 5 and 15, so those two did not move.
"""

PRE_1043_BUILD_DIGESTS = {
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
"""Every ``GOLDEN_BUILD_DIGESTS`` value as it stood before #1043, a literal copy, never re-captured."""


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

    hostiles = hostile_dumps(dump)
    neutral = [spawn for spawn in dump["spawns"] if spawn not in hostiles]
    assert bool(hostiles) is not curves.is_boss_floor(floor)
    assert all("attributes" in body for body in [*hostiles, *neutral, *dump["personas"]])
    if "boss" in dump:
        assert "attributes" in dump["boss"]
    assert _digest(strip_pool_on_defeat(strip_stat_blocks(dump))) == golden
    check = validate.check_document("floor", dump)
    assert check.schema_valid, check.detail
    assert check.pydantic_valid, check.detail


def _gate_off_dump(floor: int) -> dict[str, Any]:
    return build_floor_document(WORLD, floor, SEED, RecordedPersonaSource(), 0).model_dump(mode="json")


@pytest.mark.parametrize("floor", sorted(PRE_1043_BUILD_DIGESTS))
def test_the_build_is_the_pre_1043_document_minus_the_removed_hostiles(floor: int) -> None:
    """Put the pre-#1043 roster back and the pre-#1043 bytes return: only hostile spawns were removed."""
    dump = _gate_off_dump(floor)

    assert _digest(strip_pool_on_defeat(with_pre_1043_hostiles(dump, floor, SEED))) == PRE_1043_BUILD_DIGESTS[floor]


@pytest.mark.parametrize("floor", sorted(PRE_1043_BUILD_DIGESTS))
def test_only_boss_floors_and_miniboss_rooms_lose_hostiles(floor: int) -> None:
    dump = _gate_off_dump(floor)
    old = hostile_dumps(with_pre_1043_hostiles(dump, floor, SEED))
    new = hostile_dumps(dump)

    lost = {spawn["room"] for spawn in old} - {spawn["room"] for spawn in new}

    assert [spawn for spawn in old if spawn["room"] not in lost] == new
    if curves.is_boss_floor(floor):
        assert new == []
        chambers = {room.id for room in layout.generate_layout(floor, SEED).rooms if room.kind is RoomKind.CHAMBER}
        assert lost == chambers
    else:
        miniboss_rooms = {event["room"] for event in dump["events"] if event["kind"] == FloorEventKind.MINIBOSS.value}
        assert lost == miniboss_rooms & {spawn["room"] for spawn in old}
    if floor in (0, 1, 4, 7, 22):
        assert lost == set()
