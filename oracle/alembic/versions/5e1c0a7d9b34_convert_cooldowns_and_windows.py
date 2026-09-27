"""convert stored cooldowns to turns and drop stored response windows

RFC 0009 S1. A stored skill's effects follow the contract's new target
grammar:

- ``verb.<verb>.cooldown_ms`` becomes ``verb.<verb>.cooldown_turns``
  (D-COOLDOWN). A ``mul`` is a ratio and keeps its value. An ``add`` is a
  delta and converts at 700 ms to the turn, rounded up, with a nonzero delta
  landing on at least one turn in its own direction:
  ``sign(v) * max(1, ceil(abs(v) / 700))``. No stored skill can hold a ``set``
  (``clamps.allowed_range`` has rejected it for every target since v0), so
  there is no ``set`` branch.
- Every effect targeting ``verb.<verb>.window_ms`` is removed (D-WINDOW).
- A skill left with no effect is deleted, never stored with ``effects: []``
  (``Skill.effects`` has ``min_length=1``), and each deletion is logged with
  the row's own ``actor``, ``id`` and ``motif_id`` columns.

A mined motif's ``window_ms`` becomes ``window_ticks`` at the same value: one
tick is one nominal millisecond at speed 1.0 (``BASE_INTERVAL_TICKS = 700``).

The data pass is fail-closed: an operator must provide an explicit comma-separated
actor allowlist (``-x actors=a,b`` or ``COOLDOWN_MIGRATION_ACTORS``). It runs in
bounded batches, records a run identity in quarantine and structured logs, and
supports ``-x dry_run=true``/``COOLDOWN_MIGRATION_DRY_RUN`` for an audit-only pass.

The downgrade renames back, turning an ``add`` of ``n`` turns into
``n * 700`` ms. It cannot resurrect a deleted skill or a removed window
effect, and it cannot recover the millisecond value the upgrade's ``ceil``
rounded away.

Revision ID: 5e1c0a7d9b34
Revises: d91c4a70e8b2
Create Date: 2026-09-27 22:00:00.000000

"""
import json
import logging
import math
import os
from collections.abc import Mapping
from typing import Any
from uuid import uuid4

import sqlalchemy as sa
from alembic import context, op
from sqlalchemy.dialects import postgresql

# revision identifiers, used by Alembic.
revision = '5e1c0a7d9b34'
down_revision = 'd91c4a70e8b2'
branch_labels = None
depends_on = None

# Named rather than __name__: Alembic loads a version file under a module id
# derived from its filename, which is no name a caller could subscribe to.
LOGGER = logging.getLogger("isekai_oracle.migrations.cooldowns_to_turns")

MS_PER_TURN = 700
COOLDOWN_MS = ".cooldown_ms"
COOLDOWN_TURNS = ".cooldown_turns"
WINDOW_MS = ".window_ms"
ACTORS_ENV = "COOLDOWN_MIGRATION_ACTORS"
RUN_ID_ENV = "COOLDOWN_MIGRATION_RUN_ID"
BATCH_SIZE_ENV = "COOLDOWN_MIGRATION_BATCH_SIZE"
DRY_RUN_ENV = "COOLDOWN_MIGRATION_DRY_RUN"


def _is_verb_target(target: object, suffix: str) -> bool:
    return isinstance(target, str) and target.startswith("verb.") and target.endswith(suffix)


def _turns(delta_ms: float) -> int:
    if delta_ms == 0:
        return 0
    return int(math.copysign(max(1, math.ceil(abs(delta_ms) / MS_PER_TURN)), delta_ms))


def _to_turns(effect: dict[str, Any]) -> dict[str, Any]:
    converted = {**effect, "target": effect["target"].removesuffix(COOLDOWN_MS) + COOLDOWN_TURNS}
    if effect.get("op") == "add":
        converted["value"] = _turns(effect["value"])
    return converted


def _to_ms(effect: dict[str, Any]) -> dict[str, Any]:
    converted = {**effect, "target": effect["target"].removesuffix(COOLDOWN_TURNS) + COOLDOWN_MS}
    if effect.get("op") == "add":
        converted["value"] = effect["value"] * MS_PER_TURN
    return converted


def _rename_key(document: dict[str, Any], old: str, new: str) -> dict[str, Any]:
    return {(new if key == old else key): value for key, value in document.items()}


def _write_skill(connection: sa.Connection, skill_id: str, skill_json: dict[str, Any]) -> None:
    connection.execute(
        sa.text("UPDATE skills SET skill_json = CAST(:doc AS JSONB) WHERE id = :id"),
        {"doc": json.dumps(skill_json), "id": skill_id},
    )


