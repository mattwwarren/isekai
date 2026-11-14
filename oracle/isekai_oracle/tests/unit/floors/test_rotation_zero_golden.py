"""Rotation zero builds the same floors from one commit to the next (AC1, build level).

RFC 0010 D-WHEEL. The digests below are the sha256 of the document's JSON dump
(sorted keys, compact separators) from ``build_floor_document("world-1", floor,
20260905, RecordedPersonaSource())``. Rotation zero must reproduce them byte for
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
    0: "e75cf59932131864fd906e542e3203fbbd0476e50f462941649ad6616be675d3",
    1: "01916b52bb79b6eece51d60da52c994c4d35f9140a3603233274c86f821f48dc",
    4: "bd604f976549bbad8fa8fa98d7168137133d7565963ac0db53bf765353e7d44a",
    5: "7b57a95f8fc1fc90b5961b2dda9f52ba1784029b9aef9c623dd1e9986b172842",
    7: "43bf87200398f1edcb8a449dc22e839b40b63b72611e68ceaa7cfde349e7c9d6",
    10: "f23cd27607b2b7906c05a170b5f684318b6a52730d61cdfa473a8a15ebeec682",
    15: "c05bf0a5431f5881f87604f7f2b047ed2a82d733a2bf9e8890d5fd2a14fc929b",
    22: "9271798a50ca0fa5aef59ae3f553db791cf84232fbf9955fc8c4196fbd9f38c5",
    30: "36c37ed8c43280fbb4d8405c9a68462a9e8e0d2833e3c116facb9c3aea278e7b",
}
"""Recaptured by #1045 for the decade persona allotment (``curves.persona_floors``).

The allotment moved every rotation-zero document: the retired per-floor curve
placed 2 to 5 personas on each of these floors, and the decade draw places 0 or
1. The b82814f digests (the pre-wheel build) are in #1045's commit message only.
From this recapture on, rotation zero is byte-stable: a later change that moves
these bytes fails here.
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
