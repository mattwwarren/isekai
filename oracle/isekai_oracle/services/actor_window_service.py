"""Persist each actor's sliding event window so a restart cannot drop a pattern (issue #44).

The in-memory ``MotifEngine`` stays the hot cache; this module owns only the row
lock and the writes, mirroring ``motif_tracker_service``'s discipline for
``motif_tracker_state``. Locks are taken once per actor per batch, in one
canonical sort, so concurrent batches can never form the circular wait a
Postgres deadlock needs.

The lock alone only serializes write *order* -- it says nothing about the
written *value*. Under this repo's documented multi-worker/replica topology
(``docs/DEPLOYMENT.md``), each worker runs its own ``MotifEngine`` with its own
in-memory view of an actor's window, so ``write_through`` merges the incoming
window against whatever the lock reveals is already committed, rather than
overwriting it (issue #44 cycle-3 fix for the lost-update race that shape
otherwise causes).

The row is bounded in each body's own turns, never on the clock (D-WALL,
#442), plus the mining floor: a mineable body's row also keeps its newest
``motifs.window.MINING_WINDOW_EVENTS`` own events, the play the miner reads
(#773). ``motifs.window.trim_persisted`` is the one trim both this module and
the engine apply. An idle body's last turns therefore stay until it acts again.

Neither ``write_through`` nor this module commits: ``MotifEngine.ingest_batch``
stages both tables in one transaction and owns the single commit, which is why
the log line lives in ``log_persisted`` rather than inside the write.
"""

from __future__ import annotations

import logging

from sqlalchemy import select
from sqlalchemy.ext.asyncio import AsyncSession

from isekai_oracle.contract.event import Event
from isekai_oracle.core.logging import get_logging_context
from isekai_oracle.db.locking import lock_or_create_rows
from isekai_oracle.models.actor_event_window import ActorEventWindow
from isekai_oracle.motifs.window import trim_persisted

LOGGER = logging.getLogger(__name__)


async def _lock_rows(session: AsyncSession, actors: list[str]) -> dict[str, ActorEventWindow]:
    """Lock every actor's window row via the shared insert-then-lock helper.

    ``db.locking.lock_or_create_rows`` owns the sort and the per-actor
    insert-then-``SELECT ... FOR UPDATE`` pair, the discipline this module
    shares with ``motif_tracker_service``. ``db/LOCK_ORDER.md`` ranks this
    table last, so a batch that also writes ``motif_tracker_state`` takes that
    table first.
    """
    locked = await lock_or_create_rows(
        session,
        ActorEventWindow,
        ["actor"],
        [{"actor": actor, "events": []} for actor in actors],
    )
    return {key[0]: row for key, row in locked.items()}


async def write_through(session: AsyncSession, windows: dict[str, list[Event]], max_window_turns: int) -> None:
    """Merge each actor's persisted window with the one the engine now holds.

    ``_lock_rows`` locks first, so ``row.events`` reflects whatever is
    currently committed -- including anything a racing writer already landed
    for this actor. Overwriting it from ``windows`` alone would silently
    discard that writer's events: the row lock only serializes write *order*,
    it does not make the written value depend on the row's current state.
    Merging by event id (content-addressed, so a same-id collision is
    definitionally the same event) is what actually closes that race.

    ``windows`` arrives already trimmed to the engine's own
    ``max_window_turns``, but a merge can widen the result past either side's
    local view, so the merged set is re-trimmed to ``max_window_turns`` of each
    body's own turns, plus a mineable actor's mining floor
    (``trim_persisted``, #773), before being written back: the row is a bounded
    window, not an event log. Applying the floor here as well as in the engine
    is what stops the row dropping what the engine kept.

    Mutation only -- the caller commits, so both this table and
    ``motif_tracker_state`` land or roll back together.
    """
    if not windows:
        return

    locked = await _lock_rows(session, list(windows))
    for actor, row in locked.items():
        by_id = {doc.id: doc for doc in (Event.model_validate(existing) for existing in row.events)}
        by_id.update({incoming.id: incoming for incoming in windows[actor]})
        merged = sorted(by_id.values(), key=lambda item: (item.t_ticks, item.id))
        trimmed = trim_persisted(merged, max_window_turns, actor)
        row.events = [item.model_dump(mode="json") for item in trimmed]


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
