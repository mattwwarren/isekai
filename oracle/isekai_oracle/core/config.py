"""Runtime configuration sourced from environment variables."""

from __future__ import annotations

from typing import Final, Literal, NamedTuple

from pydantic import Field, PrivateAttr, field_validator
from pydantic_settings import BaseSettings, SettingsConfigDict

from isekai_oracle.core.storage import StorageProvider

MIN_OFFER_DEADLINE_S = 0.25
EFFECTS_DEV_OPT_IN_ENV: Final = "ISEKAI_EFFECTS_DEV_OPT_IN"
INVENTION_JOB_BOUND_ENV: Final = "ISEKAI_INVENTION_JOB_BOUND_S"
INVENTION_JOB_BOUND_ERROR_KEY: Final = "invention_job_bound_s"
PERSONA_JOB_BOUND_ERROR_KEY: Final = "persona_job_bound_s"
AUX_JOB_BOUND_ENV: Final = "ISEKAI_AUX_JOB_BOUND_S"
AUX_JOB_BOUND_ERROR_KEY: Final = "aux_job_bound_s"


class EffectGateMetadata(NamedTuple):
    """Metadata shared by effect-gate validation and its tests."""

    field_name: str
    env_name: str
    grant_word: str
    persistence_clause: str


# One validation loop and the tests read this, so the typed and shape gates cannot drift apart.
EFFECT_GATE_METADATA: Final[tuple[EffectGateMetadata, ...]] = (
    EffectGateMetadata(
        "typed_effects",
        "ISEKAI_TYPED_EFFECTS",
        "typed-grant",
        "a granted typed skill is never edited, and turning the flag off leaves granted skills in place",
    ),
    EffectGateMetadata(
        "shape_effects",
        "ISEKAI_SHAPE_EFFECTS",
        "shape-grant",
        "a granted shape is never edited, and turning the flag off leaves granted shapes in place",
    ),
)
"""The offer window's floor: one collection poll (``offer_service.OFFER_POLL_INTERVAL_S``).

Duplicated rather than imported, because ``offer_service`` imports this module
through ``invention.service``; ``tests/unit/test_config.py`` pins the two equal."""


class ConfigurationError(ValueError):
    """Raised when configuration validation fails.

    Inherits from ValueError for semantic clarity - this represents
    invalid configuration values. The exception message contains
    details about which settings are missing or invalid.

    This exception is raised during application startup if required
    configuration is missing or invalid, allowing for fail-fast behavior.

    Example:
        try:
            settings.validate()
        except ConfigurationError as e:
            logger.error("Configuration validation failed: %s", e)
            raise SystemExit(1)
    """


