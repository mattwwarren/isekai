import importlib.util
import json
import logging
from collections.abc import Sequence
from pathlib import Path
from types import ModuleType
from typing import Any, ClassVar
from uuid import UUID, uuid4

import pytest
import sqlalchemy as sa
from alembic.runtime.migration import MigrationContext as AlembicMigrationContext
from pydantic import ValidationError
from pytest_alembic.runner import MigrationContext
from sqlalchemy import Connection, Engine
from sqlalchemy.dialects.postgresql import JSONB
from sqlalchemy.engine.interfaces import ReflectedColumn

from isekai_oracle.contract.common import LeafCondition
from isekai_oracle.contract.effect import AuraEffect, SimpleEffect
from isekai_oracle.contract.motif import ContextMotif
from isekai_oracle.contract.skill import Skill
from isekai_oracle.models.actor_progress import ActorProgress
from isekai_oracle.motifs.compiler import MotifCompileError, compile_motif
from isekai_oracle.tests.helpers.effects import SKILL_DEFAULTS
from isekai_oracle.tests.helpers.logs import (
    capture_logs,
    logged_extra_fields,
    logged_list,
    logged_named,
    logged_number,
    logged_text,
)

# Constants for migration testing
FIRST_DIRECTIVE_INDEX = 0
BASE_MIGRATION = "base"

MODEL_CALL_KIND_REVISION = "e8b4c1f70d92"
"""The revision that adds ``model_call.kind`` and derives it for rows that predate it."""

MODEL_CALL_KIND_PREDECESSOR = "a7c3e91d5f28"
"""Its ``down_revision``: the last schema a row could be written under without a ``kind``."""

COOLDOWN_TURNS_REVISION = "5e1c0a7d9b34"
"""The revision that moves stored cooldowns to turns and drops stored response windows."""

COOLDOWN_TURNS_PREDECESSOR = "d91c4a70e8b2"
"""Its ``down_revision``: the last schema whose stored skills may still carry ``cooldown_ms``/``window_ms``."""

COOLDOWN_TURNS_LOGGER = "isekai_oracle.migrations.cooldowns_to_turns"

MOTIF_TURNS_REVISION = "b3f1e6d20a47"
"""The revision that moves stored motif gaps and spans to turns and event timestamps to ticks."""

MOTIF_TURNS_PREDECESSOR = "8cc7bcec5e3f"
"""Its ``down_revision``: the last schema whose stored motifs and windows may still say milliseconds."""

MOTIF_TURNS_LOGGER = "isekai_oracle.migrations.motif_gaps_to_turns"
MOTIF_TURNS_ACTORS_ENV = "MOTIF_TURNS_MIGRATION_ACTORS"

WINDOW_DROP_REVISION = "c7a5d92e1f38"
"""The revision that drops the authored ``window_ticks`` from stored mined motifs (#442)."""

WINDOW_DROP_PREDECESSOR = MOTIF_TURNS_REVISION
"""Its ``down_revision``: the last schema whose stored motifs carry an authored window."""

WINDOW_DROP_LOGGER = "isekai_oracle.migrations.motif_window_drop"
WINDOW_DROP_ACTORS_ENV = "MOTIF_WINDOW_MIGRATION_ACTORS"
WINDOW_DROP_RUN_ID_ENV = "MOTIF_WINDOW_MIGRATION_RUN_ID"
WINDOW_DROP_BATCH_SIZE_ENV = "MOTIF_WINDOW_MIGRATION_BATCH_SIZE"
WINDOW_DROP_DRY_RUN_ENV = "MOTIF_WINDOW_MIGRATION_DRY_RUN"

PENDING_DECAY_DROP_REVISION = "d4e8b2a1c6f3"
"""The revision that drops ``actor_progress.pending_decay``, unread since RFC 0007 A2 (#340)."""

PENDING_DECAY_DROP_PREDECESSOR = WINDOW_DROP_REVISION
"""Its ``down_revision``: the last schema that still carries the column."""

PENDING_DECAY_COLUMN = "pending_decay"

RUN_TABLE_REVISION = "f17aa916b7e2"
"""The revision that adds the ``run`` table (RFC 0010 S2, #527)."""

RUN_TABLE_PREDECESSOR = PENDING_DECAY_DROP_REVISION
"""Its ``down_revision``: the last schema with no run in it."""

RUN_TABLE = "run"
RUN_OPEN_INDEX = "ix_run_world_open"
RUN_COLUMNS = {"run_id", "world", "actors", "started_at", "ended_at", "reason", "deepest_floor", "record"}
RUN_TRANSITION_TABLE = "run_transition"
RUN_TRANSITION_COLUMNS = {
    "id",
    "world",
    "run_id",
    "triggering_run_id",
    "source_frame",
    "prior_reason",
    "new_reason",
    "actor_match_basis",
    "occurred_at",
}
RUN_REASON_WIDTH = len("abandoned")

WORLD_ROTATION_REVISION = "a4d09e6b51c7"
"""The revision that adds ``world_record`` and keys ``floor_record`` on its rotation (RFC 0010 A1, #529)."""

WORLD_ROTATION_PREDECESSOR = RUN_TABLE_REVISION
"""Its ``down_revision``: the last schema whose floors have no rotation."""

WORLD_RECORD_TABLE = "world_record"
WORLD_RECORD_COLUMNS = {"world", "rotation", "turning", "account"}
FLOOR_RECORD_OLD_UNIQUE = "uq_floor_record_world_floor"
FLOOR_RECORD_NEW_UNIQUE = "uq_floor_record_world_rotation_floor"

BODY_TABLE_REVISION = "c6b8e1a29f47"
"""The revision that adds the ``body`` table (RFC 0011 A1, #545)."""

BODY_TABLE_PREDECESSOR = WORLD_ROTATION_REVISION
"""Its ``down_revision``: the last schema with no body in it."""

BODY_TABLE = "body"
BODY_COLUMNS = {"actor", "ordinal", "slots", "started_at", "ended_at", "bested_bravest_at"}
BODY_OPEN_INDEX = "uq_body_actor_open"
BODY_CHECKS = {"ck_body_ordinal_non_negative", "ck_body_slots_at_least_one"}

GENERATION_JOB_REVISION = "e3a7b95d1c60"
"""The revision that adds the shared ``generation_job`` table and its ``model_call`` FK (RFC 0010 S3, #528)."""

GENERATION_JOB_PREDECESSOR = "c6b8e1a29f47"
"""Its ``down_revision``: the last schema with no generation job in it."""

GENERATION_JOB_TABLE = "generation_job"
GENERATION_JOB_COLUMNS = {
    "id",
    "created_at",
    "updated_at",
    "kind",
    "world",
    "rotation",
    "floor",
    "subject",
    "status",
    "attempts",
    "prompt_hash",
    "response_json",
    "error",
    "text",
}
GENERATION_JOB_UNIQUE = "uq_generation_job_world_rotation_kind_subject"
GENERATION_JOB_INDEXES = {"ix_generation_job_created_at", "ix_generation_job_status", "ix_generation_job_world"}
GENERATION_JOB_KIND_WIDTH = 32
"""Sized for every kind A3, A4 and A5 will add, so none of them needs a widening migration."""

MODEL_CALL_CHECK = "ck_model_call_exactly_one_job_ref"

WORLD_MOVES_REVISION = "b7d2e4f19a83"
"""The revision that adds ``world_record.moves``, the rotation grammar's stored moves (RFC 0010 A5, #533)."""

WORLD_MOVES_PREDECESSOR = GENERATION_JOB_REVISION
"""Its ``down_revision``: the last schema whose world row holds no moves."""

ACTIVITY_LOG_INDEX_REVISION = "e5c9a2d71f48"
"""The revision that adds ``ix_activity_log_world_rotation``, the index ``turn.previous_run`` reads (#596).

A partial expression index; its upgrade has no data step.
"""

ACTIVITY_LOG_INDEX_PREDECESSOR = WORLD_MOVES_REVISION
"""Its ``down_revision``: the last schema with no such index."""

ACTIVITY_LOG_WORLD_ROTATION_INDEX = "ix_activity_log_world_rotation"
ACTIVITY_LOG_CREATED_AT_INDEX = "ix_activity_log_created_at"

EFFECT_TURNS_REVISION = "a6d3f9c1b724"
"""The revision that converts stored effect durations and chain windows to turns (RFC 0012 A6, #686)."""

EFFECT_TURNS_PREDECESSOR = ACTIVITY_LOG_INDEX_REVISION
"""Its ``down_revision``: the last schema whose stored skills may still count milliseconds."""

EFFECT_TURNS_LOGGER = "isekai_oracle.migrations.effect_time_to_turns"
EFFECT_TURNS_RUN_ID_ENV = "EFFECT_TURNS_MIGRATION_RUN_ID"
EFFECT_TURNS_BATCH_SIZE_ENV = "EFFECT_TURNS_MIGRATION_BATCH_SIZE"
EFFECT_TURNS_DRY_RUN_ENV = "EFFECT_TURNS_MIGRATION_DRY_RUN"

HP_PCT_REVISION = "d8a2f4c6b150"
"""The revision that converts stored fractional and negative ``hp_pct`` thresholds (D-PCT, RFC 0013 S3, #795)."""

SKILL_PAIR_REVISION = "a3f7d1c8e502"
CROSSING_BANK_REVISION = "c1b4a7e92d30"
"""The ``crossing_bank`` table (RFC 0017 A1), the skill XP column's parent."""
SKILL_XP_REVISION = "e4a9c2f81b36"
"""``run.skill_xp``, each body's skill XP in its open run (RFC 0017 A2), the stack migration's parent."""
CROSSING_BANK_TABLE = "crossing_bank"
STACK_REVISION = "028b834324f9"
"""``invention_job.stack_code``, ``stack_delta``, ``stack_size`` and ``stack_unmodeled`` (RFC 0016 A1).
The placed layer's parent."""
PLACED_ATTRIBUTE_REVISION = "d7a2f5c1e946"
"""The ``placed_attribute`` table (RFC 0017 A3), the lost column's parent."""
WORLD_LOST_REVISION = "e9c4a7b2d815"
"""``world_record.lost``, the lost persona's descriptor (RFC 0019 A2), the consumed columns' parent."""
WORLD_LOST_PREDECESSOR = PLACED_ATTRIBUTE_REVISION
"""Its ``down_revision``: the last schema with no lost descriptor."""
RITE_CONSUMED_REVISION = "c5e7a1d93b40"
"""``invention_job.consumed_by_offer``, ``consumed_at`` and ``consumed_reason`` (RFC 0017 A5)."""
DOMINANCE_HISTORY_INDEX_REVISION = "842c3a91f7d0"
"""The partial index for the dominant-skip query (#930)."""
RITE_CONSUMED_COLUMNS = {"consumed_by_offer", "consumed_at", "consumed_reason"}
PLACED_ATTRIBUTE_TABLE = "placed_attribute"
PLACED_ATTRIBUTE_CHECKS = {
    "ck_placed_attribute_body_ordinal_non_negative",
    "ck_placed_attribute_points_non_negative",
    "ck_placed_attribute_life_spent_non_negative",
    "ck_placed_attribute_life_ordinal_non_negative",
}
ACTOR_PROGRESS_REVISION = "aeae010093b6"
"""The actor-progress mana snapshot migration (``actor_progress.last_mana_pct``), the skill-pair head's parent."""

HP_PCT_PREDECESSOR = EFFECT_TURNS_REVISION
"""Its ``down_revision``: the last schema whose stored conditions may hold a fraction where a percent belongs."""

HP_PCT_LOGGER = "isekai_oracle.migrations.hp_pct_percent_thresholds"
HP_PCT_RUN_ID_ENV = "HP_PCT_MIGRATION_RUN_ID"
HP_PCT_BATCH_SIZE_ENV = "HP_PCT_MIGRATION_BATCH_SIZE"
HP_PCT_DRY_RUN_ENV = "HP_PCT_MIGRATION_DRY_RUN"
HP_PCT_MIGRATION_FILE = (
    Path(__file__).parents[3] / "alembic" / "versions" / "d8a2f4c6b150_convert_fractional_hp_pct_thresholds.py"
)


def test_upgrade(alembic_runner: MigrationContext) -> None:
    for head in alembic_runner.heads:
        alembic_runner.migrate_up_to(head)


def test_downgrade(alembic_runner: MigrationContext) -> None:
    for head in alembic_runner.heads:
        alembic_runner.migrate_up_to(head)
        alembic_runner.migrate_down_to(BASE_MIGRATION)
        alembic_runner.migrate_up_to(head)


def test_model_definitions_match_ddl(alembic_runner: MigrationContext) -> None:
    for head in alembic_runner.heads:
        alembic_runner.migrate_up_to(head)
    has_changes = False

    def check_revision(
        _context: AlembicMigrationContext,
        _revision: str,
        directives: Sequence[object],
    ) -> None:
        nonlocal has_changes
        script = directives[FIRST_DIRECTIVE_INDEX]
        has_changes = not script.upgrade_ops.is_empty()  # type: ignore[attr-defined]

    alembic_config = alembic_runner.config.alembic_config
    assert alembic_config is not None
    alembic_config.attributes["process_revision_directives"] = check_revision
    alembic_runner.generate_revision(autogenerate=True)  # type: ignore[no-untyped-call]  # pytest_alembic's generate_revision has no upstream type annotations
    assert not has_changes, "Schema drift detected. Generate a new Alembic migration."


def _seed_pre_kind_rows(alembic_engine: Engine) -> dict[str, str]:
    """Three historical ``model_call`` rows, one per invention kind, before ``kind`` exists.

    Written through the raw connection rather than the ORM on purpose: the
    models describe the *post*-migration shape, and inserting through them here
    would test the migration against the schema it is trying to produce.
    """
    ids = {kind: str(uuid4()) for kind in ("invention", "teaching", "evolution")}
    jobs = {
        "invention": (None, None),
        "teaching": (None, "persona:1:0"),
        # Both columns set, to pin the precedence: a job that evolves a skill is
        # an evolution even when a persona also taught it.
        "evolution": ("skill:parent", "persona:1:0"),
    }
    with alembic_engine.begin() as connection:
        for kind, (parent_skill_id, teacher_persona_id) in jobs.items():
            job_id = uuid4()
            connection.execute(
                sa.text(
                    "INSERT INTO invention_job"
                    " (id, actor, motif_id, crossing_json, status, attempts,"
                    "  parent_skill_id, teacher_persona_id)"
                    " VALUES (:id, :actor, :motif, '{}', 'granted', 1, :parent, :teacher)"
                ),
                {
                    "id": job_id,
                    "actor": f"player:{kind}",
                    "motif": "dodge_then_strike",
                    "parent": parent_skill_id,
                    "teacher": teacher_persona_id,
                },
            )
            connection.execute(
                sa.text(
                    "INSERT INTO model_call"
                    " (id, job_id, client_kind, prompt_hash, prompt, latency_ms, outcome, attempt, event_ids)"
                    " VALUES (:id, :job_id, 'stub', 'hash', 'prompt', 1.0, 'ok', 1, '[]')"
                ),
                {"id": ids[kind], "job_id": job_id},
            )
    return ids


def test_kind_backfill_derives_from_invention_job(alembic_runner: MigrationContext, alembic_engine: Engine) -> None:
    """Rows written before ``kind`` existed still say which pipeline produced them.

    Without the data step the ``NOT NULL`` on ``kind`` could only be reached by
    discarding history, which is the one thing an audit table must not do.
    """
    # Revisions named rather than migrate_up_before/migrate_up_one: those two
    # carry no upstream annotations and would each need a type ignore, and
    # naming them reads as the arrangement it is anyway -- step back to the old
    # schema, seed it, then run exactly the revision under test.
    #
    # The restore in the ``finally`` is not tidiness: ``reset_db`` truncates but
    # never downgrades, so a worker left on the older schema would run every
    # test after this one against it.
    try:
        alembic_runner.migrate_down_to(MODEL_CALL_KIND_PREDECESSOR)
        ids = _seed_pre_kind_rows(alembic_engine)

        alembic_runner.migrate_up_to(MODEL_CALL_KIND_REVISION)

        with alembic_engine.connect() as connection:
            rows = connection.execute(
                sa.text("SELECT id, kind FROM model_call WHERE id = ANY(:ids)"),
                {"ids": list(ids.values())},
            ).all()
        assert {str(row.id): row.kind for row in rows} == {row_id: kind for kind, row_id in ids.items()}
    finally:
        for head in alembic_runner.heads:
            alembic_runner.migrate_up_to(head)


def test_backfill_model_call_survives_downgrade(alembic_runner: MigrationContext, alembic_engine: Engine) -> None:
    """A backfill provenance row is an ordinary orphan after downgrade, not deleted.

    Regression test: ``downgrade()`` once ran an unconditional ``DELETE FROM
    model_call WHERE backfill_job_id IS NOT NULL`` before dropping that column,
    destroying the exact audit rows D-LLM requires. The fixed ``downgrade()``
    just drops the columns, leaving the row behind with ``job_id`` and
    ``mining_job_id`` both null -- the same shape a pre-migration row already
    had, per the predecessor schema's own lack of a not-null constraint on
    either.
    """
    row_id = str(uuid4())
    backfill_job_id = uuid4()
    try:
        alembic_runner.migrate_up_to(MODEL_CALL_KIND_REVISION)

        with alembic_engine.begin() as connection:
            connection.execute(
                sa.text(
                    "INSERT INTO backfill_job"
                    " (id, world, floor, dead_persona_id, dead_actor, killer, t_ms, status, attempts)"
                    " VALUES (:id, 'w', 0, 'persona:1', 'actor:1', 'killer:1', 0, 'granted', 1)"
                ),
                {"id": backfill_job_id},
            )
            connection.execute(
                sa.text(
                    "INSERT INTO model_call"
                    " (id, backfill_job_id, kind, client_kind, prompt_hash, prompt, latency_ms, outcome, attempt,"
                    "  event_ids)"
                    " VALUES (:id, :backfill_job_id, 'backfill', 'stub', 'hash', 'prompt', 1.0, 'ok', 1, '[]')"
                ),
                {"id": row_id, "backfill_job_id": backfill_job_id},
            )

        alembic_runner.migrate_down_to(MODEL_CALL_KIND_PREDECESSOR)

        with alembic_engine.connect() as connection:
            row = connection.execute(
                sa.text("SELECT job_id, mining_job_id FROM model_call WHERE id = :id"),
                {"id": row_id},
            ).one()
        assert row.job_id is None
        assert row.mining_job_id is None

        # ``kind``/``backfill_job_id`` are gone at this schema, so the row is now
        # an orphan the eventual re-upgrade's CHECK constraint would reject --
        # a real consequence of round-tripping past this revision, not a defect
        # in it. Delete it here rather than let the restore below hit that.
        with alembic_engine.begin() as connection:
            connection.execute(sa.text("DELETE FROM model_call WHERE id = :id"), {"id": row_id})
            connection.execute(sa.text("DELETE FROM backfill_job WHERE id = :id"), {"id": backfill_job_id})
    finally:
        for head in alembic_runner.heads:
            alembic_runner.migrate_up_to(head)


def _simple(target: str, op: str, value: float, duration: object = "instant") -> dict[str, Any]:
    return {"target": target, "op": op, "value": value, "duration": duration}


def _skill_doc(skill_id: str, effects: list[dict[str, Any]]) -> dict[str, Any]:
    return {
        "id": skill_id,
        "name": skill_id,
        "flavor": "seeded before cooldowns counted turns",
        "trigger": "motif:dodge_then_strike",
        "effects": effects,
        "costs": {"mana": 5},
        "decay_class": "normal",
    }


