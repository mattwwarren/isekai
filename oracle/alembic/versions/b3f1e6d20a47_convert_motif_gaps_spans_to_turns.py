"""convert stored motif gaps and spans to turns and event timestamps to ticks

RFC 0009 follow-up (#431). A motif's gap and span count the acting body's own
turns, never the clock (D-WALL), and an Event's timestamp is named for the
clock it is stamped on:

- ``mined_motif.document``: a pattern's ``max_gap_ms`` becomes
  ``max_gap_turns`` and ``span_ms`` becomes ``span_turns``, at 700 ms to the
  turn, rounded to the nearest turn, with a nonzero value landing on at least
  one: ``max(1, round(ms / 700))``. Zero stays zero -- a gap of no time at all
  is the same turn. This is the rule #431 converted the shipped motifs with.
- ``actor_event_window.events``: each stored Event's ``t_ms`` becomes
  ``t_ticks`` at the same value; B3 (#419) already stamped it from the clock.
  No ``actor_turn`` is written: nobody recorded one for those events, and
  inventing it would credit play to a turn count that never happened -- the
  same reason ``MotifEngine.add_motifs`` never backfills. Such an event reads
  as turn 0, and a window refills with stamped events within
  ``max_window_ms`` of live play.

The data pass is fail-closed like ``5e1c0a7d9b34``'s: an operator must provide
an explicit comma-separated actor allowlist (``-x actors=a,b`` or
``MOTIF_TURNS_MIGRATION_ACTORS``) whenever any row still needs converting. It
runs in bounded batches, logs a run identity, and supports
``-x dry_run=true``/``MOTIF_TURNS_MIGRATION_DRY_RUN`` for an audit-only pass.

The downgrade renames back, turning ``n`` turns into ``n * 700`` ms. It cannot
recover the millisecond value the upgrade's rounding took away.

Revision ID: b3f1e6d20a47
Revises: 8cc7bcec5e3f
Create Date: 2026-09-28 20:00:00.000000

"""
import json
import logging
import os
from collections.abc import Callable
from typing import Any
from uuid import uuid4

import sqlalchemy as sa
from alembic import context, op

# revision identifiers, used by Alembic.
revision = 'b3f1e6d20a47'
down_revision = '8cc7bcec5e3f'
branch_labels = None
depends_on = None

# Named rather than __name__: Alembic loads a version file under a module id
# derived from its filename, which is no name a caller could subscribe to.
LOGGER = logging.getLogger("isekai_oracle.migrations.motif_gaps_to_turns")

MS_PER_TURN = 700
PATTERN_KEYS = (("max_gap_ms", "max_gap_turns"), ("span_ms", "span_turns"))
ACTORS_ENV = "MOTIF_TURNS_MIGRATION_ACTORS"
RUN_ID_ENV = "MOTIF_TURNS_MIGRATION_RUN_ID"
BATCH_SIZE_ENV = "MOTIF_TURNS_MIGRATION_BATCH_SIZE"
DRY_RUN_ENV = "MOTIF_TURNS_MIGRATION_DRY_RUN"


def _to_turns(ms: int) -> int:
    return 0 if ms == 0 else max(1, round(ms / MS_PER_TURN))


def _to_ms(turns: int) -> int:
    return turns * MS_PER_TURN


def _convert_pattern(
    pattern: dict[str, Any], renames: list[tuple[str, str]], convert: Callable[[int], int]
) -> dict[str, Any] | None:
    """The pattern with every ``old`` key renamed to ``new`` and its value converted, or None if none was there."""
    if not any(old in pattern for old, _ in renames):
        return None
    converted: dict[str, Any] = {}
    for key, value in pattern.items():
        renamed = next((new for old, new in renames if old == key), None)
        if renamed is None:
            converted[key] = value
        else:
            converted[renamed] = convert(value)
    return converted


def _rename_event_key(events: list[dict[str, Any]], old: str, new: str) -> list[dict[str, Any]] | None:
    if not any(old in event for event in events):
        return None
    return [{(new if key == old else key): value for key, value in event.items()} for event in events]


def _needs_motifs(connection: sa.Connection, keys: list[str]) -> bool:
    return bool(
        connection.execute(
            sa.text("SELECT EXISTS (SELECT 1 FROM mined_motif WHERE jsonb_exists_any(document -> 'pattern', :keys))"),
            {"keys": keys},
        ).scalar()
    )


def _needs_windows(connection: sa.Connection, key: str) -> bool:
    return bool(
        connection.execute(
            sa.text(
                "SELECT EXISTS (SELECT 1 FROM actor_event_window, jsonb_array_elements(events) AS event"
                " WHERE jsonb_exists(event, :key))"
            ),
            {"key": key},
        ).scalar()
    )


