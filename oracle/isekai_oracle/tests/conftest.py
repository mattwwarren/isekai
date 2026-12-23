"""Pytest fixtures for async API testing with Postgres + Alembic.

This module provides pytest-xdist compatible fixtures for parallel test execution.
Each xdist worker gets its own database (app_test_gw0, app_test_gw1, etc.) to
prevent data conflicts between parallel test runs.
"""

import contextlib
import os
import socket
import warnings
from collections.abc import AsyncGenerator, Callable, Generator
from http import HTTPStatus
from pathlib import Path
from typing import Annotated, Any, cast
from unittest.mock import AsyncMock, MagicMock
from uuid import UUID, uuid4

import filelock
import psycopg
import pytest
from alembic import command
from alembic.config import Config
from fastapi import Depends, FastAPI, Request
from httpx import ASGITransport, AsyncClient
from psycopg import sql
from pytest_docker.plugin import DockerComposeExecutor, Services
from sqlalchemy import create_engine, select, text
from sqlalchemy.engine import Engine, make_url
from sqlalchemy.ext.asyncio import (
    AsyncEngine,
    AsyncSession,
    async_sessionmaker,
    create_async_engine,
)
from sqlalchemy.pool import NullPool
from sqlmodel import SQLModel
from starlette.middleware import Middleware
from starlette.middleware.base import BaseHTTPMiddleware
from starlette.responses import Response

from isekai_oracle.balance import check
from isekai_oracle.core.auth import AuthMiddleware, CurrentUser, _parse_user_headers, get_user_from_headers
from isekai_oracle.core.config import settings
from isekai_oracle.core.tenants import TenantContext
from isekai_oracle.db import session as db_session
from isekai_oracle.db.session import create_session_maker, get_session
from isekai_oracle.main import app
from isekai_oracle.models.membership import Membership, MembershipRole
from isekai_oracle.models.organization import Organization
from isekai_oracle.models.user import User
from isekai_oracle.services import offer_service, stream_service

# Import settings fixtures for test isolation and pytest-xdist compatibility
from isekai_oracle.tests.fixtures.settings import (  # noqa: F401
    test_settings,
    test_settings_factory,
    test_settings_with_activity_logging_disabled,
    test_settings_with_auth,
    test_settings_with_storage,
)
from isekai_oracle.tests.helpers.docker_sweep import (
    HARNESS_SWEEP_REMOVED,
    SWEEP_ENV,
    controller_pid,
    owner_token,
    project_name,
    read_or_create_project_name,
    start_services,
)

# Port constants
POSTGRES_PORT = 5432
SOCKET_TIMEOUT_SECONDS = 1
DOCKER_TIMEOUT_SECONDS = 30.0
DOCKER_PAUSE_SECONDS = 0.5

POSTGRES_READY_LOG_LINE = "database system is ready to accept connections"
POSTGRES_READY_LOG_COUNT = 2


# =============================================================================
# pytest-xdist Docker Coordination
# =============================================================================


def coordination_root(tmp_path_factory: pytest.TempPathFactory, worker_id: str) -> Path:
    """Return one coordination directory per pytest invocation.

    Under xdist, workers get child basetemp directories and must share their
    parent's coordination files. Without xdist, pytest's basetemp itself is
    the invocation-specific directory; its parent is reused by later runs.
    """
    base_tmp = tmp_path_factory.getbasetemp()
    return base_tmp.parent if worker_id != "master" else base_tmp


@pytest.fixture(scope="session")
def docker_compose_project_name(tmp_path_factory: pytest.TempPathFactory, worker_id: str) -> str:
    """Generate a consistent Docker project name shared across all xdist workers.

    By default, pytest-docker uses os.getpid() for the project name, which causes
    each xdist worker to create its own Docker network. This exhausts Docker's
    default address pool (~16 networks) when running with many parallel workers.

    This fixture uses FileLock to coordinate: the first worker generates a project
    name and saves it to a shared file; subsequent workers read from that file.

    The name carries a random run id after the temp root's ``pytest-N`` (#900):
    sessions with different ``TMPDIR``s reuse the same ``pytest-N``, and two
    concurrent runs sharing one compose project would share, recreate or tear
    down each other's database.

    Args:
        tmp_path_factory: pytest temp path factory for cross-worker coordination
        worker_id: xdist worker ID used to choose the shared coordination root

    Returns:
        A consistent project name like "pytest_pytest-3_ab12cd34" shared across all workers
    """
    # Get a per-invocation directory shared across workers.
    root_tmp = coordination_root(tmp_path_factory, worker_id)
    return read_or_create_project_name(root_tmp, lambda: project_name(root_tmp.name, uuid4().hex[:8]))


def _postgres_ready_check(docker_compose: DockerComposeExecutor, service: str) -> Callable[[], bool]:
    def check() -> bool:
        output = docker_compose.execute(f"logs {service}", ignore_stderr=True).decode("utf-8", errors="replace")
        return output.count(POSTGRES_READY_LOG_LINE) >= POSTGRES_READY_LOG_COUNT

    return check


