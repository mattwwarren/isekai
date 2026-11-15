"""Rotation zero builds the same floors from one commit to the next (AC1, build level).

RFC 0010 D-WHEEL. The digests below are the sha256 of the document's JSON dump
(sorted keys, compact separators) from ``build_floor_document("world-1", floor,
20260905, RecordedPersonaSource())``. Rotation zero must reproduce them byte for
byte: no ``rotation`` key, the same persona and event ids, the same draws. The
stored-row counterpart, through ``generate_floor``, is in
``tests/integration/test_floor_rotation.py``.

#1043 (D-CADENCE as amended) took the hostile packs off a boss floor and out of
a miniboss event's room, and #1045 moved the personas onto the decade allotment, so every
digest here was recaptured by #1045 on the merged tree. ``PRE_1043_BUILD_DIGESTS`` keeps
every digest as it stood before #1043 on that same allotment, and the pre-#1043 roster
put back (``with_pre_1043_hostiles``) must reproduce it: the floor is the old floor minus
its removed spawns, and nothing else moved.

Recaptured by #1094 (RFC 0019 A1, D-UNLOCK): rotation zero holds no wanderers. Of these
floors only floor 7 held a persona, so only its two digests moved; the recapture diff
removed its one persona and her neutral spawn, and its rooms, edges, events, hostiles and
rumors are byte-equal to the #1045 build.

Recaptured by #1096 (RFC 0019 A3, D-RUMORCARRY as proposed): rumors follow their carriers, and
rotation zero holds no adventurer, so every floor's ``rumors`` is now ``[]``. Every digest moved
for that one reason: a structural diff of each floor's document before and after this change
shows ``rumors`` as the only key that moved, and its personas, spawns, events, rooms, edges,
boss and every other field byte-equal.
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
    0: "221778b3c9d0aa70991af224de0e1bc335f41f69412668096c9b03d6218e5f83",
    1: "6dbafad573b7816d03cf34bd74e0bb0fa620b4a52dd5b33f50f9775304cd0a71",
    4: "bc7d31d6cb951fe1e115b552b6e0656bbd92fd0ea4709f609c53a2b640477d91",
    5: "ffeaebe79ce73bdbe4c02ac4d6ef9c563aba4f03bb551b7e118780c1b62566d6",
    7: "14ad0ab549c811570a9999975d13e72e1319e1e0c2ccc6068447cbf602c0b63b",
    10: "afd69a5650b0a7793de590995897163cd73d57706d0cfb85c47d3bce076f2d1f",
    15: "7cd8e9a212484002b9463b0b26cf557765a516f6f6449d72f0235ab7b0ba2792",
    22: "3a84f2111c4b19c8aea1e236281d639030500a0fce347f3be64fe7e6992a29b4",
    30: "5b9946a27b06fa0f91c99e44fb2a3f7c16f3fdeafec30c04d07a43d39f3443f3",
}
"""Recaptured by #1045 for the decade persona allotment (``curves.persona_floors``), on top of #1043.

The allotment moved every rotation-zero document that bears personas: the retired
per-floor curve placed 2 to 5 personas on each of these floors, and the decade draw
places 0 or 1. Floors 10 and 30 are boss floors, so #1043's hostile-pack removal moved them too.
The pre-allotment ``b82814f`` digests are in #1045's commit message only.

Recaptured by #1094 (RFC 0019 A1, D-UNLOCK): rotation zero holds no wanderers. Floor 7 was
the one floor here holding a persona (``persona:7:0``), so it is the one digest that moved:
the persona and her spawn are gone, and every other byte is the #1045 document. From this
recapture on, rotation zero is byte-stable: a later change that moves these bytes fails here.

#1039 recaptured floors 5 and 15 (against main ``f17f926a``): the headcount step moved from
floors 5, 10, 15, ... to 6, 11, 16, ..., so each lost one hostile per chamber. Restoring
``curves.hostiles_per_room`` to ``1 + floor // 5`` reproduces the pre-#1039 digests of every
floor here, so only the head-count moved. Floors 10 and 30 hold no hostile on this tree, so
their ``GOLDEN_BUILD_DIGESTS`` did not move.
"""

PRE_1043_BUILD_DIGESTS = {
    0: "221778b3c9d0aa70991af224de0e1bc335f41f69412668096c9b03d6218e5f83",
    1: "6dbafad573b7816d03cf34bd74e0bb0fa620b4a52dd5b33f50f9775304cd0a71",
    4: "bc7d31d6cb951fe1e115b552b6e0656bbd92fd0ea4709f609c53a2b640477d91",
    5: "ffeaebe79ce73bdbe4c02ac4d6ef9c563aba4f03bb551b7e118780c1b62566d6",
    7: "14ad0ab549c811570a9999975d13e72e1319e1e0c2ccc6068447cbf602c0b63b",
    10: "c15fd061457c2318ae44c6dd284c95b9452b15ec265453910779ba9cace07ead",
    15: "7cd8e9a212484002b9463b0b26cf557765a516f6f6449d72f0235ab7b0ba2792",
    22: "3a84f2111c4b19c8aea1e236281d639030500a0fce347f3be64fe7e6992a29b4",
    30: "7a23ce25ac7f8f14ff30be99ccd494865ba4370e6396792ab4d651453f602b8f",
}
"""Every ``GOLDEN_BUILD_DIGESTS`` value as it stood before #1043, recaptured by #1045 on the decade allotment.

The pre-#1043 digests from ``b82814f`` are no longer reproducible once #1045 moves the personas, so
these are the pre-#1043 roster put back (``with_pre_1043_hostiles``) on the post-#1045 tree.
#1039 recaptured floors 5, 10, 15 and 30 here: the put-back roster draws its count from
``curves.hostiles_per_room``, so it follows the headcount step.

Recaptured by #1094 (RFC 0019 A1, D-UNLOCK): rotation zero holds no wanderers, so floor 7
lost its one persona and her spawn here too, and nothing else moved.

Recaptured by #1096 (RFC 0019 A3): rotation zero's ``rumors`` is ``[]`` on every floor, so every
digest moved, and ``rumors`` is the one key that did.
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
