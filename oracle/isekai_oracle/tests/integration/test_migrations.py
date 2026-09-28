import json
import logging
from collections.abc import Sequence
from typing import Any
from uuid import uuid4

import pytest
import sqlalchemy as sa
from alembic.runtime.migration import MigrationContext as AlembicMigrationContext
from pytest_alembic.runner import MigrationContext
from sqlalchemy import Connection, Engine

from isekai_oracle.tests.helpers.logs import capture_logs, logged_number, logged_text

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


def _simple(target: str, op: str, value: float) -> dict[str, Any]:
    return {"target": target, "op": op, "value": value, "duration": "instant"}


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
