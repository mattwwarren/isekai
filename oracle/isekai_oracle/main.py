"""FastAPI application entrypoint and middleware configuration.

Middleware Execution Order
--------------------------
FastAPI middleware executes in REVERSE order of addition:
- Last added middleware = FIRST to process requests
- First added middleware = LAST to process requests

Current middleware stack (request flow):
1. SlowAPIMiddleware (rate limiting) - added last, executes first
2. LoggingMiddleware - added second-to-last
3. TenantIsolationMiddleware - added third
4. AuthMiddleware - added fourth
5. CORSMiddleware - added first, executes last before endpoint

Response flow is the reverse (CORS first, SlowAPI last).

Performance Implications
------------------------
- CORS: Minimal overhead, only affects preflight requests
- Rate Limiting: Redis lookup per request (~1-2ms)
- Structured Logging: ContextVar operations, negligible overhead (<0.1ms)
- Authentication: JWT validation (~5-10ms for RS256)
- Tenant Isolation: Database lookup if not cached (~5-20ms)

Each middleware below is commented with configuration requirements.
Uncomment sections as needed for your deployment.
"""

import asyncio
import logging
from collections.abc import AsyncGenerator
from contextlib import asynccontextmanager

from fastapi import FastAPI, Request, status
from fastapi.exceptions import RequestValidationError
from fastapi.middleware.cors import CORSMiddleware
from fastapi.responses import JSONResponse
from fastapi_pagination import add_pagination
from pydantic import ValidationError
from slowapi import Limiter, _rate_limit_exceeded_handler
from slowapi.errors import RateLimitExceeded
from slowapi.middleware import SlowAPIMiddleware
from slowapi.util import get_remote_address
from sqlalchemy import text

from isekai_oracle.api.admin import router as admin_internal_router
from isekai_oracle.api.admin import webhooks_router as admin_webhooks_router
from isekai_oracle.api.routes import router as api_router
from isekai_oracle.core.config import AUX_JOB_BOUND_ENV, INVENTION_JOB_BOUND_ENV, ConfigurationError, settings
from isekai_oracle.core.logging import LoggingMiddleware, configure_logging
from isekai_oracle.core.metrics import metrics_app
from isekai_oracle.core.pagination import configure_pagination
from isekai_oracle.db.session import PoolConfig, create_db_engine, create_session_maker
from isekai_oracle.floors.fill import FloorMigrationRequiredError
from isekai_oracle.floors.service import register_generation_job_scheduler
from isekai_oracle.invention import dominance
from isekai_oracle.invention import service as invention_service
from isekai_oracle.invention.model_slots import effective_reserve
from isekai_oracle.motifs.engine import MotifEngine
from isekai_oracle.motifs.loader import load_mined_motifs, load_shipped_motifs
from isekai_oracle.services import (
    actor_window_service,
    backfill_service,
    conversation_service,
    generation_job_service,
    kind_boundary,
    link_service,
    mining_service,
    offer_service,
    taunt_service,
)
from isekai_oracle.services.motif_tracker_service import load_all

logger = logging.getLogger(__name__)

ROW_KIND_CHECK_TIMEOUT_SECONDS = 5.0
"""How long the boot-time kind count may run before it is abandoned and logged as failed.

``model_call`` has no index on ``kind``, so the count is a heap scan of a table that stores
prompts and responses, and a diagnostic must never be what holds readiness back. Five seconds
is the shutdown drain's bound (``Settings.shutdown_drain_timeout_s``) and half the liveness
probe's ``initialDelaySeconds`` (``devspace.yaml:244``).
"""


async def _unknown_row_kinds(app: FastAPI) -> dict[str, dict[str, int]]:
    async with app.state.async_session_maker() as session:
        return await kind_boundary.unknown_kind_counts(session)


