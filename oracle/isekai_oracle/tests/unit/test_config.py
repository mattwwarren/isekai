"""Tests for core configuration module.

Tests cover:
- JWT algorithm validation (field_validator)
- CORS allowed origins parsing and caching
- Configuration validation (auth, storage, production)
"""

from __future__ import annotations

from collections.abc import Callable

import pytest
from pydantic import ValidationError

from isekai_oracle.core.config import (
    AUX_JOB_BOUND_ENV,
    EFFECT_GATE_METADATA,
    EFFECTS_DEV_OPT_IN_ENV,
    INVENTION_JOB_BOUND_ENV,
    MIN_OFFER_DEADLINE_S,
    ConfigurationError,
    EffectGateMetadata,
    Settings,
)
from isekai_oracle.core.storage import StorageProvider
from isekai_oracle.services import offer_service

OPT_IN = EFFECTS_DEV_OPT_IN_ENV
LIVE = {"oracle_model_mode": "live", "oracle_model_base_url": "http://example.test/v1"}


class TestModelConfiguration:
    """Tests for live model request settings."""

    def test_live_model_timeout_defaults_to_five_minutes(
        self,
        test_settings_factory: Callable[..., Settings],
    ) -> None:
        settings = test_settings_factory()

        assert settings.oracle_model_timeout_s == 300.0

    def test_the_dominant_skip_defaults_to_three_refusals_and_a_six_hour_cooldown(
        self,
        test_settings_factory: Callable[..., Settings],
    ) -> None:
        settings = test_settings_factory()

        assert (settings.oracle_dominant_skip_after, settings.oracle_dominant_skip_cooldown_s) == (3, 21600.0)

    @pytest.mark.parametrize("env", ["ORACLE_DOMINANT_SKIP_AFTER=-1", "ORACLE_DOMINANT_SKIP_COOLDOWN_S=0"])
    def test_a_dominant_skip_setting_out_of_range_is_refused(self, monkeypatch: pytest.MonkeyPatch, env: str) -> None:
        name, value = env.split("=")
        monkeypatch.setenv(name, value)

        with pytest.raises(ValidationError):
            Settings()

    def test_the_persona_job_bound_defaults_to_two_minutes(
        self,
        test_settings_factory: Callable[..., Settings],
    ) -> None:
        settings = test_settings_factory()

        assert settings.persona_job_bound_s == 120.0

    def test_the_persona_job_bound_is_read_from_its_env_var(self, monkeypatch: pytest.MonkeyPatch) -> None:
        monkeypatch.setenv("ISEKAI_PERSONA_JOB_BOUND_S", "45.5")

        assert Settings().persona_job_bound_s == 45.5

    @pytest.mark.parametrize("bound", ["0", "-1"])
    def test_a_persona_job_bound_that_is_not_positive_is_refused(
        self, monkeypatch: pytest.MonkeyPatch, bound: str
    ) -> None:
        monkeypatch.setenv("ISEKAI_PERSONA_JOB_BOUND_S", bound)

        with pytest.raises(ValidationError):
            Settings()

    def test_the_invention_job_bound_is_unset_by_default(self) -> None:
        """#861: unset means derived from the model timeout at use, so the field itself holds no number."""
        assert Settings.model_fields["invention_job_bound_s"].default is None

    def test_the_invention_job_bound_is_read_from_its_env_var(self, monkeypatch: pytest.MonkeyPatch) -> None:
        monkeypatch.setenv(INVENTION_JOB_BOUND_ENV, "45.5")

        assert Settings().invention_job_bound_s == 45.5

    @pytest.mark.parametrize("bound", ["0", "-1"])
    def test_an_invention_job_bound_that_is_not_positive_is_refused(
        self, monkeypatch: pytest.MonkeyPatch, bound: str
    ) -> None:
        monkeypatch.setenv(INVENTION_JOB_BOUND_ENV, bound)

        with pytest.raises(ValidationError):
            Settings()

    def test_the_aux_job_bound_is_unset_by_default(self) -> None:
        """#873: unset means derived from the model timeout at use, as the invention bound is."""
        assert Settings.model_fields["aux_job_bound_s"].default is None

    def test_the_aux_job_bound_is_read_from_its_env_var(self, monkeypatch: pytest.MonkeyPatch) -> None:
        monkeypatch.setenv(AUX_JOB_BOUND_ENV, "45.5")

        assert Settings().aux_job_bound_s == 45.5

    @pytest.mark.parametrize("bound", ["0", "-1"])
    def test_an_aux_job_bound_that_is_not_positive_is_refused(
        self, monkeypatch: pytest.MonkeyPatch, bound: str
    ) -> None:
        monkeypatch.setenv(AUX_JOB_BOUND_ENV, bound)

        with pytest.raises(ValidationError):
            Settings()

    def test_rotation_moves_default_off(self, test_settings_factory: Callable[..., Settings]) -> None:
        """RFC 0010 A5: the rotation grammar's producer stays off until the operator turns it on."""
        settings = test_settings_factory()

        assert settings.rotation_moves is False

    @pytest.mark.parametrize(("raw", "expected"), [("true", True), ("1", True), ("false", False)])
    def test_rotation_moves_is_read_from_its_env_var(
        self, monkeypatch: pytest.MonkeyPatch, raw: str, expected: bool
    ) -> None:
        monkeypatch.setenv("ISEKAI_ROTATION_MOVES", raw)

        assert Settings().rotation_moves is expected

    def test_spawn_attributes_default_on(self) -> None:
        """RFC 0013 A1: generation derives attribute blocks unless ``ISEKAI_SPAWN_ATTRIBUTES=false``.

        Read off the field, not the live value, so a dev ``.env`` or CI env cannot move it.
        """
        assert Settings.model_fields["spawn_attributes"].default is True

    @pytest.mark.parametrize(
        ("raw", "expected"), [("true", True), ("1", True), ("false", False), ("0", False), ("False", False)]
    )
    def test_spawn_attributes_is_read_from_its_env_var(
        self, monkeypatch: pytest.MonkeyPatch, raw: str, expected: bool
    ) -> None:
        monkeypatch.setenv("ISEKAI_SPAWN_ATTRIBUTES", raw)

        assert Settings().spawn_attributes is expected

    def test_floor_points_default_off(self) -> None:
        """RFC 0021 A1: no floor spends a pool until every game applies the fields (D-POINTWRITER)."""
        assert Settings.model_fields["floor_points"].default is False

    @pytest.mark.parametrize(
        ("raw", "expected"), [("true", True), ("1", True), ("false", False), ("0", False), ("False", False)]
    )
    def test_floor_points_is_read_from_its_env_var(
        self, monkeypatch: pytest.MonkeyPatch, raw: str, expected: bool
    ) -> None:
        monkeypatch.setenv("ISEKAI_FLOOR_POINTS", raw)

        assert Settings().floor_points is expected

    def test_typed_effects_default_off(self, test_settings_factory: Callable[..., Settings]) -> None:
        """RFC 0012 A3: the model is offered no damage_type until the operator turns the producer on."""
        settings = test_settings_factory()

        assert settings.typed_effects is False

    @pytest.mark.parametrize(("raw", "expected"), [("true", True), ("1", True), ("false", False)])
    def test_typed_effects_is_read_from_its_env_var(
        self, monkeypatch: pytest.MonkeyPatch, raw: str, expected: bool
    ) -> None:
        monkeypatch.setenv("ISEKAI_TYPED_EFFECTS", raw)

        assert Settings().typed_effects is expected

    def test_shape_effects_default_off(self, test_settings_factory: Callable[..., Settings]) -> None:
        """RFC 0012 A7: the model is offered no shape until the operator turns the producer on."""
        settings = test_settings_factory()

        assert settings.shape_effects is False

    @pytest.mark.parametrize(("raw", "expected"), [("true", True), ("1", True), ("false", False)])
    def test_shape_effects_is_read_from_its_env_var(
        self, monkeypatch: pytest.MonkeyPatch, raw: str, expected: bool
    ) -> None:
        monkeypatch.setenv("ISEKAI_SHAPE_EFFECTS", raw)

        assert Settings().shape_effects is expected

    def test_shape_effects_in_recorded_mode_does_not_raise_at_construction(
        self, test_settings_factory: Callable[..., Settings]
    ) -> None:
        """The refusal is ``validate_config``'s, at startup; building ``Settings`` itself never raises."""
        settings = test_settings_factory(shape_effects=True, oracle_model_mode="recorded")

        assert settings.shape_effects is True

    def test_balance_gate_defaults_to_enforce(self, test_settings_factory: Callable[..., Settings]) -> None:
        """#607: a balance verdict refuses unless the operator says it only records."""
        settings = test_settings_factory()

        assert settings.balance_gate == "enforce"

    def test_balance_gate_is_read_from_its_env_var(self, monkeypatch: pytest.MonkeyPatch) -> None:
        monkeypatch.setenv("ISEKAI_BALANCE_GATE", "record")

        assert Settings().balance_gate == "record"

    def test_a_balance_gate_outside_the_two_values_is_refused(self, monkeypatch: pytest.MonkeyPatch) -> None:
        monkeypatch.setenv("ISEKAI_BALANCE_GATE", "off")

        with pytest.raises(ValidationError):
            Settings()

    def test_the_offer_deadline_defaults_to_fifty_five_seconds(self) -> None:
        """#663: read off the field, not the live value, so a dev ``.env`` or CI env cannot move it."""
        assert Settings.model_fields["oracle_offer_deadline_s"].default == 55.0

    def test_the_default_offer_deadline_sits_under_the_games_listening_window(self) -> None:
        """The game's ``LISTENING_DEADLINE_MS`` is 60 000 (``game/run/run_level_up.gd``); the default answers first."""
        assert 40 < Settings.model_fields["oracle_offer_deadline_s"].default < 60

    def test_the_offer_deadline_is_read_from_its_env_var(self, monkeypatch: pytest.MonkeyPatch) -> None:
        monkeypatch.setenv("ORACLE_OFFER_DEADLINE_S", "300")

        assert Settings().oracle_offer_deadline_s == 300.0

    @pytest.mark.parametrize("deadline", ["0", "-1", "0.24"])
    def test_an_offer_deadline_under_one_poll_is_refused(self, monkeypatch: pytest.MonkeyPatch, deadline: str) -> None:
        monkeypatch.setenv("ORACLE_OFFER_DEADLINE_S", deadline)

        with pytest.raises(ValidationError):
            Settings()

    def test_an_offer_deadline_of_exactly_one_poll_is_accepted(self, monkeypatch: pytest.MonkeyPatch) -> None:
        monkeypatch.setenv("ORACLE_OFFER_DEADLINE_S", "0.25")

        assert Settings().oracle_offer_deadline_s == 0.25

    def test_the_offer_deadline_floor_is_the_collection_poll(self) -> None:
        """Config cannot import ``offer_service`` (a cycle through ``invention.service``), so this pins the two."""
        assert MIN_OFFER_DEADLINE_S == offer_service.OFFER_POLL_INTERVAL_S

    def test_settings_with_a_short_model_timeout_still_construct(self) -> None:
        """The ceiling is a startup check, not a construction-time validator."""
        assert Settings(ORACLE_MODEL_TIMEOUT_S=45.0).oracle_model_timeout_s == 45.0


