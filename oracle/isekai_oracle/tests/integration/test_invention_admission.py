"""Bounding the model-call queue against real Postgres (#860).

Two things are pinned here. A player's level-up offer is admitted to a model
slot ahead of non-player invention work however long that work has waited
(``SlotPriority.BACKGROUND`` never ages). And non-player invention work is
capped before its row exists: a shed job has no ``invention_job`` row, logs
``invention_job_shed`` and leaves one ``activity_log`` row, committed on the
producer's own session. ``player:`` jobs are exempt from every cap.

The caps are tested at ``invention.service.enqueue`` and its two siblings, not
through ``link_service``, so they hold whatever #869's gate lets through.

D-LLM: every client below is a stub. No test reaches a model.
"""

from __future__ import annotations

import asyncio
import logging
from collections import Counter
from collections.abc import Callable
from datetime import UTC, datetime
from typing import Any

import pytest
from sqlalchemy import func, select
from sqlalchemy.ext.asyncio import AsyncSession, async_sessionmaker
from sqlmodel import col

from isekai_oracle.core.config import settings
from isekai_oracle.invention import admission
from isekai_oracle.invention import service as invention_service
from isekai_oracle.invention.admission import JobShedError, ShedReason
from isekai_oracle.invention.model_slots import PrioritySemaphore, SlotPriority
from isekai_oracle.models.invention_job import UNFINISHED_STATUSES, InventionJob, JobStatus
from isekai_oracle.models.skill import GrantedSkill
from isekai_oracle.services import link_service, offer_service
from isekai_oracle.tests.helpers.invention import (
    DODGE_THEN_STRIKE,
    GATE_TIMEOUT_S,
    FakeClock,
    GatedClient,
    _make_job,
    _release_all,
    _serve,
    _settle,
    _wait_until,
    make_crossing,
    valid_response,
)
from isekai_oracle.tests.helpers.logs import capture_logs, logged_named, logged_number, logged_text
from isekai_oracle.tests.integration.support.credit import _fire
from isekai_oracle.tests.integration.support.invention import (
    npc,
    park_invention,
    patch_accepting_balance,
    shed_rows,
    track_motif,
)
from isekai_oracle.tests.integration.support.skills import GrantSkillFactory

PARRY_THEN_STRIKE = "parry_then_strike"
CROWD_INTIMIDATE = "crowd_intimidate"
SHED_DETAIL_KEYS = {"actor", "motif_id", "reason", "limit"}


@pytest.fixture(autouse=True)
def default_caps(monkeypatch: pytest.MonkeyPatch) -> None:
    """The shipped defaults, pinned so a developer's ``.env`` cannot move the arithmetic; a test narrows them."""
    monkeypatch.setattr(settings, "oracle_max_background_jobs", 6)
    monkeypatch.setattr(settings, "oracle_max_jobs_per_actor", 2)
    monkeypatch.setattr(settings, "oracle_max_jobs_per_crossing", 2)
    patch_accepting_balance(monkeypatch)


def _caps(monkeypatch: pytest.MonkeyPatch, *, depth: int, actor: int, crossing: int) -> None:
    monkeypatch.setattr(settings, "oracle_max_background_jobs", depth)
    monkeypatch.setattr(settings, "oracle_max_jobs_per_actor", actor)
    monkeypatch.setattr(settings, "oracle_max_jobs_per_crossing", crossing)


def _gated(label: str = "", arrivals: list[str] | None = None) -> GatedClient:
    return GatedClient(valid_response(), label=label, arrivals=arrivals)


def _frozen_slots(monkeypatch: pytest.MonkeyPatch) -> tuple[PrioritySemaphore, FakeClock]:
    """Install the shared slot gate on a hand-advanced clock with a 10 s window, as ``TestOfferPriority`` does."""
    clock = FakeClock()
    monkeypatch.setitem(
        invention_service._MODEL_CALL_SEMAPHORES,
        asyncio.get_running_loop(),
        PrioritySemaphore(invention_service.MAX_INVENTION_JOBS_IN_FLIGHT, clock=clock),
    )
    semaphore = invention_service.model_call_semaphore()
    monkeypatch.setattr(semaphore, "offer_window_s", 10.0)
    return semaphore, clock