class Settings(BaseSettings):
    model_config = SettingsConfigDict(env_file=".env", env_file_encoding="utf-8")

    app_name: str = "isekai_oracle"
    environment: str = "local"
    log_level: str = Field(default="debug", alias="LOG_LEVEL")
    database_url: str = Field(
        default="postgresql+asyncpg://app:app@localhost:5432/app",
        alias="DATABASE_URL",
    )
    sqlalchemy_echo: bool = Field(default=False, alias="SQLALCHEMY_ECHO")
    world_id: str = Field(
        default="world-1",
        alias="ISEKAI_WORLD_ID",
        description="The single game world this oracle instance serves (v0.1.0: exactly one)",
    )
    enable_metrics: bool = Field(default=True, alias="ENABLE_METRICS")
    world_flavor: str = Field(
        default=(
            "The descent is a stack of stone floors under a city that no longer remembers a time before the stair. "
            "Light comes from lamps someone else lit. Nothing down here was built for you, "
            "and most of what lives here would rather be left alone than fought. "
            "Somewhere below, a war between good and evil has been going on since before anyone "
            "alive remembers, nobody has ever won it, and the only descenders who have ever "
            "mattered are the ones who did something worth a name."
        ),
        alias="ISEKAI_WORLD_FLAVOR",
        description="Setting text the invention prompt conditions on, so skills sound like this world",
    )

    # Model client configuration (D-LLM)
    oracle_model_mode: Literal["recorded", "live"] = Field(
        default="recorded",
        alias="ORACLE_MODEL_MODE",
        description="Where invention gets its completions: a recorded capture, or a live endpoint",
    )
    # No default: the LM Studio host is on DHCP and moves, so a hardcoded
    # address is a wrong answer that looks like a working one.
    oracle_model_base_url: str | None = Field(default=None, alias="ORACLE_MODEL_BASE_URL")
    oracle_model_name: str = Field(default="qwen3.8-27b", alias="ORACLE_MODEL_NAME")
    oracle_chat_model_base_url: str | None = Field(
        default=None,
        alias="ORACLE_CHAT_MODEL_BASE_URL",
        description=(
            "OpenAI-compatible endpoint for NPC conversation turns only. Unset, a turn uses ORACLE_MODEL_BASE_URL "
            "and queues for one of the shared model-call slots like every other call. Set, it is a separate "
            "backend: a turn goes there and does not take a shared slot, so a backlog of invention jobs on the "
            "main model cannot hold a player's chat past the game's 60 s conversation timeout. Needs "
            "ORACLE_CHAT_MODEL_NAME; only read with ORACLE_MODEL_MODE=live"
        ),
    )
    oracle_chat_model_name: str | None = Field(
        default=None,
        alias="ORACLE_CHAT_MODEL_NAME",
        description="Model id served at ORACLE_CHAT_MODEL_BASE_URL. Required with it, refused without it",
    )
    oracle_model_timeout_s: float = Field(
        default=300.0,
        gt=0,
        alias="ORACLE_MODEL_TIMEOUT_S",
        description="Seconds each live model completion may run before retrying",
    )
    oracle_offer_deadline_s: float = Field(
        default=55.0,
        ge=MIN_OFFER_DEADLINE_S,
        alias="ORACLE_OFFER_DEADLINE_S",
        description=(
            "Seconds a level-up offer collects its candidates before answering with whatever validated, and "
            "how long an offer candidate's model-call slot priority holds before default waiters age past it. "
            "One number, two clock anchors: collection measures from the start of offer_service._collect, the "
            "slot window from the moment a candidate queues for a slot; the skew is absorbed because collection "
            "retires or demotes every unfinished candidate itself when it lapses. At least 0.25 (one poll) and, "
            "when set, at most ORACLE_MODEL_TIMEOUT_S. The game's listening window (LISTENING_DEADLINE_MS) must "
            "be at least this plus its poll headroom; nothing checks that"
        ),
    )
    oracle_dominant_skip_after: int = Field(
        default=3,
        ge=0,
        alias="ORACLE_DOMINANT_SKIP_AFTER",
        description=(
            "Stop asking the model about a motif whose latest this-many invention verdicts were all refused as "
            "balance_dominant, until ORACLE_DOMINANT_SKIP_COOLDOWN_S has passed since the newest of them (#862). "
            "A crossing on it invents nothing and a level-up offer draws another motif instead. 0 turns the "
            "policy off; it is also off with ISEKAI_BALANCE_GATE=record, which does not refuse. Read at call "
            "time, from the invention_job table, so it is per database and survives a restart"
        ),
    )
    oracle_dominant_skip_cooldown_s: float = Field(
        default=21600.0,
        gt=0,
        alias="ORACLE_DOMINANT_SKIP_COOLDOWN_S",
        description=(
            "How long a suppressed motif stays suppressed after its newest dominant refusal. Then one call goes "
            "through as a probe: a pass breaks the run, another dominant refusal restarts this clock"
        ),
    )
    oracle_max_background_jobs: int = Field(
        default=6,
        ge=1,
        alias="ORACLE_MAX_BACKGROUND_JOBS",
        description=(
            "Unfinished invention jobs, per process, that the model-call queue holds before it sheds the next "
            "one (#860). Counts non-player invention jobs only; `player:` jobs are never shed. A shed job gets "
            "no invention_job row, logs invention_job_shed and leaves one activity_log row"
        ),
    )
    oracle_max_jobs_per_actor: int = Field(
        default=2,
        ge=1,
        alias="ORACLE_MAX_JOBS_PER_ACTOR",
        description=(
            "Unfinished invention jobs one actor may hold, per process, before its next one is shed (#860). "
            "Counts non-player invention jobs only; `player:` jobs are never shed"
        ),
    )
    oracle_max_jobs_per_crossing: int = Field(
        default=2,
        ge=1,
        alias="ORACLE_MAX_JOBS_PER_CROSSING",
        description=(
            "Unfinished invention jobs one actor may hold within one fan-out group (one ingest call, or one "
            "offer's candidates), per process, before its next one is shed (#860). Counts non-player invention "
            "jobs only; `player:` jobs are never shed"
        ),
    )
    oracle_offer_reserved_slots: int = Field(
        default=1,
        ge=0,
        alias="ORACLE_OFFER_RESERVED_SLOTS",
        description=(
            "Model-call slots held back for level-up offer candidates, per process. Clamped to the slot count "
            "minus 1. Non-offer model calls hold at most the remaining slots, so by default non-offer concurrency "
            "is 1 of 2 even with no offer pending, and a conversation turn can queue behind a slow mining or "
            "account call. 0 restores the old reorder-only behaviour."
        ),
    )
    persona_job_bound_s: float = Field(
        default=120.0,
        gt=0,
        alias="ISEKAI_PERSONA_JOB_BOUND_S",
        description=(
            "Wall-clock seconds one persona-line job may spend in its model call, retries included, "
            "once it holds a model-call slot; past it the job fails and the recorded text stays"
        ),
    )
    invention_job_bound_s: float | None = Field(
        default=None,
        gt=0,
        alias=INVENTION_JOB_BOUND_ENV,
        description=(
            "Wall-clock seconds one invention job may spend in its model call, retries and the malformed "
            "re-ask included, after it holds a model-call slot and passes the retirement re-check; past it "
            "the job ends failed. Time queued "
            "for a slot does not count. Unset, it is derived from ORACLE_MODEL_TIMEOUT_S: two rounds of "
            "the retry policy's attempts plus their backoff, plus a margin. When set, at least "
            "ORACLE_MODEL_TIMEOUT_S"
        ),
    )
    aux_job_bound_s: float | None = Field(
        default=None,
        gt=0,
        alias=AUX_JOB_BOUND_ENV,
        description=(
            "Wall-clock seconds one backfill, mining or taunt job may spend in its model call, retries "
            "included, after it holds a model-call slot; past it the job ends failed. Time queued for a slot "
            "does not count. Unset, it is derived from ORACLE_MODEL_TIMEOUT_S: one round of the retry "
            "policy's attempts plus their backoff, plus a margin. When set, at least ORACLE_MODEL_TIMEOUT_S"
        ),
    )
    rotation_moves: bool = Field(
        default=False,
        alias="ISEKAI_ROTATION_MOVES",
        description=(
            "Ask the model, after each turn of the wheel, what the stair grew (RFC 0010 A5, the rotation grammar), "
            "and, when the previous run shaped floors, how each leaned (a lean sets a later floor's ambient and "
            "resilience; D-LEAN in ARCHITECTURE.md); only in live model mode. Off, no "
            "rotation job is queued; moves already stored, a lean included, still apply"
        ),
    )
    spawn_attributes: bool = Field(
        default=True,
        alias="ISEKAI_SPAWN_ATTRIBUTES",
        description=(
            "Derive the attribute block and resistance a hostile, boss or persona spawns with (RFC 0012 A2). "
            "On by default (RFC 0013 A1, proposal D-SPAWNATTR, not yet in ARCHITECTURE.md); false is the off "
            "switch, under which floors are generated with none of them, byte-identical to before. On, a hostile "
            "spawn of a tabled archetype also carries a blow_type (RFC 0014 A2), which an older game build "
            "refuses: every installed game must be RFC 0014 S2 (#943) or later, or this must be false, which "
            "also drops attributes and resist. Producer-only: "
            "stored floors, readers, validators and fill-on-read are unaffected either way. A written block is "
            "never edited, and an older game build refuses a stored floor carrying one"
        ),
    )
    floor_points: bool = Field(
        default=False,
        alias="ISEKAI_FLOOR_POINTS",
        description=(
            "Spend a point pool on ranked encounters when a floor is generated (RFC 0021 A1, proposal "
            "D-FLOORPOINTS, not yet in ARCHITECTURE.md). Producer-only and off by default: off, generation is "
            "byte-identical to before. Turn it on only once every installed game build applies the fields "
            "(RFC 0021 B1, B2 and B4; contract/README.md, D-POINTWRITER). Stored floors are never edited, so a "
            "floor stored with ranks keeps them after it is turned off"
        ),
    )
    typed_effects: bool = Field(
        default=False,
        alias="ISEKAI_TYPED_EFFECTS",
        description=(
            "Offer the model an optional damage_type on a simple effect (RFC 0012 A3). Producer-only: off, "
            "the derived schema, the prompt, the effect grammar excerpt and every prompt hash are byte-identical "
            "to before, and a typed skill the model emits anyway is refused as today; on, heat, chill and shock "
            "are offered (dark and light stay disabled, contract.common.DISABLED_DAMAGE_TYPES). Refused at startup "
            "by default, and always with ORACLE_MODEL_MODE=recorded, which has no recording of the flag-on "
            "prompt. With ORACLE_MODEL_MODE=live it starts, with a warning, only when "
            f"{EFFECTS_DEV_OPT_IN_ENV}=true (a single-tenant development server only; this process is not "
            "tenant-isolated), and never when ENVIRONMENT is exactly production, where tenant routing, "
            "isolated-process allowlisting and an audited ungrant procedure are not enforced by runtime "
            "configuration. A granted typed skill is never edited, and turning the flag off leaves granted "
            "skills in place, so enabling is an operator decision taken after B4 (#700) lands and a live "
            "recording of the flag-on prompt exists"
        ),
    )
    shape_effects: bool = Field(
        default=False,
        alias="ISEKAI_SHAPE_EFFECTS",
        description=(
            "Offer the model the shape effect form, inside its A7 clamps (RFC 0012 A7). Producer-only: off, the "
            "derived schema, the prompt, the effect grammar excerpt and every prompt hash are byte-identical to "
            "before, and a shape reply the model emits anyway is refused by the live client's schema check; the "
            "validator, the budget and the link's capability gate judge a shape the same either way. Refused at "
            "startup by default, and always with ORACLE_MODEL_MODE=recorded, which has no recording of the "
            "flag-on prompt. With ORACLE_MODEL_MODE=live it starts, with a warning, only when "
            f"{EFFECTS_DEV_OPT_IN_ENV}=true (a single-tenant development server only; this process is not "
            "tenant-isolated), and never when ENVIRONMENT is exactly production, where tenant routing, "
            "isolated-process allowlisting and an audited ungrant procedure are not enforced by runtime "
            "configuration. A granted shape is never edited, and turning the flag off leaves granted shapes "
            "in place; the operator turns this on only after B9 (#701) and a live recording of the flag-on "
            "prompt exist"
        ),
    )
    effects_dev_opt_in: bool = Field(
        default=False,
        alias=EFFECTS_DEV_OPT_IN_ENV,
        description=(
            "The one explicit opt-in that lets ISEKAI_TYPED_EFFECTS or ISEKAI_SHAPE_EFFECTS start with "
            "ORACLE_MODEL_MODE=live. Default false: the flags are refused at startup without it. It is unsafe "
            "in production and is never honored when ENVIRONMENT is exactly production, nor with "
            "ORACLE_MODEL_MODE=recorded. This process is not tenant-isolated; the opt-in is for a "
            "single-tenant development server only. With it on and a flag on, startup warns once per flag"
        ),
    )
    balance_gate: Literal["enforce", "record"] = Field(
        default="enforce",
        alias="ISEKAI_BALANCE_GATE",
        description=(
            "Whether a balance verdict refuses a skill. 'enforce' rejects a dominant or harmful skill; "
            "'record' still runs the check and keeps its verdict on the job row but grants the skill anyway. "
            "For tuning on a disposable database only; startup warns, and production refuses to start"
        ),
    )
    oracle_model_temperature: float = Field(default=0.7, ge=0, alias="ORACLE_MODEL_TEMPERATURE")
    oracle_demo_mode: bool = Field(
        default=False,
        alias="ORACLE_DEMO_MODE",
        description="Enable demo-only recorded fixture fallbacks that ordinary runs keep disabled",
    )

    shutdown_drain_timeout_s: float = Field(
        default=5.0,
        gt=0,
        alias="SHUTDOWN_DRAIN_TIMEOUT_S",
        description="How long shutdown waits for in-flight invention jobs before abandoning them",
    )

    oracle_token: str = Field(
        default="",
        alias="ORACLE_TOKEN",
        description=(
            "Shared secret both floor routes require via the X-Isekai-Token header; "
            "empty disables the check for local development"
        ),
    )

    # Database pool configuration
    db_pool_size: int = Field(
        default=5,
        ge=1,
        le=100,
        alias="DB_POOL_SIZE",
        description="Maximum number of connections to maintain in the pool",
    )
    db_max_overflow: int = Field(
        default=10,
        ge=0,
        le=100,
        alias="DB_MAX_OVERFLOW",
        description="Maximum number of connections to create beyond pool_size",
    )
    db_pool_timeout: int = Field(
        default=30,
        ge=1,
        alias="DB_POOL_TIMEOUT",
        description="Seconds to wait before giving up on getting a connection from pool",
    )
    db_pool_recycle: int = Field(
        default=3600,
        ge=-1,
        alias="DB_POOL_RECYCLE",
        description="Seconds after which to recycle connections (default: 1 hour, -1 to disable)",
    )
    db_pool_pre_ping: bool = Field(
        default=True,
        alias="DB_POOL_PRE_PING",
        description="Test connections for liveness before using them",
    )
    pagination_page_size: int = 50
    pagination_page_size_max: int = 200
    pagination_page_class: str | None = None
    activity_logging_enabled: bool = Field(
        default=True,
        alias="ACTIVITY_LOGGING_ENABLED",
        description="Enable activity logging for audit trail",
    )
    activity_log_retention_days: int = Field(
        default=90,
        alias="ACTIVITY_LOG_RETENTION_DAYS",
        description="Number of days to retain activity logs before archival",
    )
    max_file_size_bytes: int = Field(
        default=50 * 1024 * 1024,
        alias="MAX_FILE_SIZE_BYTES",
        description="Maximum file size for document uploads in bytes (default: 50MB)",
    )
    auth_provider_type: str = Field(
        default="none",
        alias="AUTH_PROVIDER_TYPE",
        description="Authentication provider (none, ory, auth0, keycloak, cognito)",
    )
    auth_provider_url: str | None = Field(
        default=None,
        alias="AUTH_PROVIDER_URL",
        description="Base URL for authentication provider (for token introspection)",
    )
    auth_provider_issuer: str | None = Field(
        default=None,
        alias="AUTH_PROVIDER_ISSUER",
        description="Expected token issuer (iss claim) for JWT validation",
    )
    jwt_algorithm: str = Field(
        default="RS256",
        alias="JWT_ALGORITHM",
        description="JWT algorithm for token validation (RS256, HS256, etc.)",
    )
    jwt_public_key: str | None = Field(
        default=None,
        alias="JWT_PUBLIC_KEY",
        description="Public key for JWT validation (PEM format) or path to key file",
    )
    cors_allowed_origins_raw: str | list[str] = Field(
        default="http://localhost:3000",
        alias="CORS_ALLOWED_ORIGINS",
        description="List of allowed CORS origins (comma-separated string or list)",
    )
    _cors_allowed_origins_cache: list[str] | None = PrivateAttr(default=None)
    enforce_tenant_isolation: bool = Field(
        default=True,
        alias="ENFORCE_TENANT_ISOLATION",
        description=(
            "Enforce tenant isolation for multi-tenant applications. "
            "When True, all endpoints (except public paths) require tenant context. "
            "Disable only for single-tenant deployments or public APIs. "
            "WARNING: Disabling this in a multi-tenant environment creates "
            "severe data leak vulnerabilities."
        ),
    )

    # Logging configuration
    request_id_header: str = Field(
        default="x-request-id",
        alias="REQUEST_ID_HEADER",
        description="HTTP header name for request correlation ID",
    )
    include_request_context_in_logs: bool = Field(
        default=True,
        alias="INCLUDE_REQUEST_CONTEXT_IN_LOGS",
        description="Enable automatic request context logging (user_id, org_id, request_id)",
    )

    # Storage configuration
    storage_provider: StorageProvider = Field(
        default=StorageProvider.LOCAL,
        alias="STORAGE_PROVIDER",
        description="Storage backend (local, azure, aws_s3, gcs)",
    )
    storage_local_path: str = Field(
        default="./uploads",
        alias="STORAGE_LOCAL_PATH",
        description="Local filesystem storage directory (used when provider=local)",
    )

    # Azure Blob Storage configuration
    storage_azure_container: str | None = Field(
        default=None,
        alias="STORAGE_AZURE_CONTAINER",
        description="Azure Blob Storage container name",
    )
    storage_azure_connection_string: str | None = Field(
        default=None,
        alias="STORAGE_AZURE_CONNECTION_STRING",
        description="Azure Storage account connection string",
    )

    # AWS S3 configuration
    storage_aws_bucket: str | None = Field(
        default=None,
        alias="STORAGE_AWS_BUCKET",
        description="AWS S3 bucket name",
    )
    storage_aws_region: str | None = Field(
        default=None,
        alias="STORAGE_AWS_REGION",
        description="AWS region (e.g., us-east-1, eu-west-1)",
    )

    # Google Cloud Storage configuration
    storage_gcs_bucket: str | None = Field(
        default=None,
        alias="STORAGE_GCS_BUCKET",
        description="Google Cloud Storage bucket name",
    )
    storage_gcs_project_id: str | None = Field(
        default=None,
        alias="STORAGE_GCS_PROJECT_ID",
        description="Google Cloud project ID",
    )

    @field_validator("jwt_algorithm")
    @classmethod
    def validate_jwt_algorithm(cls, value: str) -> str:
        """Validate JWT algorithm is secure.

        Only allows asymmetric algorithms (RSA, ECDSA, RSA-PSS) which require
        public/private key pairs. Symmetric algorithms like HS256 are prohibited
        because they require sharing secret keys between services.

        Args:
            value: JWT algorithm name (e.g., "RS256")

        Returns:
            Validated algorithm name

        Raises:
            ValueError: If algorithm is not in allowed list
        """
        allowed_algorithms = [
            "RS256",
            "RS384",
            "RS512",  # RSA with SHA
            "ES256",
            "ES384",
            "ES512",  # ECDSA
            "PS256",
            "PS384",
            "PS512",  # RSA-PSS
        ]
        if value not in allowed_algorithms:
            error_msg = f"JWT algorithm '{value}' not allowed. Must be one of: {', '.join(allowed_algorithms)}"
            raise ValueError(error_msg)
        return value

    @property
    def cors_allowed_origins(self) -> list[str]:
        """Get parsed list of allowed CORS origins.

        Parses comma-separated string from environment variable into list.
        Results are cached to avoid re-parsing on every access.

        Returns:
            List of allowed CORS origins (e.g., ["http://localhost:3000"])

        Examples:
            # From comma-separated string
            Settings(CORS_ALLOWED_ORIGINS="http://localhost:3000,http://localhost:3001")
            .cors_allowed_origins
            # ["http://localhost:3000", "http://localhost:3001"]

            # From list
            Settings(CORS_ALLOWED_ORIGINS=["http://localhost:3000"])
            .cors_allowed_origins
            # ["http://localhost:3000"]
        """
        # Return cached value if available
        if self._cors_allowed_origins_cache is not None:
            return self._cors_allowed_origins_cache

        # Parse raw value (either string or list)
        if isinstance(self.cors_allowed_origins_raw, str):
            parsed = [origin.strip() for origin in self.cors_allowed_origins_raw.split(",") if origin.strip()]
        else:
            parsed = self.cors_allowed_origins_raw

        # Cache the result
        self._cors_allowed_origins_cache = parsed
        return parsed

    def _validate_auth_config(self, errors: list[str], warnings: list[str]) -> None:
        """Validate authentication configuration."""
        if self.auth_provider_type == "none":
            return

        if not self.auth_provider_url:
            errors.append(f"AUTH_PROVIDER_URL required when AUTH_PROVIDER_TYPE={self.auth_provider_type}")
        if not self.auth_provider_issuer:
            errors.append(f"AUTH_PROVIDER_ISSUER required when AUTH_PROVIDER_TYPE={self.auth_provider_type}")
        # JWT_PUBLIC_KEY is recommended but not required (JWKS fallback exists)
        if not self.jwt_public_key and self.auth_provider_type != "cognito":
            warnings.append("JWT_PUBLIC_KEY not configured - will use remote validation (slower, more network calls)")

    def _validate_storage_config(self, errors: list[str]) -> None:
        """Validate storage provider configuration."""
        if self.storage_provider == StorageProvider.AZURE:
            if not self.storage_azure_container:
                errors.append("STORAGE_AZURE_CONTAINER required for Azure storage")
            if not self.storage_azure_connection_string:
                errors.append("STORAGE_AZURE_CONNECTION_STRING required for Azure storage")
        elif self.storage_provider == StorageProvider.AWS_S3:
            if not self.storage_aws_bucket:
                errors.append("STORAGE_AWS_BUCKET required for S3 storage")
            if not self.storage_aws_region:
                errors.append("STORAGE_AWS_REGION required for S3 storage")
        elif self.storage_provider == StorageProvider.GCS:
            if not self.storage_gcs_bucket:
                errors.append("STORAGE_GCS_BUCKET required for GCS storage")
            if not self.storage_gcs_project_id:
                errors.append("STORAGE_GCS_PROJECT_ID required for GCS storage")

    def _validate_model_config(self, errors: list[str]) -> None:
        """Live mode needs an address; recorded mode must never be given one to drift from.

        An offer window set explicitly may not outlast one model call. Only when
        set: the 55 s default predates the check, and a model timeout under it
        must keep starting as it always has.

        Typed effects in recorded mode is refused (RFC 0012 A3): the flag-on
        invention prompt has no recording, so every skill invention would be a
        fixture miss. Shape effects in recorded mode is refused for the same
        reason (RFC 0012 A7), because its flag-on prompt has no recording.
        The live-mode gates for these flags live in ``_validate_effect_gates_config``.

        An invention job bound set explicitly may not be under one model call;
        unset, it is derived from the timeout (``invention.service.job_bound_s``).
        The backfill, mining and taunt bound (``ISEKAI_AUX_JOB_BOUND_S``, #873)
        is held to the same floor, and unset is derived the same way
        (``invention.service.aux_job_bound_s``).
        """
        if self.oracle_model_mode == "live" and not self.oracle_model_base_url:
            errors.append("ORACLE_MODEL_BASE_URL required for ORACLE_MODEL_MODE=live")
        if bool(self.oracle_chat_model_base_url) != bool(self.oracle_chat_model_name):
            errors.append(
                "ORACLE_CHAT_MODEL_BASE_URL and ORACLE_CHAT_MODEL_NAME go together: a chat endpoint needs the "
                "model id it serves, and a chat model id without an endpoint names nothing"
            )
        if self.typed_effects and self.oracle_model_mode == "recorded":
            errors.append(
                "ISEKAI_TYPED_EFFECTS=true with ORACLE_MODEL_MODE=recorded - no recording of the flag-on "
                "invention prompt exists, so every skill invention would miss its fixture; "
                "turn ISEKAI_TYPED_EFFECTS off or use ORACLE_MODEL_MODE=live"
            )
        if self.shape_effects and self.oracle_model_mode == "recorded":
            errors.append(
                "ISEKAI_SHAPE_EFFECTS=true with ORACLE_MODEL_MODE=recorded - no recording of the flag-on "
                "invention prompt exists, so every skill invention would miss its fixture; "
                "turn ISEKAI_SHAPE_EFFECTS off or use ORACLE_MODEL_MODE=live"
            )
        if (
            "oracle_offer_deadline_s" in self.model_fields_set
            and self.oracle_offer_deadline_s > self.oracle_model_timeout_s
        ):
            errors.append(
                f"ORACLE_OFFER_DEADLINE_S={self.oracle_offer_deadline_s} exceeds "
                f"ORACLE_MODEL_TIMEOUT_S={self.oracle_model_timeout_s}; "
                "the offer window must be at most the model timeout"
            )
        if self.invention_job_bound_s is not None and self.invention_job_bound_s < self.oracle_model_timeout_s:
            errors.append(
                f"{INVENTION_JOB_BOUND_ENV}={self.invention_job_bound_s} is under "
                f"ORACLE_MODEL_TIMEOUT_S={self.oracle_model_timeout_s}; "
                "the job bound must cover at least one model call"
            )
        if self.aux_job_bound_s is not None and self.aux_job_bound_s < self.oracle_model_timeout_s:
            errors.append(
                f"{AUX_JOB_BOUND_ENV}={self.aux_job_bound_s} is under "
                f"ORACLE_MODEL_TIMEOUT_S={self.oracle_model_timeout_s}; "
                "the job bound must cover at least one model call"
            )

    def _validate_oracle_token_config(self, warnings: list[str]) -> None:
        """Warn when the floor routes are open.

        The game client carries no tenant identity, so those routes are exempt
        from AuthMiddleware entirely; this shared secret is the only thing
        standing in front of them. Production's own absence of a token is
        escalated separately, in ``_validate_production_config``.
        """
        if not self.oracle_token and self.environment != "production":
            warnings.append("ORACLE_TOKEN not set - X-Isekai-Token check disabled for both floor routes")

    def _validate_balance_gate_config(self, warnings: list[str]) -> None:
        """Warn when a balance verdict no longer refuses.

        ``record`` exists to tune the balance bands against skills the check
        would have refused, so outside production it is allowed and loud.
        Production's own refusal is escalated separately, in
        ``_validate_production_config``.
        """
        if self.balance_gate != "enforce" and self.environment != "production":
            warnings.append(
                "ISEKAI_BALANCE_GATE=record - balance verdicts are recorded, not enforced; "
                "dominant and harmful skills will be granted"
            )

    def _validate_effect_gates_config(self, errors: list[str], warnings: list[str]) -> None:
        """Gate the typed and shape producers in live mode on one explicit opt-in.

        Live mode is the only mode that can run either flag, and a granted typed
        or shape skill is never edited. A flag is refused at startup by default.
        It starts, with a warning, only when ``ISEKAI_EFFECTS_DEV_OPT_IN`` is
        true, and never when ``environment`` is exactly ``production``: the
        opt-in does not apply there, and no other spelling of the environment
        is interpreted. This process is not tenant-isolated and nothing here
        enforces single-tenant scope; the opt-in is the operator's statement
        that this is a single-tenant development server. The recorded-mode
        refusal, which is about a missing recording and not about the
        environment or the opt-in, stays in ``_validate_model_config``.
        """
        if self.oracle_model_mode != "live":
            return
        for gate in EFFECT_GATE_METADATA:
            if not getattr(self, gate.field_name):
                continue
            controls = (
                f"tenant routing, isolated-process allowlisting, and an audited {gate.grant_word} ungrant "
                "procedure are not enforced by runtime configuration"
            )
            if not self.effects_dev_opt_in:
                errors.append(
                    f"{gate.env_name}=true with ORACLE_MODEL_MODE=live is refused without "
                    f"{EFFECTS_DEV_OPT_IN_ENV}=true "
                    f"and is unsafe in production: {controls}; this process is not tenant-isolated. Keep the "
                    f"gate off, or set {EFFECTS_DEV_OPT_IN_ENV}=true on a single-tenant development server only"
                )
            elif self.environment == "production":
                errors.append(
                    f"{gate.env_name}=true is unavailable in production (ENVIRONMENT=production), and the opt-in "
                    f"does not apply: {controls}; keep the gate off until those controls exist"
                )
            else:
                warnings.append(
                    f"{gate.env_name}=true with ORACLE_MODEL_MODE=live and {EFFECTS_DEV_OPT_IN_ENV}=true - this "
                    "process is not tenant-isolated; the opt-in is for a single-tenant development server "
                    f"only; production refuses to start with this flag because {controls}; {gate.persistence_clause}"
                )

    def _validate_production_config(self, errors: list[str], warnings: list[str]) -> None:
        """Validate production environment configuration."""
        if self.environment != "production":
            return

        cors_str = str(self.cors_allowed_origins)
        if "*" in self.cors_allowed_origins or "http://localhost" in cors_str:
            warnings.append("CORS_ALLOWED_ORIGINS contains localhost or wildcard in production")
        if self.sqlalchemy_echo:
            warnings.append("SQLALCHEMY_ECHO=true in production (verbose SQL logging)")
        if not self.oracle_token:
            # AuthMiddleware/TenantIsolationMiddleware are dead code today, so
            # an unset token here means the floor routes have zero live
            # access control -- not "degraded", as the dev/test warning reads.
            errors.append("ORACLE_TOKEN not set in production - floor routes have NO access control")
        if self.balance_gate != "enforce":
            errors.append("ISEKAI_BALANCE_GATE=record in production - balance verdicts would not refuse; set enforce")

    def validate_config(self) -> list[str]:
        """Validate configuration for production readiness.

        Checks all required settings are configured correctly based on
        the current deployment configuration. Returns a list of warnings
        or raises ValueError for critical misconfigurations.

        This should be called during application startup to fail fast
        on misconfiguration.

        Returns:
            List of warning messages for non-critical issues

        Raises:
            ConfigurationError: If critical configuration is missing or invalid

        Example:
            # In main.py lifespan
            warnings = settings.validate_config()
            for warning in warnings:
                logger.warning("config_warning", extra={"detail": warning})
        """
        errors: list[str] = []
        warnings: list[str] = []

        # Database URL is always required
        if not self.database_url:
            errors.append("DATABASE_URL is required")

        self._validate_auth_config(errors, warnings)
        self._validate_storage_config(errors)
        self._validate_model_config(errors)
        self._validate_effect_gates_config(errors, warnings)

        self._validate_oracle_token_config(warnings)
        self._validate_balance_gate_config(warnings)
        self._validate_production_config(errors, warnings)

        if errors:
            error_summary = "; ".join(errors)
            error_msg = f"Configuration errors: {error_summary}"
            raise ConfigurationError(error_msg)

        return warnings


settings = Settings()
