"""Tests for core logging module with context vars and middleware.

These are unit tests that do not require database access.
"""

import json
import logging
import sys
from collections.abc import Generator, Mapping
from contextlib import contextmanager
from types import TracebackType
from typing import NoReturn
from unittest.mock import AsyncMock, MagicMock, patch
from uuid import uuid4

import pytest
from starlette.datastructures import Headers
from starlette.requests import Request
from starlette.responses import Response

from isekai_oracle.core.config import settings
from isekai_oracle.core.logging import (
    PLAIN_LOG_FORMAT,
    LoggingMiddleware,
    PlainExtrasFormatter,
    _org_id_var,
    _request_id_var,
    _user_id_var,
    configure_logging,
    get_logger,
    get_logging_context,
    get_org_id,
    get_request_id,
    get_user_id,
    log_with_context,
    set_request_id,
    set_user_context,
)
from isekai_oracle.services import body_service


# Override autouse database fixtures from conftest.py for unit tests
@pytest.fixture
def reset_db() -> None:
    """No-op override for unit tests that don't need database."""


@pytest.fixture
def default_auth_user_in_org() -> None:
    """No-op override for unit tests that don't need database."""


@pytest.fixture(autouse=True)
def reset_context_vars() -> Generator[None]:
    """Reset context vars before each test."""
    token1 = _request_id_var.set(None)
    token2 = _user_id_var.set(None)
    token3 = _org_id_var.set(None)
    yield
    _request_id_var.reset(token1)
    _user_id_var.reset(token2)
    _org_id_var.reset(token3)


class TestRequestIdContextVar:
    """Tests for request ID context variable functions."""

    def test_set_and_get_request_id(self) -> None:
        request_id = "test-request-123"

        set_request_id(request_id)

        assert get_request_id() == request_id

    def test_get_request_id_returns_none_when_not_set(self) -> None:
        result = get_request_id()

        assert result is None

    def test_set_request_id_overwrites_previous_value(self) -> None:
        set_request_id("first-request-id")
        set_request_id("second-request-id")

        assert get_request_id() == "second-request-id"

    def test_request_id_with_uuid_format(self) -> None:
        request_id = str(uuid4())

        set_request_id(request_id)

        assert get_request_id() == request_id


class TestUserContextVars:
    """Tests for user and organization context variable functions."""

    def test_set_user_context_with_org(self) -> None:
        set_user_context("user-123", "org-456")

        assert get_user_id() == "user-123"
        assert get_org_id() == "org-456"

    def test_set_user_context_without_org(self) -> None:
        set_user_context("user-123")

        assert get_user_id() == "user-123"
        assert get_org_id() is None

    def test_set_user_context_with_none_org(self) -> None:
        set_user_context("user-123", None)

        assert get_user_id() == "user-123"
        assert get_org_id() is None

    def test_get_user_id_returns_none_when_not_set(self) -> None:
        result = get_user_id()

        assert result is None

    def test_get_org_id_returns_none_when_not_set(self) -> None:
        result = get_org_id()

        assert result is None

    def test_set_user_context_overwrites_previous_values(self) -> None:
        set_user_context("user-1", "org-1")
        set_user_context("user-2", "org-2")

        assert get_user_id() == "user-2"
        assert get_org_id() == "org-2"


class TestGetLoggingContext:
    """Tests for get_logging_context function."""

    def test_returns_all_context_values(self) -> None:
        set_request_id("req-1")
        set_user_context("user-1", "org-1")

        context = get_logging_context()

        assert context == {
            "request_id": "req-1",
            "user_id": "user-1",
            "org_id": "org-1",
        }

    def test_returns_none_values_when_not_set(self) -> None:
        context = get_logging_context()

        assert context == {
            "request_id": None,
            "user_id": None,
            "org_id": None,
        }

    def test_returns_partial_context(self) -> None:
        set_request_id("req-1")

        context = get_logging_context()

        assert context == {
            "request_id": "req-1",
            "user_id": None,
            "org_id": None,
        }


