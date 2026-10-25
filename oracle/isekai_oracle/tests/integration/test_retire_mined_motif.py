"""The stale mined-motif retire writer, against real Postgres (#726).

``retire_uncompilable_mined_motifs`` is the one writer that moves a mined row
off ``active`` after it was accepted. It only ever touches the ids its caller
names, only drops a row that no longer compiles, and never commits: the job
that calls it owns the transaction.
"""

from __future__ import annotations

import inspect
import logging
from collections.abc import Callable
from typing import Any

from sqlalchemy import select
from sqlalchemy.ext.asyncio import AsyncEngine, AsyncSession
from sqlmodel import col

from isekai_oracle.models.activity_log import ActivityAction, ActivityLog
from isekai_oracle.models.mined_motif import MinedMotifStatus
from isekai_oracle.motifs.retire import retire_uncompilable_mined_motifs
from isekai_oracle.tests.helpers.logs import capture_logs, logged_named, logged_text
from isekai_oracle.tests.helpers.motifs import STALE_WHERE_DOC
from isekai_oracle.tests.integration.support.skills import MinedMotifRowFactory, mined_motif_status
from isekai_oracle.tests.integration.support.statements import _capture_statements

MINED_MOTIF_TABLE = "mined_motif"

VALID_DOC: dict[str, Any] = {
    "id": "mined:sprint_then_jump_retire",
    "kind": "sequence",
    "threshold": 4,
    "decay_half_life_s": 150,
    "pattern": {"steps": [{"verb": "sprint"}, {"verb": "jump"}], "max_gap_turns": 1},
}

OTHER_STALE_DOC: dict[str, Any] = {**STALE_WHERE_DOC, "id": "mined:dodge_when_moody_elsewhere"}


class TestRetire:
    async def test_a_successful_retire_persists_its_audit(
        self, session: AsyncSession, actor_factory: Callable[[], str], mined_motif_row: MinedMotifRowFactory
    ) -> None:
        row = await mined_motif_row(actor_factory(), STALE_WHERE_DOC)
        context = {"job_id": "job-726", "actor": "actor-726", "attempts": 0}

        assert await retire_uncompilable_mined_motifs(session, [STALE_WHERE_DOC["id"]], context) == [
            STALE_WHERE_DOC["id"]
        ]
        await session.commit()

        audit = (
            await session.execute(
                select(ActivityLog).where(
                    col(ActivityLog.resource_type) == "mined_motif_retire",
                    col(ActivityLog.resource_id) == row.id,
                )
            )
        ).scalar_one()
        assert audit.action == ActivityAction.UPDATE
        assert audit.details == {
            "motif_row_id": str(row.id),
            "motif_id": STALE_WHERE_DOC["id"],
            "before": {"status": MinedMotifStatus.ACTIVE.value},
            "after": {"status": MinedMotifStatus.DROPPED.value},
            "reason": audit.details["reason"],
            "job_context": context,
        }
        assert "mood" not in audit.details["reason"]

    async def test_a_stale_active_row_it_names_is_dropped(
        self, session: AsyncSession, actor_factory: Callable[[], str], mined_motif_row: MinedMotifRowFactory
    ) -> None:
        row_id = (await mined_motif_row(actor_factory(), STALE_WHERE_DOC)).id

        retired = await retire_uncompilable_mined_motifs(session, [STALE_WHERE_DOC["id"]])
        await session.commit()

        assert retired == [STALE_WHERE_DOC["id"]]
        assert await mined_motif_status(session, row_id) == MinedMotifStatus.DROPPED

    async def test_a_valid_active_row_it_names_is_untouched(
        self, session: AsyncSession, actor_factory: Callable[[], str], mined_motif_row: MinedMotifRowFactory
    ) -> None:
        row_id = (await mined_motif_row(actor_factory(), VALID_DOC)).id

        retired = await retire_uncompilable_mined_motifs(session, [VALID_DOC["id"]])
        await session.commit()

        assert retired == []
        assert await mined_motif_status(session, row_id) == MinedMotifStatus.ACTIVE

    async def test_a_stale_row_it_does_not_name_is_untouched(
        self, session: AsyncSession, actor_factory: Callable[[], str], mined_motif_row: MinedMotifRowFactory
    ) -> None:
        """The narrowing that makes a sweep impossible: only the ids a caller is blocked on are judged."""
        actor = actor_factory()
        named_id = (await mined_motif_row(actor, STALE_WHERE_DOC)).id
        unnamed_id = (await mined_motif_row(actor, OTHER_STALE_DOC)).id

        retired = await retire_uncompilable_mined_motifs(session, [STALE_WHERE_DOC["id"]])
        await session.commit()

        assert retired == [STALE_WHERE_DOC["id"]]
        assert await mined_motif_status(session, named_id) == MinedMotifStatus.DROPPED
        assert await mined_motif_status(session, unnamed_id) == MinedMotifStatus.ACTIVE

    async def test_no_ids_issue_no_query(
        self,
        session: AsyncSession,
        engine: AsyncEngine,
        actor_factory: Callable[[], str],
        mined_motif_row: MinedMotifRowFactory,
    ) -> None:
        row_id = (await mined_motif_row(actor_factory(), STALE_WHERE_DOC)).id

        with _capture_statements(engine) as log:
            retired = await retire_uncompilable_mined_motifs(session, [])

        assert retired == []
        assert log.matching(MINED_MOTIF_TABLE) == []
        assert await mined_motif_status(session, row_id) == MinedMotifStatus.ACTIVE

    async def test_an_already_dropped_stale_row_is_not_rewritten(
        self,
        session: AsyncSession,
        engine: AsyncEngine,
        actor_factory: Callable[[], str],
        mined_motif_row: MinedMotifRowFactory,
    ) -> None:
        await mined_motif_row(actor_factory(), STALE_WHERE_DOC, MinedMotifStatus.DROPPED)

        with _capture_statements(engine) as log:
            retired = await retire_uncompilable_mined_motifs(session, [STALE_WHERE_DOC["id"]])

        assert retired == []
        assert [statement for statement in log.matching(MINED_MOTIF_TABLE) if "UPDATE" in statement] == []

    async def test_it_logs_the_retire_without_the_documents_text(
        self, session: AsyncSession, actor_factory: Callable[[], str], mined_motif_row: MinedMotifRowFactory
    ) -> None:
        await mined_motif_row(actor_factory(), STALE_WHERE_DOC)

        with capture_logs(logging.getLogger("isekai_oracle.motifs.retire"), logging.INFO) as records:
            await retire_uncompilable_mined_motifs(session, [STALE_WHERE_DOC["id"]])

        (record,) = logged_named(records, "mined_motif_retired")
        assert logged_text(record, "motif_id") == STALE_WHERE_DOC["id"]
        assert logged_text(record, "reason")
        assert "mood" not in logged_text(record, "reason")