def _ensure_quarantine_table(connection: sa.Connection) -> None:
    """Keep a complete, durable payload before deleting an empty skill row."""
    if sa.inspect(connection).has_table("skill_migration_quarantine"):
        return
    op.create_table(
        "skill_migration_quarantine",
        sa.Column("skill_id", sa.String(), nullable=False),
        sa.Column("actor", sa.String(), nullable=False),
        sa.Column("motif_id", sa.String(), nullable=False),
        sa.Column("skill_json", postgresql.JSONB(astext_type=sa.Text()), nullable=False),
        sa.Column("crossing_json", postgresql.JSONB(astext_type=sa.Text()), nullable=False),
        sa.Column("prompt_hash", sa.String(), nullable=False),
        sa.Column("granted_at", sa.DateTime(timezone=True), nullable=False),
        sa.Column("use_count", sa.Float(), nullable=False),
        sa.Column("proficiency", sa.Float(), nullable=False),
        sa.Column("dormant", sa.Boolean(), nullable=False),
        sa.Column("evolved_at", sa.DateTime(timezone=True), nullable=True),
        sa.Column("deleted_at", sa.DateTime(timezone=True), server_default=sa.text("now()"), nullable=False),
        sa.Column("migration_revision", sa.String(), nullable=False),
        sa.Column("migration_run_id", sa.String(), nullable=False),
        sa.Column("reason", sa.String(), nullable=False),
        sa.Column("id", sa.UUID(), server_default=sa.text("gen_random_uuid()"), nullable=False),
        sa.PrimaryKeyConstraint("id"),
    )


def _quarantine_skill(connection: sa.Connection, row: Mapping[str, Any], run_id: str) -> None:
    connection.execute(
        sa.text(
            "INSERT INTO skill_migration_quarantine"
            " (skill_id, actor, motif_id, skill_json, crossing_json, prompt_hash, granted_at,"
            "  use_count, proficiency, dormant, evolved_at, migration_revision, migration_run_id, reason)"
            " VALUES (:skill_id, :actor, :motif_id, CAST(:skill_json AS JSONB),"
            "  CAST(:crossing_json AS JSONB), :prompt_hash, :granted_at, :use_count,"
            "  :proficiency, :dormant, :evolved_at, :migration_revision, :migration_run_id, :reason)"
        ),
        {
            "skill_id": row["id"],
            "actor": row["actor"],
            "motif_id": row["motif_id"],
            "skill_json": json.dumps(row["skill_json"]),
            "crossing_json": json.dumps(row["crossing_json"]),
            "prompt_hash": row["prompt_hash"],
            "granted_at": row["granted_at"],
            "use_count": row["use_count"],
            "proficiency": row["proficiency"],
            "dormant": row["dormant"],
            "evolved_at": row["evolved_at"],
            "migration_revision": revision,
            "migration_run_id": run_id,
            "reason": "all_effects_removed_by_cooldown_window_migration",
        },
    )


def _has_rows(connection: sa.Connection) -> bool:
    return bool(
        connection.execute(
            sa.text(
                "SELECT EXISTS (SELECT 1 FROM skills)"
                " OR EXISTS (SELECT 1 FROM mined_motif)"
            )
        ).scalar()
    )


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
        raise ValueError("cooldown migration batch_size must be positive")
    dry_run_text = x_args.get("dry_run") or os.getenv(DRY_RUN_ENV, "false")
    dry_run = str(dry_run_text).lower() in {"1", "true", "yes"}
    return actors, run_id, batch_size, dry_run


def _dry_run_requested() -> bool:
    x_args = context.get_x_argument(as_dictionary=True)
    dry_run_text = x_args.get("dry_run") or os.getenv(DRY_RUN_ENV, "false")
    return str(dry_run_text).lower() in {"1", "true", "yes"}


def _rename_motif_windows(
    connection: sa.Connection,
    actors: tuple[str, ...],
    run_id: str,
    batch_size: int,
    dry_run: bool,
    old: str,
    new: str,
) -> int:
    renamed = 0
    last_id: Any = None
    while True:
        where = "actor = ANY(:actors) AND (document -> :old) IS NOT NULL"
        params: dict[str, Any] = {"actors": list(actors), "old": old, "batch_size": batch_size}
        if last_id is not None:
            where += " AND id > :after"
            params["after"] = last_id
        rows = connection.execute(
            sa.text(f"SELECT id, document FROM mined_motif WHERE {where} ORDER BY id LIMIT :batch_size"), params
        ).all()
        if not rows:
            break
        for row in rows:
            renamed += 1
            if not dry_run:
                connection.execute(
                    sa.text("UPDATE mined_motif SET document = CAST(:doc AS JSONB) WHERE id = :id"),
                    {"doc": json.dumps(_rename_key(row.document, old, new)), "id": row.id},
                )
        last_id = rows[-1].id
        LOGGER.info(
            "motif_migration_batch",
            extra={"migration_run_id": run_id, "batch_size": len(rows), "renamed": renamed, "dry_run": dry_run},
        )
    return renamed


