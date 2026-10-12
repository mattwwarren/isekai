"""The kinds this build decodes, derived from the enums and never written by hand (#597), no database.

The drift test is the load-bearing one: the known set must be exactly what the
column's own ``sa.Enum`` decodes, so the redrive filter, the startup guard and
the rollback command cannot disagree with the reader that raises ``LookupError``.
"""

from __future__ import annotations

import re

import pytest
import sqlalchemy as sa
from sqlalchemy.ext.asyncio import create_async_engine
from sqlmodel import SQLModel

from isekai_oracle.models import generation_job
from isekai_oracle.models.generation_job import GenerationJob, GenerationJobKind
from isekai_oracle.models.model_call import ModelCall, ModelCallKind
from isekai_oracle.services.kind_boundary import (
    GENERATION_JOB_BOUNDARY,
    MODEL_CALL_BOUNDARY,
    KindBoundary,
    KindReport,
    KindRow,
    known_kind_clause,
)

BOUNDARY_MODELS: list[tuple[KindBoundary, type[SQLModel]]] = [
    (GENERATION_JOB_BOUNDARY, GenerationJob),
    (MODEL_CALL_BOUNDARY, ModelCall),
]


@pytest.mark.parametrize("pair", BOUNDARY_MODELS, ids=lambda pair: pair[0].table)
def test_known_kinds_are_exactly_what_the_column_decodes(pair: tuple[KindBoundary, type[SQLModel]]) -> None:
    boundary, model = pair
    column_type = sa.inspect(model).columns["kind"].type
    assert isinstance(column_type, sa.Enum)
    assert column_type.enums == list(boundary.known)


def test_every_enum_member_is_known() -> None:
    assert set(GENERATION_JOB_BOUNDARY.known) == {member.value for member in GenerationJobKind}
    assert set(MODEL_CALL_BOUNDARY.known) == {member.value for member in ModelCallKind}


def test_table_names_match_the_models() -> None:
    assert sa.inspect(GenerationJob).local_table.name == GENERATION_JOB_BOUNDARY.table
    assert sa.inspect(ModelCall).local_table.name == MODEL_CALL_BOUNDARY.table


def test_known_kind_clause_is_a_string_comparison() -> None:
    # The app's own driver, built without connecting: ``postgresql.dialect()`` is untyped under ``mypy --strict``.
    dialect = create_async_engine("postgresql+asyncpg://").sync_engine.dialect
    sql = str(known_kind_clause(GENERATION_JOB_BOUNDARY).compile(dialect=dialect))
    assert "CAST(generation_job.kind AS VARCHAR) IN" in sql


def test_a_kind_report_separates_known_from_unknown_rows() -> None:
    report = KindReport(
        "generation_job",
        (
            KindRow("persona", 4, True),
            KindRow("floor_name", 0, True),
            KindRow("future_kind", 2, False),
            KindRow("next_kind", 1, False),
        ),
    )

    assert report.unknown == {"future_kind": 2, "next_kind": 1}
    assert report.unknown_rows == 3


def test_the_model_docstring_points_at_the_command_and_holds_no_list() -> None:
    doc = generation_job.__doc__
    assert doc is not None
    assert "isekai_oracle.services.kind_boundary_cli" in doc
    assert re.search(r"kind\s+IN\b", doc) is None
