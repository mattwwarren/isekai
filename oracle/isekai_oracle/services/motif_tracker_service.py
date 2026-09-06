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
from sqlalchemy.dialects.postgresql import insert as pg_insert
from sqlalchemy.ext.asyncio import AsyncSession
from sqlmodel import col

from isekai_oracle.core.logging import get_logging_context
from isekai_oracle.models.motif_tracker_state import MotifTrackerState
from isekai_oracle.motifs.tracker import MotifTracker, TrackedState

LOGGER = logging.getLogger(__name__)


async def _lock_tracker_row(session: AsyncSession, actor: str, motif_id: str) -> MotifTrackerState:
    """Fetch the ``(actor, motif_id)`` row under ``SELECT ... FOR UPDATE``, creating it first.

    The insert settles the first-write race so the following select is
    guaranteed a row to lock, exactly as ``credit_service._lock_proficiency_row``
    does for ``verb_proficiency``.
    """
    await session.execute(
        pg_insert(MotifTrackerState)
        .values(actor=actor, motif_id=motif_id, score=0.0, last_hit_t=None, crossed=False)
        .on_conflict_do_nothing(index_elements=["actor", "motif_id"])
    )
    result = await session.execute(
        select(MotifTrackerState)
        .where(col(MotifTrackerState.actor) == actor, col(MotifTrackerState.motif_id) == motif_id)
        .with_for_update()
        .execution_options(populate_existing=True)
    )
    row: MotifTrackerState = result.scalar_one()
    return row


async def _lock_rows(session: AsyncSession, pairs: list[tuple[str, str]]) -> dict[tuple[str, str], MotifTrackerState]:
    """Lock every ``(actor, motif_id)`` row in ``pairs``, sorted internally.

    Sorting here rather than at the call site means any caller, present or
    future, gets the deadlock-safety guarantee regardless of the order it
    discovered the pairs in.
    """
    locked: dict[tuple[str, str], MotifTrackerState] = {}
    for actor, motif_id in sorted(pairs):
        locked[(actor, motif_id)] = await _lock_tracker_row(session, actor, motif_id)
    return locked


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


async def load_all(session: AsyncSession) -> dict[tuple[str, str], TrackedState]:
    """Every persisted pair, in one unlocked read, for seeding an engine on start."""
    result = await session.execute(select(MotifTrackerState))
    return {(row.actor, row.motif_id): (row.score, row.last_hit_t, row.crossed) for row in result.scalars().all()}
