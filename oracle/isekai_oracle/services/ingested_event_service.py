"""The ``ingested_event`` ledger's one claim, and its one release: the replay guard every frame and event fold takes.

Every service that must apply a frame or an event at most once claims its
key here, inside its own transaction, and rolls back with the rest of its
work when it loses. The ledger is unranked in ``db/LOCK_ORDER.md``: its
sorted claim cannot deadlock with itself, and it is taken before any ranked
lock. A claim is for good, with one exception: a bravest rite's job that ended
with no rite gives the body's claim back (``release_claim``, D-BRAVEST). This
module imports nothing from the other services, so any of them can import it
without a cycle.
"""

from __future__ import annotations

from sqlalchemy import delete
from sqlalchemy.dialects.postgresql import insert as pg_insert
from sqlalchemy.ext.asyncio import AsyncSession
from sqlmodel import col

from isekai_oracle.models.ingested_event import IngestedEvent


async def claim_events(session: AsyncSession, event_ids: set[str]) -> dict[str, bool]:
    """Claim every event id in ``event_ids`` in one statement, in canonical sorted order.

    ``ON CONFLICT DO NOTHING ... RETURNING`` makes the check and the claim
    atomic, so two concurrent ingest calls carrying the same event cannot both
    decide they are the first. Postgres inserts the rows in the order they are
    given, so sorting the values is what fixes the claim order.

    Callers are responsible for passing the full id set (not pre-sorted): this
    function sorts internally, so two concurrent ``ingest`` calls sharing
    overlapping ids always claim in the same global order and can never form
    the circular wait a Postgres deadlock needs — the same reasoning
    ``credit_service._lock_rows`` applies to ``verb_proficiency``.
    """
    if not event_ids:
        # See credit_service._lock_rows: values([]) is an insert, not a no-op.
        return {}
    sorted_ids = sorted(event_ids)
    result = await session.execute(
        pg_insert(IngestedEvent)
        .values([{"event_id": event_id} for event_id in sorted_ids])
        .on_conflict_do_nothing(index_elements=["event_id"])
        .returning(col(IngestedEvent.event_id))
    )
    won = set(result.scalars().all())
    return {event_id: event_id in won for event_id in sorted_ids}


async def release_claim(session: AsyncSession, event_id: str) -> bool:
    """Delete one claim so its key can be won again. Returns whether it was there. Does NOT commit.

    The caller's transaction decides it: the release lands with whatever made
    the claim worthless, or not at all. A concurrent claim of the same key waits
    for that transaction, then wins the key or finds it still taken.
    """
    result = await session.execute(delete(IngestedEvent).where(col(IngestedEvent.event_id) == event_id))
    return bool(result.rowcount == 1)
