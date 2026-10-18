"""convert stored effect durations and chain windows to turns

RFC 0012 A6 (#686; RFC 0012 proposal D-TICKS, not yet in ARCHITECTURE.md). An
effect's time is counted in the acting body's own turns:

- A simple effect's integer ``duration`` (milliseconds) becomes
  ``{"turns": n}``, ``n = max(1, ceil(ms / 700))``, the rule D-COOLDOWN used,
  capped at the contract's 100. A stored ``duration: 0`` becomes
  ``{"turns": 1}``, so it stays timed. ``"instant"``, ``"while"`` and an object
  already in the turn form are left alone.
- A chain's ``window_ms`` becomes ``window_turns`` by the same rule, in the
  key's own place. No cap: the old clamp bounded it to 100..1500 ms, 1..3 turns.

Two stores hold skill documents: ``skills.skill_json`` and the ``skill`` key of
an ``offered`` ``invention_job.response_json`` (re-validated when an offer is
collected and when a candidate is granted). An offered job's ``raw`` and
``document`` keys are provenance, never read back into a skill, and stay byte
identical. Other job statuses are history and are not read again, and
``generation_job``, ``mining_job``, ``taunt_job`` and ``backfill_job`` hold no
skill documents.

A time value that is present but no millisecond count (a bool, a float, a
negative number, null, a string other than ``instant`` or ``while``) is
unconvertible. A stored skill drops that effect; a skill left with none is
quarantined in ``skill_migration_quarantine`` and deleted. An offered candidate
is never partly edited: one unconvertible effect leaves its document as it was
and marks the job ``failed``, so the collection of the offer's other candidates
does not raise on it. A missing key, a non-list ``effects`` or a non-object
element is left untouched; it fails the same contract check it already failed.

One transaction (``alembic/env.py``), idempotent by shape: a converted document
carries no ``window_ms`` and no integer ``duration``, so a second pass writes
nothing. Batches, a run id and a dry run follow ``5e1c0a7d9b34``: ``-x
run_id|batch_size|dry_run`` or ``EFFECT_TURNS_MIGRATION_RUN_ID``,
``EFFECT_TURNS_MIGRATION_BATCH_SIZE``, ``EFFECT_TURNS_MIGRATION_DRY_RUN``. A dry
run counts and logs, writes nothing, and raises at the end, so no revision is
stamped. ``-x dry_run=true`` is read by every pending data migration that reads
the name, so run a dry run when only this revision is pending.

The downgrade cannot be undone: the milliseconds were rounded away and a
quarantined skill is not resurrected. It raises while any stored skill or
offered candidate carries the turn form, and is a no-op otherwise, so a
database with nothing to strand steps down through it.

Revision ID: a6d3f9c1b724
Revises: e5c9a2d71f48
Create Date: 2026-10-18 12:00:00.000000

"""

import json
import logging
import os
from collections.abc import Iterator, Mapping, Sequence
from dataclasses import dataclass
from typing import Any
from uuid import uuid4

import sqlalchemy as sa
from alembic import context, op

# revision identifiers, used by Alembic.
revision = "a6d3f9c1b724"
down_revision = "e5c9a2d71f48"
branch_labels: str | Sequence[str] | None = None
depends_on: str | Sequence[str] | None = None

# Named rather than __name__: Alembic loads a version file under a module id
# derived from its filename, which is no name a caller could subscribe to.
LOGGER = logging.getLogger("isekai_oracle.migrations.effect_time_to_turns")

MS_PER_TURN = 700
DURATION_TURNS_MAX = 100
UNTIMED_DURATIONS = frozenset({"instant", "while"})
OFFERED_STATUS = "offered"
FAILED_STATUS = "failed"
RUN_ID_ENV = "EFFECT_TURNS_MIGRATION_RUN_ID"
BATCH_SIZE_ENV = "EFFECT_TURNS_MIGRATION_BATCH_SIZE"
DRY_RUN_ENV = "EFFECT_TURNS_MIGRATION_DRY_RUN"
QUARANTINE_REASON = "all_effects_unconvertible_by_effect_turns_migration"
OFFER_FAILED_ERROR = "offer_unconvertible_by_effect_turns_migration"
TURN_FORM = "$.effects[*] ? (exists(@.window_turns) || exists(@.duration.turns))"
OFFER_TURN_FORM = "$.skill.effects[*] ? (exists(@.window_turns) || exists(@.duration.turns))"

UNCHANGED = "unchanged"
WINDOW = "window"
DURATION = "duration"
UNCONVERTIBLE = "unconvertible"


@dataclass
class _Counts:
    converted: int = 0
    chain_windows_converted: int = 0
    durations_converted: int = 0
    durations_capped: int = 0
    effects_removed: int = 0
    skills_deleted: int = 0
    offers_converted: int = 0
    offers_unconvertible: int = 0


def _is_ms(value: object) -> bool:
    return isinstance(value, int) and not isinstance(value, bool) and value >= 0