def _seed_pre_turn_rows(alembic_engine: Engine, token: str) -> dict[str, str]:
    """Four skills and one mined motif in the shape stored before cooldowns counted turns.

    The ``skill_json`` carries no ``provenance`` on purpose: the deletion log
    must read ``motif_id`` off the row's own column, and a JSON-path read would
    find nothing here.
    """
    skills = {
        "cooldown": [_simple("verb.jump.cooldown_ms", "add", -200)],
        "mul": [_simple("verb.strike.cooldown_ms", "mul", 0.8)],
        "mixed": [_simple("verb.strike.power", "add", 3), _simple("verb.dodge.window_ms", "add", 40)],
        "window_only": [_simple("verb.dodge.window_ms", "add", 25)],
    }
    ids = {name: f"skill:{token}:{name}" for name in skills}
    with alembic_engine.begin() as connection:
        for name, effects in skills.items():
            connection.execute(
                sa.text(
                    "INSERT INTO skills"
                    " (id, actor, skill_json, motif_id, crossing_json, prompt_hash, use_count, proficiency, dormant)"
                    " VALUES (:id, :actor, CAST(:doc AS JSONB), :motif, '{}', 'hash', 0, 0, false)"
                ),
                {
                    "id": ids[name],
                    "actor": f"player:{token}",
                    "doc": json.dumps(_skill_doc(ids[name], effects)),
                    "motif": f"motif:{token}:{name}",
                },
            )
        ids["mined"] = f"mined:{token}"
        connection.execute(
            sa.text(
                "INSERT INTO mined_motif (world, actor, motif_id, document, source_window, prompt_hash, status)"
                " VALUES ('w', :actor, :motif, CAST(:doc AS JSONB), '[]', 'hash', 'active')"
            ),
            {
                "actor": f"player:{token}",
                "motif": ids["mined"],
                "doc": json.dumps(
                    {
                        "id": ids["mined"],
                        "kind": "sequence",
                        "window_ms": 2500,
                        "threshold": 4,
                        "decay_half_life_s": 150,
                        "pattern": {"steps": [{"verb": "sprint"}, {"verb": "jump"}], "max_gap_ms": 800},
                    }
                ),
            },
        )
    return ids


def _skill_effects(connection: Connection, skill_id: str) -> list[dict[str, Any]] | None:
    row = connection.execute(sa.text("SELECT skill_json FROM skills WHERE id = :id"), {"id": skill_id}).one_or_none()
    if row is None:
        return None
    effects: list[dict[str, Any]] = row.skill_json["effects"]
    return effects


def _mined_document(connection: Connection, motif_id: str) -> dict[str, Any]:
    document: dict[str, Any] = connection.execute(
        sa.text("SELECT document FROM mined_motif WHERE motif_id = :id"), {"id": motif_id}
    ).scalar_one()
    return document


def _delete_seeded(alembic_engine: Engine, ids: dict[str, str]) -> None:
    with alembic_engine.begin() as connection:
        connection.execute(
            sa.text("DELETE FROM skill_migration_quarantine WHERE skill_id = ANY(:ids)"),
            {"ids": list(ids.values())},
        )
        connection.execute(sa.text("DELETE FROM skills WHERE id = ANY(:ids)"), {"ids": list(ids.values())})
        connection.execute(sa.text("DELETE FROM mined_motif WHERE motif_id = :id"), {"id": ids["mined"]})


def test_cooldowns_convert_to_turns_and_windows_are_dropped(
    alembic_runner: MigrationContext, alembic_engine: Engine, monkeypatch: pytest.MonkeyPatch
) -> None:
    """A stored ledger moves to D-COOLDOWN's turns and loses every D-WINDOW target.

    Same arrangement as ``test_kind_backfill_derives_from_invention_job``: step
    back to the predecessor, seed it, run exactly the revision under test, and
    restore every head in the ``finally``.
    """
    token = uuid4().hex[:8]
    ids: dict[str, str] = {}
    try:
        monkeypatch.setenv("COOLDOWN_MIGRATION_ACTORS", f"player:{token}")
        monkeypatch.setenv("COOLDOWN_MIGRATION_RUN_ID", f"test-{token}")
        monkeypatch.setenv(MOTIF_TURNS_ACTORS_ENV, f"player:{token}")
        # The ``finally`` restores every head over rows that still carry a
        # ``window_ticks``, which ``c7a5d92e1f38`` refuses without an allowlist.
        monkeypatch.setenv(WINDOW_DROP_ACTORS_ENV, f"player:{token}")
        alembic_runner.migrate_down_to(COOLDOWN_TURNS_PREDECESSOR)
        ids = _seed_pre_turn_rows(alembic_engine, token)

        with capture_logs(logging.getLogger(COOLDOWN_TURNS_LOGGER), logging.INFO) as records:
            alembic_runner.migrate_up_to(COOLDOWN_TURNS_REVISION)

        with alembic_engine.connect() as connection:
            assert _skill_effects(connection, ids["cooldown"]) == [_simple("verb.jump.cooldown_turns", "add", -1)]
            assert _skill_effects(connection, ids["mul"]) == [_simple("verb.strike.cooldown_turns", "mul", 0.8)]
            assert _skill_effects(connection, ids["mixed"]) == [_simple("verb.strike.power", "add", 3)]
            assert _skill_effects(connection, ids["window_only"]) is None
            mined = _mined_document(connection, ids["mined"])
            quarantine = (
                connection.execute(
                    sa.text(
                        "SELECT skill_id, actor, motif_id, skill_json, crossing_json, prompt_hash,"
                        " granted_at, use_count, proficiency, dormant, evolved_at,"
                        " migration_revision, reason, deleted_at"
                        " FROM skill_migration_quarantine WHERE skill_id = :id"
                    ),
                    {"id": ids["window_only"]},
                )
                .mappings()
                .one()
            )
        assert mined["window_ticks"] == 2500
        assert "window_ms" not in mined
        assert quarantine["skill_id"] == ids["window_only"]
        assert quarantine["actor"] == f"player:{token}"
        assert quarantine["motif_id"] == f"motif:{token}:window_only"
        assert quarantine["skill_json"]["effects"] == [_simple("verb.dodge.window_ms", "add", 25)]
        assert quarantine["crossing_json"] == {}
        assert quarantine["prompt_hash"] == "hash"
        assert quarantine["migration_revision"] == COOLDOWN_TURNS_REVISION
        assert quarantine["reason"] == "all_effects_removed_by_cooldown_window_migration"
        assert quarantine["deleted_at"] is not None

        deleted = [record for record in records if record.getMessage() == "skill_deleted_effects_empty"]
        assert len(deleted) == 1
        assert deleted[0].levelno == logging.WARNING
        assert logged_text(deleted[0], "actor") == f"player:{token}"
        assert logged_text(deleted[0], "skill_id") == ids["window_only"]
        assert logged_text(deleted[0], "motif_id") == f"motif:{token}:window_only"

        summary = [record for record in records if record.getMessage() == "skills_migration_summary"]
        assert len(summary) == 1
        assert logged_number(summary[0], "converted") == 2
        assert logged_number(summary[0], "effects_removed") == 2
        assert logged_number(summary[0], "skills_deleted") == 1
    finally:
        for head in alembic_runner.heads:
            alembic_runner.migrate_up_to(head)
        if ids:
            _delete_seeded(alembic_engine, ids)


def test_the_cooldown_migration_downgrades_without_resurrecting_anything(
    alembic_runner: MigrationContext, alembic_engine: Engine, monkeypatch: pytest.MonkeyPatch
) -> None:
    """Downgrade renames back; the deleted skill and the ``ceil`` it rounded through stay lost."""
    token = uuid4().hex[:8]
    ids: dict[str, str] = {}
    try:
        monkeypatch.setenv("COOLDOWN_MIGRATION_ACTORS", f"player:{token}")
        monkeypatch.setenv("COOLDOWN_MIGRATION_RUN_ID", f"test-{token}")
        monkeypatch.setenv(MOTIF_TURNS_ACTORS_ENV, f"player:{token}")
        # The ``finally`` restores every head over rows that still carry a
        # ``window_ticks``, which ``c7a5d92e1f38`` refuses without an allowlist.
        monkeypatch.setenv(WINDOW_DROP_ACTORS_ENV, f"player:{token}")
        alembic_runner.migrate_down_to(COOLDOWN_TURNS_PREDECESSOR)
        ids = _seed_pre_turn_rows(alembic_engine, token)
        alembic_runner.migrate_up_to(COOLDOWN_TURNS_REVISION)

        alembic_runner.migrate_down_to(COOLDOWN_TURNS_PREDECESSOR)

        with alembic_engine.connect() as connection:
            assert _skill_effects(connection, ids["cooldown"]) == [_simple("verb.jump.cooldown_ms", "add", -700)]
            assert _skill_effects(connection, ids["mul"]) == [_simple("verb.strike.cooldown_ms", "mul", 0.8)]
            assert _skill_effects(connection, ids["mixed"]) == [_simple("verb.strike.power", "add", 3)]
            assert _skill_effects(connection, ids["window_only"]) is None
            mined = _mined_document(connection, ids["mined"])
            quarantine = (
                connection.execute(
                    sa.text(
                        "SELECT skill_json, migration_revision, reason"
                        " FROM skill_migration_quarantine WHERE skill_id = :id"
                    ),
                    {"id": ids["window_only"]},
                )
                .mappings()
                .one()
            )
        assert mined["window_ms"] == 2500
        assert "window_ticks" not in mined
        assert quarantine["skill_json"]["effects"] == [_simple("verb.dodge.window_ms", "add", 25)]
        assert quarantine["migration_revision"] == COOLDOWN_TURNS_REVISION
        assert quarantine["reason"] == "all_effects_removed_by_cooldown_window_migration"
    finally:
        for head in alembic_runner.heads:
            alembic_runner.migrate_up_to(head)
        if ids:
            _delete_seeded(alembic_engine, ids)


def _stored_event(event_id: str, t_ms: int) -> dict[str, Any]:
    """An ``actor_event_window`` entry as #431's predecessor wrote it: stamped ``t_ms``, no ``actor_turn``."""
    return {
        "id": event_id,
        "t_ms": t_ms,
        "actor": "player",
        "verb": "dodge",
        "outcome": "success",
        "target": None,
        "observers": [],
        "skills_fired": [],
        "ctx": {
            "hp_pct": 80.0,
            "mana_pct": 70.0,
            "exhaustion": 0.0,
            "target_kind": "none",
            "target_will_pct": None,
            "distance": 0.0,
            "enemies_in_range": 0,
            "ms_since_last_verb": 300,
            "last_verbs": [None, None, None],
            "telegraph_tier": 0,
            "floor": 1,
        },
    }


PRE_TURN_PATTERNS: dict[str, tuple[str, dict[str, Any]]] = {
    "sequence": ("sequence", {"steps": [{"verb": "sneak"}, {"verb": "observe"}], "max_gap_ms": 4000}),
    "social": ("social", {"steps": [{"verb": "soothe"}, {"verb": "deceive"}], "same_target": True, "max_gap_ms": 500}),
    "frequency": ("frequency", {"verb": "jump", "count": 3, "span_ms": 2000}),
    "same_instant": ("sequence", {"steps": [{"verb": "dodge"}, {"verb": "strike"}], "max_gap_ms": 0}),
}


def _seed_pre_gap_turn_rows(alembic_engine: Engine, token: str) -> dict[str, str]:
    """Mined motifs and a persisted window in the shape stored before gaps counted turns.

    ``outsider`` is the same sequence document under a second actor, pinning
    that the allowlist must cover every pending actor before any row changes.
    """
    ids = {name: f"mined:{token}:{name}" for name in [*PRE_TURN_PATTERNS, "outsider"]}
    owners = {name: f"player:{token}" for name in PRE_TURN_PATTERNS} | {"outsider": f"outsider:{token}"}
    patterns = PRE_TURN_PATTERNS | {"outsider": PRE_TURN_PATTERNS["sequence"]}
    with alembic_engine.begin() as connection:
        for name, (kind, pattern) in patterns.items():
            connection.execute(
                sa.text(
                    "INSERT INTO mined_motif (world, actor, motif_id, document, source_window, prompt_hash, status)"
                    " VALUES ('w', :actor, :motif, CAST(:doc AS JSONB), '[]', 'hash', 'active')"
                ),
                {
                    "actor": owners[name],
                    "motif": ids[name],
                    "doc": json.dumps(
                        {
                            "id": ids[name],
                            "kind": kind,
                            "window_ticks": 8000,
                            "threshold": 4,
                            "decay_half_life_s": 150,
                            "pattern": pattern,
                        }
                    ),
                },
            )
        ids["window"] = f"player:{token}"
        connection.execute(
            sa.text("INSERT INTO actor_event_window (actor, events) VALUES (:actor, CAST(:events AS JSONB))"),
            {"actor": ids["window"], "events": json.dumps([_stored_event("e1", 700), _stored_event("e2", 1400)])},
        )
    return ids


def _mined_pattern(connection: Connection, motif_id: str) -> dict[str, Any]:
    pattern: dict[str, Any] = _mined_document(connection, motif_id)["pattern"]
    return pattern


def _window_events(connection: Connection, actor: str) -> list[dict[str, Any]]:
    events: list[dict[str, Any]] = connection.execute(
        sa.text("SELECT events FROM actor_event_window WHERE actor = :actor"), {"actor": actor}
    ).scalar_one()
    return events


def _delete_gap_turn_seeded(alembic_engine: Engine, ids: dict[str, str]) -> None:
    with alembic_engine.begin() as connection:
        connection.execute(sa.text("DELETE FROM mined_motif WHERE motif_id = ANY(:ids)"), {"ids": list(ids.values())})
        connection.execute(sa.text("DELETE FROM actor_event_window WHERE actor = :actor"), {"actor": ids["window"]})


def test_motif_gaps_and_spans_convert_to_turns_and_windows_to_ticks(
    alembic_runner: MigrationContext, alembic_engine: Engine, monkeypatch: pytest.MonkeyPatch
) -> None:
    """Stored gaps and spans move to the body's own turns; stored events are renamed, not re-timed.

    Same arrangement as ``test_cooldowns_convert_to_turns_and_windows_are_dropped``.
    A stored event gains no ``actor_turn``: inventing one would credit play to a
    turn count nobody recorded, the same reason ``MotifEngine.add_motifs`` never
    backfills.
    """
    token = uuid4().hex[:8]
    ids: dict[str, str] = {}
    try:
        monkeypatch.setenv(MOTIF_TURNS_ACTORS_ENV, f"player:{token},outsider:{token}")
        monkeypatch.setenv("MOTIF_TURNS_MIGRATION_RUN_ID", f"test-{token}")
        # The ``finally`` restores every head over rows that still carry a
        # ``window_ticks``, which ``c7a5d92e1f38`` refuses without an allowlist.
        monkeypatch.setenv(WINDOW_DROP_ACTORS_ENV, f"player:{token},outsider:{token}")
        alembic_runner.migrate_down_to(MOTIF_TURNS_PREDECESSOR)
        ids = _seed_pre_gap_turn_rows(alembic_engine, token)

        with capture_logs(logging.getLogger(MOTIF_TURNS_LOGGER), logging.INFO) as records:
            alembic_runner.migrate_up_to(MOTIF_TURNS_REVISION)

        with alembic_engine.connect() as connection:
            sequence = _mined_pattern(connection, ids["sequence"])
            social = _mined_pattern(connection, ids["social"])
            frequency = _mined_pattern(connection, ids["frequency"])
            same_instant = _mined_pattern(connection, ids["same_instant"])
            outsider = _mined_pattern(connection, ids["outsider"])
            window = _window_events(connection, ids["window"])

        assert sequence == {"steps": [{"verb": "sneak"}, {"verb": "observe"}], "max_gap_turns": 6}
        assert social == {"steps": [{"verb": "soothe"}, {"verb": "deceive"}], "same_target": True, "max_gap_turns": 1}
        assert frequency == {"verb": "jump", "count": 3, "span_turns": 3}
        assert same_instant["max_gap_turns"] == 0
        assert outsider == {"steps": [{"verb": "sneak"}, {"verb": "observe"}], "max_gap_turns": 6}
        assert [event["t_ticks"] for event in window] == [700, 1400]
        assert all("t_ms" not in event and "actor_turn" not in event for event in window)
        assert {key: value for key, value in window[0].items() if key != "t_ticks"} == {
            key: value for key, value in _stored_event("e1", 700).items() if key != "t_ms"
        }

        summary = [record for record in records if record.getMessage() == "motif_turns_migration_summary"]
        assert len(summary) == 1
        assert logged_number(summary[0], "motifs_converted") == 5
        assert logged_number(summary[0], "windows_renamed") == 1
    finally:
        for head in alembic_runner.heads:
            alembic_runner.migrate_up_to(head)
        if ids:
            _delete_gap_turn_seeded(alembic_engine, ids)


def test_the_motif_turns_migration_downgrades_back_to_milliseconds(
    alembic_runner: MigrationContext, alembic_engine: Engine, monkeypatch: pytest.MonkeyPatch
) -> None:
    """Downgrade restores the exact pre-migration documents from the audit snapshots."""
    token = uuid4().hex[:8]
    ids: dict[str, str] = {}
    try:
        monkeypatch.setenv(MOTIF_TURNS_ACTORS_ENV, f"player:{token},outsider:{token}")
        monkeypatch.setenv("MOTIF_TURNS_MIGRATION_RUN_ID", f"test-{token}")
        # The ``finally`` restores every head over rows that still carry a
        # ``window_ticks``, which ``c7a5d92e1f38`` refuses without an allowlist.
        monkeypatch.setenv(WINDOW_DROP_ACTORS_ENV, f"player:{token},outsider:{token}")
        alembic_runner.migrate_down_to(MOTIF_TURNS_PREDECESSOR)
        ids = _seed_pre_gap_turn_rows(alembic_engine, token)
        alembic_runner.migrate_up_to(MOTIF_TURNS_REVISION)

        alembic_runner.migrate_down_to(MOTIF_TURNS_PREDECESSOR)

        with alembic_engine.connect() as connection:
            sequence = _mined_pattern(connection, ids["sequence"])
            social = _mined_pattern(connection, ids["social"])
            frequency = _mined_pattern(connection, ids["frequency"])
            same_instant = _mined_pattern(connection, ids["same_instant"])
            window = _window_events(connection, ids["window"])

        assert sequence == {"steps": [{"verb": "sneak"}, {"verb": "observe"}], "max_gap_ms": 4000}
        assert social == {"steps": [{"verb": "soothe"}, {"verb": "deceive"}], "same_target": True, "max_gap_ms": 500}
        assert frequency == {"verb": "jump", "count": 3, "span_ms": 2000}
        assert same_instant["max_gap_ms"] == 0
        assert window == [_stored_event("e1", 700), _stored_event("e2", 1400)]
    finally:
        for head in alembic_runner.heads:
            alembic_runner.migrate_up_to(head)
        if ids:
            _delete_gap_turn_seeded(alembic_engine, ids)


WINDOWED_PATTERNS: dict[str, tuple[str, dict[str, Any], int]] = {
    "sequence": ("sequence", {"steps": [{"verb": "sneak"}, {"verb": "observe"}], "max_gap_turns": 6}, 4200),
    "three_steps": (
        "sequence",
        {"steps": [{"verb": "dodge"}, {"verb": "dodge"}, {"verb": "strike"}], "max_gap_turns": 2},
        2800,
    ),
    "social": (
        "social",
        {"steps": [{"verb": "soothe"}, {"verb": "deceive"}], "same_target": True, "max_gap_turns": 9},
        6300,
    ),
    "frequency": ("frequency", {"verb": "jump", "count": 3, "span_turns": 3}, 2100),
    "context": (
        "context",
        {"verb": "intimidate", "where": {"field": "enemies_in_range", "op": "ge", "value": 3}},
        700,
    ),
    "same_turn": ("sequence", {"steps": [{"verb": "dodge"}, {"verb": "strike"}], "max_gap_turns": 0}, 700),
}
"""Each stored kind used to verify exact migration before-images."""


