"""Persist each actor's sliding event window so a restart cannot drop a pattern (issue #44).

The in-memory ``MotifEngine`` stays the hot cache; this module owns only the row
lock and the writes, mirroring ``motif_tracker_service``'s discipline for
``motif_tracker_state``. Locks are taken once per actor per batch, in one
canonical sort, so concurrent batches can never form the circular wait a
Postgres deadlock needs.

Neither ``write_through`` nor this module commits: ``MotifEngine.ingest_batch``
stages both tables in one transaction and owns the single commit, which is why
the log line lives in ``log_persisted`` rather than inside the write.
"""

from __future__ import annotations

import logging

from sqlalchemy import select
from sqlalchemy.dialects.postgresql import insert as pg_insert
from sqlalchemy.ext.asyncio import AsyncSession
from sqlmodel import col

from isekai_oracle.contract.event import Event
from isekai_oracle.core.logging import get_logging_context
from isekai_oracle.models.actor_event_window import ActorEventWindow

LOGGER = logging.getLogger(__name__)


async def _lock_window_row(session: AsyncSession, actor: str) -> ActorEventWindow:
    """Fetch the actor's row under ``SELECT ... FOR UPDATE``, creating it first.

    The insert settles the first-write race so the following select is
    guaranteed a row to lock, exactly as
    ``motif_tracker_service._lock_tracker_row`` does for ``motif_tracker_state``.
    """
    await session.execute(
        pg_insert(ActorEventWindow).values(actor=actor, events=[]).on_conflict_do_nothing(index_elements=["actor"])
    )
    result = await session.execute(
        select(ActorEventWindow)
        .where(col(ActorEventWindow.actor) == actor)
        .with_for_update()
        .execution_options(populate_existing=True)
    )
    row: ActorEventWindow = result.scalar_one()
    return row


async def _lock_rows(session: AsyncSession, actors: list[str]) -> dict[str, ActorEventWindow]:
    """Lock every actor's window row, sorted internally.

    Sorting here rather than at the call site means any caller, present or
    future, gets the deadlock-safety guarantee regardless of the order it
    discovered the actors in. ``db/LOCK_ORDER.md`` ranks this table last, so a
    batch that also writes ``motif_tracker_state`` takes that table first.
    """
    locked: dict[str, ActorEventWindow] = {}
    for actor in sorted(actors):
        locked[actor] = await _lock_window_row(session, actor)
    return locked


async def write_through(session: AsyncSession, windows: dict[str, list[Event]]) -> None:
    """Replace each actor's persisted window with the one the engine now holds.

    ``windows`` arrives already trimmed to the engine's ``max_window_ms``: the
    row is a bounded window, not an event log, and the engine is the only thing
    that knows how wide the widest loaded motif is.

    Mutation only -- the caller commits, so both this table and
    ``motif_tracker_state`` land or roll back together.
    """
    if not windows:
        return

    locked = await _lock_rows(session, list(windows))
    for actor, row in locked.items():
        row.events = [event.model_dump(mode="json") for event in windows[actor]]


def log_persisted(windows: dict[str, list[Event]]) -> None:
    """Announce a completed window write.

    Called after the caller's commit succeeds, never before: a log line for a
    write that then rolled back is a lie, the same reasoning
    ``motif_tracker_service.log_persisted`` applies to its own line.
    """
    LOGGER.info(
        "actor_window_persisted",
        extra={**get_logging_context(), "actor": sorted(windows), "rows": len(windows)},
    )


async def load_all(session: AsyncSession) -> dict[str, list[Event]]:
    """Every persisted window, in one unlocked read, for seeding an engine on start."""
    result = await session.execute(select(ActorEventWindow))
    return {row.actor: [Event.model_validate(doc) for doc in row.events] for row in result.scalars().all()}