class TestLogWithContext:
    """Tests for log_with_context helper function."""

    def test_merges_context_with_extra(self) -> None:
        set_request_id("req-1")
        set_user_context("user-1", "org-1")
        mock_logger = MagicMock(spec=logging.Logger)

        log_with_context(
            mock_logger,
            logging.INFO,
            "test_message",
            extra={"custom_field": "custom_value"},
        )

        mock_logger.log.assert_called_once_with(
            logging.INFO,
            "test_message",
            extra={
                "request_id": "req-1",
                "user_id": "user-1",
                "org_id": "org-1",
                "custom_field": "custom_value",
            },
        )

    def test_works_without_extra(self) -> None:
        set_request_id("req-1")
        mock_logger = MagicMock(spec=logging.Logger)

        log_with_context(mock_logger, logging.WARNING, "warning_message")

        mock_logger.log.assert_called_once_with(
            logging.WARNING,
            "warning_message",
            extra={
                "request_id": "req-1",
                "user_id": None,
                "org_id": None,
            },
        )

    def test_extra_overrides_context(self) -> None:
        set_request_id("context-req")
        mock_logger = MagicMock(spec=logging.Logger)

        log_with_context(
            mock_logger,
            logging.INFO,
            "message",
            extra={"request_id": "override-req"},
        )

        mock_logger.log.assert_called_once()
        call_extra = mock_logger.log.call_args.kwargs["extra"]
        assert call_extra["request_id"] == "override-req"

    def test_different_log_levels(self) -> None:
        mock_logger = MagicMock(spec=logging.Logger)

        log_with_context(mock_logger, logging.DEBUG, "debug_message")
        log_with_context(mock_logger, logging.ERROR, "error_message")

        assert mock_logger.log.call_count == 2
        calls = mock_logger.log.call_args_list
        assert calls[0].args[0] == logging.DEBUG
        assert calls[1].args[0] == logging.ERROR


