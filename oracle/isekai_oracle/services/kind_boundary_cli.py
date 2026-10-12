"""Hand-run rollback check for the ``generation_job`` and ``model_call`` kind columns (#597).

Run from ``oracle/`` with ``uv run python -m isekai_oracle.services.kind_boundary_cli``.
Read-only: it prints, per table, the stored rows per kind against the kinds this
build decodes, and exits 1 when a stored kind is not one of them. The kinds come
from ``services/kind_boundary.py``, so there is no list to keep here.
"""

from __future__ import annotations

import argparse
import asyncio
from collections.abc import Sequence

from isekai_oracle.db import session as db_session
from isekai_oracle.services import kind_boundary
from isekai_oracle.services.kind_boundary import KindReport

DESCRIPTION = (
    "Rollback check for the kind columns of generation_job and model_call: prints the stored rows "
    "per kind and exits 1 when this build cannot decode one (#597)."
)
HEADER = "job kind check: stored rows per kind, against the kinds this build decodes"
UNKNOWN_MARKER = "UNKNOWN to this build"
OK_VERDICT = "job kind check: OK, every stored kind is one this build decodes"
COLUMN_GAP = 2


def _parse_args(argv: list[str] | None = None) -> argparse.Namespace:
    parser = argparse.ArgumentParser(description=DESCRIPTION)
    return parser.parse_args(argv)


def _table_lines(report: KindReport) -> list[str]:
    """One table's heading and rows: kinds left-justified, counts right-aligned, both to this table's widest."""
    kind_width = max(len(row.kind) for row in report.kinds)
    count_width = max(len(str(row.rows)) for row in report.kinds)
    gap = " " * COLUMN_GAP
    lines = [f"  {report.table}.kind"]
    for row in report.kinds:
        line = f"    {row.kind:<{kind_width}}{gap}{row.rows:>{count_width}}"
        lines.append(line if row.known else f"{line}{gap}{UNKNOWN_MARKER}")
    return lines


def _format_report(reports: Sequence[KindReport]) -> str:
    lines = [HEADER]
    for index, report in enumerate(reports):
        if index:
            lines.append("")
        lines.extend(_table_lines(report))
    unknown_rows = sum(report.unknown_rows for report in reports)
    if unknown_rows:
        lines.append(
            f"job kind check: FAIL, {unknown_rows} row(s) hold a kind this build cannot decode; "
            "rolling back to this build would strand them"
        )
    else:
        lines.append(OK_VERDICT)
    return "\n".join(lines)


def _exit_code(reports: Sequence[KindReport]) -> int:
    """1 when any table stores a kind this build cannot decode, else 0."""
    return 1 if any(report.unknown_rows for report in reports) else 0


async def _run() -> int:
    try:
        async with db_session.async_session_maker() as session:
            reports = await kind_boundary.kind_report(session)
    finally:
        await db_session.engine.dispose()
    print(_format_report(reports))
    return _exit_code(reports)


def main(argv: list[str] | None = None) -> int:
    _parse_args(argv)
    return asyncio.run(_run())


if __name__ == "__main__":  # pragma: no cover
    raise SystemExit(main())