async def _check_row_kinds(app: FastAPI) -> None:
    """Log, never refuse, when a stored kind is one this build cannot decode (#597).

    Bounded by ``ROW_KIND_CHECK_TIMEOUT_SECONDS`` and non-fatal for the reason the redrives are: a
    diagnostic that cannot finish is a log line, not a reason to hold the service down.
    """
    try:
        unknown = await asyncio.wait_for(_unknown_row_kinds(app), timeout=ROW_KIND_CHECK_TIMEOUT_SECONDS)
    except TimeoutError:
        logger.error(
            "row_kind_check_failed reason=timeout timeout_seconds=%s: the stored kinds were not checked; "
            "run python -m isekai_oracle.services.kind_boundary_cli",
            ROW_KIND_CHECK_TIMEOUT_SECONDS,
            extra={"reason": "timeout", "timeout_seconds": ROW_KIND_CHECK_TIMEOUT_SECONDS},
            exc_info=True,
        )
        return
    except Exception:
        logger.exception(
            "row_kind_check_failed reason=error: the stored kinds were not checked; "
            "run python -m isekai_oracle.services.kind_boundary_cli",
            extra={"reason": "error"},
        )
        return
    if any(unknown.values()):
        logger.error(
            "unknown_row_kinds_present generation_job=%s model_call=%s: this build cannot decode these stored "
            "kinds, so generation_job rows of them are left for a newer worker and model_call provenance reads "
            "(api/skills.py, invention/record.py) raise LookupError, which the skill provenance route answers "
            "as 500; run python -m isekai_oracle.services.kind_boundary_cli for the full counts",
            unknown[kind_boundary.GENERATION_JOB_BOUNDARY.table],
            unknown[kind_boundary.MODEL_CALL_BOUNDARY.table],
            extra={
                "generation_job_kinds": unknown[kind_boundary.GENERATION_JOB_BOUNDARY.table],
                "model_call_kinds": unknown[kind_boundary.MODEL_CALL_BOUNDARY.table],
            },
        )


async def _redrive_unfinished_jobs(app: FastAPI) -> None:
    """Restart the invention, backfill, mining, taunt and generation jobs a previous process left unfinished.

    Unlike the lifespan's two state reloads, this logs and continues rather than
    re-raising: those guard database connectivity, where a failure means nothing
    else will work either, while one undriveable job is a job, not a broken
    oracle, and must not hold the service down. Each table gets its own
    try/except for that same reason -- an undriveable batch of one kind must not
    abort the other kind's redrive, and the log naming which one failed is what
    a shared try/except would have thrown away.
    """
    try:
        async with app.state.async_session_maker() as session:
            redriven = await invention_service.redrive_unfinished(session)
        logger.info("Invention jobs re-driven: %d", redriven)
    except Exception:
        logger.exception("Failed to re-drive unfinished invention jobs on startup")

    try:
        async with app.state.async_session_maker() as session:
            backfill_redriven = await backfill_service.redrive_unfinished(session)
        logger.info("Backfill jobs re-driven: %d", backfill_redriven)
    except Exception:
        logger.exception("Failed to re-drive unfinished backfill jobs on startup")

    try:
        async with app.state.async_session_maker() as session:
            mining_redriven = await mining_service.redrive_unfinished(session)
        logger.info("Mining jobs re-driven: %d", mining_redriven)
    except Exception:
        logger.exception("Failed to re-drive unfinished mining jobs on startup")

    try:
        async with app.state.async_session_maker() as session:
            taunt_redriven = await taunt_service.redrive_unfinished(session)
        logger.info("Taunt jobs re-driven: %d", taunt_redriven)
    except Exception:
        logger.exception("Failed to re-drive unfinished taunt jobs on startup")

    try:
        async with app.state.async_session_maker() as session:
            generation_redriven = await generation_job_service.redrive_unfinished(session)
        logger.info("Generation jobs re-driven: %d", generation_redriven)
    except Exception:
        logger.exception("Failed to re-drive unfinished generation jobs on startup")


