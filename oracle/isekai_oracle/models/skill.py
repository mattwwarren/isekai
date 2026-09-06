"""A skill the oracle granted an actor, stored under the contract's own id.

Deliberately not a ``TimestampedTable``: ``Skill.id`` is already the document's
identity on both sides of the wire, and a UUID surrogate beside it would let
two rows claim one skill. ``granted_at`` stands in for ``created_at``; there is
no ``updated_at`` because a granted skill's document is never rewritten --
evolution (A6) grants a new skill with the old one in its lineage.

``use_count`` and ``proficiency`` are a pair, mirroring ``verb_proficiency``:
the first is the x-axis, the second is the curve read off it, and A6's decay
recomputes the first from the second so the two never describe different points.
``evolved_at`` is the at-most-once gate on evolution, stamped when the job is
*enqueued* rather than when it grants -- a gate that opened only on success
would let a second job queue while the first was still in flight.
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
    use_count: float = Field(default=0.0, nullable=False)
    proficiency: float = Field(default=0.0, nullable=False)
    dormant: bool = Field(default=False, nullable=False)
    evolved_at: datetime | None = Field(default=None, sa_type=sa.DateTime(timezone=True), nullable=True)

    __table_args__ = (sa.Index("ix_skills_actor", "actor"),)