def wait_for_postgres_ready(
    docker_compose: DockerComposeExecutor,
    service: str,
    *,
    timeout: float = DOCKER_TIMEOUT_SECONDS,
    pause: float = DOCKER_PAUSE_SECONDS,
) -> None:
    """Block until `service`'s logs show the postgres image's final startup.

    The official postgres image runs a temporary bootstrap server for init
    scripts, shuts it down, then starts the real server -- logging
    "database system is ready to accept connections" both times. `docker
    compose up --wait` can report the container healthy off the bootstrap
    server's pg_isready pass, so a client can race the restart and hit
    "FATAL: the database system is starting up". Waiting for the log
    line's second occurrence waits out that restart.
    """
    Services(docker_compose).wait_until_responsive(
        check=_postgres_ready_check(docker_compose, service),
        timeout=timeout,
        pause=pause,
    )


@pytest.fixture(scope="session")
def docker_services(  # noqa: PLR0913 - pytest fixture params can't be restructured
    *,
    docker_compose_command: str,
    docker_compose_file: str,
    docker_compose_project_name: str,
    docker_setup: str,
    docker_cleanup: str,
    tmp_path_factory: pytest.TempPathFactory,
    worker_id: str,
) -> Generator[Services]:
    """Start Docker Compose services with xdist-safe coordination.

    This fixture overrides pytest-docker's docker_services to add FileLock
    coordination. Only the first worker starts Docker Compose; other workers
    wait for the startup file marker and then connect to the existing container.

    Uses reference counting to track active workers - the last worker to finish
    performs the cleanup.

    A run that never reaches the cleanup (a killed controller, a setup command
    that raises, a crashed worker holding a refcount) leaves its containers up.
    The first worker of the next run removes those whose owner is provably dead
    before its own setup (``helpers/docker_sweep.py``, #900), once per run under
    the startup lock.

    Args:
        docker_compose_command: Docker compose command (e.g., "docker compose")
        docker_compose_file: Path to docker-compose.yml
        docker_compose_project_name: Shared project name across workers
        docker_setup: Docker setup command (e.g., "up --build --wait")
        docker_cleanup: Docker cleanup command (e.g., "down -v")
        tmp_path_factory: pytest temp path factory for cross-worker coordination
        worker_id: xdist worker ID used to choose the shared coordination root

    Yields:
        Services object from pytest-docker for port lookups
    """
    docker_compose = DockerComposeExecutor(docker_compose_command, docker_compose_file, docker_compose_project_name)

    # Get a per-invocation directory shared across workers.
    root_tmp = coordination_root(tmp_path_factory, worker_id)
    lock_file = root_tmp / "docker_startup.lock"
    ready_file = root_tmp / "docker_ready.txt"
    refcount_file = root_tmp / "docker_refcount.txt"

    # Startup: increment refcount and start Docker if first worker
    with filelock.FileLock(lock_file):
        # Increment reference count
        count = int(refcount_file.read_text()) if refcount_file.exists() else 0
        count += 1
        refcount_file.write_text(str(count))

        if not ready_file.exists():
            # First worker - sweep leaked runs, then start Docker
            setup_commands = [docker_setup] if isinstance(docker_setup, str) else docker_setup
            removed = start_services(
                docker_compose,
                setup_commands=setup_commands if docker_setup else [],
                own_project=docker_compose_project_name,
                owner=owner_token(controller_pid(worker_id)),
            )
            if removed:
                warnings.warn(
                    f"{HARNESS_SWEEP_REMOVED}: {', '.join(removed)}; set {SWEEP_ENV}=0 to disable cleanup",
                    stacklevel=2,
                )
            wait_for_postgres_ready(docker_compose, "postgres")
            ready_file.write_text("ready")

    # All workers can now use the services
    yield Services(docker_compose)

    # Teardown: decrement refcount and cleanup if last worker
    with filelock.FileLock(lock_file):
        count = int(refcount_file.read_text()) if refcount_file.exists() else 1
        count -= 1
        refcount_file.write_text(str(count))

        if count == 0:
            # Last worker - clean up Docker
            if docker_cleanup:
                cleanup_commands = [docker_cleanup] if isinstance(docker_cleanup, str) else docker_cleanup
                for command in cleanup_commands:
                    docker_compose.execute(command)
            # Clean up marker files for next test run
            ready_file.unlink(missing_ok=True)
            refcount_file.unlink(missing_ok=True)
            (root_tmp / "docker_project_name.txt").unlink(missing_ok=True)
            (root_tmp / "postgres_port.txt").unlink(missing_ok=True)


# =============================================================================
# pytest-xdist Database Isolation Helpers
# =============================================================================


def get_worker_database_name(worker_id: str) -> str:
    """Return database name for xdist worker.

    For pytest-xdist, each worker (gw0, gw1, etc.) gets its own database
    to prevent data conflicts during parallel test execution.

    Args:
        worker_id: pytest-xdist worker ID ("master" when not using xdist)

    Returns:
        Database name: "app_test" for master, "app_test_gw0" etc. for workers
    """
    if worker_id == "master" or not worker_id:
        return "app_test"
    return f"app_test_{worker_id}"


def create_database_if_not_exists(host: str, port: int, db_name: str) -> None:
    """Create database using sync psycopg connection to postgres database.

    Handles race conditions where multiple workers may try to create the
    same database simultaneously by catching DuplicateDatabase errors.

    Args:
        host: PostgreSQL host
        port: PostgreSQL port
        db_name: Name of database to create
    """
    conn_str = f"host={host} port={port} user=app password=app dbname=postgres"
    # Another worker may have created it first - suppress that specific error
    with (
        psycopg.connect(conn_str, autocommit=True) as conn,
        contextlib.suppress(psycopg.errors.DuplicateDatabase),
    ):
        conn.execute(sql.SQL("CREATE DATABASE {}").format(sql.Identifier(db_name)))


