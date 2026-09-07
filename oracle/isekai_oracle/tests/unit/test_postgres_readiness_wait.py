"""Tests for the postgres-ready log-polling helper in tests/conftest.py.

Covers the fix for a startup race: the official postgres image runs a
temporary bootstrap server for init scripts, shuts it down, then starts the
real server -- logging "database system is ready to accept connections"
both times. `docker compose up --wait` can report the container healthy off
the bootstrap server's pg_isready pass, letting a client race the restart
and hit "FATAL: the database system is starting up". Waiting for the log
line's second occurrence waits out that restart deterministically.

Pure unit tests -- no Docker, Postgres, or network involved. The
`DockerComposeExecutor.execute` call is faked to return canned byte outputs
across successive polls.
"""

from unittest.mock import MagicMock

import pytest

from isekai_oracle.tests.conftest import POSTGRES_READY_LOG_LINE, wait_for_postgres_ready

_READY_LINE = POSTGRES_READY_LOG_LINE.encode("utf-8")


def _logs_with_occurrences(count: int) -> bytes:
    """Build fake `docker compose logs` output containing `count` ready lines."""
    lines = [f"postgres_1  | {POSTGRES_READY_LOG_LINE}".encode() for _ in range(count)]
    return b"\n".join(lines) if lines else b"postgres_1  | starting up\n"


def test_wait_for_postgres_ready_waits_for_second_ready_line() -> None:
    """Returns only once the ready line has appeared twice (bootstrap + real server)."""
    docker_compose = MagicMock()
    docker_compose.execute.side_effect = [
        _logs_with_occurrences(0),
        _logs_with_occurrences(1),
        _logs_with_occurrences(2),
    ]

    wait_for_postgres_ready(docker_compose, "postgres", timeout=1.0, pause=0.0)

    assert docker_compose.execute.call_count == 3


def test_wait_for_postgres_ready_raises_if_second_line_never_appears() -> None:
    """Stuck on the bootstrap server forever (only ever 1 occurrence) times out."""
    docker_compose = MagicMock()
    docker_compose.execute.return_value = _logs_with_occurrences(1)

    with pytest.raises(Exception, match="Timeout reached while waiting on service!"):
        wait_for_postgres_ready(docker_compose, "postgres", timeout=0.05, pause=0.01)


def test_wait_for_postgres_ready_passes_service_name_to_logs_command() -> None:
    """The helper builds the `logs <service>` subcommand rather than hardcoding it."""
    docker_compose = MagicMock()
    docker_compose.execute.return_value = _logs_with_occurrences(2)

    wait_for_postgres_ready(docker_compose, "custom_postgres_service", timeout=1.0, pause=0.0)

    assert docker_compose.execute.call_count >= 1
    for call in docker_compose.execute.call_args_list:
        args, _kwargs = call
        assert args[0] == "logs custom_postgres_service"