def _windowed_document(motif_id: str, kind: str, pattern: dict[str, Any], window_ticks: int | None) -> dict[str, Any]:
    document: dict[str, Any] = {"id": motif_id, "kind": kind, "threshold": 4, "decay_half_life_s": 150}
    if window_ticks is not None:
        document["window_ticks"] = window_ticks
    document["pattern"] = pattern
    return document


def _seed_windowed_rows(alembic_engine: Engine, token: str, *, outsider: bool = False) -> dict[str, str]:
    """Mined motifs as ``b3f1e6d20a47`` left them: gaps in turns, and an authored ``window_ticks``.

    ``bare`` already lacks the key, pinning that the pass skips a row with
    nothing to strip. ``outsider`` is a pending row under a second actor, for
    the fail-closed allowlist. The ``actor_event_window`` row is there to show
    the pass never rewrites it.
    """
    names = [*WINDOWED_PATTERNS, "bare", *(["outsider"] if outsider else [])]
    ids = {name: f"mined:{token}:{name}" for name in names}
    with alembic_engine.begin() as connection:
        for name in names:
            kind, pattern, _ = WINDOWED_PATTERNS.get(name, WINDOWED_PATTERNS["sequence"])
            window_ticks = None if name == "bare" else 8000
            connection.execute(
                sa.text(
                    "INSERT INTO mined_motif (world, actor, motif_id, document, source_window, prompt_hash, status)"
                    " VALUES ('w', :actor, :motif, CAST(:doc AS JSONB), '[]', 'hash', 'active')"
                ),
                {
                    "actor": f"outsider:{token}" if name == "outsider" else f"player:{token}",
                    "motif": ids[name],
                    "doc": json.dumps(_windowed_document(ids[name], kind, pattern, window_ticks)),
                },
            )
        ids["window"] = f"player:{token}"
        connection.execute(
            sa.text("INSERT INTO actor_event_window (actor, events) VALUES (:actor, CAST(:events AS JSONB))"),
            {"actor": ids["window"], "events": json.dumps(_windowed_events())},
        )
    return ids


def _windowed_events() -> list[dict[str, Any]]:
    events = [_stored_event("e1", 0), _stored_event("e2", 700)]
    return [{("t_ticks" if key == "t_ms" else key): value for key, value in event.items()} for event in events]


