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
