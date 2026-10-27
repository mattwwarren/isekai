"""Only a player body asks for a level-up offer (#879).

``offer_service.request_offer`` is the boundary: a refused actor never reaches
``_candidate_jobs``, the enqueue or a collection task. It is answered through
``link_service.mark_offer_ready`` with an empty, exhausted offer, which the game
already releases and falls back to canned upgrades on. The boss is refused too:
it never levels up.

D-LLM: every client below is a stub. No test reaches a model.

Integration rather than unit because every step is a write:
``tests/unit/conftest`` refuses a database session.
"""

from __future__ import annotations

import logging

import pytest
from sqlalchemy import func, select
from sqlalchemy.ext.asyncio import AsyncSession

from isekai_oracle.invention import service as invention_service
from isekai_oracle.invention.client import ModelClient
from isekai_oracle.models.invention_job import InventionJob
from isekai_oracle.motifs.tracker import MotifCrossing
from isekai_oracle.services import invention_gate, link_service, offer_service
from isekai_oracle.tests.helpers.invention import DODGE_THEN_STRIKE, StubClient, _serve, _settle, valid_response
from isekai_oracle.tests.helpers.invention_actors import (
    ENEMY_ACTOR,
    OFFER_ADMITTED_ACTORS,
    OFFER_REFUSED_ACTORS,
    OTHER_ENEMY_ACTOR,
)
from isekai_oracle.tests.helpers.logs import capture_logs, logged_named, logged_text
from isekai_oracle.tests.integration.support.invention import patch_accepting_balance, track_motif

pytestmark = pytest.mark.usefixtures("configured_engine")

OFFER_ID = "offer:gate-1"
BOSS_ACTOR = "enemy:boss"


@pytest.fixture
def model(monkeypatch: pytest.MonkeyPatch) -> StubClient:
    """The one client any invention would be served by; a refused offer must leave its call count at 0."""
    patch_accepting_balance(monkeypatch)
    return _serve(monkeypatch, StubClient(valid_response()))


@pytest.fixture
def enqueued(monkeypatch: pytest.MonkeyPatch) -> list[MotifCrossing]:
    """Every crossing ``request_offer`` handed ``invention_service.enqueue``, passing through to the real call.

    Written with the real three-argument signature: ``request_offer`` passes
    its model client, which the ``link_service`` suite's two-argument spy
    cannot take.
    """
    recorded: list[MotifCrossing] = []
    real = invention_service.enqueue

    async def spy(session: AsyncSession, crossing: MotifCrossing, model_client: ModelClient | None = None) -> object:
        recorded.append(crossing)
        return await real(session, crossing, model_client)

    monkeypatch.setattr(invention_service, "enqueue", spy)
    return recorded


async def _job_rows(session: AsyncSession) -> int:
    result = await session.execute(select(func.count()).select_from(InventionJob))
    return int(result.scalar_one())


async def _request(session: AsyncSession, actor: str, offer_id: str = OFFER_ID) -> None:
    await offer_service.request_offer(session, actor=actor, level=4, offer_id=offer_id, prefetch=False)


def _gated(records: list[logging.LogRecord]) -> list[logging.LogRecord]:
    return logged_named(records, invention_gate.INVENTION_GATED)


class TestAPlayerAsksForAnOffer:
    @pytest.mark.parametrize("actor", OFFER_ADMITTED_ACTORS)
    async def test_a_player_gets_candidates_invented_and_nothing_is_gated(
        self, session: AsyncSession, model: StubClient, enqueued: list[MotifCrossing], actor: str
    ) -> None:
        await track_motif(session, actor, DODGE_THEN_STRIKE, 9.0)

        with capture_logs(invention_gate.LOGGER, logging.INFO) as records:
            await _request(session, actor)
            await _settle()

        assert [(crossing.actor, crossing.offer_id) for crossing in enqueued] == [(actor, OFFER_ID)]
        assert await _job_rows(session) == 1
        assert model.calls >= 1
        [ready] = link_service.take_ready_offers([actor])
        assert (ready.offer_id, ready.exhausted) == (OFFER_ID, False)
        assert len(ready.candidates) == 1
        assert _gated(records) == []


