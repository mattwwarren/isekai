"""Decide whether a motif's pattern matches, ending at the newest event in a window.

Every evaluator takes a window already trimmed to the motif's ``window_ms`` with
``window[-1]`` as the event just ingested, and returns the events that formed the
match. Matching is anchored on that newest event and walks backwards, so each
step binds to the most recent qualifying occurrence: replaying the same stream
can never credit two overlapping hits that share a step.
"""

from __future__ import annotations

from collections.abc import Sequence
from dataclasses import dataclass

from isekai_oracle.contract.common import Outcome, Verb
from isekai_oracle.contract.event import Event
from isekai_oracle.contract.motif import ContextMotif, FrequencyMotif, SequenceMotif, SocialMotif
from isekai_oracle.motifs.conditions import evaluate_condition


@dataclass(frozen=True, slots=True)
class Hit:
    """The events that formed one match, oldest first."""

    events: tuple[Event, ...]


@dataclass(frozen=True, slots=True)
class _Step:
    verb: Verb
    outcome: Outcome | None


@dataclass(frozen=True, slots=True)
class _TargetRule:
    """Whether every step must land on the same target, and which one that is."""

    required: str | None
    enforced: bool

    def allows(self, event: Event) -> bool:
        return not self.enforced or event.target == self.required


def evaluate_sequence(motif: SequenceMotif, window: Sequence[Event]) -> Hit | None:
    steps = [_Step(step.verb, step.outcome) for step in motif.pattern.steps]
    return _match_backwards(window, steps, motif.pattern.max_gap_ms, same_target=False)


def evaluate_social(motif: SocialMotif, window: Sequence[Event]) -> Hit | None:
    steps = [_Step(step.verb, None) for step in motif.pattern.steps]
    return _match_backwards(window, steps, motif.pattern.max_gap_ms, same_target=motif.pattern.same_target)


def evaluate_context(motif: ContextMotif, window: Sequence[Event]) -> Hit | None:
    if not window:
        return None
    newest = window[-1]
    pattern = motif.pattern
    if not _matches(_Step(pattern.verb, pattern.outcome), newest):
        return None
    if not evaluate_condition(pattern.where, newest.ctx.model_dump(mode="json")):
        return None
    return Hit(events=(newest,))


def evaluate_frequency(motif: FrequencyMotif, window: Sequence[Event]) -> Hit | None:
    if not window:
        return None
    newest = window[-1]
    pattern = motif.pattern
    if newest.verb != pattern.verb:
        return None
    within = [event for event in window if event.verb == pattern.verb and newest.t_ms - event.t_ms <= pattern.span_ms]
    if len(within) < pattern.count:
        return None
    return Hit(events=tuple(within[-pattern.count :]))


def _matches(step: _Step, event: Event) -> bool:
    return event.verb == step.verb and (step.outcome is None or event.outcome == step.outcome)


def _match_backwards(
    window: Sequence[Event],
    steps: Sequence[_Step],
    max_gap_ms: int,
    *,
    same_target: bool,
) -> Hit | None:
    if not window or not _matches(steps[-1], window[-1]):
        return None

    rule = _TargetRule(required=window[-1].target, enforced=same_target)
    matched = [window[-1]]
    cursor = len(window) - 1

    for step in reversed(steps[:-1]):
        found = _previous_match(window, cursor, step, max_gap_ms, rule)
        if found is None:
            return None
        cursor = found
        matched.append(window[cursor])

    return Hit(events=tuple(reversed(matched)))


def _previous_match(
    window: Sequence[Event],
    cursor: int,
    step: _Step,
    max_gap_ms: int,
    rule: _TargetRule,
) -> int | None:
    later = window[cursor]
    for index in range(cursor - 1, -1, -1):
        candidate = window[index]
        if later.t_ms - candidate.t_ms > max_gap_ms:
            return None
        if _matches(step, candidate) and rule.allows(candidate):
            return index
    return None
