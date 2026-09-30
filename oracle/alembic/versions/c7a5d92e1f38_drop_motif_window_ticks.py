"""drop the authored window from stored mined motifs

#442. A motif carries no evaluation window any more: each side derives it from
the pattern's own turn counts (a sequence or social gap times its steps less
one, a frequency span, a context pattern none) and trims each body's events by
that body's own turns (D-WALL). The motif grammar is closed under
``extra="forbid"``, so a stored ``mined_motif.document`` that still carries a
top-level ``window_ticks`` would fail to load after deploy:

- ``mined_motif.document``: the top-level ``window_ticks`` key is removed.
  Nothing else in the document changes.
- ``actor_event_window`` is never touched: its events already carry
  ``t_ticks``, and the engine re-trims them in turns on the next write.

The data pass is fail-closed like ``b3f1e6d20a47``'s: an operator must provide
an explicit comma-separated actor allowlist (``-x actors=a,b`` or
``MOTIF_WINDOW_MIGRATION_ACTORS``) whenever any row still needs converting. It
runs in bounded batches, logs a run identity, and supports
``-x dry_run=true``/``MOTIF_WINDOW_MIGRATION_DRY_RUN`` for an audit-only pass.

The downgrade is lossy and needs no audit table, because the value it writes
is derivable: it re-adds ``window_ticks`` as the pattern's own reach at 700
ticks a turn, never below one turn's worth --
``max(700, derived_turns * 700)``. It does not restore the authored value the
upgrade removed. Downgrading further, past ``b3f1e6d20a47``, restores that
revision's audit before-images only for rows whose document still matches its
after-image, so a row whose authored window differed from the derived one is
refused there rather than overwritten.

Revision ID: c7a5d92e1f38
Revises: b3f1e6d20a47
Create Date: 2026-09-30 12:00:00.000000

"""
import json
import logging
import os
from typing import Any
from uuid import uuid4

import sqlalchemy as sa
from alembic import context, op

# revision identifiers, used by Alembic.
revision = 'c7a5d92e1f38'
down_revision = 'b3f1e6d20a47'
branch_labels = None
depends_on = None

# Named rather than __name__: Alembic loads a version file under a module id
# derived from its filename, which is no name a caller could subscribe to.
LOGGER = logging.getLogger("isekai_oracle.migrations.motif_window_drop")

TICKS_PER_TURN = 700
WINDOW_KEY = "window_ticks"
MINED_MOTIF_TABLE = "mined_motif"
ACTORS_ENV = "MOTIF_WINDOW_MIGRATION_ACTORS"
RUN_ID_ENV = "MOTIF_WINDOW_MIGRATION_RUN_ID"
BATCH_SIZE_ENV = "MOTIF_WINDOW_MIGRATION_BATCH_SIZE"
DRY_RUN_ENV = "MOTIF_WINDOW_MIGRATION_DRY_RUN"
INITIATOR_ENV = "MOTIF_WINDOW_MIGRATION_INITIATOR"

# Which rows a direction still has to convert: an upgrade strips the key where
# it is present, a downgrade re-derives it where it is absent.
PENDING = {
    "upgrade": f"(document -> '{WINDOW_KEY}') IS NOT NULL",
    "downgrade": f"(document -> '{WINDOW_KEY}') IS NULL",
}

RolloutOptions = tuple[tuple[str, ...], str, int, bool, str]


def _derived_turns(document: dict[str, Any]) -> int:
    """The pattern's own reach in turns, as ``motifs.window.window_turns`` derives it.

    Restated rather than imported: a migration must keep meaning what it meant
    when it was written, whatever the application code later becomes.
    """
    pattern = document.get("pattern")
    if not isinstance(pattern, dict):
        return 0
    kind = document.get("kind")
    if kind in {"sequence", "social"}:
        steps = pattern.get("steps")
        gap = pattern.get("max_gap_turns")
        if isinstance(steps, list) and isinstance(gap, int):
            return gap * max(len(steps) - 1, 0)
        return 0
    if kind == "frequency":
        span = pattern.get("span_turns")
        return span if isinstance(span, int) else 0
    return 0


def _derived_window_ticks(document: dict[str, Any]) -> int:
    return max(TICKS_PER_TURN, _derived_turns(document) * TICKS_PER_TURN)


def _convert(document: dict[str, Any], direction: str) -> dict[str, Any]:
    if direction == "upgrade":
        return {key: value for key, value in document.items() if key != WINDOW_KEY}
    return {**document, WINDOW_KEY: _derived_window_ticks(document)}


