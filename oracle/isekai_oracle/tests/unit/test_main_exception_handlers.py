"""Tests for main.py exception handlers and lifespan events.

Tests the global exception handlers that provide consistent
error responses across the API.
"""

from __future__ import annotations

import asyncio
import logging
from http import HTTPStatus
from typing import TYPE_CHECKING
from unittest.mock import AsyncMock, MagicMock, patch

import pytest
from fastapi.exceptions import RequestValidationError
from pydantic import ValidationError
from pydantic_core import InitErrorDetails, PydanticCustomError

from isekai_oracle.core.config import AUX_JOB_BOUND_ENV, INVENTION_JOB_BOUND_ENV, ConfigurationError, settings
from isekai_oracle.floors.fill import FloorMigrationRequiredError
from isekai_oracle.invention import service as invention_service
from isekai_oracle.main import (
    floor_migration_required_exception_handler,
    generic_exception_handler,
    lifespan,
    pydantic_validation_exception_handler,
    validation_exception_handler,
    value_error_exception_handler,
)
from isekai_oracle.main import logger as main_logger
from isekai_oracle.tests.helpers.logs import capture_logs, logged_text

if TYPE_CHECKING:
    pass


class TestValidationExceptionHandler:
    """Tests for RequestValidationError handler."""

    @pytest.mark.asyncio
    async def test_returns_422_with_details(self) -> None:
        """Should return 422 with validation error details."""
        mock_request = MagicMock()
        exc = RequestValidationError(
            errors=[
                {
                    "loc": ["body", "email"],
                    "msg": "value is not a valid email address",
                    "type": "value_error.email",
                }
            ]
        )

        response = await validation_exception_handler(mock_request, exc)

        assert response.status_code == HTTPStatus.UNPROCESSABLE_ENTITY
        body = bytes(response.body).decode()
        assert "VALIDATION_ERROR" in body
        assert "Request validation failed" in body


class TestFloorMigrationRequiredExceptionHandler:
    @pytest.mark.asyncio
    async def test_returns_503_with_migration_message(self) -> None:
        mock_request = MagicMock()
        exc = FloorMigrationRequiredError("world-1", 3)

        response = await floor_migration_required_exception_handler(mock_request, exc)

        assert response.status_code == HTTPStatus.SERVICE_UNAVAILABLE
        body = bytes(response.body).decode()
        assert "FLOOR_MIGRATION_REQUIRED" in body
        assert "world-1" in body


class TestPydanticValidationExceptionHandler:
    """Tests for Pydantic ValidationError handler."""

    @pytest.mark.asyncio
    async def test_returns_422_with_details(self) -> None:
        """Should return 422 with validation error details."""
        mock_request = MagicMock()

        # Create a proper validation error
        error = InitErrorDetails(
            type=PydanticCustomError("value_error", "Invalid value"),
            loc=("field",),
            input="bad_value",
        )
        exc = ValidationError.from_exception_data("TestModel", [error])

        response = await pydantic_validation_exception_handler(mock_request, exc)

        assert response.status_code == HTTPStatus.UNPROCESSABLE_ENTITY
        body = bytes(response.body).decode()
        assert "VALIDATION_ERROR" in body
        assert "Data validation failed" in body


class TestValueErrorExceptionHandler:
    """Tests for ValueError handler."""

    @pytest.mark.asyncio
    async def test_returns_400_with_message(self) -> None:
        """Should return 400 with error message."""
        mock_request = MagicMock()
        exc = ValueError("Invalid UUID format")

        response = await value_error_exception_handler(mock_request, exc)

        assert response.status_code == HTTPStatus.BAD_REQUEST
        body = bytes(response.body).decode()
        assert "INVALID_VALUE" in body
        assert "Invalid UUID format" in body

    @pytest.mark.asyncio
    async def test_returns_400_with_default_message_for_empty_error(self) -> None:
        """Should return default message for empty ValueError."""
        mock_request = MagicMock()
        exc = ValueError("")

        response = await value_error_exception_handler(mock_request, exc)

        assert response.status_code == HTTPStatus.BAD_REQUEST
        body = bytes(response.body).decode()
        assert "Invalid value provided" in body


class TestGenericExceptionHandler:
    """Tests for generic Exception handler."""

    @pytest.mark.asyncio
    async def test_returns_500_with_sanitized_message(self) -> None:
        """Should return 500 with sanitized error message."""
        mock_request = MagicMock()
        exc = Exception("Internal database connection failed with password=secret123")

        response = await generic_exception_handler(mock_request, exc)

        assert response.status_code == HTTPStatus.INTERNAL_SERVER_ERROR
        body = bytes(response.body).decode()
        assert "INTERNAL_ERROR" in body
        assert "An internal server error occurred" in body
        # Should NOT expose internal details
        assert "secret123" not in body
        assert "database" not in body