def drop_database_if_exists(host: str, port: int, db_name: str) -> None:
    """Drop database at session end for cleanup.

    Terminates any active connections to the database before dropping.

    Args:
        host: PostgreSQL host
        port: PostgreSQL port
        db_name: Name of database to drop
    """
    conn_str = f"host={host} port={port} user=app password=app dbname=postgres"
    with psycopg.connect(conn_str, autocommit=True) as conn:
        # Terminate active connections to the database
        conn.execute(
            sql.SQL("SELECT pg_terminate_backend(pid) FROM pg_stat_activity WHERE datname = %s"),
            (db_name,),
        )
        conn.execute(sql.SQL("DROP DATABASE IF EXISTS {}").format(sql.Identifier(db_name)))


@pytest.fixture(scope="session")
def database_url(
    docker_ip: str,
    docker_services: object,
    worker_id: str,
    tmp_path_factory: pytest.TempPathFactory,
) -> Generator[str]:
    """Get database URL with per-worker isolation and shared Docker container.

    Uses FileLock to ensure only one worker starts Docker Compose.
    All workers share the same Postgres container but get separate databases.

    For pytest-xdist compatibility, creates a separate database for each worker:
    - master (no xdist): app_test
    - gw0: app_test_gw0
    - gw1: app_test_gw1
    - etc.

    Sets DATABASE_URL environment variable for Alembic migrations (which run in
    subprocess), but does NOT mutate the global settings singleton to preserve
    pytest-xdist compatibility. Individual test sessions create fresh Settings
    instances via test_settings fixture.

    Args:
        docker_ip: Docker host IP from docker_services
        docker_services: pytest-docker services fixture
        worker_id: pytest-xdist worker ID ("master" when not using xdist)
        tmp_path_factory: pytest temp path factory for cross-worker coordination

    Yields:
        Database URL for test Postgres instance
    """
    # Get a per-invocation directory shared across workers for coordination files.
    root_tmp = coordination_root(tmp_path_factory, worker_id)
    lock_file = root_tmp / "postgres.lock"
    port_file = root_tmp / "postgres_port.txt"

    with filelock.FileLock(lock_file):
        if port_file.exists():
            # Another worker already started Docker - read the port
            port = int(port_file.read_text())
        else:
            # First worker - start Docker and save port
            port = docker_services.port_for("postgres", POSTGRES_PORT)  # type: ignore[attr-defined]

            def is_responsive() -> bool:
                try:
                    socket.create_connection((docker_ip, port), timeout=SOCKET_TIMEOUT_SECONDS).close()
                except OSError:
                    return False
                return True

            docker_services.wait_until_responsive(  # type: ignore[attr-defined]
                timeout=DOCKER_TIMEOUT_SECONDS,
                pause=DOCKER_PAUSE_SECONDS,
                check=is_responsive,
            )
            port_file.write_text(str(port))

    # Get worker-specific database name
    db_name = get_worker_database_name(worker_id)

    # Create the database if it doesn't exist
    create_database_if_not_exists(docker_ip, port, db_name)

    # Build URL with worker-specific database
    url = f"postgresql+asyncpg://app:app@{docker_ip}:{port}/{db_name}"
    os.environ["DATABASE_URL"] = url

    yield url

    # Cleanup: drop worker database (skip for master to allow debugging)
    if worker_id != "master":
        drop_database_if_exists(docker_ip, port, db_name)


@pytest.fixture(scope="session")
def alembic_config(database_url: str) -> Config:
    # Find alembic.ini at project root (3 levels up from conftest.py)
    project_root = Path(__file__).parent.parent.parent
    alembic_ini_path = project_root / "alembic.ini"

    config = Config(str(alembic_ini_path))
    config.set_main_option(
        "sqlalchemy.url",
        database_url.replace("postgresql+asyncpg", "postgresql+psycopg"),
    )
    return config


@pytest.fixture(scope="session")
def alembic_engine(database_url: str) -> Generator[Engine]:
    url = make_url(database_url)
    if url.drivername.endswith("asyncpg"):
        url = url.set(drivername=url.drivername.replace("asyncpg", "psycopg"))
    engine = create_engine(url)
    yield engine
    engine.dispose()


def run_migrations(config: Config, engine: Engine) -> None:
    with engine.connect() as connection:
        config.attributes["connection"] = connection
        try:
            command.upgrade(config, "head")
        finally:
            config.attributes.pop("connection", None)
        connection.commit()


async def truncate_tables(engine: AsyncEngine) -> None:
    """Empty every table, paying for a TRUNCATE only on the ones a test left rows in.

    ``TRUNCATE`` swaps a table's storage even when it is empty, so truncating
    the whole schema before each of the ~2,000 database tests dominated the
    suite's setup time. One ``EXISTS`` probe per table is a single round trip
    over empty tables, and truncating just the non-empty ones leaves the same
    state: an empty table is already what ``TRUNCATE`` would produce, as long as
    no sequence has advanced (``assert_no_sequences`` guards that premise).
    ``CASCADE`` still reaches any referencing table, as before.
    """
    table_names = [table.name for table in SQLModel.metadata.sorted_tables]
    if not table_names:
        return
    quote = engine.sync_engine.dialect.identifier_preparer.quote
    probe = " UNION ALL ".join(
        f"SELECT '{name}' AS name WHERE EXISTS (SELECT 1 FROM {quote(name)})" for name in table_names
    )
    async with engine.begin() as connection:
        populated = (await connection.execute(text(probe))).scalars().all()
        if populated:
            await connection.execute(
                text("TRUNCATE TABLE " + ", ".join(quote(name) for name in populated) + " RESTART IDENTITY CASCADE")
            )


