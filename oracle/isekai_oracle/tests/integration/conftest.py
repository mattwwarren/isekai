"""Shared fixtures for integration tests."""

import pytest
from sqlalchemy.ext.asyncio import AsyncSession

from isekai_oracle.models.membership import Membership
from isekai_oracle.models.organization import Organization
from isekai_oracle.models.user import User


@pytest.fixture
async def org_b_with_membership(session: AsyncSession) -> tuple[Organization, User, Membership]:
    """Organization B with User B as a member, owned by a user who is NOT the
    default test user.

    Used to prove the default test user's listings exclude orgs/memberships
    it does not belong to (cross-tenant isolation).
    """
    org_b = Organization(name="Organization B")
    session.add(org_b)
    await session.flush()  # type: ignore[attr-defined]

    user_b = User(name="User B", email="org-b-owner@example.com")
    session.add(user_b)
    await session.flush()  # type: ignore[attr-defined]

    membership_b = Membership(user_id=user_b.id, organization_id=org_b.id)
    session.add(membership_b)
    await session.commit()
    return org_b, user_b, membership_b
