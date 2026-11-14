"""Price a delivered offer's candidates as an armed stack, after the offer is ready (RFC 0016 A1).

Proposal D-STACK and D-ARMCAP, not yet in ARCHITECTURE.md. A body arms at most
``armed_cap(level)`` skills, so what a candidate is worth is what it does beside
the skills the body would really arm with it. For each delivered candidate this
reads the actor's held skills once, keeps the strongest ``armed_cap(level) - 1``
by D-BUDGET power at the crossing's tier (``select_stack``), adds the candidate,
and fights the merged effects through ``balance.check.check_stack``. The result
goes on four nullable ``invention_job`` columns (``stack_code``, ``stack_delta``,
``stack_size``, ``stack_unmodeled``) and in one ``offer_stack_priced`` event.

It records and never gates. Nothing here refuses, retires or demotes a
candidate, calls ``balance_rejected``, writes ``balance_code``, or reads a
setting; ``dominance.suppressed_motifs`` reads ``balance_code`` alone, so it is
unaffected. A crossing grant, a teaching, an evolution and a fusion never reach
this module. A pricing that did not land leaves its columns NULL, and the log
says why (``offer_stack_failed``, ``offer_stack_lost``), or says nothing for a
candidate demoted at the offer deadline, which is never priced.

The sim is CPU work a worker thread runs while this process's loop, the link and
other offers' judges keep going, so two things bound it. One stack sim runs at a
time (``_stack_gate``), held for the sim only, and no session or transaction is
open across it: ``_collect``'s own discipline is that a connection parked across
a long wait is one the pool cannot give the jobs.
"""

from __future__ import annotations

import asyncio
import contextlib
import logging
from collections.abc import Sequence
from dataclasses import dataclass
from uuid import UUID

from sqlalchemy import update
from sqlmodel import col

from isekai_oracle.balance import check
from isekai_oracle.contract.skill import Skill
from isekai_oracle.core.logging import get_logging_context
from isekai_oracle.db import session as db_session
from isekai_oracle.domain.armed_cap import armed_cap
from isekai_oracle.invention import service as invention_service
from isekai_oracle.models.invention_job import InventionJob
from isekai_oracle.services import skill_service
from isekai_oracle.skills import budget

LOGGER = logging.getLogger(__name__)

OFFER_STACK_FAILED = "offer_stack_failed"
OFFER_STACK_PRICED = "offer_stack_priced"
OFFER_STACK_LOST = "offer_stack_lost"

_STACK_GATES: dict[asyncio.AbstractEventLoop, asyncio.Semaphore] = {}


@dataclass(slots=True)
class _PriceContext:
    held: Sequence[Skill]
    siblings: frozenset[str]
    unpriced: list[UUID]


def _stack_gate() -> asyncio.Semaphore:
    """The one stack-sim slot, rebuilt whenever the running loop changes.

    The shape of ``invention.service.model_call_semaphore``: a waiter's future
    belongs to the loop it was created on, so one module-level instance would
    work in the process and fail across the test suite's per-case loops.
    """
    loop = asyncio.get_running_loop()
    gate = _STACK_GATES.get(loop)
    if gate is None:
        _STACK_GATES.clear()
        gate = asyncio.Semaphore(1)
        _STACK_GATES[loop] = gate
    return gate


def select_stack(
    candidate: Skill, held: Sequence[Skill], *, level: int, tier: int, exclude_ids: frozenset[str]
) -> tuple[Skill, ...]:
    """The held skills that share an armed hand with ``candidate``, in id order.

    Ranked by descending ``budget.power_total`` at ``tier``, ties by id ascending,
    after dropping ``candidate``'s own id and every id in ``exclude_ids`` (the
    job's parents and the offer's sibling candidates, which the player has not
    chosen between and so are not a hand). Fewer held than the room takes them all.
    """
    excluded = exclude_ids | {candidate.id}
    ranked = sorted(
        (skill for skill in held if skill.id not in excluded),
        key=lambda skill: (-budget.power_total(skill.effects, tier=tier), skill.id),
    )
    # R1, operator-ruled: the candidate counts toward the cap, so the hand is the cap less one held skills beside it.
    held_slots = armed_cap(level) - 1
    return tuple(sorted(ranked[:held_slots], key=lambda skill: skill.id))


