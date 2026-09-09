"""Regression tests for the membership model's database enum mapping."""

from __future__ import annotations

import sqlalchemy as sa

from isekai_oracle.models.membership import Membership, MembershipRole


def test_membership_role_column_stores_contract_values() -> None:
    """Keep the ORM mapping aligned with the hand-written migration values."""
    role_type = Membership.__table__.c.role.type  # type: ignore[attr-defined]

    assert isinstance(role_type, sa.Enum)
    assert role_type.enums == [role.value for role in MembershipRole]
