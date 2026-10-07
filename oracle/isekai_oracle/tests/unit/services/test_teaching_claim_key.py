"""The bravest's once-per-body claim key (RFC 0011 (proposed) A1, #545).

Pinned byte for byte at ordinal 0: every claim written before bodies existed
is an ordinal-0 key, and a re-keyed body zero that no longer matched them would
pay the bravest's reward a second time. From ordinal 1 the key grows a fifth
element, so it can never alias a body-zero key.
"""

from __future__ import annotations

import json

from isekai_oracle.services.teaching_service import _bravest_bested_key

WORLD = "world-x"
ACTOR = "player:1"
EVENT_ID = "event:5:0"

BODY_ZERO_KEY = '["bravest_bested", "world-x", "player:1", "event:5:0"]'
BODY_ONE_KEY = '["bravest_bested", "world-x", "player:1", "event:5:0", 1]'


def test_body_zero_keeps_the_key_every_claim_before_bodies_was_written_under() -> None:
    assert _bravest_bested_key(WORLD, ACTOR, EVENT_ID, 0) == BODY_ZERO_KEY


def test_body_one_appends_its_ordinal_as_a_json_int() -> None:
    assert _bravest_bested_key(WORLD, ACTOR, EVENT_ID, 1) == BODY_ONE_KEY


def test_each_later_body_has_a_key_of_its_own() -> None:
    assert _bravest_bested_key(WORLD, ACTOR, EVENT_ID, 2) != _bravest_bested_key(WORLD, ACTOR, EVENT_ID, 1)


def test_the_body_zero_key_never_equals_a_later_bodys_key() -> None:
    zero = _bravest_bested_key(WORLD, ACTOR, EVENT_ID, 0)
    later = {_bravest_bested_key(WORLD, ACTOR, EVENT_ID, ordinal) for ordinal in range(1, 50)}

    assert zero not in later
    assert len(json.loads(zero)) == 4
    assert all(len(json.loads(key)) == 5 for key in later)
