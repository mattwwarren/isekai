"""One-shot operator command for migrating one world's floors before rollout.

Run from ``oracle/`` with ``uv run python -m isekai_oracle.floors.migrate``.
Use ``--dry-run`` to inspect the audited rewrites without changing the database;
the returned migration ids are the inputs to ``rollback_floor_migration`` if a
real migration must be reversed under operator control.
"""

from __future__ import annotations

import argparse
import asyncio
import json

from isekai_oracle.db import session as db_session
from isekai_oracle.floors.document_migration import (
    DEFAULT_MIGRATION_REASON,
    MigrationOptions,
    migrate_all_floor_documents,
)


def _parse_args(argv: list[str] | None = None) -> argparse.Namespace:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--world", required=True, help="world whose floors should be migrated")
    parser.add_argument("--dry-run", action="store_true", help="report rewrites without changing stored floors")
    parser.add_argument("--initiator", default="operator", help="audit identity for the migration")
    parser.add_argument("--reason", default=DEFAULT_MIGRATION_REASON, help="audit reason")
    return parser.parse_args(argv)


async def _run(args: argparse.Namespace) -> int:
    try:
        async with db_session.async_session_maker() as session:
            results = await migrate_all_floor_documents(
                session,
                args.world,
                options=MigrationOptions(dry_run=args.dry_run, initiator=args.initiator, reason=args.reason),
            )
    finally:
        await db_session.engine.dispose()
    print(json.dumps(results, default=str, indent=2))
    return 0


def main(argv: list[str] | None = None) -> int:
    return asyncio.run(_run(_parse_args(argv)))


if __name__ == "__main__":
    raise SystemExit(main())
