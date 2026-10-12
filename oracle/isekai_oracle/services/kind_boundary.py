"""The ``kind`` values this build decodes, and the stored rows that name one it does not (#597).

Adding a ``GenerationJobKind`` or ``ModelCallKind`` is a rolling-deployment
boundary: a build that predates the member cannot decode a stored row of it
(the non-native enum raises ``LookupError`` on read). This module is the one
place that knows which kinds a build decodes, derived from the two enums with
the same ``lowercase_enum_values`` the columns use, so it holds no list written
by hand. Three consumers import it: ``generation_job_service.redrive_unfinished``
(leave an undecodable row to a newer worker), ``main._check_row_kinds`` (log
once at boot) and ``kind_boundary_cli`` (the operator's rollback check).

Kinds are compared as strings (``CAST(kind AS VARCHAR)``), so reading the
counts never builds an entity and never raises on an unknown value.
"""

from __future__ import annotations

import dataclasses
from typing import Any

import sqlalchemy as sa
from sqlalchemy import ColumnElement, func, select
from sqlalchemy.ext.asyncio import AsyncSession
from sqlalchemy.orm import Mapped
from sqlmodel import col

from isekai_oracle.models.generation_job import GenerationJob, GenerationJobKind, lowercase_enum_values
from isekai_oracle.models.model_call import ModelCall, ModelCallKind


@dataclasses.dataclass(frozen=True, slots=True, eq=False)  # eq=False: ``column == column`` builds SQL
class KindBoundary:
    """One table's ``kind`` column and the wire values this build decodes from it."""

    table: str
    column: Mapped[Any]
    known: tuple[str, ...]


GENERATION_JOB_BOUNDARY = KindBoundary(
    "generation_job", col(GenerationJob.kind), tuple(lowercase_enum_values(GenerationJobKind))
)
MODEL_CALL_BOUNDARY = KindBoundary("model_call", col(ModelCall.kind), tuple(lowercase_enum_values(ModelCallKind)))
KIND_BOUNDARIES = (GENERATION_JOB_BOUNDARY, MODEL_CALL_BOUNDARY)


def known_kind_clause(boundary: KindBoundary) -> ColumnElement[bool]:
    """``kind`` is one this build decodes, compared as a string so the filter never decodes a row."""
    return sa.cast(boundary.column, sa.String).in_(boundary.known)


@dataclasses.dataclass(frozen=True, slots=True)
class KindRow:
    kind: str
    rows: int
    known: bool


@dataclasses.dataclass(frozen=True, slots=True)
class KindReport:
    """One table's stored rows per kind: known kinds in enum order (zeros kept), then unknown kinds sorted."""

    table: str
    kinds: tuple[KindRow, ...]

    @property
    def unknown(self) -> dict[str, int]:
        """``{kind: rows}`` for the stored kinds this build cannot decode."""
        return {row.kind: row.rows for row in self.kinds if not row.known}

    @property
    def unknown_rows(self) -> int:
        return sum(self.unknown.values())


async def _stored_counts(session: AsyncSession, boundary: KindBoundary) -> dict[str, int]:
    """Rows per stored kind, read as strings: the one count query."""
    kind = sa.cast(boundary.column, sa.String)
    rows = await session.execute(select(kind, func.count()).group_by(kind))
    return {str(stored): int(count) for stored, count in rows}


async def kind_report(session: AsyncSession) -> tuple[KindReport, ...]:
    """Every table's stored rows per kind against the kinds this build decodes, one query per table."""
    reports: list[KindReport] = []
    for boundary in KIND_BOUNDARIES:
        counts = await _stored_counts(session, boundary)
        known = tuple(KindRow(kind, counts.get(kind, 0), True) for kind in boundary.known)
        unknown = tuple(KindRow(kind, counts[kind], False) for kind in sorted(set(counts) - set(boundary.known)))
        reports.append(KindReport(boundary.table, known + unknown))
    return tuple(reports)


async def unknown_kind_counts(session: AsyncSession) -> dict[str, dict[str, int]]:
    """``{table: {kind: rows}}`` for the stored kinds this build cannot decode; every table present, maybe ``{}``."""
    return {report.table: report.unknown for report in await kind_report(session)}