def assert_no_sequences(engine: Engine) -> None:
    """Fail loudly if the schema grows a sequence, which ``truncate_tables`` does not reset on empty tables.

    ``RESTART IDENTITY`` only matters for a table that owns a sequence; the
    schema has none (every key is a UUID or a natural key). A table that gained
    one would keep its advanced counter across tests once the table was empty,
    so the premise is checked once per worker rather than assumed.
    """
    with engine.connect() as connection:
        sequences = connection.execute(text("SELECT sequencename FROM pg_sequences")).scalars().all()
    assert not sequences, (
        f"the schema now has sequences {sequences}: truncate_tables must RESTART IDENTITY on them even when empty"
    )


@pytest.fixture(scope="session")
def migrated_database(alembic_config: Config, alembic_engine: Engine) -> None:
    run_migrations(alembic_config, alembic_engine)
    assert_no_sequences(alembic_engine)


@pytest.fixture
async def engine(database_url: str, migrated_database: None) -> AsyncGenerator[AsyncEngine]:  # noqa: ARG001
    """Create an async database engine for one test.

    Each test gets its own engine so its connection pool stays on the test's
    event loop. The database itself is migrated once per worker by the
    ``migrated_database`` session fixture.

    Args:
        database_url: Worker-specific database URL from database_url fixture
    Yields:
        AsyncEngine for this test worker's database
    """
    test_engine = create_async_engine(database_url, pool_size=5, max_overflow=5)
    global_test_engine = create_async_engine(database_url, poolclass=NullPool)

    # Keep the legacy global session maker on a no-pool engine. The capture CLI
    # starts its own event loop in a worker thread, so pooled connections from
    # the test loop cannot safely be shared with it.
    db_session.engine = global_test_engine
    db_session.async_session_maker = create_session_maker(global_test_engine)

    yield test_engine

    await test_engine.dispose()
    await global_test_engine.dispose()


@pytest.fixture
def session_maker(engine: AsyncEngine) -> async_sessionmaker[AsyncSession]:
    return async_sessionmaker(engine, expire_on_commit=False, class_=AsyncSession)


@pytest.fixture
async def session(
    session_maker: async_sessionmaker[AsyncSession],
    reset_db: None,  # noqa: ARG001 - Ensure DB reset happens first
) -> AsyncGenerator[AsyncSession]:
    """Provide a database session for tests that need direct database access."""
    async with session_maker() as session:
        yield session


@pytest.fixture(autouse=True)
async def reset_db(engine: AsyncEngine) -> None:
    await truncate_tables(engine)


@pytest.fixture(autouse=True)
def fresh_stream_state() -> Generator[None]:
    """``stream_service``'s queue map is process-lifetime state; a test must not inherit another's.

    Root-level and autouse for the same reason ``reset_db`` is: every test in
    both ``tests/unit`` and ``tests/integration`` gets a clean slate without
    having to declare it, rather than each file that touches ``stream_service``
    redefining the same before/after reset.
    """
    stream_service.reset()
    yield
    stream_service.reset()


@pytest.fixture(autouse=True)
def fresh_hold_fractions() -> Generator[None]:
    """The balance check's hold-fraction caches are process-lifetime state; a test must not inherit another's.

    D-NET (ARCHITECTURE.md). Root-level and autouse
    for ``fresh_stream_state``'s reason: ``tests/unit`` and
    ``tests/integration`` both price conditional effects. Being autouse, it is
    set up before and torn down after any ``monkeypatch`` a test requests, so a
    patched synthetic history is undone before the final clear and no
    synthetic fraction survives into the next test.
    """
    check.clear_hold_fraction_caches()
    yield
    check.clear_hold_fraction_caches()


@pytest.fixture(autouse=True)
def balance_gate_enforced(monkeypatch: pytest.MonkeyPatch) -> None:
    """A balance verdict refuses in every test unless that test opts into ``record`` (#607).

    ``settings`` is built from the process environment and a local ``.env``, so
    a developer with ``ISEKAI_BALANCE_GATE=record`` exported for a tuning run
    would otherwise turn every rejection test red. A test that wants the other
    mode requests its own fixture, which instantiates after this one and wins.
    """
    monkeypatch.setattr(settings, "balance_gate", "enforce")


@pytest.fixture(autouse=True)
def spawn_attributes_off(monkeypatch: pytest.MonkeyPatch) -> None:
    """Hold the pre-flip, gate-off shape in every test unless a test opts in (RFC 0012 A2).

    The shipped default is on (RFC 0013 A1), so this pin is what keeps the
    golden digests and the gate-off tests stable, whatever a developer has
    exported: ``settings`` reads the process environment and a local ``.env``,
    so ``ISEKAI_SPAWN_ATTRIBUTES`` set either way would otherwise move every
    golden digest and every test that compares a generated persona to one
    built by hand. The shipped default itself is asserted by ``test_config.py``
    and by ``TestStatBlocks`` in ``test_floor_service.py``. A test that wants
    blocks requests ``spawn_attributes_on``; a test that asserts the gate is
    off requests this fixture explicitly, which survives a later pin removal.
    """
    monkeypatch.setattr(settings, "spawn_attributes", False)


