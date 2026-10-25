"""The play-capture exporter: ``model_call`` rows joined to their job, in the sweep's row shape (#659).

The rows are built with the shared ``persist_model_call`` helper, the way a
live run would have left them, and the exporter is run through its own
``main`` in a thread, as ``test_record.py`` runs ``record.main``: the CLI a
human runs and the CLI a test runs are the same entry point. Nothing here
reaches a model (D-LLM); the re-judge reads the stored reply.
"""

from __future__ import annotations

import asyncio
import dataclasses
import re
import shutil
import subprocess
from collections.abc import Iterator
from contextlib import contextmanager
from datetime import datetime
from pathlib import Path
from typing import Any, NoReturn
from uuid import UUID

import pytest
from sqlalchemy import event, func, select
from sqlalchemy.engine import Connection
from sqlalchemy.ext.asyncio import AsyncSession

from isekai_oracle.balance import check
from isekai_oracle.db import session as db_session
from isekai_oracle.invention import evaluation, evaluation_report, export_calls
from isekai_oracle.invention.client import prompt_key
from isekai_oracle.models.invention_job import InventionJob, JobStatus
from isekai_oracle.models.model_call import ModelCall, ModelCallClientKind, ModelCallKind, ModelCallOutcome
from isekai_oracle.motifs.tracker import MAX_DIFFICULTY_TIER
from isekai_oracle.skills.budget import compute_budget
from isekai_oracle.tests.helpers.invention import (
    LIVE_BASE_URL,
    ModelCallSpec,
    _make_job,
    _raw_model_call,
    model_reply,
    persist_model_call,
    valid_response,
)
from isekai_oracle.tests.integration.support.skills import GrantSkillFactory

SPEC = ModelCallSpec(client_kind=ModelCallClientKind.LIVE)
REPO_ROOT = Path(__file__).resolve().parents[4]
ADDRESS = "192.0.2.10"
EXPORT_KEYS = {
    "source",
    "created_at",
    "client_kind",
    "kind",
    "outcome",
    "attempt",
    "final_attempt",
    "model",
    "base_url",
    "prompt_hash",
    "prompt_chars",
    "schema_name",
    "response",
    "seconds",
    "finish_reason",
    "usage",
    "request_options",
    "prompt_tokens",
    "completion_tokens",
    "tokens_per_second",
    "truncated",
    "transport_completed",
    "reply_received",
    "unrecorded",
    "motif_id",
    "difficulty_tier",
    "lineage_depth",
    "offer_key",
    "rejudge_skipped",
    "balance_source",
    "job_status",
    "job_error",
    "job_recorded_balance_code",
    "job_recorded_balance_delta",
}
"""Section 5's literal key list: a new exported key is a deliberate edit here and to ``ROW_KEYS``."""
IDENTITY_KEYS = ("actor", "teacher_text", "teacher_persona_id", "event_ids", "prompt")
JOB_KEYS = ("job_status", "job_error", "job_recorded_balance_code", "job_recorded_balance_delta")


async def _export(tmp_path: Path, *argv: str) -> list[dict[str, Any]]:
    """``main`` in a thread of its own, as ``record.main`` is run; the exported rows, or a failed assertion."""
    out = tmp_path / "play-calls.jsonl"
    status = await asyncio.to_thread(export_calls.main, ["--out", str(out), "--force", *argv])
    assert status == 0
    rows = evaluation.read_rows(out)
    for row in rows:
        assert set(row) == export_calls.ROW_KEYS
    return rows


def _by_outcome(rows: list[dict[str, Any]], outcome: ModelCallOutcome) -> dict[str, Any]:
    (row,) = [row for row in rows if row["outcome"] == outcome.value]
    return row


@contextmanager
def _statements() -> Iterator[list[str]]:
    """Every statement the exporter's engine (the global NullPool one ``main`` uses) issues while open."""
    statements: list[str] = []

    def record(
        _conn: Connection, _cursor: object, statement: str, _params: object, _context: object, _many: bool
    ) -> None:
        statements.append(statement)

    engine = db_session.engine.sync_engine
    event.listen(engine, "before_cursor_execute", record)
    try:
        yield statements
    finally:
        event.remove(engine, "before_cursor_execute", record)


