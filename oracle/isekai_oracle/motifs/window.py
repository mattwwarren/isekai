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
    """The events that sit within ``turns`` of their body's newest event, in order.

    An event with no ``actor_turn`` is unknown history (D-WALL): no matcher can
    place it, so the backwards walk stops there. The newest event for each body
    is always kept, so a context motif's zero-turn window still holds the event
    it reads. Events from other bodies do not end the walk.
    """
    if not events:
        return []
    newest_turn: dict[str, int] = {}
    for event in events:
        if event.actor_turn is not None:
            newest_turn[event.actor] = max(newest_turn.get(event.actor, event.actor_turn), event.actor_turn)

    kept: set[int] = set()
    actors = {event.actor for event in events}
    for actor in actors:
        actor_indices = [index for index, event in enumerate(events) if event.actor == actor]
        anchor = newest_turn.get(actor)
        for index in reversed(actor_indices):
            event = events[index]
            kept.add(index)
            if event.actor_turn is None or anchor is None:
                break
            if anchor - event.actor_turn > turns:
                kept.remove(index)
                break
    return [event for index, event in enumerate(events) if index in kept]