def _ms_to_turns(ms: int) -> int:
    return max(1, (ms + MS_PER_TURN - 1) // MS_PER_TURN)


def _convert_effect(effect: object) -> tuple[str, object, bool]:
    """``(what changed, the effect after, whether a duration was capped)`` for one stored effect."""
    if not isinstance(effect, dict):
        return UNCHANGED, effect, False
    if effect.get("form") == "chain":
        if "window_ms" not in effect:
            return UNCHANGED, effect, False
        window = effect["window_ms"]
        if not _is_ms(window):
            return UNCONVERTIBLE, effect, False
        converted = {
            ("window_turns" if key == "window_ms" else key): (_ms_to_turns(window) if key == "window_ms" else value)
            for key, value in effect.items()
        }
        return WINDOW, converted, False
    if "form" in effect or "duration" not in effect:
        return UNCHANGED, effect, False
    duration = effect["duration"]
    if (isinstance(duration, str) and duration in UNTIMED_DURATIONS) or isinstance(duration, dict):
        return UNCHANGED, effect, False
    if not _is_ms(duration):
        return UNCONVERTIBLE, effect, False
    turns = _ms_to_turns(duration)
    return DURATION, {**effect, "duration": {"turns": min(DURATION_TURNS_MAX, turns)}}, turns > DURATION_TURNS_MAX


def _convert_effects(effects: list[object], counts: _Counts) -> tuple[list[object], list[object], bool]:
    """``(kept, unconvertible, touched)`` for one document's effects, counting each converted effect."""
    kept: list[object] = []
    unconvertible: list[object] = []
    touched = False
    for effect in effects:
        change, after, capped = _convert_effect(effect)
        if change == UNCONVERTIBLE:
            unconvertible.append(effect)
            touched = True
            continue
        kept.append(after)
        if change == UNCHANGED:
            continue
        touched = True
        counts.converted += 1
        if change == WINDOW:
            counts.chain_windows_converted += 1
        else:
            counts.durations_converted += 1
            counts.durations_capped += int(capped)
    return kept, unconvertible, touched


def _quarantine_skill(connection: sa.Connection, row: Mapping[str, Any], run_id: str) -> None:
    """The complete row, kept durably before the skill is deleted (the table ``5e1c0a7d9b34`` created)."""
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
            "reason": QUARANTINE_REASON,
        },
    )


def _rollout_options() -> tuple[str, int, bool]:
    x_args = context.get_x_argument(as_dictionary=True)
    run_id = x_args.get("run_id") or os.getenv(RUN_ID_ENV) or str(uuid4())
    batch_text = x_args.get("batch_size") or os.getenv(BATCH_SIZE_ENV, "100")
    batch_size = int(batch_text)
    if batch_size < 1:
        raise ValueError("effect turns migration batch_size must be positive")
    dry_run_text = x_args.get("dry_run") or os.getenv(DRY_RUN_ENV, "false")
    dry_run = str(dry_run_text).lower() in {"1", "true", "yes"}
    return run_id, batch_size, dry_run


def _batches(
    connection: sa.Connection,
    select: str,
    batch_size: int,
    parameters: Mapping[str, Any] | None = None,
) -> Iterator[Sequence[sa.Row[Any]]]:
    """Keyset pages of ``select`` (which ends in a ``WHERE`` clause) ordered by ``id``."""
    last_id: Any = None
    while True:
        params: dict[str, Any] = {**(parameters or {}), "batch_size": batch_size}
        clause = ""
        if last_id is not None:
            clause = " AND id > :after"
            params["after"] = last_id
        rows = connection.execute(sa.text(f"{select}{clause} ORDER BY id LIMIT :batch_size"), params).all()
        if not rows:
            return
        yield rows
        last_id = rows[-1].id


def _log_batch(event: str, run_id: str, batch_number: int, rows: Sequence[sa.Row[Any]], dry_run: bool) -> None:
    LOGGER.info(
        event,
        extra={
            "migration_run_id": run_id,
            "batch_number": batch_number,
            "batch_size": len(rows),
            "dry_run": dry_run,
        },
    )


def _convert_skills(connection: sa.Connection, run_id: str, batch_size: int, dry_run: bool, counts: _Counts) -> None:
    select = (
        "SELECT id, actor, motif_id, skill_json, crossing_json, prompt_hash, granted_at,"
        " use_count, proficiency, dormant, evolved_at FROM skills WHERE TRUE"
    )
    for batch_number, rows in enumerate(_batches(connection, select, batch_size), start=1):
        for row in rows:
            effects = row.skill_json.get("effects") if isinstance(row.skill_json, dict) else None
            if not isinstance(effects, list):
                continue
            kept, unconvertible, touched = _convert_effects(effects, counts)
            if not touched:
                continue
            counts.effects_removed += len(unconvertible)
            if not kept:
                counts.skills_deleted += 1
                if not dry_run:
                    _quarantine_skill(connection, row._mapping, run_id)
                    connection.execute(sa.text("DELETE FROM skills WHERE id = :id"), {"id": row.id})
                LOGGER.warning(
                    "skill_deleted_effects_empty",
                    extra={"actor": row.actor, "skill_id": row.id, "motif_id": row.motif_id},
                )
                continue
            if not dry_run:
                connection.execute(
                    sa.text("UPDATE skills SET skill_json = CAST(:doc AS JSONB) WHERE id = :id"),
                    {"doc": json.dumps({**row.skill_json, "effects": kept}), "id": row.id},
                )
        _log_batch("skills_migration_batch", run_id, batch_number, rows, dry_run)