class TestJobFields:
    @pytest.mark.asyncio
    async def test_a_granted_invention_row_carries_its_recorded_verdict(
        self, session: AsyncSession, tmp_path: Path
    ) -> None:
        await persist_model_call(
            session, dataclasses.replace(SPEC, balance_code="balance_accepted", balance_delta=0.05)
        )

        (row,) = await _export(tmp_path)

        assert row["job_recorded_balance_code"] == "balance_accepted"
        assert row["job_recorded_balance_delta"] == 0.05
        assert row["job_status"] == "granted"
        assert row["motif_id"] == SPEC.motif_id
        assert row["final_attempt"] is True

    @pytest.mark.asyncio
    async def test_job_fields_attach_only_to_the_final_attempt(self, session: AsyncSession, tmp_path: Path) -> None:
        first = dataclasses.replace(
            SPEC,
            outcome=ModelCallOutcome.TIMEOUT,
            response=None,
            balance_code="balance_accepted",
            balance_delta=0.05,
            job_error="slow upstream",
        )
        job_id = await persist_model_call(session, first)
        await persist_model_call(
            session,
            dataclasses.replace(
                first, job_id=job_id, attempt=2, outcome=ModelCallOutcome.OK, response=valid_response()
            ),
        )

        earlier, later = await _export(tmp_path)

        assert (earlier["attempt"], earlier["final_attempt"]) == (1, False)
        assert all(earlier[key] is None for key in JOB_KEYS)
        assert (later["attempt"], later["final_attempt"]) == (2, True)
        assert later["job_status"] == "granted"
        assert later["job_error"] == "slow upstream"
        assert (later["job_recorded_balance_code"], later["job_recorded_balance_delta"]) == ("balance_accepted", 0.05)

    @pytest.mark.asyncio
    async def test_redrive_final_attempt_is_the_later_created_row(self, session: AsyncSession, tmp_path: Path) -> None:
        """A redrive restarts the attempt counter, so a job can hold two ``attempt=1`` rows (R35)."""
        job_id = await persist_model_call(
            session, dataclasses.replace(SPEC, outcome=ModelCallOutcome.TIMEOUT, response=None, job_error="redriven")
        )
        await persist_model_call(session, dataclasses.replace(SPEC, job_id=job_id))

        earlier, later = await _export(tmp_path)

        assert [row["final_attempt"] for row in (earlier, later)] == [False, True]
        assert datetime.fromisoformat(later["created_at"]) > datetime.fromisoformat(earlier["created_at"])
        assert later["outcome"] == "ok"
        assert all(earlier[key] is None for key in JOB_KEYS)
        assert later["job_error"] == "redriven"

    @pytest.mark.asyncio
    async def test_final_attempt_is_not_the_greatest_attempt_number(
        self, session: AsyncSession, tmp_path: Path
    ) -> None:
        timeout = dataclasses.replace(SPEC, outcome=ModelCallOutcome.TIMEOUT, response=None)
        job_id = await persist_model_call(session, timeout)
        for attempt in (2, 3):
            await persist_model_call(session, dataclasses.replace(timeout, job_id=job_id, attempt=attempt))
        await persist_model_call(session, dataclasses.replace(SPEC, job_id=job_id))

        rows = await _export(tmp_path)

        assert [(row["attempt"], row["final_attempt"]) for row in rows] == [
            (1, False),
            (2, False),
            (3, False),
            (1, True),
        ]
        assert rows[-1]["job_status"] == "granted"
        assert all(rows[2][key] is None for key in JOB_KEYS)

    @pytest.mark.asyncio
    async def test_filter_dropping_the_final_row_leaves_job_fields_null(
        self, session: AsyncSession, tmp_path: Path, capsys: pytest.CaptureFixture[str]
    ) -> None:
        job_id = await persist_model_call(
            session, dataclasses.replace(SPEC, outcome=ModelCallOutcome.TIMEOUT, response=None, balance_code="x")
        )
        await persist_model_call(
            session, dataclasses.replace(SPEC, job_id=job_id, client_kind=ModelCallClientKind.RECORDED)
        )

        (only,) = await _export(tmp_path)
        filtered_err = capsys.readouterr().err
        both = await _export(tmp_path, "--include-non-live")
        unfiltered_err = capsys.readouterr().err

        assert only["final_attempt"] is False
        assert all(only[key] is None for key in JOB_KEYS)
        (line,) = filtered_err.strip().splitlines()
        assert line.startswith("1 job(s) exported without job-level fields")
        assert str(job_id) not in filtered_err
        assert [row["final_attempt"] for row in both] == [False, True]
        assert both[1]["job_recorded_balance_code"] == "x"
        assert "job(s) exported without" not in unfiltered_err
        notice, *rest = unfiltered_err.strip().splitlines()
        assert notice.startswith("export_calls: re-judging 1 of 2 row(s)")
        assert all(line.startswith("export_calls: re-judg") for line in rest)