def _log_startup_settings() -> None:
    """The settings an operator must be able to read off any replica's startup log, each once at INFO."""
    logger.info(
        "Model call bounds: ORACLE_MODEL_TIMEOUT_S=%s ORACLE_OFFER_DEADLINE_S=%s; the game's level-up listening "
        "window (LISTENING_DEADLINE_MS) must be at least ORACLE_OFFER_DEADLINE_S plus its poll headroom, "
        "and nothing checks that",
        settings.oracle_model_timeout_s,
        settings.oracle_offer_deadline_s,
    )
    # #860. A line of its own: the bounds line above is found by its offer-deadline token, which this one never names.
    logger.info(
        "Model queue caps (per process): ORACLE_MAX_BACKGROUND_JOBS=%s ORACLE_MAX_JOBS_PER_ACTOR=%s "
        "ORACLE_MAX_JOBS_PER_CROSSING=%s; non-player invention jobs only, player: jobs are never shed; "
        "a shed job is logged as invention_job_shed and leaves an activity_log row",
        settings.oracle_max_background_jobs,
        settings.oracle_max_jobs_per_actor,
        settings.oracle_max_jobs_per_crossing,
    )
    # #916. A line of its own after the caps; the clamp is effective_reserve's, the one the gate enforces.
    effective = effective_reserve(settings.oracle_offer_reserved_slots, invention_service.MAX_INVENTION_JOBS_IN_FLIGHT)
    logger.info(
        "Model slot reserve (per process): ORACLE_OFFER_RESERVED_SLOTS=%s, effective %s of %s slots (clamped to "
        "slots-1) held back for level-up offer candidates; non-offer model calls hold at most %s; a deferred "
        "invention job is logged as %s",
        settings.oracle_offer_reserved_slots,
        effective,
        invention_service.MAX_INVENTION_JOBS_IN_FLIGHT,
        invention_service.MAX_INVENTION_JOBS_IN_FLIGHT - effective,
        invention_service.INVENTION_JOB_DEFERRED_EVENT,
    )
    # Conversation's own backend, when set: its turns skip the shared slots, so say so where the reserve is said.
    chat_base_url, chat_model = conversation_service.chat_endpoint()
    if conversation_service.has_chat_backend():
        chat_route = (
            "NPC conversation turns use their own backend: no shared model-call slot, "
            f"bounded at {conversation_service.CHAT_BACKEND_BOUND_S}s"
        )
    else:
        chat_route = "NPC conversation turns use the main model and queue for a shared model-call slot"
    logger.info("Chat model: base_url=%s model=%s; %s", chat_base_url, chat_model, chat_route)
    # #862. A line of its own, so an operator can tell a quiet model queue from a policy that is on.
    logger.info(
        "Dominant-motif skip: ORACLE_DOMINANT_SKIP_AFTER=%s ORACLE_DOMINANT_SKIP_COOLDOWN_S=%s "
        "ISEKAI_BALANCE_GATE=%s; %s; a skipped call is logged as %s",
        settings.oracle_dominant_skip_after,
        settings.oracle_dominant_skip_cooldown_s,
        settings.balance_gate,
        "on: a motif whose latest verdicts were all balance_dominant is not asked about until the cooldown lapses"
        if dominance.enabled()
        else "off",
        dominance.MOTIF_SKIPPED_DOMINANT,
    )
    logger.info(
        "Invention job bound: %s=%s (from slot acquisition after the retirement re-check; unset derives it from "
        "ORACLE_MODEL_TIMEOUT_S)",
        INVENTION_JOB_BOUND_ENV,
        invention_service.job_bound_s(),
    )
    # #873. A line of its own, so neither bound's token matches the other's line.
    logger.info(
        "Aux job bound: %s=%s (backfill, mining and taunt jobs; from slot acquisition; unset derives it from "
        "ORACLE_MODEL_TIMEOUT_S)",
        AUX_JOB_BOUND_ENV,
        invention_service.aux_job_bound_s(),
    )
    # Unconditional, so an off replica says so too: replicas that disagree are a rolling-deploy hazard
    # (RFC 0012 A2, A3, A7). One line for every producer gate, spawn last.
    logger.info(
        "Producer gates: ISEKAI_TYPED_EFFECTS=%s ISEKAI_SHAPE_EFFECTS=%s ISEKAI_SPAWN_ATTRIBUTES=%s",
        settings.typed_effects,
        settings.shape_effects,
        settings.spawn_attributes,
    )


