"""``load_mined_motifs``'s and ``resolve_motif``'s warn-and-skip paths, against real Postgres (C3).

Round-1 review unified ``mining_service``'s dedupe query with this loader
specifically to trade a silent ``contextlib.suppress`` swallow for a warned
skip -- but nothing exercised the skip itself, so a later refactor could
reintroduce the swallow with every existing test still green.
"""

from __future__ import annotations

import logging
from collections.abc import Callable
from typing import Any

import pytest
from sqlalchemy.ext.asyncio import AsyncSession

from isekai_oracle.models.mined_motif import MinedMotif, MinedMotifStatus
from isekai_oracle.motifs.loader import load_mined_motifs, resolve_motif
from isekai_oracle.tests.helpers.logs import capture_logs, logged_events, logged_text

WORLD = "loader-world"
SHIPPED_ID = "dodge_low_hp"

STALE_WHERE_DOC: dict[str, Any] = {
    "id": "mined:dodge_when_moody",
    "kind": "context",
    "threshold": 3.0,
    "decay_half_life_s": 120.0,
    "pattern": {"verb": "dodge", "where": {"field": "mood", "op": "eq", "value": "angry"}},
}
"""A ``where`` the pre-S3 grammar accepted (any string field) and the typed grammar refuses."""

VALID_DOC: dict[str, Any] = {
    "id": "mined:sprint_then_jump_loader",
    "kind": "sequence",
    "threshold": 4,
    "decay_half_life_s": 150,
    "pattern": {"steps": [{"verb": "sprint"}, {"verb": "jump"}], "max_gap_turns": 1},
}

UNCOMPILABLE_DOC: dict[str, Any] = {
    "id": "mined:not_a_real_kind",
    "kind": "not_a_real_kind",
    "threshold": 1.0,
    "decay_half_life_s": 60.0,
    "pattern": {},
}


async def _add_row(
    session: AsyncSession, actor: str, motif_id: str, document: dict[str, Any], status: MinedMotifStatus
) -> None:
    session.add(
        MinedMotif(
            world=WORLD,
            actor=actor,
            motif_id=motif_id,
            document=document,
            source_window=[],
            prompt_hash="deadbeef",
            status=status,
        )
    )
    await session.commit()


class TestUncompilableRow:
    async def test_an_uncompilable_row_is_excluded(
        self, session: AsyncSession, actor_factory: Callable[[], str]
    ) -> None:
        actor = actor_factory()
        await _add_row(session, actor, UNCOMPILABLE_DOC["id"], UNCOMPILABLE_DOC, MinedMotifStatus.ACTIVE)
        await _add_row(session, actor, VALID_DOC["id"], VALID_DOC, MinedMotifStatus.ACTIVE)

        compiled = await load_mined_motifs(session)

        ids = {c.motif.id for c in compiled}
        assert VALID_DOC["id"] in ids
        assert UNCOMPILABLE_DOC["id"] not in ids

    async def test_it_logs_mined_motif_uncompilable(
        self, session: AsyncSession, actor_factory: Callable[[], str]
    ) -> None:
        actor = actor_factory()
        await _add_row(session, actor, UNCOMPILABLE_DOC["id"], UNCOMPILABLE_DOC, MinedMotifStatus.ACTIVE)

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

    async def test_an_active_mined_row_resolves(self, session: AsyncSession, actor_factory: Callable[[], str]) -> None:
        await _add_row(session, actor_factory(), VALID_DOC["id"], VALID_DOC, MinedMotifStatus.ACTIVE)

        motif = await resolve_motif(session, VALID_DOC["id"])

        assert motif.id == VALID_DOC["id"]

    async def test_no_row_raises_lookup_error(self, session: AsyncSession) -> None:
        with pytest.raises(LookupError):
            await resolve_motif(session, "mined:nobody_has_this_one")

    async def test_a_stale_row_logs_uncompilable_and_raises_lookup_error(
        self, session: AsyncSession, actor_factory: Callable[[], str]
    ) -> None:
        """A row stored before the grammar narrowed is logged and skipped, never raised as a compile error."""
        await _add_row(session, actor_factory(), STALE_WHERE_DOC["id"], STALE_WHERE_DOC, MinedMotifStatus.ACTIVE)

        with (
            capture_logs(logging.getLogger("isekai_oracle.motifs.loader"), logging.WARNING) as records,
            pytest.raises(LookupError),
        ):
            await resolve_motif(session, STALE_WHERE_DOC["id"])

        (record,) = (r for r in records if r.getMessage() == "mined_motif_uncompilable")
        assert logged_text(record, "motif_id") == STALE_WHERE_DOC["id"]
        assert "mood" not in logged_text(record, "reason")