@pytest.fixture
def spawn_attributes_on(monkeypatch: pytest.MonkeyPatch) -> None:
    """Turn the producer gate on for one test: generation derives blocks (RFC 0012 A2).

    Requested explicitly, so it instantiates after the autouse ``spawn_attributes_off`` pin and wins over it.
    It does not test the shipped default; ``TestStatBlocks`` does, without this fixture.
    """
    monkeypatch.setattr(settings, "spawn_attributes", True)


@pytest.fixture(autouse=True)
def floor_points_off(monkeypatch: pytest.MonkeyPatch) -> None:
    """No floor spends a point pool unless a test opts in (RFC 0021 A1).

    ``spawn_attributes_off``'s reason: ``settings`` reads the process
    environment and a local ``.env``, so ``ISEKAI_FLOOR_POINTS=true`` exported
    would otherwise move every golden digest. The shipped default itself is
    asserted by ``test_config.py``.
    """
    monkeypatch.setattr(settings, "floor_points", False)


@pytest.fixture
def floor_points_on(monkeypatch: pytest.MonkeyPatch) -> None:
    """Turn the point pool on for one test; instantiates after the autouse ``floor_points_off`` and wins over it."""
    monkeypatch.setattr(settings, "floor_points", True)


@pytest.fixture(autouse=True)
def typed_effects_off(monkeypatch: pytest.MonkeyPatch) -> None:
    """No prompt offers the model a ``damage_type`` unless a test opts in (RFC 0012 A3).

    ``balance_gate_enforced``'s reason: ``settings`` reads the process
    environment and a local ``.env``, so a developer with
    ``ISEKAI_TYPED_EFFECTS=true`` exported would otherwise move every prompt
    hash, every prompt snapshot and every recorded fixture key. A test that
    wants the field offered requests ``typed_effects_on``.
    """
    monkeypatch.setattr(settings, "typed_effects", False)


@pytest.fixture
def typed_effects_on(monkeypatch: pytest.MonkeyPatch) -> None:
    """Turn the producer setting on for one test: the schema and prompt offer ``damage_type`` (RFC 0012 A3).

    Requested explicitly, so it instantiates after the autouse ``typed_effects_off`` pin and wins over it.
    """
    monkeypatch.setattr(settings, "typed_effects", True)


@pytest.fixture(autouse=True)
def shape_effects_off(monkeypatch: pytest.MonkeyPatch) -> None:
    """No prompt offers the model a ``shape`` effect unless a test opts in (RFC 0012 A7).

    ``typed_effects_off``'s reason: a developer with ``ISEKAI_SHAPE_EFFECTS=true``
    exported would otherwise move every prompt hash, every prompt snapshot and
    every recorded fixture key. A test that wants the form offered requests
    ``shape_effects_on``.
    """
    monkeypatch.setattr(settings, "shape_effects", False)


@pytest.fixture
def shape_effects_on(monkeypatch: pytest.MonkeyPatch) -> None:
    """Turn the producer setting on for one test: the schema and prompt offer a ``shape`` (RFC 0012 A7).

    Requested explicitly, so it instantiates after the autouse ``shape_effects_off`` pin and wins over it.
    """
    monkeypatch.setattr(settings, "shape_effects", True)


@pytest.fixture(autouse=True)
def offer_slot_reserve_off(monkeypatch: pytest.MonkeyPatch) -> None:
    """No model-call slot is held back for offers unless a test opts in (#916).

    The shipped default reserves one of the two shared slots for level-up
    offer candidates, so non-offer work holds at most one. Many suites park
    two mining, invention or generation jobs on both slots to queue work
    behind a full cap; with the reserve on, the second of those would never
    enter. ``typed_effects_off``'s reason applies too: ``settings`` reads the
    process environment and a local ``.env``, so a developer's
    ``ORACLE_OFFER_RESERVED_SLOTS`` would otherwise move the arithmetic. The
    shipped default itself is asserted by ``test_config.py``. A test that
    wants the reserve requests ``offer_slot_reserve_on``. The pin is read when
    ``model_call_semaphore()`` builds its gate, once per event loop, so it
    holds for every per-test loop.
    """
    monkeypatch.setattr(settings, "oracle_offer_reserved_slots", 0)


@pytest.fixture
def offer_slot_reserve_on(monkeypatch: pytest.MonkeyPatch) -> None:
    """Hold one model-call slot back for level-up offer candidates for one test: the shipped default (#916).

    Requested explicitly, so it instantiates after the autouse ``offer_slot_reserve_off`` pin and wins over it.
    """
    monkeypatch.setattr(settings, "oracle_offer_reserved_slots", 1)


_REAL_PRICE_STACKS = offer_service._price_stacks
"""The production function, captured at import.

``stack_pricing_off`` has replaced the module attribute by the time a test opts back in.
"""


@pytest.fixture(autouse=True)
def stack_pricing_off(monkeypatch: pytest.MonkeyPatch) -> None:
    """No offer prices its armed stack unless a test opts in (RFC 0016 A1).

    A post-ready pricing would run real 1000-fight sims (about 0.5 CPU s each, 1.5 to 3 s under
    coverage) after every offer these suites collect. The suites that stub only ``check_balance``
    would pay for a measurement they do not assert on. A test that wants the pricing requests
    ``stack_pricing_on``. This is a test seam, not a production switch: production always prices.
    """
    monkeypatch.setattr(offer_service, "_price_stacks", _noop_price_stacks)