class TestExportedValues:
    @pytest.mark.asyncio
    async def test_exported_strings_are_the_stored_values(self, session: AsyncSession, tmp_path: Path) -> None:
        await persist_model_call(session, SPEC)
        await persist_model_call(
            session,
            dataclasses.replace(SPEC, kind=ModelCallKind.TEACHING, outcome=ModelCallOutcome.TIMEOUT, response=None),
        )
        await persist_model_call(
            session,
            dataclasses.replace(
                SPEC, kind=ModelCallKind.EVOLUTION, outcome=ModelCallOutcome.HTTP_ERROR, response=None
            ),
        )
        await persist_model_call(
            session,
            dataclasses.replace(SPEC, kind=ModelCallKind.OFFER, outcome=ModelCallOutcome.MALFORMED, response="no"),
        )
        await persist_model_call(session, dataclasses.replace(SPEC, client_kind=ModelCallClientKind.RECORDED))
        await persist_model_call(session, dataclasses.replace(SPEC, client_kind=ModelCallClientKind.STUB))

        rows = await _export(tmp_path, "--include-non-live")

        assert {row["kind"] for row in rows} == {"invention", "teaching", "evolution", "offer"}
        assert {row["outcome"] for row in rows} == {"ok", "timeout", "http_error", "malformed"}
        assert {row["client_kind"] for row in rows} == {"live", "recorded", "stub"}
        assert {row["job_status"] for row in rows} == {"granted"}
        assert {row["source"] for row in rows} == {"play-export"}
        assert {row["schema_name"] for row in rows} == {evaluation.SCHEMA_NAME} == {"skill_draft"}

    @pytest.mark.asyncio
    async def test_balance_source_values(self, session: AsyncSession, tmp_path: Path) -> None:
        await persist_model_call(session, SPEC)
        await persist_model_call(
            session,
            dataclasses.replace(
                SPEC,
                kind=ModelCallKind.EVOLUTION,
                parent_skill_id="skill:gone",
                balance_code="balance_dominant",
                balance_delta=0.3,
            ),
        )
        await persist_model_call(session, dataclasses.replace(SPEC, outcome=ModelCallOutcome.TIMEOUT, response=None))
        await persist_model_call(session, dataclasses.replace(SPEC, outcome=ModelCallOutcome.MALFORMED, response="{"))

        judged, recorded, timeout, malformed = await _export(tmp_path)

        assert judged["balance_source"] == "simulated_now"
        assert recorded["balance_source"] == "recorded"
        assert recorded["rejudge_skipped"] == "lineage not recorded"
        assert all(recorded[key] is None for key in evaluation.JUDGE_KEYS)
        assert (recorded["job_recorded_balance_code"], recorded["job_recorded_balance_delta"]) == (
            "balance_dominant",
            0.3,
        )
        assert timeout["balance_source"] is None
        assert malformed["balance_source"] is None

    @pytest.mark.asyncio
    async def test_a_live_offer_row_is_grouped_by_an_export_local_key(
        self, session: AsyncSession, tmp_path: Path
    ) -> None:
        offer = dataclasses.replace(
            SPEC, kind=ModelCallKind.OFFER, job_status=JobStatus.OFFERED, offer_id="offer:player:4242:7"
        )
        await persist_model_call(session, offer)
        await persist_model_call(session, offer)

        rows = await _export(tmp_path)

        assert {row["offer_key"] for row in rows} == {"offer-001"}
        assert rows[0]["job_status"] == "offered"
        assert evaluation_report.aggregate(rows)["offer"]["batches"] == 1

    @pytest.mark.asyncio
    async def test_what_the_table_cannot_supply_is_null_and_named(self, session: AsyncSession, tmp_path: Path) -> None:
        await persist_model_call(session, dataclasses.replace(SPEC, latency_ms=2500.0))

        (row,) = await _export(tmp_path)

        assert (row["finish_reason"], row["usage"], row["request_options"]) == (None, None, None)
        assert {"finish_reason", "usage", "request_options"} <= set(row["unrecorded"])
        assert row["seconds"] == 2.5

    @pytest.mark.asyncio
    async def test_transport_fields_follow_the_outcome(self, session: AsyncSession, tmp_path: Path) -> None:
        await persist_model_call(session, SPEC)
        await persist_model_call(session, dataclasses.replace(SPEC, outcome=ModelCallOutcome.MALFORMED, response="{"))
        await persist_model_call(session, dataclasses.replace(SPEC, outcome=ModelCallOutcome.TIMEOUT, response=None))

        rows = await _export(tmp_path)
        agg = evaluation_report.aggregate(rows)

        ok = _by_outcome(rows, ModelCallOutcome.OK)
        malformed = _by_outcome(rows, ModelCallOutcome.MALFORMED)
        timeout = _by_outcome(rows, ModelCallOutcome.TIMEOUT)
        assert (ok["transport_completed"], ok["reply_received"]) == (True, True)
        assert (malformed["transport_completed"], malformed["reply_received"]) == (True, False)
        assert (timeout["transport_completed"], timeout["reply_received"]) == (False, False)
        assert agg["transport"]["no_reply"] == {"count": 2, "no_usable_reply": 1, "transport_failure": 1}
        assert agg["latency"]["overall"]["n"] == 2

    @pytest.mark.asyncio
    async def test_malformed_is_labelled_not_rejudged(self, session: AsyncSession, tmp_path: Path) -> None:
        for text in ('{"name": "Truncated', "I cannot help with that."):
            await persist_model_call(
                session, dataclasses.replace(SPEC, outcome=ModelCallOutcome.MALFORMED, response=text)
            )

        rows = await _export(tmp_path)

        assert all(row["parse_ok"] is None and row["generation_schema_valid"] is None for row in rows)
        malformed = evaluation_report.aggregate(rows)["play_export"]["malformed"]
        assert malformed == {"count": 2, "label": evaluation_report.MALFORMED_LABEL}

    @pytest.mark.asyncio
    async def test_the_address_never_reaches_the_file(self, session: AsyncSession, tmp_path: Path) -> None:
        await persist_model_call(session, dataclasses.replace(SPEC, base_url=LIVE_BASE_URL))

        (row,) = await _export(tmp_path)

        assert row["base_url"] == evaluation.HOST_PLACEHOLDER
        assert ADDRESS not in (tmp_path / "play-calls.jsonl").read_text()

    @pytest.mark.asyncio
    async def test_non_live_rows_need_the_flag(self, session: AsyncSession, tmp_path: Path) -> None:
        await persist_model_call(session, dataclasses.replace(SPEC, client_kind=ModelCallClientKind.STUB))
        await persist_model_call(session, dataclasses.replace(SPEC, client_kind=ModelCallClientKind.RECORDED))

        default = await _export(tmp_path)
        flagged = await _export(tmp_path, "--include-non-live")

        assert default == []
        assert [row["client_kind"] for row in flagged] == ["stub", "recorded"]

    @pytest.mark.asyncio
    async def test_other_pipelines_are_excluded(self, session: AsyncSession, tmp_path: Path) -> None:
        job_id = await _make_job(session, status=JobStatus.GRANTED, actor="player:other")
        for kind in ("mining", "backfill", "taunt", "persona"):
            await _raw_model_call(session, kind=kind, job_id=job_id)

        assert await _export(tmp_path, "--include-non-live") == []

    @pytest.mark.asyncio
    async def test_an_evolution_without_its_parent_is_skipped(self, session: AsyncSession, tmp_path: Path) -> None:
        await persist_model_call(
            session, dataclasses.replace(SPEC, kind=ModelCallKind.EVOLUTION, parent_skill_id="skill:gone")
        )

        (row,) = await _export(tmp_path)

        assert row["rejudge_skipped"] == "lineage not recorded"
        assert row["lineage_depth"] is None
        assert row["parse_ok"] is None

    @pytest.mark.asyncio
    async def test_an_evolution_with_its_parent_is_judged_at_its_depth(
        self, session: AsyncSession, tmp_path: Path, grant_skill: GrantSkillFactory
    ) -> None:
        parent = await grant_skill("player:parent", lineage=["skill:root"])
        await persist_model_call(
            session,
            dataclasses.replace(SPEC, kind=ModelCallKind.EVOLUTION, parent_skill_id=parent.id, response=model_reply()),
        )

        (row,) = await _export(tmp_path)

        assert row["lineage_depth"] == len([*parent.skill_json["lineage"], parent.id]) == 2
        assert row["rejudge_skipped"] is None
        assert row["parse_ok"] is True
        assert row["engine_budget"] == compute_budget(1, 2)

    @pytest.mark.asyncio
    async def test_a_teaching_row_is_judged_at_its_own_tier(self, session: AsyncSession, tmp_path: Path) -> None:
        await persist_model_call(
            session,
            dataclasses.replace(
                SPEC,
                kind=ModelCallKind.TEACHING,
                difficulty_tier=MAX_DIFFICULTY_TIER,
                teacher_text="the lamplighter keeps her hands where you can see them",
                teacher_persona_id="persona:r1:0:2",
                response=model_reply(),
            ),
        )

        (row,) = await _export(tmp_path)

        assert row["difficulty_tier"] == MAX_DIFFICULTY_TIER
        assert row["parse_ok"] is True
        assert row["engine_budget"] == compute_budget(MAX_DIFFICULTY_TIER, 0)
        assert "teacher_text" not in row
        assert "teacher_persona_id" not in row

    @pytest.mark.asyncio
    async def test_a_rejudge_uses_the_stored_hash_and_the_current_schema(
        self, session: AsyncSession, tmp_path: Path
    ) -> None:
        await persist_model_call(session, dataclasses.replace(SPEC, response=model_reply()))
        await persist_model_call(session, SPEC)

        model_owned, full_document = await _export(tmp_path)

        assert model_owned["prompt_hash"] == prompt_key(SPEC.built_prompt())
        assert model_owned["generation_schema_valid"] is True
        assert full_document["generation_schema_valid"] is False
        assert full_document["parse_ok"] is True

    @pytest.mark.asyncio
    async def test_exported_rows_are_accepted_by_the_aggregate(self, session: AsyncSession, tmp_path: Path) -> None:
        await persist_model_call(session, dataclasses.replace(SPEC, response=model_reply()))

        agg = evaluation_report.aggregate(await _export(tmp_path))

        assert agg["engine"]["overall"]["evaluated"] == 1
        assert agg["play_export"]["rows"] == 1
        assert agg["evidence"]["sources"] == {"play-export": 1}


