"""The pinned mining prompt inputs, and the captures recorded against them (C3).

One copy rather than two. The replay acceptance test and the mining service's
integration suite both need "the summary the tests mine on" and "the motif the
model answered with", and a second copy of either would let the two suites
disagree about what the recorded capture even is.

Kept free of any ``isekai_oracle.services``/``invention.service`` import so the
unit suite can use it: ``tests/unit/conftest`` refuses a database session, and
these are pure functions over a file on disk.
"""

from __future__ import annotations

import json
from typing import Any

from isekai_oracle.invention.client import FIXTURE_DIR, prompt_key
from isekai_oracle.invention.prompt import build_mining_prompt

MINING_SUMMARY = """verbs
intimidate: 7
parry: 9
strike: 9

sequences
parry→strike: 9
strike→parry: 8

context
hp high: 25
enemies few: 18
enemies swarm: 7
hostile: 25
tier 1: 7
tier 2: 18"""
"""A summary of the pinned replay stream, close enough to what ``summarise``
builds from it that a reader can check one against the other by eye. Held as a
literal rather than computed, because a capture is keyed by the hash of the
prompt this lands in: deriving it would make every mining fixture depend on the
summary builder's exact formatting, which is a second thing that could
invalidate them."""

MINING_EXISTING_IDS = [
    "crowd_intimidate",
    "deceive_after_soothe",
    "dodge_burst",
    "dodge_low_hp",
    "dodge_then_strike",
    "jump_over_sweep",
    "observe_then_intimidate",
    "observe_then_persuade",
    "parry_then_strike",
    "sneak_observe",
]
"""The shipped ids, as the mining prompt reports what the actor already has named."""

MINED_MOTIF_ID = "mined:strike_then_parry"
"""What the recorded capture answers with: recovering guard straight out of a
swing. Genuinely absent from the shipped set -- ``parry_then_strike`` is the
other direction -- and it fires eight times on the pinned replay stream, which
is what makes the C3 acceptance criterion assertable."""


def mining_prompt() -> str:
    """The one prompt both mining suites hash, built from the pinned inputs above."""
    return build_mining_prompt(MINING_SUMMARY, existing_motif_ids=MINING_EXISTING_IDS)


def mining_prompt_key() -> str:
    return prompt_key(mining_prompt())


def mining_response() -> str:
    """The recorded reply, raw, exactly as ``RecordedModelClient`` would return it."""
    path = FIXTURE_DIR / f"{mining_prompt_key()}.json"
    document: dict[str, Any] = json.loads(path.read_text())
    return str(document["response"])


def mined_document() -> dict[str, Any]:
    """The motif document inside the recorded reply, ready for ``compile_motif``.

    Parsed here rather than restated as a literal: a test that asserted against
    its own copy of the document would pass even if the capture on disk said
    something else entirely, which is the one thing these tests exist to catch.
    """
    document: dict[str, Any] = json.loads(mining_response())
    return document
