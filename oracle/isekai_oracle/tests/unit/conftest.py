"""Conftest for unit tests.

Overrides autouse fixtures from parent conftest to allow running
unit tests without database dependencies.
"""

from collections.abc import AsyncGenerator, Iterator

import pytest
from sqlalchemy.ext.asyncio import AsyncEngine, AsyncSession

from isekai_oracle.contract import clash, opposition, rider

# Import the settings fixtures (they don't require database)
from isekai_oracle.tests.fixtures.settings import (  # noqa: F401
    test_settings,
    test_settings_factory,
    test_settings_with_activity_logging_disabled,
    test_settings_with_auth,
    test_settings_with_storage,
)


@pytest.fixture(autouse=True)
async def reset_db() -> None:
    """Override the parent reset_db fixture to be a no-op for unit tests."""


@pytest.fixture(autouse=True)
async def default_auth_user_in_org() -> None:
    """Override the parent default_auth_user_in_org fixture to be a no-op for unit tests."""


@pytest.fixture(autouse=True)
def fresh_opposition_table() -> Iterator[None]:
    """Clear the cached opposition table before and after each test, so a doctored one never reaches a later test.

    RFC 0013 S2, proposal D-OPPOSE. Autouse, so it is set up before and torn
    down after any ``monkeypatch`` a test requests: the after-clear runs once
    the real ``load_schema`` is back (``tests/helpers/opposition.py`` doctors it).
    """
    opposition.opposition_table.cache_clear()
    yield
    opposition.opposition_table.cache_clear()


@pytest.fixture(autouse=True)
def fresh_rider_table() -> Iterator[None]:
    """Clear the cached rider table before and after each test, so a doctored one never reaches a later test.

    RFC 0014 A1, proposal D-RIDERTABLE (not yet in ARCHITECTURE.md). Autouse
    for the same reason as ``fresh_opposition_table``: the after-clear runs
    once the real ``load_schema`` is back (``tests/helpers/rider.py`` doctors it).
    """
    rider.rider_table.cache_clear()
    yield
    rider.rider_table.cache_clear()


@pytest.fixture(autouse=True)
def fresh_clash_table() -> Iterator[None]:
    """Clear the cached clash table before and after each test, so a doctored one never reaches a later test.

    RFC 0020 S2, proposal D-ODDS (not yet in ARCHITECTURE.md). Autouse for the
    same reason as ``fresh_opposition_table``: the after-clear runs once the
    real ``load_schema`` is back (``tests/helpers/clash.py`` doctors it).
    """
    clash.clash_table.cache_clear()
    yield
    clash.clash_table.cache_clear()


@pytest.fixture
async def engine() -> AsyncGenerator[AsyncEngine]:
    """Override engine fixture - unit tests should not use this."""
    error_msg = "Unit tests should not require database engine"
    raise NotImplementedError(error_msg)


@pytest.fixture
async def session() -> AsyncGenerator[AsyncSession]:
    """Override session fixture - unit tests should not use this."""
    error_msg = "Unit tests should not require database session"
    raise NotImplementedError(error_msg)
