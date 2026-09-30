"""How far back a motif reaches, and trimming a window to it, both in a body's own turns (D-WALL, #442).

A motif carries no authored window. Its pattern already says how far back it
can reach: a sequence or social pattern at most its gap between each pair of
steps, a frequency pattern its span, and a context pattern only the event in
hand. Deriving the window from those counts means it fits the pattern by
construction, at any speed -- a tick-counted window did not, and silently
trimmed away the earliest steps of a slow body's play.

A window can hold several bodies' events, because a subject folds in what it
watched (D-NPC), and a turn count means something only within one body. So the
trim is per acting body, each counted back from that body's own highest stamped
turn -- the highest rather than the last by ``t_ticks``, so a reconnect replay
(#105) that lands a lower turn later on the clock does not mis-anchor it.

A leaf module on purpose: ``services.actor_window_service`` trims the persisted
window the same way, and it cannot import ``engine`` (see the import-cycle note
there).

The game mirrors both functions as ``MotifMatcher.window_turns`` and
``EffectInterpreter._window_for`` (D-PREDICT).
"""

from __future__ import annotations

from collections.abc import Sequence

from isekai_oracle.contract.event import Event
from isekai_oracle.contract.motif import ContextMotif, FrequencyMotif, SequenceMotif, SocialMotif


def window_turns(motif: SequenceMotif | ContextMotif | FrequencyMotif | SocialMotif) -> int:
    """How many of a body's own turns back from its newest event this motif can reach.

    A sequence or social pattern spends at most ``max_gap_turns`` between each
    consecutive pair of steps, so it reaches its gap times its steps less one.
    A frequency pattern reaches its span. A context pattern reads only the
    newest event, so it reaches nothing.
    """
    match motif:
        case SequenceMotif() | SocialMotif():
            return motif.pattern.max_gap_turns * (len(motif.pattern.steps) - 1)
        case FrequencyMotif():
            return motif.pattern.span_turns
        case ContextMotif():
            return 0


def trim_to_turns(events: Sequence[Event], turns: int) -> list[Event]:
    """The events that sit within ``turns`` of their own body's highest stamped turn, in order.

    An event with no ``actor_turn`` is unknown history (D-WALL): no matcher can
    place it, so it is kept only while its body has logged no stamped event in
    the window, and dropped once it has. The newest event -- the last one -- is
    always kept, so a context motif's zero-turn window still holds the event it
    reads.
    """
    if not events:
        return []
    newest_turn: dict[str, int] = {}
    for event in events:
        if event.actor_turn is not None:
            newest_turn[event.actor] = max(newest_turn.get(event.actor, event.actor_turn), event.actor_turn)
    newest = events[-1]
    return [event for event in events if event is newest or _within(event, newest_turn.get(event.actor), turns)]


def _within(event: Event, anchor: int | None, turns: int) -> bool:
    if anchor is None:
        return True
    if event.actor_turn is None:
        return False
    return anchor - event.actor_turn <= turns
