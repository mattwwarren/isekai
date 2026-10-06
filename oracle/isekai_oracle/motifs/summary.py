"""Compress an actor's recent play into a bounded description the model can read (C3, R4).

This is the whole of what the mining model learns about an actor: the verbs
they reach for, the pairs they reach for them in, and the situations they were
in when they did. Deliberately counts rather than events -- a window of raw
event documents would be both far longer and less answerable, and the question
being asked is "what do they keep doing", which is a distribution.

Determinism is not tidiness here. A recorded capture is keyed by the hash of
the prompt this text lands in (D-LLM), so an unstable ordering would strand
every mining fixture at once. Every collection is therefore sorted by a total
order, and the stream is sorted before it is folded -- the same discipline
``motifs.engine.replay`` keeps, and for the same reason.
"""

from __future__ import annotations

import itertools
from collections import Counter
from collections.abc import Mapping, Sequence

from isekai_oracle.contract.event import Event

SUMMARY_LIMIT_CHARS = 2000
"""The default bound on the rendered summary.

A cap rather than a budget the caller tunes: the prompt this lands in has to
stay inside a local model's context alongside the grammar excerpt, and a
summary that grew with session length would silently start truncating the
grammar instead of itself.
"""

TOP_SEQUENCES = 5
"""How many consecutive verb pairs are reported. The tail of a pair distribution
is noise -- a pair seen once says nothing about what an actor *keeps* doing."""

NOTHING_YET = "This actor has not played anything yet."

_HP_LOW = 34.0
_HP_MID = 67.0
_CROWD_FEW = 1
_CROWD_MANY = 3


def summarise(events: Sequence[Event], *, limit_chars: int = SUMMARY_LIMIT_CHARS) -> str:
    """A bounded, deterministic description of ``events``.

    Sorted by ``(t_ticks, id)`` before anything is counted, so the same window
    summarises identically regardless of the order it was handed over in --
    ``ingest_batch`` and a redrive rebuilding from a row do not agree on that
    order, and both must produce the prompt whose capture is on disk.
    """
    if not events:
        return NOTHING_YET

    ordered = sorted(events, key=lambda event: (event.t_ticks, event.id))
    sections = [
        counts("verbs", Counter(event.verb.value for event in ordered)),
        _sequences(ordered),
        _context(ordered),
    ]
    return bounded("\n\n".join(sections), limit_chars)


def counts(heading: str, counter: Mapping[str, int]) -> str:
    """One heading and its counts, ordered by name.

    By name rather than by count: two verbs with equal counts have no other
    tie-break, and "whichever the Counter happened to see first" is exactly the
    instability that invalidates a capture.
    """
    lines = [f"{name}: {counter[name]}" for name in sorted(counter)]
    return "\n".join([heading, *lines])


def _sequences(ordered: Sequence[Event]) -> str:
    """The ``TOP_SEQUENCES`` most frequent consecutive verb pairs.

    Consecutive in the stream rather than within a time window: this is a
    description of play for a model to read, not an evaluator, and the motif
    grammar's own ``max_gap_turns`` is the model's to choose.
    """
    pairs = Counter(f"{first.verb.value}→{second.verb.value}" for first, second in itertools.pairwise(ordered))
    ranked = sorted(pairs.items(), key=lambda item: (-item[1], item[0]))[:TOP_SEQUENCES]
    return "\n".join(["sequences", *(f"{pair}: {count}" for pair, count in ranked)])


def _context(ordered: Sequence[Event]) -> str:
    """The situations the verbs were used in, as named bands rather than raw numbers.

    Banded because the model is being asked what the actor keeps doing, and a
    histogram of 100 distinct ``hp_pct`` values answers that worse than three
    named bands do -- while also being the difference between a bounded summary
    and one that grows with the window.
    """
    hp = Counter(_hp_band(event.ctx.hp_pct) for event in ordered)
    crowd = Counter(_crowd_band(event.ctx.enemies_in_range) for event in ordered)
    targets = Counter(event.ctx.target_kind.value for event in ordered)
    tiers = Counter(event.ctx.telegraph_tier for event in ordered)

    lines = [
        *(f"hp {band}: {hp[band]}" for band in ("low", "mid", "high") if band in hp),
        *(f"enemies {band}: {crowd[band]}" for band in ("alone", "few", "swarm") if band in crowd),
        *(f"{kind}: {targets[kind]}" for kind in sorted(targets)),
        *(f"tier {tier}: {tiers[tier]}" for tier in sorted(tiers)),
    ]
    return "\n".join(["context", *lines])


def _hp_band(hp_pct: float) -> str:
    if hp_pct < _HP_LOW:
        return "low"
    if hp_pct < _HP_MID:
        return "mid"
    return "high"


def _crowd_band(enemies: int) -> str:
    if enemies < _CROWD_FEW:
        return "alone"
    if enemies < _CROWD_MANY:
        return "few"
    return "swarm"


def bounded(text: str, limit_chars: int) -> str:
    """Hard-truncate as a final invariant.

    Belt and braces over the banding above, which already bounds every section
    by construction. The cost of being wrong about that is a prompt that
    overruns a local model's context and fails a live run; the cost of this
    line is nothing. Public because ``motifs/run_summary.py`` keeps the same
    invariant over the run's record, and one truncation rule is all either needs.
    """
    return text if len(text) <= limit_chars else text[:limit_chars]
