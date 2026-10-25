"""``ingest_events`` folds what it newly claimed into the open run, and a fold never costs it the batch.

Integration rather than unit because every step is a write:
``tests/unit/conftest`` refuses a database session.
"""

from __future__ import annotations

import logging

import pytest
from sqlalchemy.ext.asyncio import AsyncSession, async_sessionmaker

from isekai_oracle.contract.common import SocialBreakState, Verb
from isekai_oracle.contract.event import Event
from isekai_oracle.core.config import settings
from isekai_oracle.domain import run_record
from isekai_oracle.domain.run_record import Fact, RunRecord
from isekai_oracle.motifs.engine import MotifEngine
from isekai_oracle.services import credit_service, link_service, teaching_service
from isekai_oracle.tests.helpers.events import make_ctx, make_event
from isekai_oracle.tests.helpers.logs import capture_logs, logged_events
from isekai_oracle.tests.integration.link_service.conftest import _bravest_break
from isekai_oracle.tests.integration.support.floors import BRAVEST_EVENT_ID, BRAVEST_FLOOR, floor_with_bravest
from isekai_oracle.tests.integration.support.runs import run_row, seed_run

RUN = "run:ingest"
RUN_SERVICE_LOGGER = "isekai_oracle.services.run_service"


def _run_events(actor: str) -> list[Event]:
    """A strike and an intimidation on floor one, and the bravest talked down on five."""
    return [
        make_event(actor=actor, verb=Verb.STRIKE, t_ticks=0, ctx=make_ctx(floor=1)),
        make_event(actor=actor, verb=Verb.INTIMIDATE, t_ticks=700, ctx=make_ctx(floor=1)),
        _bravest_break(actor, SocialBreakState.YIELD),
    ]


@pytest.mark.usefixtures("parked_invention_jobs")
class TestRunFold:
    """``ingest_events`` folds what it newly claimed into the open run, and a fold never costs it the batch."""

    @staticmethod
    async def _record(session_maker: async_sessionmaker[AsyncSession]) -> dict[str, object]:
        row = await run_row(session_maker, RUN)
        assert row is not None
        return row.record

    async def test_the_events_counts_reach_the_open_run(
        self,
        session: AsyncSession,
        session_maker: async_sessionmaker[AsyncSession],
        crowd_engine: MotifEngine,
        actor: str,
    ) -> None:
        assert crowd_engine is not None
        await floor_with_bravest(session, settings.world_id)
        await seed_run(session, RUN, [actor])

        await link_service.ingest_events(session, _run_events(actor))

        record = run_record.load(await self._record(session_maker))
        assert record["floors"]["1"]["verbs"] == {"intimidate": 1, "strike": 1}
        assert record["floors"][str(BRAVEST_FLOOR)]["verbs"] == {"persuade": 1}
        assert record["floors"][str(BRAVEST_FLOOR)]["breaks"] == {"yield": 1}
        assert record["bravest"] == {BRAVEST_EVENT_ID: {"floor": BRAVEST_FLOOR, "name": "Hesk", "paths": ["yield"]}}

    async def test_a_replayed_batch_folds_nothing_more(
        self,
        session: AsyncSession,
        session_maker: async_sessionmaker[AsyncSession],
        crowd_engine: MotifEngine,
        actor: str,
    ) -> None:
        assert crowd_engine is not None
        await seed_run(session, RUN, [actor])
        events = _run_events(actor)
        await link_service.ingest_events(session, events)
        first = await self._record(session_maker)

        await link_service.ingest_events(session, events)

        assert await self._record(session_maker) == first

    async def test_a_body_that_is_not_a_player_folds_nothing(
        self, session: AsyncSession, session_maker: async_sessionmaker[AsyncSession], crowd_engine: MotifEngine
    ) -> None:
        assert crowd_engine is not None
        await seed_run(session, RUN, ["player:someone"])

        await link_service.ingest_events(session, [make_event(actor="enemy:husk:1", verb=Verb.STRIKE)])

        assert await self._record(session_maker) == {}

    async def test_a_failing_fold_does_not_fail_the_batch(
        self,
        session: AsyncSession,
        session_maker: async_sessionmaker[AsyncSession],
        crowd_engine: MotifEngine,
        actor: str,
        monkeypatch: pytest.MonkeyPatch,
    ) -> None:
        assert crowd_engine is not None
        await seed_run(session, RUN, [actor])

        def explode(_record: RunRecord, _fact: Fact) -> None:
            msg = "the fold fell over"
            raise RuntimeError(msg)

        monkeypatch.setattr(run_record, "apply", explode)

        with capture_logs(logging.getLogger(RUN_SERVICE_LOGGER), logging.INFO) as records:
            await link_service.ingest_events(session, _run_events(actor))

        assert "run_fold_failed" in logged_events(records)
        assert await credit_service.get_verb_proficiencies(session, actor) != {}
        assert await self._record(session_maker) == {}

    async def test_a_later_failure_in_the_batch_keeps_the_fold_exactly_once(
        self,
        session: AsyncSession,
        session_maker: async_sessionmaker[AsyncSession],
        crowd_engine: MotifEngine,
        actor: str,
        monkeypatch: pytest.MonkeyPatch,
    ) -> None:
        """The claim is committed before the fold, so the fold commits before anything after it can fail."""
        assert crowd_engine is not None
        await seed_run(session, RUN, [actor])
        events = _run_events(actor)

        async def teaching_falls_over(_session: AsyncSession, _event: Event) -> None:
            msg = "teaching fell over"
            raise RuntimeError(msg)

        with monkeypatch.context() as patched:
            patched.setattr(teaching_service, "maybe_enqueue_teaching", teaching_falls_over)
            with pytest.raises(RuntimeError, match="teaching fell over"):
                await link_service.ingest_events(session, events)
        await session.rollback()
        folded = await self._record(session_maker)

        await link_service.ingest_events(session, events)

        assert run_record.load(folded)["floors"]["1"]["verbs"] == {"intimidate": 1, "strike": 1}
        assert await self._record(session_maker) == folded
