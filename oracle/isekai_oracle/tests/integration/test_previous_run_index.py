"""The previous run's lookup is served by its partial expression index, against Postgres (#596).

RFC 0010 D-MEMORY.
``turn.previous_run`` reads the newest ``world_rotation`` audit row of a turn
to a rotation out of ``activity_log``, a table every other audited write
shares. ``ix_activity_log_world_rotation`` serves that lookup only while the
query's expressions are textually the index's: a drift degrades silently to a
newest-first walk of ``ix_activity_log_created_at``. These tests plan the exact
statement ``previous_run`` sent and read which index the planner chose, and
pin the literal text that lets it choose. Behaviour is
``test_previous_run_record.py``'s.
"""

from __future__ import annotations

import json
from collections.abc import Iterator

import pytest
import sqlalchemy as sa
from sqlalchemy.ext.asyncio import AsyncEngine, AsyncSession

from isekai_oracle.core.config import settings
from isekai_oracle.floors import turn
from isekai_oracle.tests.integration.support.runs import die
from isekai_oracle.tests.integration.support.statements import _capture_statements

TURN_INDEX_NAME = "ix_activity_log_world_rotation"
"""Spelled out, not imported from the model, so renaming the model's constant cannot make the test pass by itself."""

CREATED_AT_INDEX = "ix_activity_log_created_at"
LOOKUP_MARKER = "activity_log"
NOISE_ROWS = 2000
OTHER_WORLD_ROWS = 100
NOWHERE = "a-world-with-no-turn"

_SEED_NOISE = sa.text(
    "INSERT INTO activity_log (action, resource_type, details, created_at) "
    "SELECT 'read', CASE WHEN g % 2 = 0 THEN 'user' ELSE 'document' END, '{}'::jsonb, "
    "now() + make_interval(secs => g + 60) "
    "FROM generate_series(1, :rows) AS g"
)
"""Unrelated audit rows, every one NEWER than the target turn, so a newest-first walk crosses all of them."""

_SEED_OTHER_WORLDS = sa.text(
    "INSERT INTO activity_log (action, resource_type, details) "
    "SELECT 'update', 'world_rotation', jsonb_build_object("
    "'operation', CASE WHEN g % 5 = 0 THEN 'reset' ELSE 'turn' END, "
    "'world', 'other-' || (g % 10), 'rotation', g % 7, 'run', 'run:other-' || g) "
    "FROM generate_series(1, :rows) AS g"
)
"""``world_rotation`` rows of other worlds: inside the partial index, never a match."""


async def _seed(session: AsyncSession) -> None:
    """The target world's one turn, other worlds' turns and resets, unrelated noise, then fresh statistics.

    Committed: the EXPLAIN runs on a connection of its own, which sees
    neither uncommitted rows nor uncommitted ``ANALYZE`` statistics.
    """
    await die(session, "run:target")
    await session.execute(_SEED_OTHER_WORLDS, {"rows": OTHER_WORLD_ROWS})
    await session.execute(_SEED_NOISE, {"rows": NOISE_ROWS})
    await session.execute(sa.text("ANALYZE activity_log"))
    await session.commit()


async def _explain_plan(engine: AsyncEngine, statement: str, parameters: object) -> object:
    """The planner's plan for ``statement`` exactly as the driver received it, with sequential scans off.

    ``SET LOCAL`` ends with the transaction, so the pooled connection goes back
    with ``enable_seqscan`` restored.
    """
    async with engine.begin() as connection:
        await connection.exec_driver_sql("SET LOCAL enable_seqscan = off")
        result = await connection.exec_driver_sql("EXPLAIN (FORMAT JSON) " + statement, parameters)
        document = result.scalar_one()
    if isinstance(document, str):
        document = json.loads(document)
    plan: object = document[0]["Plan"]
    return plan


def _nodes(plan: object) -> Iterator[dict[str, object]]:
    if isinstance(plan, dict):
        yield plan
        children = plan.get("Plans", [])
        if isinstance(children, list):
            for child in children:
                yield from _nodes(child)


def _index_names(plan: object) -> list[str]:
    return [str(node["Index Name"]) for node in _nodes(plan) if "Index Name" in node]


def _node_types(plan: object) -> list[str]:
    return [str(node["Node Type"]) for node in _nodes(plan) if "Node Type" in node]


async def _captured_lookup(
    session: AsyncSession, engine: AsyncEngine, world: str, rotation: int
) -> tuple[bool, str, object]:
    """Run ``previous_run`` and return whether it found a run, and the one ``activity_log`` statement it sent."""
    with _capture_statements(engine) as log:
        found = await turn.previous_run(session, world, rotation)
    [index] = [i for i, statement in enumerate(log.statements) if LOOKUP_MARKER in statement]
    return found is not None, log.statements[index], log.parameters[index]


class TestTheLookupIsIndexed:
    @pytest.mark.parametrize(
        ("world", "rotation", "hit"),
        [
            pytest.param(settings.world_id, 1, True, id="a-world-with-a-turn-to-the-rotation"),
            pytest.param(NOWHERE, 1, False, id="a-world-with-no-turn"),
            pytest.param(settings.world_id, 99, False, id="a-known-world-at-a-rotation-it-never-reached"),
        ],
    )
    async def test_the_turn_lookup_is_planned_on_the_partial_index(
        self, session: AsyncSession, engine: AsyncEngine, world: str, rotation: int, hit: bool
    ) -> None:
        await _seed(session)

        found, statement, parameters = await _captured_lookup(session, engine, world, rotation)
        plan = await _explain_plan(engine, statement, parameters)

        assert found is hit
        names = _index_names(plan)
        assert names, "no index node in the plan"
        assert set(names) == {TURN_INDEX_NAME}
        assert CREATED_AT_INDEX not in names
        assert "Seq Scan" not in _node_types(plan)

    async def test_the_lookup_does_not_bind_the_json_keys_or_the_resource_type(
        self, session: AsyncSession, engine: AsyncEngine
    ) -> None:
        _, statement, _ = await _captured_lookup(session, engine, settings.world_id, 1)

        assert "details ->> 'world'" in statement
        assert "details ->> 'rotation'" in statement
        assert "details ->> 'operation'" in statement
        assert "resource_type = 'world_rotation'" in statement
        assert "jsonb_extract_path_text" not in statement