async def price_offer_stacks(
    actor: str, level: int, jobs: Sequence[InventionJob], sibling_skill_ids: frozenset[str]
) -> None:
    """Price each of ``jobs``, an offer's delivered candidates, one after another.

    Each candidate is its own ``try``: a failed one is logged and leaves its
    columns NULL, and its siblings are still priced. A cancellation (a
    cancelled collection) is logged as ``offer_stack_lost`` with the ids not yet
    priced, then re-raised, so it is neither swallowed nor mistaken for a failure.
    """
    unpriced = [job.id for job in jobs]
    try:
        held = await _held_skills(actor, level, jobs)
        if held is None:
            return
        context = _PriceContext(held, sibling_skill_ids, unpriced)
        for job in jobs:
            await _price_one(actor, level, job, context)
    except asyncio.CancelledError:
        LOGGER.warning(
            OFFER_STACK_LOST,
            extra={
                **get_logging_context(),
                "actor": actor,
                "offer_id": jobs[0].offer_id,
                "level": level,
                "job_ids": [str(job_id) for job_id in unpriced],
            },
        )
        raise


async def _held_skills(actor: str, level: int, jobs: Sequence[InventionJob]) -> list[Skill] | None:
    """The actor's held skills, read once in a session that is closed before any sim runs.

    ``None`` after a logged ``offer_stack_failed`` when the read fails: the task ends with every row unpriced.
    """
    try:
        async with db_session.async_session_maker() as session:
            return await skill_service.skills_for(session, actor)
    except Exception:
        LOGGER.exception(
            OFFER_STACK_FAILED,
            extra={
                **get_logging_context(),
                "actor": actor,
                "offer_id": jobs[0].offer_id,
                "job_id": None,
                "level": level,
            },
        )
        return None


async def _price_one(
    actor: str,
    level: int,
    job: InventionJob,
    context: _PriceContext,
) -> None:
    """Fight one candidate with its stack and record the verdict; log and give up on any failure."""
    try:
        crossing = invention_service.crossing_from_json(job.crossing_json)
        candidate = Skill.model_validate((job.response_json or {})["skill"])
        parents = frozenset(skill_id for skill_id in (job.parent_skill_id, job.second_parent_skill_id) if skill_id)
        chosen = select_stack(
            candidate, context.held, level=level, tier=crossing.difficulty_tier, exclude_ids=context.siblings | parents
        )
        async with _stack_gate():
            worker = asyncio.create_task(asyncio.to_thread(check.check_stack, candidate, chosen, crossing))
            try:
                priced = await asyncio.shield(worker)
            except asyncio.CancelledError:
                # Shield keeps cancellation from abandoning the executor work while the gate is held.
                # Wait for that work before leaving the gate, so another offer never overlaps it.
                with contextlib.suppress(Exception):
                    await asyncio.shield(worker)
                raise
        recorded, cancelled = await _record_cancel_safe(job, priced)
        if recorded is not None:
            context.unpriced.remove(job.id)
    except Exception:
        LOGGER.exception(
            OFFER_STACK_FAILED,
            extra={
                **get_logging_context(),
                "actor": actor,
                "offer_id": job.offer_id,
                "job_id": str(job.id),
                "level": level,
            },
        )
        return
    if recorded:
        LOGGER.info(
            OFFER_STACK_PRICED,
            extra={
                **get_logging_context(),
                "actor": actor,
                "offer_id": job.offer_id,
                "job_id": str(job.id),
                "level": level,
                "cap": armed_cap(level),
                "stack_size": priced.size,
                "stack_code": priced.verdict.code,
                "stack_delta": priced.verdict.delta,
                "stack_unmodeled": priced.verdict.unmodeled,
                "unmodeled_fields": priced.verdict.unmodeled_fields,
                "balance_code": job.balance_code,
            },
        )
    if cancelled:
        raise asyncio.CancelledError


async def _record_cancel_safe(job: InventionJob, priced: check.StackVerdict) -> tuple[bool | None, bool]:
    """Finish the row write before reporting cancellation; return ``(recorded, cancelled)``."""
    writer = asyncio.create_task(_record(job, priced))
    try:
        return await asyncio.shield(writer), False
    except asyncio.CancelledError:
        # The shield protects the transaction from the collection's cancellation.  Wait for
        # the writer to settle so a later disposal cannot race a still-running database write.
        try:
            recorded = await asyncio.shield(writer)
        except BaseException:
            return None, True
        return recorded, True


async def _record(job: InventionJob, priced: check.StackVerdict) -> bool:
    """Write the four columns on a fresh short session; ``False`` when the row was already priced.

    The ``stack_code IS NULL`` guard is the correctness backstop for a repeat
    request that finds a row already priced: it is never overwritten.
    """
    async with db_session.async_session_maker() as session:
        result = await session.execute(
            update(InventionJob)
            .where(col(InventionJob.id) == job.id, col(InventionJob.stack_code).is_(None))
            .values(
                stack_code=priced.verdict.code,
                stack_delta=priced.verdict.delta,
                stack_size=priced.size,
                stack_unmodeled=priced.verdict.unmodeled,
            )
        )
        await session.commit()
    return bool(result.rowcount == 1)
