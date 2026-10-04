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

The upgrade records an append-only before/after snapshot for every motif it
changes. The downgrade restores those exact before-images, refusing to
overwrite a row that was changed after the upgrade. The audit table is dropped
only after a successful downgrade.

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
from sqlalchemy.dialects import postgresql

# revision identifiers, used by Alembic.
revision = "c7a5d92e1f38"
down_revision = "b3f1e6d20a47"
branch_labels = None
depends_on = None

# Named rather than __name__: Alembic loads a version file under a module id
# derived from its filename, which is no name a caller could subscribe to.
LOGGER = logging.getLogger("isekai_oracle.migrations.motif_window_drop")

WINDOW_KEY = "window_ticks"
MINED_MOTIF_TABLE = "mined_motif"
ACTORS_ENV = "MOTIF_WINDOW_MIGRATION_ACTORS"
RUN_ID_ENV = "MOTIF_WINDOW_MIGRATION_RUN_ID"
BATCH_SIZE_ENV = "MOTIF_WINDOW_MIGRATION_BATCH_SIZE"
DRY_RUN_ENV = "MOTIF_WINDOW_MIGRATION_DRY_RUN"
INITIATOR_ENV = "MOTIF_WINDOW_MIGRATION_INITIATOR"
AUDIT_TABLE = "motif_window_migration_audit"

# Which rows an upgrade still has to convert.
PENDING = f"(document -> '{WINDOW_KEY}') IS NOT NULL"

RolloutOptions = tuple[tuple[str, ...], str, int, bool, str]


def _needs_conversion(connection: sa.Connection) -> bool:
    return bool(
        connection.execute(sa.text(f"SELECT EXISTS (SELECT 1 FROM {MINED_MOTIF_TABLE} WHERE {PENDING})")).scalar()
    )


def _pending_actors(connection: sa.Connection) -> set[str]:
    return {
        str(actor)
        for (actor,) in connection.execute(
            sa.text(f"SELECT DISTINCT actor FROM {MINED_MOTIF_TABLE} WHERE {PENDING}")
        ).all()
    }


def _create_audit_table() -> None:
    op.create_table(
        AUDIT_TABLE,
        sa.Column("id", sa.UUID(), server_default=sa.text("gen_random_uuid()"), nullable=False),
        sa.Column("migration_revision", sa.String(), nullable=False),
        sa.Column("migration_run_id", sa.String(), nullable=False),
        sa.Column("initiator", sa.String(), nullable=False),
        sa.Column("actor", sa.String(), nullable=False),
        sa.Column("row_id", sa.String(), nullable=False),
        sa.Column("direction", sa.String(), nullable=False),
        sa.Column("before_document", postgresql.JSONB(astext_type=sa.Text()), nullable=False),
        sa.Column("after_document", postgresql.JSONB(astext_type=sa.Text()), nullable=False),
        sa.Column("created_at", sa.DateTime(timezone=True), server_default=sa.text("now()"), nullable=False),
        sa.PrimaryKeyConstraint("id"),
    )


def _audit(
    connection: sa.Connection,
    *,
    options: RolloutOptions,
    actor: str,
    row_id: str,
    before: dict[str, Any],
    after: dict[str, Any],
    direction: str,
) -> None:
    _, run_id, _, _, initiator = options
    connection.execute(
        sa.text(
            f"INSERT INTO {AUDIT_TABLE} "
            "(migration_revision, migration_run_id, initiator, actor, row_id, direction, "
            "before_document, after_document) "
            "VALUES (:revision, :run_id, :initiator, :actor, :row_id, :direction, "
            "CAST(:before AS JSONB), CAST(:after AS JSONB))"
        ),
        {
            "revision": revision,
            "run_id": run_id,
            "initiator": initiator,
            "actor": actor,
            "row_id": row_id,
            "direction": direction,
            "before": json.dumps(before),
            "after": json.dumps(after),
        },
    )


def _assert_allowlist_covers_pending(connection: sa.Connection, actors: tuple[str, ...]) -> None:
    unlisted = _pending_actors(connection) - set(actors)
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
        raise RuntimeError(f"{revision} requires an explicit actor allowlist; pass -x actors=a,b or set {ACTORS_ENV}")
    run_id = x_args.get("run_id") or os.getenv(RUN_ID_ENV) or str(uuid4())
    batch_text = x_args.get("batch_size") or os.getenv(BATCH_SIZE_ENV, "100")
    batch_size = int(batch_text)
    if batch_size < 1:
        raise ValueError("motif window migration batch_size must be positive")
    initiator = x_args.get("initiator") or os.getenv(INITIATOR_ENV, "operator")
    return actors, run_id, batch_size, _dry_run_requested(), initiator


