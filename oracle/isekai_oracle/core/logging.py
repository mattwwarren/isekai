"""Structured logging with user and organization context for audit trails.

This module provides context-aware logging that integrates with ECS (Elastic
Common Schema) logging format. It uses Python's contextvars to maintain request
context across async operations, allowing services to automatically include
user_id, org_id, and request_id in all log entries.

Usage:

    # At import time in main.py: make app logs visible on a plain launch
    from isekai_oracle.core.logging import configure_logging
    configure_logging(settings.log_level)

    # In middleware (automatically configured in main.py)
    from isekai_oracle.core.logging import LoggingMiddleware
    app.add_middleware(LoggingMiddleware)

    # In services
    import logging
    from isekai_oracle.core.logging import get_logging_context

    logger = logging.getLogger(__name__)

    async def create_organization(session, payload):
        context = get_logging_context()
        logger.info(
            "creating_organization",
            extra={
                "organization_name": payload.name,
                "user_id": context.get("user_id"),
                "org_id": context.get("org_id"),
                "request_id": context.get("request_id"),
            }
        )
        # ... business logic ...
"""

from __future__ import annotations

import hashlib
import json
import logging
import re
import uuid
from collections.abc import Awaitable, Callable, Mapping
from contextvars import ContextVar
from typing import Any

from fastapi import Request
from starlette.middleware.base import BaseHTTPMiddleware
from starlette.responses import Response

from isekai_oracle.core.config import settings

LOGGER = logging.getLogger(__name__)

# Constants
DEFAULT_REQUEST_ID_HEADER = "x-request-id"

# ContextVars for request-scoped logging context
# These survive async context switches and are available throughout the
# request lifecycle
_request_id_var: ContextVar[str | None] = ContextVar("request_id", default=None)
_user_id_var: ContextVar[str | None] = ContextVar("user_id", default=None)
_org_id_var: ContextVar[str | None] = ContextVar("org_id", default=None)


def set_request_id(request_id: str) -> None:
    """Set request ID in context for current async task.

    Args:
        request_id: Unique identifier for the request (UUID or correlation ID)
    """
    _request_id_var.set(request_id)


def get_request_id() -> str | None:
    """Get request ID from context.

    Returns:
        Request ID if set, None otherwise
    """
    return _request_id_var.get()


def set_user_context(user_id: str, org_id: str | None = None) -> None:
    """Set user and organization context for current request.

    Args:
        user_id: User ID from authenticated user
        org_id: Organization ID from authenticated user (optional)
    """
    _user_id_var.set(user_id)
    if org_id:
        _org_id_var.set(org_id)


def get_user_id() -> str | None:
    """Get user ID from context.

    Returns:
        User ID if set, None otherwise
    """
    return _user_id_var.get()


def get_org_id() -> str | None:
    """Get organization ID from context.

    Returns:
        Organization ID if set, None otherwise
    """
    return _org_id_var.get()


def get_logging_context() -> dict[str, str | None]:
    """Get all logging context as dict for structured logging.

    Returns:
        Dict with request_id, user_id, org_id (values may be None)

    Example:
        context = get_logging_context()
        logger.info("operation_completed", extra=context)
    """
    return {
        "request_id": get_request_id(),
        "user_id": get_user_id(),
        "org_id": get_org_id(),
    }


PLAIN_LOG_FORMAT = "%(levelname)s %(name)s: %(message)s"
"""The plain-launch line shape: ``configure_logging`` and its tests share this one literal."""

_STANDARD_RECORD_FIELDS = frozenset(logging.LogRecord("", 0, "", 0, "", None, None).__dict__) | {"message", "asctime"}
"""The ``LogRecord`` attributes that are not ``extra=`` fields, so never printed."""

_CONTEXT_FIELDS = tuple(get_logging_context())
"""Key names only, in ``get_logging_context()`` order; values are read from the record, never a ContextVar."""

_MAX_VALUE_CHARS = 512
_MAX_DEPTH = 6
_ACTOR_REF_LENGTH = 12
_PLAYER_ID = re.compile(r"\bplayer:[\w-]+")
_URL_USERINFO = re.compile(r"(?<=://)[^/\s@]+@")

_OMITTED_KEY_NAMES = frozenset(
    {"email", "token", "authorization", "api_key", "password", "secret", "secret_key", "credential", "credentials"}
)
"""Credential-shaped and email key names the plain format drops entirely.

Matched on the whole key or an ``_`` suffix after lower-casing and turning
``-`` into ``_``, so ``oracle_token`` and ``user_email`` go and
``prompt_tokens``, ``tokenizer`` and ``replay_key`` stay. The list is closed:
a differently shaped name (``apikey``, ``jwt``, ``cookie``) is not matched.
"""
_OMITTED_KEY_SUFFIXES = tuple(f"_{name}" for name in _OMITTED_KEY_NAMES)