async def _noop_price_stacks(*_args: object, **_kwargs: object) -> None:
    return None


@pytest.fixture
def stack_pricing_on(monkeypatch: pytest.MonkeyPatch) -> None:
    """Price every offer's armed stack for one test: the shipped behaviour (RFC 0016 A1).

    Requested explicitly, so it instantiates after the autouse ``stack_pricing_off`` pin and wins
    over it. It restores the import-time capture, not a read of the module the autouse fixture has
    already patched.
    """
    monkeypatch.setattr(offer_service, "_price_stacks", _REAL_PRICE_STACKS)


class TestAuthMiddleware(BaseHTTPMiddleware):
    """Test middleware that injects a test user and tenant context into all requests.

    Supports header-based user and organization specification for test isolation:
    - X-Test-User-ID: UUID of the user to authenticate as
    - X-Test-Org-ID: UUID of the organization to scope to

    If headers are not provided, uses default test user.
    """

    async def dispatch(
        self,
        request: Request,
        call_next: Any,  # noqa: ANN401
    ) -> Response:
        """Inject test user and tenant context into request state.

        Phase 4 update: Also injects Oathkeeper-style headers (X-User-ID, X-Email, X-Selected-Org)
        so that get_user_from_headers dependency can validate organization membership.

        Checks for X-Test-User-ID and X-Test-Org-ID headers to allow tests to
        specify which user is making the request. If headers are provided, uses
        those values. Otherwise uses default test user.

        Looks up the user's actual role from the database for proper RBAC testing.
        """
        # Try to get user and org from headers (for role-based testing)
        user_id_header = request.headers.get("X-Test-User-ID")
        org_id_header = request.headers.get("X-Test-Org-ID")

        if user_id_header and org_id_header:
            # Test-specified user
            test_user = CurrentUser(
                id=UUID(user_id_header),
                email="test@example.com",
                organization_id=UUID(org_id_header),
            )
        else:
            # Default fallback test user
            test_user = CurrentUser(
                id=UUID("00000000-0000-0000-0000-000000000001"),
                email="testuser@example.com",
                organization_id=UUID("00000000-0000-0000-0000-000000000000"),
            )

        # Phase 4: Inject Oathkeeper-style headers for get_user_from_headers validation
        # Modify the scope's headers list directly (lowercase keys as per ASGI spec)
        scope = request.scope
        headers_list = list(scope["headers"])
        headers_list.append((b"x-user-id", str(test_user.id).encode()))
        headers_list.append((b"x-email", test_user.email.encode()))
        if test_user.organization_id:
            headers_list.append((b"x-selected-org", str(test_user.organization_id).encode()))
        scope["headers"] = headers_list

        request.state.user = test_user

        # Look up the user's actual role from the database for proper RBAC testing
        async with request.app.state.async_session_maker() as session:
            result = await session.execute(
                select(Membership.role)
                .where(Membership.user_id == test_user.id)
                .where(Membership.organization_id == test_user.organization_id)
            )
            user_role = result.scalar_one_or_none()

            # Default to OWNER if no membership exists (for backwards compatibility with fixtures)
            if user_role is None:
                user_role = MembershipRole.OWNER

            # Set tenant context with actual role from database
            request.state.tenant = TenantContext(
                organization_id=test_user.organization_id,  # type: ignore[arg-type]
                user_id=test_user.id,
                role=user_role,
            )

        response: Response = await call_next(request)
        return response


def without_auth_middleware(app: FastAPI) -> list[Middleware]:
    """Return app.user_middleware with any AuthMiddleware entries removed.

    Compares by class identity, not name, so a shadow import or class
    merely named AuthMiddleware doesn't silently match.
    """
    return [m for m in app.user_middleware if cast(object, m.cls) is not AuthMiddleware]


@pytest.fixture
async def client_bypass_auth(
    engine: AsyncEngine,
    session_maker: async_sessionmaker[AsyncSession],
) -> AsyncGenerator[AsyncClient]:
    """Test client that injects Oathkeeper-style auth headers.

    Simulates Oathkeeper API gateway by injecting X-User-ID and X-Email headers
    that the backend expects from the header-based authentication.

    Default test user:
    - X-User-ID: 00000000-0000-0000-0000-000000000001
    - X-Email: testuser@example.com
    """

    async def get_session_override() -> AsyncGenerator[AsyncSession]:
        async with session_maker() as session:
            yield session

    # Set app.state for pytest-xdist compatibility (lifespan pattern)
    app.state.engine = engine
    app.state.async_session_maker = session_maker

    # Override session dependency
    app.dependency_overrides[get_session] = get_session_override

    # Phase 4: Override get_user_from_headers to bypass org membership validation in tests
    # TestAuthMiddleware already validates membership when setting request.state.user
    async def get_user_from_headers_test_override(
        parsed_headers: Annotated[tuple[UUID, str, UUID | None], Depends(_parse_user_headers)],
    ) -> CurrentUser:
        """Test override that skips database membership validation.

        TestAuthMiddleware already ensures the default test user has a valid
        membership to the test organization. This override bypasses the database
        query while still parsing headers correctly.

        For tests that override headers (X-User-ID, X-Email), we construct a new
        CurrentUser from the parsed headers rather than using request.state.user.
        """
        user_id, email, organization_id = parsed_headers
        return CurrentUser(id=user_id, email=email, organization_id=organization_id)

    # We need both dependencies - parse headers normally, but skip DB validation
    app.dependency_overrides[get_user_from_headers] = get_user_from_headers_test_override

    # Reset middleware stack to allow modifications
    app.middleware_stack = None

    # Remove AuthMiddleware if present and add TestAuthMiddleware that injects test user
    app.user_middleware = without_auth_middleware(app)
    app.add_middleware(TestAuthMiddleware)

    # Need to rebuild the middleware stack
    app.middleware_stack = app.build_middleware_stack()

    transport = ASGITransport(app=app)
    async with AsyncClient(transport=transport, base_url="http://test") as client:
        # Inject default Oathkeeper headers for all requests
        # Phase 4: Added X-Selected-Org header for organization context
        client.headers.update(
            {
                "X-User-ID": "00000000-0000-0000-0000-000000000001",
                "X-Email": "testuser@example.com",
                "X-Selected-Org": "00000000-0000-0000-0000-000000000000",
            }
        )
        yield client

    app.dependency_overrides.clear()


