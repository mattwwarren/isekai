"""Stored kinds against the kinds this build decodes, on a real Postgres (#597).

Every row here is written raw (``insert_raw_generation_job``, ``_raw_model_call``)
because the model path cannot store a kind its enum does not define, and no row
is ever read back as an entity: an entity read of an unknown kind raises
``LookupError``, which is exactly what the counts must never do.
"""

from __future__ import annotations

import asyncio
import logging
from uuid import UUID

import pytest
from fastapi import FastAPI
from sqlalchemy.ext.asyncio import AsyncSession, async_sessionmaker

from isekai_oracle import main
from isekai_oracle.models.generation_job import GenerationJobKind
from isekai_oracle.models.model_call import ModelCallKind
from isekai_oracle.services import kind_boundary, kind_boundary_cli
from isekai_oracle.services.kind_boundary import KindRow
from isekai_oracle.tests.helpers.invention import _raw_model_call, insert_raw_generation_job, raw_generation_job_row
from isekai_oracle.tests.helpers.logs import capture_logs, logged_mapping

WORLD = "kind-boundary-world"

UNKNOWN_GENERATION_JOB_KINDS = {"future_kind": 2, "next_kind": 1}
UNKNOWN_MODEL_CALL_KINDS = {"future_kind": 1}


async def _every_known_kind(session: AsyncSession) -> UUID:
    """One row of every known kind in both tables; returns the ``persona`` job every ``model_call`` row names."""
    jobs = {
        kind: await insert_raw_generation_job(session, kind=kind.value, world=WORLD, subject=f"known:{kind.value}")
        for kind in GenerationJobKind
    }
    parent = jobs[GenerationJobKind.PERSONA]
    for call_kind in ModelCallKind:
        await _raw_model_call(session, kind=call_kind.value, generation_job_id=parent)
    return parent


async def _unknown_kinds(session: AsyncSession, parent: UUID) -> list[UUID]:
    """The ``UNKNOWN_*`` rows of both tables, the ``model_call`` ones naming ``parent``."""
    job_ids = [
        await insert_raw_generation_job(session, kind=kind, world=WORLD, subject=f"unknown:{kind}:{index}")
        for kind, rows in UNKNOWN_GENERATION_JOB_KINDS.items()
        for index in range(rows)
    ]
    for kind, rows in UNKNOWN_MODEL_CALL_KINDS.items():
        for _ in range(rows):
            await _raw_model_call(session, kind=kind, generation_job_id=parent)
    return job_ids


class TestKindReport:
    @pytest.mark.asyncio
    async def test_an_empty_database_lists_every_known_kind_with_zero_rows(self, session: AsyncSession) -> None:
        generation_job, model_call = await kind_boundary.kind_report(session)

        assert generation_job.table == "generation_job"
        assert generation_job.kinds == tuple(KindRow(kind.value, 0, True) for kind in GenerationJobKind)
        assert model_call.table == "model_call"
        assert model_call.kinds == tuple(KindRow(kind.value, 0, True) for kind in ModelCallKind)
        assert generation_job.unknown_rows == model_call.unknown_rows == 0

    @pytest.mark.asyncio
    async def test_known_and_unknown_rows_are_counted_apart(self, session: AsyncSession) -> None:
        await _unknown_kinds(session, await _every_known_kind(session))

        generation_job, model_call = await kind_boundary.kind_report(session)

        assert generation_job.kinds == (
            *(KindRow(kind.value, 1, True) for kind in GenerationJobKind),
            KindRow("future_kind", 2, False),
            KindRow("next_kind", 1, False),
        )
        assert model_call.kinds == (
            *(KindRow(kind.value, 1, True) for kind in ModelCallKind),
            KindRow("future_kind", 1, False),
        )
        assert generation_job.unknown_rows + model_call.unknown_rows == 4
        assert generation_job.unknown_rows == 3


class TestUnknownKindCounts:
    @pytest.mark.asyncio
    async def test_none_present(self, session: AsyncSession) -> None:
        await _every_known_kind(session)

        assert await kind_boundary.unknown_kind_counts(session) == {"generation_job": {}, "model_call": {}}

    @pytest.mark.asyncio
    async def test_present(self, session: AsyncSession) -> None:
        await _unknown_kinds(session, await _every_known_kind(session))

        assert await kind_boundary.unknown_kind_counts(session) == {
            "generation_job": UNKNOWN_GENERATION_JOB_KINDS,
            "model_call": UNKNOWN_MODEL_CALL_KINDS,
        }


