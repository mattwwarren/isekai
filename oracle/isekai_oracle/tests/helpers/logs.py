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

_STANDARD_RECORD_FIELDS = set(logging.LogRecord("", 0, "", 0, "", None, None).__dict__) | {"message"}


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