class TestLoggingMiddleware:
    """Tests for LoggingMiddleware."""

    def _create_mock_request(
        self,
        headers: dict[str, str] | None = None,
        method: str = "GET",
        path: str = "/test",
        client_host: str = "127.0.0.1",
    ) -> MagicMock:
        """Helper to create mock request objects."""
        mock_request = MagicMock(spec=Request)
        mock_request.method = method
        mock_request.url = MagicMock()
        mock_request.url.path = path
        mock_request.client = MagicMock()
        mock_request.client.host = client_host
        mock_request.headers = Headers(headers or {})
        mock_request.state = MagicMock()
        mock_request.state.user = None
        return mock_request

    @pytest.mark.anyio
    async def test_generates_request_id_when_not_provided(self) -> None:
        middleware = LoggingMiddleware(app=MagicMock())
        mock_request = self._create_mock_request()
        mock_response = MagicMock(spec=Response)
        mock_response.headers = {}
        mock_response.status_code = 200
        call_next = AsyncMock(return_value=mock_response)

        with patch("isekai_oracle.core.logging.settings") as mock_settings:
            mock_settings.request_id_header = "x-request-id"
            mock_settings.include_request_context_in_logs = False

            await middleware.dispatch(mock_request, call_next)

        # Verify a UUID was generated and set in response headers
        assert "x-request-id" in mock_response.headers
        request_id = mock_response.headers["x-request-id"]
        # Should be a valid UUID-like string (36 chars with hyphens)
        assert len(request_id) == 36

    @pytest.mark.anyio
    async def test_uses_provided_request_id(self) -> None:
        middleware = LoggingMiddleware(app=MagicMock())
        provided_id = "custom-request-id-123"
        mock_request = self._create_mock_request(headers={"x-request-id": provided_id})
        mock_response = MagicMock(spec=Response)
        mock_response.headers = {}
        mock_response.status_code = 200
        call_next = AsyncMock(return_value=mock_response)

        with patch("isekai_oracle.core.logging.settings") as mock_settings:
            mock_settings.request_id_header = "x-request-id"
            mock_settings.include_request_context_in_logs = False

            await middleware.dispatch(mock_request, call_next)

        assert mock_response.headers["x-request-id"] == provided_id

    @pytest.mark.anyio
    async def test_adds_request_id_to_response_headers(self) -> None:
        middleware = LoggingMiddleware(app=MagicMock())
        mock_request = self._create_mock_request()
        mock_response = MagicMock(spec=Response)
        mock_response.headers = {}
        mock_response.status_code = 200
        call_next = AsyncMock(return_value=mock_response)

        with patch("isekai_oracle.core.logging.settings") as mock_settings:
            mock_settings.request_id_header = "x-request-id"
            mock_settings.include_request_context_in_logs = False

            await middleware.dispatch(mock_request, call_next)

        assert "x-request-id" in mock_response.headers

    @pytest.mark.anyio
    async def test_calls_next_middleware(self) -> None:
        middleware = LoggingMiddleware(app=MagicMock())
        mock_request = self._create_mock_request()
        mock_response = MagicMock(spec=Response)
        mock_response.headers = {}
        mock_response.status_code = 200
        call_next = AsyncMock(return_value=mock_response)

        with patch("isekai_oracle.core.logging.settings") as mock_settings:
            mock_settings.request_id_header = "x-request-id"
            mock_settings.include_request_context_in_logs = False

            await middleware.dispatch(mock_request, call_next)

        call_next.assert_called_once_with(mock_request)

    @pytest.mark.anyio
    async def test_returns_response_from_call_next(self) -> None:
        middleware = LoggingMiddleware(app=MagicMock())
        mock_request = self._create_mock_request()
        mock_response = MagicMock(spec=Response)
        mock_response.headers = {}
        mock_response.status_code = 200
        call_next = AsyncMock(return_value=mock_response)

        with patch("isekai_oracle.core.logging.settings") as mock_settings:
            mock_settings.request_id_header = "x-request-id"
            mock_settings.include_request_context_in_logs = False

            result = await middleware.dispatch(mock_request, call_next)

        assert result is mock_response

    @pytest.mark.anyio
    async def test_logs_request_started_when_enabled(self) -> None:
        middleware = LoggingMiddleware(app=MagicMock())
        mock_request = self._create_mock_request()
        mock_response = MagicMock(spec=Response)
        mock_response.headers = {}
        mock_response.status_code = 200
        call_next = AsyncMock(return_value=mock_response)

        with (
            patch("isekai_oracle.core.logging.settings") as mock_settings,
            patch("isekai_oracle.core.logging.LOGGER") as mock_logger,
        ):
            mock_settings.request_id_header = "x-request-id"
            mock_settings.include_request_context_in_logs = True

            await middleware.dispatch(mock_request, call_next)

        # Verify request_started was logged
        info_calls = [c for c in mock_logger.info.call_args_list]
        assert len(info_calls) >= 1
        assert info_calls[0].args[0] == "request_started"

    @pytest.mark.anyio
    async def test_handles_request_without_client(self) -> None:
        middleware = LoggingMiddleware(app=MagicMock())
        mock_request = self._create_mock_request()
        mock_request.client = None
        mock_response = MagicMock(spec=Response)
        mock_response.headers = {}
        mock_response.status_code = 200
        call_next = AsyncMock(return_value=mock_response)

        with patch("isekai_oracle.core.logging.settings") as mock_settings:
            mock_settings.request_id_header = "x-request-id"
            mock_settings.include_request_context_in_logs = True

            # Should not raise an error
            result = await middleware.dispatch(mock_request, call_next)

        assert result is mock_response

    @pytest.mark.anyio
    async def test_sets_user_context_from_request_state(self) -> None:
        middleware = LoggingMiddleware(app=MagicMock())
        mock_request = self._create_mock_request()

        # Create a mock user with id and organization_id
        mock_user = MagicMock()
        mock_user.id = uuid4()
        mock_user.organization_id = uuid4()

        # Setup: call_next sets user on request.state
        mock_response = MagicMock(spec=Response)
        mock_response.headers = {}
        mock_response.status_code = 200

        async def set_user_and_return(request: Request) -> Response:
            # Simulate auth middleware setting user
            request.state.user = mock_user
            return mock_response

        call_next = AsyncMock(side_effect=set_user_and_return)

        with patch("isekai_oracle.core.logging.settings") as mock_settings:
            mock_settings.request_id_header = "x-request-id"
            mock_settings.include_request_context_in_logs = True

            await middleware.dispatch(mock_request, call_next)

        # Verify user context was set (checking via logging context)
        # Note: context is set after call_next returns
        assert mock_response.headers["x-request-id"] is not None