def _convert_motifs(connection: sa.Connection, options: RolloutOptions) -> int:
    actors, run_id, batch_size, dry_run, _ = options
    converted = 0
    last_id: Any = None
    while True:
        where = f"actor = ANY(:actors) AND {PENDING}"
        params: dict[str, Any] = {"actors": list(actors), "batch_size": batch_size}
        if last_id is not None:
            where += " AND id > :after"
            params["after"] = last_id
        rows = connection.execute(
            sa.text(
                f"SELECT id, actor, document FROM {MINED_MOTIF_TABLE} "
                f"WHERE {where} ORDER BY id LIMIT :batch_size FOR UPDATE"
            ),
            params,
        ).all()
        if not rows:
            break
        for row in rows:
            converted += 1
            if not dry_run:
                after = {key: value for key, value in row.document.items() if key != WINDOW_KEY}
                _audit(
                    connection,
                    options=options,
                    actor=str(row.actor),
                    row_id=str(row.id),
                    before=row.document,
                    after=after,
                    direction="upgrade",
                )
                connection.execute(
                    sa.text(f"UPDATE {MINED_MOTIF_TABLE} SET document = CAST(:doc AS JSONB) WHERE id = :id"),
                    {"doc": json.dumps(after), "id": row.id},
                )
        last_id = rows[-1].id
        LOGGER.info(
            "motif_window_migration_batch",
            extra={"migration_run_id": run_id, "batch_size": len(rows), "converted": converted, "dry_run": dry_run},
        )
    return converted


def _restore_from_audit(connection: sa.Connection, options: RolloutOptions) -> int:
    actors, _, _, dry_run, _ = options
    rows = connection.execute(
        sa.text(
            f"SELECT row_id, actor, before_document, after_document FROM {AUDIT_TABLE} "
            "WHERE migration_revision = :revision AND direction = 'upgrade' AND actor = ANY(:actors) "
            "ORDER BY created_at DESC"
        ),
        {"revision": revision, "actors": list(actors)},
    ).all()
    for row in rows:
        current = connection.execute(
            sa.text(f"SELECT document FROM {MINED_MOTIF_TABLE} WHERE id = :id FOR UPDATE"),
            {"id": row.row_id},
        ).scalar_one_or_none()
        if current is None:
            raise RuntimeError(f"{revision} downgrade refuses to restore missing row {row.row_id}")
        if current != row.after_document:
            raise RuntimeError(f"{revision} downgrade refuses to overwrite changed row {row.row_id}")
    if not dry_run:
        for row in rows:
            connection.execute(
                sa.text(f"UPDATE {MINED_MOTIF_TABLE} SET document = CAST(:doc AS JSONB) WHERE id = :id"),
                {"doc": json.dumps(row.before_document), "id": row.row_id},
            )
    return len(rows)


def _migrate_upgrade() -> None:
    connection = op.get_bind()
    if not _needs_conversion(connection):
        if _dry_run_requested():
            raise RuntimeError(f"{revision} upgrade dry run complete; no Alembic revision was stamped.")
        return
    options = _rollout_options()
    actors, run_id, _, dry_run, initiator = options
    _assert_allowlist_covers_pending(connection, actors)
    converted = _convert_motifs(connection, options)
    if not dry_run and _needs_conversion(connection):
        raise RuntimeError(f"{revision} detected pending rows after conversion; transaction aborted")
    LOGGER.info(
        "motif_window_migration_summary",
        extra={
            "migration_run_id": run_id,
            "direction": "upgrade",
            "dry_run": dry_run,
            "motifs_converted": converted,
            "actors_allowlisted": len(actors),
            "initiator": initiator,
        },
    )
    if dry_run:
        raise RuntimeError(f"{revision} upgrade dry run complete; no Alembic revision was stamped.")


def upgrade() -> None:
    """Remove the top-level ``window_ticks`` from every stored mined motif."""
    _create_audit_table()
    _migrate_upgrade()


def downgrade() -> None:
    """Restore the exact before-images captured by upgrade, then drop the audit table."""
    connection = op.get_bind()
    if not sa.inspect(connection).has_table(AUDIT_TABLE):
        raise RuntimeError(f"{revision} downgrade cannot restore without its audit table")
    has_audit = bool(connection.execute(sa.text(f"SELECT EXISTS (SELECT 1 FROM {AUDIT_TABLE})")).scalar())
    if not has_audit:
        if _dry_run_requested():
            raise RuntimeError(f"{revision} downgrade dry run complete; no Alembic revision was stamped.")
        op.drop_table(AUDIT_TABLE)
        return
    options = _rollout_options()
    actors, run_id, _, dry_run, initiator = options
    audit_actors = {
        str(actor)
        for (actor,) in connection.execute(
            sa.text(f"SELECT DISTINCT actor FROM {AUDIT_TABLE} WHERE migration_revision = :revision"),
            {"revision": revision},
        ).all()
    }
    unlisted = audit_actors - set(actors)
    if unlisted:
        raise RuntimeError(
            f"{revision} refuses a partial rollback; audit rows belong to unlisted actors: "
            f"{', '.join(sorted(unlisted))}"
        )
    restored = _restore_from_audit(connection, options)
    LOGGER.info(
        "motif_window_migration_summary",
        extra={
            "migration_run_id": run_id,
            "direction": "downgrade",
            "dry_run": dry_run,
            "motifs_converted": restored,
            "actors_allowlisted": len(actors),
            "initiator": initiator,
        },
    )
    if dry_run:
        raise RuntimeError(f"{revision} downgrade dry run complete; no Alembic revision was stamped.")
    op.drop_table(AUDIT_TABLE)