QUEUE_CAPS = [
    ("oracle_max_background_jobs", "ORACLE_MAX_BACKGROUND_JOBS", 6),
    ("oracle_max_jobs_per_actor", "ORACLE_MAX_JOBS_PER_ACTOR", 2),
    ("oracle_max_jobs_per_crossing", "ORACLE_MAX_JOBS_PER_CROSSING", 2),
]


class TestModelQueueCaps:
    """The three caps on non-player invention work (#860): read at call time, at least one, per process."""

    @pytest.mark.parametrize(("field", "env", "default"), QUEUE_CAPS)
    def test_each_default_is_read_off_the_field(self, field: str, env: str, default: int) -> None:
        """Off the field, not the live value, so a dev ``.env`` or CI env cannot move it."""
        assert Settings.model_fields[field].default == default
        assert Settings.model_fields[field].alias == env

    @pytest.mark.parametrize(("field", "env", "default"), QUEUE_CAPS)
    def test_each_description_says_per_process_and_names_the_exemption(
        self, field: str, env: str, default: int
    ) -> None:
        description = Settings.model_fields[field].description
        assert description is not None
        assert "per process" in description
        assert "non-player invention jobs only; `player:` jobs are never shed" in description

    @pytest.mark.parametrize(("field", "env", "default"), QUEUE_CAPS)
    def test_each_is_read_from_its_env_var(
        self, monkeypatch: pytest.MonkeyPatch, field: str, env: str, default: int
    ) -> None:
        monkeypatch.setenv(env, str(default + 5))

        assert getattr(Settings(), field) == default + 5

    @pytest.mark.parametrize(("field", "env", "default"), QUEUE_CAPS)
    @pytest.mark.parametrize("value", ["0", "-1", "many"])
    def test_zero_negative_and_non_integer_values_are_refused(
        self, monkeypatch: pytest.MonkeyPatch, field: str, env: str, default: int, value: str
    ) -> None:
        monkeypatch.setenv(env, value)

        with pytest.raises(ValidationError):
            Settings()