def _never(*_args: object, **_kwargs: object) -> NoReturn:
    pytest.fail("--no-rejudge must not simulate")


class TestRejudgeNotice:
    """The re-judge is announced on stderr, and ``--no-rejudge`` skips it (#807); stdout and the file never change."""

    @pytest.mark.asyncio
    async def test_main_prints_the_rejudge_notice_to_stderr(
        self, session: AsyncSession, tmp_path: Path, capsys: pytest.CaptureFixture[str]
    ) -> None:
        await persist_model_call(session, SPEC)
        await persist_model_call(session, SPEC)

        rows = await _export(tmp_path)

        captured = capsys.readouterr()
        out = tmp_path / "play-calls.jsonl"
        assert "re-judging 2 of 2 row(s)" in captured.err
        assert "re-judged 2 row(s) in" in captured.err
        assert "--no-rejudge:" not in captured.err
        assert "not re-judged" not in captured.err
        assert captured.out == f"export_calls: wrote 2 row(s) to {out}\n"
        assert "re-judg" not in out.read_text(encoding="utf-8")
        assert [row["balance_source"] for row in rows] == ["simulated_now", "simulated_now"]

    @pytest.mark.asyncio
    async def test_no_rejudge_flag_end_to_end(
        self, session: AsyncSession, tmp_path: Path, capsys: pytest.CaptureFixture[str]
    ) -> None:
        recorded = dataclasses.replace(SPEC, balance_code="balance_accepted", balance_delta=0.05)
        job_a = await persist_model_call(session, recorded)
        await persist_model_call(session, dataclasses.replace(recorded, job_id=job_a, attempt=2))
        await persist_model_call(session, SPEC)
        await persist_model_call(session, dataclasses.replace(SPEC, outcome=ModelCallOutcome.MALFORMED, response="{"))
        await persist_model_call(session, dataclasses.replace(SPEC, outcome=ModelCallOutcome.TIMEOUT, response=None))

        rows = await _export(tmp_path, "--no-rejudge")

        captured = capsys.readouterr()
        a1, a2, b, malformed, timeout = rows
        for row in (a1, a2, b):
            assert row["outcome"] == "ok"
            assert row["rejudge_skipped"] == export_calls.NO_REJUDGE
            assert all(row[key] is None for key in evaluation.JUDGE_KEYS)
        assert [row["balance_source"] for row in (a1, a2, b)] == [None, "recorded", None]
        assert (a1["final_attempt"], a2["final_attempt"]) == (False, True)
        assert a2["job_recorded_balance_code"] == "balance_accepted"
        assert (malformed["outcome"], timeout["outcome"]) == ("malformed", "timeout")
        assert malformed["rejudge_skipped"] is None
        assert timeout["rejudge_skipped"] is None
        assert captured.out == f"export_calls: wrote 5 row(s) to {tmp_path / 'play-calls.jsonl'}\n"
        assert "--no-rejudge: 3 row(s) not re-judged" in captured.err
        assert "re-judging" not in captured.err
        agg = evaluation_report.aggregate(rows)
        for sources in (agg["evidence"]["balance_sources"], agg["play_export"]["balance_sources"]):
            assert sources["recorded"] == 1
            assert sources[evaluation.NOT_RECORDED] == 4

    @pytest.mark.asyncio
    async def test_no_rejudge_does_not_simulate(
        self, session: AsyncSession, tmp_path: Path, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        """The ticket's "under 10 s", pinned structurally: with the simulation unreachable, the export completes."""
        await persist_model_call(session, SPEC)
        await persist_model_call(session, dataclasses.replace(SPEC, kind=ModelCallKind.TEACHING))
        monkeypatch.setattr(check, "check_balance", _never)
        monkeypatch.setattr(export_calls, "judge_reply", _never)

        rows = await _export(tmp_path, "--no-rejudge")

        assert [row["rejudge_skipped"] for row in rows] == [export_calls.NO_REJUDGE] * 2


@pytest.mark.asyncio
async def test_prompt_chars_is_selected_in_sql_not_loaded(session: AsyncSession, tmp_path: Path) -> None:
    """``length(prompt)`` crosses the wire; the prompt text never does (R43)."""
    prompt = "異世界の階段を降りる者のための技能を一つ"
    await persist_model_call(session, dataclasses.replace(SPEC, prompt=prompt))

    with _statements() as statements:
        (row,) = await _export(tmp_path)

    assert row["prompt_chars"] == len(prompt)
    selects = [statement for statement in statements if "model_call" in statement]
    assert selects
    for statement in selects:
        without_length = re.sub(r"length\(\w+\.prompt\)", "", statement)
        assert re.search(r"\bmodel_call\w*\.prompt\b", without_length) is None


@pytest.mark.asyncio
async def test_the_export_is_read_only(session: AsyncSession, tmp_path: Path) -> None:
    await persist_model_call(session, SPEC)

    async def counts() -> tuple[int, int]:
        calls = await session.execute(select(func.count()).select_from(ModelCall))
        jobs = await session.execute(select(func.count()).select_from(InventionJob))
        return int(calls.scalar_one()), int(jobs.scalar_one())

    before = await counts()
    with _statements() as statements:
        await _export(tmp_path)

    assert await counts() == before
    assert not [statement for statement in statements if re.match(r"\s*(UPDATE|INSERT|DELETE)", statement, re.I)]


class TestOutputPath:
    @pytest.mark.asyncio
    async def test_an_existing_file_is_kept_without_force(self, tmp_path: Path) -> None:
        out = tmp_path / "play-calls.jsonl"
        out.write_text("earlier\n")

        status = await asyncio.to_thread(export_calls.main, ["--out", str(out)])

        assert status != 0
        assert out.read_text() == "earlier\n"

    @pytest.mark.asyncio
    async def test_a_path_inside_the_checkout_is_refused_without_force(
        self, capsys: pytest.CaptureFixture[str]
    ) -> None:
        if not (REPO_ROOT / ".git").exists():
            pytest.skip("not a checkout (an image copies oracle/ without .git)")
        out = REPO_ROOT / "docs" / "evaluations" / "never-written-by-a-test.jsonl"

        status = await asyncio.to_thread(export_calls.main, ["--out", str(out)])

        assert status != 0
        assert not out.exists()
        assert "--force" in capsys.readouterr().err

    def test_default_out_is_an_ignored_directory(self) -> None:
        assert export_calls.DEFAULT_OUT == REPO_ROOT / "oracle" / "exports" / "play-calls.jsonl"
        git = shutil.which("git")
        if git is None:
            pytest.skip("git is not on PATH")
        result = subprocess.run([git, "check-ignore", "-q", str(export_calls.DEFAULT_OUT)], cwd=REPO_ROOT, check=False)
        if result.returncode == 128:
            pytest.skip("not a git work tree (the devspace image has no .git)")
        assert result.returncode == 0

    @pytest.mark.asyncio
    async def test_main_without_out_writes_default_out(
        self, session: AsyncSession, tmp_path: Path, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        await persist_model_call(session, SPEC)
        target = tmp_path / "exports" / "play-calls.jsonl"
        monkeypatch.setattr(export_calls, "DEFAULT_OUT", target)

        assert await asyncio.to_thread(export_calls.main, []) == 0

        assert len(evaluation.read_rows(target)) == 1


class TestExportedKeySet:
    """Every exported row carries exactly ``ROW_KEYS``; an absent value is ``None``, never a missing key (R33)."""

    def test_row_keys_is_the_literal_list_and_the_judge_keys(self) -> None:
        assert export_calls.ROW_KEYS == EXPORT_KEYS | evaluation.JUDGE_KEYS

    @pytest.mark.asyncio
    async def test_every_outcome_carries_exactly_the_row_keys(self, session: AsyncSession, tmp_path: Path) -> None:
        job_id = await persist_model_call(
            session, dataclasses.replace(SPEC, outcome=ModelCallOutcome.TIMEOUT, response=None)
        )
        await persist_model_call(session, dataclasses.replace(SPEC, job_id=job_id, attempt=2))
        await persist_model_call(session, dataclasses.replace(SPEC, outcome=ModelCallOutcome.MALFORMED, response="{"))
        await persist_model_call(
            session, dataclasses.replace(SPEC, kind=ModelCallKind.EVOLUTION, parent_skill_id="skill:gone")
        )

        rows = await _export(tmp_path)

        assert len(rows) == 4
        for row in rows:
            assert set(row) == export_calls.ROW_KEYS
            for key in IDENTITY_KEYS:
                assert key not in row, f"{key} leaked into an exported row"


class TestNoPlayerIdentity:
    """No player, persona or NPC identity reaches the file or the terminal (R16, R23, R33)."""

    TOKENS = ("player:4242", "offer:player:4242", "npc:persona:r1:0:2", "persona:r1:0:2")
    TEACHER = "the lamplighter keeps her hands where you can see them"

    async def _seed(self, session: AsyncSession) -> UUID:
        spec = dataclasses.replace(
            SPEC,
            kind=ModelCallKind.OFFER,
            actor="player:4242",
            job_status=JobStatus.OFFERED,
            teacher_text=self.TEACHER,
            teacher_persona_id="persona:r1:0:2",
            offer_id="offer:player:4242:7",
            job_error="refused for player:4242 on offer:player:4242:7",
            response=valid_response(
                flavor="taught to player:4242 by npc:persona:r1:0:2 on offer:player:4242:7, see persona:r1:0:2"
            ),
        )
        job_id = await persist_model_call(session, spec)
        await persist_model_call(
            session,
            dataclasses.replace(
                spec, job_id=job_id, attempt=2, outcome=ModelCallOutcome.MALFORMED, response="no npc:persona:r1:0:2"
            ),
        )
        return job_id

    @pytest.mark.asyncio
    async def test_free_text_is_scrubbed_and_identity_columns_are_dropped(
        self, session: AsyncSession, tmp_path: Path, capsys: pytest.CaptureFixture[str]
    ) -> None:
        await self._seed(session)

        rows = await _export(tmp_path)

        written = (tmp_path / "play-calls.jsonl").read_text()
        captured = capsys.readouterr()
        for token in (*self.TOKENS, self.TEACHER):
            assert token not in written
            assert token not in captured.out + captured.err
        judged = next(row for row in rows if row["outcome"] == "ok")
        malformed = next(row for row in rows if row["outcome"] == "malformed")
        for placeholder in (
            evaluation.PLAYER_PLACEHOLDER,
            evaluation.NPC_PLACEHOLDER,
            evaluation.OFFER_PLACEHOLDER,
            evaluation.PERSONA_PLACEHOLDER,
        ):
            assert placeholder in judged["response"]
        assert evaluation.NPC_PLACEHOLDER in malformed["response"]
        assert judged["job_error"] is None
        assert (
            malformed["job_error"] == f"refused for {evaluation.PLAYER_PLACEHOLDER} on {evaluation.OFFER_PLACEHOLDER}"
        )
        assert {row["offer_key"] for row in rows} == {"offer-001"}

    @pytest.mark.asyncio
    async def test_the_job_error_is_scrubbed_on_the_final_attempt(self, session: AsyncSession, tmp_path: Path) -> None:
        job_id = await persist_model_call(
            session,
            dataclasses.replace(SPEC, actor="player:4242", job_error="refused for player:4242 on offer:player:4242:7"),
        )

        (row,) = await _export(tmp_path, "--job", str(job_id))

        assert row["job_error"] == f"refused for {evaluation.PLAYER_PLACEHOLDER} on {evaluation.OFFER_PLACEHOLDER}"

    @pytest.mark.asyncio
    async def test_the_actor_filter_selects_without_being_written(self, session: AsyncSession, tmp_path: Path) -> None:
        await self._seed(session)

        selected = await _export(tmp_path, "--actor", "player:4242")
        selected_text = (tmp_path / "play-calls.jsonl").read_text()
        excluded = await _export(tmp_path, "--actor", "player:9")

        assert len(selected) == 2
        assert "player:4242" not in selected_text
        assert excluded == []

    @pytest.mark.asyncio
    async def test_the_offer_filter_selects_without_being_written(self, session: AsyncSession, tmp_path: Path) -> None:
        await self._seed(session)
        await persist_model_call(session, SPEC)

        rows = await _export(tmp_path, "--offer-id", "offer:player:4242:7")

        assert len(rows) == 2
        assert "offer:player" not in (tmp_path / "play-calls.jsonl").read_text()
