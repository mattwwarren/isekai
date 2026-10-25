"""The pinned mining window, the prompt it builds, and the capture recorded against it (C3).

One copy rather than two. The replay acceptance test and the mining service's
integration suite both need "the window the tests mine on" and "the motif the
model answered with", and a second copy of either would let the two suites
disagree about what the recorded capture even is.

The summary is *derived* from the pinned stream rather than restated as a
literal, so the fixture on disk is keyed by the hash of the prompt the service
itself would build. That makes a change to ``summarise`` or
``build_mining_prompt`` strand the capture and fail loudly, which is exactly
what D-LLM asks for -- a missing fixture naming its hash is the intended
failure, not an inconvenience to route around.

Kept free of any ``services``/``invention.service`` import so the unit suite can
use it: ``tests/unit/conftest`` refuses a database session, and everything here
is a pure function over files on disk.
"""

from __future__ import annotations

import json
from pathlib import Path
from typing import Any

from isekai_oracle.contract.common import Verb
from isekai_oracle.contract.event import Event
from isekai_oracle.invention.client import FIXTURE_DIR, prompt_key
from isekai_oracle.invention.prompt import build_mining_prompt
from isekai_oracle.motifs.compiler import compile_motif
from isekai_oracle.motifs.export import motif_document
from isekai_oracle.motifs.loader import load_shipped_motifs
from isekai_oracle.motifs.summary import summarise
from isekai_oracle.tests.helpers.events import make_event

REPLAY_FIXTURE_DIR = Path(__file__).resolve().parents[1] / "fixtures" / "motif_replay"

MINED_MOTIF_RAW_ID = "strike_then_parry"
"""The id as the capture itself carries it: recovering guard straight out of a
swing. Genuinely absent from the shipped set -- ``parry_then_strike`` is the
other direction -- and it completes eight times on the pinned stream, which is
what makes the C3 acceptance criterion assertable.

Unprefixed, because the model is never told about the ``mined:`` prefix and has
no reason to invent it. The pipeline applies it (``mining_service``), which is
what makes a mined id recognisable as mined."""

MINED_MOTIF_ID = f"mined:{MINED_MOTIF_RAW_ID}"
"""The id the pipeline stores and the engine keys windows by, once prefixed."""


def mining_events() -> list[Event]:
    """The pinned stream both mining suites mine, reused from the replay fixture.

    The same events ``test_replay.py`` already pins, rather than a second
    stream of its own: the acceptance criterion is that a mined motif fires on
    a replayed stream, and using the stream whose shipped-motif crossings are
    already pinned is what lets "nothing else moved" be asserted.
    """
    raw: list[dict[str, Any]] = json.loads((REPLAY_FIXTURE_DIR / "events.json").read_text())
    return [Event.model_validate(doc) for doc in raw]


def expected_crossings() -> list[dict[str, Any]]:
    """The recorded stream's expected crossings, in replay order."""
    crossings: list[dict[str, Any]] = json.loads((REPLAY_FIXTURE_DIR / "expected_crossings.json").read_text())
    return crossings


def shipped_motif_ids() -> list[str]:
    return sorted(compiled.motif.id for compiled in load_shipped_motifs())


def mining_summary() -> str:
    return summarise(mining_events())


def mining_prompt() -> str:
    """The one prompt both mining suites hash, built exactly as the service builds it."""
    return build_mining_prompt(mining_summary(), existing_motif_ids=shipped_motif_ids())


def mining_prompt_key() -> str:
    return prompt_key(mining_prompt())


def mining_response() -> str:
    """The recorded reply, raw, exactly as ``RecordedModelClient`` would return it."""
    path = FIXTURE_DIR / f"{mining_prompt_key()}.json"
    document: dict[str, Any] = json.loads(path.read_text())
    return str(document["response"])


def mined_document() -> dict[str, Any]:
    """The motif document inside the recorded reply, ready for ``compile_motif``.

    Parsed off disk rather than restated as a literal: a test asserting against
    its own copy of the document would pass even if the capture said something
    else entirely, which is the one thing these tests exist to catch.
    """
    document: dict[str, Any] = json.loads(mining_response())
    return document


def mined_motif_document() -> dict[str, Any]:
    """The recorded reply's motif as the pipeline stores it: ``mined:``-prefixed, compiled, dumped (#781).

    The repo's recorded placeholder mining reply, put through the two steps
    ``mining_service`` runs before it writes ``MinedMotif.document``: the
    ``mined:`` prefix and ``compile_motif``, then the ``motif_document`` dump the
    link sends and ``shipped.json`` is written from. Built rather than restated,
    for ``mined_document``'s reason: ``68_grant_with_mined_motif.json`` is pinned
    to it, so the fixture cannot drift from the reply.
    """
    return motif_document(compile_motif({**mined_document(), "id": MINED_MOTIF_ID}).motif)


def malformed_probe_events() -> list[Event]:
    """A small deterministic window distinct from ``mining_events()``.

    A different window is what makes this hash to a different prompt, so its
    fixture cannot collide with the valid-flow capture above. The drop-path
    coverage of an ungrammatical reply belonged only to an inline ``StubClient``
    string before this -- the same window/fixture pair as ``mining_events()``/
    ``a7034ddd696a1445.json``, but for the malformed side of the drop path
    (#20 R7), so that side gets a replaceable-by-a-real-capture file too.
    """
    return [
        make_event(id=f"malformed-probe:{index:04d}", t_ticks=index * 100, verb=Verb.OBSERVE) for index in range(5)
    ]


def malformed_probe_prompt() -> str:
    return build_mining_prompt(summarise(malformed_probe_events()), existing_motif_ids=shipped_motif_ids())


def malformed_probe_prompt_key() -> str:
    return prompt_key(malformed_probe_prompt())
