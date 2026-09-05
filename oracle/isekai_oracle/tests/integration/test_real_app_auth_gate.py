"""Verify the real (unmodified) app object's behavior with auth disabled.

The rest of the integration suite runs through conftest.py's `client` fixture,
which patches TestAuthMiddleware onto the app to simulate an auth-enabled
environment. `main.py` itself (auth_enabled=false) never registers
AuthMiddleware or TenantIsolationMiddleware, so `request.state.tenant` is
never populated for a real request. That means list_orgs/list_memberships_endpoint's
TenantDep unconditionally 401s for every caller, including legitimate
same-org ones -- correct fail-closed behavior, but otherwise untested and
invisible because every other test masks it via TestAuthMiddleware.

These tests build the app directly, with TestAuthMiddleware stripped out,
to exercise the actual unmodified app's behavior.
"""

from http import HTTPStatus

import pytest
from httpx import ASGITransport, AsyncClient

from isekai_oracle.main import app


def _strip_test_auth_middleware() -> None:
    """Remove any TestAuthMiddleware a prior test's `client` fixture added.

    The app object is a module-level singleton shared across the whole test
    session, and conftest's client fixtures permanently append
    TestAuthMiddleware to it. Strip it (and any dependency overrides) so this
    test sees the real, unmodified app -- not a prior test's leftover state.
    """
    app.dependency_overrides.clear()
    app.middleware_stack = None
    app.user_middleware = [m for m in app.user_middleware if getattr(m.cls, "__name__", "") != "TestAuthMiddleware"]
    app.middleware_stack = app.build_middleware_stack()


class TestRealAppRequiresAuthContext:
    """auth_enabled=false means these endpoints 401 for everyone, not just
    cross-tenant callers, until the auth-enablement follow-up lands."""

    @pytest.mark.asyncio
    async def test_list_organizations_401s_without_auth_middleware(self) -> None:
        _strip_test_auth_middleware()
        transport = ASGITransport(app=app)
        async with AsyncClient(transport=transport, base_url="http://test") as client:
            response = await client.get("/organizations")
        assert response.status_code == HTTPStatus.UNAUTHORIZED

    @pytest.mark.asyncio
    async def test_list_memberships_401s_without_auth_middleware(self) -> None:
        _strip_test_auth_middleware()
        transport = ASGITransport(app=app)
        async with AsyncClient(transport=transport, base_url="http://test") as client:
            response = await client.get("/memberships")
        assert response.status_code == HTTPStatus.UNAUTHORIZED