def _convert_offers(connection: sa.Connection, run_id: str, batch_size: int, dry_run: bool, counts: _Counts) -> None:
    select = "SELECT id, actor, motif_id, response_json FROM invention_job WHERE status = :offered_status"
    for batch_number, rows in enumerate(
        _batches(connection, select, batch_size, {"offered_status": OFFERED_STATUS}), start=1
    ):
        for row in rows:
            skill = row.response_json.get("skill") if isinstance(row.response_json, dict) else None
            effects = skill.get("effects") if isinstance(skill, dict) else None
            if not isinstance(effects, list):
                continue
            scratch = _Counts()
            kept, unconvertible, touched = _convert_effects(effects, scratch)
            if not touched:
                continue
            if unconvertible:
                counts.offers_unconvertible += 1
                LOGGER.warning(
                    "offer_unconvertible",
                    extra={
                        "job_id": str(row.id),
                        "actor": row.actor,
                        "motif_id": row.motif_id,
                        "migration_run_id": run_id,
                    },
                )
                if not dry_run:
                    connection.execute(
                        sa.text(
                            "UPDATE invention_job SET status = :failed_status, error = :error, updated_at = now()"
                            " WHERE id = :id"
                        ),
                        {"error": OFFER_FAILED_ERROR, "failed_status": FAILED_STATUS, "id": row.id},
                    )
                continue
            counts.offers_converted += 1
            counts.converted += scratch.converted
            counts.chain_windows_converted += scratch.chain_windows_converted
            counts.durations_converted += scratch.durations_converted
            counts.durations_capped += scratch.durations_capped
            if not dry_run:
                connection.execute(
                    sa.text(
                        "UPDATE invention_job SET response_json = jsonb_set(response_json, '{skill}',"
                        " CAST(:skill AS JSONB)), updated_at = now() WHERE id = :id"
                    ),
                    {"skill": json.dumps({**skill, "effects": kept}), "id": row.id},
                )
        _log_batch("offers_migration_batch", run_id, batch_number, rows, dry_run)


def _acquire_maintenance_lock(connection: sa.Connection) -> None:
    """Drain grant transactions before converting either side of the grant pair.

    The live grant path writes ``invention_job`` before inserting ``skills``.
    Taking both table locks in that order waits for an in-flight grant, then
    blocks new grants while this migration updates the tables in its own order.
    """
    connection.execute(sa.text("LOCK TABLE invention_job IN ACCESS EXCLUSIVE MODE"))
    connection.execute(sa.text("LOCK TABLE skills IN ACCESS EXCLUSIVE MODE"))


def upgrade() -> None:
    connection = op.get_bind()
    _acquire_maintenance_lock(connection)
    run_id, batch_size, dry_run = _rollout_options()
    counts = _Counts()
    _convert_skills(connection, run_id, batch_size, dry_run, counts)
    _convert_offers(connection, run_id, batch_size, dry_run, counts)
    LOGGER.info(
        "skills_migration_summary",
        extra={
            "migration_run_id": run_id,
            "dry_run": dry_run,
            "converted": counts.converted,
            "chain_windows_converted": counts.chain_windows_converted,
            "durations_converted": counts.durations_converted,
            "durations_capped": counts.durations_capped,
            "effects_removed": counts.effects_removed,
            "skills_deleted": counts.skills_deleted,
            "offers_converted": counts.offers_converted,
            "offers_unconvertible": counts.offers_unconvertible,
        },
    )
    if dry_run:
        raise RuntimeError(
            f"{revision} dry run complete; no Alembic revision was stamped. Rerun with dry_run=false to finalize."
        )


def downgrade() -> None:
    """Refuse while anything carries the turn form; with nothing to strand, step down as a no-op."""
    connection = op.get_bind()
    skills, offers = connection.execute(
        sa.text(
            "SELECT"
            " (SELECT count(*) FROM skills WHERE jsonb_path_exists(skill_json, CAST(:turn_form AS jsonpath))),"
            " (SELECT count(*) FROM invention_job WHERE status = :offered_status"
            "  AND jsonb_path_exists(response_json, CAST(:offer_turn_form AS jsonpath)))"
        ),
        {"turn_form": TURN_FORM, "offer_turn_form": OFFER_TURN_FORM, "offered_status": OFFERED_STATUS},
    ).one()
    if skills or offers:
        raise RuntimeError(
            f"{revision} is irreversible: {skills} stored skill(s) and {offers} offered candidate(s) carry"
            " window_turns or duration.turns, and the milliseconds they were converted from were rounded away"
        )