def _boot_doubles() -> tuple[MagicMock, AsyncMock, MagicMock]:
    """The app, engine and session maker a lifespan boots against, each answering what startup asks.

    ``engine.begin()`` is a proper async context manager for the connectivity
    check. Startup reloads persisted motif tracker state (issue #33), so the
    session maker answers every SELECT with an empty result; the row-kind check
    (#597) iterates that same result and so sees no stored rows.
    """
    mock_app = MagicMock()
    mock_app.state = MagicMock()

    mock_engine = AsyncMock()
    mock_engine.begin = MagicMock()

    mock_connection = AsyncMock()
    mock_connection.execute = AsyncMock()

    mock_context = AsyncMock()
    mock_context.__aenter__ = AsyncMock(return_value=mock_connection)
    mock_context.__aexit__ = AsyncMock(return_value=None)
    mock_engine.begin.return_value = mock_context
    mock_engine.dispose = AsyncMock()

    mock_result = MagicMock()
    mock_result.scalars.return_value.all.return_value = []
    mock_session = AsyncMock()
    mock_session.execute = AsyncMock(return_value=mock_result)
    mock_session_context = AsyncMock()
    mock_session_context.__aenter__ = AsyncMock(return_value=mock_session)
    mock_session_context.__aexit__ = AsyncMock(return_value=None)
    mock_session_maker = MagicMock(return_value=mock_session_context)
    return mock_app, mock_engine, mock_session_maker


async def _lifespan_records(**settings_values: object) -> list[logging.LogRecord]:
    """Boot and stop the lifespan against ``_boot_doubles`` and return ``main``'s INFO records.

    The boot settings every lifespan test sets are set here; ``settings_values``
    adds or overrides attributes on the patched ``settings``. An attribute left
    unset reads as a ``MagicMock``, as in the older lifespan tests.
    """
    mock_app, mock_engine, mock_session_maker = _boot_doubles()

    with (
        patch("isekai_oracle.main.settings") as mock_settings,
        patch("isekai_oracle.main.create_db_engine", return_value=mock_engine),
        patch("isekai_oracle.main.create_session_maker", return_value=mock_session_maker),
        capture_logs(main_logger, logging.INFO) as records,
    ):
        mock_settings.validate_config.return_value = []
        mock_settings.db_pool_size = 5
        mock_settings.db_max_overflow = 10
        mock_settings.db_pool_timeout = 30
        mock_settings.db_pool_recycle = 1800
        mock_settings.db_pool_pre_ping = True
        mock_settings.database_url = "postgresql://user:pass@host/db"
        mock_settings.sqlalchemy_echo = False
        mock_settings.shutdown_drain_timeout_s = 5.0
        for name, value in settings_values.items():
            setattr(mock_settings, name, value)

        async with lifespan(mock_app):
            pass

    return records


def _the_reserve_line(records: list[logging.LogRecord]) -> tuple[int, logging.LogRecord]:
    """The one startup record naming ``ORACLE_OFFER_RESERVED_SLOTS=`` (#916), with its index."""
    matches = [
        (index, record)
        for index, record in enumerate(records)
        if "ORACLE_OFFER_RESERVED_SLOTS=" in record.getMessage()
    ]
    assert len(matches) == 1, [record.getMessage() for _, record in matches]
    return matches[0]