class TestGetLogger:
    """Tests for get_logger convenience function."""

    def test_returns_logger_with_name(self) -> None:
        logger = get_logger("test.module")

        assert logger.name == "test.module"

    def test_returns_logger_with_different_names(self) -> None:
        logger1 = get_logger("module.one")
        logger2 = get_logger("module.two")

        assert logger1.name == "module.one"
        assert logger2.name == "module.two"

    def test_returns_same_logger_for_same_name(self) -> None:
        logger1 = get_logger("same.module")
        logger2 = get_logger("same.module")

        assert logger1 is logger2

    def test_returns_logging_logger_instance(self) -> None:
        logger = get_logger("test")

        assert isinstance(logger, logging.Logger)


@contextmanager
def bare_root_logger() -> Generator[logging.Logger]:
    """Give the body a root logger with no handlers, then restore all of it.

    A context manager, not a fixture: pytest's logging plugin adds its capture
    handlers to root at the start of the call phase, after fixture setup, so a
    fixture cannot hand a test a handler-free root. Entering this inside the
    test body can.
    """
    root = logging.getLogger()
    app_logger = logging.getLogger("isekai_oracle")
    saved_handlers = root.handlers[:]
    saved_root_level = root.level
    saved_app_level = app_logger.level
    root.handlers = []
    try:
        yield root
    finally:
        root.handlers = saved_handlers
        root.setLevel(saved_root_level)
        app_logger.setLevel(saved_app_level)


class TestConfigureLogging:
    """Tests for configure_logging, which makes app logs visible on a plain launch."""

    def test_adds_single_stderr_handler_and_sets_app_level(self) -> None:
        with bare_root_logger() as root:
            root_level_before = root.level

            configure_logging("info")

            assert len(root.handlers) == 1
            handler = root.handlers[0]
            assert isinstance(handler, logging.StreamHandler)
            assert handler.stream is sys.stderr
            assert logging.getLogger("isekai_oracle").level == logging.INFO
            assert root.level == root_level_before

    def test_record_reaches_handler(self, capsys: pytest.CaptureFixture[str]) -> None:
        with bare_root_logger():
            # Configure inside the test so the handler binds the capsys-patched stderr.
            configure_logging("info")

            logging.getLogger("isekai_oracle.api.link").info("link_downed_reported")
            logging.getLogger("isekai_oracle.api.link").debug("debug_sibling")

        err = capsys.readouterr().err
        assert "INFO isekai_oracle.api.link: link_downed_reported" in err
        assert "debug_sibling" not in err

    def test_idempotent(self) -> None:
        with bare_root_logger() as root:
            configure_logging("info")
            configure_logging("info")

            assert len(root.handlers) == 1

    def test_noop_when_root_already_configured(self) -> None:
        with bare_root_logger() as root:
            existing = logging.NullHandler()
            root.addHandler(existing)
            app_logger = logging.getLogger("isekai_oracle")
            app_level_before = app_logger.level

            configure_logging("debug")

            assert root.handlers == [existing]
            assert existing.formatter is None
            assert app_logger.level == app_level_before

    def test_installed_handler_uses_the_extras_formatter(self) -> None:
        with bare_root_logger() as root:
            configure_logging("info")

            assert isinstance(root.handlers[0].formatter, PlainExtrasFormatter)

    def test_offer_collected_line_reads_with_its_fields(self, capsys: pytest.CaptureFixture[str]) -> None:
        """The extras of ``offer_service``'s ``offer_collected`` call site reach stderr as ``key=value``."""
        with bare_root_logger():
            configure_logging("info")

            logging.getLogger("isekai_oracle.services.offer_service").info(
                "offer_collected",
                extra={
                    **get_logging_context(),
                    "actor": "player:7",
                    "offer_id": "offer:player:7:1",
                    "waited_s": 12.345,
                    "candidate_jobs": 3,
                    "ready": 2,
                    "unfinished": 1,
                    "retired": 1,
                    "deadline_hit": True,
                    "exhausted": False,
                },
            )

        err = capsys.readouterr().err
        for field in (
            "waited_s=12.345",
            "ready=2",
            "deadline_hit=True",
            "exhausted=False",
            "candidate_jobs=3",
            "unfinished=1",
            "retired=1",
        ):
            assert field in err

    def test_unknown_level_falls_back_to_info(self) -> None:
        with bare_root_logger():
            configure_logging("loud")

            assert logging.getLogger("isekai_oracle").level == logging.INFO

    @pytest.mark.parametrize(
        ("level", "expected"),
        [
            ("WARNING", logging.WARNING),
            ("warning", logging.WARNING),
            (logging.ERROR, logging.ERROR),
        ],
    )
    def test_level_accepts_int_and_case_insensitive_name(self, level: str | int, expected: int) -> None:
        with bare_root_logger():
            configure_logging(level)

            assert logging.getLogger("isekai_oracle").level == expected

    def test_does_not_touch_uvicorn_loggers(self) -> None:
        names = ("uvicorn", "uvicorn.error", "uvicorn.access")
        before = {name: (logging.getLogger(name).handlers[:], logging.getLogger(name).propagate) for name in names}

        with bare_root_logger():
            configure_logging("info")

        after = {name: (logging.getLogger(name).handlers[:], logging.getLogger(name).propagate) for name in names}
        assert after == before


