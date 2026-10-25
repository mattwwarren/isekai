"""The mined-motif loaders' warn-and-skip paths, against real Postgres.

``load_mined_motifs``, ``resolve_motif`` and ``resolve_mined_motifs`` each
compile stored rows, and each logs and skips one that no longer compiles.

Round-1 review unified ``mining_service``'s dedupe query with this loader
specifically to trade a silent ``contextlib.suppress`` swallow for a warned
skip -- but nothing exercised the skip itself, so a later refactor could
reintroduce the swallow with every existing test still green (C3).

``resolve_mined_motifs`` is the link's batch lookup (#781): the documents of the
``mined:`` triggers one grant send names, in one select over active rows.
"""

from __future__ import annotations

import logging
from collections.abc import Callable
from typing import Any
from uuid import UUID

import pytest
from sqlalchemy.ext.asyncio import AsyncEngine, AsyncSession

from isekai_oracle.models.mined_motif import MinedMotif, MinedMotifStatus
from isekai_oracle.motifs.loader import UnknownMotifError, load_mined_motifs, resolve_mined_motifs, resolve_motif
from isekai_oracle.tests.helpers.logs import capture_logs, logged_events, logged_named, logged_text
from isekai_oracle.tests.helpers.motifs import STALE_WHERE_DOC
from isekai_oracle.tests.integration.conftest import MinedMotifRowFactory, _capture_statements

SHIPPED_ID = "dodge_low_hp"
MINED_MOTIF_TABLE = "FROM mined_motif"

VALID_DOC: dict[str, Any] = {
    "id": "mined:sprint_then_jump_loader",
    "kind": "sequence",
    "threshold": 4,
    "decay_half_life_s": 150,
    "pattern": {"steps": [{"verb": "sprint"}, {"verb": "jump"}], "max_gap_turns": 1},
}

SECOND_VALID_DOC: dict[str, Any] = {
    "id": "mined:jump_then_sprint_loader",
    "kind": "sequence",
    "threshold": 4,
    "decay_half_life_s": 150,
    "pattern": {"steps": [{"verb": "jump"}, {"verb": "sprint"}], "max_gap_turns": 1},
}

UNCOMPILABLE_DOC: dict[str, Any] = {
    "id": "mined:not_a_real_kind",
    "kind": "not_a_real_kind",
    "threshold": 1.0,
    "decay_half_life_s": 60.0,
    "pattern": {},
}


class TestUncompilableRow:
    async def test_an_uncompilable_row_is_excluded(
        self, session: AsyncSession, actor_factory: Callable[[], str], mined_motif_row: MinedMotifRowFactory
    ) -> None:
        actor = actor_factory()
        await mined_motif_row(actor, UNCOMPILABLE_DOC)
        await mined_motif_row(actor, VALID_DOC)

        compiled = await load_mined_motifs(session)

        ids = {c.motif.id for c in compiled}
        assert VALID_DOC["id"] in ids
        assert UNCOMPILABLE_DOC["id"] not in ids

    async def test_it_logs_mined_motif_uncompilable(
        self, session: AsyncSession, actor_factory: Callable[[], str], mined_motif_row: MinedMotifRowFactory
    ) -> None:
        actor = actor_factory()
        await mined_motif_row(actor, UNCOMPILABLE_DOC)

        with capture_logs(logging.getLogger("isekai_oracle.motifs.loader"), logging.WARNING) as records:
            await load_mined_motifs(session)

        assert "mined_motif_uncompilable" in logged_events(records)
        (record,) = (r for r in records if r.getMessage() == "mined_motif_uncompilable")
        assert logged_text(record, "motif_id") == UNCOMPILABLE_DOC["id"]


class TestResolveMotif:
    """``resolve_motif``, shipped first then mined, and a stale mined row taking the no-row path (RFC 0012 S3)."""

    async def test_a_shipped_id_resolves(self, session: AsyncSession) -> None:
        motif = await resolve_motif(session, SHIPPED_ID)

        assert motif.id == SHIPPED_ID

    async def test_an_active_mined_row_resolves(
        self, session: AsyncSession, actor_factory: Callable[[], str], mined_motif_row: MinedMotifRowFactory
    ) -> None:
        await mined_motif_row(actor_factory(), VALID_DOC)

        motif = await resolve_motif(session, VALID_DOC["id"])

        assert motif.id == VALID_DOC["id"]

    async def test_no_row_raises_unknown_motif_error(self, session: AsyncSession) -> None:
        with pytest.raises(UnknownMotifError) as raised:
            await resolve_motif(session, "mined:nobody_has_this_one")

        assert isinstance(raised.value, LookupError)
        assert raised.value.motif_id == "mined:nobody_has_this_one"
        assert "mined:nobody_has_this_one" in str(raised.value)

    async def test_a_stale_row_logs_uncompilable_and_raises_unknown_motif_error(
        self, session: AsyncSession, actor_factory: Callable[[], str], mined_motif_row: MinedMotifRowFactory
    ) -> None:
        """A row stored before the grammar narrowed is logged and skipped, never raised as a compile error."""
        await mined_motif_row(actor_factory(), STALE_WHERE_DOC)

        with (
            capture_logs(logging.getLogger("isekai_oracle.motifs.loader"), logging.WARNING) as records,
            pytest.raises(UnknownMotifError) as raised,
        ):
            await resolve_motif(session, STALE_WHERE_DOC["id"])

        (record,) = (r for r in records if r.getMessage() == "mined_motif_uncompilable")
        assert logged_text(record, "motif_id") == STALE_WHERE_DOC["id"]
        assert "mood" not in logged_text(record, "reason")
        assert isinstance(raised.value, LookupError)
        assert raised.value.motif_id == STALE_WHERE_DOC["id"]
        assert STALE_WHERE_DOC["id"] in str(raised.value)
        assert "mood" not in str(raised.value)