class TestMotifWindowDrop:
    """``c7a5d92e1f38``: a stored mined motif loses its authored ``window_ticks`` (#442).

    Same arrangement as the migrations above: step back to the predecessor,
    seed it, run exactly the revision under test, and in the ``finally`` delete
    the seeded rows before restoring every head, so a test that leaves the
    revision refusing does not strand the worker on the older schema.
    """

    @staticmethod
    def _allow(monkeypatch: pytest.MonkeyPatch, token: str, *actors: str) -> None:
        monkeypatch.setenv(WINDOW_DROP_ACTORS_ENV, ",".join(actors or (f"player:{token}",)))
        monkeypatch.setenv(WINDOW_DROP_RUN_ID_ENV, f"test-{token}")

    @staticmethod
    def _restore(alembic_runner: MigrationContext, alembic_engine: Engine, ids: dict[str, str]) -> None:
        # Roll the revision back before deleting the seeded rows so the
        # downgrade exercises its pattern-derived restoration path.
        alembic_runner.migrate_down_to(WINDOW_DROP_PREDECESSOR)
        if ids:
            _delete_gap_turn_seeded(alembic_engine, ids)
        for head in alembic_runner.heads:
            alembic_runner.migrate_up_to(head)

    def test_upgrade_strips_the_window_and_nothing_else(
        self, alembic_runner: MigrationContext, alembic_engine: Engine, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        token = uuid4().hex[:8]
        ids: dict[str, str] = {}
        try:
            self._allow(monkeypatch, token)
            monkeypatch.setenv(WINDOW_DROP_BATCH_SIZE_ENV, "2")
            alembic_runner.migrate_down_to(WINDOW_DROP_PREDECESSOR)
            ids = _seed_windowed_rows(alembic_engine, token)

            with capture_logs(logging.getLogger(WINDOW_DROP_LOGGER), logging.INFO) as records:
                alembic_runner.migrate_up_to(WINDOW_DROP_REVISION)

            with alembic_engine.connect() as connection:
                documents = {name: _mined_document(connection, ids[name]) for name in [*WINDOWED_PATTERNS, "bare"]}
                window = _window_events(connection, ids["window"])

            for name, (kind, pattern, _) in WINDOWED_PATTERNS.items():
                assert documents[name] == _windowed_document(ids[name], kind, pattern, None), name
            assert documents["bare"] == _windowed_document(ids["bare"], *WINDOWED_PATTERNS["sequence"][:2], None)
            assert window == _windowed_events()

            batches = [record for record in records if record.getMessage() == "motif_window_migration_batch"]
            assert len(batches) == 3
            assert [logged_number(batch, "converted") for batch in batches] == [2, 4, 6]
            assert all(logged_text(batch, "migration_run_id") == f"test-{token}" for batch in batches)
            assert all(batch.__dict__["dry_run"] is False for batch in batches)
            assert logged_number(batches[0], "batch_size") == 2

            summary = [record for record in records if record.getMessage() == "motif_window_migration_summary"]
            assert len(summary) == 1
            assert logged_text(summary[0], "migration_run_id") == f"test-{token}"
            assert logged_text(summary[0], "direction") == "upgrade"
            assert summary[0].__dict__["dry_run"] is False
            assert logged_number(summary[0], "motifs_converted") == len(WINDOWED_PATTERNS)
            assert logged_number(summary[0], "actors_allowlisted") == 1
            assert logged_text(summary[0], "initiator") == "operator"
        finally:
            self._restore(alembic_runner, alembic_engine, ids)

    def test_a_rerun_over_stripped_rows_changes_nothing(
        self, alembic_runner: MigrationContext, alembic_engine: Engine, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        """Down and up again: the downgrade re-adds a derived window before upgrade strips it."""
        token = uuid4().hex[:8]
        ids: dict[str, str] = {}
        try:
            self._allow(monkeypatch, token)
            alembic_runner.migrate_down_to(WINDOW_DROP_PREDECESSOR)
            ids = _seed_windowed_rows(alembic_engine, token)
            alembic_runner.migrate_up_to(WINDOW_DROP_REVISION)
            with alembic_engine.connect() as connection:
                first = {name: _mined_document(connection, ids[name]) for name in WINDOWED_PATTERNS}

            alembic_runner.migrate_down_to(WINDOW_DROP_PREDECESSOR)
            alembic_runner.migrate_up_to(WINDOW_DROP_REVISION)

            with alembic_engine.connect() as connection:
                second = {name: _mined_document(connection, ids[name]) for name in WINDOWED_PATTERNS}
            assert second == first
        finally:
            self._restore(alembic_runner, alembic_engine, ids)

    def test_downgrade_derives_the_window_from_the_current_pattern(
        self, alembic_runner: MigrationContext, alembic_engine: Engine, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        """The lossy downgrade derives the window at 700 ticks per turn."""
        token = uuid4().hex[:8]
        ids: dict[str, str] = {}
        try:
            self._allow(monkeypatch, token)
            alembic_runner.migrate_down_to(WINDOW_DROP_PREDECESSOR)
            ids = _seed_windowed_rows(alembic_engine, token)
            alembic_runner.migrate_up_to(WINDOW_DROP_REVISION)

            with capture_logs(logging.getLogger(WINDOW_DROP_LOGGER), logging.INFO) as records:
                alembic_runner.migrate_down_to(WINDOW_DROP_PREDECESSOR)

            with alembic_engine.connect() as connection:
                documents = {name: _mined_document(connection, ids[name]) for name in [*WINDOWED_PATTERNS, "bare"]}
                window = _window_events(connection, ids["window"])
            for name, (kind, pattern, expected_window_ticks) in WINDOWED_PATTERNS.items():
                assert documents[name] == _windowed_document(ids[name], kind, pattern, expected_window_ticks), name
            assert documents["bare"]["window_ticks"] == 4200
            assert window == _windowed_events()

            summary = [record for record in records if record.getMessage() == "motif_window_migration_summary"]
            assert len(summary) == 1
            assert logged_text(summary[0], "direction") == "downgrade"
            assert logged_number(summary[0], "motifs_converted") == len(WINDOWED_PATTERNS) + 1
        finally:
            self._restore(alembic_runner, alembic_engine, ids)

    def test_a_pending_row_for_an_unlisted_actor_refuses_the_whole_pass(
        self, alembic_runner: MigrationContext, alembic_engine: Engine, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        token = uuid4().hex[:8]
        ids: dict[str, str] = {}
        try:
            self._allow(monkeypatch, token)
            alembic_runner.migrate_down_to(WINDOW_DROP_PREDECESSOR)
            ids = _seed_windowed_rows(alembic_engine, token, outsider=True)

            with pytest.raises(RuntimeError, match=f"unlisted actors: outsider:{token}"):
                alembic_runner.migrate_up_to(WINDOW_DROP_REVISION)

            with alembic_engine.connect() as connection:
                assert _mined_document(connection, ids["sequence"])["window_ticks"] == 8000
                assert _mined_document(connection, ids["outsider"])["window_ticks"] == 8000
            assert alembic_runner.current == WINDOW_DROP_PREDECESSOR
        finally:
            self._restore(alembic_runner, alembic_engine, ids)

    def test_no_allowlist_refuses_while_any_row_is_pending(
        self, alembic_runner: MigrationContext, alembic_engine: Engine, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        token = uuid4().hex[:8]
        ids: dict[str, str] = {}
        try:
            monkeypatch.delenv(WINDOW_DROP_ACTORS_ENV, raising=False)
            alembic_runner.migrate_down_to(WINDOW_DROP_PREDECESSOR)
            ids = _seed_windowed_rows(alembic_engine, token)

            with pytest.raises(RuntimeError, match=f"requires an explicit actor allowlist.*{WINDOW_DROP_ACTORS_ENV}"):
                alembic_runner.migrate_up_to(WINDOW_DROP_REVISION)

            with alembic_engine.connect() as connection:
                assert _mined_document(connection, ids["sequence"])["window_ticks"] == 8000
        finally:
            self._restore(alembic_runner, alembic_engine, ids)

    def test_a_dry_run_writes_nothing_and_stamps_no_revision(
        self, alembic_runner: MigrationContext, alembic_engine: Engine, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        token = uuid4().hex[:8]
        ids: dict[str, str] = {}
        try:
            self._allow(monkeypatch, token)
            alembic_runner.migrate_down_to(WINDOW_DROP_PREDECESSOR)
            ids = _seed_windowed_rows(alembic_engine, token)
            monkeypatch.setenv(WINDOW_DROP_DRY_RUN_ENV, "true")

            with (
                capture_logs(logging.getLogger(WINDOW_DROP_LOGGER), logging.INFO) as records,
                pytest.raises(RuntimeError, match="dry run complete; no Alembic revision was stamped"),
            ):
                alembic_runner.migrate_up_to(WINDOW_DROP_REVISION)

            with alembic_engine.connect() as connection:
                for name in WINDOWED_PATTERNS:
                    assert _mined_document(connection, ids[name])["window_ticks"] == 8000, name
            assert alembic_runner.current == WINDOW_DROP_PREDECESSOR
            summary = [record for record in records if record.getMessage() == "motif_window_migration_summary"]
            assert len(summary) == 1
            assert summary[0].__dict__["dry_run"] is True
            assert logged_number(summary[0], "motifs_converted") == len(WINDOWED_PATTERNS)
        finally:
            monkeypatch.delenv(WINDOW_DROP_DRY_RUN_ENV, raising=False)
            self._restore(alembic_runner, alembic_engine, ids)


def _actor_progress_columns(alembic_engine: Engine) -> dict[str, ReflectedColumn]:
    return {column["name"]: column for column in sa.inspect(alembic_engine).get_columns("actor_progress")}


def test_pending_decay_is_absent_at_head(alembic_runner: MigrationContext, alembic_engine: Engine) -> None:
    """Neither the schema nor the model carries the column RFC 0007 A2 stopped reading (#340)."""
    for head in alembic_runner.heads:
        alembic_runner.migrate_up_to(head)

    assert PENDING_DECAY_COLUMN not in _actor_progress_columns(alembic_engine)
    assert PENDING_DECAY_COLUMN not in sa.inspect(ActorProgress).columns


def test_pending_decay_drop_downgrade_restores_a_zero_defaulted_column(
    alembic_runner: MigrationContext, alembic_engine: Engine
) -> None:
    """Downgrade re-adds the column's shape, not data: ``NOT NULL`` over a populated table, filled with 0.

    The seeded row is what makes the ``NOT NULL`` meaningful: re-adding the
    column over an empty table would pass even without the server default.
    """
    actor = f"player:{uuid4().hex[:8]}"
    try:
        alembic_runner.migrate_up_to(PENDING_DECAY_DROP_REVISION)
        with alembic_engine.begin() as connection:
            connection.execute(
                sa.text("INSERT INTO actor_progress (actor, last_seen_floor, updated_at) VALUES (:actor, 3, now())"),
                {"actor": actor},
            )

        alembic_runner.migrate_down_to(PENDING_DECAY_DROP_PREDECESSOR)

        column = _actor_progress_columns(alembic_engine)[PENDING_DECAY_COLUMN]
        assert column["nullable"] is False
        assert isinstance(column["type"], sa.DOUBLE_PRECISION)
        assert column["default"] is not None
        assert "0" in column["default"]
        with alembic_engine.connect() as connection:
            restored = connection.execute(
                sa.text(f"SELECT {PENDING_DECAY_COLUMN} FROM actor_progress WHERE actor = :actor"), {"actor": actor}
            ).scalar_one()
        assert restored == 0
    finally:
        with alembic_engine.begin() as connection:
            connection.execute(sa.text("DELETE FROM actor_progress WHERE actor = :actor"), {"actor": actor})
        for head in alembic_runner.heads:
            alembic_runner.migrate_up_to(head)


def _tables(alembic_engine: Engine) -> set[str]:
    return set(sa.inspect(alembic_engine).get_table_names())


def _seed_pre_run_rows(alembic_engine: Engine, token: str) -> None:
    """One row in each of three populated tables, written raw under the schema before ``run`` existed."""
    with alembic_engine.begin() as connection:
        connection.execute(
            sa.text("INSERT INTO actor_progress (actor, last_seen_floor, updated_at) VALUES (:actor, 3, now())"),
            {"actor": f"player:{token}"},
        )
        connection.execute(
            sa.text(
                "INSERT INTO skills"
                " (id, actor, skill_json, motif_id, crossing_json, prompt_hash, use_count, proficiency, dormant)"
                " VALUES (:id, :actor, '{}', 'dodge_then_strike', '{}', 'hash', 0, 0, false)"
            ),
            {"id": f"skill:{token}", "actor": f"player:{token}"},
        )
        connection.execute(sa.text("INSERT INTO ingested_event (event_id) VALUES (:id)"), {"id": f"event:{token}"})


def _pre_run_rows(alembic_engine: Engine, token: str) -> tuple[int, int, int]:
    with alembic_engine.connect() as connection:
        return (
            connection.execute(
                sa.text("SELECT count(*) FROM actor_progress WHERE actor = :actor"), {"actor": f"player:{token}"}
            ).scalar_one(),
            connection.execute(
                sa.text("SELECT count(*) FROM skills WHERE id = :id"), {"id": f"skill:{token}"}
            ).scalar_one(),
            connection.execute(
                sa.text("SELECT count(*) FROM ingested_event WHERE event_id = :id"), {"id": f"event:{token}"}
            ).scalar_one(),
        )


def _delete_pre_run_rows(alembic_engine: Engine, token: str) -> None:
    with alembic_engine.begin() as connection:
        connection.execute(sa.text("DELETE FROM actor_progress WHERE actor = :actor"), {"actor": f"player:{token}"})
        connection.execute(sa.text("DELETE FROM skills WHERE id = :id"), {"id": f"skill:{token}"})
        connection.execute(sa.text("DELETE FROM ingested_event WHERE event_id = :id"), {"id": f"event:{token}"})


def test_the_run_table_upgrade_creates_the_table_its_index_and_a_varchar_reason(
    alembic_runner: MigrationContext, alembic_engine: Engine
) -> None:
    try:
        alembic_runner.migrate_down_to(RUN_TABLE_PREDECESSOR)
        assert RUN_TABLE not in _tables(alembic_engine)

        alembic_runner.migrate_up_to(RUN_TABLE_REVISION)

        inspector = sa.inspect(alembic_engine)
        columns = {column["name"]: column for column in inspector.get_columns(RUN_TABLE)}
        assert set(columns) == RUN_COLUMNS
        assert inspector.get_pk_constraint(RUN_TABLE)["constrained_columns"] == ["run_id"]
        reason = columns["reason"]["type"]
        assert isinstance(reason, sa.VARCHAR)
        assert reason.length == RUN_REASON_WIDTH
        assert columns["reason"]["nullable"] is True
        assert columns["ended_at"]["nullable"] is True
        assert columns["deepest_floor"]["nullable"] is False
        [index] = [index for index in inspector.get_indexes(RUN_TABLE) if index["name"] == RUN_OPEN_INDEX]
        assert index["column_names"] == ["world"]
        assert "ended_at IS NULL" in str(index["dialect_options"]["postgresql_where"])
        assert {column["name"] for column in inspector.get_columns(RUN_TRANSITION_TABLE)} == RUN_TRANSITION_COLUMNS
    finally:
        for head in alembic_runner.heads:
            alembic_runner.migrate_up_to(head)


def test_the_run_table_upgrade_keeps_a_populated_database_and_needs_no_env(
    alembic_runner: MigrationContext, alembic_engine: Engine
) -> None:
    """No data step and no allowlist: a database with play in it upgrades as it stands."""
    token = uuid4().hex[:8]
    try:
        alembic_runner.migrate_down_to(RUN_TABLE_PREDECESSOR)
        _seed_pre_run_rows(alembic_engine, token)

        alembic_runner.migrate_up_to(RUN_TABLE_REVISION)

        assert RUN_TABLE in _tables(alembic_engine)
        assert _pre_run_rows(alembic_engine, token) == (1, 1, 1)
    finally:
        _delete_pre_run_rows(alembic_engine, token)
        for head in alembic_runner.heads:
            alembic_runner.migrate_up_to(head)


def test_the_run_table_downgrade_drops_it(alembic_runner: MigrationContext, alembic_engine: Engine) -> None:
    try:
        alembic_runner.migrate_up_to(RUN_TABLE_REVISION)

        alembic_runner.migrate_down_to(RUN_TABLE_PREDECESSOR)

        assert RUN_TABLE not in _tables(alembic_engine)
        assert RUN_TRANSITION_TABLE not in _tables(alembic_engine)
    finally:
        for head in alembic_runner.heads:
            alembic_runner.migrate_up_to(head)


def test_there_is_exactly_one_head(alembic_runner: MigrationContext) -> None:
    assert len(alembic_runner.heads) == 1
    assert alembic_runner.heads == [DOMINANCE_HISTORY_INDEX_REVISION]


def test_the_skill_xp_migration_adds_the_column_and_downgrade_drops_it(
    alembic_runner: MigrationContext, alembic_engine: Engine
) -> None:
    """RFC 0017 A2: additive and metadata-only; an existing run reads as having earned nothing."""
    try:
        alembic_runner.migrate_up_to(CROSSING_BANK_REVISION)
        with alembic_engine.begin() as connection:
            connection.execute(
                sa.text("INSERT INTO run (run_id, world) VALUES ('run-before-skill-xp', 'world-1')"),
            )

        alembic_runner.migrate_up_to(SKILL_XP_REVISION)

        columns = {column["name"]: column for column in sa.inspect(alembic_engine).get_columns(RUN_TABLE)}
        assert isinstance(columns["skill_xp"]["type"], JSONB)
        assert columns["skill_xp"]["nullable"] is False
        assert "{}" in str(columns["skill_xp"]["default"])
        with alembic_engine.connect() as connection:
            stored = connection.execute(
                sa.text("SELECT skill_xp FROM run WHERE run_id = 'run-before-skill-xp'")
            ).scalar_one()
        assert stored == {}

        alembic_runner.migrate_down_to(CROSSING_BANK_REVISION)

        inspector = sa.inspect(alembic_engine)
        assert "skill_xp" not in {column["name"] for column in inspector.get_columns(RUN_TABLE)}
        assert "record" in {column["name"] for column in inspector.get_columns(RUN_TABLE)}
        assert CROSSING_BANK_TABLE in inspector.get_table_names()
    finally:
        with alembic_engine.begin() as connection:
            connection.execute(sa.text("DELETE FROM run WHERE run_id = 'run-before-skill-xp'"))
        for head in alembic_runner.heads:
            alembic_runner.migrate_up_to(head)


def test_the_placed_attribute_migration_adds_the_table_and_downgrade_drops_it(
    alembic_runner: MigrationContext, alembic_engine: Engine
) -> None:
    """RFC 0017 A3: additive, no backfill; a composite natural key and four non-negative checks."""
    try:
        alembic_runner.migrate_up_to(PLACED_ATTRIBUTE_REVISION)

        inspector = sa.inspect(alembic_engine)
        columns = {column["name"]: column for column in inspector.get_columns(PLACED_ATTRIBUTE_TABLE)}
        assert set(columns) == {"actor", "body_ordinal", "attribute", "points", "life_spent", "life_ordinal"}
        assert inspector.get_pk_constraint(PLACED_ATTRIBUTE_TABLE)["constrained_columns"] == [
            "actor",
            "body_ordinal",
            "attribute",
        ]
        for name in columns:
            assert columns[name]["nullable"] is False, name
        for name in ("points", "life_spent", "life_ordinal"):
            assert isinstance(columns[name]["type"], sa.Integer), name
            assert str(columns[name]["default"]) == "0", name
        checks = {str(check["name"]) for check in inspector.get_check_constraints(PLACED_ATTRIBUTE_TABLE)}
        assert checks == PLACED_ATTRIBUTE_CHECKS
        assert inspector.get_foreign_keys(PLACED_ATTRIBUTE_TABLE) == []

        alembic_runner.migrate_down_to(SKILL_XP_REVISION)

        inspector = sa.inspect(alembic_engine)
        assert PLACED_ATTRIBUTE_TABLE not in inspector.get_table_names()
        assert CROSSING_BANK_TABLE in inspector.get_table_names()
        assert "skill_xp" in {column["name"] for column in inspector.get_columns(RUN_TABLE)}
    finally:
        for head in alembic_runner.heads:
            alembic_runner.migrate_up_to(head)


def test_the_crossing_bank_migration_adds_the_table_and_downgrade_drops_it(
    alembic_runner: MigrationContext, alembic_engine: Engine
) -> None:
    """RFC 0017 A1: additive, no backfill, no env var; every column and default the model implies."""
    try:
        alembic_runner.migrate_up_to(CROSSING_BANK_REVISION)

        inspector = sa.inspect(alembic_engine)
        columns = {column["name"]: column for column in inspector.get_columns(CROSSING_BANK_TABLE)}
        assert set(columns) == {
            "id",
            "created_at",
            "updated_at",
            "actor",
            "motif_id",
            "score",
            "difficulty_tier",
            "floor",
            "rotation",
            "event_ids",
        }
        assert inspector.get_pk_constraint(CROSSING_BANK_TABLE)["constrained_columns"] == ["id"]
        assert isinstance(columns["id"]["type"], sa.UUID)
        assert "gen_random_uuid" in str(columns["id"]["default"])
        for stamp in ("created_at", "updated_at"):
            stamp_type = columns[stamp]["type"]
            assert isinstance(stamp_type, sa.DateTime)
            assert stamp_type.timezone is True
            assert columns[stamp]["nullable"] is False
            assert "now()" in str(columns[stamp]["default"])
        for name in ("actor", "motif_id", "score", "difficulty_tier", "floor", "rotation", "event_ids"):
            assert columns[name]["nullable"] is False, name
        assert str(columns["rotation"]["default"]) == "0"
        assert isinstance(columns["event_ids"]["type"], JSONB)
        assert "[]" in str(columns["event_ids"]["default"])
        indexes = {str(index["name"]): index["column_names"] for index in inspector.get_indexes(CROSSING_BANK_TABLE)}
        assert indexes["ix_crossing_bank_actor_motif"] == ["actor", "motif_id"]
        assert indexes["ix_crossing_bank_created_at"] == ["created_at"]

        alembic_runner.migrate_down_to(SKILL_PAIR_REVISION)

        inspector = sa.inspect(alembic_engine)
        assert CROSSING_BANK_TABLE not in inspector.get_table_names()
        assert "skill_pair_count" in inspector.get_table_names()
    finally:
        for head in alembic_runner.heads:
            alembic_runner.migrate_up_to(head)


def test_the_skill_pair_migration_adds_the_table_and_the_nullable_column_and_downgrade_drops_both(
    alembic_runner: MigrationContext, alembic_engine: Engine
) -> None:
    """RFC 0015 A5: additive, no backfill; the second parent is nullable so every existing job stays valid."""
    try:
        alembic_runner.migrate_up_to(SKILL_PAIR_REVISION)

        inspector = sa.inspect(alembic_engine)
        columns = {column["name"]: column for column in inspector.get_columns("invention_job")}
        assert "skill_pair_count" in inspector.get_table_names()
        assert inspector.get_pk_constraint("skill_pair_count")["constrained_columns"] == [
            "actor",
            "elder_id",
            "younger_id",
        ]
        assert columns["second_parent_skill_id"]["nullable"] is True

        alembic_runner.migrate_down_to(ACTOR_PROGRESS_REVISION)

        inspector = sa.inspect(alembic_engine)
        assert "skill_pair_count" not in inspector.get_table_names()
        assert "second_parent_skill_id" not in {column["name"] for column in inspector.get_columns("invention_job")}
        # A2's revision (RFC 0015 A2, #976) stays intact below the skill-pair head: its column survives.
        assert "last_mana_pct" in {column["name"] for column in inspector.get_columns("actor_progress")}
    finally:
        for head in alembic_runner.heads:
            alembic_runner.migrate_up_to(head)


def test_the_stack_migration_adds_four_nullable_columns_and_downgrade_drops_them(
    alembic_runner: MigrationContext, alembic_engine: Engine
) -> None:
    """RFC 0016 A1: additive, no backfill; every column is nullable so every existing job stays valid and unpriced."""
    stack_columns = {"stack_code", "stack_delta", "stack_size", "stack_unmodeled"}
    try:
        alembic_runner.migrate_up_to(STACK_REVISION)

        columns = {column["name"]: column for column in sa.inspect(alembic_engine).get_columns("invention_job")}
        assert stack_columns <= set(columns)
        assert all(columns[name]["nullable"] is True for name in stack_columns)
        assert isinstance(columns["stack_code"]["type"], sa.String)
        assert isinstance(columns["stack_delta"]["type"], sa.Float)
        assert isinstance(columns["stack_size"]["type"], sa.Integer)
        assert isinstance(columns["stack_unmodeled"]["type"], sa.Boolean)

        alembic_runner.migrate_down_to(SKILL_XP_REVISION)

        remaining = {column["name"] for column in sa.inspect(alembic_engine).get_columns("invention_job")}
        assert remaining.isdisjoint(stack_columns)
        # The predecessors (RFC 0015 A5, RFC 0017 A2) stay intact below the stack head: their columns survive.
        assert "second_parent_skill_id" in remaining
        assert "skill_xp" in {column["name"] for column in sa.inspect(alembic_engine).get_columns(RUN_TABLE)}
    finally:
        for head in alembic_runner.heads:
            alembic_runner.migrate_up_to(head)


def _insert_floor_row(connection: Connection, world: str, floor: int, rotation: int | None = None) -> None:
    """A raw ``floor_record`` row; ``rotation`` left out takes the column default (or predates the column)."""
    if rotation is None:
        connection.execute(
            sa.text("INSERT INTO floor_record (world, floor, seed, document) VALUES (:world, :floor, 7, '{}')"),
            {"world": world, "floor": floor},
        )
        return
    connection.execute(
        sa.text(
            "INSERT INTO floor_record (world, rotation, floor, seed, document)"
            " VALUES (:world, :rotation, :floor, 7, '{}')"
        ),
        {"world": world, "rotation": rotation, "floor": floor},
    )


def _floor_rotations(alembic_engine: Engine, world: str) -> list[tuple[int, int]]:
    with alembic_engine.connect() as connection:
        rows = connection.execute(
            sa.text("SELECT floor, rotation FROM floor_record WHERE world = :world ORDER BY floor, rotation"),
            {"world": world},
        ).all()
    return [(int(floor), int(rotation)) for floor, rotation in rows]


def _floor_record_uniques(alembic_engine: Engine) -> set[str]:
    return {
        str(constraint["name"]) for constraint in sa.inspect(alembic_engine).get_unique_constraints("floor_record")
    }


def _delete_floor_rows(alembic_engine: Engine, world: str) -> None:
    with alembic_engine.begin() as connection:
        connection.execute(sa.text("DELETE FROM floor_record WHERE world = :world"), {"world": world})


def test_the_world_rotation_upgrade_lands_every_existing_floor_at_rotation_zero(
    alembic_runner: MigrationContext, alembic_engine: Engine
) -> None:
    """No data step and no env var: the column default is the whole migration of a populated table."""
    world = f"world-{uuid4().hex[:8]}"
    try:
        alembic_runner.migrate_down_to(WORLD_ROTATION_PREDECESSOR)
        with alembic_engine.begin() as connection:
            _insert_floor_row(connection, world, 0)
            _insert_floor_row(connection, world, 1)

        alembic_runner.migrate_up_to(WORLD_ROTATION_REVISION)

        assert _floor_rotations(alembic_engine, world) == [(0, 0), (1, 0)]
    finally:
        _delete_floor_rows(alembic_engine, world)
        for head in alembic_runner.heads:
            alembic_runner.migrate_up_to(head)


def test_the_world_rotation_upgrade_adds_the_world_record_and_rekeys_floors(
    alembic_runner: MigrationContext, alembic_engine: Engine
) -> None:
    world = f"world-{uuid4().hex[:8]}"
    try:
        alembic_runner.migrate_down_to(WORLD_ROTATION_PREDECESSOR)
        assert WORLD_RECORD_TABLE not in _tables(alembic_engine)

        alembic_runner.migrate_up_to(WORLD_ROTATION_REVISION)

        inspector = sa.inspect(alembic_engine)
        columns = {column["name"]: column for column in inspector.get_columns(WORLD_RECORD_TABLE)}
        assert set(columns) == WORLD_RECORD_COLUMNS
        assert inspector.get_pk_constraint(WORLD_RECORD_TABLE)["constrained_columns"] == ["world"]
        assert columns["rotation"]["nullable"] is False
        assert columns["turning"]["nullable"] is False
        assert columns["account"]["nullable"] is True
        uniques = _floor_record_uniques(alembic_engine)
        assert FLOOR_RECORD_NEW_UNIQUE in uniques
        assert FLOOR_RECORD_OLD_UNIQUE not in uniques

        with alembic_engine.begin() as connection:
            _insert_floor_row(connection, world, 3)
            _insert_floor_row(connection, world, 3, rotation=1)
        assert _floor_rotations(alembic_engine, world) == [(3, 0), (3, 1)]
        with pytest.raises(sa.exc.IntegrityError), alembic_engine.begin() as connection:
            _insert_floor_row(connection, world, 3, rotation=1)
    finally:
        _delete_floor_rows(alembic_engine, world)
        for head in alembic_runner.heads:
            alembic_runner.migrate_up_to(head)


def test_the_world_rotation_downgrade_deletes_turned_floors_and_restores_the_old_key(
    alembic_runner: MigrationContext, alembic_engine: Engine
) -> None:
    world = f"world-{uuid4().hex[:8]}"
    try:
        alembic_runner.migrate_up_to(WORLD_ROTATION_REVISION)
        with alembic_engine.begin() as connection:
            _insert_floor_row(connection, world, 3)
            _insert_floor_row(connection, world, 3, rotation=1)
            connection.execute(
                sa.text("INSERT INTO world_record (world, rotation) VALUES (:world, 1)"), {"world": world}
            )

        alembic_runner.migrate_down_to(WORLD_ROTATION_PREDECESSOR)

        assert WORLD_RECORD_TABLE not in _tables(alembic_engine)
        columns = {column["name"] for column in sa.inspect(alembic_engine).get_columns("floor_record")}
        assert "rotation" not in columns
        uniques = _floor_record_uniques(alembic_engine)
        assert FLOOR_RECORD_OLD_UNIQUE in uniques
        assert FLOOR_RECORD_NEW_UNIQUE not in uniques
        with alembic_engine.connect() as connection:
            count = connection.execute(
                sa.text("SELECT count(*) FROM floor_record WHERE world = :world"), {"world": world}
            ).scalar_one()
        assert count == 1
    finally:
        _delete_floor_rows(alembic_engine, world)
        for head in alembic_runner.heads:
            alembic_runner.migrate_up_to(head)


BODY_STAMPS = frozenset({"ended_at", "bested_bravest_at"})


def _insert_body_row(
    connection: Connection, actor: str, ordinal: int, *, slots: int | None = None, stamped: Sequence[str] = ()
) -> None:
    """A raw ``body`` row; ``slots`` left out takes the column default, and each ``stamped`` column is ``now()``."""
    assert set(stamped) <= BODY_STAMPS, stamped
    columns: dict[str, object] = {"actor": actor, "ordinal": ordinal}
    if slots is not None:
        columns["slots"] = slots
    names = ", ".join([*columns, *stamped])
    values = ", ".join([*(f":{name}" for name in columns), *("now()" for _ in stamped)])
    connection.execute(sa.text(f"INSERT INTO body ({names}) VALUES ({values})"), columns)


def _delete_body_rows(alembic_engine: Engine, *actors: str) -> None:
    if BODY_TABLE not in _tables(alembic_engine):
        return
    with alembic_engine.begin() as connection:
        connection.execute(sa.text("DELETE FROM body WHERE actor = ANY(:actors)"), {"actors": list(actors)})


def test_the_body_table_upgrade_creates_the_table_its_open_index_and_its_checks(
    alembic_runner: MigrationContext, alembic_engine: Engine
) -> None:
    try:
        alembic_runner.migrate_down_to(BODY_TABLE_PREDECESSOR)
        assert BODY_TABLE not in _tables(alembic_engine)

        alembic_runner.migrate_up_to(BODY_TABLE_REVISION)

        inspector = sa.inspect(alembic_engine)
        columns = {column["name"]: column for column in inspector.get_columns(BODY_TABLE)}
        assert set(columns) == BODY_COLUMNS
        assert inspector.get_pk_constraint(BODY_TABLE)["constrained_columns"] == ["actor", "ordinal"]
        assert columns["slots"]["nullable"] is False
        assert columns["started_at"]["nullable"] is False
        for stamp in ("started_at", "ended_at", "bested_bravest_at"):
            stamp_type = columns[stamp]["type"]
            assert isinstance(stamp_type, sa.DateTime)
            assert stamp_type.timezone is True
        assert columns["ended_at"]["nullable"] is True
        assert columns["bested_bravest_at"]["nullable"] is True
        [index] = [index for index in inspector.get_indexes(BODY_TABLE) if index["name"] == BODY_OPEN_INDEX]
        assert index["column_names"] == ["actor"]
        assert index["unique"] is True
        assert "ended_at IS NULL" in str(index["dialect_options"]["postgresql_where"])
        assert {str(check["name"]) for check in inspector.get_check_constraints(BODY_TABLE)} == BODY_CHECKS
    finally:
        for head in alembic_runner.heads:
            alembic_runner.migrate_up_to(head)


def test_the_body_table_upgrade_keeps_a_populated_database_and_needs_no_env(
    alembic_runner: MigrationContext, alembic_engine: Engine
) -> None:
    """No data step and no allowlist: rows are lazy, so the upgrade touches nothing that exists."""
    token = uuid4().hex[:8]
    actor = f"player:{token}"
    try:
        alembic_runner.migrate_down_to(BODY_TABLE_PREDECESSOR)
        _seed_pre_run_rows(alembic_engine, token)

        alembic_runner.migrate_up_to(BODY_TABLE_REVISION)

        assert BODY_TABLE in _tables(alembic_engine)
        assert _pre_run_rows(alembic_engine, token) == (1, 1, 1)
        with alembic_engine.begin() as connection:
            _insert_body_row(connection, actor, 0)
            row = connection.execute(
                sa.text("SELECT slots, ended_at, bested_bravest_at FROM body WHERE actor = :actor"), {"actor": actor}
            ).one()
        assert tuple(row) == (1, None, None)
    finally:
        _delete_body_rows(alembic_engine, actor)
        _delete_pre_run_rows(alembic_engine, token)
        for head in alembic_runner.heads:
            alembic_runner.migrate_up_to(head)


def test_the_body_table_downgrade_drops_it_and_leaves_later_bodies_claims_in_the_ledger(
    alembic_runner: MigrationContext, alembic_engine: Engine
) -> None:
    """R16: every body, slot and mark goes; a claim keyed on ordinal 1 stays, inert, in ``ingested_event``."""
    token = uuid4().hex[:8]
    first, second = f"player:{token}-a", f"player:{token}-b"
    later_claim = json.dumps(["bravest_bested", "world-x", first, "event:5:0", 1])
    try:
        alembic_runner.migrate_up_to(BODY_TABLE_REVISION)
        _seed_pre_run_rows(alembic_engine, token)
        with alembic_engine.begin() as connection:
            _insert_body_row(connection, first, 0, stamped=("ended_at",))
            _insert_body_row(connection, first, 1, slots=2, stamped=("bested_bravest_at",))
            _insert_body_row(connection, second, 0)
            connection.execute(sa.text("INSERT INTO ingested_event (event_id) VALUES (:id)"), {"id": later_claim})

        alembic_runner.migrate_down_to(BODY_TABLE_PREDECESSOR)

        assert BODY_TABLE not in _tables(alembic_engine)
        assert _pre_run_rows(alembic_engine, token) == (1, 1, 1)
        with alembic_engine.connect() as connection:
            kept = connection.execute(
                sa.text("SELECT count(*) FROM ingested_event WHERE event_id = :id"), {"id": later_claim}
            ).scalar_one()
        assert kept == 1
    finally:
        with alembic_engine.begin() as connection:
            connection.execute(sa.text("DELETE FROM ingested_event WHERE event_id = :id"), {"id": later_claim})
        _delete_body_rows(alembic_engine, first, second)
        _delete_pre_run_rows(alembic_engine, token)
        for head in alembic_runner.heads:
            alembic_runner.migrate_up_to(head)


def test_the_body_table_allows_one_open_body_per_actor_and_at_least_one_slot(
    alembic_runner: MigrationContext, alembic_engine: Engine
) -> None:
    token = uuid4().hex[:8]
    first, second, third = (f"player:{token}-{suffix}" for suffix in ("a", "b", "c"))
    try:
        alembic_runner.migrate_up_to(BODY_TABLE_REVISION)
        with alembic_engine.begin() as connection:
            _insert_body_row(connection, first, 0)
            _insert_body_row(connection, second, 0)

        with pytest.raises(sa.exc.IntegrityError), alembic_engine.begin() as connection:
            _insert_body_row(connection, first, 1)
        with pytest.raises(sa.exc.IntegrityError), alembic_engine.begin() as connection:
            _insert_body_row(connection, third, 0, slots=0)
        with pytest.raises(sa.exc.IntegrityError), alembic_engine.begin() as connection:
            _insert_body_row(connection, third, -1)
    finally:
        _delete_body_rows(alembic_engine, first, second, third)
        for head in alembic_runner.heads:
            alembic_runner.migrate_up_to(head)


def _insert_generation_job(connection: Connection, world: str, subject: str, *, kind: str = "persona") -> str:
    """A raw ``generation_job`` row, its ``rotation`` left to the column default."""
    job_id = str(uuid4())
    connection.execute(
        sa.text(
            "INSERT INTO generation_job (id, kind, world, floor, subject, status, attempts)"
            " VALUES (:id, :kind, :world, 2, :subject, 'queued', 0)"
        ),
        {"id": job_id, "kind": kind, "world": world, "subject": subject},
    )
    return job_id


def _insert_backfill_model_call(connection: Connection, world: str) -> tuple[str, str]:
    """A ``backfill_job`` and its one ``model_call`` row: provenance that predates the generation job."""
    backfill_job_id, row_id = str(uuid4()), str(uuid4())
    connection.execute(
        sa.text(
            "INSERT INTO backfill_job"
            " (id, world, floor, dead_persona_id, dead_actor, killer, t_ms, status, attempts)"
            " VALUES (:id, :world, 2, 'persona:2:0', 'npc:persona:2:0', 'player:1', 0, 'granted', 1)"
        ),
        {"id": backfill_job_id, "world": world},
    )
    connection.execute(
        sa.text(
            "INSERT INTO model_call"
            " (id, backfill_job_id, kind, client_kind, prompt_hash, prompt, latency_ms, outcome, attempt, event_ids)"
            " VALUES (:id, :job, 'backfill', 'stub', 'hash', 'prompt', 1.0, 'ok', 1, '[]')"
        ),
        {"id": row_id, "job": backfill_job_id},
    )
    return backfill_job_id, row_id


def _insert_persona_model_call(connection: Connection, generation_job_id: str) -> str:
    row_id = str(uuid4())
    connection.execute(
        sa.text(
            "INSERT INTO model_call"
            " (id, generation_job_id, kind, client_kind, prompt_hash, prompt, latency_ms, outcome, attempt,"
            "  event_ids)"
            " VALUES (:id, :job, 'persona', 'stub', 'hash', 'prompt', 1.0, 'ok', 1, '[]')"
        ),
        {"id": row_id, "job": generation_job_id},
    )
    return row_id


def _model_call_check(alembic_engine: Engine) -> str:
    [check] = [
        check
        for check in sa.inspect(alembic_engine).get_check_constraints("model_call")
        if check["name"] == MODEL_CALL_CHECK
    ]
    return str(check["sqltext"])


def _delete_world_rows(alembic_engine: Engine, world: str) -> None:
    """Every row a generation-job migration test seeded under ``world``, whichever schema is current."""
    tables = _tables(alembic_engine)
    with alembic_engine.begin() as connection:
        connection.execute(
            sa.text("DELETE FROM model_call WHERE backfill_job_id IN (SELECT id FROM backfill_job WHERE world = :w)"),
            {"w": world},
        )
        connection.execute(sa.text("DELETE FROM backfill_job WHERE world = :w"), {"w": world})
        connection.execute(sa.text("DELETE FROM floor_record WHERE world = :w"), {"w": world})
        if GENERATION_JOB_TABLE in tables:
            connection.execute(sa.text("DELETE FROM generation_job WHERE world = :w"), {"w": world})


class TestGenerationJobMigration:
    """``e3a7b95d1c60``: the shared ``generation_job`` table and ``model_call``'s sixth provenance column."""

    def test_upgrade_creates_the_table_its_key_and_its_indexes(
        self, alembic_runner: MigrationContext, alembic_engine: Engine
    ) -> None:
        world = f"world-{uuid4().hex[:8]}"
        try:
            alembic_runner.migrate_down_to(GENERATION_JOB_PREDECESSOR)
            assert GENERATION_JOB_TABLE not in _tables(alembic_engine)

            alembic_runner.migrate_up_to(GENERATION_JOB_REVISION)

            inspector = sa.inspect(alembic_engine)
            columns = {column["name"]: column for column in inspector.get_columns(GENERATION_JOB_TABLE)}
            assert set(columns) == GENERATION_JOB_COLUMNS
            kind = columns["kind"]["type"]
            assert isinstance(kind, sa.VARCHAR)
            assert kind.length == GENERATION_JOB_KIND_WIDTH
            assert columns["floor"]["nullable"] is True
            assert columns["subject"]["nullable"] is False
            assert columns["text"]["nullable"] is True
            assert isinstance(columns["text"]["type"], sa.Text)
            uniques = {
                str(unique["name"]): unique["column_names"]
                for unique in inspector.get_unique_constraints(GENERATION_JOB_TABLE)
            }
            assert uniques == {GENERATION_JOB_UNIQUE: ["world", "rotation", "kind", "subject"]}
            indexes = {str(index["name"]) for index in inspector.get_indexes(GENERATION_JOB_TABLE)}
            assert indexes >= GENERATION_JOB_INDEXES

            with alembic_engine.begin() as connection:
                job_id = _insert_generation_job(connection, world, "persona:2:0", kind="k" * GENERATION_JOB_KIND_WIDTH)
                rotation = connection.execute(
                    sa.text("SELECT rotation FROM generation_job WHERE id = :id"), {"id": job_id}
                ).scalar_one()
            assert rotation == 0
        finally:
            _delete_world_rows(alembic_engine, world)
            for head in alembic_runner.heads:
                alembic_runner.migrate_up_to(head)

    def test_upgrade_gives_model_call_a_sixth_provenance_parent(
        self, alembic_runner: MigrationContext, alembic_engine: Engine
    ) -> None:
        world = f"world-{uuid4().hex[:8]}"
        try:
            alembic_runner.migrate_down_to(GENERATION_JOB_PREDECESSOR)
            assert "generation_job_id" not in _model_call_check(alembic_engine)

            alembic_runner.migrate_up_to(GENERATION_JOB_REVISION)

            inspector = sa.inspect(alembic_engine)
            assert "generation_job_id" in {column["name"] for column in inspector.get_columns("model_call")}
            [foreign_key] = [
                key
                for key in inspector.get_foreign_keys("model_call")
                if key["name"] == "fk_model_call_generation_job_id"
            ]
            assert foreign_key["referred_table"] == GENERATION_JOB_TABLE
            assert foreign_key["options"].get("ondelete") == "CASCADE"
            assert "ix_model_call_generation_job_id" in {
                str(index["name"]) for index in inspector.get_indexes("model_call")
            }
            check = _model_call_check(alembic_engine)
            for column in (
                "job_id",
                "mining_job_id",
                "backfill_job_id",
                "conversation_turn_id",
                "taunt_job_id",
                "generation_job_id",
            ):
                assert column in check
            with alembic_engine.begin() as connection:
                job_id = _insert_generation_job(connection, world, "persona:2:0")
                row_id = _insert_persona_model_call(connection, job_id)
                kind = connection.execute(
                    sa.text("SELECT kind FROM model_call WHERE id = :id"), {"id": row_id}
                ).scalar_one()
            assert kind == "persona"
        finally:
            _delete_world_rows(alembic_engine, world)
            for head in alembic_runner.heads:
                alembic_runner.migrate_up_to(head)

    def test_upgrade_keeps_a_populated_database(
        self, alembic_runner: MigrationContext, alembic_engine: Engine
    ) -> None:
        """No data step and no env var: floors, backfill jobs and their model calls upgrade as they stand."""
        world = f"world-{uuid4().hex[:8]}"
        try:
            alembic_runner.migrate_down_to(GENERATION_JOB_PREDECESSOR)
            with alembic_engine.begin() as connection:
                _insert_floor_row(connection, world, 2)
                _, row_id = _insert_backfill_model_call(connection, world)

            alembic_runner.migrate_up_to(GENERATION_JOB_REVISION)

            with alembic_engine.connect() as connection:
                floors = connection.execute(
                    sa.text("SELECT count(*) FROM floor_record WHERE world = :w"), {"w": world}
                ).scalar_one()
                backfills = connection.execute(
                    sa.text("SELECT count(*) FROM backfill_job WHERE world = :w"), {"w": world}
                ).scalar_one()
                call = connection.execute(
                    sa.text("SELECT kind, generation_job_id FROM model_call WHERE id = :id"), {"id": row_id}
                ).one()
            assert (floors, backfills) == (1, 1)
            assert tuple(call) == ("backfill", None)
        finally:
            _delete_world_rows(alembic_engine, world)
            for head in alembic_runner.heads:
                alembic_runner.migrate_up_to(head)

    def test_downgrade_deletes_only_persona_provenance_and_drops_the_table(
        self, alembic_runner: MigrationContext, alembic_engine: Engine
    ) -> None:
        world = f"world-{uuid4().hex[:8]}"
        try:
            alembic_runner.migrate_up_to(GENERATION_JOB_REVISION)
            with alembic_engine.begin() as connection:
                _, kept_row = _insert_backfill_model_call(connection, world)
                job_id = _insert_generation_job(connection, world, "persona:2:0")
                persona_row = _insert_persona_model_call(connection, job_id)

            alembic_runner.migrate_down_to(GENERATION_JOB_PREDECESSOR)

            assert GENERATION_JOB_TABLE not in _tables(alembic_engine)
            assert "generation_job_id" not in {
                column["name"] for column in sa.inspect(alembic_engine).get_columns("model_call")
            }
            check = _model_call_check(alembic_engine)
            assert "taunt_job_id" in check
            assert "generation_job_id" not in check
            with alembic_engine.connect() as connection:
                remaining = {
                    str(row_id)
                    for (row_id,) in connection.execute(
                        sa.text("SELECT id FROM model_call WHERE id = ANY(:ids)"),
                        {"ids": [kept_row, persona_row]},
                    ).all()
                }
            assert remaining == {kept_row}
        finally:
            _delete_world_rows(alembic_engine, world)
            for head in alembic_runner.heads:
                alembic_runner.migrate_up_to(head)


def _world_record_columns(alembic_engine: Engine) -> dict[str, ReflectedColumn]:
    return {column["name"]: column for column in sa.inspect(alembic_engine).get_columns(WORLD_RECORD_TABLE)}


def _delete_world_record(alembic_engine: Engine, world: str) -> None:
    with alembic_engine.begin() as connection:
        connection.execute(sa.text("DELETE FROM world_record WHERE world = :w"), {"w": world})


class TestWorldMovesMigration:
    """``b7d2e4f19a83``: one nullable Text column, ``world_record.moves``, and no data step."""

    def test_upgrade_adds_moves_as_nullable_text(
        self, alembic_runner: MigrationContext, alembic_engine: Engine
    ) -> None:
        try:
            alembic_runner.migrate_down_to(WORLD_MOVES_PREDECESSOR)
            assert set(_world_record_columns(alembic_engine)) == WORLD_RECORD_COLUMNS

            alembic_runner.migrate_up_to(WORLD_MOVES_REVISION)

            columns = _world_record_columns(alembic_engine)
            assert set(columns) == WORLD_RECORD_COLUMNS | {"moves"}
            assert columns["moves"]["nullable"] is True
            assert isinstance(columns["moves"]["type"], sa.Text)
        finally:
            for head in alembic_runner.heads:
                alembic_runner.migrate_up_to(head)

    def test_downgrade_drops_the_column(self, alembic_runner: MigrationContext, alembic_engine: Engine) -> None:
        world = f"world-{uuid4().hex[:8]}"
        try:
            alembic_runner.migrate_up_to(WORLD_MOVES_REVISION)
            with alembic_engine.begin() as connection:
                connection.execute(
                    sa.text("INSERT INTO world_record (world, rotation, moves) VALUES (:w, 1, :m)"),
                    {"w": world, "m": json.dumps({"rotation": 1, "moves": []})},
                )

            alembic_runner.migrate_down_to(WORLD_MOVES_PREDECESSOR)

            assert set(_world_record_columns(alembic_engine)) == WORLD_RECORD_COLUMNS
            with alembic_engine.connect() as connection:
                rotation = connection.execute(
                    sa.text("SELECT rotation FROM world_record WHERE world = :w"), {"w": world}
                ).scalar_one()
            assert rotation == 1
        finally:
            _delete_world_record(alembic_engine, world)
            for head in alembic_runner.heads:
                alembic_runner.migrate_up_to(head)

    def test_a_populated_database_upgrades_with_no_data_step(
        self, alembic_runner: MigrationContext, alembic_engine: Engine
    ) -> None:
        world = f"world-{uuid4().hex[:8]}"
        try:
            alembic_runner.migrate_down_to(WORLD_MOVES_PREDECESSOR)
            with alembic_engine.begin() as connection:
                connection.execute(
                    sa.text("INSERT INTO world_record (world, rotation, account) VALUES (:w, 2, :a)"),
                    {"w": world, "a": json.dumps({"rotation": 2, "text": "We say little."})},
                )

            alembic_runner.migrate_up_to(WORLD_MOVES_REVISION)

            with alembic_engine.connect() as connection:
                row = connection.execute(
                    sa.text("SELECT rotation, account, moves FROM world_record WHERE world = :w"), {"w": world}
                ).one()
            assert (row.rotation, row.moves) == (2, None)
            assert json.loads(row.account) == {"rotation": 2, "text": "We say little."}
        finally:
            _delete_world_record(alembic_engine, world)
            for head in alembic_runner.heads:
                alembic_runner.migrate_up_to(head)


class TestWorldLostMigration:
    """``e9c4a7b2d815``: one nullable Text column, ``world_record.lost``, and no data step (RFC 0019 A2)."""

    def test_upgrade_adds_lost_as_nullable_text(
        self, alembic_runner: MigrationContext, alembic_engine: Engine
    ) -> None:
        try:
            alembic_runner.migrate_down_to(WORLD_LOST_PREDECESSOR)
            assert set(_world_record_columns(alembic_engine)) == WORLD_RECORD_COLUMNS | {"moves"}

            alembic_runner.migrate_up_to(WORLD_LOST_REVISION)

            columns = _world_record_columns(alembic_engine)
            assert set(columns) == WORLD_RECORD_COLUMNS | {"moves", "lost"}
            assert columns["lost"]["nullable"] is True
            assert isinstance(columns["lost"]["type"], sa.Text)
        finally:
            for head in alembic_runner.heads:
                alembic_runner.migrate_up_to(head)

    def test_downgrade_drops_the_column_and_keeps_the_row(
        self, alembic_runner: MigrationContext, alembic_engine: Engine
    ) -> None:
        world = f"world-{uuid4().hex[:8]}"
        try:
            alembic_runner.migrate_up_to(WORLD_LOST_REVISION)
            with alembic_engine.begin() as connection:
                connection.execute(
                    sa.text("INSERT INTO world_record (world, rotation, lost) VALUES (:w, 1, :l)"),
                    {"w": world, "l": json.dumps({"rotation": 1, "floor": 12, "name": "Vess", "facts": 1})},
                )

            alembic_runner.migrate_down_to(WORLD_LOST_PREDECESSOR)

            assert set(_world_record_columns(alembic_engine)) == WORLD_RECORD_COLUMNS | {"moves"}
            with alembic_engine.connect() as connection:
                rotation = connection.execute(
                    sa.text("SELECT rotation FROM world_record WHERE world = :w"), {"w": world}
                ).scalar_one()
            assert rotation == 1
        finally:
            _delete_world_record(alembic_engine, world)
            for head in alembic_runner.heads:
                alembic_runner.migrate_up_to(head)

    def test_a_populated_database_upgrades_with_no_data_step(
        self, alembic_runner: MigrationContext, alembic_engine: Engine
    ) -> None:
        world = f"world-{uuid4().hex[:8]}"
        moves = json.dumps({"rotation": 2, "moves": []})
        try:
            alembic_runner.migrate_down_to(WORLD_LOST_PREDECESSOR)
            with alembic_engine.begin() as connection:
                connection.execute(
                    sa.text("INSERT INTO world_record (world, rotation, moves) VALUES (:w, 2, :m)"),
                    {"w": world, "m": moves},
                )

            alembic_runner.migrate_up_to(WORLD_LOST_REVISION)

            with alembic_engine.connect() as connection:
                row = connection.execute(
                    sa.text("SELECT rotation, moves, lost FROM world_record WHERE world = :w"), {"w": world}
                ).one()
            assert (row.rotation, row.moves, row.lost) == (2, moves, None)
        finally:
            _delete_world_record(alembic_engine, world)
            for head in alembic_runner.heads:
                alembic_runner.migrate_up_to(head)


def _invention_job_columns(alembic_engine: Engine) -> dict[str, ReflectedColumn]:
    return {column["name"]: column for column in sa.inspect(alembic_engine).get_columns("invention_job")}


def _delete_invention_job(alembic_engine: Engine, job_id: UUID) -> None:
    with alembic_engine.begin() as connection:
        connection.execute(sa.text("DELETE FROM invention_job WHERE id = :id"), {"id": job_id})


class TestInventionJobConsumedMigration:
    """``c5e7a1d93b40``: three nullable consumed columns on ``invention_job``, and no data step (RFC 0017 A5)."""

    def test_upgrade_adds_three_nullable_columns_and_downgrade_drops_them(
        self, alembic_runner: MigrationContext, alembic_engine: Engine
    ) -> None:
        try:
            alembic_runner.migrate_down_to(WORLD_LOST_REVISION)
            assert not RITE_CONSUMED_COLUMNS & set(_invention_job_columns(alembic_engine))

            alembic_runner.migrate_up_to(RITE_CONSUMED_REVISION)

            columns = _invention_job_columns(alembic_engine)
            assert set(columns) >= RITE_CONSUMED_COLUMNS
            assert all(columns[name]["nullable"] is True for name in RITE_CONSUMED_COLUMNS)
            assert isinstance(columns["consumed_by_offer"]["type"], sa.String)
            assert isinstance(columns["consumed_reason"]["type"], sa.String)
            consumed_at = columns["consumed_at"]["type"]
            assert isinstance(consumed_at, sa.DateTime)
            assert consumed_at.timezone is True

            alembic_runner.migrate_down_to(WORLD_LOST_REVISION)
            assert not RITE_CONSUMED_COLUMNS & set(_invention_job_columns(alembic_engine))
        finally:
            for head in alembic_runner.heads:
                alembic_runner.migrate_up_to(head)

    def test_a_populated_database_upgrades_with_no_data_step(
        self, alembic_runner: MigrationContext, alembic_engine: Engine
    ) -> None:
        job_id = uuid4()
        try:
            alembic_runner.migrate_down_to(WORLD_LOST_REVISION)
            with alembic_engine.begin() as connection:
                connection.execute(
                    sa.text(
                        "INSERT INTO invention_job (id, actor, motif_id, crossing_json, status, attempts, offer_id)"
                        " VALUES (:id, 'player:1', 'dodge_then_strike', '{}', 'offered', 1, 'bravest_rite:x')"
                    ),
                    {"id": job_id},
                )

            alembic_runner.migrate_up_to(RITE_CONSUMED_REVISION)

            with alembic_engine.connect() as connection:
                row = connection.execute(
                    sa.text(
                        "SELECT status, offer_id, consumed_by_offer, consumed_at, consumed_reason"
                        " FROM invention_job WHERE id = :id"
                    ),
                    {"id": job_id},
                ).one()
            assert tuple(row) == ("offered", "bravest_rite:x", None, None, None)
        finally:
            _delete_invention_job(alembic_engine, job_id)
            for head in alembic_runner.heads:
                alembic_runner.migrate_up_to(head)


def _activity_log_indexes(alembic_engine: Engine) -> dict[str, str]:
    """Every index on ``activity_log``, name to definition, as Postgres prints it."""
    with alembic_engine.connect() as connection:
        rows = connection.execute(
            sa.text("SELECT indexname, indexdef FROM pg_indexes WHERE tablename = 'activity_log'")
        ).all()
    return {str(row.indexname): str(row.indexdef) for row in rows}


def _delete_activity_log_rows(alembic_engine: Engine, world: str) -> None:
    with alembic_engine.begin() as connection:
        connection.execute(sa.text("DELETE FROM activity_log WHERE details ->> 'world' = :w"), {"w": world})


class TestActivityLogWorldRotationIndexMigration:
    """``e5c9a2d71f48``: one partial expression index on ``activity_log``, and no data step."""

    def test_upgrade_creates_a_partial_expression_index(
        self, alembic_runner: MigrationContext, alembic_engine: Engine
    ) -> None:
        try:
            alembic_runner.migrate_down_to(ACTIVITY_LOG_INDEX_PREDECESSOR)
            assert ACTIVITY_LOG_WORLD_ROTATION_INDEX not in _activity_log_indexes(alembic_engine)

            alembic_runner.migrate_up_to(ACTIVITY_LOG_INDEX_REVISION)

            indexes = _activity_log_indexes(alembic_engine)
            definition = indexes[ACTIVITY_LOG_WORLD_ROTATION_INDEX]
            assert "details ->> 'world'" in definition
            assert "details ->> 'rotation'" in definition
            assert "created_at DESC" in definition
            assert "WHERE" in definition
            assert "'world_rotation'" in definition
            assert ACTIVITY_LOG_CREATED_AT_INDEX in indexes
        finally:
            for head in alembic_runner.heads:
                alembic_runner.migrate_up_to(head)

    def test_downgrade_drops_only_this_index(self, alembic_runner: MigrationContext, alembic_engine: Engine) -> None:
        try:
            alembic_runner.migrate_up_to(ACTIVITY_LOG_INDEX_REVISION)
            assert ACTIVITY_LOG_WORLD_ROTATION_INDEX in _activity_log_indexes(alembic_engine)

            alembic_runner.migrate_down_to(ACTIVITY_LOG_INDEX_PREDECESSOR)

            indexes = _activity_log_indexes(alembic_engine)
            assert ACTIVITY_LOG_WORLD_ROTATION_INDEX not in indexes
            assert ACTIVITY_LOG_CREATED_AT_INDEX in indexes
        finally:
            for head in alembic_runner.heads:
                alembic_runner.migrate_up_to(head)

    def test_a_populated_database_upgrades_with_no_data_step(
        self, alembic_runner: MigrationContext, alembic_engine: Engine
    ) -> None:
        world = f"world-{uuid4().hex[:8]}"
        rows = {
            "world_rotation": {"operation": "turn", "world": world, "rotation": 1, "run": "run:kept"},
            "user": {"world": world},
        }
        try:
            alembic_runner.migrate_down_to(ACTIVITY_LOG_INDEX_PREDECESSOR)
            with alembic_engine.begin() as connection:
                for resource_type, details in rows.items():
                    connection.execute(
                        sa.text(
                            "INSERT INTO activity_log (action, resource_type, details) "
                            "VALUES ('update', :r, CAST(:d AS JSONB))"
                        ),
                        {"r": resource_type, "d": json.dumps(details)},
                    )

            alembic_runner.migrate_up_to(ACTIVITY_LOG_INDEX_REVISION)

            with alembic_engine.connect() as connection:
                stored = connection.execute(
                    sa.text("SELECT resource_type, details FROM activity_log WHERE details ->> 'world' = :w"),
                    {"w": world},
                ).all()
            assert {row.resource_type: row.details for row in stored} == rows
        finally:
            _delete_activity_log_rows(alembic_engine, world)
            for head in alembic_runner.heads:
                alembic_runner.migrate_up_to(head)


def _chain(window: object, *, key: str = "window_ms") -> dict[str, Any]:
    return {"form": "chain", "from": "dodge", "to": "strike", key: window}


def _timed(duration: object) -> dict[str, Any]:
    """A simple effect the contract would accept once its ``duration`` is in turns."""
    return {**_simple("verb.strike.power", "mul", 1.2, duration), "when": None}


def _legacy_skill(skill_id: str, effects: list[dict[str, Any]]) -> dict[str, Any]:
    """A whole stored skill document, so a converted one can be held to ``Skill.model_validate``."""
    return {**SKILL_DEFAULTS, "id": skill_id, "name": skill_id, "effects": effects}


def _seed_effect_skills(alembic_engine: Engine, token: str, skills: dict[str, list[dict[str, Any]]]) -> dict[str, str]:
    """One stored skill per name, written raw: the models describe the post-migration shape."""
    ids = {name: f"skill:{token}:{name}" for name in skills}
    with alembic_engine.begin() as connection:
        for name, effects in skills.items():
            connection.execute(
                sa.text(
                    "INSERT INTO skills"
                    " (id, actor, skill_json, motif_id, crossing_json, prompt_hash, use_count, proficiency, dormant)"
                    " VALUES (:id, :actor, CAST(:doc AS JSONB), :motif, '{}', 'hash', 0, 0, false)"
                ),
                {
                    "id": ids[name],
                    "actor": f"player:{token}",
                    "doc": json.dumps(_legacy_skill(ids[name], effects)),
                    "motif": f"motif:{token}:{name}",
                },
            )
    return ids


def _seed_invention_jobs(
    alembic_engine: Engine, token: str, jobs: dict[str, tuple[str, list[dict[str, Any]]]]
) -> dict[str, str]:
    """One ``invention_job`` per name, ``(status, the candidate's effects)``, each with ``raw`` and ``document``."""
    ids = {name: str(uuid4()) for name in jobs}
    with alembic_engine.begin() as connection:
        for name, (status, effects) in jobs.items():
            skill = _legacy_skill(f"skill:{token}:job:{name}", effects)
            response = {"raw": json.dumps({"effects": effects}), "document": {"effects": effects}, "skill": skill}
            connection.execute(
                sa.text(
                    "INSERT INTO invention_job (id, actor, motif_id, crossing_json, status, attempts, response_json)"
                    " VALUES (:id, :actor, :motif, '{}', :status, 1, CAST(:response AS JSONB))"
                ),
                {
                    "id": ids[name],
                    "actor": f"player:{token}",
                    "motif": f"motif:{token}:{name}",
                    "status": status,
                    "response": json.dumps(response),
                },
            )
    return ids


def _invention_job(connection: Connection, job_id: str) -> sa.Row[Any]:
    return connection.execute(
        sa.text("SELECT status, error, response_json FROM invention_job WHERE id = :id"), {"id": job_id}
    ).one()


def _delete_effect_rows(alembic_engine: Engine, skill_ids: dict[str, str], job_ids: dict[str, str]) -> None:
    """Seeded rows out first, so the restore never steps through a refusing downgrade over them."""
    with alembic_engine.begin() as connection:
        connection.execute(
            sa.text("DELETE FROM skill_migration_quarantine WHERE skill_id = ANY(:ids)"),
            {"ids": list(skill_ids.values())},
        )
        connection.execute(sa.text("DELETE FROM skills WHERE id = ANY(:ids)"), {"ids": list(skill_ids.values())})
        connection.execute(
            sa.text("DELETE FROM invention_job WHERE CAST(id AS TEXT) = ANY(:ids)"), {"ids": list(job_ids.values())}
        )


class TestEffectTurnsMigration:
    """RFC 0012 A6 (#686): stored durations and chain windows move to turns at 700 ms to the turn.

    Each case steps back to the predecessor, seeds raw rows, runs exactly this
    revision, and in its ``finally`` deletes what it seeded before restoring
    every head: the downgrade refuses while a converted document exists.
    """

    WINDOWS: ClassVar[dict[int, int]] = {100: 1, 600: 1, 700: 1, 701: 2, 900: 2, 1500: 3, 2000: 3}
    DURATIONS: ClassVar[dict[int, int]] = {0: 1, 1: 1, 700: 1, 701: 2, 2500: 4, 70001: 100, 100000: 100}
    MALFORMED: ClassVar[list[dict[str, Any]]] = [
        _chain(True),
        _chain(-5),
        _timed(1.5),
        _timed(-1),
        _timed(None),
        _timed("soon"),
    ]

    @staticmethod
    def _run(monkeypatch: pytest.MonkeyPatch, token: str) -> str:
        run_id = f"test-{token}"
        monkeypatch.setenv(EFFECT_TURNS_RUN_ID_ENV, run_id)
        return run_id

    @staticmethod
    def _restore(
        alembic_runner: MigrationContext, alembic_engine: Engine, skill_ids: dict[str, str], job_ids: dict[str, str]
    ) -> None:
        _delete_effect_rows(alembic_engine, skill_ids, job_ids)
        for head in alembic_runner.heads:
            alembic_runner.migrate_up_to(head)

    def test_windows_and_durations_convert_by_the_rule(
        self, alembic_runner: MigrationContext, alembic_engine: Engine, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        token = uuid4().hex[:8]
        skill_ids: dict[str, str] = {}
        try:
            self._run(monkeypatch, token)
            alembic_runner.migrate_down_to(EFFECT_TURNS_PREDECESSOR)
            skills = {
                **{f"window_{ms}": [_chain(ms)] for ms in self.WINDOWS},
                **{f"duration_{ms}": [_timed(ms)] for ms in self.DURATIONS},
                "instant": [_timed("instant")],
                "while": [_timed("while")],
            }
            skill_ids = _seed_effect_skills(alembic_engine, token, skills)

            with capture_logs(logging.getLogger(EFFECT_TURNS_LOGGER), level=logging.INFO) as records:
                alembic_runner.migrate_up_to(EFFECT_TURNS_REVISION)

            with alembic_engine.connect() as connection:
                for ms, turns in self.WINDOWS.items():
                    assert _skill_effects(connection, skill_ids[f"window_{ms}"]) == [
                        _chain(turns, key="window_turns")
                    ], ms
                for ms, turns in self.DURATIONS.items():
                    assert _skill_effects(connection, skill_ids[f"duration_{ms}"]) == [_timed({"turns": turns})], ms
                assert _skill_effects(connection, skill_ids["instant"]) == [_timed("instant")]
                assert _skill_effects(connection, skill_ids["while"]) == [_timed("while")]
                for skill_id in skill_ids.values():
                    stored = connection.execute(
                        sa.text("SELECT skill_json FROM skills WHERE id = :id"), {"id": skill_id}
                    ).scalar_one()
                    Skill.model_validate(stored)

            [summary] = logged_named(records, "skills_migration_summary")
            assert summary.levelno == logging.INFO
            assert summary.__dict__["dry_run"] is False
            assert logged_number(summary, "converted") == len(self.WINDOWS) + len(self.DURATIONS)
            assert logged_number(summary, "chain_windows_converted") == len(self.WINDOWS)
            assert logged_number(summary, "durations_converted") == len(self.DURATIONS)
            assert logged_number(summary, "durations_capped") == 2
            assert logged_number(summary, "effects_removed") == 0
            assert logged_number(summary, "skills_deleted") == 0
            assert logged_extra_fields(summary) == {
                "migration_run_id",
                "dry_run",
                "converted",
                "chain_windows_converted",
                "durations_converted",
                "durations_capped",
                "effects_removed",
                "skills_deleted",
                "offers_converted",
                "offers_unconvertible",
            }
        finally:
            self._restore(alembic_runner, alembic_engine, skill_ids, {})

    def test_an_unconvertible_only_skill_is_quarantined_and_a_mixed_one_drops_only_its_bad_effect(
        self, alembic_runner: MigrationContext, alembic_engine: Engine, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        token = uuid4().hex[:8]
        skill_ids: dict[str, str] = {}
        try:
            self._run(monkeypatch, token)
            alembic_runner.migrate_down_to(EFFECT_TURNS_PREDECESSOR)
            skill_ids = _seed_effect_skills(
                alembic_engine, token, {"malformed": list(self.MALFORMED), "mixed": [_timed(2500), _timed(True)]}
            )

            with capture_logs(logging.getLogger(EFFECT_TURNS_LOGGER), level=logging.INFO) as records:
                alembic_runner.migrate_up_to(EFFECT_TURNS_REVISION)

            with alembic_engine.connect() as connection:
                assert _skill_effects(connection, skill_ids["malformed"]) is None
                assert _skill_effects(connection, skill_ids["mixed"]) == [_timed({"turns": 4})]
                quarantine = (
                    connection.execute(
                        sa.text(
                            "SELECT skill_id, actor, motif_id, skill_json, migration_revision, migration_run_id,"
                            " reason FROM skill_migration_quarantine WHERE skill_id = :id"
                        ),
                        {"id": skill_ids["malformed"]},
                    )
                    .mappings()
                    .one()
                )
            assert quarantine["actor"] == f"player:{token}"
            assert quarantine["motif_id"] == f"motif:{token}:malformed"
            assert quarantine["skill_json"]["effects"] == self.MALFORMED
            assert quarantine["migration_revision"] == EFFECT_TURNS_REVISION
            assert quarantine["migration_run_id"] == f"test-{token}"
            assert quarantine["reason"] == "all_effects_unconvertible_by_effect_turns_migration"

            [deleted] = logged_named(records, "skill_deleted_effects_empty")
            assert deleted.levelno == logging.WARNING
            assert logged_extra_fields(deleted) == {"actor", "skill_id", "motif_id"}
            assert logged_text(deleted, "actor") == f"player:{token}"
            assert logged_text(deleted, "skill_id") == skill_ids["malformed"]
            assert logged_text(deleted, "motif_id") == f"motif:{token}:malformed"
            [summary] = logged_named(records, "skills_migration_summary")
            assert logged_number(summary, "effects_removed") == len(self.MALFORMED) + 1
            assert logged_number(summary, "skills_deleted") == 1
            assert logged_number(summary, "converted") == 1
        finally:
            self._restore(alembic_runner, alembic_engine, skill_ids, {})

    def test_an_offered_candidate_converts_and_history_is_left_alone(
        self, alembic_runner: MigrationContext, alembic_engine: Engine, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        token = uuid4().hex[:8]
        job_ids: dict[str, str] = {}
        legacy = [_chain(900), _timed(1500)]
        try:
            run_id = self._run(monkeypatch, token)
            alembic_runner.migrate_down_to(EFFECT_TURNS_PREDECESSOR)
            job_ids = _seed_invention_jobs(
                alembic_engine,
                token,
                {
                    "offered": ("offered", legacy),
                    "granted": ("granted", legacy),
                    "rejected": ("rejected", legacy),
                    "unconvertible": ("offered", [_chain(900), _timed(1.5)]),
                },
            )
            with alembic_engine.connect() as connection:
                before = {name: _invention_job(connection, job_id) for name, job_id in job_ids.items()}

            with capture_logs(logging.getLogger(EFFECT_TURNS_LOGGER), level=logging.INFO) as records:
                alembic_runner.migrate_up_to(EFFECT_TURNS_REVISION)

            with alembic_engine.connect() as connection:
                after = {name: _invention_job(connection, job_id) for name, job_id in job_ids.items()}
            offered = after["offered"].response_json
            assert offered["skill"]["effects"] == [_chain(2, key="window_turns"), _timed({"turns": 3})]
            assert offered["raw"] == before["offered"].response_json["raw"]
            assert offered["document"] == before["offered"].response_json["document"]
            assert after["offered"].status == "offered"
            Skill.model_validate(offered["skill"])
            for name in ("granted", "rejected"):
                assert after[name] == before[name], name
            unconvertible = after["unconvertible"]
            assert unconvertible.response_json == before["unconvertible"].response_json
            assert unconvertible.status == "failed"
            assert unconvertible.error == "offer_unconvertible_by_effect_turns_migration"

            [warning] = logged_named(records, "offer_unconvertible")
            assert warning.levelno == logging.WARNING
            assert logged_extra_fields(warning) == {"job_id", "actor", "motif_id", "migration_run_id"}
            assert logged_text(warning, "job_id") == job_ids["unconvertible"]
            assert logged_text(warning, "actor") == f"player:{token}"
            assert logged_text(warning, "motif_id") == f"motif:{token}:unconvertible"
            assert logged_text(warning, "migration_run_id") == run_id
            [summary] = logged_named(records, "skills_migration_summary")
            assert logged_number(summary, "offers_converted") == 1
            assert logged_number(summary, "offers_unconvertible") == 1
            assert logged_number(summary, "chain_windows_converted") == 1
            assert logged_number(summary, "durations_converted") == 1
        finally:
            self._restore(alembic_runner, alembic_engine, {}, job_ids)

    def test_a_generation_job_row_is_left_byte_identical(
        self, alembic_runner: MigrationContext, alembic_engine: Engine
    ) -> None:
        """``generation_job`` holds model text, never a skill document; its reply is not this migration's."""
        world = f"world-{uuid4().hex[:8]}"
        response = {"raw": json.dumps({"duration": 1500, "window_ms": 600}), "text": "a line"}
        job_id = ""
        try:
            alembic_runner.migrate_down_to(EFFECT_TURNS_PREDECESSOR)
            with alembic_engine.begin() as connection:
                job_id = _insert_generation_job(connection, world, "persona:2:0")
                connection.execute(
                    sa.text("UPDATE generation_job SET response_json = CAST(:r AS JSONB) WHERE id = :id"),
                    {"r": json.dumps(response), "id": job_id},
                )

            alembic_runner.migrate_up_to(EFFECT_TURNS_REVISION)

            with alembic_engine.connect() as connection:
                stored = connection.execute(
                    sa.text("SELECT CAST(response_json AS TEXT) FROM generation_job WHERE id = :id"), {"id": job_id}
                ).scalar_one()
            assert json.loads(stored) == response
        finally:
            with alembic_engine.begin() as connection:
                connection.execute(sa.text("DELETE FROM generation_job WHERE world = :w"), {"w": world})
            for head in alembic_runner.heads:
                alembic_runner.migrate_up_to(head)

    def test_an_already_converted_store_is_left_as_it_is(
        self, alembic_runner: MigrationContext, alembic_engine: Engine, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        """Idempotent by shape: a second pass, or a rolling deploy's double run, converts and writes nothing."""
        token = uuid4().hex[:8]
        skill_ids: dict[str, str] = {}
        job_ids: dict[str, str] = {}
        converted = [_chain(2, key="window_turns"), _timed({"turns": 3}), _timed("instant")]
        try:
            self._run(monkeypatch, token)
            alembic_runner.migrate_down_to(EFFECT_TURNS_PREDECESSOR)
            skill_ids = _seed_effect_skills(alembic_engine, token, {"converted": converted})
            job_ids = _seed_invention_jobs(alembic_engine, token, {"offered": ("offered", converted)})
            with alembic_engine.connect() as connection:
                before = _invention_job(connection, job_ids["offered"])

            with capture_logs(logging.getLogger(EFFECT_TURNS_LOGGER), level=logging.INFO) as records:
                alembic_runner.migrate_up_to(EFFECT_TURNS_REVISION)

            with alembic_engine.connect() as connection:
                assert _skill_effects(connection, skill_ids["converted"]) == converted
                assert _invention_job(connection, job_ids["offered"]) == before
            [summary] = logged_named(records, "skills_migration_summary")
            for field in (
                "converted",
                "effects_removed",
                "skills_deleted",
                "offers_converted",
                "offers_unconvertible",
            ):
                assert logged_number(summary, field) == 0, field
        finally:
            self._restore(alembic_runner, alembic_engine, skill_ids, job_ids)

    def test_each_store_logs_its_own_batches(
        self, alembic_runner: MigrationContext, alembic_engine: Engine, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        token = uuid4().hex[:8]
        skill_ids: dict[str, str] = {}
        job_ids: dict[str, str] = {}
        try:
            run_id = self._run(monkeypatch, token)
            monkeypatch.setenv(EFFECT_TURNS_BATCH_SIZE_ENV, "2")
            alembic_runner.migrate_down_to(EFFECT_TURNS_PREDECESSOR)
            skill_ids = _seed_effect_skills(alembic_engine, token, {f"s{n}": [_chain(600)] for n in range(3)})
            job_ids = _seed_invention_jobs(
                alembic_engine, token, {f"j{n}": ("offered", [_timed(2500)]) for n in range(3)}
            )

            with capture_logs(logging.getLogger(EFFECT_TURNS_LOGGER), level=logging.INFO) as records:
                alembic_runner.migrate_up_to(EFFECT_TURNS_REVISION)

            for event in ("skills_migration_batch", "offers_migration_batch"):
                batches = logged_named(records, event)
                assert [batch.levelno for batch in batches] == [logging.INFO, logging.INFO], event
                assert [logged_number(batch, "batch_number") for batch in batches] == [1, 2], event
                assert [logged_number(batch, "batch_size") for batch in batches] == [2, 1], event
                for batch in batches:
                    assert logged_extra_fields(batch) == {"migration_run_id", "batch_number", "batch_size", "dry_run"}
                    assert logged_text(batch, "migration_run_id") == run_id
                    assert batch.__dict__["dry_run"] is False
        finally:
            monkeypatch.delenv(EFFECT_TURNS_BATCH_SIZE_ENV, raising=False)
            self._restore(alembic_runner, alembic_engine, skill_ids, job_ids)

    def test_a_dry_run_writes_nothing_and_stamps_no_revision(
        self, alembic_runner: MigrationContext, alembic_engine: Engine, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        token = uuid4().hex[:8]
        skill_ids: dict[str, str] = {}
        job_ids: dict[str, str] = {}
        try:
            self._run(monkeypatch, token)
            alembic_runner.migrate_down_to(EFFECT_TURNS_PREDECESSOR)
            skill_ids = _seed_effect_skills(
                alembic_engine, token, {"legacy": [_chain(900), _timed(2500)], "malformed": [_timed(True)]}
            )
            job_ids = _seed_invention_jobs(alembic_engine, token, {"offered": ("offered", [_chain(900)])})
            with alembic_engine.connect() as connection:
                before = _invention_job(connection, job_ids["offered"])
            monkeypatch.setenv(EFFECT_TURNS_DRY_RUN_ENV, "true")

            with (
                capture_logs(logging.getLogger(EFFECT_TURNS_LOGGER), level=logging.INFO) as records,
                pytest.raises(RuntimeError, match="dry run complete; no Alembic revision was stamped"),
            ):
                alembic_runner.migrate_up_to(EFFECT_TURNS_REVISION)

            with alembic_engine.connect() as connection:
                assert _skill_effects(connection, skill_ids["legacy"]) == [_chain(900), _timed(2500)]
                assert _skill_effects(connection, skill_ids["malformed"]) == [_timed(True)]
                assert _invention_job(connection, job_ids["offered"]) == before
                quarantined = connection.execute(
                    sa.text("SELECT count(*) FROM skill_migration_quarantine WHERE skill_id = ANY(:ids)"),
                    {"ids": list(skill_ids.values())},
                ).scalar_one()
            assert quarantined == 0
            assert alembic_runner.current == EFFECT_TURNS_PREDECESSOR
            [summary] = logged_named(records, "skills_migration_summary")
            assert summary.__dict__["dry_run"] is True
            assert logged_number(summary, "converted") == 3
            assert logged_number(summary, "skills_deleted") == 1
            assert logged_number(summary, "offers_converted") == 1
        finally:
            monkeypatch.delenv(EFFECT_TURNS_DRY_RUN_ENV, raising=False)
            self._restore(alembic_runner, alembic_engine, skill_ids, job_ids)

    def test_a_dry_run_over_an_empty_store_still_raises(
        self, alembic_runner: MigrationContext, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        try:
            alembic_runner.migrate_down_to(EFFECT_TURNS_PREDECESSOR)
            monkeypatch.setenv(EFFECT_TURNS_DRY_RUN_ENV, "true")

            with pytest.raises(RuntimeError, match="dry run complete; no Alembic revision was stamped"):
                alembic_runner.migrate_up_to(EFFECT_TURNS_REVISION)

            assert alembic_runner.current == EFFECT_TURNS_PREDECESSOR
        finally:
            monkeypatch.delenv(EFFECT_TURNS_DRY_RUN_ENV, raising=False)
            for head in alembic_runner.heads:
                alembic_runner.migrate_up_to(head)

    def test_the_downgrade_refuses_while_a_turn_form_document_exists(
        self, alembic_runner: MigrationContext, alembic_engine: Engine, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        """Milliseconds were rounded away; with nothing converted the downgrade steps through as a no-op."""
        token = uuid4().hex[:8]
        skill_ids: dict[str, str] = {}
        job_ids: dict[str, str] = {}
        try:
            self._run(monkeypatch, token)
            skill_ids = _seed_effect_skills(alembic_engine, token, {"window": [_chain(1, key="window_turns")]})
            with pytest.raises(RuntimeError, match=rf"{EFFECT_TURNS_REVISION} is irreversible: 1 stored skill"):
                alembic_runner.migrate_down_to(EFFECT_TURNS_PREDECESSOR)
            assert alembic_runner.current == EFFECT_TURNS_REVISION

            _delete_effect_rows(alembic_engine, skill_ids, {})
            job_ids = _seed_invention_jobs(alembic_engine, token, {"offered": ("offered", [_timed({"turns": 2})])})
            with pytest.raises(RuntimeError, match=r"is irreversible: 0 stored skill\(s\) and 1 offered candidate"):
                alembic_runner.migrate_down_to(EFFECT_TURNS_PREDECESSOR)
            assert alembic_runner.current == EFFECT_TURNS_REVISION

            _delete_effect_rows(alembic_engine, {}, job_ids)
            history = _seed_invention_jobs(alembic_engine, token, {"granted": ("granted", [_timed({"turns": 2})])})
            job_ids |= history
            alembic_runner.migrate_down_to(EFFECT_TURNS_PREDECESSOR)
            assert alembic_runner.current == EFFECT_TURNS_PREDECESSOR
        finally:
            self._restore(alembic_runner, alembic_engine, skill_ids, job_ids)

    def test_a_populated_store_with_nothing_pending_upgrades_with_no_env(
        self, alembic_runner: MigrationContext, alembic_engine: Engine
    ) -> None:
        token = uuid4().hex[:8]
        skill_ids: dict[str, str] = {}
        job_ids: dict[str, str] = {}
        effects = [_timed("instant"), {"form": "convert", "from": "hp", "to": "will", "ratio": 0.15}]
        try:
            alembic_runner.migrate_down_to(EFFECT_TURNS_PREDECESSOR)
            skill_ids = _seed_effect_skills(alembic_engine, token, {"untimed": effects})
            job_ids = _seed_invention_jobs(alembic_engine, token, {"offered": ("offered", effects)})

            alembic_runner.migrate_up_to(EFFECT_TURNS_REVISION)

            with alembic_engine.connect() as connection:
                assert _skill_effects(connection, skill_ids["untimed"]) == effects
                assert _invention_job(connection, job_ids["offered"]).response_json["skill"]["effects"] == effects
            assert alembic_runner.current == EFFECT_TURNS_REVISION
        finally:
            self._restore(alembic_runner, alembic_engine, skill_ids, job_ids)


def _hp(op: str, value: object) -> dict[str, Any]:
    return {"field": "hp_pct", "op": op, "value": value}


def _when_effect(when: object) -> dict[str, Any]:
    """A post-A6 simple effect (``{"turns": 1}``) carrying ``when``, so only the threshold can refuse it."""
    return {**_timed({"turns": 1}), "when": when}


def _aura(when: object) -> dict[str, Any]:
    """The shape of ``contract/fixtures/effect/valid/06_aura.json`` with ``when`` swapped in."""
    return {"form": "aura", "radius": 120, "disposition_delta": -0.3, "when": when}


def _context_pattern(where: object) -> dict[str, Any]:
    return {**WINDOWED_PATTERNS["context"][1], "where": where}


def _seed_hp_pct_motifs(
    alembic_engine: Engine, token: str, motifs: dict[str, tuple[str, str, dict[str, Any]]]
) -> dict[str, str]:
    """One mined motif per name, ``(status, kind, pattern)``, with no ``window_ticks`` (post-``c7a5d92e1f38``)."""
    ids = {name: f"mined:{token}:hp:{name}" for name in motifs}
    with alembic_engine.begin() as connection:
        for name, (status, kind, pattern) in motifs.items():
            connection.execute(
                sa.text(
                    "INSERT INTO mined_motif (world, actor, motif_id, document, source_window, prompt_hash, status)"
                    " VALUES ('w', :actor, :motif, CAST(:doc AS JSONB), '[]', 'hash', :status)"
                ),
                {
                    "actor": f"player:{token}",
                    "motif": ids[name],
                    "doc": json.dumps(_windowed_document(ids[name], kind, pattern, None)),
                    "status": status,
                },
            )
    return ids


def _delete_hp_pct_motifs(alembic_engine: Engine, ids: dict[str, str]) -> None:
    with alembic_engine.begin() as connection:
        connection.execute(sa.text("DELETE FROM mined_motif WHERE motif_id = ANY(:ids)"), {"ids": list(ids.values())})


def _hp_pct_migration() -> ModuleType:
    """The version file loaded by path: ``oracle/alembic/versions`` is not a package."""
    spec = importlib.util.spec_from_file_location("hp_pct_migration", HP_PCT_MIGRATION_FILE)
    assert spec is not None
    assert spec.loader is not None
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


def _stored_skill(connection: Connection, skill_id: str) -> dict[str, Any]:
    document: dict[str, Any] = connection.execute(
        sa.text("SELECT skill_json FROM skills WHERE id = :id"), {"id": skill_id}
    ).scalar_one()
    return document


def _first_when_value(skill: Skill) -> object:
    """The value of the first effect's ``when`` leaf, narrowed through the effect and condition unions."""
    effect = skill.effects[0]
    assert isinstance(effect, SimpleEffect | AuraEffect)
    assert isinstance(effect.when, LeafCondition)
    return effect.when.value


def _is_int_zero(value: object) -> bool:
    return isinstance(value, int) and not isinstance(value, bool) and value == 0


class TestHpPctThresholdMigration:
    """D-PCT (RFC 0013 S3, #795): stored ``hp_pct`` thresholds become percents once, before the strict reader.

    Each case steps back to the predecessor, seeds raw rows in their post-A6
    shape, runs exactly this revision, and in its ``finally`` deletes what it
    seeded before restoring every head. The downgrade is a no-op, so stepping
    back never refuses.
    """

    FRACTIONS: ClassVar[dict[float, int]] = {0.5: 50, 0.25: 25, 0.29: 29, 0.999: 100, 0.004: 0}
    UNTOUCHED: ClassVar[list[object]] = [0, 0.0, 1, 1.0, 12.5, 100, 150, True]
    NEGATIVES: ClassVar[list[float]] = [-5, -0.5, -0.0001]
    OPS: ClassVar[list[str]] = ["eq", "ne", "lt", "le", "gt", "ge"]
    NESTED: ClassVar[dict[str, Any]] = {
        "all": [{"any": [_hp("lt", 0.3), {"not": _hp("ge", 0.2)}]}, {"field": "mana_pct", "op": "lt", "value": 0.5}]
    }
    NESTED_AFTER: ClassVar[dict[str, Any]] = {
        "all": [{"any": [_hp("lt", 30), {"not": _hp("ge", 20)}]}, {"field": "mana_pct", "op": "lt", "value": 0.5}]
    }
    SUMMARY_FIELDS: ClassVar[set[str]] = {
        "migration_run_id",
        "dry_run",
        "leaves_rewritten",
        "leaves_clamped",
        "skills_rewritten",
        "offers_rewritten",
        "motifs_rewritten",
        "leaves_left_invalid",
    }

    @staticmethod
    def _run(monkeypatch: pytest.MonkeyPatch, token: str) -> str:
        run_id = f"test-{token}"
        monkeypatch.setenv(HP_PCT_RUN_ID_ENV, run_id)
        return run_id

    @staticmethod
    def _restore(
        alembic_runner: MigrationContext,
        alembic_engine: Engine,
        skill_ids: dict[str, str],
        job_ids: dict[str, str],
        motif_ids: dict[str, str],
    ) -> None:
        _delete_effect_rows(alembic_engine, skill_ids, job_ids)
        _delete_hp_pct_motifs(alembic_engine, motif_ids)
        for head in alembic_runner.heads:
            alembic_runner.migrate_up_to(head)

    @staticmethod
    def _migrate(alembic_runner: MigrationContext) -> list[logging.LogRecord]:
        with capture_logs(logging.getLogger(HP_PCT_LOGGER), level=logging.INFO) as records:
            alembic_runner.migrate_up_to(HP_PCT_REVISION)
        return records

    def test_a_stored_fraction_reads_back_as_a_percent(
        self, alembic_runner: MigrationContext, alembic_engine: Engine, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        """R1: a stored ``ge 0.5`` reads back as ``ge 50`` and validates on the strict reader."""
        token = uuid4().hex[:8]
        skill_ids: dict[str, str] = {}
        effects = [_when_effect(_hp("ge", 0.5))]
        try:
            self._run(monkeypatch, token)
            alembic_runner.migrate_down_to(HP_PCT_PREDECESSOR)
            with pytest.raises(ValidationError):
                Skill.model_validate(_legacy_skill("seed", effects))
            skill_ids = _seed_effect_skills(alembic_engine, token, {"fraction": effects})

            self._migrate(alembic_runner)

            with alembic_engine.connect() as connection:
                stored = _stored_skill(connection, skill_ids["fraction"])
            assert stored["effects"][0]["when"] == _hp("ge", 50)
            assert _first_when_value(Skill.model_validate(stored)) == 50
        finally:
            self._restore(alembic_runner, alembic_engine, skill_ids, {}, {})

    def test_a_stored_negative_is_clamped_to_0_in_every_store(
        self, alembic_runner: MigrationContext, alembic_engine: Engine, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        """R3: a negative threshold reads back as 0 in a skill, an offered candidate and a mined motif."""
        token = uuid4().hex[:8]
        skill_ids: dict[str, str] = {}
        job_ids: dict[str, str] = {}
        motif_ids: dict[str, str] = {}
        effects = [_when_effect(_hp("ge", -5))]
        where = {"all": [_hp("ge", -5), {"field": "enemies_in_range", "op": "ge", "value": 1}]}
        try:
            self._run(monkeypatch, token)
            alembic_runner.migrate_down_to(HP_PCT_PREDECESSOR)
            skill_ids = _seed_effect_skills(alembic_engine, token, {"negative": effects})
            job_ids = _seed_invention_jobs(alembic_engine, token, {"offered": ("offered", effects)})
            motif_ids = _seed_hp_pct_motifs(
                alembic_engine, token, {"context": ("active", "context", _context_pattern(where))}
            )
            with alembic_engine.connect() as connection:
                seeded_skill = _stored_skill(connection, skill_ids["negative"])
                seeded_offer = _invention_job(connection, job_ids["offered"]).response_json["skill"]
                seeded_motif = _mined_document(connection, motif_ids["context"])
            with pytest.raises(ValidationError):
                Skill.model_validate(seeded_skill)
            with pytest.raises(ValidationError):
                Skill.model_validate(seeded_offer)
            with pytest.raises(ValidationError):
                ContextMotif.model_validate(seeded_motif)
            with pytest.raises(MotifCompileError) as refused:
                compile_motif(seeded_motif)
            assert refused.value.code == "condition_pct_threshold"

            self._migrate(alembic_runner)

            with alembic_engine.connect() as connection:
                skill = _stored_skill(connection, skill_ids["negative"])
                offer = _invention_job(connection, job_ids["offered"]).response_json["skill"]
                motif = _mined_document(connection, motif_ids["context"])
            assert skill["effects"][0]["when"] == _hp("ge", 0)
            assert _first_when_value(Skill.model_validate(skill)) == 0
            assert offer["effects"][0]["when"] == _hp("ge", 0)
            assert _first_when_value(Skill.model_validate(offer)) == 0
            assert motif["pattern"]["where"]["all"][0] == _hp("ge", 0)
            assert _is_int_zero(motif["pattern"]["where"]["all"][0]["value"])
            ContextMotif.model_validate(motif)
            compile_motif(motif)
        finally:
            self._restore(alembic_runner, alembic_engine, skill_ids, job_ids, motif_ids)

    def test_fractions_convert_by_the_rule_and_percents_are_left_alone(
        self, alembic_runner: MigrationContext, alembic_engine: Engine, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        token = uuid4().hex[:8]
        skill_ids: dict[str, str] = {}
        fractions = list(self.FRACTIONS)
        try:
            self._run(monkeypatch, token)
            alembic_runner.migrate_down_to(HP_PCT_PREDECESSOR)
            skill_ids = _seed_effect_skills(
                alembic_engine,
                token,
                {
                    **{f"fraction_{n}": [_when_effect(_hp("lt", value))] for n, value in enumerate(fractions)},
                    **{f"untouched_{n}": [_when_effect(_hp("lt", value))] for n, value in enumerate(self.UNTOUCHED)},
                },
            )

            self._migrate(alembic_runner)

            with alembic_engine.connect() as connection:
                for n, value in enumerate(fractions):
                    stored = _skill_effects(connection, skill_ids[f"fraction_{n}"])
                    assert stored == [_when_effect(_hp("lt", self.FRACTIONS[value]))], value
                    assert stored is not None
                    assert type(stored[0]["when"]["value"]) is int, value
                for n, kept in enumerate(self.UNTOUCHED):
                    stored = _skill_effects(connection, skill_ids[f"untouched_{n}"])
                    assert stored == [_when_effect(_hp("lt", kept))], kept
                    assert stored is not None
                    assert type(stored[0]["when"]["value"]) is type(kept), kept
        finally:
            self._restore(alembic_runner, alembic_engine, skill_ids, {}, {})

    def test_a_negative_is_clamped_to_the_integer_0_under_every_op_and_at_any_depth(
        self, alembic_runner: MigrationContext, alembic_engine: Engine, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        token = uuid4().hex[:8]
        skill_ids: dict[str, str] = {}
        listed = [-5, -0.5, -0.0001, 0.25, 20, 0, 150]
        try:
            self._run(monkeypatch, token)
            alembic_runner.migrate_down_to(HP_PCT_PREDECESSOR)
            skill_ids = _seed_effect_skills(
                alembic_engine,
                token,
                {
                    **{
                        f"negative_{n}": [_when_effect(_hp(op, value)) for op in self.OPS]
                        for n, value in enumerate(self.NEGATIVES)
                    },
                    "listed": [_when_effect(_hp("in", listed))],
                    "nested": [_when_effect({"any": [{"not": _hp("lt", -1)}]})],
                    "aura": [_aura(_hp("gt", -5))],
                    "negative_zero": [_when_effect(_hp("ge", -0.0))],
                },
            )

            self._migrate(alembic_runner)

            with alembic_engine.connect() as connection:
                for n in range(len(self.NEGATIVES)):
                    stored = _skill_effects(connection, skill_ids[f"negative_{n}"])
                    assert stored == [_when_effect(_hp(op, 0)) for op in self.OPS], n
                    assert stored is not None
                    assert all(_is_int_zero(effect["when"]["value"]) for effect in stored), n
                assert _skill_effects(connection, skill_ids["listed"]) == [
                    _when_effect(_hp("in", [0, 0, 0, 25, 20, 0, 150]))
                ]
                assert _skill_effects(connection, skill_ids["nested"]) == [
                    _when_effect({"any": [{"not": _hp("lt", 0)}]})
                ]
                assert _skill_effects(connection, skill_ids["aura"]) == [_aura(_hp("gt", 0))]
                assert _skill_effects(connection, skill_ids["negative_zero"]) == [_when_effect(_hp("ge", 0))]
        finally:
            self._restore(alembic_runner, alembic_engine, skill_ids, {}, {})

    def test_trees_lists_and_other_fields(
        self, alembic_runner: MigrationContext, alembic_engine: Engine, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        token = uuid4().hex[:8]
        skill_ids: dict[str, str] = {}
        other_fields = [
            _when_effect({"field": "mana_pct", "op": "lt", "value": 0.5}),
            _when_effect({"field": "mana_pct", "op": "lt", "value": -1}),
            _when_effect({"field": "target_will_pct", "op": "lt", "value": 0.5}),
        ]
        composed = [_chain(2, key="window_turns"), {"form": "convert", "from": "hp", "to": "will", "ratio": 0.15}]
        try:
            self._run(monkeypatch, token)
            alembic_runner.migrate_down_to(HP_PCT_PREDECESSOR)
            skill_ids = _seed_effect_skills(
                alembic_engine,
                token,
                {
                    "nested": [_when_effect(self.NESTED)],
                    "listed": [_when_effect(_hp("in", [0.1, 20, 0.5, 0, "x"]))],
                    "other_fields": other_fields,
                    "aura": [_aura(_hp("le", 0.4))],
                    "composed": [*composed, _when_effect(_hp("ge", 0.5))],
                },
            )

            self._migrate(alembic_runner)

            with alembic_engine.connect() as connection:
                assert _skill_effects(connection, skill_ids["nested"]) == [_when_effect(self.NESTED_AFTER)]
                assert _skill_effects(connection, skill_ids["listed"]) == [
                    _when_effect(_hp("in", [10, 20, 50, 0, "x"]))
                ]
                assert _skill_effects(connection, skill_ids["other_fields"]) == other_fields
                assert _skill_effects(connection, skill_ids["aura"]) == [_aura(_hp("le", 40))]
                assert _skill_effects(connection, skill_ids["composed"]) == [
                    *composed,
                    _when_effect(_hp("ge", 50)),
                ]
        finally:
            self._restore(alembic_runner, alembic_engine, skill_ids, {}, {})

    def test_offers_and_mined_motifs_are_rewritten_and_history_is_left_alone(
        self, alembic_runner: MigrationContext, alembic_engine: Engine, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        token = uuid4().hex[:8]
        job_ids: dict[str, str] = {}
        motif_ids: dict[str, str] = {}
        effects = [_when_effect(_hp("ge", 0.5)), _aura(_hp("lt", 0.3))]
        try:
            self._run(monkeypatch, token)
            alembic_runner.migrate_down_to(HP_PCT_PREDECESSOR)
            job_ids = _seed_invention_jobs(
                alembic_engine, token, {"offered": ("offered", effects), "granted": ("granted", effects)}
            )
            motif_ids = _seed_hp_pct_motifs(
                alembic_engine,
                token,
                {
                    "active": ("active", "context", _context_pattern(_hp("lt", 0.3))),
                    "dropped": ("dropped", "context", _context_pattern(self.NESTED)),
                    "sequence": ("active", "sequence", WINDOWED_PATTERNS["sequence"][1]),
                },
            )
            with alembic_engine.connect() as connection:
                before = {name: _invention_job(connection, job_id) for name, job_id in job_ids.items()}
                sequence_before = _mined_document(connection, motif_ids["sequence"])

            self._migrate(alembic_runner)

            with alembic_engine.connect() as connection:
                after = {name: _invention_job(connection, job_id) for name, job_id in job_ids.items()}
                active = _mined_document(connection, motif_ids["active"])
                dropped = _mined_document(connection, motif_ids["dropped"])
                sequence = _mined_document(connection, motif_ids["sequence"])
            offered = after["offered"].response_json
            assert offered["skill"]["effects"] == [_when_effect(_hp("ge", 50)), _aura(_hp("lt", 30))]
            assert offered["raw"] == before["offered"].response_json["raw"]
            assert offered["document"] == before["offered"].response_json["document"]
            assert after["offered"].status == "offered"
            Skill.model_validate(offered["skill"])
            assert after["granted"] == before["granted"]
            assert active["pattern"]["where"] == _hp("lt", 30)
            assert dropped["pattern"]["where"] == self.NESTED_AFTER
            ContextMotif.model_validate(active)
            ContextMotif.model_validate(dropped)
            assert sequence == sequence_before
        finally:
            self._restore(alembic_runner, alembic_engine, {}, job_ids, motif_ids)

    def test_every_seeded_store_reads_back_through_its_real_reader(
        self, alembic_runner: MigrationContext, alembic_engine: Engine, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        """After the run, no numeric ``hp_pct`` threshold is left for a shared read path to raise on."""
        token = uuid4().hex[:8]
        skill_ids: dict[str, str] = {}
        job_ids: dict[str, str] = {}
        motif_ids: dict[str, str] = {}
        skills = {
            "fractions": [_when_effect(_hp("lt", value)) for value in self.FRACTIONS],
            "negatives": [_when_effect(_hp(op, -5)) for op in self.OPS],
            "boundaries": [_when_effect(_hp("lt", value)) for value in (0, 0.0, 1, 1.0, 12.5, 100, 150)],
            "nested": [_when_effect(self.NESTED)],
            "listed": [_when_effect(_hp("in", [-5, -0.5, 0.25, 20, 0, 150]))],
            "aura": [_aura(_hp("gt", -5)), _aura(_hp("le", 0.4))],
        }
        try:
            self._run(monkeypatch, token)
            alembic_runner.migrate_down_to(HP_PCT_PREDECESSOR)
            skill_ids = _seed_effect_skills(alembic_engine, token, skills)
            job_ids = _seed_invention_jobs(
                alembic_engine,
                token,
                {f"offered_{name}": ("offered", effects) for name, effects in skills.items()},
            )
            motif_ids = _seed_hp_pct_motifs(
                alembic_engine,
                token,
                {
                    "active": ("active", "context", _context_pattern({"all": [_hp("ge", -5), self.NESTED]})),
                    "dropped": ("dropped", "context", _context_pattern(_hp("in", [0.25, -1, 50]))),
                },
            )

            self._migrate(alembic_runner)

            with alembic_engine.connect() as connection:
                for skill_id in skill_ids.values():
                    Skill.model_validate(_stored_skill(connection, skill_id))
                for job_id in job_ids.values():
                    Skill.model_validate(_invention_job(connection, job_id).response_json["skill"])
                for motif_id in motif_ids.values():
                    document = _mined_document(connection, motif_id)
                    ContextMotif.model_validate(document)
                    compile_motif(document)
        finally:
            self._restore(alembic_runner, alembic_engine, skill_ids, job_ids, motif_ids)

    def test_the_summary_counts_what_was_seeded(
        self, alembic_runner: MigrationContext, alembic_engine: Engine, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        token = uuid4().hex[:8]
        skill_ids: dict[str, str] = {}
        job_ids: dict[str, str] = {}
        motif_ids: dict[str, str] = {}
        # name: (effects, leaves rewritten, leaves clamped)
        skills: dict[str, tuple[list[dict[str, Any]], int, int]] = {
            "fraction": ([_when_effect(_hp("ge", 0.5))], 1, 0),
            "negative": ([_when_effect(_hp("lt", -5)), _aura(_hp("gt", -1))], 0, 2),
            "mixed_in": ([_when_effect(_hp("in", [-5, 0.25, 20]))], 1, 1),
            "nested": ([_when_effect(self.NESTED)], 2, 0),
            "valid": ([_when_effect(_hp("lt", 30)), _when_effect(_hp("eq", 0))], 0, 0),
        }
        jobs: dict[str, tuple[str, list[dict[str, Any]], int, int]] = {
            "offered": ("offered", [_when_effect(_hp("le", 0.4)), _when_effect(_hp("ne", -2))], 1, 1),
            "granted": ("granted", [_when_effect(_hp("ge", 0.5))], 0, 0),
        }
        motifs: dict[str, tuple[str, str, dict[str, Any], int, int]] = {
            "active": (
                "active",
                "context",
                _context_pattern({"all": [_hp("ge", -5), {"field": "enemies_in_range", "op": "ge", "value": 1}]}),
                0,
                1,
            ),
            "dropped": ("dropped", "context", _context_pattern(_hp("lt", 0.3)), 1, 0),
            "sequence": ("active", "sequence", WINDOWED_PATTERNS["sequence"][1], 0, 0),
        }
        tallies = [
            *((rewritten, clamped) for _, rewritten, clamped in skills.values()),
            *((rewritten, clamped) for _, _, rewritten, clamped in jobs.values()),
            *((rewritten, clamped) for _, _, _, rewritten, clamped in motifs.values()),
        ]
        try:
            run_id = self._run(monkeypatch, token)
            alembic_runner.migrate_down_to(HP_PCT_PREDECESSOR)
            skill_ids = _seed_effect_skills(
                alembic_engine, token, {name: effects for name, (effects, _, _) in skills.items()}
            )
            job_ids = _seed_invention_jobs(
                alembic_engine, token, {name: (status, effects) for name, (status, effects, _, _) in jobs.items()}
            )
            motif_ids = _seed_hp_pct_motifs(
                alembic_engine,
                token,
                {name: (status, kind, pattern) for name, (status, kind, pattern, _, _) in motifs.items()},
            )

            records = self._migrate(alembic_runner)

            [summary] = logged_named(records, "hp_pct_migration_summary")
            assert summary.levelno == logging.INFO
            assert logged_extra_fields(summary) == self.SUMMARY_FIELDS
            assert logged_text(summary, "migration_run_id") == run_id
            assert summary.__dict__["dry_run"] is False
            assert logged_number(summary, "leaves_rewritten") == sum(rewritten for rewritten, _ in tallies) == 6
            assert logged_number(summary, "leaves_clamped") == sum(clamped for _, clamped in tallies) == 5
            assert logged_number(summary, "skills_rewritten") == sum(1 for _, r, c in skills.values() if r or c) == 4
            assert logged_number(summary, "offers_rewritten") == 1
            assert logged_number(summary, "motifs_rewritten") == 2
            assert logged_number(summary, "leaves_left_invalid") == 0
        finally:
            self._restore(alembic_runner, alembic_engine, skill_ids, job_ids, motif_ids)

    def test_each_store_logs_its_own_batches(
        self, alembic_runner: MigrationContext, alembic_engine: Engine, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        token = uuid4().hex[:8]
        skill_ids: dict[str, str] = {}
        try:
            run_id = self._run(monkeypatch, token)
            monkeypatch.setenv(HP_PCT_BATCH_SIZE_ENV, "2")
            alembic_runner.migrate_down_to(HP_PCT_PREDECESSOR)
            skill_ids = _seed_effect_skills(
                alembic_engine, token, {f"s{n}": [_when_effect(_hp("ge", 0.5))] for n in range(3)}
            )

            records = self._migrate(alembic_runner)

            for event in ("hp_pct_skills_batch", "hp_pct_offers_batch", "hp_pct_motifs_batch"):
                batches = logged_named(records, event)
                assert all(batch.levelno == logging.INFO for batch in batches), event
                for batch in batches:
                    assert logged_extra_fields(batch) == {
                        "migration_run_id",
                        "batch_number",
                        "batch_size",
                        "rewritten_ids",
                        "dry_run",
                    }
                    assert logged_text(batch, "migration_run_id") == run_id
                    assert batch.__dict__["dry_run"] is False
            skill_batches = logged_named(records, "hp_pct_skills_batch")
            assert len(skill_batches) >= 2
            assert [logged_number(batch, "batch_number") for batch in skill_batches] == list(
                range(1, len(skill_batches) + 1)
            )
            assert all(logged_number(batch, "batch_size") <= 2 for batch in skill_batches)
            rewritten = [skill_id for batch in skill_batches for skill_id in logged_list(batch, "rewritten_ids")]
            assert sorted(rewritten) == sorted(skill_ids.values()), "each batch names the rows it rewrote"
        finally:
            monkeypatch.delenv(HP_PCT_BATCH_SIZE_ENV, raising=False)
            self._restore(alembic_runner, alembic_engine, skill_ids, {}, {})

    def test_a_second_run_changes_nothing_and_the_downgrade_is_a_no_op(
        self, alembic_runner: MigrationContext, alembic_engine: Engine, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        token = uuid4().hex[:8]
        skill_ids: dict[str, str] = {}
        job_ids: dict[str, str] = {}
        motif_ids: dict[str, str] = {}
        effects = [_when_effect(_hp("ge", 0.5)), _aura(_hp("gt", -5)), _when_effect(_hp("in", [0.25, -1, 30]))]
        try:
            self._run(monkeypatch, token)
            alembic_runner.migrate_down_to(HP_PCT_PREDECESSOR)
            skill_ids = _seed_effect_skills(alembic_engine, token, {"seeded": effects})
            job_ids = _seed_invention_jobs(alembic_engine, token, {"offered": ("offered", effects)})
            motif_ids = _seed_hp_pct_motifs(
                alembic_engine, token, {"context": ("active", "context", _context_pattern(self.NESTED))}
            )
            alembic_runner.migrate_up_to(HP_PCT_REVISION)
            with alembic_engine.connect() as connection:
                first = (
                    _stored_skill(connection, skill_ids["seeded"]),
                    _invention_job(connection, job_ids["offered"]),
                    _mined_document(connection, motif_ids["context"]),
                )

            alembic_runner.migrate_down_to(HP_PCT_PREDECESSOR)
            assert alembic_runner.current == HP_PCT_PREDECESSOR
            with alembic_engine.connect() as connection:
                downgraded = (
                    _stored_skill(connection, skill_ids["seeded"]),
                    _invention_job(connection, job_ids["offered"]),
                    _mined_document(connection, motif_ids["context"]),
                )
            assert downgraded == first

            records = self._migrate(alembic_runner)

            with alembic_engine.connect() as connection:
                second = (
                    _stored_skill(connection, skill_ids["seeded"]),
                    _invention_job(connection, job_ids["offered"]),
                    _mined_document(connection, motif_ids["context"]),
                )
            assert second == first
            [summary] = logged_named(records, "hp_pct_migration_summary")
            for field in self.SUMMARY_FIELDS - {"migration_run_id", "dry_run"}:
                assert logged_number(summary, field) == 0, field
        finally:
            self._restore(alembic_runner, alembic_engine, skill_ids, job_ids, motif_ids)

    def test_a_dry_run_counts_writes_nothing_and_stamps_no_revision(
        self, alembic_runner: MigrationContext, alembic_engine: Engine, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        token = uuid4().hex[:8]
        skill_ids: dict[str, str] = {}
        job_ids: dict[str, str] = {}
        motif_ids: dict[str, str] = {}
        effects = [_when_effect(_hp("ge", 0.5)), _when_effect(_hp("lt", -5))]
        try:
            self._run(monkeypatch, token)
            alembic_runner.migrate_down_to(HP_PCT_PREDECESSOR)
            skill_ids = _seed_effect_skills(alembic_engine, token, {"seeded": effects})
            job_ids = _seed_invention_jobs(alembic_engine, token, {"offered": ("offered", effects)})
            motif_ids = _seed_hp_pct_motifs(
                alembic_engine, token, {"context": ("active", "context", _context_pattern(_hp("ge", -5)))}
            )
            with alembic_engine.connect() as connection:
                before = (
                    _stored_skill(connection, skill_ids["seeded"]),
                    _invention_job(connection, job_ids["offered"]),
                    _mined_document(connection, motif_ids["context"]),
                )
            monkeypatch.setenv(HP_PCT_DRY_RUN_ENV, "true")

            with (
                capture_logs(logging.getLogger(HP_PCT_LOGGER), level=logging.INFO) as records,
                pytest.raises(RuntimeError, match="dry run complete; no Alembic revision was stamped"),
            ):
                alembic_runner.migrate_up_to(HP_PCT_REVISION)

            with alembic_engine.connect() as connection:
                after = (
                    _stored_skill(connection, skill_ids["seeded"]),
                    _invention_job(connection, job_ids["offered"]),
                    _mined_document(connection, motif_ids["context"]),
                )
            assert after == before
            assert alembic_runner.current == HP_PCT_PREDECESSOR
            [summary] = logged_named(records, "hp_pct_migration_summary")
            assert summary.__dict__["dry_run"] is True
            assert logged_number(summary, "leaves_rewritten") == 2
            assert logged_number(summary, "leaves_clamped") == 3
            assert logged_number(summary, "skills_rewritten") == 1
            assert logged_number(summary, "offers_rewritten") == 1
            assert logged_number(summary, "motifs_rewritten") == 1
            assert logged_number(summary, "leaves_left_invalid") == 0
        finally:
            monkeypatch.delenv(HP_PCT_DRY_RUN_ENV, raising=False)
            self._restore(alembic_runner, alembic_engine, skill_ids, job_ids, motif_ids)

    def test_a_populated_store_with_nothing_pending_upgrades_with_no_env(
        self, alembic_runner: MigrationContext, alembic_engine: Engine
    ) -> None:
        token = uuid4().hex[:8]
        skill_ids: dict[str, str] = {}
        job_ids: dict[str, str] = {}
        motif_ids: dict[str, str] = {}
        effects = [_when_effect(_hp("lt", 30)), _when_effect(_hp("in", [0, 1, 100])), _aura(_hp("eq", 0))]
        try:
            alembic_runner.migrate_down_to(HP_PCT_PREDECESSOR)
            skill_ids = _seed_effect_skills(alembic_engine, token, {"valid": effects})
            job_ids = _seed_invention_jobs(alembic_engine, token, {"offered": ("offered", effects)})
            motif_ids = _seed_hp_pct_motifs(
                alembic_engine, token, {"context": ("active", "context", _context_pattern(_hp("le", 25)))}
            )

            records = self._migrate(alembic_runner)

            with alembic_engine.connect() as connection:
                assert _skill_effects(connection, skill_ids["valid"]) == effects
                assert _invention_job(connection, job_ids["offered"]).response_json["skill"]["effects"] == effects
                assert _mined_document(connection, motif_ids["context"])["pattern"]["where"] == _hp("le", 25)
            assert alembic_runner.current == HP_PCT_REVISION
            [summary] = logged_named(records, "hp_pct_migration_summary")
            for field in self.SUMMARY_FIELDS - {"migration_run_id", "dry_run"}:
                assert logged_number(summary, field) == 0, field
        finally:
            self._restore(alembic_runner, alembic_engine, skill_ids, job_ids, motif_ids)


class TestHpPctPureRules:
    """The raise-before-stamp guard, through the version file's pure functions.

    No realistic stored row leaves a numeric ``hp_pct`` threshold the rewrite
    cannot repair, so the guard's input is tested here rather than by seeding.
    """

    @pytest.mark.parametrize(
        ("node", "count"),
        [
            (_hp("ge", 0.5), 1),
            (_hp("ge", -5), 1),
            (_hp("in", [0.5, -1, 20, 0.25]), 3),
            ({"all": [{"not": _hp("lt", 0.3)}, {"any": [_hp("gt", -0.0001)]}]}, 2),
            (_hp("ge", 0), 0),
            (_hp("ge", 1), 0),
            (_hp("ge", 100), 0),
            (_hp("eq", True), 0),
            (_hp("eq", "x"), 0),
            (_hp("in", [0, 1, 100, "x", None]), 0),
            ({"field": "mana_pct", "op": "lt", "value": 0.5}, 0),
            ({"all": [_hp("lt", 30), {"not": _hp("ge", 50)}]}, 0),
        ],
        ids=str,
    )
    def test_the_verifier_counts_every_numeric_value_that_is_not_a_percent(self, node: object, count: int) -> None:
        assert _hp_pct_migration()._invalid_threshold_values(node) == count

    def test_the_verifier_is_independent_of_the_rewriter(self) -> None:
        module = _hp_pct_migration()
        node = {"all": [_hp("lt", 0.3), _hp("in", [-5, 0.5])]}

        rewritten, rewritten_leaves, clamped_leaves = module._rewrite_condition(node)

        assert module._invalid_threshold_values(node) == 3
        assert module._invalid_threshold_values(rewritten) == 0
        assert (rewritten_leaves, clamped_leaves) == (2, 1)

    def test_the_guard_passes_on_zero_and_raises_naming_the_count(self) -> None:
        module = _hp_pct_migration()

        module._require_none_left_invalid(0)
        with pytest.raises(RuntimeError, match=r"left 2 hp_pct threshold\(s\).*no Alembic revision was stamped"):
            module._require_none_left_invalid(2)