def _actor_ref(actor: str) -> str:
    """The pseudonym ``services.body_service.actor_ref`` returns for ``actor``.

    A copy, because ``body_service`` imports this module and cannot be imported
    back here. A unit test pins the two to the same value and length.
    """
    return hashlib.sha256(actor.encode()).hexdigest()[:_ACTOR_REF_LENGTH]


def _scrub(text: str) -> str:
    """Strip URL userinfo and replace each ``player:<id>`` with its pseudonym."""
    return _PLAYER_ID.sub(lambda match: _actor_ref(match.group()), _URL_USERINFO.sub("", text))


def _is_omitted_key(key: object) -> bool:
    """Whether ``key`` names a credential or an email: whole key or ``_`` suffix, case-insensitive."""
    name = str(key).lower().replace("-", "_")
    return name in _OMITTED_KEY_NAMES or name.endswith(_OMITTED_KEY_SUFFIXES)


def _prune(value: object, depth: int = 0) -> object:
    """``value`` with omitted keys removed from every mapping, down to ``_MAX_DEPTH``."""
    if depth > _MAX_DEPTH:
        return "..."
    if isinstance(value, Mapping):
        return {str(k): _prune(v, depth + 1) for k, v in value.items() if not _is_omitted_key(k)}
    if isinstance(value, list | tuple):
        return [_prune(item, depth + 1) for item in value]
    return value


def _quote_if_needed(text: str) -> str:
    """JSON-quote ``text`` when it is empty or holds whitespace or a quote, so the line stays one line."""
    if not text or '"' in text or any(char.isspace() for char in text):
        return json.dumps(text, ensure_ascii=False)
    return text


def _render_value(value: object) -> str:
    """One extra's value as a single token, bounded in length; never raises."""
    try:
        if value is None or isinstance(value, bool | int | float):
            text = str(value)
        elif isinstance(value, Mapping | list | tuple):
            pruned = json.dumps(_prune(value), sort_keys=True, separators=(",", ":"), default=str)
            text = _scrub(pruned)
        else:
            text = _quote_if_needed(_scrub(str(value)))
    except Exception:
        return f"<unrenderable {type(value).__name__}>"
    if len(text) > _MAX_VALUE_CHARS:
        return f"{text[:_MAX_VALUE_CHARS]}...(+{len(text) - _MAX_VALUE_CHARS} chars)"
    return text


class PlainExtrasFormatter(logging.Formatter):
    """Plain-launch formatter that appends a record's ``extra=`` fields as ``key=value``.

    The stock formatter prints the message and drops every extra, so the
    counts and timings call sites attach never reach a plain launch. Extras
    land on the first line, before any traceback, in a fixed order: the
    request context keys first, then the rest sorted by key. A context key
    whose value is None is dropped; any other None is printed.

    Keys on the credential and email omit set are dropped entirely, at the top
    level and inside dict values. ``player:<id>`` inside an extra VALUE is
    replaced by the same pseudonym ``body_service.actor_ref`` returns, so lines
    stay joinable and the raw id is not printed. That is a join-ability aid, not
    confidentiality: the id space is small and the hash is brute-forceable. The
    scrub covers extras only; message text (retention lines put the raw id in
    it) and exception or stack text are untouched. The ECS formatter selected
    by ``--log-config`` is a different path and keeps every field.
    """

    def format(self, record: logging.LogRecord) -> str:
        """The stock line with the extras inserted after the message, before any traceback or stack."""
        text = super().format(record)
        extras = {
            key: value
            for key, value in record.__dict__.items()
            if key not in _STANDARD_RECORD_FIELDS and not _is_omitted_key(key)
        }
        context = [key for key in _CONTEXT_FIELDS if extras.get(key) is not None]
        rest = sorted(key for key in extras if key not in _CONTEXT_FIELDS)
        keys = [*context, *rest]
        if not keys:
            return text
        # ``super().format`` has set ``record.message``; the message line is the
        # prefix of ``text`` that ``formatMessage`` rebuilds, and the traceback
        # and stack text follow it.
        message = self.formatMessage(record)
        suffix = " " + " ".join(f"{key}={_render_value(extras[key])}" for key in keys)
        return message + suffix + text[len(message) :]


def log_with_context(
    logger: logging.Logger,
    level: int,
    message: str,
    extra: dict[str, Any] | None = None,
) -> None:
    """Log message with automatic request context injection.

    Convenience function that merges get_logging_context() with custom extra fields.

    Args:
        logger: Logger instance to use
        level: Logging level (logging.INFO, logging.WARNING, etc.)
        message: Log message
        extra: Additional fields to include in log entry

    Example:
        log_with_context(
            logger,
            logging.INFO,
            "organization_created",
            extra={"organization_id": str(org.id), "name": org.name}
        )
    """
    merged_extra = get_logging_context()
    if extra:
        merged_extra.update(extra)
    logger.log(level, message, extra=merged_extra)


