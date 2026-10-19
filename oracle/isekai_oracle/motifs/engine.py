"""Feed events through every motif and report the thresholds they cross.

The engine holds one sliding window per ``(actor, motif)`` and evaluates on every
ingested event, so a motif that stops hitting still gets the tick that lets its
crossing re-arm. Motifs are held in id order and the replay stream is sorted by
``(t_ticks, id)``, which is what makes a replay reproduce itself exactly.

Every window is trimmed in the acting bodies' own turns, to how far back the
motif's own pattern reaches (``window.window_turns``), never on the clock
(D-WALL, #442). Alongside those it keeps one superset window per actor, spanning
the widest loaded motif's turns. That is the window that gets persisted (issue
#44): every per-motif window is a subset of it, so reloading one row per actor
reconstructs them all. For a mineable body it also keeps the newest
``window.MINING_WINDOW_EVENTS`` own events, the play the miner reads (#773);
those are older than every motif's reach, so no matching window ever sees them.

A subject is the acting body, plus any NPC that watched (D-NPC). A player or an
enemy that merely watched folds nothing (#773).
"""

from __future__ import annotations

import logging
from collections import deque
from collections.abc import Callable, Iterable, Sequence
from dataclasses import dataclass, field

from sqlalchemy.ext.asyncio import AsyncSession

from isekai_oracle.contract.event import Event
from isekai_oracle.motifs.compiler import CompiledMotif
from isekai_oracle.motifs.loader import load_shipped_motifs
from isekai_oracle.motifs.tracker import MotifCrossing, MotifTracker, TrackedState
from isekai_oracle.domain import social
from isekai_oracle.motifs.window import trim_persisted, trim_to_turns, window_turns

# The modules, not their names: motif_tracker_service imports motifs.tracker,
# which initialises the motifs package, which imports this module. Binding
# write_through at call time instead of import time is what breaks that cycle.
from isekai_oracle.services import actor_window_service, motif_tracker_service

LOGGER = logging.getLogger(__name__)


@dataclass(frozen=True, slots=True)
class SkillFire:
    """One motif match, as the thing a granted skill is credited for (A6).

    Carries the whole triggering ``event``, not just its id: skill credit is
    difficulty-weighted through ``credit.difficulty_weight``, which reads the
    context snapshot. ``event_ids`` is the full match, oldest first, and its
    last entry is ``event`` itself.
    """

    actor: str
    motif_id: str
    event_ids: tuple[str, ...]
    t_ticks: int
    event: Event


@dataclass(slots=True)
class IngestResult:
    """One call's crossings, plus every ``(actor, motif_id)`` pair whose score changed.

    ``hits`` is broader than ``crossings``: a hit that does not reach the
    threshold still moved the score, and the persisted copy has to move with
    it. It is deliberately not derivable from a before/after score comparison,
    because ``tick``'s decay changes scores on events that scored nothing.

    ``fires`` is the same set of matches as ``hits``, carrying the events
    instead of only the pair. A5 acts on crossings; A6 credits every hit, so
    both granularities have to leave here together.
    """

    crossings: list[MotifCrossing]
    hits: list[tuple[str, str]]
    fires: list[SkillFire] = field(default_factory=list)


