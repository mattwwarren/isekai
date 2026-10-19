"""Which motifs a level-up offer invents from: a pure ranking policy (#773).

Raw ``ORDER BY score DESC LIMIT k`` let one verb's motifs take every slot of
the menu -- a player who strikes a lot was offered three strike skills and
nothing for the dodging they also did. The policy here is three steps, in
order:

1. Exclude what the actor already holds a skill from, and any tracker row whose
   motif is neither shipped nor active mined (an absent motif is not an error:
   a retired mined motif's row simply stops being offered).
2. Take the best-ranked motif of each primary verb, best first, until the menu
   is full.
3. Fill any slots left over from the remaining rows by rank, so a player who
   has only ever done one thing is never offered a starved menu.

Ranking is ``(-score, motif_id)``, so an exact tie always picks the same motif.
Pure: no I/O, no clock, O(n log n) over one actor's rows.
"""

from __future__ import annotations

from collections.abc import Mapping, Set

from isekai_oracle.contract.common import Verb
from isekai_oracle.contract.motif import ContextMotif, FrequencyMotif, SequenceMotif, SocialMotif
from isekai_oracle.motifs.compiler import AnyMotif


def primary_verb(motif: AnyMotif) -> Verb:
    """The verb a motif is about: its one verb, or its first step's.

    A sequence or social pattern leads with the step that opens it --
    ``dodge_then_strike`` is a dodge motif. A last-step rule would make every
    ``*_then_strike`` motif a strike motif and re-create the dominance this
    policy exists to break.
    """
    match motif:
        case FrequencyMotif() | ContextMotif():
            return motif.pattern.verb
        case SequenceMotif() | SocialMotif():
            return motif.pattern.steps[0].verb


def select_candidates(
    scores: Mapping[str, float],
    motifs: Mapping[str, AnyMotif],
    *,
    limit: int,
    excluded: Set[str] = frozenset(),
) -> list[tuple[str, float]]:
    """At most ``limit`` ``(motif_id, score)`` pairs, one per primary verb first, highest score first.

    ``scores`` is every tracker row the actor holds; ``motifs`` resolves a row
    to its motif (shipped and active mined). A row in ``excluded`` or with no
    entry in ``motifs`` is never returned. The returned score is the stored
    score, unchanged.
    """
    ranked = sorted(
        ((motif_id, score) for motif_id, score in scores.items() if motif_id in motifs and motif_id not in excluded),
        key=lambda row: (-row[1], row[0]),
    )

    picked: list[tuple[str, float]] = []
    verbs: set[Verb] = set()
    for motif_id, score in ranked:
        if len(picked) >= limit:
            break
        verb = primary_verb(motifs[motif_id])
        if verb in verbs:
            continue
        verbs.add(verb)
        picked.append((motif_id, score))

    chosen = {motif_id for motif_id, _ in picked}
    for motif_id, score in ranked:
        if len(picked) >= limit:
            break
        if motif_id not in chosen:
            picked.append((motif_id, score))

    return sorted(picked, key=lambda row: (-row[1], row[0]))
