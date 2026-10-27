"""Per-actor row readers for asserting what a write left behind: tracker state, verb proficiency, the ledger.

Each returned row is refreshed, as ``support/credit.py``'s ``_vital`` does, so
the identity map cannot hand back a row the write under test already moved in
the database. The private ``_row`` readers in ``test_motif_tracker_service.py``
and ``test_credit_service.py`` predate this module and read the same rows.
"""

from collections.abc import Sequence

from sqlalchemy import func, select
from sqlalchemy.ext.asyncio import AsyncSession
from sqlmodel import col

from isekai_oracle.contract.common import Verb
from isekai_oracle.models.ingested_event import IngestedEvent
from isekai_oracle.models.motif_tracker_state import MotifTrackerState
from isekai_oracle.models.verb_proficiency import VerbProficiency


async def tracker_row(session: AsyncSession, actor: str, motif_id: str) -> MotifTrackerState | None:
    """``actor``'s persisted tracker state on ``motif_id``, or ``None`` if none was written."""
    result = await session.execute(
        select(MotifTrackerState).where(
            col(MotifTrackerState.actor) == actor,
            col(MotifTrackerState.motif_id) == motif_id,
        )
    )
    row: MotifTrackerState | None = result.scalar_one_or_none()
    if row is not None:
        await session.refresh(row)
    return row


async def proficiency_row(session: AsyncSession, actor: str, verb: Verb) -> VerbProficiency | None:
    """``actor``'s persisted proficiency in ``verb``, or ``None`` if none was written."""
    result = await session.execute(
        select(VerbProficiency).where(col(VerbProficiency.actor) == actor, col(VerbProficiency.verb) == verb)
    )
    row: VerbProficiency | None = result.scalar_one_or_none()
    if row is not None:
        await session.refresh(row)
    return row


async def claimed_count(session: AsyncSession, event_ids: Sequence[str]) -> int:
    """How many of ``event_ids`` the ``ingested_event`` ledger holds (unlike ``_claims``, not the whole ledger)."""
    result = await session.execute(
        select(func.count()).select_from(IngestedEvent).where(col(IngestedEvent.event_id).in_(list(event_ids)))
    )
    return int(result.scalar_one())
