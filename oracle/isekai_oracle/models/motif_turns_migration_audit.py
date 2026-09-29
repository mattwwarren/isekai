"""Immutable before/after documents for the RFC 0009 motif-turns migration."""

from __future__ import annotations

from datetime import datetime
from typing import Any
from uuid import UUID

import sqlalchemy as sa
from sqlalchemy.dialects.postgresql import JSONB
from sqlalchemy.dialects.postgresql import UUID as PGUUID
from sqlmodel import Field, SQLModel


class MotifTurnsMigrationAudit(SQLModel, table=True):
    __tablename__ = "motif_turns_migration_audit"

    id: UUID = Field(  # type: ignore[call-overload]
        primary_key=True,
        sa_type=PGUUID(as_uuid=True),
        sa_column_kwargs={"server_default": sa.text("gen_random_uuid()"), "nullable": False},
    )
    migration_revision: str = Field(nullable=False)
    migration_run_id: str = Field(nullable=False)
    initiator: str = Field(nullable=False)
    actor: str = Field(nullable=False)
    table_name: str = Field(nullable=False)
    row_id: str = Field(nullable=False)
    reason: str = Field(nullable=False)
    before_document: dict[str, Any] | list[dict[str, Any]] = Field(
        sa_column=sa.Column(JSONB, nullable=False)
    )
    after_document: dict[str, Any] | list[dict[str, Any]] = Field(
        sa_column=sa.Column(JSONB, nullable=False)
    )
    created_at: datetime = Field(
        sa_type=sa.DateTime(timezone=True),
        sa_column_kwargs={"server_default": sa.func.now(), "nullable": False},
    )