async def _enqueue(session: AsyncSession, actor: str, client: GatedClient) -> None:
    await invention_service.enqueue(session, make_crossing(actor=actor), client)


async def _unfinished_jobs(session: AsyncSession) -> int:
    result = await session.execute(
        select(func.count()).select_from(InventionJob).where(col(InventionJob.status).in_(sorted(UNFINISHED_STATUSES)))
    )
    return int(result.scalar_one())


async def _job_rows(session: AsyncSession) -> int:
    result = await session.execute(select(func.count()).select_from(InventionJob))
    return int(result.scalar_one())


def _details(rows: list[Any]) -> list[dict[str, Any]]:
    return [row.details for row in rows]


@pytest.mark.usefixtures("configured_engine")
class TestOfferAheadOfBackground:
    """Acceptance 1: a player's offer outranks non-player invention work of any age."""

    @pytest.mark.asyncio
    async def test_a_players_offer_takes_the_next_slot_ahead_of_aged_npc_invention(
        self, session: AsyncSession, actor_factory: Callable[[], str], monkeypatch: pytest.MonkeyPatch
    ) -> None:
        semaphore, clock = _frozen_slots(monkeypatch)
        gate = admission.job_admission()
        arrivals: list[str] = []
        holders = [_gated(f"npc-{name}", arrivals) for name in "ab"]
        queued = [_gated(f"npc-{name}", arrivals) for name in "cdef"]
        offer_client = _serve(monkeypatch, _gated("offer", arrivals))
        player = actor_factory()

        try:
            for name, client in zip("ab", holders, strict=True):
                await park_invention(session, client, npc(name))
            for name, client in zip("cdef", queued, strict=True):
                await _enqueue(session, npc(name), client)
            # Every queued job is stamped at 0 before the clock moves, so each is past the window below.
            await _wait_until(lambda: semaphore.waiting == 4)
            clock.advance(11.0)

            await track_motif(session, player, DODGE_THEN_STRIKE, 9.0)
            await offer_service.request_offer(session, actor=player, level=4, offer_id="offer:ahead", prefetch=False)
            await _wait_until(lambda: semaphore.waiting == 5)
            assert gate.depth == 6
            assert semaphore.waiting_at(SlotPriority.OFFER) == 1

            holders[0].release()
            await asyncio.wait_for(offer_client.entered.wait(), timeout=GATE_TIMEOUT_S)

            assert arrivals == ["npc-a", "npc-b", "offer"]
            assert [client.calls for client in queued] == [0, 0, 0, 0]
        finally:
            await _release_all([*holders, *queued, offer_client])

    @pytest.mark.asyncio
    async def test_a_non_player_offer_candidate_waits_at_background(
        self, session: AsyncSession, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        semaphore = invention_service.model_call_semaphore()
        holders = [_gated(f"npc-{name}") for name in "ab"]
        offer_client = _serve(monkeypatch, _gated("offer"))
        seer = npc("seer")

        try:
            for name, client in zip("ab", holders, strict=True):
                await park_invention(session, client, npc(name))
            await track_motif(session, seer, DODGE_THEN_STRIKE, 9.0)
            await offer_service.request_offer(session, actor=seer, level=4, offer_id="offer:npc", prefetch=False)
            await _wait_until(lambda: semaphore.waiting == 1)

            assert semaphore.waiting_at(SlotPriority.OFFER) == 0
            assert semaphore.waiting_at(SlotPriority.DEFAULT) == 1
        finally:
            await _release_all([*holders, offer_client])

    @pytest.mark.asyncio
    async def test_a_non_player_offers_third_candidate_is_shed_as_crossing_cap(
        self, session: AsyncSession, session_maker: async_sessionmaker[AsyncSession], monkeypatch: pytest.MonkeyPatch
    ) -> None:
        """The per-crossing default of 2 is under the offer's 3 candidates, which share the offer id as group."""
        monkeypatch.setattr(settings, "oracle_max_jobs_per_actor", 6)
        offer_client = _serve(monkeypatch, _gated("offer"))
        seer = npc("seer")

        try:
            for motif_id, score in ((DODGE_THEN_STRIKE, 9.0), (PARRY_THEN_STRIKE, 7.0), (CROWD_INTIMIDATE, 5.0)):
                await track_motif(session, seer, motif_id, score)
            with capture_logs(admission.LOGGER, logging.WARNING) as records:
                await offer_service.request_offer(session, actor=seer, level=4, offer_id="offer:three", prefetch=False)

            [shed] = logged_named(records, "invention_job_shed")
            assert logged_text(shed, "reason") == ShedReason.CROSSING_CAP.value
            assert logged_text(shed, "group") == "offer:three"
            assert logged_text(shed, "kind") == "offer"
            [row] = await shed_rows(session_maker)
            assert row.details["reason"] == ShedReason.CROSSING_CAP.value
            assert await _job_rows(session) == 2
        finally:
            await _release_all([offer_client])

    @pytest.mark.asyncio
    async def test_an_offer_whose_every_candidate_is_shed_answers_exhausted(
        self, session: AsyncSession, session_maker: async_sessionmaker[AsyncSession], monkeypatch: pytest.MonkeyPatch
    ) -> None:
        monkeypatch.setattr(settings, "oracle_max_jobs_per_actor", 1)
        holder = _gated("holder")
        offer_client = _serve(monkeypatch, _gated("offer"))
        seer = npc("seer")

        try:
            await park_invention(session, holder, seer)
            await track_motif(session, seer, DODGE_THEN_STRIKE, 9.0)
            await track_motif(session, seer, PARRY_THEN_STRIKE, 7.0)
            with capture_logs(offer_service.LOGGER, logging.INFO) as records:
                await offer_service.request_offer(session, actor=seer, level=4, offer_id="offer:shed", prefetch=False)
                await offer_service.drain_offers()

            [requested] = logged_named(records, "offer_requested")
            assert logged_number(requested, "candidates") == 0
            delivered = link_service.take_ready_offers([seer])
            assert [(ready.offer_id, ready.candidates, ready.exhausted) for ready in delivered] == [
                ("offer:shed", (), True)
            ]
            rows = await shed_rows(session_maker)
            assert [row.details["reason"] for row in rows] == [ShedReason.ACTOR_CAP.value] * 2
            assert offer_client.calls == 0
        finally:
            await _release_all([holder, offer_client])


class TestCaps:
    """Acceptance 2: the non-player queue never exceeds its cap, and every shed is audited."""

    @pytest.mark.asyncio
    async def test_twelve_npc_jobs_admit_four_and_shed_eight(
        self, session: AsyncSession, session_maker: async_sessionmaker[AsyncSession], monkeypatch: pytest.MonkeyPatch
    ) -> None:
        _caps(monkeypatch, depth=4, actor=2, crossing=2)
        gate = admission.job_admission()
        semaphore = invention_service.model_call_semaphore()
        clients = {f"{name}{index}": _gated(f"{name}{index}") for name in "abc" for index in range(1, 5)}
        admitted: list[str] = []
        shed: dict[str, ShedReason] = {}

        try:
            with capture_logs(admission.LOGGER, logging.WARNING) as records:
                for label, client in clients.items():
                    try:
                        await _enqueue(session, npc(label[0]), client)
                        admitted.append(label)
                    except JobShedError as error:
                        shed[label] = error.reason
                    assert gate.depth <= 4

            assert admitted == ["a1", "a2", "b1", "b2"]
            assert shed == {
                **dict.fromkeys(("a3", "a4", "b3", "b4"), ShedReason.ACTOR_CAP),
                **dict.fromkeys(("c1", "c2", "c3", "c4"), ShedReason.QUEUE_DEPTH),
            }
            assert await _job_rows(session) == 4
            assert await _unfinished_jobs(session) == gate.depth == 4

            await _wait_until(
                lambda: sum(client.entered.is_set() for client in clients.values()) == 2 and semaphore.waiting == 2
            )
            assert semaphore.waiting == gate.depth - invention_service.MAX_INVENTION_JOBS_IN_FLIGHT
            assert semaphore.waiting <= 4

            shed_records = logged_named(records, "invention_job_shed")
            assert len(shed_records) == 8
            assert Counter(logged_text(record, "reason") for record in shed_records) == {
                "actor_cap": 4,
                "queue_depth": 4,
            }
            assert {logged_text(record, "actor") for record in shed_records} == {"npc:a", "npc:b", "npc:c"}

            rows = await shed_rows(session_maker)
            assert len(rows) == 8
            assert all(row.resource_type == "invention_job_shed" for row in rows)
            assert all(set(row.details) == SHED_DETAIL_KEYS for row in rows)
            assert {"actor": "npc:a", "motif_id": DODGE_THEN_STRIKE, "reason": "actor_cap", "limit": 2} in _details(
                rows
            )
            assert {"actor": "npc:c", "motif_id": DODGE_THEN_STRIKE, "reason": "queue_depth", "limit": 4} in _details(
                rows
            )
            assert Counter((row.details["actor"], row.details["reason"]) for row in rows) == {
                ("npc:a", "actor_cap"): 2,
                ("npc:b", "actor_cap"): 2,
                ("npc:c", "queue_depth"): 4,
            }
        finally:
            await _release_all(list(clients.values()))

        assert gate.depth == 0
        late = _gated("late")
        late.release()
        await _enqueue(session, npc("c"), late)
        await _settle()
        assert late.calls == 1

    @pytest.mark.asyncio
    async def test_the_audit_row_survives_a_rollback_of_the_callers_session(
        self, session: AsyncSession, session_maker: async_sessionmaker[AsyncSession], monkeypatch: pytest.MonkeyPatch
    ) -> None:
        _caps(monkeypatch, depth=1, actor=1, crossing=1)
        holder = _gated("holder")

        try:
            await park_invention(session, holder, npc("a"))
            with pytest.raises(JobShedError):
                await _enqueue(session, npc("b"), _gated())
            await session.rollback()

            [row] = await shed_rows(session_maker)
            assert row.details == {
                "actor": "npc:b",
                "motif_id": DODGE_THEN_STRIKE,
                "reason": "queue_depth",
                "limit": 1,
            }
        finally:
            await _release_all([holder])

    @pytest.mark.asyncio
    async def test_a_fan_out_group_caps_one_npc_per_group(
        self, session: AsyncSession, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        monkeypatch.setattr(settings, "oracle_max_jobs_per_actor", 6)
        gate = admission.job_admission()
        clients = [_gated() for _ in range(4)]
        actor = npc("crowd")

        try:
            with admission.fan_out_group():
                await _enqueue(session, actor, clients[0])
                await _enqueue(session, actor, clients[1])
                with pytest.raises(JobShedError) as raised:
                    await _enqueue(session, actor, clients[2])
            with admission.fan_out_group():
                await _enqueue(session, actor, clients[3])

            assert raised.value.reason is ShedReason.CROSSING_CAP
            assert gate.depth_for(actor) == 3
        finally:
            await _release_all(clients)

    @pytest.mark.asyncio
    @pytest.mark.usefixtures("parked_invention_jobs")
    async def test_player_jobs_are_never_shed_and_never_audited(
        self, session: AsyncSession, session_maker: async_sessionmaker[AsyncSession], monkeypatch: pytest.MonkeyPatch
    ) -> None:
        _caps(monkeypatch, depth=1, actor=1, crossing=1)
        gate = admission.job_admission()

        with admission.fan_out_group():
            for _ in range(12):
                await invention_service.enqueue(session, make_crossing(actor="player:exempt"))

        assert await _job_rows(session) == 12
        assert gate.depth == 0
        assert await shed_rows(session_maker) == []


class TestEvolutionAndTeaching:
    @pytest.mark.asyncio
    async def test_a_shed_evolution_leaves_the_door_open_and_one_audit_row(
        self,
        session: AsyncSession,
        session_maker: async_sessionmaker[AsyncSession],
        grant_skill: GrantSkillFactory,
        monkeypatch: pytest.MonkeyPatch,
    ) -> None:
        monkeypatch.setattr(settings, "oracle_max_jobs_per_actor", 1)
        actor = npc("evolver")
        parent = await grant_skill(actor)
        holder = _gated("holder")

        try:
            await park_invention(session, holder, actor)
            assert await invention_service.enqueue_evolution(session, parent, _fire(actor)) is None

            reloaded = await session.get(GrantedSkill, parent.id, populate_existing=True)
            assert reloaded is not None
            assert reloaded.evolved_at is None
            [row] = await shed_rows(session_maker)
            assert row.details["reason"] == ShedReason.ACTOR_CAP.value
            assert row.details["actor"] == actor
        finally:
            await _release_all([holder])

    @pytest.mark.asyncio
    async def test_a_lost_evolution_claim_releases_its_reservation(
        self, session: AsyncSession, grant_skill: GrantSkillFactory
    ) -> None:
        actor = npc("evolved")
        parent = await grant_skill(actor, evolved_at=datetime.now(UTC))
        gate = admission.job_admission()

        assert await invention_service.enqueue_evolution(session, parent, _fire(actor)) is None

        assert gate.depth == 0

    @pytest.mark.asyncio
    async def test_a_failing_evolution_claim_releases_its_reservation(
        self, session: AsyncSession, grant_skill: GrantSkillFactory, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        actor = npc("evolver")
        parent = await grant_skill(actor)
        gate = admission.job_admission()

        async def failing_execute(*_args: object, **_kwargs: object) -> None:
            raise RuntimeError

        monkeypatch.setattr(session, "execute", failing_execute)
        with pytest.raises(RuntimeError):
            await invention_service.enqueue_evolution(session, parent, _fire(actor))

        assert gate.depth == 0

    @pytest.mark.asyncio
    async def test_a_shed_teaching_returns_none_and_leaves_one_audit_row(
        self, session: AsyncSession, session_maker: async_sessionmaker[AsyncSession], monkeypatch: pytest.MonkeyPatch
    ) -> None:
        monkeypatch.setattr(settings, "oracle_max_jobs_per_actor", 1)
        actor = npc("learner")
        holder = _gated("holder")

        try:
            await park_invention(session, holder, actor)
            assert await invention_service.enqueue_taught(session, _teaching(actor)) is None

            [row] = await shed_rows(session_maker)
            assert row.details == {
                "actor": actor,
                "motif_id": DODGE_THEN_STRIKE,
                "reason": "actor_cap",
                "limit": 1,
            }
        finally:
            await _release_all([holder])


def _teaching(actor: str) -> invention_service.Teaching:
    return invention_service.Teaching(
        actor=actor,
        event_ids=("event:taught",),
        telegraph_tier=1,
        break_state="yield",
        teacher_persona_id="persona:1:0",
        teacher_text=None,
        motif_id=DODGE_THEN_STRIKE,
    )


class TestLeakWindows:
    """No path that raises between admit and the hand-off to the job's task may keep a reservation."""

    @pytest.mark.asyncio
    async def test_a_failing_job_build_reserves_nothing(
        self, session: AsyncSession, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        gate = admission.job_admission()

        def failing_json(*_args: object) -> None:
            raise RuntimeError

        monkeypatch.setattr(invention_service, "crossing_to_json", failing_json)
        with pytest.raises(RuntimeError):
            await _enqueue(session, npc("a"), _gated())
        with pytest.raises(RuntimeError):
            await invention_service.enqueue_taught(session, _teaching(npc("b")))

        assert gate.depth == 0

    @pytest.mark.asyncio
    @pytest.mark.parametrize("failure", [RuntimeError, asyncio.CancelledError])
    async def test_a_failing_or_cancelled_commit_releases_the_reservation(
        self, session: AsyncSession, monkeypatch: pytest.MonkeyPatch, failure: type[BaseException]
    ) -> None:
        """A cancellation is not an ``Exception``; a guard that missed it would shrink the cap for good."""
        gate = admission.job_admission()

        async def failing_commit() -> None:
            raise failure

        monkeypatch.setattr(session, "commit", failing_commit)
        with pytest.raises(failure):
            await _enqueue(session, npc("a"), _gated())

        assert gate.depth == 0


class TestRedrive:
    @pytest.mark.asyncio
    async def test_redriven_npc_rows_are_adopted_and_player_rows_are_not(
        self, session: AsyncSession, session_maker: async_sessionmaker[AsyncSession], monkeypatch: pytest.MonkeyPatch
    ) -> None:
        _caps(monkeypatch, depth=1, actor=1, crossing=1)
        gate = admission.job_admission()
        for actor in (npc("a"), npc("b"), "player:redrive"):
            await _make_job(session, status=JobStatus.RUNNING, actor=actor)
        client = _gated()

        try:
            assert await invention_service.redrive_unfinished(session, client) == 3

            assert gate.depth == 2
            assert gate.depth_for("player:redrive") == 0
            assert await shed_rows(session_maker) == []
        finally:
            await _release_all([client])

        assert gate.depth == 0