def _dry_run_requested() -> bool:
    x_args = context.get_x_argument(as_dictionary=True)
    dry_run_text = x_args.get("dry_run") or os.getenv(DRY_RUN_ENV, "false")
    return str(dry_run_text).lower() in {"1", "true", "yes"}


def _rollout_options() -> tuple[tuple[str, ...], str, int, bool]:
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
        raise ValueError("motif turns migration batch_size must be positive")
    return actors, run_id, batch_size, _dry_run_requested()


def _convert_motifs(
    connection: sa.Connection,
    options: tuple[tuple[str, ...], str, int, bool],
    renames: list[tuple[str, str]],
    convert: Callable[[int], int],
) -> int:
    actors, run_id, batch_size, dry_run = options
    converted = 0
    last_id: Any = None
    while True:
        where = "actor = ANY(:actors) AND jsonb_exists_any(document -> 'pattern', :keys)"
        params: dict[str, Any] = {
            "actors": list(actors),
            "keys": [old for old, _ in renames],
            "batch_size": batch_size,
        }
        if last_id is not None:
            where += " AND id > :after"
            params["after"] = last_id
        rows = connection.execute(
            sa.text(f"SELECT id, document FROM mined_motif WHERE {where} ORDER BY id LIMIT :batch_size"), params
        ).all()
        if not rows:
            break
        for row in rows:
            pattern = _convert_pattern(row.document["pattern"], renames, convert)
            if pattern is None:
                continue
            converted += 1
            if not dry_run:
                connection.execute(
                    sa.text("UPDATE mined_motif SET document = CAST(:doc AS JSONB) WHERE id = :id"),
                    {"doc": json.dumps({**row.document, "pattern": pattern}), "id": row.id},
                )
        last_id = rows[-1].id
        LOGGER.info(
            "motif_turns_migration_batch",
            extra={"migration_run_id": run_id, "batch_size": len(rows), "converted": converted, "dry_run": dry_run},
        )
    return converted


def _rename_windows(
    connection: sa.Connection, options: tuple[tuple[str, ...], str, int, bool], old: str, new: str
) -> int:
    actors, run_id, batch_size, dry_run = options
    renamed = 0
    last_actor: str | None = None
    while True:
        where = (
            "actor = ANY(:actors) AND EXISTS"
            " (SELECT 1 FROM jsonb_array_elements(events) AS event WHERE jsonb_exists(event, :old))"
        )
        params: dict[str, Any] = {"actors": list(actors), "old": old, "batch_size": batch_size}
        if last_actor is not None:
            where += " AND actor > :after"
            params["after"] = last_actor
        rows = connection.execute(
            sa.text(f"SELECT actor, events FROM actor_event_window WHERE {where} ORDER BY actor LIMIT :batch_size"),
            params,
        ).all()
        if not rows:
            break
        for row in rows:
            events = _rename_event_key(row.events, old, new)
            if events is None:
                continue
            renamed += 1
            if not dry_run:
                connection.execute(
                    sa.text("UPDATE actor_event_window SET events = CAST(:events AS JSONB) WHERE actor = :actor"),
                    {"events": json.dumps(events), "actor": row.actor},
                )
        last_actor = rows[-1].actor
        LOGGER.info(
            "window_turns_migration_batch",
            extra={"migration_run_id": run_id, "batch_size": len(rows), "renamed": renamed, "dry_run": dry_run},
        )
    return renamed


def _migrate(direction: str, renames: list[tuple[str, str]], convert: Callable[[int], int], event_keys: tuple[str, str]) -> None:
    connection = op.get_bind()
    old_event_key, new_event_key = event_keys
    pending = _needs_motifs(connection, [old for old, _ in renames]) or _needs_windows(connection, old_event_key)
    if not pending:
        if _dry_run_requested():
            raise RuntimeError(f"{revision} {direction} dry run complete; no Alembic revision was stamped.")
        return
    options = _rollout_options()
    run_id, dry_run = options[1], options[3]
    motifs_converted = _convert_motifs(connection, options, renames, convert)
    windows_renamed = _rename_windows(connection, options, old_event_key, new_event_key)
    LOGGER.info(
        "motif_turns_migration_summary",
        extra={
            "migration_run_id": run_id,
            "direction": direction,
            "dry_run": dry_run,
            "motifs_converted": motifs_converted,
            "windows_renamed": windows_renamed,
        },
    )
    if dry_run:
        raise RuntimeError(f"{revision} {direction} dry run complete; no Alembic revision was stamped.")


def upgrade() -> None:
    _migrate("upgrade", list(PATTERN_KEYS), _to_turns, ("t_ms", "t_ticks"))


def downgrade() -> None:
    """Rename back at 700 ms to the turn; the rounding the upgrade did is not recoverable."""
    _migrate("downgrade", [(new, old) for old, new in PATTERN_KEYS], _to_ms, ("t_ticks", "t_ms"))