class TestLifespanEvents:
    """Tests for application lifespan startup/shutdown."""

    @pytest.mark.asyncio
    async def test_lifespan_startup_validates_config(self) -> None:
        """Should validate configuration on startup."""
        mock_app, mock_engine, mock_session_maker = _boot_doubles()

        with (
            patch("isekai_oracle.main.settings") as mock_settings,
            patch("isekai_oracle.main.create_db_engine", return_value=mock_engine),
            patch("isekai_oracle.main.create_session_maker", return_value=mock_session_maker),
        ):
            mock_settings.validate_config.return_value = ["Warning 1", "Warning 2"]
            mock_settings.db_pool_size = 5
            mock_settings.db_max_overflow = 10
            mock_settings.db_pool_timeout = 30
            mock_settings.db_pool_recycle = 1800
            mock_settings.db_pool_pre_ping = True
            mock_settings.database_url = "postgresql://user:pass@host/db"
            mock_settings.sqlalchemy_echo = False
            mock_settings.shutdown_drain_timeout_s = 5.0

            async with lifespan(mock_app):
                pass

            mock_settings.validate_config.assert_called_once()
            mock_engine.dispose.assert_called_once()

    @pytest.mark.asyncio
    async def test_lifespan_startup_logs_the_model_call_bounds_once(self) -> None:
        """#663: both bounds at INFO, with the game-window pairing nothing checks."""
        mock_app, mock_engine, mock_session_maker = _boot_doubles()

        with (
            patch("isekai_oracle.main.settings") as mock_settings,
            patch("isekai_oracle.main.create_db_engine", return_value=mock_engine),
            patch("isekai_oracle.main.create_session_maker", return_value=mock_session_maker),
            capture_logs(main_logger, logging.INFO) as records,
        ):
            mock_settings.validate_config.return_value = []
            mock_settings.db_pool_size = 5
            mock_settings.db_max_overflow = 10
            mock_settings.db_pool_timeout = 30
            mock_settings.db_pool_recycle = 1800
            mock_settings.db_pool_pre_ping = True
            mock_settings.database_url = "postgresql://user:pass@host/db"
            mock_settings.sqlalchemy_echo = False
            mock_settings.shutdown_drain_timeout_s = 5.0
            mock_settings.oracle_model_timeout_s = 300.0
            mock_settings.oracle_offer_deadline_s = 120.0

            async with lifespan(mock_app):
                pass

        (bounds,) = [record for record in records if "ORACLE_OFFER_DEADLINE_S" in record.getMessage()]
        message = bounds.getMessage()
        assert bounds.levelno == logging.INFO
        for expected in ("300.0", "120.0", "ORACLE_MODEL_TIMEOUT_S", "LISTENING_DEADLINE_MS", "poll headroom"):
            assert expected in message

    @pytest.mark.asyncio
    async def test_lifespan_startup_logs_the_invention_job_bound_once(self) -> None:
        """#861: the resolved bound, derived or explicit, is readable off any replica's startup log."""
        mock_app, mock_engine, mock_session_maker = _boot_doubles()

        with (
            patch("isekai_oracle.main.settings") as mock_settings,
            patch("isekai_oracle.main.invention_service.job_bound_s", return_value=1840.0),
            patch("isekai_oracle.main.create_db_engine", return_value=mock_engine),
            patch("isekai_oracle.main.create_session_maker", return_value=mock_session_maker),
            capture_logs(main_logger, logging.INFO) as records,
        ):
            mock_settings.validate_config.return_value = []
            mock_settings.db_pool_size = 5
            mock_settings.db_max_overflow = 10
            mock_settings.db_pool_timeout = 30
            mock_settings.db_pool_recycle = 1800
            mock_settings.db_pool_pre_ping = True
            mock_settings.database_url = "postgresql://user:pass@host/db"
            mock_settings.sqlalchemy_echo = False
            mock_settings.shutdown_drain_timeout_s = 5.0

            async with lifespan(mock_app):
                pass

        (bound,) = [record for record in records if INVENTION_JOB_BOUND_ENV in record.getMessage()]
        assert bound.levelno == logging.INFO
        assert "1840.0" in bound.getMessage()
        assert "ORACLE_OFFER_DEADLINE_S" not in bound.getMessage()

    @pytest.mark.asyncio
    async def test_lifespan_startup_logs_the_aux_job_bound_once(self) -> None:
        """#873: backfill, mining and taunt's resolved bound on a line of its own, apart from invention's."""
        mock_app, mock_engine, mock_session_maker = _boot_doubles()

        with (
            patch("isekai_oracle.main.settings") as mock_settings,
            patch("isekai_oracle.main.invention_service.job_bound_s", return_value=1840.0),
            patch("isekai_oracle.main.invention_service.aux_job_bound_s", return_value=935.0),
            patch("isekai_oracle.main.create_db_engine", return_value=mock_engine),
            patch("isekai_oracle.main.create_session_maker", return_value=mock_session_maker),
            capture_logs(main_logger, logging.INFO) as records,
        ):
            mock_settings.validate_config.return_value = []
            mock_settings.db_pool_size = 5
            mock_settings.db_max_overflow = 10
            mock_settings.db_pool_timeout = 30
            mock_settings.db_pool_recycle = 1800
            mock_settings.db_pool_pre_ping = True
            mock_settings.database_url = "postgresql://user:pass@host/db"
            mock_settings.sqlalchemy_echo = False
            mock_settings.shutdown_drain_timeout_s = 5.0

            async with lifespan(mock_app):
                pass

        (bound,) = [record for record in records if AUX_JOB_BOUND_ENV in record.getMessage()]
        assert bound.levelno == logging.INFO
        assert "935.0" in bound.getMessage()
        assert "unset derives it from ORACLE_MODEL_TIMEOUT_S" in bound.getMessage()
        assert INVENTION_JOB_BOUND_ENV not in bound.getMessage()
        assert "1840.0" not in bound.getMessage()
        (invention,) = [record for record in records if INVENTION_JOB_BOUND_ENV in record.getMessage()]
        assert AUX_JOB_BOUND_ENV not in invention.getMessage()

    @pytest.mark.asyncio
    async def test_lifespan_startup_logs_the_model_queue_caps_once_after_the_bounds(self) -> None:
        """#860: the three caps at INFO on their own line, which the bounds line's filter above never matches."""
        mock_app, mock_engine, mock_session_maker = _boot_doubles()

        with (
            patch("isekai_oracle.main.settings") as mock_settings,
            patch("isekai_oracle.main.create_db_engine", return_value=mock_engine),
            patch("isekai_oracle.main.create_session_maker", return_value=mock_session_maker),
            capture_logs(main_logger, logging.INFO) as records,
        ):
            mock_settings.validate_config.return_value = []
            mock_settings.db_pool_size = 5
            mock_settings.db_max_overflow = 10
            mock_settings.db_pool_timeout = 30
            mock_settings.db_pool_recycle = 1800
            mock_settings.db_pool_pre_ping = True
            mock_settings.database_url = "postgresql://user:pass@host/db"
            mock_settings.sqlalchemy_echo = False
            mock_settings.shutdown_drain_timeout_s = 5.0
            mock_settings.oracle_model_timeout_s = 300.0
            mock_settings.oracle_offer_deadline_s = 120.0
            mock_settings.oracle_max_background_jobs = 7
            mock_settings.oracle_max_jobs_per_actor = 3
            mock_settings.oracle_max_jobs_per_crossing = 4

            async with lifespan(mock_app):
                pass

        caps_index, caps = next(
            (index, record)
            for index, record in enumerate(records)
            if "ORACLE_MAX_BACKGROUND_JOBS=" in record.getMessage()
        )
        assert [record for record in records if "ORACLE_MAX_BACKGROUND_JOBS=" in record.getMessage()] == [caps]
        message = caps.getMessage()
        assert caps.levelno == logging.INFO
        for expected in (
            "ORACLE_MAX_BACKGROUND_JOBS=7",
            "ORACLE_MAX_JOBS_PER_ACTOR=3",
            "ORACLE_MAX_JOBS_PER_CROSSING=4",
            "per process",
            "player: jobs are never shed",
            "invention_job_shed",
            "activity_log",
        ):
            assert expected in message
        assert "ORACLE_OFFER_DEADLINE_S" not in message
        assert "Model call bounds:" in records[caps_index - 1].getMessage()

    @pytest.mark.asyncio
    async def test_lifespan_startup_logs_a_chat_backend_and_that_turns_skip_the_shared_slots(
        self, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        monkeypatch.setattr(settings, "oracle_model_mode", "live")
        monkeypatch.setattr(settings, "oracle_chat_model_base_url", "http://chat.test/v1")
        monkeypatch.setattr(settings, "oracle_chat_model_name", "gemma-chat")

        records = await _lifespan_records(oracle_model_timeout_s=300.0, oracle_offer_deadline_s=120.0)

        lines = [r for r in records if "Chat model:" in r.getMessage()]
        assert len(lines) == 1
        assert lines[0].levelno == logging.INFO
        message = lines[0].getMessage()
        for expected in ("http://chat.test/v1", "gemma-chat", "no shared model-call slot", "bounded at"):
            assert expected in message

    @pytest.mark.asyncio
    @pytest.mark.parametrize("mode", ["live", "recorded"])
    async def test_lifespan_startup_logs_that_turns_queue_when_there_is_no_chat_backend(
        self, monkeypatch: pytest.MonkeyPatch, mode: str
    ) -> None:
        """Recorded mode never has a chat backend, even with the settings present, and the line must say so."""
        monkeypatch.setattr(settings, "oracle_model_mode", mode)
        monkeypatch.setattr(settings, "oracle_chat_model_base_url", None if mode == "live" else "http://chat.test/v1")
        monkeypatch.setattr(settings, "oracle_chat_model_name", None if mode == "live" else "gemma-chat")

        records = await _lifespan_records(oracle_model_timeout_s=300.0, oracle_offer_deadline_s=120.0)

        lines = [r for r in records if "Chat model:" in r.getMessage()]
        assert len(lines) == 1
        assert "queue for a shared model-call slot" in lines[0].getMessage()
        assert "no shared model-call slot" not in lines[0].getMessage()

    @pytest.mark.asyncio
    @pytest.mark.parametrize(("requested", "effective"), [(5, 1), (0, 0)])
    async def test_lifespan_startup_logs_the_offer_slot_reserve_once_after_the_caps(
        self, requested: int, effective: int
    ) -> None:
        """#916: the raw setting and the clamped reserve the gate enforces, on a line of their own after the caps."""
        records = await _lifespan_records(
            oracle_model_timeout_s=300.0,
            oracle_offer_deadline_s=120.0,
            oracle_max_background_jobs=7,
            oracle_offer_reserved_slots=requested,
        )

        reserve_index, reserve = _the_reserve_line(records)
        caps_index = next(
            index for index, record in enumerate(records) if "ORACLE_MAX_BACKGROUND_JOBS=" in record.getMessage()
        )
        message = reserve.getMessage()
        assert reserve.levelno == logging.INFO
        for expected in (
            f"ORACLE_OFFER_RESERVED_SLOTS={requested}",
            f"effective {effective} of 2 slots",
            "per process",
            "clamped to slots-1",
            f"non-offer model calls hold at most {2 - effective}",
            invention_service.INVENTION_JOB_DEFERRED_EVENT,
        ):
            assert expected in message
        assert "ORACLE_OFFER_DEADLINE_S" not in message
        assert "ORACLE_MAX_BACKGROUND_JOBS=" not in message
        assert reserve_index > caps_index

    @pytest.mark.asyncio
    async def test_lifespan_startup_logs_the_reserve_when_the_mock_settings_never_set_it(self) -> None:
        """The MagicMock regression: an unset attribute is a ``MagicMock``, which the clamp coerces to 1."""
        records = await _lifespan_records()

        _, reserve = _the_reserve_line(records)
        assert "effective 1 of 2 slots" in reserve.getMessage()

    @pytest.mark.asyncio
    @pytest.mark.parametrize("gate", [True, False])
    async def test_lifespan_startup_logs_the_spawn_attributes_gate_once(self, gate: bool) -> None:
        """RFC 0012 A2: on and off replicas both say which way the producer gate is set."""
        mock_app, mock_engine, mock_session_maker = _boot_doubles()

        with (
            patch("isekai_oracle.main.settings") as mock_settings,
            patch("isekai_oracle.main.create_db_engine", return_value=mock_engine),
            patch("isekai_oracle.main.create_session_maker", return_value=mock_session_maker),
            capture_logs(main_logger, logging.INFO) as records,
        ):
            mock_settings.validate_config.return_value = []
            mock_settings.db_pool_size = 5
            mock_settings.db_max_overflow = 10
            mock_settings.db_pool_timeout = 30
            mock_settings.db_pool_recycle = 1800
            mock_settings.db_pool_pre_ping = True
            mock_settings.database_url = "postgresql://user:pass@host/db"
            mock_settings.sqlalchemy_echo = False
            mock_settings.shutdown_drain_timeout_s = 5.0
            mock_settings.oracle_model_timeout_s = 300.0
            mock_settings.oracle_offer_deadline_s = 120.0
            mock_settings.spawn_attributes = gate
            mock_settings.shape_effects = False

            async with lifespan(mock_app):
                pass

        (line,) = [record for record in records if "ISEKAI_SPAWN_ATTRIBUTES" in record.getMessage()]
        assert line.levelno == logging.INFO
        assert line.getMessage().endswith(f"ISEKAI_SPAWN_ATTRIBUTES={gate}")

    @pytest.mark.asyncio
    @pytest.mark.parametrize("gate", [True, False])
    async def test_lifespan_startup_logs_the_typed_effects_gate_once(self, gate: bool) -> None:
        """RFC 0012 A3: the typed-effects producer setting rides the one producer-gates line, beside A2's."""
        mock_app, mock_engine, mock_session_maker = _boot_doubles()

        with (
            patch("isekai_oracle.main.settings") as mock_settings,
            patch("isekai_oracle.main.create_db_engine", return_value=mock_engine),
            patch("isekai_oracle.main.create_session_maker", return_value=mock_session_maker),
            capture_logs(main_logger, logging.INFO) as records,
        ):
            mock_settings.validate_config.return_value = []
            mock_settings.db_pool_size = 5
            mock_settings.db_max_overflow = 10
            mock_settings.db_pool_timeout = 30
            mock_settings.db_pool_recycle = 1800
            mock_settings.db_pool_pre_ping = True
            mock_settings.database_url = "postgresql://user:pass@host/db"
            mock_settings.sqlalchemy_echo = False
            mock_settings.shutdown_drain_timeout_s = 5.0
            mock_settings.oracle_model_timeout_s = 300.0
            mock_settings.oracle_offer_deadline_s = 120.0
            mock_settings.spawn_attributes = not gate
            mock_settings.typed_effects = gate
            mock_settings.shape_effects = False

            async with lifespan(mock_app):
                pass

        (line,) = [record for record in records if "ISEKAI_TYPED_EFFECTS" in record.getMessage()]
        message = line.getMessage()
        assert line.levelno == logging.INFO
        assert f"ISEKAI_TYPED_EFFECTS={gate} " in message
        assert message.endswith(f"ISEKAI_SPAWN_ATTRIBUTES={not gate}")

    @pytest.mark.asyncio
    @pytest.mark.parametrize("gate", [True, False])
    async def test_lifespan_startup_logs_the_shape_effects_gate_once(self, gate: bool) -> None:
        """RFC 0012 A7: the shape-effects producer setting rides the same line; spawn stays last."""
        mock_app, mock_engine, mock_session_maker = _boot_doubles()

        with (
            patch("isekai_oracle.main.settings") as mock_settings,
            patch("isekai_oracle.main.create_db_engine", return_value=mock_engine),
            patch("isekai_oracle.main.create_session_maker", return_value=mock_session_maker),
            capture_logs(main_logger, logging.INFO) as records,
        ):
            mock_settings.validate_config.return_value = []
            mock_settings.db_pool_size = 5
            mock_settings.db_max_overflow = 10
            mock_settings.db_pool_timeout = 30
            mock_settings.db_pool_recycle = 1800
            mock_settings.db_pool_pre_ping = True
            mock_settings.database_url = "postgresql://user:pass@host/db"
            mock_settings.sqlalchemy_echo = False
            mock_settings.shutdown_drain_timeout_s = 5.0
            mock_settings.oracle_model_timeout_s = 300.0
            mock_settings.oracle_offer_deadline_s = 120.0
            mock_settings.spawn_attributes = not gate
            mock_settings.typed_effects = not gate
            mock_settings.shape_effects = gate

            async with lifespan(mock_app):
                pass

        (line,) = [record for record in records if "ISEKAI_SHAPE_EFFECTS" in record.getMessage()]
        message = line.getMessage()
        assert line.levelno == logging.INFO
        assert message == (
            f"Producer gates: ISEKAI_TYPED_EFFECTS={not gate} ISEKAI_SHAPE_EFFECTS={gate} "
            f"ISEKAI_SPAWN_ATTRIBUTES={not gate}"
        )
        assert message.endswith(f"ISEKAI_SPAWN_ATTRIBUTES={not gate}")

    @pytest.mark.asyncio
    async def test_lifespan_startup_raises_on_config_error(self) -> None:
        """Should raise ConfigurationError on invalid config."""
        mock_app = MagicMock()

        with patch("isekai_oracle.main.settings") as mock_settings:
            mock_settings.validate_config.side_effect = ConfigurationError("Invalid")

            with pytest.raises(ConfigurationError):
                async with lifespan(mock_app):
                    pass

    @pytest.mark.asyncio
    async def test_lifespan_startup_raises_on_db_connection_failure(self) -> None:
        """Should raise RuntimeError on database connection failure."""
        mock_app = MagicMock()
        mock_app.state = MagicMock()

        mock_engine = AsyncMock()

        # Make begin() raise an exception
        mock_engine.begin.side_effect = Exception("Connection refused")
        mock_engine.dispose = AsyncMock()

        with (
            patch("isekai_oracle.main.settings") as mock_settings,
            patch("isekai_oracle.main.create_db_engine", return_value=mock_engine),
            patch("isekai_oracle.main.create_session_maker"),
        ):
            mock_settings.validate_config.return_value = []
            mock_settings.db_pool_size = 5
            mock_settings.db_max_overflow = 10
            mock_settings.db_pool_timeout = 30
            mock_settings.db_pool_recycle = 1800
            mock_settings.db_pool_pre_ping = True
            mock_settings.database_url = "postgresql://user:pass@host/db"
            mock_settings.sqlalchemy_echo = False

            with pytest.raises(RuntimeError, match="Failed to connect to database"):
                async with lifespan(mock_app):
                    pass

    @pytest.mark.asyncio
    async def test_lifespan_startup_raises_on_motif_reload_failure(self) -> None:
        """Should raise RuntimeError if reloading motif tracker state fails."""
        mock_app = MagicMock()
        mock_app.state = MagicMock()

        mock_engine = AsyncMock()
        mock_engine.begin = MagicMock()

        mock_connection = AsyncMock()
        mock_connection.execute = AsyncMock()

        mock_context = AsyncMock()
        mock_context.__aenter__ = AsyncMock(return_value=mock_connection)
        mock_context.__aexit__ = AsyncMock(return_value=None)
        mock_engine.begin.return_value = mock_context
        mock_engine.dispose = AsyncMock()

        # The session maker's context manager itself raises, mimicking a
        # migration not yet applied or a transient DB blip during reload.
        mock_session_maker = MagicMock(side_effect=Exception("relation does not exist"))

        with (
            patch("isekai_oracle.main.settings") as mock_settings,
            patch("isekai_oracle.main.create_db_engine", return_value=mock_engine),
            patch("isekai_oracle.main.create_session_maker", return_value=mock_session_maker),
        ):
            mock_settings.validate_config.return_value = []
            mock_settings.db_pool_size = 5
            mock_settings.db_max_overflow = 10
            mock_settings.db_pool_timeout = 30
            mock_settings.db_pool_recycle = 1800
            mock_settings.db_pool_pre_ping = True
            mock_settings.database_url = "postgresql://user:pass@host/db"
            mock_settings.sqlalchemy_echo = False

            with pytest.raises(RuntimeError, match="Failed to reload motif tracker state"):
                async with lifespan(mock_app):
                    pass

    @pytest.mark.asyncio
    async def test_lifespan_swallows_a_redrive_failure_and_keeps_booting(self) -> None:
        """One undriveable invention job is a job, not a broken oracle -- boot must not stop for it."""
        mock_app, mock_engine, mock_session_maker = _boot_doubles()

        with (
            patch("isekai_oracle.main.settings") as mock_settings,
            patch("isekai_oracle.main.create_db_engine", return_value=mock_engine),
            patch("isekai_oracle.main.create_session_maker", return_value=mock_session_maker),
            patch(
                "isekai_oracle.main.invention_service.redrive_unfinished",
                AsyncMock(side_effect=RuntimeError("db blip")),
            ),
        ):
            mock_settings.validate_config.return_value = []
            mock_settings.db_pool_size = 5
            mock_settings.db_max_overflow = 10
            mock_settings.db_pool_timeout = 30
            mock_settings.db_pool_recycle = 1800
            mock_settings.db_pool_pre_ping = True
            mock_settings.database_url = "postgresql://user:pass@host/db"
            mock_settings.sqlalchemy_echo = False
            mock_settings.shutdown_drain_timeout_s = 5.0

            async with lifespan(mock_app):
                pass

            mock_engine.dispose.assert_called_once()

    @pytest.mark.asyncio
    async def test_lifespan_shutdown_swallows_a_drain_timeout_and_still_disposes_the_engine(self) -> None:
        """A drain that outlives the shutdown timeout must not stop the engine from being disposed."""
        mock_app, mock_engine, mock_session_maker = _boot_doubles()

        async def hang_past_the_timeout() -> None:
            await asyncio.sleep(10)

        with (
            patch("isekai_oracle.main.settings") as mock_settings,
            patch("isekai_oracle.main.create_db_engine", return_value=mock_engine),
            patch("isekai_oracle.main.create_session_maker", return_value=mock_session_maker),
            patch("isekai_oracle.main.invention_service.redrive_unfinished", AsyncMock(return_value=0)),
            patch("isekai_oracle.main.invention_service.drain_jobs", hang_past_the_timeout),
        ):
            mock_settings.validate_config.return_value = []
            mock_settings.db_pool_size = 5
            mock_settings.db_max_overflow = 10
            mock_settings.db_pool_timeout = 30
            mock_settings.db_pool_recycle = 1800
            mock_settings.db_pool_pre_ping = True
            mock_settings.database_url = "postgresql://user:pass@host/db"
            mock_settings.sqlalchemy_echo = False
            mock_settings.shutdown_drain_timeout_s = 0.05

            async with lifespan(mock_app):
                pass

            mock_engine.dispose.assert_called_once()

    @pytest.mark.asyncio
    async def test_lifespan_shutdown_drains_offer_stack_pricing(self) -> None:
        """RFC 0016 A1: the post-ready stack tasks finish, or are cancelled and logged, before the engine goes."""
        mock_app, mock_engine, mock_session_maker = _boot_doubles()
        drain = AsyncMock()

        with (
            patch("isekai_oracle.main.settings") as mock_settings,
            patch("isekai_oracle.main.create_db_engine", return_value=mock_engine),
            patch("isekai_oracle.main.create_session_maker", return_value=mock_session_maker),
            patch("isekai_oracle.main.invention_service.redrive_unfinished", AsyncMock(return_value=0)),
            patch("isekai_oracle.main.offer_service.drain_stack_pricing", drain),
        ):
            mock_settings.validate_config.return_value = []
            mock_settings.db_pool_size = 5
            mock_settings.db_max_overflow = 10
            mock_settings.db_pool_timeout = 30
            mock_settings.db_pool_recycle = 1800
            mock_settings.db_pool_pre_ping = True
            mock_settings.database_url = "postgresql://user:pass@host/db"
            mock_settings.sqlalchemy_echo = False
            mock_settings.shutdown_drain_timeout_s = 5.0

            async with lifespan(mock_app):
                drain.assert_not_awaited()

            drain.assert_awaited_once()
            mock_engine.dispose.assert_called_once()

    @pytest.mark.asyncio
    async def test_lifespan_shutdown_swallows_a_stack_drain_timeout_and_still_disposes_the_engine(self) -> None:
        mock_app, mock_engine, mock_session_maker = _boot_doubles()

        async def hang_past_the_timeout() -> None:
            await asyncio.sleep(10)

        with (
            patch("isekai_oracle.main.settings") as mock_settings,
            patch("isekai_oracle.main.create_db_engine", return_value=mock_engine),
            patch("isekai_oracle.main.create_session_maker", return_value=mock_session_maker),
            patch("isekai_oracle.main.invention_service.redrive_unfinished", AsyncMock(return_value=0)),
            patch("isekai_oracle.main.offer_service.drain_stack_pricing", hang_past_the_timeout),
        ):
            mock_settings.validate_config.return_value = []
            mock_settings.db_pool_size = 5
            mock_settings.db_max_overflow = 10
            mock_settings.db_pool_timeout = 30
            mock_settings.db_pool_recycle = 1800
            mock_settings.db_pool_pre_ping = True
            mock_settings.database_url = "postgresql://user:pass@host/db"
            mock_settings.sqlalchemy_echo = False
            mock_settings.shutdown_drain_timeout_s = 0.05

            async with lifespan(mock_app):
                pass

            mock_engine.dispose.assert_called_once()

    @pytest.mark.asyncio
    async def test_lifespan_continues_when_the_kind_check_outlasts_its_bound(self) -> None:
        """A row-kind count that never returns is a logged failure, never a boot that waits on it (#597)."""
        mock_app, mock_engine, mock_session_maker = _boot_doubles()
        redrive = AsyncMock(return_value=0)
        entered = False

        async def hang_past_the_bound(_session: object) -> dict[str, dict[str, int]]:
            await asyncio.sleep(10)
            return {}

        with (
            patch("isekai_oracle.main.settings") as mock_settings,
            patch("isekai_oracle.main.create_db_engine", return_value=mock_engine),
            patch("isekai_oracle.main.create_session_maker", return_value=mock_session_maker),
            patch("isekai_oracle.main.kind_boundary.unknown_kind_counts", hang_past_the_bound),
            patch("isekai_oracle.main.ROW_KIND_CHECK_TIMEOUT_SECONDS", 0.05),
            patch("isekai_oracle.main.invention_service.redrive_unfinished", redrive),
            capture_logs(main_logger, logging.ERROR) as records,
        ):
            mock_settings.validate_config.return_value = []
            mock_settings.db_pool_size = 5
            mock_settings.db_max_overflow = 10
            mock_settings.db_pool_timeout = 30
            mock_settings.db_pool_recycle = 1800
            mock_settings.db_pool_pre_ping = True
            mock_settings.database_url = "postgresql://user:pass@host/db"
            mock_settings.sqlalchemy_echo = False
            mock_settings.shutdown_drain_timeout_s = 5.0

            async with lifespan(mock_app):
                entered = True

            assert entered
            redrive.assert_awaited_once()
            [record] = records
            assert record.getMessage().startswith("row_kind_check_failed reason=timeout")
            assert logged_text(record, "reason") == "timeout"
            mock_engine.dispose.assert_called_once()

    @pytest.mark.asyncio
    async def test_lifespan_swallows_a_kind_check_failure_and_keeps_booting(self) -> None:
        """A row-kind count that raises is a logged failure, and the redrives still run (#597)."""
        mock_app, mock_engine, mock_session_maker = _boot_doubles()
        redrive = AsyncMock(return_value=0)
        entered = False

        with (
            patch("isekai_oracle.main.settings") as mock_settings,
            patch("isekai_oracle.main.create_db_engine", return_value=mock_engine),
            patch("isekai_oracle.main.create_session_maker", return_value=mock_session_maker),
            patch(
                "isekai_oracle.main.kind_boundary.unknown_kind_counts",
                AsyncMock(side_effect=RuntimeError("db blip")),
            ),
            patch("isekai_oracle.main.invention_service.redrive_unfinished", redrive),
            capture_logs(main_logger, logging.ERROR) as records,
        ):
            mock_settings.validate_config.return_value = []
            mock_settings.db_pool_size = 5
            mock_settings.db_max_overflow = 10
            mock_settings.db_pool_timeout = 30
            mock_settings.db_pool_recycle = 1800
            mock_settings.db_pool_pre_ping = True
            mock_settings.database_url = "postgresql://user:pass@host/db"
            mock_settings.sqlalchemy_echo = False
            mock_settings.shutdown_drain_timeout_s = 5.0

            async with lifespan(mock_app):
                entered = True

            assert entered
            redrive.assert_awaited_once()
            [record] = records
            assert record.getMessage().startswith("row_kind_check_failed reason=error")
            assert record.exc_info is not None
            mock_engine.dispose.assert_called_once()