class TestAnyOtherBodyIsRefused:
    @pytest.mark.parametrize(("kind", "actor"), OFFER_REFUSED_ACTORS)
    async def test_it_is_answered_exhausted_with_nothing_enqueued_collected_or_called(
        self, session: AsyncSession, model: StubClient, enqueued: list[MotifCrossing], kind: str, actor: str
    ) -> None:
        await track_motif(session, actor, DODGE_THEN_STRIKE, 9.0)

        with (
            capture_logs(invention_gate.LOGGER, logging.INFO) as gate_records,
            capture_logs(offer_service.LOGGER, logging.INFO) as offer_records,
        ):
            await _request(session, actor)
            await offer_service.drain_offers()
            await _settle()

        assert enqueued == []
        assert model.calls == 0
        assert await _job_rows(session) == 0
        assert offer_service._COLLECTING == {}
        assert offer_service._FLIGHTS == {}
        assert logged_named(offer_records, "offer_requested") == []
        [ready] = link_service.take_ready_offers([actor])
        assert (ready.offer_id, ready.candidates, ready.exhausted) == (OFFER_ID, (), True)
        [gated] = _gated(gate_records)
        assert logged_text(gated, "actor_kind") == kind
        assert logged_text(gated, "source") == invention_gate.SOURCE_OFFER

    async def test_a_refusal_does_not_replace_another_actors_pending_offer(
        self, session: AsyncSession, model: StubClient
    ) -> None:
        owner = "player:owner"
        link_service.mark_offer_ready(OFFER_ID, [], actor=owner, exhausted=False)

        with capture_logs(offer_service.LOGGER, logging.WARNING) as records:
            await _request(session, ENEMY_ACTOR)

        [ready] = link_service.take_ready_offers([owner])
        assert (ready.offer_id, ready.actor, ready.exhausted) == (OFFER_ID, owner, False)
        assert link_service.take_ready_offers([ENEMY_ACTOR]) == []
        [mismatch] = logged_named(records, "offer_owner_mismatch")
        assert logged_text(mismatch, "actor") == ENEMY_ACTOR
        assert logged_text(mismatch, "owner") == owner
        assert logged_text(mismatch, "offer_id") == OFFER_ID


class TestTheRefusalLogsOncePerKind:
    async def test_two_enemies_and_the_boss_log_two_records(self, session: AsyncSession, model: StubClient) -> None:
        assert model.calls == 0

        with capture_logs(invention_gate.LOGGER, logging.INFO) as records:
            await _request(session, ENEMY_ACTOR, "offer:gate-a")
            await _request(session, OTHER_ENEMY_ACTOR, "offer:gate-b")
            await _request(session, BOSS_ACTOR, "offer:gate-c")

        gated = _gated(records)
        assert [(logged_text(r, "source"), logged_text(r, "actor_kind"), logged_text(r, "actor")) for r in gated] == [
            (invention_gate.SOURCE_OFFER, "enemy", ENEMY_ACTOR),
            (invention_gate.SOURCE_OFFER, "boss", BOSS_ACTOR),
        ]
        for record in gated:
            assert logged_text(record, "reason") == invention_gate.REASON_ACTOR_KIND
            assert record.__dict__["motif_id"] is None
            assert record.__dict__["score"] is None

    async def test_a_repeat_request_logs_nothing_new_and_re_marks_one_exhausted_offer(
        self, session: AsyncSession, model: StubClient
    ) -> None:
        assert model.calls == 0

        with capture_logs(invention_gate.LOGGER, logging.INFO) as records:
            await _request(session, ENEMY_ACTOR)
            await _request(session, ENEMY_ACTOR)

        assert len(_gated(records)) == 1
        [ready] = link_service.take_ready_offers([ENEMY_ACTOR])
        assert (ready.offer_id, ready.exhausted) == (OFFER_ID, True)
        assert link_service.take_ready_offers([ENEMY_ACTOR]) == []