class LoggingMiddleware(BaseHTTPMiddleware):
    """FastAPI middleware for request-scoped structured logging.

    This middleware:
    1. Extracts or generates request ID from X-Request-ID header
    2. Stores request ID in ContextVar for async-safe access
    3. Extracts user context from request.state (populated by AuthMiddleware)
    4. Stores user_id and org_id in ContextVars
    5. Logs request start and completion with timing

    The middleware must run BEFORE AuthMiddleware to initialize request context,
    but user context is populated AFTER authentication completes.

    Usage in main.py:
        from isekai_oracle.core.logging import LoggingMiddleware
        app.add_middleware(LoggingMiddleware)  # Add before AuthMiddleware
    """

    async def dispatch(self, request: Request, call_next: Callable[[Request], Awaitable[Response]]) -> Response:
        """Process request and populate logging context.

        Args:
            request: FastAPI Request object
            call_next: Next middleware in chain

        Returns:
            Response from downstream middleware/endpoint
        """
        # Extract or generate request ID
        request_id = request.headers.get(settings.request_id_header, str(uuid.uuid4()))
        set_request_id(request_id)

        # Log request start (user context not yet available)
        if settings.include_request_context_in_logs:
            LOGGER.info(
                "request_started",
                extra={
                    "request_id": request_id,
                    "method": request.method,
                    "path": request.url.path,
                    "client_host": request.client.host if request.client else None,
                },
            )

        # Process request (auth middleware will populate request.state.user)
        response = await call_next(request)

        # Extract user context after authentication (if available)
        user = getattr(request.state, "user", None)
        if user and settings.include_request_context_in_logs:
            user_id = str(user.id)
            org_id = str(user.organization_id) if user.organization_id else None
            set_user_context(user_id, org_id)

            # Log request completion with user context
            LOGGER.info(
                "request_completed",
                extra={
                    "request_id": request_id,
                    "user_id": user_id,
                    "org_id": org_id,
                    "status_code": response.status_code,
                    "method": request.method,
                    "path": request.url.path,
                },
            )
        elif settings.include_request_context_in_logs:
            # Log completion for unauthenticated requests
            LOGGER.info(
                "request_completed",
                extra={
                    "request_id": request_id,
                    "status_code": response.status_code,
                    "method": request.method,
                    "path": request.url.path,
                },
            )

        # Add request ID to response headers for client correlation
        response.headers[settings.request_id_header] = request_id

        return response


def _resolve_level(level: str | int | None) -> int:
    """Map a level name or number to a logging level, falling back to INFO."""
    if isinstance(level, int):
        return level
    if level is None:
        return logging.INFO
    return logging.getLevelNamesMapping().get(level.strip().upper(), logging.INFO)


def configure_logging(level: str | int | None = None) -> None:
    """Make ``isekai_oracle.*`` log records visible under a plain launch.

    A bare ``uvicorn isekai_oracle.main:app`` configures only the ``uvicorn``
    loggers and leaves the root logger without a handler, so the app's INFO
    records would be dropped. This installs one stderr handler on the root
    logger and sets ``level`` on the ``isekai_oracle`` logger only. The root
    level is left alone so third-party DEBUG noise stays hidden; records still
    reach the root handler by propagation. Each record's ``extra=`` fields are
    printed as ``key=value`` after the message, with credential-named keys
    omitted (see ``PlainExtrasFormatter``).

    It does nothing when the root logger already has a handler: something else
    owns logging (``--log-config`` with ``core/logging.yaml``, a ``basicConfig``
    wrapper, alembic, pytest). That guard also makes repeat calls idempotent.
    The ``uvicorn*`` loggers are never touched; uvicorn's own records do not
    propagate to root, so they are not duplicated.

    Args:
        level: Level name (case-insensitive) or number for ``isekai_oracle``.
            None or an unrecognized name falls back to INFO.
    """
    root = logging.getLogger()
    if root.handlers:
        return
    handler = logging.StreamHandler()
    handler.setFormatter(PlainExtrasFormatter(PLAIN_LOG_FORMAT))
    root.addHandler(handler)
    logging.getLogger("isekai_oracle").setLevel(_resolve_level(level))


def get_logger(name: str) -> logging.Logger:
    """Get logger instance with module name.

    This is a convenience function that wraps logging.getLogger().
    Use this consistently across the application for uniform logger naming.

    Args:
        name: Logger name (typically __name__ from calling module)

    Returns:
        Logger instance

    Example:
        logger = get_logger(__name__)
        logger.info("operation_started", extra=get_logging_context())
    """
    return logging.getLogger(name)