class TestOfferReservedSlots:
    """The model-call slots held back for level-up offer candidates (#916): default 1, 0 allowed, never negative."""

    FIELD = "oracle_offer_reserved_slots"
    ENV = "ORACLE_OFFER_RESERVED_SLOTS"

    def test_the_default_is_one_read_off_the_field(self) -> None:
        """Off the field, not the live value, so a dev ``.env`` or the autouse test pin cannot move it."""
        assert Settings.model_fields[self.FIELD].default == 1
        assert Settings.model_fields[self.FIELD].alias == self.ENV

    @pytest.mark.parametrize("value", [0, 1, 3])
    def test_it_is_read_from_its_env_var_and_zero_is_allowed(
        self, monkeypatch: pytest.MonkeyPatch, value: int
    ) -> None:
        monkeypatch.setenv(self.ENV, str(value))

        assert Settings().oracle_offer_reserved_slots == value

    @pytest.mark.parametrize("value", ["-1", "many"])
    def test_negative_and_non_integer_values_are_refused(self, monkeypatch: pytest.MonkeyPatch, value: str) -> None:
        monkeypatch.setenv(self.ENV, value)

        with pytest.raises(ValidationError):
            Settings()

    def test_the_description_names_the_clamp_the_standing_cost_and_the_escape_hatch(self) -> None:
        description = Settings.model_fields[self.FIELD].description
        assert description is not None
        for expected in (
            "per process",
            "Clamped to the slot count minus 1",
            "even with no offer pending",
            "0 restores the old reorder-only behaviour",
        ):
            assert expected in description


class TestJwtAlgorithmValidator:
    """Tests for JWT algorithm validation."""

    def test_valid_rs256(self, test_settings_factory: Callable[..., Settings]) -> None:
        """RS256 algorithm should be accepted."""
        settings = test_settings_factory(jwt_algorithm="RS256")

        assert settings.jwt_algorithm == "RS256"

    def test_valid_es256(self, test_settings_factory: Callable[..., Settings]) -> None:
        """ES256 (ECDSA) algorithm should be accepted."""
        settings = test_settings_factory(jwt_algorithm="ES256")

        assert settings.jwt_algorithm == "ES256"

    def test_valid_ps256(self, test_settings_factory: Callable[..., Settings]) -> None:
        """PS256 (RSA-PSS) algorithm should be accepted."""
        settings = test_settings_factory(jwt_algorithm="PS256")

        assert settings.jwt_algorithm == "PS256"

    def test_invalid_hs256_rejected(self, monkeypatch: pytest.MonkeyPatch) -> None:
        """HS256 (symmetric) algorithm should be rejected."""
        monkeypatch.setenv("JWT_ALGORITHM", "HS256")

        with pytest.raises(ValidationError) as exc_info:
            Settings()

        assert "JWT algorithm" in str(exc_info.value)

    def test_invalid_algorithm_rejected(self, monkeypatch: pytest.MonkeyPatch) -> None:
        """Arbitrary invalid algorithm should be rejected."""
        monkeypatch.setenv("JWT_ALGORITHM", "INVALID")

        with pytest.raises(ValidationError) as exc_info:
            Settings()

        assert "JWT algorithm" in str(exc_info.value)

    def test_all_valid_rsa_algorithms(
        self,
        test_settings_factory: Callable[..., Settings],
    ) -> None:
        """All RSA algorithm variants should be accepted."""
        rsa_algorithms = ["RS256", "RS384", "RS512"]

        for algo in rsa_algorithms:
            settings = test_settings_factory(jwt_algorithm=algo)
            assert settings.jwt_algorithm == algo

    def test_all_valid_ecdsa_algorithms(
        self,
        test_settings_factory: Callable[..., Settings],
    ) -> None:
        """All ECDSA algorithm variants should be accepted."""
        ecdsa_algorithms = ["ES256", "ES384", "ES512"]

        for algo in ecdsa_algorithms:
            settings = test_settings_factory(jwt_algorithm=algo)
            assert settings.jwt_algorithm == algo

    def test_all_valid_rsapss_algorithms(
        self,
        test_settings_factory: Callable[..., Settings],
    ) -> None:
        """All RSA-PSS algorithm variants should be accepted."""
        rsapss_algorithms = ["PS256", "PS384", "PS512"]

        for algo in rsapss_algorithms:
            settings = test_settings_factory(jwt_algorithm=algo)
            assert settings.jwt_algorithm == algo


