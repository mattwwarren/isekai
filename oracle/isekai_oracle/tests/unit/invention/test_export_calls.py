"""The exporter's rows and its stderr progress, without a database (#807).

``judge_reply`` is replaced by the golden helper's ``stub_judge``, so nothing
here simulates a fight or reaches a model (D-LLM). The progress reporter takes
its clock and stream, so its cadence is asserted on a ``FakeClock`` with no
sleep.
"""

from __future__ import annotations

import dataclasses
import json
from io import StringIO
from pathlib import Path
from typing import NoReturn

import pytest

from isekai_oracle.balance import check
from isekai_oracle.invention import evaluation, export_calls
from isekai_oracle.tests.helpers.export_calls import GOLDEN_PATH, golden_joins, stub_judge
from isekai_oracle.tests.helpers.invention import FakeClock

TOTAL = 60
ROWS = 269
JUDGED_GOLDEN_ROWS = 2


@pytest.fixture(autouse=True)
def _stubbed_judge(monkeypatch: pytest.MonkeyPatch) -> None:
    monkeypatch.setattr(export_calls, "judge_reply", stub_judge)


def _never(*_args: object, **_kwargs: object) -> NoReturn:
    pytest.fail("--no-rejudge must not simulate")


def _lines(stream: StringIO) -> list[str]:
    return stream.getvalue().splitlines()


def _started(clock: FakeClock) -> tuple[export_calls.Progress, StringIO]:
    stream = StringIO()
    progress = export_calls.Progress(stream, clock)
    progress.begin(TOTAL, ROWS)
    return progress, stream


class TestDefaultRows:
    def test_default_rows_equal_the_golden(self, tmp_path: Path) -> None:
        out = tmp_path / "rows.jsonl"

        evaluation.write_rows(out, export_calls.rows_from(golden_joins()), evaluation.Scrubber())

        assert evaluation.read_rows(out) == evaluation.read_rows(GOLDEN_PATH)

    def test_every_golden_row_carries_the_drawback_key_as_none(self) -> None:
        """RFC 0012 E1: the new judge key reaches the export, filled with ``None`` where the judge did not emit it."""
        golden = evaluation.read_rows(GOLDEN_PATH)

        assert "drawback_effect_count" in export_calls.ROW_KEYS
        assert golden
        for row in golden:
            assert "drawback_effect_count" in row
            assert row["drawback_effect_count"] is None

    def test_progress_and_default_dump_are_identical(self, tmp_path: Path) -> None:
        joins = golden_joins()
        plain = export_calls.rows_from(joins)
        reported = export_calls.rows_from(joins, progress=export_calls.Progress(StringIO()))

        evaluation.write_rows(tmp_path / "plain.jsonl", plain, evaluation.Scrubber())
        evaluation.write_rows(tmp_path / "reported.jsonl", reported, evaluation.Scrubber())

        assert reported == plain
        assert (tmp_path / "reported.jsonl").read_text(encoding="utf-8") == (tmp_path / "plain.jsonl").read_text(
            encoding="utf-8"
        )


