"""Skip a motif whose last few invention calls were all refused as ``balance_dominant``.

A motif's dominance is close to a property of the motif: the #862 replay over
recorded sweep rows, and over 81 live jobs after the gate went to ``enforce``,
both show a motif that is dominant three times running almost never passes on
the fourth, while each of those calls spends 25 to 50 s of one of the two model
slots. This module is the policy ``docs/evaluations/2026-10-26-dominant-call-spend.md``
named ``skip_motif`` and the operator chose: a motif is *suppressed* while its
latest ``N`` verdicts are all dominant refusals and the newest is younger than
a cooldown. Once the cooldown lapses calls go through as probes; the first
probe's verdict that is dominant again restarts the cooldown, anything else
breaks the run. The probe is not serialized: the history holds only finished
jobs, so every caller that arrives before the first probe's verdict lands is
let through too.

It is stateless on purpose. The history is the ``invention_job`` table, so a
restart forgets nothing, a second replica agrees with the first, and there is
no counter to reset or leak. A skipped call writes no ``invention_job`` row,
so a suppressed motif's window does not move until the cooldown lets a probe
through. A suppressed *crossing* writes one ``activity_log`` row instead
(``record_suppressed``, #931), because the tracker has latched it and it is
lost until its score decays; an offer candidate loses nothing and writes none.

The key is the motif alone: not the actor, which is deliberate (the verdict
judges the skill, not the player), and not the difficulty tier, which is a known
gap (``InventionJob`` stores no tier, so verdicts at tier 0 suppress the motif
for a tier-3 crossing too). Keying on the tier and un-latching a suppressed
crossing remain #931's remainder; the audit row records the tier for it, and
so does the crossing bank (RFC 0017 A1, proposal, not yet in ARCHITECTURE.md).

Which rows count as the run:

- Only plain crossings and offer candidates: an evolution or a taught skill
  (``parent_skill_id`` or ``teacher_persona_id`` set) has a different prompt and
  is neither counted nor skipped.
- A *dominant refusal* is ``balance_code = balance_dominant`` with status
  ``rejected``. Under ``ISEKAI_BALANCE_GATE=record`` a dominant verdict is
  granted, and any other verdict (accepted, harmful) breaks the run, so a
  motif that has ever passed lately is never suppressed. With the gate on
  ``record`` nothing is suppressed at all: the gate is not refusing, so the
  calls are not wasted.
- A job with no verdict (failed, unfinished) is not a row of the run.

The balance gate itself is untouched. This only decides whether to ask the
model, and the same decision made twice in a row about an unchanged motif.
"""

from __future__ import annotations

import logging
from collections import defaultdict
from collections.abc import Collection
from datetime import UTC, datetime, timedelta

from sqlalchemy import func, select
from sqlalchemy.ext.asyncio import AsyncSession
from sqlmodel import col

from isekai_oracle.balance.check import DOMINANT
from isekai_oracle.core.config import settings
from isekai_oracle.core.logging import get_logging_context
from isekai_oracle.models.activity_log import ActivityAction, ActivityLog
from isekai_oracle.models.invention_job import InventionJob, JobStatus

LOGGER = logging.getLogger(__name__)

MOTIF_SKIPPED_DOMINANT = "invention_motif_skipped_dominant"
"""The INFO event a producer logs for each crossing or offer candidate this policy drops."""

CROSSING_SUPPRESSED_RESOURCE_TYPE = "crossing_suppressed_dominant"
"""The ``activity_log.resource_type`` of a crossing this policy dropped (#931)."""

SUPPRESSED_REASON = "dominant_motif"


def enabled() -> bool:
    """Whether the policy is on: a positive run length, and a gate that actually refuses."""
    return settings.oracle_dominant_skip_after > 0 and settings.balance_gate == "enforce"


async def suppressed_motifs(
    session: AsyncSession, motif_ids: Collection[str], *, now: datetime | None = None
) -> set[str]:
    """The subset of ``motif_ids`` not worth a model call right now. One query, however many motifs.

    Empty when the policy is off or ``motif_ids`` is empty, with no read.
    """
    if not enabled() or not motif_ids:
        return set()
    run_length = settings.oracle_dominant_skip_after
    cutoff = (now or datetime.now(UTC)) - timedelta(seconds=settings.oracle_dominant_skip_cooldown_s)

    recency = (
        func.row_number()
        .over(partition_by=col(InventionJob.motif_id), order_by=col(InventionJob.created_at).desc())
        .label("recency")
    )
    ranked = (
        select(
            col(InventionJob.motif_id).label("motif_id"),
            col(InventionJob.balance_code).label("balance_code"),
            col(InventionJob.status).label("status"),
            col(InventionJob.created_at).label("created_at"),
            recency,
        )
        .where(
            col(InventionJob.motif_id).in_(sorted(motif_ids)),
            col(InventionJob.balance_code).is_not(None),
            col(InventionJob.parent_skill_id).is_(None),
            col(InventionJob.teacher_persona_id).is_(None),
        )
        .subquery()
    )
    rows = (
        await session.execute(
            select(ranked.c.motif_id, ranked.c.balance_code, ranked.c.status, ranked.c.created_at).where(
                ranked.c.recency <= run_length
            )
        )
    ).all()

    runs: dict[str, list[tuple[bool, datetime]]] = defaultdict(list)
    for motif_id, balance_code, status, created_at in rows:
        runs[motif_id].append((balance_code == DOMINANT and status == JobStatus.REJECTED, created_at))
    return {
        motif_id
        for motif_id, run in runs.items()
        if len(run) == run_length and all(refused for refused, _ in run) and max(at for _, at in run) >= cutoff
    }


def log_skipped(*, source: str, actor: str, motif_id: str) -> None:
    """One INFO line for a call this policy kept off the model, so a quiet queue can be explained."""
    LOGGER.info(
        MOTIF_SKIPPED_DOMINANT,
        extra={
            **get_logging_context(),
            "source": source,
            "actor": actor,
            "motif_id": motif_id,
            "run_length": settings.oracle_dominant_skip_after,
            "cooldown_s": settings.oracle_dominant_skip_cooldown_s,
        },
    )


async def record_suppressed(
    session: AsyncSession, *, actor: str, motif_id: str, score: float, difficulty_tier: int
) -> None:
    """Write one suppressed crossing's ``activity_log`` row and commit it on the producer's session (#931).

    The shape of ``invention.service._record_shed``: committed here, so a
    caller's rollback cannot drop the trace, and a failed commit propagates.
    Only the crossing producer calls it; ``log_skipped`` has already logged
    the skip, so this adds no log line of its own.
    """
    session.add(
        ActivityLog(
            action=ActivityAction.UPDATE,
            resource_type=CROSSING_SUPPRESSED_RESOURCE_TYPE,
            details={
                "actor": actor,
                "motif_id": motif_id,
                "score": score,
                "difficulty_tier": difficulty_tier,
                "reason": SUPPRESSED_REASON,
                "run_length": settings.oracle_dominant_skip_after,
                "cooldown_s": settings.oracle_dominant_skip_cooldown_s,
            },
        )
    )
    await session.commit()