class MotifEngine:
    def __init__(self, motifs: Sequence[CompiledMotif]) -> None:
        self._motifs = sorted(motifs, key=lambda compiled: compiled.motif.id)
        self._windows: dict[tuple[str, str], deque[Event]] = {}
        self._max_window_turns = max((window_turns(compiled.motif) for compiled in motifs), default=0)
        self._persist_windows: dict[str, deque[Event]] = {}
        self._tracker = MotifTracker()

    @property
    def max_window_turns(self) -> int:
        """The widest loaded motif's window in turns, which is what a persisted window has to span.

        One superset window per actor rather than one per ``(actor, motif)``:
        every motif's window is a subset of this one, so reloading it can
        reconstruct them all (``seed_windows``). A mineable body's persisted
        window also keeps the mining floor (``window.MINING_WINDOW_EVENTS``,
        #773), which is an event count and not folded into this value.
        """
        return self._max_window_turns

    def add_motifs(self, motifs: Sequence[CompiledMotif]) -> list[str]:
        """Start tracking further motifs on this engine, returning the ids actually added.

        A mined motif activates mid-process (C3), and this engine is the one the
        lifespan seeded from Postgres -- building a second one to hold it would
        silently reset every actor's progress toward a crossing, which is the
        exact hazard ``link_service.configure`` exists to rule out.

        Deliberately touches neither ``_windows`` nor ``_persist_windows`` nor
        the tracker. A new motif's window opens empty on the next ``ingest``
        (``setdefault``), so it starts scoring from the next event rather than
        firing backwards over play that happened before anyone had named the
        pattern. Backfilling it would credit a crossing to a motif that did not
        exist when the events were played.

        An id already loaded is skipped rather than replacing the motif holding
        it: two motifs sharing an id would both fold into the same window key
        and double-count every hit. A redrive re-offering a motif already added
        is the ordinary way this happens, so it is logged at debug, not warned.
        """
        by_id = {compiled.motif.id for compiled in self._motifs}
        added = []
        for compiled in motifs:
            if compiled.motif.id in by_id:
                LOGGER.debug("motif_already_loaded", extra={"motif_id": compiled.motif.id})
                continue
            by_id.add(compiled.motif.id)
            added.append(compiled)

        if not added:
            return []

        self._motifs = sorted([*self._motifs, *added], key=lambda compiled: compiled.motif.id)
        self._max_window_turns = max(window_turns(compiled.motif) for compiled in self._motifs)
        return [compiled.motif.id for compiled in added]

    def ingest(self, event: Event) -> IngestResult:
        """Fold one event into every subject's windows: the actor, and any NPC who watched.

        An NPC runs the player's engine (D-NPC), so watching a pattern is how it
        learns one -- ``event.observers`` names who was close enough to see, and
        each NPC among them accrues the event in windows of their own. A player
        or an enemy that only watched folds nothing: it did not play the event
        (#773). The acting actor's own path is unchanged: with no NPC observers
        ``_subjects`` is a one-element list.
        """
        crossings: list[MotifCrossing] = []
        hits: list[tuple[str, str]] = []
        fires: list[SkillFire] = []
        for subject in _subjects(event):
            for compiled in self._motifs:
                motif = compiled.motif
                window = self._windows.setdefault((subject, motif.id), deque())
                _append_trimmed(window, event, window_turns(motif))

                self._tracker.tick(subject, motif, event.t_ticks)
                hit = compiled.evaluate(tuple(window))
                if hit is None:
                    continue
                hits.append((subject, motif.id))
                fires.append(
                    SkillFire(
                        actor=subject,
                        motif_id=motif.id,
                        event_ids=tuple(matched.id for matched in hit.events),
                        t_ticks=event.t_ticks,
                        event=event,
                    )
                )
                crossing = self._tracker.record_hit(subject, motif, hit, event.t_ticks)
                if crossing is not None:
                    crossings.append(crossing)

            _append_trimmed(
                self._persist_windows.setdefault(subject, deque()),
                event,
                self._max_window_turns,
                persisted_for=subject,
            )
        return IngestResult(crossings=crossings, hits=hits, fires=fires)

    def seed(self, states: dict[tuple[str, str], TrackedState]) -> None:
        """Restore persisted tracker state, as on oracle start.

        Scores only. ``seed_windows`` restores the events those scores were
        earned on; an engine given one without the other resumes a stream
        rather than reproducing one.
        """
        for (actor, motif_id), (score, last_hit_t, crossed) in states.items():
            self._tracker.restore(actor, motif_id, score=score, last_hit_t=last_hit_t, crossed=crossed)

    def seed_windows(self, windows: dict[str, list[Event]]) -> None:
        """Restore persisted sliding windows, as on oracle start (issue #44).

        Each actor's persisted window spans ``max_window_turns``, so every
        motif's own window is the part of it within that motif's own turns
        (``window_turns``), each body counted on its own. The events go
        straight in rather than through ``ingest``: replaying them would re-run
        every evaluator and credit hits the tracker already holds, the same
        double-count ``MotifTracker.restore`` exists to avoid.
        """
        for actor, events in windows.items():
            self._persist_windows[actor] = deque(events)
            if not events:
                continue
            for compiled in self._motifs:
                self._windows[(actor, compiled.motif.id)] = deque(trim_to_turns(events, window_turns(compiled.motif)))

    def actor_windows(self, actors: Iterable[str]) -> dict[str, list[Event]]:
        """A snapshot of the named actors' persisted windows, for write-through."""
        return {actor: list(self._persist_windows[actor]) for actor in sorted(actors)}

    async def ingest_batch(
        self,
        session: AsyncSession,
        events: Sequence[Event],
        *,
        on_fire: Callable[[SkillFire], None] | None = None,
    ) -> list[MotifCrossing]:
        """Ingest a batch and write what it changed through to Postgres in one transaction.

        One ``write_through`` per table per batch, so each lock pass happens
        once no matter how many events or repeat hits the batch carried. The
        two triggers differ: a tracker row moves only when its pair scored,
        while a window moves for every event the actor appeared in -- the event
        that hits nothing today is the earlier step a later event matches
        backwards to.

        Both writes share one commit, so a batch cannot leave a persisted score
        that its persisted window disagrees with. The tracker is written first
        because ``db/LOCK_ORDER.md`` ranks ``motif_tracker_state`` ahead of
        ``actor_event_window``.

        ``on_fire`` is an optional sink for A6's per-hit skill fires, called
        once per fire in batch order while the batch is being folded. It is
        deliberately a sink rather than a widened return type: this method's
        ``list[MotifCrossing]`` is what every existing caller and suite reads,
        and a fire is a different granularity, not a different crossing. The
        sink makes no durability claim of its own -- it runs before the commit
        below, so a caller that persists from it owns its own transaction.
        """
        crossings: list[MotifCrossing] = []
        hit_pairs: set[tuple[str, str]] = set()
        touched_actors: set[str] = set()
        fires: list[SkillFire] = []
        for event in sorted(events, key=lambda item: (item.t_ticks, item.id)):
            result = self.ingest(event)
            crossings.extend(result.crossings)
            hit_pairs.update(result.hits)
            # The observers too, not just the actor: an observed event lands in
            # their persisted windows (see `ingest`), and a window that is not
            # written through is one a restart silently loses.
            touched_actors.update(_subjects(event))
            fires.extend(result.fires)
            if on_fire is not None:
                for fire in result.fires:
                    on_fire(fire)

        if not touched_actors:
            return crossings

        written_windows = self.actor_windows(touched_actors)
        if hit_pairs:
            await motif_tracker_service.write_through(session, self._tracker, sorted(hit_pairs))
        await actor_window_service.write_through(session, written_windows, self._max_window_turns)

        await session.commit()
        if hit_pairs:
            motif_tracker_service.log_persisted(sorted(hit_pairs))
        actor_window_service.log_persisted(written_windows)
        return crossings


