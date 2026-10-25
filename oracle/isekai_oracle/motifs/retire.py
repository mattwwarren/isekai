"""Retiring a stored mined motif that no longer compiles, so its id is free again (#726).

The loader's reads warn and skip a stale row and never write (``motifs/loader.py``):
a read path that changed state would commit inside sessions that are not its
own, or roll back silently inside ones that never commit. This module is the
one place a mined row moves off ``active`` after it was accepted, and it is
called only by a job that owns its session and is blocked on that row's id --
the invention job refused on it, or the mining job whose insert collided with
it.
"""

from __future__ import annotations

import logging
from collections.abc import Collection, Mapping

from sqlalchemy import select, update
from sqlalchemy.ext.asyncio import AsyncSession
from sqlmodel import col

from isekai_oracle.core.logging import get_logging_context
from isekai_oracle.models.activity_log import ActivityAction, ActivityLog
from isekai_oracle.models.mined_motif import MinedMotif, MinedMotifStatus
from isekai_oracle.motifs.compiler import MotifCompileError, compile_motif

LOGGER = logging.getLogger(__name__)
MINED_MOTIF_RETIRE_RESOURCE = "mined_motif_retire"


async def retire_uncompilable_mined_motifs(
    session: AsyncSession,
    motif_ids: Collection[str],
    job_context: Mapping[str, object] | None = None,
) -> list[str]:
    """Drop each ``active`` row under ``motif_ids`` that no longer compiles; return the ids retired, in order.

    ``motif_ids`` is required, and there is no "every row" form: a job may
    retire only the id it is blocked on, never sweep every row that fails a
    check the next deploy could flip (R1). In practice every caller passes
    exactly one id. No ids, no query.

    A row that still compiles is left alone, so a valid row holding the id is
    a real race for whoever collided with it, not something to clear away.
    Each drop is a compare-and-swap on ``status = 'active'``, the idiom
    ``invention.service._terminate`` uses, so a row another task already
    retired is neither rewritten nor counted twice. ``mined_motif`` is not in
    ``db/LOCK_ORDER.md``: each update is one row, in ``(motif_id, id)`` order.

    Does not commit. The caller owns the transaction, and a rollback undoes the
    retire and its durable ``activity_log`` audit with whatever else the caller
    rolls back. ``DROPPED`` releases the partial unique index
    ``uq_mined_motif_active_motif_id``. ``job_context`` is recorded in the
    audit; direct maintenance callers may omit it and get the ambient logging
    context instead.

    "No longer compiles" is judged by the grammar this build is running, and
    the retire makes that judgement durable: it assumes the running grammar is
    current. A rollback to an older build could make a valid newer-grammar row
    look stale. The document is kept on the row, so flipping it back to
    ``active`` by hand recovers it.
    """
    ids = sorted(set(motif_ids))
    if not ids:
        return []
    result = await session.execute(
        select(MinedMotif)
        .where(col(MinedMotif.motif_id).in_(ids), col(MinedMotif.status) == MinedMotifStatus.ACTIVE)
        .order_by(col(MinedMotif.motif_id), col(MinedMotif.id))
    )
    retired: list[str] = []
    for row in result.scalars().all():
        try:
            compile_motif(row.document)
        except MotifCompileError as exc:
            dropped = await session.execute(
                update(MinedMotif)
                .where(col(MinedMotif.id) == row.id, col(MinedMotif.status) == MinedMotifStatus.ACTIVE)
                .values(status=MinedMotifStatus.DROPPED)
            )
            if dropped.rowcount == 1:
                retired.append(row.motif_id)
                session.add(
                    ActivityLog(
                        action=ActivityAction.UPDATE,
                        resource_type=MINED_MOTIF_RETIRE_RESOURCE,
                        resource_id=row.id,
                        details={
                            "motif_row_id": str(row.id),
                            "motif_id": row.motif_id,
                            "before": {"status": MinedMotifStatus.ACTIVE.value},
                            "after": {"status": MinedMotifStatus.DROPPED.value},
                            "reason": str(exc),
                            "job_context": dict(job_context) if job_context is not None else get_logging_context(),
                        },
                    )
                )
                LOGGER.warning(
                    "mined_motif_retired",
                    extra={**get_logging_context(), "motif_id": row.motif_id, "reason": str(exc)},
                )
    return retired