class TestProgressCadence:
    def test_begin_states_the_count_and_the_runtime(self) -> None:
        clock = FakeClock()

        _, stream = _started(clock)

        (line,) = _lines(stream)
        assert "re-judging 60 of 269 row(s)" in line
        assert "0.4-1.1 s" in line
        assert "(~24-66 s)" in line
        assert "--no-rejudge" in line
        assert clock.reads == 1

    def test_nothing_to_judge_prints_nothing_and_reads_no_clock(self) -> None:
        clock = FakeClock()
        stream = StringIO()
        progress = export_calls.Progress(stream, clock)

        progress.begin(0, 5)
        progress.finish()

        assert stream.getvalue() == ""
        assert clock.reads == 0

    def test_finish_without_begin_prints_nothing(self) -> None:
        clock = FakeClock()
        stream = StringIO()

        export_calls.Progress(stream, clock).finish()

        assert stream.getvalue() == ""
        assert clock.reads == 0

    def test_a_static_clock_reports_every_25_rows(self) -> None:
        clock = FakeClock()
        progress, stream = _started(clock)

        for _ in range(24):
            progress.advance()
        assert len(_lines(stream)) == 1
        progress.advance()
        assert _lines(stream)[-1].endswith("re-judged 25/60")
        for _ in range(25):
            progress.advance()

        assert [line for line in _lines(stream) if "/60" in line] == [
            "export_calls: re-judged 25/60",
            "export_calls: re-judged 50/60",
        ]
        assert clock.reads == 1 + 50

    def test_below_the_time_threshold_prints_nothing(self) -> None:
        clock = FakeClock()
        progress, stream = _started(clock)

        clock.advance(4.99)
        progress.advance()

        assert len(_lines(stream)) == 1
        assert clock.reads == 2

    def test_at_the_time_threshold_prints_and_restarts_the_interval(self) -> None:
        clock = FakeClock()
        progress, stream = _started(clock)

        progress.advance()
        progress.advance()
        assert len(_lines(stream)) == 1
        assert clock.reads == 3
        clock.advance(5.0)
        progress.advance()
        assert _lines(stream)[1:] == ["export_calls: re-judged 3/60"]
        assert clock.reads == 4
        clock.advance(4.99)
        progress.advance()

        assert len(_lines(stream)) == 2
        assert clock.reads == 5

    def test_finish_states_the_count_and_the_elapsed_time(self) -> None:
        clock = FakeClock()
        progress, stream = _started(clock)
        for _ in range(TOTAL):
            progress.advance()

        progress.finish()

        assert _lines(stream)[-1] == "export_calls: re-judged 60 row(s) in 0.0 s"
        assert [line for line in _lines(stream) if "row(s) in" in line] == [_lines(stream)[-1]]
        assert clock.reads == 1 + TOTAL + 1

    def test_skipped_states_the_count(self) -> None:
        stream = StringIO()
        progress = export_calls.Progress(stream, FakeClock())

        progress.skipped(0)
        assert stream.getvalue() == ""
        progress.skipped(3)

        (line,) = _lines(stream)
        assert "--no-rejudge: 3 row(s) not re-judged" in line
        assert "job_recorded_balance_*" in line


class TestRowsFrom:
    def test_counts_only_rows_it_will_judge(self) -> None:
        judged = StringIO()
        skipped = StringIO()

        export_calls.rows_from(golden_joins(), progress=export_calls.Progress(judged))
        export_calls.rows_from(golden_joins(), rejudge=False, progress=export_calls.Progress(skipped))

        assert f"re-judging {JUDGED_GOLDEN_ROWS} of 5 row(s)" in _lines(judged)[0]
        assert f"re-judged {JUDGED_GOLDEN_ROWS} row(s) in" in _lines(judged)[-1]
        (line,) = _lines(skipped)
        assert f"--no-rejudge: {JUDGED_GOLDEN_ROWS} row(s) not re-judged" in line
        assert "re-judging" not in skipped.getvalue()

    def test_no_rejudge_never_simulates(self, monkeypatch: pytest.MonkeyPatch) -> None:
        monkeypatch.setattr(export_calls, "judge_reply", _never)
        monkeypatch.setattr(check, "check_balance", _never)

        rows = export_calls.rows_from(golden_joins(), rejudge=False)

        assert len(rows) == len(golden_joins())
        for row in rows:
            assert set(row) == export_calls.ROW_KEYS
            assert all(row[key] is None for key in evaluation.JUDGE_KEYS)

    def test_no_rejudge_reasons(self) -> None:
        invention, _teaching, orphan, timeout, malformed = golden_joins()
        assert invention.job is not None
        unrecorded = dataclasses.replace(invention, job={**invention.job, "balance_code": None})
        joins = [
            invention,
            dataclasses.replace(invention, final_attempt=False),
            unrecorded,
            orphan,
            timeout,
            malformed,
        ]

        skipped = export_calls.rows_from(joins, rejudge=False)
        default = export_calls.rows_from(joins)

        final, non_final, no_verdict, natural, *unjudged = skipped
        assert (final["rejudge_skipped"], final["balance_source"]) == (export_calls.NO_REJUDGE, "recorded")
        assert (non_final["rejudge_skipped"], non_final["balance_source"]) == (export_calls.NO_REJUDGE, None)
        assert (no_verdict["rejudge_skipped"], no_verdict["balance_source"]) == (export_calls.NO_REJUDGE, None)
        assert natural["rejudge_skipped"] == "lineage not recorded"
        assert natural == default[3]
        assert export_calls.NO_REJUDGE == "rejudge disabled by --no-rejudge"
        for row, baseline in zip(unjudged, default[4:], strict=True):
            assert json.dumps(row, default=str) == json.dumps(baseline, default=str)


def test_docs_state_the_runtime() -> None:
    readme = (export_calls.REPO_ROOT / "docs" / "evaluations" / "README.md").read_text(encoding="utf-8")
    for text in (export_calls.__doc__ or "", readme):
        normalised = " ".join(text.split())
        assert "--no-rejudge" in normalised
        assert "per judged row" in normalised
