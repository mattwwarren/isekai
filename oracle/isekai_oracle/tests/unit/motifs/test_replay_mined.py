"""A recorded capture yields a motif that then fires on a replayed stream (C3, R7).

This is the ticket's acceptance criterion, end to end and without a database:
the document comes off disk exactly as the model returned it, compiles through
the A2 compiler unchanged (D-MOTIF), and is folded through the same ``replay``
the shipped motifs use. No model is reached (D-LLM).

Lives in ``tests/unit`` beside ``test_replay.py`` because none of it is a row.
The persisted half -- the job, the ``mined_motif`` row, the engine being told
about it -- is ``tests/integration/test_mining_service.py``.
"""

from __future__ import annotations

import json
from pathlib import Path
from typing import Any

from isekai_oracle.contract.event import Event
from isekai_oracle.motifs import replay
from isekai_oracle.motifs.compiler import compile_motif
from isekai_oracle.motifs.loader import load_shipped_motifs
from isekai_oracle.tests.helpers.mining import MINED_MOTIF_RAW_ID, mined_document

FIXTURE_DIR = Path(__file__).resolve().parents[2] / "fixtures" / "motif_replay"


def _events() -> list[Event]:
    raw: list[dict[str, Any]] = json.loads((FIXTURE_DIR / "events.json").read_text())
    return [Event.model_validate(doc) for doc in raw]


def _shipped_motif_ids(crossings: list[Any]) -> list[tuple[str, str]]:
    return [(crossing.actor, crossing.motif_id) for crossing in crossings]


class TestTheCaptureCompiles:
    def test_the_recorded_document_compiles_through_the_shipped_compiler(self) -> None:
        compiled = compile_motif(mined_document())

        assert compiled.motif.id == MINED_MOTIF_RAW_ID

    def test_the_mined_id_is_not_one_of_the_shipped_ones(self) -> None:
        """A capture that merely restated a shipped motif would prove nothing about mining."""
        shipped = {compiled.motif.id for compiled in load_shipped_motifs()}

        assert MINED_MOTIF_RAW_ID not in shipped


class TestItFiresOnAReplayedStream:
    def test_the_mined_motif_crosses_on_the_pinned_stream(self) -> None:
        compiled = compile_motif(mined_document())

        crossings = replay(_events(), motifs=[*load_shipped_motifs(), compiled])

        assert MINED_MOTIF_RAW_ID in {crossing.motif_id for crossing in crossings}

    def test_it_fires_for_the_actor_who_played_the_pattern(self) -> None:
        compiled = compile_motif(mined_document())

        crossings = replay(_events(), motifs=[*load_shipped_motifs(), compiled])

        mined = [crossing for crossing in crossings if crossing.motif_id == MINED_MOTIF_RAW_ID]
        assert [crossing.actor for crossing in mined] == ["player"]

    def test_the_shipped_crossings_on_the_same_stream_are_unchanged(self) -> None:
        """Adding a motif must not move what the shipped ones already reported."""
        compiled = compile_motif(mined_document())

        before = replay(_events())
        after = replay(_events(), motifs=[*load_shipped_motifs(), compiled])

        assert _shipped_motif_ids([c for c in after if c.motif_id != MINED_MOTIF_RAW_ID]) == _shipped_motif_ids(before)

    def test_the_replay_stays_deterministic_with_the_mined_motif_loaded(self) -> None:
        motifs = [*load_shipped_motifs(), compile_motif(mined_document())]
        events = _events()

        assert replay(events, motifs=motifs) == replay(list(reversed(events)), motifs=motifs)
