"""Durable payloads for skills removed by a contract data migration."""

from __future__ import annotations

from datetime import datetime
from typing import Any
from uuid import UUID, uuid4

import sqlalchemy as sa
from sqlalchemy.dialects.postgresql import JSONB
from sqlalchemy.dialects.postgresql import UUID as PGUUID
from sqlmodel import Field, SQLModel


class SkillMigrationQuarantine(SQLModel, table=True):
    __tablename__ = "skill_migration_quarantine"

    id: UUID = Field(
        default_factory=uuid4,
        sa_type=PGUUID(as_uuid=True),
        sa_column_kwargs={"server_default": sa.text("gen_random_uuid()"), "nullable": False},
        primary_key=True,
    )
    skill_id: str = Field(nullable=False)
    actor: str = Field(nullable=False)
    motif_id: str = Field(nullable=False)
    skill_json: dict[str, Any] = Field(sa_column=sa.Column(JSONB, nullable=False))
    crossing_json: dict[str, Any] = Field(sa_column=sa.Column(JSONB, nullable=False))
    prompt_hash: str = Field(nullable=False)
    granted_at: datetime = Field(sa_type=sa.DateTime(timezone=True), nullable=False)
    use_count: float = Field(nullable=False)
    proficiency: float = Field(nullable=False)
    dormant: bool = Field(nullable=False)
    evolved_at: datetime | None = Field(default=None, sa_type=sa.DateTime(timezone=True), nullable=True)
    deleted_at: datetime = Field(
        sa_type=sa.DateTime(timezone=True),
        sa_column_kwargs={"server_default": sa.func.now(), "nullable": False},
    )
    migration_revision: str = Field(nullable=False)
    migration_run_id: str = Field(nullable=False)
    reason: str = Field(nullable=False)
