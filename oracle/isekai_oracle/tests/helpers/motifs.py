"""Builders for motif documents in tests.

A frequency motif is the one shape several suites need at once -- the
evaluators, the engine's observer fold and offer selection all build one -- so
it lives here rather than as a private copy in each. Defaults are a dodge
burst: three dodges inside three of the body's own turns.
"""

from __future__ import annotations

from typing import Any

from isekai_oracle.motifs import CompiledMotif, compile_motif


def frequency_document(
    *,
    motif_id: str = "freq",
    threshold: float = 3,
    half_life_s: float = 60,
    **pattern: object,
) -> dict[str, Any]:
    """A frequency motif document; ``pattern`` overrides ``verb``, ``count`` and ``span_turns``."""
    return {
        "id": motif_id,
        "kind": "frequency",
        "threshold": threshold,
        "decay_half_life_s": half_life_s,
        "pattern": {"verb": "dodge", "count": 3, "span_turns": 3, **pattern},
    }


def frequency_motif(
    *,
    motif_id: str = "freq",
    threshold: float = 3,
    half_life_s: float = 60,
    **pattern: object,
) -> CompiledMotif:
    """``frequency_document``, compiled."""
    return compile_motif(
        frequency_document(motif_id=motif_id, threshold=threshold, half_life_s=half_life_s, **pattern)
    )