@asynccontextmanager
async def lifespan(app: FastAPI) -> AsyncGenerator[None]:
    """Application lifespan - initialize and cleanup resources.

    Replaces deprecated @app.on_event("startup") and @app.on_event("shutdown").
    Initializes database engine and session maker, validates connectivity,
    and ensures proper cleanup on shutdown.

    This pattern is pytest-xdist compatible because each test worker can
    inject its own engine/session_maker into app.state via fixtures,
    rather than relying on module-level globals.

    Yields:
        None after startup completes, resumes for shutdown on context exit.
    """
    # Startup: Validate configuration first (fail fast on misconfiguration)
    try:
        config_warnings = settings.validate_config()
        for warning in config_warnings:
            logger.warning("Configuration warning: %s", warning)
    except ConfigurationError:
        logger.exception("Configuration validation failed")
        raise
    _log_startup_settings()

    # Startup: Initialize database engine and session maker
    pool_config = PoolConfig(
        size=settings.db_pool_size,
        max_overflow=settings.db_max_overflow,
        timeout=settings.db_pool_timeout,
        recycle=settings.db_pool_recycle,
        pre_ping=settings.db_pool_pre_ping,
    )
    app.state.engine = create_db_engine(
        settings.database_url,
        echo=settings.sqlalchemy_echo,
        pool=pool_config,
    )
    app.state.async_session_maker = create_session_maker(app.state.engine)

    # Validate database connectivity (fail fast)
    try:
        async with app.state.engine.begin() as connection:
            await connection.execute(text("SELECT 1"))

        # Sanitize URL before logging (remove credentials)
        safe_url = str(settings.database_url).split("@")[-1]
        logger.info("Database connection successful: %s", safe_url)
    except Exception as exc:
        db_url = settings.database_url
        error_msg = f"Failed to connect to database on startup: {exc}. Check DATABASE_URL={db_url}"
        raise RuntimeError(error_msg) from exc

    # Reload motif tracker state: an oracle restart must not reset every
    # actor's progress toward a crossing (issue #33), nor drop the events a
    # half-finished pattern still needs (issue #44). C1's link is what reads
    # this engine, and it must read *this* one -- a second, empty engine would
    # silently reset every actor on the first connection after a restart.
    try:
        async with app.state.async_session_maker() as session:
            persisted = await load_all(session)
            persisted_windows = await actor_window_service.load_all(session)
            mined = await load_mined_motifs(session)
        app.state.motif_engine = MotifEngine(load_shipped_motifs())
        # Before the seeds, not after: seed_windows sizes each motif's window
        # from the motifs currently loaded, so a mined motif added afterwards
        # would come up with no window restored behind it.
        app.state.motif_engine.add_motifs(mined)
        app.state.motif_engine.seed(persisted)
        app.state.motif_engine.seed_windows(persisted_windows)
        link_service.configure(app.state.motif_engine)
        logger.info("Motif tracker state reloaded: %d pairs", len(persisted))
        logger.info("Actor window state reloaded: %d actors", len(persisted_windows))
        logger.info("Mined motifs loaded: %d", len(mined))
    except Exception as exc:
        db_url = str(settings.database_url).split("@")[-1]
        error_msg = f"Failed to reload motif tracker state on startup: {exc}. Check DATABASE_URL={db_url}"
        raise RuntimeError(error_msg) from exc

    await _check_row_kinds(app)
    await _redrive_unfinished_jobs(app)

    # A floor generated from here on starts its persona and floor-name jobs after
    # its insert commits (RFC 0010 S3, A3), and a death close its turn's account
    # job after the close commits (A4); floors/ imports no service, so it is handed this.
    register_generation_job_scheduler(generation_job_service.schedule_jobs)

    yield

    register_generation_job_scheduler(None)

    # Shutdown: Clean up resources
    # Drain in-flight invention jobs before the engine goes away: not
    # data-corrupting either way (each job commits incrementally, and
    # redrive_unfinished picks an interrupted job back up on the next boot),
    # but an undrained task mid-await on the soon-to-be-disposed engine logs
    # an unawaited-task exception instead of shutting down cleanly. The offers'
    # post-ready stack pricing (RFC 0016 A1) is drained here too: one cut off
    # by the timeout logs ``offer_stack_lost`` and leaves its columns NULL.
    logger.info("Shutting down: draining in-flight invention jobs")
    try:
        await asyncio.wait_for(
            asyncio.gather(
                invention_service.drain_jobs(),
                backfill_service.drain_jobs(),
                mining_service.drain_jobs(),
                taunt_service.drain_jobs(),
                generation_job_service.drain_jobs(),
                offer_service.drain_stack_pricing(),
            ),
            timeout=settings.shutdown_drain_timeout_s,
        )
    except TimeoutError:
        logger.warning("Jobs did not drain before the shutdown timeout; abandoning them")

    logger.info("Shutting down: draining database connection pool")
    await app.state.engine.dispose()
    logger.info("Shutdown complete: all database connections closed")


# Import time, not lifespan: a plain `uvicorn isekai_oracle.main:app` (including
# --reload and --workers) imports this module in every process after uvicorn
# configures its own loggers, and leaves the root logger without a handler.
configure_logging(settings.log_level)

