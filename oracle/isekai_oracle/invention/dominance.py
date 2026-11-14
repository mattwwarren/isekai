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
so a suppressed key's window does not move until the cooldown lets a probe
through.

It is applied where candidates are chosen, at offer time
(``offer_service._select_candidates``), never at bank time: since RFC 0017 A4
(#931, proposal, not yet in ARCHITECTURE.md) a crossing on a suppressed motif
is banked like any other, so nothing the tracker latched is lost, and the
banked row is its trace. The motif is offered again once the cooldown lapses.

The key is the motif and the difficulty tier: not the actor, which is deliberate
(the verdict judges the skill, not the player). Verdicts at tier 1 do not
suppress the motif for a tier-3 crossing (#931). ``InventionJob`` has no tier
column; the tier is read off ``crossing_json``.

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
from isekai_oracle.invention.service import MIN_BALANCE_TIER
from isekai_oracle.models.invention_job import InventionJob, JobStatus

LOGGER = logging.getLogger(__name__)

MOTIF_SKIPPED_DOMINANT = "invention_motif_skipped_dominant"
"""The INFO event the offer logs for each candidate this policy drops."""


def enabled() -> bool:
    """Whether the policy is on: a positive run length, and a gate that actually refuses."""
    return settings.oracle_dominant_skip_after > 0 and settings.balance_gate == "enforce"


async def suppressed_keys(
    session: AsyncSession, keys: Collection[tuple[str, int]], *, now: datetime | None = None
) -> set[tuple[str, int]]:
    """The subset of ``(motif_id, tier)`` keys not worth a model call right now. One query, however many keys.

    The run is partitioned by motif and difficulty tier (#931): the tier is read off each job's
    ``crossing_json->>'difficulty_tier'``, which ``crossing_to_json`` writes for every job, and a
    row without the key reads as ``MIN_BALANCE_TIER``. Empty when the policy is off or ``keys``
    is empty, with no read.
    """
    if not enabled() or not keys:
        return set()
    run_length = settings.oracle_dominant_skip_after
    cutoff = (now or datetime.now(UTC)) - timedelta(seconds=settings.oracle_dominant_skip_cooldown_s)

    tier = func.coalesce(col(InventionJob.crossing_json)["difficulty_tier"].as_integer(), MIN_BALANCE_TIER)
    recency = (
        func.row_number()
        .over(partition_by=(col(InventionJob.motif_id), tier), order_by=col(InventionJob.created_at).desc())
        .label("recency")
    )
    ranked = (
        select(
            col(InventionJob.motif_id).label("motif_id"),
            tier.label("tier"),
            col(InventionJob.balance_code).label("balance_code"),
            col(InventionJob.status).label("status"),
            col(InventionJob.created_at).label("created_at"),
            recency,
        )
        .where(
            col(InventionJob.motif_id).in_(sorted({motif_id for motif_id, _ in keys})),
            col(InventionJob.balance_code).is_not(None),
            col(InventionJob.parent_skill_id).is_(None),
            col(InventionJob.teacher_persona_id).is_(None),
        )
        .subquery()
    )
    rows = (
        await session.execute(
            select(
                ranked.c.motif_id, ranked.c.tier, ranked.c.balance_code, ranked.c.status, ranked.c.created_at
            ).where(ranked.c.recency <= run_length)
        )
    ).all()

    runs: dict[tuple[str, int], list[tuple[bool, datetime]]] = defaultdict(list)
    for motif_id, row_tier, balance_code, status, created_at in rows:
        runs[(motif_id, int(row_tier))].append((balance_code == DOMINANT and status == JobStatus.REJECTED, created_at))
    wanted = set(keys)
    return {
        key
        for key, run in runs.items()
        if key in wanted
        and len(run) == run_length
        and all(refused for refused, _ in run)
        and max(at for _, at in run) >= cutoff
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