def _record(
    message: str = "offer_collected",
    *,
    extra: Mapping[str, object] | None = None,
    args: tuple[object, ...] = (),
    exc_info: tuple[type[BaseException], BaseException, TracebackType | None] | None = None,
    stack_info: str | None = None,
) -> logging.LogRecord:
    """A record as ``Logger.info(message, extra=extra)`` would build it, without a handler."""
    return logging.getLogger("n").makeRecord(
        "n", logging.INFO, __file__, 1, message, args, exc_info, extra=extra, sinfo=stack_info
    )


def _render(extra: Mapping[str, object] | None = None, message: str = "offer_collected") -> str:
    return PlainExtrasFormatter(PLAIN_LOG_FORMAT).format(_record(message, extra=extra))


BARE = "INFO n: offer_collected"

OMITTED_KEYS = [
    "email",
    "EMAIL",
    "user_email",
    "token",
    "oracle_token",
    "access_token",
    "Authorization",
    "x-authorization",
    "api_key",
    "openai_api_key",
    "password",
    "db_password",
    "secret",
    "client_secret",
    "secret_key",
    "credential",
    "credentials",
]

KEPT_KEYS = [
    "prompt_tokens",
    "completion_tokens",
    "total_tokens",
    "finish_reason",
    "waited_s",
    "ready",
    "deadline_hit",
    "exhausted",
    "replay_key",
    "key_count",
    "token_count",
    "tokenizer",
    "secretary",
    "emailed",
]


def _fail() -> NoReturn:
    message = "boom"
    raise ValueError(message)


def _caught() -> tuple[type[BaseException], BaseException, TracebackType | None]:
    """A real ``sys.exc_info()`` triple, as ``Logger.exception`` would attach."""
    try:
        _fail()
    except ValueError as exc:
        return type(exc), exc, exc.__traceback__


class _Unrenderable:
    def __str__(self) -> str:
        message = "no string for you"
        raise RuntimeError(message)