def _subjects(event: Event) -> list[str]:
    """Everyone this event counts for: the actor, then each distinct NPC observer.

    Only an NPC learns by watching (D-NPC, ``social.learns_by_watching``); a
    player or an enemy in perception range did not play the event, and folding
    it in let a player score an enemy's strikes as its own (#773). The
    evaluators match only one body's own steps, so no pattern is lost.

    Order is the actor first and observers in the order the game reported them,
    so a replay of one stream produces one sequence of crossings. De-duplicated
    because a body that somehow lists itself as its own observer must not have
    the event folded into its windows twice.
    """
    subjects = [event.actor]
    for observer in event.observers:
        if observer not in subjects and social.learns_by_watching(observer):
            subjects.append(observer)
    return subjects


def _append_trimmed(window: deque[Event], event: Event, turns: int, *, persisted_for: str | None = None) -> None:
    """Insert the event at its t_ticks-ordered position, then trim each body to ``turns`` of its own.

    A reconnect can replay a buffered batch older than what a live batch already folded (#105),
    so appending unconditionally would leave the deque -- and every evaluator that trusts
    window[-1] as newest -- out of order. Windows are small and, in the common live-play case,
    already arrive newest-last, so a linear scan back from the right finds the insertion point
    cheaply and degenerates to a plain append when the incoming event already is the newest.

    The trim counts turns, not ticks (#442): ``trim_to_turns`` anchors each body on its own
    highest turn, so a late replayed event is measured against the body's true newest.
    ``persisted_for`` names the owner of a persisted window, which keeps the mining floor
    too (``trim_persisted``, #773); a per-motif matching window passes nothing.
    """
    index = len(window)
    while index > 0 and window[index - 1].t_ticks > event.t_ticks:
        index -= 1
    window.insert(index, event)
    kept = trim_to_turns(window, turns) if persisted_for is None else trim_persisted(window, turns, persisted_for)
    if len(kept) != len(window):
        window.clear()
        window.extend(kept)


def replay(events: Sequence[Event], motifs: Sequence[CompiledMotif] | None = None) -> list[MotifCrossing]:
    """Fold a recorded stream through a fresh engine; identical input gives identical output."""
    engine = MotifEngine(load_shipped_motifs() if motifs is None else motifs)
    crossings: list[MotifCrossing] = []
    for event in sorted(events, key=lambda item: (item.t_ticks, item.id)):
        crossings.extend(engine.ingest(event).crossings)
    return crossings