app = FastAPI(title=settings.app_name, lifespan=lifespan)
app.include_router(api_router)
# Internal/admin endpoints (/_admin namespace)
# SECURITY: Must be blocked from external access via Traefik
app.include_router(admin_internal_router)
app.include_router(admin_webhooks_router)
configure_pagination()
add_pagination(app)

if settings.enable_metrics:
    app.mount("/metrics", metrics_app)

# ============================================================================
# Middleware Configuration
# ============================================================================
# Middleware is processed in REVERSE order (last added = first executed)
# Order them carefully to ensure correct request processing flow

# CORS Middleware
# Cross-Origin Resource Sharing for frontend applications.
# CRITICAL: In production, restrict origins to your actual frontend domains.
# Never use allow_origins=["*"] in production (security risk).
#
# Configuration in .env:
#   CORS_ALLOWED_ORIGINS=http://localhost:3000
#
app.add_middleware(
    CORSMiddleware,
    allow_origins=settings.cors_allowed_origins,  # ['http://localhost:3000']
    allow_credentials=True,  # Allow cookies/auth headers
    allow_methods=["GET", "POST", "PATCH", "DELETE", "OPTIONS"],  # Explicit list
    allow_headers=["Authorization", "Content-Type"],  # Explicit list
)

# Rate Limiting Middleware
# Protects against brute force attacks and DoS by limiting requests per IP.
# Default limits: 100 requests/minute, 2000 requests/hour
#
# Requires: pip install slowapi
#
# Configuration in .env:
#   RATE_LIMIT_ENABLED=true (default)
#   RATE_LIMIT_PER_MINUTE=100 (default)
#   RATE_LIMIT_PER_HOUR=2000 (default)
#
# Per-endpoint limits can override defaults:
#   @router.get("/sensitive-endpoint")
#   @limiter.limit("10/minute")
#   async def sensitive_operation(request: Request):
#       ...
#
# Documentation: https://slowapi.readthedocs.io/
limiter = Limiter(
    key_func=get_remote_address,
    default_limits=["100/minute", "2000/hour"],
)
app.state.limiter = limiter
app.add_exception_handler(RateLimitExceeded, _rate_limit_exceeded_handler)  # type: ignore[arg-type]
app.add_middleware(SlowAPIMiddleware)

# Structured Logging Middleware
# Automatically adds request_id, user_id, org_id to all logs
# Configuration in .env:
#   REQUEST_ID_HEADER=x-request-id (default)
#   INCLUDE_REQUEST_CONTEXT_IN_LOGS=true (default)
#
# IMPORTANT: Add BEFORE AuthMiddleware to initialize request context early.
# The middleware will:
# 1. Extract or generate request ID from X-Request-ID header
# 2. Store request_id in ContextVar (available throughout request lifecycle)
# 3. After auth completes, extract user_id and org_id from request.state.user
# 4. Make all context available to services via get_logging_context()
#
# Example usage in services:
#   from isekai_oracle.core.logging import get_logging_context
#   logger.info("operation", extra=get_logging_context())
#
app.add_middleware(LoggingMiddleware)

# Authentication Middleware (DISABLED)
# To enable authentication:
#   1. Regenerate project with copier and set auth_enabled=true
#   2. Or manually uncomment the following and configure .env:
#
# from isekai_oracle.core.auth import AuthMiddleware
# app.add_middleware(AuthMiddleware)
#
# Configuration required in .env:
#   AUTH_PROVIDER_TYPE=ory|auth0|keycloak|cognito
#   AUTH_PROVIDER_URL=https://your-auth-provider.com
#   AUTH_PROVIDER_ISSUER=https://your-auth-provider.com/
#   JWT_ALGORITHM=RS256
#   JWT_PUBLIC_KEY=<your-public-key-pem>
# Tenant Isolation Middleware (DISABLED - Authentication Required)
# Multi-tenant isolation requires authentication to be enabled first.
# To enable:
#   1. Regenerate project with copier and set auth_enabled=true
#   2. Or manually enable AuthMiddleware above, then uncomment:
#
# from isekai_oracle.core.tenants import TenantIsolationMiddleware
# app.add_middleware(TenantIsolationMiddleware)

# Global Exception Handlers
# These provide consistent error responses across the entire API


