"""Capture what one logger emitted, without depending on root-handler config.

``caplog`` asserts against whatever reaches the root logger, which makes it a
test of the logging configuration as much as of the code under test. These
tests care only that a particular module logged a particular event, so the
handler is attached to that module's logger directly.
"""

from __future__ import annotations

import logging
from collections.abc import Iterator
from contextlib import contextmanager
from typing import Any

from isekai_oracle.core.logging import get_logging_context
from isekai_oracle.models.generation_job import GenerationJobKind
from isekai_oracle.models.invention_job import JobStatus

# ``asctime`` is a formatter's artefact, set on the record only once a handler formats it.
_STANDARD_RECORD_FIELDS = set(logging.LogRecord("", 0, "", 0, "", None, None).__dict__) | {"message", "asctime"}

JOB_CONTEXT_FIELDS = {"job_id", "kind", "world", "floor", "rotation", "subject", "attempts"}
"""Every ``generation_job_*`` event's own fields (``generation_job_service._context``), the request context aside."""

FALLBACK_FIELDS = JOB_CONTEXT_FIELDS | {"reason", "status"}
"""A ``<kind>_job_fallback`` event's own fields: the job context, why, and how the job ended."""


class _Recorder(logging.Handler):
    def __init__(self) -> None:
        super().__init__()
        self.records: list[logging.LogRecord] = []

    def emit(self, record: logging.LogRecord) -> None:
        self.records.append(record)


@contextmanager
def capture_logs(logger: logging.Logger, level: int = logging.WARNING) -> Iterator[list[logging.LogRecord]]:
    handler = _Recorder()
    handler.setLevel(level)
    previous = logger.level
    logger.addHandler(handler)
    logger.setLevel(level)
    try:
        yield handler.records
    finally:
        logger.removeHandler(handler)
        logger.setLevel(previous)


def logged_events(records: list[logging.LogRecord]) -> set[str]:
    return {record.getMessage() for record in records}


def logged_named(records: list[logging.LogRecord], event: str) -> list[logging.LogRecord]:
    """Every captured record whose message is ``event``, in the order they were logged."""
    return [record for record in records if record.getMessage() == event]


def logged_extra_fields(record: logging.LogRecord) -> set[str]:
    """The ``extra`` a call site passed, minus the request context every log line carries."""
    return set(record.__dict__) - _STANDARD_RECORD_FIELDS - set(get_logging_context())


def extra_log_fields(record: logging.LogRecord) -> set[str]:
    """Every ``extra`` key a log line carried, ``get_logging_context()``'s included.

    For asserting a line's field set exactly. ``logged_extra_fields``, above,
    is the variant that also drops the context keys.
    """
    return set(record.__dict__) - _STANDARD_RECORD_FIELDS


def logged_text(record: logging.LogRecord, field: str) -> str:
    """One string ``extra`` field off a record.

    ``LogRecord`` carries ``extra`` as untyped instance attributes, so these
    two accessors are the single place that dynamism is admitted -- and each
    one checks the type it promises rather than asserting on ``Any``.
    """
    value = record.__dict__[field]
    assert isinstance(value, str), f"log field {field!r} is {type(value).__name__}, not a string"
    return value


def logged_number(record: logging.LogRecord, field: str) -> float:
    """One numeric ``extra`` field off a record."""
    value = record.__dict__[field]
    assert isinstance(value, int | float), f"log field {field!r} is {type(value).__name__}, not a number"
    return float(value)


def assert_job_fallback(
    records: list[logging.LogRecord],
    status: JobStatus,
    reason: str | None = None,
    kind: GenerationJobKind = GenerationJobKind.PERSONA,
) -> None:
    """``<kind>_job_fallback`` was logged once at WARNING, with exactly the job context plus ``reason`` and ``status``.

    The request context is checked as present rather than subtracted away
    unseen: every ``generation_job_service`` event spreads it.
    """
    [fallback] = logged_named(records, f"{kind.value}_job_fallback")
    assert fallback.levelno == logging.WARNING
    assert logged_extra_fields(fallback) == FALLBACK_FIELDS
    assert set(get_logging_context()) <= set(fallback.__dict__)
    assert logged_text(fallback, "status") == status.value
    assert logged_text(fallback, "kind") == kind.value
    if reason is not None:
        assert logged_text(fallback, "reason") == reason


def logged_list(record: logging.LogRecord, field: str) -> list[Any]:
    """One list-valued ``extra`` field off a record.

    Unlike ``logged_text``/``logged_number``, the element type is the caller's
    to know -- a dropped-skills row and a grant list carry different shapes --
    so this stops at "it's a list" and leaves indexing untyped, the same
    dynamism the module docstring already admits for ``extra``.
    """
    value = record.__dict__[field]
    assert isinstance(value, list), f"log field {field!r} is {type(value).__name__}, not a list"
    return value


def logged_mapping(record: logging.LogRecord, field: str) -> dict[str, Any]:
    """One dict-valued ``extra`` field off a record, ``logged_list``'s sibling for a mapping."""
    value = record.__dict__[field]
    assert isinstance(value, dict), f"log field {field!r} is {type(value).__name__}, not a dict"
    return value