class TestTheCallerOwnsTheTransaction:
    async def test_a_rollback_undoes_the_retire(
        self, session: AsyncSession, actor_factory: Callable[[], str], mined_motif_row: MinedMotifRowFactory
    ) -> None:
        row_id = (await mined_motif_row(actor_factory(), STALE_WHERE_DOC)).id

        assert await retire_uncompilable_mined_motifs(session, [STALE_WHERE_DOC["id"]]) == [STALE_WHERE_DOC["id"]]
        await session.rollback()

        assert await mined_motif_status(session, row_id) == MinedMotifStatus.ACTIVE
        assert (
            await session.execute(
                select(ActivityLog).where(
                    col(ActivityLog.resource_type) == "mined_motif_retire",
                    col(ActivityLog.resource_id) == row_id,
                )
            )
        ).scalar_one_or_none() is None

    async def test_a_committed_retire_releases_the_id(
        self, session: AsyncSession, actor_factory: Callable[[], str], mined_motif_row: MinedMotifRowFactory
    ) -> None:
        """The partial unique index covers ``active`` rows only, so a dropped row frees its id for a new one."""
        actor = actor_factory()
        await mined_motif_row(actor, STALE_WHERE_DOC)

        await retire_uncompilable_mined_motifs(session, [STALE_WHERE_DOC["id"]])
        await session.commit()
        replacement_id = (await mined_motif_row(actor, VALID_DOC, motif_id=STALE_WHERE_DOC["id"])).id

        assert await mined_motif_status(session, replacement_id) == MinedMotifStatus.ACTIVE

    def test_the_ids_are_required(self) -> None:
        """No "every row" form exists: a caller must name the ids it is blocked on (R1).

        Read off the signature rather than called without the argument, which
        the type checker would refuse to let a test write at all.
        """
        parameter = inspect.signature(retire_uncompilable_mined_motifs).parameters["motif_ids"]

        assert parameter.default is inspect.Parameter.empty
