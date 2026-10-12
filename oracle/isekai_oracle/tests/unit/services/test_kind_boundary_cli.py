"""The rollback check's argument parsing, its printed report and its exit code (#597), no database.

The report is what an operator reads before a rollback, so its layout is pinned
line by line here; the integration tests own the counts.
"""

from __future__ import annotations

import pytest

from isekai_oracle.services.kind_boundary import KindReport, KindRow
from isekai_oracle.services.kind_boundary_cli import _exit_code, _format_report, _parse_args

GENERATION_JOB = KindReport(
    "generation_job",
    (
        KindRow("persona", 12, True),
        KindRow("floor_name", 3, True),
        KindRow("account", 0, True),
        KindRow("rotation", 0, True),
    ),
)
MODEL_CALL = KindReport(
    "model_call",
    (
        KindRow("invention", 105, True),
        KindRow("persona", 7, True),
        KindRow("rotation", 0, True),
    ),
)

GENERATION_JOB_WITH_UNKNOWN = KindReport("generation_job", (*GENERATION_JOB.kinds, KindRow("future_kind", 2, False)))
MODEL_CALL_WITH_UNKNOWN = KindReport("model_call", (*MODEL_CALL.kinds, KindRow("next_kind", 1, False)))


class TestParseArgs:
    def test_no_arguments_is_the_whole_check(self) -> None:
        _parse_args([])

    def test_an_unknown_flag_is_a_usage_error(self) -> None:
        with pytest.raises(SystemExit) as raised:
            _parse_args(["--bogus"])
        assert raised.value.code == 2


class TestFormatReport:
    def test_every_stored_kind_known(self) -> None:
        assert _format_report((GENERATION_JOB, MODEL_CALL)).splitlines() == [
            "job kind check: stored rows per kind, against the kinds this build decodes",
            "  generation_job.kind",
            "    persona     12",
            "    floor_name   3",
            "    account      0",
            "    rotation     0",
            "",
            "  model_call.kind",
            "    invention  105",
            "    persona      7",
            "    rotation     0",
            "job kind check: OK, every stored kind is one this build decodes",
        ]

    def test_an_unknown_kind_in_each_table(self) -> None:
        assert _format_report((GENERATION_JOB_WITH_UNKNOWN, MODEL_CALL_WITH_UNKNOWN)).splitlines() == [
            "job kind check: stored rows per kind, against the kinds this build decodes",
            "  generation_job.kind",
            "    persona      12",
            "    floor_name    3",
            "    account       0",
            "    rotation      0",
            "    future_kind   2  UNKNOWN to this build",
            "",
            "  model_call.kind",
            "    invention  105",
            "    persona      7",
            "    rotation     0",
            "    next_kind    1  UNKNOWN to this build",
            "job kind check: FAIL, 3 row(s) hold a kind this build cannot decode; "
            "rolling back to this build would strand them",
        ]


class TestExitCode:
    def test_every_stored_kind_known_is_0(self) -> None:
        assert _exit_code((GENERATION_JOB, MODEL_CALL)) == 0

    def test_an_unknown_kind_is_1(self) -> None:
        assert _exit_code((GENERATION_JOB_WITH_UNKNOWN, MODEL_CALL_WITH_UNKNOWN)) == 1

    def test_an_unknown_kind_in_one_table_is_1(self) -> None:
        assert _exit_code((GENERATION_JOB, MODEL_CALL_WITH_UNKNOWN)) == 1
