"""Hand-run retention prune for per-actor credit rows (#210).

Run from ``oracle/`` with
``uv run python -m isekai_oracle.services.retention_cli prune [--older-than N] [--list-all] [--apply | --dry-run]``.
Without ``--apply`` it is a dry run: it prints what it would delete and
deletes nothing. The rule itself lives in ``services/retention_service.py``.
"""

from __future__ import annotations

import argparse
import asyncio
import logging
from datetime import UTC, datetime
from functools import partial

from isekai_oracle.core.config import settings
from isekai_oracle.core.logging import configure_logging, get_logging_context
from isekai_oracle.db import session as db_session
from isekai_oracle.models.vital_credit import VitalKind
from isekai_oracle.services.retention_service import (
    DEFAULT_LIST_LIMIT,
    DEFAULT_OLDER_THAN_DAYS,
    MAX_OLDER_THAN_DAYS,
    MIN_OLDER_THAN_DAYS,
    PRUNABLE_ACTOR_PREFIXES,
    LivenessSource,
    PruneOptions,
    PruneReport,
    prune_stale_actors,
)

# Why: under ``python -m`` this module's ``__name__`` is ``"__main__"``, outside the
# ``isekai_oracle`` logger hierarchy ``configure_logging`` sets a level on, so its INFO records would be dropped.
LOGGER = logging.getLogger("isekai_oracle.services.retention_cli")

DESCRIPTION = "Operator maintenance for per-actor credit rows (#210)."
PRUNE_HELP = (
    "report, or with --apply delete, "
    f"{LivenessSource.VITAL_CREDIT.value} and {LivenessSource.ACTOR_PROGRESS.value} rows of enemy: and npc: "
    "actors idle for N days"
)
OLDER_THAN_HELP = (
    "days an actor must be untouched in "
    f"{LivenessSource.VITAL_CREDIT.value}, {LivenessSource.ACTOR_PROGRESS.value}, "
    f"{LivenessSource.VERB_PROFICIENCY.value} and {LivenessSource.ACTOR_EVENT_WINDOW.value} "
    f"before its rows count as stale, integer {MIN_OLDER_THAN_DAYS} to {MAX_OLDER_THAN_DAYS} "
    f"(default: {DEFAULT_OLDER_THAN_DAYS})"
)
LIST_ALL_HELP = (
    f"list every stale actor id instead of the first {DEFAULT_LIST_LIMIT} "
    "(--apply logs every deleted actor id either way)"
)
APPLY_HELP = "delete the stale rows; without this flag nothing is deleted (dry run)"
DRY_RUN_HELP = (
    "report only, delete nothing; this is already the default and the flag only makes it explicit "
    "(cannot be combined with --apply)"
)
LISTING_HEADER = (
    "  stale actor ids (id, newest timestamp across "
    f"{LivenessSource.VITAL_CREDIT.value}, {LivenessSource.ACTOR_PROGRESS.value}, "
    f"{LivenessSource.VERB_PROFICIENCY.value} and {LivenessSource.ACTOR_EVENT_WINDOW.value}, table it came from):"
)
SKIPPED_HEADER = "  skipped, idle but not enemy:/npc: (never deleted):"
COLUMN_GAP = 2


def _older_than_days(text: str) -> int:
    """The ``--older-than`` argparse type: an integer inside the service's own bounds."""
    try:
        value = int(text)
    except ValueError:
        msg = f"invalid integer: {text!r}"
        raise argparse.ArgumentTypeError(msg) from None
    if not MIN_OLDER_THAN_DAYS <= value <= MAX_OLDER_THAN_DAYS:
        msg = f"must be between {MIN_OLDER_THAN_DAYS} and {MAX_OLDER_THAN_DAYS}, got {value}"
        raise argparse.ArgumentTypeError(msg)
    return value


def _parse_args(argv: list[str] | None = None) -> argparse.Namespace:
    parser = argparse.ArgumentParser(description=DESCRIPTION)
    commands = parser.add_subparsers(dest="command", required=True)
    prune = commands.add_parser("prune", help=PRUNE_HELP)
    # Default None, not 30: ``_resolve_older_than`` is what tells a passed 30 from the default.
    prune.add_argument("--older-than", type=_older_than_days, default=None, metavar="N", help=OLDER_THAN_HELP)
    prune.add_argument("--list-all", action="store_true", help=LIST_ALL_HELP)
    mode = prune.add_mutually_exclusive_group()
    mode.add_argument("--apply", action="store_true", help=APPLY_HELP)
    mode.add_argument("--dry-run", action="store_true", help=DRY_RUN_HELP)
    return parser.parse_args(argv)