class TestReadsNeverWrite:
    """Every loader read leaves a stale row ``active``: only a job that owns its session retires one (#726)."""

    async def _status(self, session: AsyncSession, row_id: UUID) -> MinedMotifStatus:
        session.expire_all()
        row = await session.get(MinedMotif, row_id)
        assert row is not None
        return row.status

    async def test_resolve_motif_leaves_a_stale_row_active(
        self, session: AsyncSession, actor_factory: Callable[[], str], mined_motif_row: MinedMotifRowFactory
    ) -> None:
        row = await mined_motif_row(actor_factory(), STALE_WHERE_DOC)

        with pytest.raises(UnknownMotifError):
            await resolve_motif(session, STALE_WHERE_DOC["id"])
        await session.commit()

        assert await self._status(session, row.id) == MinedMotifStatus.ACTIVE

    async def test_load_mined_motifs_leaves_a_stale_row_active(
        self, session: AsyncSession, actor_factory: Callable[[], str], mined_motif_row: MinedMotifRowFactory
    ) -> None:
        row = await mined_motif_row(actor_factory(), STALE_WHERE_DOC)

        await load_mined_motifs(session)
        await session.commit()

        assert await self._status(session, row.id) == MinedMotifStatus.ACTIVE

    async def test_resolve_mined_motifs_leaves_a_stale_row_active(
        self, session: AsyncSession, actor_factory: Callable[[], str], mined_motif_row: MinedMotifRowFactory
    ) -> None:
        row = await mined_motif_row(actor_factory(), STALE_WHERE_DOC)

        await resolve_mined_motifs(session, [STALE_WHERE_DOC["id"]])
        await session.commit()

        assert await self._status(session, row.id) == MinedMotifStatus.ACTIVE


class TestResolveMinedMotifs:
    """``resolve_mined_motifs``: the active rows' compiled documents by id, in one select (#781)."""

    async def test_each_active_row_resolves_by_its_id(
        self, session: AsyncSession, actor_factory: Callable[[], str], mined_motif_row: MinedMotifRowFactory
    ) -> None:
        actor = actor_factory()
        await mined_motif_row(actor, VALID_DOC)
        await mined_motif_row(actor, SECOND_VALID_DOC)

        resolved = await resolve_mined_motifs(session, [VALID_DOC["id"], SECOND_VALID_DOC["id"]])

        assert {motif_id: motif.id for motif_id, motif in resolved.items()} == {
            VALID_DOC["id"]: VALID_DOC["id"],
            SECOND_VALID_DOC["id"]: SECOND_VALID_DOC["id"],
        }

    async def test_a_dropped_row_and_an_unknown_id_are_left_out(
        self, session: AsyncSession, actor_factory: Callable[[], str], mined_motif_row: MinedMotifRowFactory
    ) -> None:
        await mined_motif_row(actor_factory(), VALID_DOC, MinedMotifStatus.DROPPED)

        resolved = await resolve_mined_motifs(session, [VALID_DOC["id"], "mined:nobody_has_this_one"])

        assert resolved == {}

    async def test_an_uncompilable_row_is_logged_and_left_out(
        self, session: AsyncSession, actor_factory: Callable[[], str], mined_motif_row: MinedMotifRowFactory
    ) -> None:
        actor = actor_factory()
        await mined_motif_row(actor, STALE_WHERE_DOC)
        await mined_motif_row(actor, VALID_DOC)

        with capture_logs(logging.getLogger("isekai_oracle.motifs.loader"), logging.WARNING) as records:
            resolved = await resolve_mined_motifs(session, [STALE_WHERE_DOC["id"], VALID_DOC["id"]])

        assert list(resolved) == [VALID_DOC["id"]]
        (record,) = logged_named(records, "mined_motif_uncompilable")
        assert logged_text(record, "motif_id") == STALE_WHERE_DOC["id"]

    async def test_no_ids_issue_no_query(self, session: AsyncSession, engine: AsyncEngine) -> None:
        with _capture_statements(engine) as log:
            resolved = await resolve_mined_motifs(session, [])

        assert resolved == {}
        assert log.matching(MINED_MOTIF_TABLE) == []

    async def test_many_ids_cost_one_select(
        self,
        session: AsyncSession,
        engine: AsyncEngine,
        actor_factory: Callable[[], str],
        mined_motif_row: MinedMotifRowFactory,
    ) -> None:
        actor = actor_factory()
        await mined_motif_row(actor, VALID_DOC)
        await mined_motif_row(actor, SECOND_VALID_DOC)

        with _capture_statements(engine) as log:
            await resolve_mined_motifs(session, [VALID_DOC["id"], SECOND_VALID_DOC["id"]])

        assert len(log.matching(MINED_MOTIF_TABLE)) == 1
