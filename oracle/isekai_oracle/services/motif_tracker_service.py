"""Persist motif tracker state so a restart does not reset the road to a skill (issue #33).

The in-memory ``MotifTracker`` stays the hot cache; this module owns only the
row lock and the writes, mirroring ``credit_service``'s discipline for
``verb_proficiency``. Locks are taken once per distinct ``(actor, motif_id)``
pair per batch, in one canonical sort, so concurrent batches can never form the
circular wait a Postgres deadlock needs.

Neither ``write_through`` nor this module commits: ``MotifEngine.ingest_batch``
stages this table and ``actor_event_window`` in one transaction and owns the
single commit, which is why the log line lives in ``log_persisted`` rather than
inside the write.
"""

from __future__ import annotations

import logging

from sqlalchemy import select
from sqlalchemy.ext.asyncio import AsyncSession
from sqlmodel import col

from isekai_oracle.core.logging import get_logging_context
from isekai_oracle.db.locking import lock_or_create_rows
from isekai_oracle.models.motif_tracker_state import MotifTrackerState
from isekai_oracle.motifs.tracker import MotifTracker, TrackedState

LOGGER = logging.getLogger(__name__)


async def _lock_rows(session: AsyncSession, pairs: list[tuple[str, str]]) -> dict[tuple[str, str], MotifTrackerState]:
    """Lock every ``(actor, motif_id)`` row in ``pairs`` via the shared insert-then-lock helper.

    ``db.locking.lock_or_create_rows`` owns the sort and the per-key
    insert-then-``SELECT ... FOR UPDATE`` pair, the discipline this module
    shares with ``actor_window_service`` since issue #44 folded both tables
    into one commit.
    """
    rows = [
        {"actor": actor, "motif_id": motif_id, "score": 0.0, "last_hit_t": None, "crossed": False}
        for actor, motif_id in pairs
    ]
    return await lock_or_create_rows(
        session,
        MotifTrackerState,
        ["actor", "motif_id"],
        rows,
    )


async def write_through(session: AsyncSession, tracker: MotifTracker, pairs: list[tuple[str, str]]) -> None:
    """Persist the tracker's current state for every pair a batch scored a hit on.

    ``pairs`` is the batch's distinct hit pairs, not every pair the tracker
    holds: ``tick`` decays scores on every event, and rewriting a pair that
    merely decayed would turn one live event into a write against every actor's
    every motif.

    Mutation only -- the caller commits. Since #44 an ingest batch also writes
    ``actor_event_window``, and the two tables have to land or roll back
    together rather than each self-committing half of a batch.
    """
    if not pairs:
        return

    locked = await _lock_rows(session, pairs)
    for key, row in locked.items():
        score, last_hit_t, crossed = tracker.get(*key)
        row.score = score
        row.last_hit_t = last_hit_t
        row.crossed = crossed


def log_persisted(pairs: list[tuple[str, str]]) -> None:
    """Announce a completed tracker write.

    Called after the caller's commit succeeds, never before: a log line for a
    write that then rolled back is a lie, the same reasoning
    ``credit_service.ingest`` applies to its counters. It stays in this module
    so the logger's identity keeps naming the thing that was written.
    """
    LOGGER.info(
        "motif_tracker_persisted",
        extra={
            **get_logging_context(),
            "actor": sorted({actor for actor, _ in pairs}),
            "motifs": sorted({motif_id for _, motif_id in pairs}),
            "rows": len(pairs),
        },
    )


async def highest_crossed(session: AsyncSession, actor: str) -> tuple[str, float] | None:
    """The actor's highest-scoring *crossed* motif, or ``None`` if it has crossed nothing.

    Query-time only -- it does not touch the in-memory ``MotifTracker`` -- which
    is what lets ``invention.service.enqueue_taught`` ask about an NPC teacher's
    state from a session that never touched that actor's own live engine. An NPC
    accrues these rows exactly as a player does (D-NPC), keyed by the same raw
    actor id the Event carried, so ``npc:<persona_id>`` is a legal argument here.

    Unlocked, unlike everything else in this module: this is advisory context
    for a job about to be enqueued, not a value any transaction's correctness
    depends on. Ordered by score then id so an exact tie always picks the same
    motif -- a taught skill's provenance has to be reproducible.
    """
    result = await session.execute(
        select(MotifTrackerState.motif_id, MotifTrackerState.score)
        .where(col(MotifTrackerState.actor) == actor, col(MotifTrackerState.crossed).is_(True))
        .order_by(col(MotifTrackerState.score).desc(), col(MotifTrackerState.motif_id))
        .limit(1)
    )
    row = result.first()
    return None if row is None else (row.motif_id, row.score)


async def top_scored(session: AsyncSession, actor: str, limit: int) -> list[tuple[str, float]]:
    """The actor's highest-scoring motifs, crossed or not, highest first (#141).

    A sibling of ``highest_crossed`` rather than a widening of it, because the
    two answer different questions. A taught skill's provenance needs a motif
    somebody genuinely crossed; a level-up offer lowers the bar to anything the
    actor has been doing, which is the whole point of offering at a level-up
    rather than waiting for a threshold.

    Unlocked and ordered by score then id for the same reasons
    ``highest_crossed`` is: advisory context for jobs about to be enqueued, and
    a tie has to pick the same motifs twice running.
    """
    result = await session.execute(
        select(MotifTrackerState.motif_id, MotifTrackerState.score)
        .where(col(MotifTrackerState.actor) == actor)
        .order_by(col(MotifTrackerState.score).desc(), col(MotifTrackerState.motif_id))
        .limit(limit)
    )
    return [(row.motif_id, row.score) for row in result.all()]


async def load_all(session: AsyncSession) -> dict[tuple[str, str], TrackedState]:
    """Every persisted pair, in one unlocked read, for seeding an engine on start."""
    result = await session.execute(select(MotifTrackerState))
    return {(row.actor, row.motif_id): (row.score, row.last_hit_t, row.crossed) for row in result.scalars().all()}
