"""Activity log table and related API schemas."""

from __future__ import annotations

from datetime import datetime
from enum import StrEnum
from typing import Any, ClassVar
from uuid import UUID

import sqlalchemy as sa
from pydantic import ConfigDict
from sqlalchemy import ColumnElement
from sqlalchemy.dialects.postgresql import JSONB
from sqlalchemy.sql.operators import ColumnOperators
from sqlmodel import Field, SQLModel

from isekai_oracle.models.base import TimestampedTable

WORLD_ROTATION_RESOURCE_TYPE = "world_rotation"
"""The ``resource_type`` of a wheel's audit row (``floors.turn``), and the predicate of ``TURN_INDEX_NAME``."""

TURN_INDEX_NAME = "ix_activity_log_world_rotation"
"""The partial expression index ``floors.turn.previous_run``'s lookup is served by (#596)."""

DETAILS_WORLD = "world"
DETAILS_ROTATION = "rotation"
DETAILS_OPERATION = "operation"
DETAILS_RUN = "run"


def details_text(details: ColumnOperators, key: str) -> ColumnElement[str]:
    """``details ->> 'key'``: one key of an audit row's ``details``, as text (``NULL`` when absent).

    The one builder of both ``TURN_INDEX_NAME``'s expressions and the query
    that ``floors.turn.previous_run`` sends, because the two must stay
    textually identical: the planner matches an index expression by its text,
    and a query that drifts from it degrades silently to a newest-first walk of
    ``ix_activity_log_created_at``. ``->>``, not ``jsonb_extract_path_text``:
    Postgres reflects the function form as ``VARIADIC ARRAY[...]``, which
    alembic's autogenerate reads as a different index and reports as schema
    drift. ``key`` is inlined as a SQL literal, not bound, so the planner can
    match it; it is always one of this module's constants, never input.
    """
    return sa.type_coerce(details.op("->>")(sa.literal_column(f"'{key}'")), sa.String)


class ActivityAction(StrEnum):
    """Activity action values.

    IMPORTANT: Inherit from StrEnum for proper JSON serialization.
    """

    CREATE = "create"
    READ = "read"
    UPDATE = "update"
    DELETE = "delete"
    LOGIN = "login"
    LOGOUT = "logout"


class ActivityLogBase(SQLModel):
    """Base activity log model with common fields."""

    action: ActivityAction = Field(sa_column=sa.Column(sa.String(), nullable=False))
    resource_type: str = Field(description="Type of resource (e.g., 'user', 'organization', 'document')")
    resource_id: UUID | None = Field(default=None, description="ID of the resource being acted upon")
    details: dict[str, Any] = Field(
        default_factory=dict,
        sa_column=sa.Column(JSONB, nullable=False, server_default="{}"),
    )


class ActivityLog(TimestampedTable, ActivityLogBase, table=True):
    """Activity log table for tracking actions."""

    __tablename__ = "activity_log"
    __table_args__ = (
        sa.Index(
            TURN_INDEX_NAME,
            details_text(sa.column("details", JSONB), DETAILS_WORLD),
            details_text(sa.column("details", JSONB), DETAILS_ROTATION),
            sa.text("created_at DESC"),
            "id",
            postgresql_where=sa.text(f"resource_type = '{WORLD_ROTATION_RESOURCE_TYPE}'"),
        ),
    )


class ActivityLogArchive(TimestampedTable, table=True):
    """Archive table for activity logs older than retention period."""

    __tablename__ = "activity_log_archive"

    action: ActivityAction = Field(sa_column=sa.Column(sa.String(), nullable=False))
    resource_type: str
    resource_id: UUID | None = None
    details: dict[str, Any] = Field(
        default_factory=dict,
        sa_column=sa.Column(JSONB, nullable=False, server_default="{}"),
    )
    archived_at: datetime = Field(
        sa_column=sa.Column(
            sa.DateTime(timezone=True),
            nullable=False,
            server_default=sa.func.now(),
        )
    )


class ActivityLogRead(ActivityLogBase):
    """Schema for reading an activity log entry."""

    id: UUID
    created_at: datetime
    updated_at: datetime

    # SQLModel expects SQLModelConfig but accepts ConfigDict at runtime
    model_config: ClassVar[ConfigDict] = ConfigDict(from_attributes=True)  # type: ignore[assignment]
