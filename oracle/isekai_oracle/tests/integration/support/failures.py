"""Forced failures inside a turn's savepointed steps, and the one-line failure they must log.

Shared by the answer suite (RFC 0013 A4) and the lost persona's (RFC 0019 A2):
both steps run inside a savepoint of the close's own transaction with the catch
outside it, and both must log exactly one ERROR line with the same fields.
"""

from __future__ import annotations

import logging
from collections.abc import Awaitable, Callable

import sqlalchemy as sa
from sqlalchemy.ext.asyncio import AsyncSession

from isekai_oracle.core.logging import get_logging_context
from isekai_oracle.tests.helpers.logs import logged_extra_fields, logged_named, logged_number, logged_text

FAILED_FIELDS = {"world", "rotation", "run", "error_type"}
"""The extra fields of a turn step's failure line: ``world_answer_failed``, ``world_lost_failed``."""

UNREADABLE_RECORD = {"v": 1, "floors": "SENTINEL-not-a-mapping", "rites": {}, "bravest": {}}
"""A stored record ``run_record.load`` refuses; its text must never reach a log line."""

AsyncStep = Callable[..., Awaitable[object]]


def raising(*_args: object) -> object:
    """A sync step that fails with a plain Python error."""
    message = "the step failed"
    raise RuntimeError(message)


async def raising_store(*_args: object) -> bool:
    """An async write that fails with a plain Python error."""
    message = "the write failed"
    raise RuntimeError(message)


def poisoned(original: AsyncStep) -> AsyncStep:
    """``original`` after a real Postgres error on its session, which aborts a transaction no savepoint guards.

    ``test_world_turn.py``'s ``_poisoning_insert`` does the same over the hook's view.
    """

    async def poisoned_step(session: AsyncSession, *args: object) -> object:
        await session.execute(sa.text("SELECT 1/0"))
        return await original(session, *args)

    return poisoned_step


def assert_context_spread(record: logging.LogRecord) -> None:
    """The logging context reached ``record``'s extras."""
    assert set(get_logging_context()) <= set(record.__dict__)


def assert_failed_once(
    records: list[logging.LogRecord], *, failed: str, stored: str, world: str, run: str
) -> logging.LogRecord:
    """No ``stored`` line, and exactly one ``failed`` line at ERROR with its traceback, for rotation 1."""
    assert logged_named(records, stored) == []
    [line] = logged_named(records, failed)
    assert line.levelno == logging.ERROR
    assert line.exc_info is not None
    assert logged_extra_fields(line) == FAILED_FIELDS
    assert logged_text(line, "world") == world
    assert logged_number(line, "rotation") == 1
    assert logged_text(line, "run") == run
    assert_context_spread(line)
    return line