class TestCorsAllowedOrigins:
    """Tests for CORS allowed origins property."""

    def test_parses_comma_separated_string(
        self,
        test_settings_factory: Callable[..., Settings],
    ) -> None:
        """Comma-separated string should be parsed into list."""
        settings = test_settings_factory(
            cors_allowed_origins_raw="http://a.com,http://b.com,http://c.com",
        )

        result = settings.cors_allowed_origins

        assert result == ["http://a.com", "http://b.com", "http://c.com"]

    def test_handles_list_input(
        self,
        test_settings_factory: Callable[..., Settings],
    ) -> None:
        """List input should be returned as-is."""
        origins = ["http://a.com", "http://b.com"]
        settings = test_settings_factory(cors_allowed_origins_raw=origins)

        result = settings.cors_allowed_origins

        assert result == origins

    def test_strips_whitespace(
        self,
        test_settings_factory: Callable[..., Settings],
    ) -> None:
        """Whitespace around origins should be stripped."""
        settings = test_settings_factory(
            cors_allowed_origins_raw="  http://a.com  ,  http://b.com  ",
        )

        result = settings.cors_allowed_origins

        assert result == ["http://a.com", "http://b.com"]

    def test_caches_result(
        self,
        test_settings_factory: Callable[..., Settings],
    ) -> None:
        """Parsed result should be cached for performance."""
        settings = test_settings_factory(cors_allowed_origins_raw="http://a.com")

        first = settings.cors_allowed_origins
        second = settings.cors_allowed_origins

        # Same object reference indicates caching
        assert first is second

    def test_empty_entries_filtered(
        self,
        test_settings_factory: Callable[..., Settings],
    ) -> None:
        """Empty entries from trailing commas should be filtered."""
        settings = test_settings_factory(
            cors_allowed_origins_raw="http://a.com,,http://b.com,",
        )

        result = settings.cors_allowed_origins

        assert result == ["http://a.com", "http://b.com"]