def _resolve_older_than(raw: int | None) -> tuple[int, str]:
    """The effective window and where it came from, ``default`` or ``explicit`` (even when 30 was passed)."""
    if raw is None:
        return DEFAULT_OLDER_THAN_DAYS, "default"
    return raw, "explicit"


def _aligned(rows: list[tuple[str, str]]) -> list[str]:
    """Left-justify the first column to its longest value plus two spaces, indented four."""
    width = max(len(key) for key, _ in rows) + COLUMN_GAP
    return [f"    {key:<{width}}{value}" for key, value in rows]


def _source_text(source: LivenessSource | str) -> str:
    """Render the typed liveness source while keeping hand-built report tests convenient."""
    return source.value if isinstance(source, LivenessSource) else source


def _format_report(report: PruneReport, source: str) -> str:
    """The summary and listing block, printed before an apply deletes and after a dry run."""
    header = (
        "retention prune: DRY RUN, nothing deleted (add --apply to delete)"
        if report.dry_run
        else "retention prune: APPLY, deleting the rows below"
    )
    lines = [
        header,
        f"  older than:  {report.older_than_days} days ({source})",
        f"  cutoff:      {report.cutoff.isoformat()}",
        f"  stale actors ({', '.join(PRUNABLE_ACTOR_PREFIXES)}): {report.actors}",
        f"  {LivenessSource.ACTOR_PROGRESS.value} rows matched, by prefix:",
        *_aligned([(prefix, str(report.actor_progress_by_prefix[prefix])) for prefix in PRUNABLE_ACTOR_PREFIXES]),
        f"  {LivenessSource.VITAL_CREDIT.value} rows matched, by prefix and kind:",
        *_aligned(
            [
                (
                    prefix,
                    " ".join(f"{kind.value}={report.vital_credit_by_prefix_kind[prefix, kind]}" for kind in VitalKind),
                )
                for prefix in PRUNABLE_ACTOR_PREFIXES
            ]
        ),
    ]
    if report.skipped_by_prefix:
        lines.append(SKIPPED_HEADER)
        lines.extend(_aligned([(prefix, str(count)) for prefix, count in sorted(report.skipped_by_prefix.items())]))
    else:
        lines.append(f"{SKIPPED_HEADER} none")
    if report.stale_actors:
        lines.append(LISTING_HEADER)
        lines.extend(
            _aligned(
                [
                    (stale.actor, f"{stale.last_touched.isoformat()}  {_source_text(stale.source)}")
                    for stale in report.stale_actors
                ]
            )
        )
    else:
        lines.append("  stale actor ids: none")
    if len(report.stale_actors) < report.actors:
        lines.append(
            f"  showing {len(report.stale_actors)} of {report.actors} stale actors; add --list-all to see the rest"
        )
    return "\n".join(lines)


def _format_applied(report: PruneReport) -> str:
    """What an apply actually deleted, printed after the report it printed before deleting."""
    return "\n".join(
        [
            "retention prune: APPLIED",
            f"  deleted {LivenessSource.ACTOR_PROGRESS.value} rows: {report.deleted_actor_progress}",
            f"  deleted {LivenessSource.VITAL_CREDIT.value} rows:   {report.deleted_vital_credit}",
        ]
    )


def _print_report(report: PruneReport, source: str) -> None:
    """``before_delete`` for an apply: flushed, so the listing is on the terminal before the first lock."""
    print(_format_report(report, source), flush=True)


async def _run(args: argparse.Namespace) -> int:
    older_than_days, source = _resolve_older_than(args.older_than)
    mode = "apply" if args.apply else "dry-run"
    LOGGER.info(
        "retention_prune_requested older_than_days=%s older_than_source=%s mode=%s list_all=%s",
        older_than_days,
        source,
        mode,
        args.list_all,
        extra={
            **get_logging_context(),
            "older_than_days": older_than_days,
            "older_than_source": source,
            "mode": mode,
            "list_all": args.list_all,
        },
    )
    options = PruneOptions(
        list_limit=None if args.list_all else DEFAULT_LIST_LIMIT,
        before_delete=partial(_print_report, source=source) if args.apply else None,
    )
    try:
        async with db_session.async_session_maker() as session:
            report = await prune_stale_actors(
                session,
                older_than_days=older_than_days,
                now=datetime.now(UTC),
                dry_run=not args.apply,
                options=options,
            )
    finally:
        await db_session.engine.dispose()
    print(_format_applied(report) if args.apply else _format_report(report, source))
    return 0


def main(argv: list[str] | None = None) -> int:
    # The only CLI that configures logging: without it a plain ``python -m`` run has no
    # root handler and drops the INFO records. A no-op when something already owns logging.
    configure_logging(settings.log_level)
    return asyncio.run(_run(_parse_args(argv)))


if __name__ == "__main__":  # pragma: no cover
    raise SystemExit(main())