@app.exception_handler(FloorMigrationRequiredError)
async def floor_migration_required_exception_handler(
    request: Request,  # noqa: ARG001 - Required by FastAPI signature
    exc: FloorMigrationRequiredError,
) -> JSONResponse:
    """Tell every API boundary that an operator migration is required first."""
    return JSONResponse(
        status_code=status.HTTP_503_SERVICE_UNAVAILABLE,
        content={
            "status_code": status.HTTP_503_SERVICE_UNAVAILABLE,
            "error_code": "FLOOR_MIGRATION_REQUIRED",
            "message": str(exc),
        },
    )


@app.exception_handler(RequestValidationError)
async def validation_exception_handler(
    request: Request,  # noqa: ARG001 - Required by FastAPI signature
    exc: RequestValidationError,
) -> JSONResponse:
    """Handle Pydantic validation errors from request payloads.

    Returns structured 422 response with detailed validation error information.
    FastAPI uses RequestValidationError for request body validation failures.
    """
    return JSONResponse(
        status_code=status.HTTP_422_UNPROCESSABLE_CONTENT,
        content={
            "status_code": status.HTTP_422_UNPROCESSABLE_CONTENT,
            "error_code": "VALIDATION_ERROR",
            "message": "Request validation failed",
            "details": exc.errors(),
        },
    )


@app.exception_handler(ValidationError)
async def pydantic_validation_exception_handler(
    request: Request,  # noqa: ARG001 - Required by FastAPI signature
    exc: ValidationError,
) -> JSONResponse:
    """Handle Pydantic validation errors from internal model validation.

    Returns structured 422 response with detailed validation error information.
    This catches ValidationError raised in service layer or business logic.
    """
    return JSONResponse(
        status_code=status.HTTP_422_UNPROCESSABLE_CONTENT,
        content={
            "status_code": status.HTTP_422_UNPROCESSABLE_CONTENT,
            "error_code": "VALIDATION_ERROR",
            "message": "Data validation failed",
            "details": exc.errors(),
        },
    )


@app.exception_handler(ValueError)
async def value_error_exception_handler(
    request: Request,  # noqa: ARG001 - Required by FastAPI signature
    exc: ValueError,
) -> JSONResponse:
    """Handle ValueError as 400 Bad Request.

    ValueError typically indicates invalid input data that passed initial
    validation but failed business logic validation (e.g., invalid UUID format,
    out-of-range values).
    """
    error_message = str(exc) if str(exc) else "Invalid value provided"
    logger.warning("ValueError in request: %s", error_message, exc_info=exc)
    return JSONResponse(
        status_code=status.HTTP_400_BAD_REQUEST,
        content={
            "status_code": status.HTTP_400_BAD_REQUEST,
            "error_code": "INVALID_VALUE",
            "message": error_message,
        },
    )


@app.exception_handler(TypeError)
async def type_error_exception_handler(
    request: Request,  # noqa: ARG001 - Required by FastAPI signature
    exc: TypeError,
) -> JSONResponse:
    """Handle TypeError as 400 Bad Request.

    TypeError typically indicates incorrect data types in the request,
    which suggests a client error in how the API is being called.
    """
    error_message = str(exc) if str(exc) else "Invalid type provided"
    logger.warning("TypeError in request: %s", error_message, exc_info=exc)
    return JSONResponse(
        status_code=status.HTTP_400_BAD_REQUEST,
        content={
            "status_code": status.HTTP_400_BAD_REQUEST,
            "error_code": "INVALID_TYPE",
            "message": error_message,
        },
    )


@app.exception_handler(Exception)
async def generic_exception_handler(
    request: Request,  # noqa: ARG001 - Required by FastAPI signature
    exc: Exception,
) -> JSONResponse:
    """Handle unexpected exceptions as 500 Internal Server Error.

    Logs full exception details for debugging but returns sanitized message
    to clients to avoid leaking internal implementation details.
    This is a catch-all handler for any unhandled exceptions.
    """
    # Log full exception details for debugging
    logger.exception("Unhandled exception in request", exc_info=exc)

    # Return sanitized error to client (no internal details)
    sanitized_message = "An internal server error occurred"
    return JSONResponse(
        status_code=status.HTTP_500_INTERNAL_SERVER_ERROR,
        content={
            "status_code": status.HTTP_500_INTERNAL_SERVER_ERROR,
            "error_code": "INTERNAL_ERROR",
            "message": sanitized_message,
        },
    )
