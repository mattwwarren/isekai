"""Bank a motif crossing as a candidate instead of inventing from it (RFC 0017 A1).

D-ONEDOOR and D-TESTFLOOR are RFC 0017 proposals, not yet in ARCHITECTURE.md.
``link_service.ingest_events`` decides which crossings bank (the actor
allowlist, the held and dominant skips, and the test-floor filter) and calls
this module last, after every other ingest step. This module only writes the
rows and owns the two log events, so the logging contract lives in one place.

A bank failure is not caught here: a failed insert or commit propagates, and no
``crossing_banked`` line is written for a row that did not land.
"""

from __future__ import annotations

import logging
from collections.abc import Sequence
from dataclasses import dataclass
from uuid import UUID, uuid5

from sqlalchemy.dialects.postgresql import insert
from sqlalchemy.ext.asyncio import AsyncSession

from isekai_oracle.core.logging import get_logging_context
from isekai_oracle.db import session as db_session
from isekai_oracle.models.crossing_bank import CrossingBank
from isekai_oracle.motifs.tracker import MotifCrossing

LOGGER = logging.getLogger(__name__)

CROSSING_BANKED = "crossing_banked"
"""INFO, once per banked row, after its commit."""
CROSSING_BANK_SKIPPED_TEST_FLOOR = "crossing_bank_skipped_test_floor"
"""INFO, once per batch that dropped at least one crossing on a boss or miniboss floor."""

_CROSSING_BANK_ID_NAMESPACE = UUID("6b6f3a3a-8d5f-4de6-9b41-22ee0f7b94d8")


@dataclass(frozen=True, slots=True)
class FlooredCrossing:
    """A crossing and the floor it completed on, which ``MotifCrossing`` does not carry."""

    crossing: MotifCrossing
    floor: int


async def bank_crossings(session: AsyncSession, entries: Sequence[FlooredCrossing], *, rotation: int) -> int:
    """Write one row per entry, recovering through a second session if the first commit fails.

    Nothing is read, written or committed for no entries.
    """
    if not entries:
        return 0
    values = [_row_values(entry, rotation) for entry in entries]
    for row in values:
        session.add(CrossingBank(**row))
    try:
        await session.commit()
    except Exception as commit_error:
        await session.rollback()
        try:
            await _recover_rows(values)
        except Exception as recovery_error:
            raise commit_error from recovery_error
    for entry in entries:
        LOGGER.info(
            CROSSING_BANKED,
            extra={
                **get_logging_context(),
                "actor": entry.crossing.actor,
                "motif_id": entry.crossing.motif_id,
                "score": entry.crossing.score,
                "difficulty_tier": entry.crossing.difficulty_tier,
                "floor": entry.floor,
                "rotation": rotation,
            },
        )
    return len(values)


def _row_values(entry: FlooredCrossing, rotation: int) -> dict[str, object]:
    crossing = entry.crossing
    crossing_key = "\x1f".join((crossing.actor, crossing.motif_id, *crossing.event_ids))
    return {
        "id": uuid5(_CROSSING_BANK_ID_NAMESPACE, crossing_key),
        "actor": crossing.actor,
        "motif_id": crossing.motif_id,
        "score": crossing.score,
        "difficulty_tier": crossing.difficulty_tier,
        "floor": entry.floor,
        "rotation": rotation,
        "event_ids": list(crossing.event_ids),
    }


async def _recover_rows(values: Sequence[dict[str, object]]) -> None:
    """Make the bank durable outside a failed request transaction, idempotently."""
    async with db_session.async_session_maker() as recovery_session:
        await recovery_session.execute(
            insert(CrossingBank).values(list(values)).on_conflict_do_nothing(index_elements=["id"])
        )
        await recovery_session.commit()


def log_skipped_test_floor(entries: Sequence[FlooredCrossing]) -> None:
    """One INFO line for every crossing a batch dropped on a test floor; nothing for none.

    Per batch rather than per crossing, like ``invention_gate.log_withheld_once``
    and ``dominance.log_skipped``'s callers: a test-floor drop includes refused
    actors' crossings (the floor filter runs before the allowlist), and a crowded
    miniboss floor could otherwise flood the log.
    """
    if not entries:
        return
    LOGGER.info(
        CROSSING_BANK_SKIPPED_TEST_FLOOR,
        extra={
            **get_logging_context(),
            "count": len(entries),
            "floors": sorted({entry.floor for entry in entries}),
            "actors": sorted({entry.crossing.actor for entry in entries}),
            "motif_ids": sorted({entry.crossing.motif_id for entry in entries}),
        },
    )