@pytest.fixture
async def authenticated_client(
    engine: AsyncEngine,
    session_maker: async_sessionmaker[AsyncSession],
) -> AsyncGenerator[AsyncClient]:
    """Test client that keeps AuthMiddleware and requires valid JWT tokens.

    Use this fixture for tests that need to verify auth behavior. Set Authorization
    header with a valid JWT token.

    Example:
        async def test_protected_endpoint(authenticated_client):
            response = await authenticated_client.get(
                "/protected",
                headers={"Authorization": f"Bearer {valid_token}"}
            )
            assert response.status_code == 200
    """

    async def get_session_override() -> AsyncGenerator[AsyncSession]:
        async with session_maker() as session:
            yield session

    # Set app.state for pytest-xdist compatibility (lifespan pattern)
    app.state.engine = engine
    app.state.async_session_maker = session_maker

    # Override session dependency
    app.dependency_overrides[get_session] = get_session_override

    # Reset middleware stack to allow modifications
    app.middleware_stack = None

    # Keep AuthMiddleware but rebuild stack to apply overrides
    app.middleware_stack = app.build_middleware_stack()

    transport = ASGITransport(app=app)
    async with AsyncClient(transport=transport, base_url="http://test") as client:
        yield client

    app.dependency_overrides.clear()


@pytest.fixture
async def client(
    engine: AsyncEngine,
    session_maker: async_sessionmaker[AsyncSession],
) -> AsyncGenerator[AsyncClient]:
    """HTTP client that injects Oathkeeper-style auth headers.

    Simulates Oathkeeper API gateway by injecting X-User-ID and X-Email headers
    that the backend expects from the header-based authentication.

    Default test user:
    - X-User-ID: 00000000-0000-0000-0000-000000000001
    - X-Email: testuser@example.com

    To test with different user:
        response = await client.get(
            "/users/123",
            headers={
                "X-User-ID": "different-user-id",
                "X-Email": "other@example.com"
            }
        )

    Note: These headers are automatically injected into all requests made
    through this client. Override by passing custom headers as shown above.
    """

    async def get_session_override() -> AsyncGenerator[AsyncSession]:
        async with session_maker() as session:
            yield session

    # Set app.state for pytest-xdist compatibility (lifespan pattern)
    app.state.engine = engine
    app.state.async_session_maker = session_maker

    # Override session dependency
    app.dependency_overrides[get_session] = get_session_override

    # Phase 4: Override get_user_from_headers to bypass org membership validation in tests
    # TestAuthMiddleware already validates membership when setting request.state.user
    async def get_user_from_headers_test_override(
        parsed_headers: Annotated[tuple[UUID, str, UUID | None], Depends(_parse_user_headers)],
    ) -> CurrentUser:
        """Test override that skips database membership validation.

        TestAuthMiddleware already ensures the default test user has a valid
        membership to the test organization. This override bypasses the database
        query while still parsing headers correctly.

        For tests that override headers (X-User-ID, X-Email), we construct a new
        CurrentUser from the parsed headers rather than using request.state.user.
        """
        user_id, email, organization_id = parsed_headers
        return CurrentUser(id=user_id, email=email, organization_id=organization_id)

    # We need both dependencies - parse headers normally, but skip DB validation
    app.dependency_overrides[get_user_from_headers] = get_user_from_headers_test_override

    # Reset middleware stack to allow modifications
    app.middleware_stack = None

    # Remove AuthMiddleware if present and add TestAuthMiddleware that injects test user
    app.user_middleware = without_auth_middleware(app)
    app.add_middleware(TestAuthMiddleware)

    # Need to rebuild the middleware stack
    app.middleware_stack = app.build_middleware_stack()

    transport = ASGITransport(app=app)
    async with AsyncClient(transport=transport, base_url="http://test") as client:
        # Inject default Oathkeeper headers for all requests
        # Phase 4: Added X-Selected-Org header for organization context
        client.headers.update(
            {
                "X-User-ID": "00000000-0000-0000-0000-000000000001",
                "X-Email": "testuser@example.com",
                "X-Selected-Org": "00000000-0000-0000-0000-000000000000",
            }
        )
        yield client

    app.dependency_overrides.clear()


