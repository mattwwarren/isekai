from collections.abc import Sequence
from uuid import uuid4

import sqlalchemy as sa
from alembic.runtime.migration import MigrationContext as AlembicMigrationContext
from pytest_alembic.runner import MigrationContext
from sqlalchemy import Engine

# Constants for migration testing
FIRST_DIRECTIVE_INDEX = 0
BASE_MIGRATION = "base"

MODEL_CALL_KIND_REVISION = "e8b4c1f70d92"
"""The revision that adds ``model_call.kind`` and derives it for rows that predate it."""

MODEL_CALL_KIND_PREDECESSOR = "a7c3e91d5f28"
"""Its ``down_revision``: the last schema a row could be written under without a ``kind``."""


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