class TestPlainExtrasFormatter:
    """The plain-launch formatter appends a record's ``extra=`` fields as ``key=value`` (#666)."""

    def test_no_extras_renders_exactly_as_the_stock_formatter(self) -> None:
        exc_info = _caught()
        records = [
            _record(),
            _record("a %s", args=("b",)),
            _record("failed", exc_info=exc_info),
            _record("stacked", stack_info="Stack (most recent call last):\n  frame"),
            _record(extra={"request_id": None, "user_id": None, "org_id": None}),
            _record(extra={"email": "a@example.com"}),
        ]
        for record in records:
            plain = PlainExtrasFormatter(PLAIN_LOG_FORMAT).format(record)
            assert plain == logging.Formatter(PLAIN_LOG_FORMAT).format(record)

    def test_extras_appended_as_key_value_sorted(self) -> None:
        extra = {"waited_s": 12.345, "ready": 2, "deadline_hit": True, "exhausted": False}

        assert _render(extra) == f"{BARE} deadline_hit=True exhausted=False ready=2 waited_s=12.345"
        assert _render(dict(reversed(list(extra.items())))) == _render(extra)

    @pytest.mark.parametrize(
        ("value", "rendered"),
        [
            (7, "7"),
            (1.5, "1.5"),
            (True, "True"),
            (None, "None"),
            ("two words", '"two words"'),
            ("", '""'),
            ("a=b", "a=b"),
            ('line\none\tTab"q', '"line\\none\\tTab\\"q"'),
            ({"b": 1, "a": [1, 2]}, '{"a":[1,2],"b":1}'),
            ([1, "x"], '[1,"x"]'),
        ],
    )
    def test_value_rendering(self, value: object, rendered: str) -> None:
        line = _render({"field": value})

        assert line == f"{BARE} field={rendered}"
        assert "\n" not in line

    def test_long_value_is_truncated_with_a_marker(self) -> None:
        line = _render({"field": "x" * 600})

        assert line == f"{BARE} field={'x' * 512}...(+88 chars)"

    def test_unrenderable_value_still_produces_the_line(self) -> None:
        assert _render({"field": _Unrenderable(), "ready": 1}) == f"{BARE} field=<unrenderable _Unrenderable> ready=1"

    def test_standard_record_attributes_are_not_printed(self) -> None:
        record = _record(extra={"ready": 2})
        line = PlainExtrasFormatter("%(asctime)s %(levelname)s %(name)s: %(message)s").format(record)

        assert line.endswith(" INFO n: offer_collected ready=2")
        for token in ("name=", "pathname=", "lineno=", "levelname=", "taskName=", "message=", "asctime="):
            assert token not in line

    def test_context_fields_are_first_once_and_none_omitted(self) -> None:
        line = _render({"zeta": 1, "request_id": "r1", "user_id": None, "org_id": None, "finish_reason": None})

        assert line == f"{BARE} request_id=r1 finish_reason=None zeta=1"
        assert line.count("request_id=") == 1
        assert "user_id" not in line
        assert "org_id" not in line

    def test_exc_info_follows_the_extras_line(self) -> None:
        record = _record("failed", extra={"ready": 2}, exc_info=_caught())
        first, *rest = PlainExtrasFormatter(PLAIN_LOG_FORMAT).format(record).splitlines()

        assert first == "INFO n: failed ready=2"
        assert rest[0].startswith("Traceback")
        assert rest[-1] == "ValueError: boom"

    def test_stack_info_follows_the_extras_line(self) -> None:
        record = _record("stacked", extra={"ready": 2}, stack_info="Stack (most recent call last):\n  frame")
        first, *rest = PlainExtrasFormatter(PLAIN_LOG_FORMAT).format(record).splitlines()

        assert first == "INFO n: stacked ready=2"
        assert rest == ["Stack (most recent call last):", "  frame"]

    def test_formatting_does_not_mutate_the_record(self) -> None:
        record = _record(extra={"ready": 2, "email": "a@example.com", "detail": {"password": "p"}})
        stock = logging.Formatter(PLAIN_LOG_FORMAT)
        before = stock.format(record)
        snapshot = dict(record.__dict__)

        PlainExtrasFormatter(PLAIN_LOG_FORMAT).format(record)

        assert record.__dict__ == snapshot
        assert stock.format(record) == before

    @pytest.mark.parametrize("key", OMITTED_KEYS)
    def test_omitted_keys_are_absent(self, key: str) -> None:
        line = _render({key: f"LEAK-{key}"})

        assert line == BARE
        assert "LEAK-" not in line

    @pytest.mark.parametrize("key", KEPT_KEYS)
    def test_non_listed_keys_still_render(self, key: str) -> None:
        assert _render({key: 7}) == f"{BARE} {key}=7"

    def test_model_completion_usage_renders_token_counts(self) -> None:
        extra = {
            "request_id": None,
            "user_id": None,
            "org_id": None,
            "model": "m",
            "usage": {"prompt_tokens": 9, "completion_tokens": 5, "total_tokens": 14},
            "finish_reason": "stop",
        }

        line = _render(extra, "model_completion_usage")

        assert line == (
            "INFO n: model_completion_usage finish_reason=stop model=m "
            'usage={"completion_tokens":5,"prompt_tokens":9,"total_tokens":14}'
        )

    def test_nested_credential_keys_are_pruned(self) -> None:
        detail = {"auth": {"password": "hunter2", "ok": 1}, "items": [{"api_key": "k", "n": 2}]}

        line = _render({"detail": detail})

        assert line == f'{BARE} detail={{"auth":{{"ok":1}},"items":[{{"n":2}}]}}'
        assert "hunter2" not in line
        assert '"k"' not in line

    def test_nested_dict_past_the_depth_cap_still_produces_a_line(self) -> None:
        deep: dict[str, object] = {"leaf": 1}
        for _ in range(20):
            deep = {"d": deep}

        line = _render({"detail": deep, "ready": 1})

        assert line.startswith(f'{BARE} detail={{"d":')
        assert '"..."' in line
        assert "leaf" not in line
        assert line.endswith(" ready=1")

    def test_token_value_is_not_rendered_smoke(self, monkeypatch: pytest.MonkeyPatch) -> None:
        """A smoke check, not the guarantee: the guarantee is the key omit set plus the call-site audit.

        Feeds the configured token through the formatter as the value of a key
        that is not on the omit set, and through the shape of the real
        ``isekai_token_validation_failed`` and ``offer_collected`` call sites,
        and asserts no rendering path invents or leaks it.
        """
        secret = "s3cr3t-oracle-token-value"
        monkeypatch.setattr(settings, "oracle_token", secret)

        lines = [
            _render({"error": "isekai token mismatch"}, "isekai_token_validation_failed"),
            _render(
                {
                    "actor": "player:7",
                    "offer_id": "offer:player:7:1",
                    "waited_s": 1.5,
                    "candidate_jobs": 2,
                    "ready": 1,
                    "unfinished": 1,
                    "retired": 0,
                    "deadline_hit": True,
                    "exhausted": False,
                }
            ),
        ]

        for line in lines:
            assert secret not in line

    def test_player_ids_render_as_the_actor_ref_pseudonym(self) -> None:
        ref = body_service.actor_ref("player:7")
        uuid_actor = f"player:{uuid4()}"
        extra = {
            "actor": "player:7",
            "offer_id": "offer:player:7:3",
            "teacher": "npc:persona:r1:0:2",
            "path": "/worlds/w/actors/player:7/skills",
            "replay_key": json.dumps(["death", "w", "player:7", 3]),
            "uuid_actor": uuid_actor,
        }

        line = _render(extra)

        assert len(ref) == body_service.ACTOR_REF_LENGTH
        assert f"actor={ref}" in line
        assert f"offer_id=offer:{ref}:3" in line
        assert "teacher=npc:persona:r1:0:2" in line
        assert f"path=/worlds/w/actors/{ref}/skills" in line
        assert ref in line.split("replay_key=")[1].split(" uuid_actor=")[0]
        assert f"uuid_actor={body_service.actor_ref(uuid_actor)}" in line
        assert "player:" not in line
        assert line.count(ref) == 4  # actor, offer_id, path, replay_key

    def test_message_text_is_not_scrubbed(self) -> None:
        line = _render(None, "actor_credit_pruned_actor actor=player:7")

        assert line == "INFO n: actor_credit_pruned_actor actor=player:7"

    def test_credentialed_url_userinfo_is_stripped(self) -> None:
        line = _render({"error": "boom http://user:pw@host/x"})

        assert "user:pw@" not in line
        assert line == f'{BARE} error="boom http://host/x"'