@pytest.fixture
async def test_user(client: AsyncClient) -> dict[str, Any]:
    """Create a test user and return user data.

    Note: Uses a unique email to avoid conflict with the default test user
    created by default_auth_user_in_org fixture (testuser@example.com).
    """
    response = await client.post(
        "/users",
        json={
            "name": "Test User",
            "email": "fixture-test-user@example.com",
        },
    )
    assert response.status_code == HTTPStatus.CREATED
    data: dict[str, Any] = response.json()
    return data


@pytest.fixture
async def test_organization(client: AsyncClient) -> dict[str, Any]:
    """Create a test organization and return organization data.

    Note: Uses client_bypass_auth which bypasses AuthMiddleware,
    so no membership creation is needed for the default test user.
    """
    response = await client.post(
        "/organizations",
        json={"name": "Test Organization"},
    )
    assert response.status_code == HTTPStatus.CREATED
    data: dict[str, Any] = response.json()
    return data


@pytest.fixture
async def multiple_users(client: AsyncClient) -> list[dict[str, Any]]:
    """Create multiple test users with varying data."""
    users = []
    for i in range(3):
        response = await client.post(
            "/users",
            json={
                "name": f"User {i}",
                "email": f"user{i}@example.com",
            },
        )
        assert response.status_code == HTTPStatus.CREATED
        users.append(response.json())
    return users


@pytest.fixture
async def user_with_org(
    client: AsyncClient,
    test_user: dict[str, Any],
    test_organization: dict[str, Any],
) -> tuple[dict[str, Any], dict[str, Any]]:
    """Create a user with an organization membership."""
    # Create membership
    membership_response = await client.post(
        "/memberships",
        json={
            "user_id": test_user["id"],
            "organization_id": test_organization["id"],
        },
    )
    assert membership_response.status_code == HTTPStatus.CREATED

    # Return user and org
    return test_user, test_organization


@pytest.fixture(autouse=True)
async def default_auth_user_in_org(
    engine: AsyncEngine,
    session_maker: async_sessionmaker[AsyncSession],
    reset_db: None,  # noqa: ARG001 - Ensure DB is reset before creating default user/org
) -> None:
    """Ensure default test user and default org exist with OWNER membership.

    This fixture creates the user/org/membership required for tests that rely on
    the default auth middleware credentials to have RBAC permissions.

    Runs automatically for all tests (autouse=True) so tests don't need to declare it.
    """
    test_org_id = UUID("00000000-0000-0000-0000-000000000000")
    test_user_id = UUID("00000000-0000-0000-0000-000000000001")

    # Keep app.state aligned with the per-test engine for fixtures that use the
    # real authentication middleware instead of one of the client fixtures.
    app.state.engine = engine
    app.state.async_session_maker = session_maker

    async with session_maker() as session:
        session.add(
            User(
                id=test_user_id,
                email="testuser@example.com",
                name="Test User",
            )
        )
        session.add(Organization(id=test_org_id, name="Test Organization"))
        # The models only expose foreign-key columns, so commit the parents
        # before inserting the membership row.
        await session.commit()
        session.add(
            Membership(
                user_id=test_user_id,
                organization_id=test_org_id,
                role=MembershipRole.OWNER,
            )
        )
        await session.commit()


# =============================================================================
# HTTP Client Mock Fixtures for Auth Tests
# =============================================================================


@pytest.fixture
def mock_http_client_factory() -> Generator[Any]:
    """Factory for creating properly configured mock HTTP clients.

    Creates mock HTTP clients that correctly implement the async context manager
    protocol to avoid RuntimeWarnings from unawaited coroutines.

    Usage:
        def test_auth0_success(mock_http_client_factory):
            mock_client = mock_http_client_factory(
                get_response={"sub": "user-123", "email": "test@example.com"},
                get_status=200,
            )
            with patch("isekai_oracle.core.auth.http_client", return_value=mock_client):
                # test code

    Args:
        get_response: JSON response for GET requests
        post_response: JSON response for POST requests
        get_status: HTTP status code for GET responses (default: 200)
        post_status: HTTP status code for POST responses (default: 200)
        get_side_effect: Exception to raise on GET (for error testing)
        post_side_effect: Exception to raise on POST (for error testing)

    Returns:
        Factory function that creates configured mock clients
    """

    def _create_mock(  # noqa: PLR0913 - factory needs all params for flexibility
        *,
        get_response: dict[str, Any] | None = None,
        post_response: dict[str, Any] | None = None,
        get_status: int = 200,
        post_status: int = 200,
        get_side_effect: Exception | None = None,
        post_side_effect: Exception | None = None,
    ) -> MagicMock:
        mock_client = AsyncMock()

        # Configure async context manager properly to avoid RuntimeWarnings
        mock_client.__aenter__.return_value = mock_client
        mock_client.__aexit__ = AsyncMock(return_value=None)

        # Configure GET
        if get_side_effect:
            mock_client.get = AsyncMock(side_effect=get_side_effect)
        else:
            get_mock_response = MagicMock()
            get_mock_response.status_code = get_status
            get_mock_response.json.return_value = get_response or {}
            get_mock_response.raise_for_status = MagicMock()
            mock_client.get = AsyncMock(return_value=get_mock_response)

        # Configure POST
        if post_side_effect:
            mock_client.post = AsyncMock(side_effect=post_side_effect)
        else:
            post_mock_response = MagicMock()
            post_mock_response.status_code = post_status
            post_mock_response.json.return_value = post_response or {}
            post_mock_response.raise_for_status = MagicMock()
            mock_client.post = AsyncMock(return_value=post_mock_response)

        return mock_client

    return _create_mock  # type: ignore[return-value]