class TestValidateConfig:
    """Tests for validate_config method."""

    def test_valid_config_returns_empty_warnings(
        self,
        test_settings_factory: Callable[..., Settings],
    ) -> None:
        """Valid minimal configuration should return empty warnings list."""
        settings = test_settings_factory(
            database_url="postgresql+asyncpg://app:app@localhost:5432/app",
            auth_provider_type="none",
            storage_provider=StorageProvider.LOCAL,
        )

        warnings = settings.validate_config()

        assert isinstance(warnings, list)
        assert len(warnings) == 0

    def test_empty_oracle_token_warns(
        self,
        test_settings_factory: Callable[..., Settings],
    ) -> None:
        """An open floor API is a local-dev convenience that must announce itself."""
        settings = test_settings_factory(oracle_token="")

        warnings = settings.validate_config()

        assert any("ORACLE_TOKEN" in warning for warning in warnings)

    def test_nonempty_oracle_token_does_not_warn(
        self,
        test_settings_factory: Callable[..., Settings],
    ) -> None:
        settings = test_settings_factory(oracle_token="a-shared-secret")

        warnings = settings.validate_config()

        assert not any("ORACLE_TOKEN" in warning for warning in warnings)

    def test_missing_database_url_raises(
        self,
        test_settings_factory: Callable[..., Settings],
    ) -> None:
        """Empty database URL should raise ConfigurationError."""
        settings = test_settings_factory(database_url="")

        with pytest.raises(ConfigurationError) as exc_info:
            settings.validate_config()

        assert "DATABASE_URL" in str(exc_info.value)

    @pytest.mark.parametrize(
        "chat",
        [
            {"oracle_chat_model_base_url": "http://chat.test/v1"},
            {"oracle_chat_model_name": "google/gemma-4-12b-qat"},
        ],
    )
    def test_a_chat_endpoint_without_its_model_id_or_the_reverse_is_refused(
        self, test_settings_factory: Callable[..., Settings], chat: dict[str, str]
    ) -> None:
        settings = test_settings_factory(**LIVE, **chat)

        with pytest.raises(ConfigurationError, match="ORACLE_CHAT_MODEL_BASE_URL and ORACLE_CHAT_MODEL_NAME"):
            settings.validate_config()

    def test_a_chat_endpoint_with_its_model_id_is_accepted_and_unset_is_the_default(
        self, test_settings_factory: Callable[..., Settings]
    ) -> None:
        assert test_settings_factory(**LIVE).oracle_chat_model_base_url is None
        both = test_settings_factory(
            **LIVE,
            oracle_chat_model_base_url="http://chat.test/v1",
            oracle_chat_model_name="google/gemma-4-12b-qat",
        )

        both.validate_config()

    def test_auth_provider_requires_url(
        self,
        test_settings_factory: Callable[..., Settings],
    ) -> None:
        """Auth provider without URL should raise ConfigurationError."""
        settings = test_settings_factory(
            auth_provider_type="ory",
            auth_provider_url=None,
        )

        with pytest.raises(ConfigurationError) as exc_info:
            settings.validate_config()

        assert "AUTH_PROVIDER_URL" in str(exc_info.value)

    def test_auth_provider_requires_issuer(
        self,
        test_settings_factory: Callable[..., Settings],
    ) -> None:
        """Auth provider without issuer should raise ConfigurationError."""
        settings = test_settings_factory(
            auth_provider_type="ory",
            auth_provider_url="https://auth.example.com",
            auth_provider_issuer=None,
        )

        with pytest.raises(ConfigurationError) as exc_info:
            settings.validate_config()

        assert "AUTH_PROVIDER_ISSUER" in str(exc_info.value)

    def test_azure_storage_requires_container(
        self,
        test_settings_factory: Callable[..., Settings],
    ) -> None:
        """Azure storage without container should raise ConfigurationError."""
        settings = test_settings_factory(
            storage_provider=StorageProvider.AZURE,
            storage_azure_container=None,
            storage_azure_connection_string="connection-string",
        )

        with pytest.raises(ConfigurationError) as exc_info:
            settings.validate_config()

        assert "STORAGE_AZURE_CONTAINER" in str(exc_info.value)

    def test_azure_storage_requires_connection_string(
        self,
        test_settings_factory: Callable[..., Settings],
    ) -> None:
        """Azure storage without connection string should raise ConfigurationError."""
        settings = test_settings_factory(
            storage_provider=StorageProvider.AZURE,
            storage_azure_container="container",
            storage_azure_connection_string=None,
        )

        with pytest.raises(ConfigurationError) as exc_info:
            settings.validate_config()

        assert "STORAGE_AZURE_CONNECTION_STRING" in str(exc_info.value)

    def test_aws_storage_requires_bucket(
        self,
        test_settings_factory: Callable[..., Settings],
    ) -> None:
        """AWS S3 storage without bucket should raise ConfigurationError."""
        settings = test_settings_factory(
            storage_provider=StorageProvider.AWS_S3,
            storage_aws_bucket=None,
            storage_aws_region="us-east-1",
        )

        with pytest.raises(ConfigurationError) as exc_info:
            settings.validate_config()

        assert "STORAGE_AWS_BUCKET" in str(exc_info.value)

    def test_aws_storage_requires_region(
        self,
        test_settings_factory: Callable[..., Settings],
    ) -> None:
        """AWS S3 storage without region should raise ConfigurationError."""
        settings = test_settings_factory(
            storage_provider=StorageProvider.AWS_S3,
            storage_aws_bucket="bucket",
            storage_aws_region=None,
        )

        with pytest.raises(ConfigurationError) as exc_info:
            settings.validate_config()

        assert "STORAGE_AWS_REGION" in str(exc_info.value)

    def test_gcs_storage_requires_bucket(
        self,
        test_settings_factory: Callable[..., Settings],
    ) -> None:
        """GCS storage without bucket should raise ConfigurationError."""
        settings = test_settings_factory(
            storage_provider=StorageProvider.GCS,
            storage_gcs_bucket=None,
            storage_gcs_project_id="project-id",
        )

        with pytest.raises(ConfigurationError) as exc_info:
            settings.validate_config()

        assert "STORAGE_GCS_BUCKET" in str(exc_info.value)

    def test_gcs_storage_requires_project_id(
        self,
        test_settings_factory: Callable[..., Settings],
    ) -> None:
        """GCS storage without project ID should raise ConfigurationError."""
        settings = test_settings_factory(
            storage_provider=StorageProvider.GCS,
            storage_gcs_bucket="bucket",
            storage_gcs_project_id=None,
        )

        with pytest.raises(ConfigurationError) as exc_info:
            settings.validate_config()

        assert "STORAGE_GCS_PROJECT_ID" in str(exc_info.value)

    def test_production_localhost_cors_warning(
        self,
        test_settings_factory: Callable[..., Settings],
    ) -> None:
        """Production with localhost CORS should return warning."""
        settings = test_settings_factory(
            environment="production",
            cors_allowed_origins_raw="http://localhost:3000",
        )

        warnings = settings.validate_config()

        assert any("localhost" in w for w in warnings)

    def test_production_wildcard_cors_warning(
        self,
        test_settings_factory: Callable[..., Settings],
    ) -> None:
        """Production with wildcard CORS should return warning."""
        settings = test_settings_factory(
            environment="production",
            cors_allowed_origins_raw=["*"],
        )

        warnings = settings.validate_config()

        assert any("wildcard" in w.lower() or "localhost" in w.lower() for w in warnings)

    def test_production_sqlalchemy_echo_warning(
        self,
        test_settings_factory: Callable[..., Settings],
    ) -> None:
        """Production with SQLAlchemy echo enabled should return warning."""
        settings = test_settings_factory(
            environment="production",
            cors_allowed_origins_raw="https://example.com",
            sqlalchemy_echo=True,
        )

        warnings = settings.validate_config()

        assert any("SQLALCHEMY_ECHO" in w for w in warnings)

    def test_production_without_oracle_token_raises(
        self,
        test_settings_factory: Callable[..., Settings],
    ) -> None:
        """An unset ORACLE_TOKEN in production means zero live access control, not a warning."""
        settings = test_settings_factory(
            environment="production",
            cors_allowed_origins_raw="https://example.com",
            oracle_token="",
        )

        with pytest.raises(ConfigurationError) as exc_info:
            settings.validate_config()

        assert "ORACLE_TOKEN" in str(exc_info.value)

    def test_production_without_oracle_token_does_not_also_warn(
        self,
        test_settings_factory: Callable[..., Settings],
    ) -> None:
        """The dev/test warning and the production error are mutually exclusive."""
        settings = test_settings_factory(
            environment="production",
            cors_allowed_origins_raw="https://example.com",
            oracle_token="a-shared-secret",
        )

        warnings = settings.validate_config()

        assert not any("ORACLE_TOKEN" in w for w in warnings)

    @pytest.mark.parametrize("environment", ["test", "local", "staging"])
    def test_record_balance_gate_warns_outside_production(
        self,
        test_settings_factory: Callable[..., Settings],
        environment: str,
    ) -> None:
        """A gate that only records is a tuning aid, and it must announce itself at startup."""
        settings = test_settings_factory(environment=environment, balance_gate="record")

        warnings = settings.validate_config()

        assert any("ISEKAI_BALANCE_GATE" in warning for warning in warnings)

    def test_enforce_balance_gate_does_not_warn(
        self,
        test_settings_factory: Callable[..., Settings],
    ) -> None:
        settings = test_settings_factory(balance_gate="enforce")

        warnings = settings.validate_config()

        assert not any("ISEKAI_BALANCE_GATE" in warning for warning in warnings)

    def test_production_with_record_balance_gate_raises(
        self,
        test_settings_factory: Callable[..., Settings],
    ) -> None:
        """Production never serves a skill the balance check refused."""
        settings = test_settings_factory(
            environment="production",
            cors_allowed_origins_raw="https://example.com",
            balance_gate="record",
        )

        with pytest.raises(ConfigurationError) as exc_info:
            settings.validate_config()

        assert "ISEKAI_BALANCE_GATE" in str(exc_info.value)

    def test_production_with_record_balance_gate_is_reported_once(
        self,
        test_settings_factory: Callable[..., Settings],
    ) -> None:
        """The dev/test warning and the production error are mutually exclusive: one report, not two."""
        settings = test_settings_factory(
            environment="production",
            cors_allowed_origins_raw="https://example.com",
            balance_gate="record",
        )

        with pytest.raises(ConfigurationError) as exc_info:
            settings.validate_config()

        assert str(exc_info.value).count("ISEKAI_BALANCE_GATE") == 1

    def test_production_enforce_is_clean(
        self,
        test_settings_factory: Callable[..., Settings],
    ) -> None:
        settings = test_settings_factory(
            environment="production",
            cors_allowed_origins_raw="https://example.com",
            balance_gate="enforce",
        )

        warnings = settings.validate_config()

        assert not any("ISEKAI_BALANCE_GATE" in warning for warning in warnings)

    def test_an_offer_deadline_equal_to_the_model_timeout_passes(self, monkeypatch: pytest.MonkeyPatch) -> None:
        """#663: the ceiling is inclusive, so 300 s sits exactly at the default 300 s model timeout."""
        monkeypatch.delenv("ORACLE_MODEL_TIMEOUT_S", raising=False)
        monkeypatch.setenv("ORACLE_OFFER_DEADLINE_S", "300")

        Settings().validate_config()

    def test_an_offer_deadline_over_the_model_timeout_raises(self, monkeypatch: pytest.MonkeyPatch) -> None:
        """An env-sourced deadline counts as set explicitly, so the ceiling applies to it."""
        monkeypatch.delenv("ORACLE_MODEL_TIMEOUT_S", raising=False)
        monkeypatch.setenv("ORACLE_OFFER_DEADLINE_S", "300.5")

        with pytest.raises(ConfigurationError, match="ORACLE_OFFER_DEADLINE_S") as exc_info:
            Settings().validate_config()

        message = str(exc_info.value)
        assert "ORACLE_MODEL_TIMEOUT_S" in message
        assert "300.5" in message
        assert "300.0" in message

    def test_an_unset_offer_deadline_ignores_a_short_model_timeout(self, monkeypatch: pytest.MonkeyPatch) -> None:
        """Default behaviour is unchanged: the 55 s default is not checked against a model timeout under it."""
        monkeypatch.delenv("ORACLE_OFFER_DEADLINE_S", raising=False)
        monkeypatch.setenv("ORACLE_MODEL_TIMEOUT_S", "45")

        warnings = Settings().validate_config()

        assert not any("ORACLE_OFFER_DEADLINE_S" in warning for warning in warnings)

    def test_an_offer_deadline_under_a_short_model_timeout_passes(self, monkeypatch: pytest.MonkeyPatch) -> None:
        monkeypatch.setenv("ORACLE_MODEL_TIMEOUT_S", "45")
        monkeypatch.setenv("ORACLE_OFFER_DEADLINE_S", "40")

        Settings().validate_config()

    def test_an_offer_deadline_over_a_short_model_timeout_raises(self, monkeypatch: pytest.MonkeyPatch) -> None:
        monkeypatch.setenv("ORACLE_MODEL_TIMEOUT_S", "45")
        monkeypatch.setenv("ORACLE_OFFER_DEADLINE_S", "60")

        with pytest.raises(ConfigurationError, match="ORACLE_OFFER_DEADLINE_S"):
            Settings().validate_config()

    def test_an_invention_job_bound_under_the_model_timeout_raises(self, monkeypatch: pytest.MonkeyPatch) -> None:
        """#861: an explicit bound must cover at least one model call, and the message names both settings."""
        monkeypatch.setenv("ORACLE_MODEL_TIMEOUT_S", "300")
        monkeypatch.setenv(INVENTION_JOB_BOUND_ENV, "299.5")

        with pytest.raises(ConfigurationError, match=INVENTION_JOB_BOUND_ENV) as exc_info:
            Settings().validate_config()

        message = str(exc_info.value)
        assert "ORACLE_MODEL_TIMEOUT_S" in message
        assert "299.5" in message
        assert "300.0" in message

    def test_an_invention_job_bound_equal_to_the_model_timeout_passes(self, monkeypatch: pytest.MonkeyPatch) -> None:
        monkeypatch.setenv("ORACLE_MODEL_TIMEOUT_S", "300")
        monkeypatch.setenv(INVENTION_JOB_BOUND_ENV, "300")

        Settings().validate_config()

    def test_an_unset_invention_job_bound_ignores_a_long_model_timeout(self, monkeypatch: pytest.MonkeyPatch) -> None:
        """The derived default follows the timeout, so there is nothing to check and nothing to warn about."""
        monkeypatch.delenv(INVENTION_JOB_BOUND_ENV, raising=False)
        monkeypatch.setenv("ORACLE_MODEL_TIMEOUT_S", "600")

        warnings = Settings().validate_config()

        assert not any(INVENTION_JOB_BOUND_ENV in warning for warning in warnings)

    def test_an_aux_job_bound_under_the_model_timeout_raises(self, monkeypatch: pytest.MonkeyPatch) -> None:
        """#873: an explicit aux bound must cover one model call too, and the message names both settings."""
        monkeypatch.setenv("ORACLE_MODEL_TIMEOUT_S", "300")
        monkeypatch.setenv(AUX_JOB_BOUND_ENV, "299.5")

        with pytest.raises(ConfigurationError, match=AUX_JOB_BOUND_ENV) as exc_info:
            Settings().validate_config()

        message = str(exc_info.value)
        assert "ORACLE_MODEL_TIMEOUT_S" in message
        assert "299.5" in message
        assert "300.0" in message

    def test_an_aux_job_bound_equal_to_the_model_timeout_passes(self, monkeypatch: pytest.MonkeyPatch) -> None:
        monkeypatch.setenv("ORACLE_MODEL_TIMEOUT_S", "300")
        monkeypatch.setenv(AUX_JOB_BOUND_ENV, "300")

        Settings().validate_config()

    def test_an_unset_aux_job_bound_ignores_a_long_model_timeout(self, monkeypatch: pytest.MonkeyPatch) -> None:
        monkeypatch.delenv(AUX_JOB_BOUND_ENV, raising=False)
        monkeypatch.setenv("ORACLE_MODEL_TIMEOUT_S", "600")

        warnings = Settings().validate_config()

        assert not any(AUX_JOB_BOUND_ENV in warning for warning in warnings)

    def test_typed_effects_in_recorded_mode_refuses_to_start(
        self, test_settings_factory: Callable[..., Settings]
    ) -> None:
        """RFC 0012 A3: the flag-on prompt has no recording, so recorded mode would miss every skill fixture."""
        settings = test_settings_factory(typed_effects=True, oracle_model_mode="recorded")

        with pytest.raises(ConfigurationError, match="ISEKAI_TYPED_EFFECTS") as exc_info:
            settings.validate_config()

        assert "ORACLE_MODEL_MODE" in str(exc_info.value)

    def test_recorded_mode_with_typed_effects_off_starts(self, test_settings_factory: Callable[..., Settings]) -> None:
        settings = test_settings_factory(typed_effects=False, oracle_model_mode="recorded")

        assert settings.validate_config() == []

    def test_shape_effects_in_recorded_mode_refuses_to_start(
        self, test_settings_factory: Callable[..., Settings]
    ) -> None:
        """RFC 0012 A7: the flag-on prompt has no recording, so recorded mode would miss every skill fixture."""
        settings = test_settings_factory(shape_effects=True, oracle_model_mode="recorded")

        with pytest.raises(ConfigurationError, match="ISEKAI_SHAPE_EFFECTS") as exc_info:
            settings.validate_config()

        assert "ORACLE_MODEL_MODE" in str(exc_info.value)

    def test_effect_gates_off_in_live_mode_do_not_warn_or_refuse(
        self, test_settings_factory: Callable[..., Settings]
    ) -> None:
        """Flags off: no change at all, with or without the opt-in, in any environment."""
        for opt_in in (False, True):
            for environment in ("local", "production"):
                settings = test_settings_factory(environment=environment, effects_dev_opt_in=opt_in, **LIVE)

                warnings = settings.validate_config()

                assert not any(
                    OPT_IN in w or "ISEKAI_TYPED_EFFECTS" in w or "ISEKAI_SHAPE_EFFECTS" in w for w in warnings
                )

    @pytest.mark.parametrize("environment", ["local", "production"])
    @pytest.mark.parametrize("gate", EFFECT_GATE_METADATA)
    def test_effect_gate_in_live_mode_without_the_opt_in_is_refused(
        self,
        test_settings_factory: Callable[..., Settings],
        environment: str,
        gate: EffectGateMetadata,
    ) -> None:
        """Nothing relaxes without the explicit opt-in; the refusal names it and says it is unsafe in production."""
        settings = test_settings_factory(environment=environment, **{gate.field_name: True}, **LIVE)

        with pytest.raises(ConfigurationError, match="runtime configuration") as exc_info:
            settings.validate_config()

        message = str(exc_info.value)
        assert gate.env_name in message
        assert OPT_IN in message
        assert "unsafe in production" in message
        assert "tenant routing" in message
        assert "allowlisting" in message
        assert "ungrant" in message
        assert gate.grant_word in message
        assert message.count(gate.env_name) == 1
        other = next(other_gate.env_name for other_gate in EFFECT_GATE_METADATA if other_gate != gate)
        assert other not in message

    @pytest.mark.parametrize("environment", ["local", "test", "staging"])
    @pytest.mark.parametrize("gate", EFFECT_GATE_METADATA)
    def test_effect_gate_in_live_mode_with_the_opt_in_warns_outside_production(
        self,
        test_settings_factory: Callable[..., Settings],
        environment: str,
        gate: EffectGateMetadata,
    ) -> None:
        """The opt-in lets a development server run a live gate; it must announce itself at startup."""
        settings = test_settings_factory(
            environment=environment, effects_dev_opt_in=True, **{gate.field_name: True}, **LIVE
        )

        warnings = settings.validate_config()

        assert len(warnings) == 1
        warning = warnings[0]
        assert gate.env_name in warning
        assert OPT_IN in warning
        assert "not tenant-isolated" in warning
        assert "single-tenant development server only" in warning
        assert "production refuses to start" in warning
        assert "tenant routing" in warning
        assert "runtime configuration" in warning
        assert "ungrant" in warning
        assert gate.grant_word in warning
        other = next(other_gate.env_name for other_gate in EFFECT_GATE_METADATA if other_gate != gate)
        assert other not in warning

    @pytest.mark.parametrize("gate", EFFECT_GATE_METADATA)
    def test_effect_gate_warning_does_not_claim_to_enforce_tenant_scope(
        self,
        test_settings_factory: Callable[..., Settings],
        gate: EffectGateMetadata,
    ) -> None:
        """Tenant-scope enforcement is out of scope: the warning says what is not true, never that it is enforced."""
        settings = test_settings_factory(
            environment="local", effects_dev_opt_in=True, **{gate.field_name: True}, **LIVE
        )

        (warning,) = settings.validate_config()

        for claim in ("enforces", "establishes", "guarantees", "ensures single-tenant", "is single-tenant"):
            assert claim not in warning
        assert "not enforced by runtime configuration" in warning

    def test_both_effect_gates_with_the_opt_in_warn_once_each(
        self, test_settings_factory: Callable[..., Settings]
    ) -> None:
        settings = test_settings_factory(
            environment="local", effects_dev_opt_in=True, typed_effects=True, shape_effects=True, **LIVE
        )

        warnings = settings.validate_config()

        assert len(warnings) == 2
        assert sum("ISEKAI_TYPED_EFFECTS" in w for w in warnings) == 1
        assert sum("ISEKAI_SHAPE_EFFECTS" in w for w in warnings) == 1
        typed = next(w for w in warnings if "ISEKAI_TYPED_EFFECTS" in w)
        shape = next(w for w in warnings if "ISEKAI_SHAPE_EFFECTS" in w)
        assert "ISEKAI_SHAPE_EFFECTS" not in typed
        assert "ISEKAI_TYPED_EFFECTS" not in shape

    @pytest.mark.parametrize("gate", EFFECT_GATE_METADATA)
    def test_effect_gate_with_the_opt_in_in_production_is_refused(
        self,
        test_settings_factory: Callable[..., Settings],
        gate: EffectGateMetadata,
    ) -> None:
        """Production never relaxes: the opt-in does not apply when environment is exactly ``production``."""
        settings = test_settings_factory(
            environment="production", effects_dev_opt_in=True, **{gate.field_name: True}, **LIVE
        )

        with pytest.raises(ConfigurationError, match="runtime configuration") as exc_info:
            settings.validate_config()

        message = str(exc_info.value)
        assert gate.env_name in message
        assert "unavailable in production (ENVIRONMENT=production)" in message
        assert "the opt-in does not apply" in message
        assert "tenant routing" in message
        assert "allowlisting" in message
        assert "ungrant" in message
        assert gate.grant_word in message
        assert message.count(gate.env_name) == 1
        other = next(other_gate.env_name for other_gate in EFFECT_GATE_METADATA if other_gate != gate)
        assert other not in message

    def test_both_effect_gates_with_the_opt_in_in_production_are_each_refused_once(
        self, test_settings_factory: Callable[..., Settings]
    ) -> None:
        settings = test_settings_factory(
            environment="production", effects_dev_opt_in=True, typed_effects=True, shape_effects=True, **LIVE
        )

        with pytest.raises(ConfigurationError) as exc_info:
            settings.validate_config()

        message = str(exc_info.value)
        assert message.count("ISEKAI_TYPED_EFFECTS") == 1
        assert message.count("ISEKAI_SHAPE_EFFECTS") == 1

    @pytest.mark.parametrize("environment", ["prod", "Production", "production ", "PRODUCTION"])
    @pytest.mark.parametrize("gate", EFFECT_GATE_METADATA)
    def test_effect_gate_with_the_opt_in_only_the_exact_literal_production_refuses(
        self,
        test_settings_factory: Callable[..., Settings],
        environment: str,
        gate: EffectGateMetadata,
    ) -> None:
        """A mistyped environment is not refused (the opt-in is what gates), it starts with the warning."""
        settings = test_settings_factory(
            environment=environment, effects_dev_opt_in=True, **{gate.field_name: True}, **LIVE
        )

        warnings = settings.validate_config()

        assert len(warnings) == 1
        assert gate.env_name in warnings[0]
        assert OPT_IN in warnings[0]

    @pytest.mark.parametrize("opt_in", [False, True])
    @pytest.mark.parametrize("environment", ["local", "production"])
    @pytest.mark.parametrize("gate", EFFECT_GATE_METADATA)
    def test_effect_gate_in_recorded_mode_is_refused_with_or_without_the_opt_in(
        self,
        test_settings_factory: Callable[..., Settings],
        opt_in: bool,
        environment: str,
        gate: EffectGateMetadata,
    ) -> None:
        """The recorded refusal is about a missing recording, not about the environment or the opt-in."""
        settings = test_settings_factory(
            environment=environment,
            effects_dev_opt_in=opt_in,
            oracle_model_mode="recorded",
            **{gate.field_name: True},
        )

        with pytest.raises(ConfigurationError, match=gate.env_name) as exc_info:
            settings.validate_config()

        assert "ORACLE_MODEL_MODE" in str(exc_info.value)

    def test_effects_dev_opt_in_defaults_off(self, test_settings_factory: Callable[..., Settings]) -> None:
        assert test_settings_factory().effects_dev_opt_in is False

    @pytest.mark.parametrize(("raw", "expected"), [("true", True), ("1", True), ("false", False)])
    def test_effects_dev_opt_in_is_read_from_its_env_var(
        self, monkeypatch: pytest.MonkeyPatch, raw: str, expected: bool
    ) -> None:
        monkeypatch.setenv(OPT_IN, raw)

        assert Settings().effects_dev_opt_in is expected

    def test_effects_dev_opt_in_env_name_constant_is_the_settings_alias(self) -> None:
        """The alias is a literal (mypy --strict rejects a non-literal one); this pins it to the shared constant."""
        assert Settings.model_fields["effects_dev_opt_in"].alias == EFFECTS_DEV_OPT_IN_ENV
        assert EFFECTS_DEV_OPT_IN_ENV == OPT_IN

    def test_recorded_mode_with_shape_effects_off_starts(self, test_settings_factory: Callable[..., Settings]) -> None:
        settings = test_settings_factory(shape_effects=False, oracle_model_mode="recorded")

        assert settings.validate_config() == []

    def test_auth_provider_warns_missing_jwt_public_key(
        self,
        test_settings_factory: Callable[..., Settings],
    ) -> None:
        """Auth provider without JWT public key should return warning."""
        settings = test_settings_factory(
            auth_provider_type="ory",
            auth_provider_url="https://auth.example.com",
            auth_provider_issuer="https://auth.example.com",
            jwt_public_key=None,
        )

        warnings = settings.validate_config()

        assert any("JWT_PUBLIC_KEY" in w for w in warnings)

    def test_cognito_auth_no_jwt_public_key_warning(
        self,
        test_settings_factory: Callable[..., Settings],
    ) -> None:
        """Cognito auth without JWT public key should not warn (uses JWKS)."""
        settings = test_settings_factory(
            auth_provider_type="cognito",
            auth_provider_url="https://cognito.example.com",
            auth_provider_issuer="https://cognito.example.com",
            jwt_public_key=None,
        )

        warnings = settings.validate_config()

        # Cognito uses JWKS, so no warning about missing JWT_PUBLIC_KEY
        assert not any("JWT_PUBLIC_KEY" in w for w in warnings)
