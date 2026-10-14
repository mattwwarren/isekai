"""The two dated drivers, path-imported: ``capture.py`` (#495) on the shared core, and the 2026-10-14 ``sweep.py``.

Neither script is collected by pytest; both are loaded by path, the module
registered in ``sys.modules`` before it executes so its dataclasses resolve.
No test reaches a model (D-LLM): the live client is either never built (a
raising factory, a patched class) or driven behind ``ScriptedPost``.
"""

from __future__ import annotations

import ast
import importlib.util
import json
import logging
import os
import sys
from pathlib import Path
from types import ModuleType

import pytest

from isekai_oracle.core.config import settings
from isekai_oracle.invention import evaluation
from isekai_oracle.invention.client import SKILL_MODEL_OPTIONS, LiveModelClient, ModelClient
from isekai_oracle.invention.evaluation_sweep import SweepSession
from isekai_oracle.tests.helpers.invention import StubClient, attached_usage, valid_response
from isekai_oracle.tests.helpers.model_post import ScriptedPost, load_completion_budget_fixture

REPO_ROOT = Path(__file__).resolve().parents[5]
EVALUATIONS = REPO_ROOT / "docs" / "evaluations"
CAPTURE_SCRIPT = EVALUATIONS / "2026-10-05-completion-budget" / "capture.py"
CAPTURE_ROWS = EVALUATIONS / "2026-10-05-completion-budget" / "capture.jsonl"
SWEEP_DIR = EVALUATIONS / "2026-10-14-invention-sweep"
SWEEP_SCRIPT = SWEEP_DIR / "sweep.py"
URL = "http://example.test/v1"
LABEL = "#495 completion-budget harness"


def _load(path: Path, name: str, monkeypatch: pytest.MonkeyPatch) -> ModuleType:
    spec = importlib.util.spec_from_file_location(name, path)
    assert spec is not None
    assert spec.loader is not None
    module = importlib.util.module_from_spec(spec)
    monkeypatch.setitem(sys.modules, name, module)
    spec.loader.exec_module(module)
    return module


@pytest.fixture
def capture(monkeypatch: pytest.MonkeyPatch) -> ModuleType:
    return _load(CAPTURE_SCRIPT, "capture_under_test", monkeypatch)


@pytest.fixture
def sweep(monkeypatch: pytest.MonkeyPatch) -> ModuleType:
    return _load(SWEEP_SCRIPT, "sweep_under_test", monkeypatch)


def _handler_state() -> tuple[list[logging.Handler], int]:
    logger = logging.getLogger(evaluation.USAGE_LOGGER_NAME)
    return list(logger.handlers), logger.level


def _referenced_names(path: Path) -> set[str]:
    names: set[str] = set()
    for node in ast.walk(ast.parse(path.read_text(encoding="utf-8"))):
        if isinstance(node, ast.Attribute):
            names.add(node.attr)
        elif isinstance(node, ast.Name):
            names.add(node.id)
        elif isinstance(node, ast.FunctionDef | ast.AsyncFunctionDef):
            names.add(node.name)
        elif isinstance(node, ast.alias):
            names.add(node.asname or node.name)
    return names


class ModelCheckRecorder:
    """A ``check_models`` stand-in returning ``status`` and recording each call into a shared order list."""

    def __init__(self, status: int, order: list[str]) -> None:
        self.status = status
        self.order = order
        self.calls: list[tuple[str, str, float]] = []

    async def __call__(self, base_url: str, model: str, timeout_s: float) -> int:
        self.calls.append((base_url, model, timeout_s))
        self.order.append("check")
        return self.status


class ClientFactoryRecorder:
    """A ``client_factory`` that records the session it was handed and returns a stub."""

    def __init__(self, order: list[str]) -> None:
        self.order = order
        self.sessions: list[SweepSession] = []

    def __call__(self, session: SweepSession) -> ModelClient:
        self.sessions.append(session)
        self.order.append("factory")
        return StubClient(valid_response())


def raising_factory(_session: SweepSession) -> ModelClient:
    msg = "no client may be built in this mode"
    raise AssertionError(msg)