def _needs_conversion(connection: sa.Connection, direction: str) -> bool:
    return bool(
        connection.execute(
            sa.text(f"SELECT EXISTS (SELECT 1 FROM {MINED_MOTIF_TABLE} WHERE {PENDING[direction]})")
        ).scalar()
    )


def _pending_actors(connection: sa.Connection, direction: str) -> set[str]:
    return {
        str(actor)
        for (actor,) in connection.execute(
            sa.text(f"SELECT DISTINCT actor FROM {MINED_MOTIF_TABLE} WHERE {PENDING[direction]}")
        ).all()
    }


def _assert_allowlist_covers_pending(connection: sa.Connection, actors: tuple[str, ...], direction: str) -> None:
    unlisted = _pending_actors(connection, direction) - set(actors)
    if unlisted:
        raise RuntimeError(
            f"{revision} refuses a partial rollout; pending rows belong to unlisted actors: "
            f"{', '.join(sorted(unlisted))}"
        )


def _dry_run_requested() -> bool:
    x_args = context.get_x_argument(as_dictionary=True)
    dry_run_text = x_args.get("dry_run") or os.getenv(DRY_RUN_ENV, "false")
    return str(dry_run_text).lower() in {"1", "true", "yes"}


def _rollout_options() -> RolloutOptions:
    x_args = context.get_x_argument(as_dictionary=True)
    actor_text = x_args.get("actors") or os.getenv(ACTORS_ENV, "")
    actors = tuple(actor.strip() for actor in actor_text.split(",") if actor.strip())
    if not actors:
        raise RuntimeError(
            f"{revision} requires an explicit actor allowlist; pass -x actors=a,b "
            f"or set {ACTORS_ENV}"
        )
    run_id = x_args.get("run_id") or os.getenv(RUN_ID_ENV) or str(uuid4())
    batch_text = x_args.get("batch_size") or os.getenv(BATCH_SIZE_ENV, "100")
    batch_size = int(batch_text)
    if batch_size < 1:
        raise ValueError("motif window migration batch_size must be positive")
    initiator = x_args.get("initiator") or os.getenv(INITIATOR_ENV, "operator")
    return actors, run_id, batch_size, _dry_run_requested(), initiator


def _convert_motifs(connection: sa.Connection, options: RolloutOptions, direction: str) -> int:
    actors, run_id, batch_size, dry_run, _ = options
    converted = 0
    last_id: Any = None
    while True:
        where = f"actor = ANY(:actors) AND {PENDING[direction]}"
        params: dict[str, Any] = {"actors": list(actors), "batch_size": batch_size}
        if last_id is not None:
            where += " AND id > :after"
            params["after"] = last_id
        rows = connection.execute(
            sa.text(
                f"SELECT id, document FROM {MINED_MOTIF_TABLE} "
                f"WHERE {where} ORDER BY id LIMIT :batch_size FOR UPDATE"
            ),
            params,
        ).all()
        if not rows:
            break
        for row in rows:
            converted += 1
            if not dry_run:
                connection.execute(
                    sa.text(f"UPDATE {MINED_MOTIF_TABLE} SET document = CAST(:doc AS JSONB) WHERE id = :id"),
                    {"doc": json.dumps(_convert(row.document, direction)), "id": row.id},
                )
        last_id = rows[-1].id
        LOGGER.info(
            "motif_window_migration_batch",
            extra={"migration_run_id": run_id, "batch_size": len(rows), "converted": converted, "dry_run": dry_run},
        )
    return converted


def _migrate(direction: str) -> None:
    connection = op.get_bind()
    if not _needs_conversion(connection, direction):
        if _dry_run_requested():
            raise RuntimeError(f"{revision} {direction} dry run complete; no Alembic revision was stamped.")
        return
    options = _rollout_options()
    actors, run_id, _, dry_run, initiator = options
    _assert_allowlist_covers_pending(connection, actors, direction)
    converted = _convert_motifs(connection, options, direction)
    if not dry_run and _needs_conversion(connection, direction):
        raise RuntimeError(f"{revision} detected pending rows after conversion; transaction aborted")
    LOGGER.info(
        "motif_window_migration_summary",
        extra={
            "migration_run_id": run_id,
            "direction": direction,
            "dry_run": dry_run,
            "motifs_converted": converted,
            "actors_allowlisted": len(actors),
            "initiator": initiator,
        },
    )
    if dry_run:
        raise RuntimeError(f"{revision} {direction} dry run complete; no Alembic revision was stamped.")


def upgrade() -> None:
    """Remove the top-level ``window_ticks`` from every stored mined motif."""
    _migrate("upgrade")


def downgrade() -> None:
    """Re-add ``window_ticks`` derived from each pattern's own turns; lossy by design."""
    _migrate("downgrade")
