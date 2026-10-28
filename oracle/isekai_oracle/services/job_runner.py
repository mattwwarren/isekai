"""Shared lifecycle for detached, persisted invention jobs.

The row-specific services own prompts and terminal columns; this module owns
the lifecycle that must not drift between them: claiming, redriving, detached
sessions, draining background tasks, and terminal compare-and-swap logging.
"""

from __future__ import annotations

import asyncio
import contextlib
import dataclasses
import logging
from collections.abc import Callable, Coroutine
from typing import Any, Protocol, cast
from uuid import UUID

from sqlalchemy import ColumnElement, update
from sqlalchemy.ext.asyncio import AsyncSession
from sqlmodel import SQLModel

from isekai_oracle.core.logging import get_logging_context
from isekai_oracle.db import session as db_session
from isekai_oracle.invention.client import ModelClient
from isekai_oracle.models.activity_log import ActivityLog
from isekai_oracle.models.invention_job import UNFINISHED_STATUSES, JobStatus


class JobRow(Protocol):
    status: JobStatus


class Terminal(Protocol):
    job_id: UUID
    status: JobStatus
    attempts: int
    error: str | None
    response_json: dict[str, Any] | None


Work = Callable[[AsyncSession, UUID, ModelClient | None], Coroutine[Any, Any, None]]
RunJob = Callable[[UUID, ModelClient | None], Coroutine[Any, Any, None]]
Schedule = Callable[[UUID, ModelClient | None], None]


async def drain_tasks(tasks: set[asyncio.Task[None]]) -> None:
    """Wait until ``tasks`` holds nothing unfinished, forgetting each finished task as it is seen.

    ``gather`` over only-finished tasks completes eagerly and awaiting it never yields, so a
    finished task whose ``discard`` done-callback has not run yet (or never will) would
    otherwise spin this loop forever without letting that callback run. Pruning in place keeps
    the set the done-callbacks are bound to.
    """
    while tasks:
        finished = {task for task in tasks if task.done()}
        if finished:
            await asyncio.gather(*tuple(finished), return_exceptions=True)
            tasks.difference_update(finished)
        if tasks:
            await asyncio.gather(*tuple(tasks), return_exceptions=True)


class BackgroundJobs:
    """Keep one service's detached tasks alive until completion or shutdown."""

    def __init__(self) -> None:
        self._tasks: set[asyncio.Task[None]] = set()

    def schedule(self, run: RunJob, job_id: UUID, model_client: ModelClient | None = None) -> None:
        task: asyncio.Task[None] = asyncio.create_task(run(job_id, model_client))
        self._tasks.add(task)
        task.add_done_callback(self._tasks.discard)

    async def drain(self) -> None:
        await drain_tasks(self._tasks)


@dataclasses.dataclass(frozen=True, slots=True)
class FinishConfig:
    terminal_events: dict[JobStatus, str]
    claim_lost_event: str
    logger: logging.Logger
    audit: ActivityLog | None = None
    """Committed with the terminal write, and only if the claim landed, so a lost claim writes neither."""


async def run_detached(
    job_id: UUID,
    model_client: ModelClient | None,
    work: Work,
    logger: logging.Logger,
    crashed_event: str,
) -> None:
    """Run one job in its own session and record any uncaught detached failure."""
    async with db_session.async_session_maker() as session:
        try:
            await work(session, job_id, model_client)
        except Exception:
            logger.exception(crashed_event, extra={**get_logging_context(), "job_id": str(job_id)})
            with contextlib.suppress(Exception):
                await session.rollback()


async def claim_job[JobRowT: SQLModel](session: AsyncSession, model: type[JobRowT], job_id: UUID) -> JobRowT | None:
    """Claim a queued row under a lock and commit the running state."""
    job = cast(JobRow | None, await session.get(model, job_id, with_for_update=True))
    if job is None or job.status != JobStatus.QUEUED:
        return None
    job.status = JobStatus.RUNNING
    await session.commit()
    return cast(JobRowT, job)


async def redrive_unfinished(
    session: AsyncSession,
    model: type[SQLModel],
    schedule: Schedule,
    model_client: ModelClient | None = None,
    *,
    where: ColumnElement[bool] | None = None,
) -> int:
    """Reset queued/running rows and schedule them through the owning service.

    ``where`` narrows the rows that are reset and nothing else: it is how a
    table with a ``kind`` leaves the rows this build cannot decode to a newer
    worker, untouched and unscheduled, instead of resetting and crashing on them.
    """
    status = model.status  # type: ignore[attr-defined]
    identifier = model.id  # type: ignore[attr-defined]
    statement = update(model).where(status.in_(sorted(UNFINISHED_STATUSES)))
    if where is not None:
        statement = statement.where(where)
    result = await session.execute(statement.values(status=JobStatus.QUEUED).returning(identifier))
    job_ids = list(result.scalars().all())
    await session.commit()
    for job_id in job_ids:
        schedule(job_id, model_client)
    return len(job_ids)


async def finish(
    session: AsyncSession,
    model: type[SQLModel],
    terminal: object,
    context: dict[str, Any],
    config: FinishConfig,
) -> bool:
    """CAS a running row to its terminal state, with ``config.audit`` if any, and emit the shared lifecycle log."""
    status = model.status  # type: ignore[attr-defined]
    identifier = model.id  # type: ignore[attr-defined]
    excluded = {"job_id", "status", "attempts", "error", "response_json"}
    values = {
        field.name: getattr(terminal, field.name)
        for field in dataclasses.fields(terminal)  # type: ignore[arg-type]
        if field.name not in excluded
    }
    terminal_fields = cast(Terminal, terminal)
    terminal_id = terminal_fields.job_id
    terminal_status = terminal_fields.status
    terminal_error = terminal_fields.error
    terminal_attempts = terminal_fields.attempts
    terminal_response = terminal_fields.response_json
    result = await session.execute(
        update(model)
        .where(identifier == terminal_id, status == JobStatus.RUNNING)
        .values(
            status=terminal_status,
            error=terminal_error,
            attempts=terminal_attempts,
            response_json=terminal_response,
            **values,
        )
    )
    if config.audit is not None and result.rowcount == 1:
        session.add(config.audit)
    await session.commit()
    if result.rowcount != 1:
        config.logger.warning(config.claim_lost_event, extra=context)
        return False
    config.logger.info(config.terminal_events[terminal_status], extra=context)
    return True