class TestCaptureOnTheSharedCore:
    def test_build_cases_is_unchanged(self, capture: ModuleType) -> None:
        names = [case.name for case in capture.build_cases()]

        assert names == [f"{cell}-{repeat}" for repeat in (1, 2, 3) for cell in "ABCD"]

    def test_no_second_copy_of_the_shared_pieces(self, capture: ModuleType) -> None:
        assert capture.Scrubber is evaluation.Scrubber
        assert capture.Usage is evaluation.Usage
        assert not hasattr(capture, "check_models")
        assert not hasattr(capture, "CHECK_TIMEOUT_S")
        assert not hasattr(capture, "verdicts")

    def test_decide_still_reads_h1_over_the_committed_rows(
        self, capture: ModuleType, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        monkeypatch.setattr(capture, "CAPTURE", CAPTURE_ROWS)

        result = capture.decide(capture.read_rows())

        assert result["outcome"] == "H1"
        assert result["R"] == 512

    def test_the_wrappers_write_and_read_their_bound_paths(
        self, capture: ModuleType, monkeypatch: pytest.MonkeyPatch, tmp_path: Path
    ) -> None:
        monkeypatch.setattr(capture, "CAPTURE", tmp_path / "capture.jsonl")
        monkeypatch.setattr(capture, "PROGRESS", tmp_path / "progress.log")
        row = {"phase": "capture", "case": "A-1", "finish_reason": "stop", "max_tokens": 512}

        capture.append(row, evaluation.Scrubber())
        capture.progress("a free line", evaluation.Scrubber())

        assert capture.read_rows() == [row]
        written, free = (tmp_path / "progress.log").read_text().splitlines()
        assert written.split(" ", 1)[1] == evaluation.progress_summary(row).split(" ", 1)[1]
        assert free == "a free line"

    def test_the_docstring_no_longer_claims_to_be_outside_every_gate(self, capture: ModuleType) -> None:
        assert capture.__doc__ is not None
        assert "deliberately outside pytest" not in capture.__doc__

    @pytest.mark.parametrize("path", [CAPTURE_SCRIPT, SWEEP_SCRIPT], ids=lambda path: path.name)
    def test_neither_driver_keeps_an_endpoint_check(self, path: Path) -> None:
        names = _referenced_names(path)

        assert "AsyncClient" not in names
        assert "check_models" not in {
            node.name for node in ast.walk(ast.parse(path.read_text())) if isinstance(node, ast.AsyncFunctionDef)
        }

    def test_check_calls_the_shared_check(self, capture: ModuleType, monkeypatch: pytest.MonkeyPatch) -> None:
        recorder = ModelCheckRecorder(0, [])
        monkeypatch.setattr(evaluation, "check_models", recorder)
        before = _handler_state()

        status = capture.main(["--check", "--base-url", URL])

        assert status == 0
        assert recorder.calls == [(URL, capture.MODEL, evaluation.CHECK_TIMEOUT_S)]
        assert _handler_state() == before

    def test_a_failed_check_gates_the_run(self, capture: ModuleType, monkeypatch: pytest.MonkeyPatch) -> None:
        recorder = ModelCheckRecorder(2, [])
        monkeypatch.setattr(evaluation, "check_models", recorder)

        def refuse(**_kwargs: object) -> LiveModelClient:
            msg = "a gated run built a client"
            raise AssertionError(msg)

        monkeypatch.setattr(capture, "LiveModelClient", refuse)
        before = _handler_state()

        status = capture.main(["--run", "--base-url", URL])

        assert status == 2
        assert len(recorder.calls) == 1
        assert _handler_state() == before

    @pytest.mark.asyncio
    async def test_call_row_keeps_temperature_and_request_keys(
        self, capture: ModuleType, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        ScriptedPost(load_completion_budget_fixture("long_reply")).install(monkeypatch)
        case = capture.build_cases()[0]
        with attached_usage() as usage:
            session = capture.Session(base_url=URL, scrub=evaluation.Scrubber(), usage=usage, max_calls=None)
            row = await capture.call(case, session=session, max_tokens=512, phase=capture.Phase.CAPTURE)

        assert row["temperature"] == 0.7
        assert row["request_options"] == {**SKILL_MODEL_OPTIONS, "max_tokens": 512}
        assert row["max_tokens"] == 512
        assert row["timeout_s"] == capture.TIMEOUT_S
        assert row["model"] == capture.MODEL
        assert row["schema_name"] == "skill_draft"
        assert row["transport_completed"] is True
        assert (row["case"], row["cell"], row["phase"], row["in_scope"]) == ("A-1", "A", "capture", True)
        assert row["base_url"] == evaluation.HOST_PLACEHOLDER


def _script_files() -> set[str]:
    return {path.name for path in SWEEP_DIR.iterdir() if path.name != "__pycache__"}


class TestSweepScript:
    """The dated live driver, with a client factory and a model check that record or refuse."""

    def test_dry_run_prints_the_matrix_and_touches_nothing(
        self, sweep: ModuleType, tmp_path: Path, capsys: pytest.CaptureFixture[str]
    ) -> None:
        before = _script_files()

        status = sweep.main(["--dry-run", "--n", "2", "--out-dir", str(tmp_path)], client_factory=raising_factory)

        assert status == 0
        assert len(capsys.readouterr().out.strip().splitlines()) == 20
        assert list(tmp_path.iterdir()) == []
        assert _script_files() == before

    def test_report_rejudges_into_exactly_the_named_files(self, sweep: ModuleType, tmp_path: Path) -> None:
        status = sweep.main(
            [
                "--report",
                "--rows",
                str(CAPTURE_ROWS),
                "--rejudge",
                "--input-label",
                LABEL,
                "--rows-out",
                str(tmp_path / "rows.jsonl"),
                "--aggregate-out",
                str(tmp_path / "aggregate.json"),
                "--report-out",
                str(tmp_path / "report.md"),
            ],
            client_factory=raising_factory,
        )

        assert status == 0
        assert sorted(path.name for path in tmp_path.iterdir()) == ["aggregate.json", "report.md", "rows.jsonl"]
        aggregate = json.loads((tmp_path / "aggregate.json").read_text())
        assert aggregate["input"]["label"] == LABEL
        assert (tmp_path / "report.md").read_text().count(f"This sample reflects the {LABEL} conditions") == 1
        assert len(evaluation.read_rows(tmp_path / "rows.jsonl")) == 13

    def test_run_needs_an_address_or_recorded(
        self, sweep: ModuleType, tmp_path: Path, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        monkeypatch.delenv("ORACLE_MODEL_BASE_URL", raising=False)

        status = sweep.main(["--run", "--out-dir", str(tmp_path)], client_factory=raising_factory)

        assert status == 2
        assert list(tmp_path.iterdir()) == []

    def test_check_calls_the_shared_check_once(self, sweep: ModuleType, tmp_path: Path) -> None:
        order: list[str] = []
        check = ModelCheckRecorder(0, order)
        before = _handler_state()

        status = sweep.main(
            ["--check", "--base-url", URL, "--model", "m", "--out-dir", str(tmp_path)],
            client_factory=raising_factory,
            model_check=check,
        )

        assert status == 0
        assert check.calls == [(URL, "m", evaluation.CHECK_TIMEOUT_S)]
        assert _handler_state() == before

    def test_the_model_defaults_to_the_configured_name(self, sweep: ModuleType, tmp_path: Path) -> None:
        check = ModelCheckRecorder(0, [])

        sweep.main(["--check", "--base-url", URL, "--out-dir", str(tmp_path)], model_check=check)

        assert check.calls[0][1] == settings.oracle_model_name

    @pytest.mark.parametrize("mode", ["--run", "--offer"])
    def test_a_failed_check_builds_nothing_and_writes_nothing(
        self, sweep: ModuleType, tmp_path: Path, mode: str
    ) -> None:
        order: list[str] = []
        check = ModelCheckRecorder(2, order)
        factory = ClientFactoryRecorder(order)
        before = _handler_state()

        status = sweep.main(
            [mode, "--base-url", URL, "--out-dir", str(tmp_path)], client_factory=factory, model_check=check
        )

        assert status == 2
        assert order == ["check"]
        assert list(tmp_path.iterdir()) == []
        assert _handler_state() == before

    @pytest.mark.parametrize(
        ("mode", "extra", "calls"),
        [("--run", ["--motifs", "dodge_then_strike"], 1), ("--offer", ["--existing", "0"], 3)],
    )
    def test_a_passed_check_runs_once_before_the_client(
        self, sweep: ModuleType, tmp_path: Path, mode: str, extra: list[str], calls: int
    ) -> None:
        order: list[str] = []
        factory = ClientFactoryRecorder(order)
        before = _handler_state()

        status = sweep.main(
            [mode, "--base-url", URL, "--out-dir", str(tmp_path), *extra],
            client_factory=factory,
            model_check=ModelCheckRecorder(0, order),
        )

        assert status == 0
        assert order == ["check", "factory"]
        assert len(evaluation.read_rows(tmp_path / "sweep.jsonl")) == calls
        assert _handler_state() == before

    def test_recorded_skips_the_check(self, sweep: ModuleType, tmp_path: Path) -> None:
        order: list[str] = []
        fixtures = tmp_path / "fixtures"
        fixtures.mkdir()
        out = tmp_path / "out"
        out.mkdir()

        status = sweep.main(
            ["--run", "--recorded", str(fixtures), "--motifs", "dodge_then_strike", "--out-dir", str(out)],
            client_factory=raising_factory,
            model_check=ModelCheckRecorder(0, order),
        )

        assert status == 0
        assert order == []
        (row,) = evaluation.read_rows(out / "sweep.jsonl")
        assert row["error_type"] == "FixtureMissingError"
        assert row["temperature"] is None

    def test_an_offer_with_too_few_motifs_is_refused(self, sweep: ModuleType, tmp_path: Path) -> None:
        order: list[str] = []

        status = sweep.main(
            ["--offer", "--base-url", URL, "--motifs", "dodge_then_strike", "--out-dir", str(tmp_path)],
            client_factory=ClientFactoryRecorder(order),
            model_check=ModelCheckRecorder(0, order),
        )

        assert status == 2
        assert order == []

    def test_the_request_facts_come_from_settings_and_flags_win(self, sweep: ModuleType, tmp_path: Path) -> None:
        defaults, overridden = ClientFactoryRecorder([]), ClientFactoryRecorder([])
        argv = ["--run", "--base-url", URL, "--motifs", "dodge_then_strike"]

        sweep.main([*argv, "--out-dir", str(tmp_path)], client_factory=defaults, model_check=ModelCheckRecorder(0, []))
        sweep.main(
            [*argv, "--out-dir", str(tmp_path), "--model", "m@q", "--timeout-s", "5", "--n", "2"],
            client_factory=overridden,
            model_check=ModelCheckRecorder(0, []),
        )

        (default,), (flagged,) = defaults.sessions, overridden.sessions
        assert (default.model, default.timeout_s, default.temperature) == (
            settings.oracle_model_name,
            settings.oracle_model_timeout_s,
            settings.oracle_model_temperature,
        )
        assert (flagged.model, flagged.timeout_s) == ("m@q", 5.0)

    def test_the_live_factory_builds_the_configured_client(self, sweep: ModuleType, tmp_path: Path) -> None:
        with attached_usage() as usage:
            session = SweepSession(
                base_url=URL,
                model="m",
                timeout_s=5.0,
                temperature=0.4,
                options=dict(SKILL_MODEL_OPTIONS),
                rows_path=tmp_path / "rows.jsonl",
                progress_path=tmp_path / "progress.log",
                scrub=evaluation.Scrubber(URL),
                usage=usage,
            )
            client = sweep._live_client(session)

        assert isinstance(client, LiveModelClient)
        assert (client.base_url, client.model, client.timeout_s, client.temperature) == (URL, "m", 5.0, 0.4)
        assert client.request_options == dict(SKILL_MODEL_OPTIONS)


def test_the_address_comes_only_from_the_flag_or_the_environment(
    sweep: ModuleType, tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    check = ModelCheckRecorder(0, [])
    monkeypatch.setenv("ORACLE_MODEL_BASE_URL", URL)

    status = sweep.main(["--check", "--out-dir", str(tmp_path)], model_check=check)

    assert status == 0
    assert check.calls[0][0] == URL
    assert os.environ["ORACLE_MODEL_BASE_URL"] == URL
