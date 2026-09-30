"""Whether a mined motif is one the actor already has, by id or by pattern (C3, R6).

Two motifs collide in two different ways and only one of them shows in the id.
A model handed a summary of play the shipped motifs already name will
cheerfully answer with that same pattern under a new name -- that is the
expected failure, not an exotic one -- and an id check alone would activate it,
leaving two motifs scoring on the identical events and crediting the same play
twice.

Pure functions over compiled motifs. Which motifs are offered as ``existing``
is the caller's decision (``mining_service`` offers shipped plus *active*
mined), deliberately not read from anywhere here: a dropped candidate is an
audit row, not a reservation of its id.
"""

from __future__ import annotations

import json
from collections.abc import Iterable

from isekai_oracle.motifs.compiler import AnyMotif

_SCORING_FIELDS = ("id", "threshold", "decay_half_life_s")
"""What a canonical pattern deliberately drops.

The id is the thing being routed around. The other two are how hard a motif
is to earn and how fast it fades -- retuning them changes what the motif
*costs*, never what it *matches*, so two motifs differing only there would
score on exactly the same events. A motif has no window of its own to drop
(#442): its reach is derived from the pattern, which is what is compared.
"""


def canonical_pattern(motif: AnyMotif) -> str:
    """A stable string identifying what ``motif`` matches, ignoring what it is called.

    Serialised through JSON with sorted keys rather than compared field by
    field: the four pattern kinds have four different shapes, and a per-kind
    comparison would be four things to keep in step with the grammar instead
    of one. The kind is included, so a sequence and a social over the same two
    verbs stay distinct -- ``same_target`` makes them genuinely different
    predicates.
    """
    document = motif.model_dump(mode="json", by_alias=True)
    for field in _SCORING_FIELDS:
        document.pop(field, None)
    return json.dumps(document, sort_keys=True, ensure_ascii=False)


def is_duplicate(candidate: AnyMotif, *, existing: Iterable[AnyMotif]) -> bool:
    """Whether ``candidate`` restates something in ``existing``, by id or by pattern."""
    canonical = canonical_pattern(candidate)
    return any(motif.id == candidate.id or canonical_pattern(motif) == canonical for motif in existing)
