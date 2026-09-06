"""A skill the oracle granted an actor, stored under the contract's own id.

Deliberately not a ``TimestampedTable``: ``Skill.id`` is already the document's
identity on both sides of the wire, and a UUID surrogate beside it would let
two rows claim one skill. ``granted_at`` stands in for ``created_at``; there is
no ``updated_at`` because a granted skill's document is never rewritten --
evolution (A6) grants a new skill with the old one in its lineage.
"""

from __future__ import annotations

from datetime import datetime
from typing import Any

import sqlalchemy as sa
from sqlalchemy.dialects.postgresql import JSONB
from sqlmodel import Field, SQLModel


class GrantedSkill(SQLModel, table=True):
    __tablename__ = "skills"

    id: str = Field(primary_key=True)
    actor: str = Field(nullable=False)
    skill_json: dict[str, Any] = Field(
        default_factory=dict,
        sa_column=sa.Column(JSONB, nullable=False, server_default="{}"),
    )
    motif_id: str = Field(nullable=False)
    crossing_json: dict[str, Any] = Field(
        default_factory=dict,
        sa_column=sa.Column(JSONB, nullable=False, server_default="{}"),
    )
    prompt_hash: str = Field(nullable=False)
    granted_at: datetime = Field(
        sa_type=sa.DateTime(timezone=True),
        sa_column_kwargs={
            "server_default": sa.func.now(),
            "nullable": False,
        },
    )
    proficiency: float = Field(default=0.0, nullable=False)
    dormant: bool = Field(default=False, nullable=False)

    __table_args__ = (sa.Index("ix_skills_actor", "actor"),)