def _app(session_maker: async_sessionmaker[AsyncSession]) -> FastAPI:
    app = FastAPI()
    app.state.async_session_maker = session_maker
    return app


class TestStartupGuard:
    """The boot-time check logs once and never refuses (#597): "unknown present" and "none present"."""

    @pytest.mark.asyncio
    async def test_unknown_kinds_log_one_error_event_naming_the_consequence(
        self, session: AsyncSession, session_maker: async_sessionmaker[AsyncSession]
    ) -> None:
        await _unknown_kinds(session, await _every_known_kind(session))

        with capture_logs(main.logger, logging.ERROR) as records:
            await main._check_row_kinds(_app(session_maker))

        [record] = records
        message = record.getMessage()
        assert message.startswith("unknown_row_kinds_present ")
        assert record.levelno == logging.ERROR
        assert logged_mapping(record, "generation_job_kinds") == UNKNOWN_GENERATION_JOB_KINDS
        assert logged_mapping(record, "model_call_kinds") == UNKNOWN_MODEL_CALL_KINDS
        assert "LookupError" in message
        assert "500" in message
        assert "kind_boundary_cli" in message

    @pytest.mark.asyncio
    async def test_no_unknown_kinds_logs_nothing(
        self, session: AsyncSession, session_maker: async_sessionmaker[AsyncSession]
    ) -> None:
        await _every_known_kind(session)

        with capture_logs(main.logger, logging.ERROR) as records:
            await main._check_row_kinds(_app(session_maker))

        assert records == []

    @pytest.mark.asyncio
    async def test_the_guard_does_not_raise_or_modify_rows(
        self, session: AsyncSession, session_maker: async_sessionmaker[AsyncSession]
    ) -> None:
        [unknown, *_] = await _unknown_kinds(session, await _every_known_kind(session))
        before = await raw_generation_job_row(session, unknown)

        await main._check_row_kinds(_app(session_maker))

        assert await raw_generation_job_row(session, unknown) == before


def _expected_rows(kinds: list[str]) -> list[str]:
    """Each kind's zero-count line, laid out the way ``_format_report`` lays out one table."""
    width = max(len(kind) for kind in kinds)
    return [f"    {kind.ljust(width)}  0" for kind in kinds]


class TestCli:
    @pytest.mark.asyncio
    async def test_exit_0_when_every_stored_kind_is_known(
        self, session: AsyncSession, capsys: pytest.CaptureFixture[str]
    ) -> None:
        await _every_known_kind(session)

        exit_code = await asyncio.to_thread(kind_boundary_cli.main, [])

        assert exit_code == 0
        assert capsys.readouterr().out.splitlines()[-1].startswith("job kind check: OK")

    @pytest.mark.asyncio
    async def test_exit_1_and_the_unknown_marker_when_a_kind_is_not_known(
        self, session: AsyncSession, capsys: pytest.CaptureFixture[str]
    ) -> None:
        await insert_raw_generation_job(session, kind="future_kind", world=WORLD, subject="unknown:future_kind")

        exit_code = await asyncio.to_thread(kind_boundary_cli.main, [])

        lines = capsys.readouterr().out.splitlines()
        assert exit_code == 1
        [future] = [line for line in lines if "future_kind" in line]
        assert future.endswith("UNKNOWN to this build")
        assert lines[-1].startswith("job kind check: FAIL, 1 row(s)")

    @pytest.mark.asyncio
    async def test_both_tables_are_printed(self, capsys: pytest.CaptureFixture[str]) -> None:
        """An empty database: the autouse ``reset_db`` truncates it and binds the command's engine."""
        exit_code = await asyncio.to_thread(kind_boundary_cli.main, [])

        lines = capsys.readouterr().out.splitlines()
        assert exit_code == 0
        assert "  generation_job.kind" in lines
        assert "  model_call.kind" in lines
        for line in _expected_rows([kind.value for kind in GenerationJobKind]):
            assert line in lines
        for line in _expected_rows([kind.value for kind in ModelCallKind]):
            assert line in lines
