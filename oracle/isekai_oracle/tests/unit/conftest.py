"""Conftest for unit tests.

Overrides autouse fixtures from parent conftest to allow running
unit tests without database dependencies.
"""

from collections.abc import AsyncGenerator, Iterator

import pytest
from sqlalchemy.ext.asyncio import AsyncEngine, AsyncSession

from isekai_oracle.contract import opposition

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


@pytest.fixture
def fresh_opposition_table() -> Iterator[None]:
    """Clear the cached table before and after each test, so a doctored one never reaches a later test.

    The order against ``monkeypatch`` does not matter: the parent conftest's
    autouse fixtures already take ``monkeypatch``, so it is set up first and
    undone last, and a clear only empties the cache, never refills it, so the
    next read is from whatever ``load_schema`` is then in place. Not autouse:
    a suite that doctors the opposition table (``tests/helpers/opposition.py``)
    asks for it with ``pytest.mark.usefixtures("fresh_opposition_table")``.
    """
    opposition.opposition_table.cache_clear()
    yield
    opposition.opposition_table.cache_clear()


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