def upgrade() -> None:
    connection = op.get_bind()
    _ensure_quarantine_table(connection)
    if not _has_rows(connection):
        if _dry_run_requested():
            raise RuntimeError(
                f"{revision} dry run complete; no Alembic revision was stamped. "
                "Rerun with dry_run=false to finalize."
            )
        return
    actors, run_id, batch_size, dry_run = _rollout_options()
    converted = effects_removed = skills_deleted = 0
    last_id: Any = None
    batch_number = 0
    while True:
        where = "actor = ANY(:actors)"
        params: dict[str, Any] = {"actors": list(actors), "batch_size": batch_size}
        if last_id is not None:
            where += " AND id > :after"
            params["after"] = last_id
        rows = connection.execute(
            sa.text(
                "SELECT id, actor, motif_id, skill_json, crossing_json, prompt_hash, granted_at,"
                " use_count, proficiency, dormant, evolved_at"
                f" FROM skills WHERE {where} ORDER BY id LIMIT :batch_size"
            ),
            params,
        ).all()
        if not rows:
            break
        batch_number += 1
        for row in rows:
            effects: list[dict[str, Any]] = row.skill_json.get("effects", [])
            kept: list[dict[str, Any]] = []
            touched = False
            for effect in effects:
                target = effect.get("target")
                if _is_verb_target(target, WINDOW_MS):
                    effects_removed += 1
                    touched = True
                elif _is_verb_target(target, COOLDOWN_MS):
                    kept.append(_to_turns(effect))
                    converted += 1
                    touched = True
                else:
                    kept.append(effect)
            if not touched or dry_run:
                if not kept and touched:
                    skills_deleted += 1
                continue
            if not kept:
                _quarantine_skill(connection, row._mapping, run_id)
                connection.execute(sa.text("DELETE FROM skills WHERE id = :id"), {"id": row.id})
                skills_deleted += 1
                LOGGER.warning(
                    "skill_deleted_effects_empty",
                    extra={"actor": row.actor, "skill_id": row.id, "motif_id": row.motif_id},
                )
                continue
            _write_skill(connection, row.id, {**row.skill_json, "effects": kept})
        LOGGER.info(
            "skills_migration_batch",
            extra={
                "migration_run_id": run_id,
                "batch_number": batch_number,
                "batch_size": len(rows),
                "dry_run": dry_run,
            },
        )
        last_id = rows[-1].id
    LOGGER.info(
        "skills_migration_summary",
        extra={
            "migration_run_id": run_id,
            "dry_run": dry_run,
            "converted": converted,
            "effects_removed": effects_removed,
            "skills_deleted": skills_deleted,
        },
    )
    _rename_motif_windows(connection, actors, run_id, batch_size, dry_run, "window_ms", "window_ticks")
    if dry_run:
        raise RuntimeError(
            f"{revision} dry run complete; no Alembic revision was stamped. "
            "Rerun with dry_run=false to finalize."
        )


def downgrade() -> None:
    """Rename back; quarantine preserves deleted rows, but this downgrade does not restore them."""
    connection = op.get_bind()
    if not _has_rows(connection):
        if _dry_run_requested():
            raise RuntimeError(
                f"{revision} downgrade dry run complete; no Alembic revision was stamped."
            )
        return
    actors, run_id, batch_size, dry_run = _rollout_options()
    rows = connection.execute(
        sa.text("SELECT id, skill_json FROM skills WHERE actor = ANY(:actors) ORDER BY id"),
        {"actors": list(actors)},
    ).all()
    for row in rows:
        effects: list[dict[str, Any]] = row.skill_json.get("effects", [])
        if not any(_is_verb_target(effect.get("target"), COOLDOWN_TURNS) for effect in effects):
            continue
        restored = [
            _to_ms(effect) if _is_verb_target(effect.get("target"), COOLDOWN_TURNS) else effect
            for effect in effects
        ]
        if not dry_run:
            _write_skill(connection, row.id, {**row.skill_json, "effects": restored})
    _rename_motif_windows(connection, actors, run_id, batch_size, dry_run, "window_ticks", "window_ms")
    if dry_run:
        raise RuntimeError(
            f"{revision} downgrade dry run complete; no Alembic revision was stamped."
        )
