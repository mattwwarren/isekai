"""Bank a motif crossing as a candidate instead of inventing from it (RFC 0017 A1), and read the bank (A4).

D-ONEDOOR and D-TESTFLOOR are RFC 0017 proposals, not yet in ARCHITECTURE.md.
``link_service.ingest_events`` decides which crossings bank (the actor
allowlist, the held and dominant skips, and the test-floor filter) and calls
this module last, after every other ingest step. This module only writes the
rows and owns the two log events, so the logging contract lives in one place.

``best_banked`` is the one reader the offer selects new-skill candidates from
(RFC 0017 A4): one row per motif, the best score banked.

A bank failure is not caught here: a failed insert or commit propagates, and no
``crossing_banked`` line is written for a row that did not land.
"""

from __future__ import annotations

import logging
from collections.abc import Sequence
from dataclasses import dataclass

from sqlalchemy import select
from sqlalchemy.ext.asyncio import AsyncSession
from sqlmodel import col

from isekai_oracle.core.logging import get_logging_context
from isekai_oracle.models.crossing_bank import CrossingBank
from isekai_oracle.motifs.tracker import MotifCrossing

LOGGER = logging.getLogger(__name__)

CROSSING_BANKED = "crossing_banked"
"""INFO, once per banked row, after its commit."""
CROSSING_BANK_SKIPPED_TEST_FLOOR = "crossing_bank_skipped_test_floor"
"""INFO, once per batch that dropped at least one crossing on a boss or miniboss floor."""


@dataclass(frozen=True, slots=True)
class FlooredCrossing:
    """A crossing and the floor it completed on, which ``MotifCrossing`` does not carry."""

    crossing: MotifCrossing
    floor: int


async def bank_crossings(session: AsyncSession, entries: Sequence[FlooredCrossing], *, rotation: int) -> int:
    """Write one row per entry and log only after the commit succeeds.

    Nothing is read, written or committed for no entries.
    """
    if not entries:
        return 0
    for entry in entries:
        session.add(_row(entry, rotation))
    await session.commit()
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
    return len(entries)


def _row(entry: FlooredCrossing, rotation: int) -> CrossingBank:
    crossing = entry.crossing
    return CrossingBank(
        actor=crossing.actor,
        motif_id=crossing.motif_id,
        score=crossing.score,
        difficulty_tier=crossing.difficulty_tier,
        floor=entry.floor,
        rotation=rotation,
        event_ids=list(crossing.event_ids),
    )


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


@dataclass(frozen=True, slots=True)
class BankedMotif:
    """The best crossing ``actor`` has banked on one motif: what an offer invents a new skill from (RFC 0017 A4)."""

    motif_id: str
    score: float
    difficulty_tier: int
    event_ids: tuple[str, ...]


async def best_banked(session: AsyncSession, actor: str) -> list[BankedMotif]:
    """One row per motif ``actor`` has banked: the highest score, the latest on a tie.

    Postgres ``DISTINCT ON (motif_id)``, served by ``ix_crossing_bank_actor_motif``. No
    ``LIMIT``: the caller excludes held and dominant motifs after the read, and a limit
    here would starve the menu. Unscoped by body and never consumed, at parity with the
    motif tracker the offer read before (no consumed marker exists yet).
    """
    result = await session.execute(
        select(
            col(CrossingBank.motif_id),
            col(CrossingBank.score),
            col(CrossingBank.difficulty_tier),
            col(CrossingBank.event_ids),
        )
        .where(col(CrossingBank.actor) == actor)
        .distinct(col(CrossingBank.motif_id))
        .order_by(col(CrossingBank.motif_id), col(CrossingBank.score).desc(), col(CrossingBank.created_at).desc())
    )
    return [
        BankedMotif(motif_id=motif_id, score=score, difficulty_tier=tier, event_ids=tuple(event_ids or ()))
        for motif_id, score, tier, event_ids in result.all()
    ]
