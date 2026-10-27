"""``ingest_events`` enqueues one call's crossings inside one fan-out group (#860).

The per-crossing cap counts a non-player actor's jobs within a group, and the
group travels in a ``ContextVar`` that fails open: a producer that never enters
``admission.fan_out_group()`` enqueues with no group, and the cap silently does
not apply. So the non-``None`` assertion below is the guard that the ingest
really enters one. The caps themselves are tested at ``invention.service``
(``tests/integration/test_invention_admission.py``).
"""

from __future__ import annotations

from collections.abc import Callable
from uuid import UUID, uuid4

import pytest
from sqlalchemy.ext.asyncio import AsyncSession

from isekai_oracle.invention import admission
from isekai_oracle.invention import service as invention_service
from isekai_oracle.invention.admission import JobShedError, ShedReason
from isekai_oracle.motifs.engine import MotifEngine
from isekai_oracle.motifs.tracker import MotifCrossing
from isekai_oracle.services import link_service
from isekai_oracle.tests.integration.link_service.conftest import CROWD, _crossing_run


@pytest.mark.usefixtures("crowd_engine")
class TestIngestFanOutGroup:
    async def test_one_ingest_call_is_one_group_and_the_next_call_is_another(
        self, session: AsyncSession, actor_factory: Callable[[], str], monkeypatch: pytest.MonkeyPatch
    ) -> None:
        groups: list[tuple[str, str | None]] = []

        async def record_group(_db: AsyncSession, crossing: MotifCrossing) -> UUID:
            groups.append((crossing.actor, admission.current_group()))
            return uuid4()

        monkeypatch.setattr(invention_service, "enqueue", record_group)
        first, second, third = actor_factory(), actor_factory(), actor_factory()

        await link_service.ingest_events(session, [*_crossing_run(first), *_crossing_run(second)])
        assert admission.current_group() is None
        await link_service.ingest_events(session, _crossing_run(third))
        assert admission.current_group() is None

        assert len(groups) == 3
        assert {actor for actor, _ in groups[:2]} == {first, second}
        assert groups[2][0] == third
        first_group, second_group, third_group = (group for _, group in groups)
        assert first_group is not None
        assert first_group == second_group
        assert third_group is not None
        assert third_group != first_group

    async def test_a_shed_crossing_does_not_fail_the_ingest(
        self,
        session: AsyncSession,
        crowd_engine: MotifEngine,
        actor_factory: Callable[[], str],
        monkeypatch: pytest.MonkeyPatch,
    ) -> None:
        attempted: list[str] = []

        async def shed_the_first(_db: AsyncSession, crossing: MotifCrossing) -> UUID:
            attempted.append(crossing.actor)
            if len(attempted) == 1:
                raise JobShedError(
                    actor=crossing.actor,
                    motif_id=crossing.motif_id,
                    reason=ShedReason.QUEUE_DEPTH,
                    depth=6,
                    limit=6,
                )
            return uuid4()

        monkeypatch.setattr(invention_service, "enqueue", shed_the_first)
        first, second = actor_factory(), actor_factory()

        await link_service.ingest_events(session, [*_crossing_run(first), *_crossing_run(second)])

        assert len(attempted) == 2
        assert set(attempted) == {first, second}
        assert crowd_engine._tracker.get(first, CROWD) is not None
        assert crowd_engine._tracker.get(second, CROWD) is not None
