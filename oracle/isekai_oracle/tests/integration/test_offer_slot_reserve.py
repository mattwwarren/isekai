"""One model-call slot held back for level-up offer candidates, against real Postgres (#916).

The playtest that filed #916 had nine of a player's own invention jobs holding
both shared slots for minutes, so a level-up offer's first candidate waited
for an in-flight call to finish and then needed its own, past the 55 s offer
window. Reordering the queue cannot fix a pair of calls already inside the
model; only a slot kept free can. With ``ORACLE_OFFER_RESERVED_SLOTS=1`` (the
shipped default, ``offer_slot_reserve_on`` here) non-offer work holds at most
one of the two slots, and a live offer candidate takes the other at once.

What is pinned: at most one non-offer call is in flight while five of a
player's jobs are queued; the offer's first candidate enters with no holder
released; a second candidate waits for a slot, not for the restricted holder's
class; each deferred job logs ``invention_job_deferred`` with its actor and
reason; nothing is shed; and retiring a slot-waiting candidate leaks no slot.

D-LLM: every client below is a ``GatedClient`` stub. No test reaches a model.
"""

from __future__ import annotations

import asyncio
import logging
from collections.abc import Callable

import pytest
from sqlalchemy.ext.asyncio import AsyncSession, async_sessionmaker

from isekai_oracle.invention import admission
from isekai_oracle.invention import service as invention_service
from isekai_oracle.invention.model_slots import PrioritySemaphore, SlotPriority
from isekai_oracle.services import offer_service
from isekai_oracle.tests.helpers.invention import (
    GATE_TIMEOUT_S,
    GatedClient,
    _serve,
    _wait_until,
    make_crossing,
    release_and_drain,
    valid_response,
)
from isekai_oracle.tests.helpers.logs import capture_logs, logged_named, logged_number, logged_text
from isekai_oracle.tests.helpers.mining import shipped_motif_ids
from isekai_oracle.tests.integration.support.crossing_bank import seed_bank_row
from isekai_oracle.tests.integration.support.invention import patch_accepting_balance, shed_rows

QUEUED_JOBS = 5
DEFERRED = invention_service.INVENTION_JOB_DEFERRED_EVENT
DEFERRED_REASON = invention_service.INVENTION_JOB_DEFERRED_REASON


@pytest.fixture(autouse=True)
def accepting_balance(monkeypatch: pytest.MonkeyPatch) -> None:
    """A released job grants rather than refusing on balance: the slot accounting is what is under test."""
    patch_accepting_balance(monkeypatch)


def _gated(label: str, arrivals: list[str]) -> GatedClient:
    return GatedClient(valid_response(), label=label, arrivals=arrivals)


async def _drain(clients: list[GatedClient]) -> None:
    await release_and_drain(clients, invention_service.drain_jobs, offer_service.drain_offers)


async def _queue_player_jobs(
    session: AsyncSession, actor: str, motifs: list[str], arrivals: list[str]
) -> dict[str, GatedClient]:
    """Enqueue one ordinary (non-offer) invention job per motif for ``actor``, each with its own parked client.

    Returns each job's id, as a string (the form the log carries), mapped to its client.
    """
    jobs: dict[str, GatedClient] = {}
    for index, motif_id in enumerate(motifs):
        client = _gated(f"p-{index}", arrivals)
        job_id = await invention_service.enqueue(session, make_crossing(actor=actor, motif_id=motif_id), client)
        jobs[str(job_id)] = client
    return jobs


async def _one_holder(clients: list[GatedClient], semaphore: PrioritySemaphore) -> GatedClient:
    """Wait until exactly one of ``clients`` is inside its call and the rest are queued, and return that one."""
    await _wait_until(
        lambda: sum(client.entered.is_set() for client in clients) == 1 and semaphore.waiting == len(clients) - 1
    )
    [holder] = [client for client in clients if client.entered.is_set()]
    return holder


@pytest.mark.usefixtures("configured_engine", "offer_slot_reserve_on")
class TestOfferSlotReserve:
    """Acceptance 1 and 2 of #916: an offer never waits behind all N of a player's in-flight jobs."""

    @pytest.mark.asyncio
    async def test_five_queued_jobs_hold_one_slot_and_the_offer_enters_with_no_release(
        self,
        session: AsyncSession,
        session_maker: async_sessionmaker[AsyncSession],
        actor_factory: Callable[[], str],
        monkeypatch: pytest.MonkeyPatch,
    ) -> None:
        semaphore = invention_service.model_call_semaphore()
        assert semaphore.reserved_for_offers == 1
        player_a, player_b = actor_factory(), actor_factory()
        motifs = shipped_motif_ids()
        arrivals: list[str] = []
        offer_client = _serve(monkeypatch, _gated("offer", arrivals))
        clients: list[GatedClient] = []

        try:
            with (
                capture_logs(invention_service.LOGGER, logging.INFO) as records,
                capture_logs(admission.LOGGER, logging.WARNING) as shed_records,
            ):
                jobs = await _queue_player_jobs(session, player_a, motifs[:QUEUED_JOBS], arrivals)
                clients = list(jobs.values())
                holder = await _one_holder(clients, semaphore)
                [holder_job] = [job_id for job_id, client in jobs.items() if client is holder]

                assert semaphore.restricted_held == 1
                assert sorted(client.calls for client in clients) == [0, 0, 0, 0, 1]
                assert len(arrivals) == 1

                await seed_bank_row(session, player_b, motifs[0], score=9.0)
                await offer_service.request_offer(
                    session, actor=player_b, level=4, offer_id="offer:first", prefetch=False
                )
                await asyncio.wait_for(offer_client.entered.wait(), timeout=GATE_TIMEOUT_S)

                assert holder.calls == 1
                assert len(arrivals) == 2
                assert arrivals[-1] == "offer"
                assert semaphore.waiting == QUEUED_JOBS - 1

                # The cap-full, no-free-slot case: the offer holds the other slot, and this ask still logs.
                late = _gated("p-late", arrivals)
                clients.append(late)
                late_job = await invention_service.enqueue(
                    session, make_crossing(actor=player_a, motif_id=motifs[QUEUED_JOBS]), late
                )
                await _wait_until(lambda: semaphore.waiting == QUEUED_JOBS)

            deferred = logged_named(records, DEFERRED)
            deferred_jobs = {logged_text(record, "job_id") for record in deferred}
            # The four that queued behind the one holder, plus the late ask; one record each, none for the holder.
            assert len(deferred) == (QUEUED_JOBS - 1) + 1
            assert deferred_jobs == (set(jobs) - {holder_job}) | {str(late_job)}
            for record in deferred:
                assert record.levelno == logging.INFO
                assert logged_text(record, "actor") == player_a
                assert logged_text(record, "reason") == DEFERRED_REASON
                assert logged_text(record, "kind") == "invention"
                assert logged_text(record, "motif_id") in motifs[: QUEUED_JOBS + 1]
                assert logged_number(record, "reserved") == 1
                assert logged_number(record, "held") == 1
            assert player_b not in {logged_text(record, "actor") for record in deferred}

            # No shed: a player's job is never shed, and no audit row is written for one.
            assert logged_named(shed_records, admission.JOB_SHED_RESOURCE_TYPE) == []
            assert await shed_rows(session_maker) == []
        finally:
            await _drain([*clients, offer_client])

    @pytest.mark.asyncio
    async def test_a_second_candidate_waits_for_the_restricted_holder_to_free_a_slot(
        self, session: AsyncSession, actor_factory: Callable[[], str], monkeypatch: pytest.MonkeyPatch
    ) -> None:
        semaphore = invention_service.model_call_semaphore()
        player_a, player_b = actor_factory(), actor_factory()
        motifs = shipped_motif_ids()
        arrivals: list[str] = []
        offer_client = _serve(monkeypatch, _gated("offer", arrivals))
        clients: list[GatedClient] = []

        try:
            clients = list((await _queue_player_jobs(session, player_a, motifs[:QUEUED_JOBS], arrivals)).values())
            holder = await _one_holder(clients, semaphore)

            await seed_bank_row(session, player_b, motifs[0], score=9.0)
            await seed_bank_row(session, player_b, motifs[1], score=8.0)
            with capture_logs(invention_service.LOGGER, logging.INFO) as records:
                await offer_service.request_offer(
                    session, actor=player_b, level=4, offer_id="offer:two", prefetch=False
                )
                await asyncio.wait_for(offer_client.entered.wait(), timeout=GATE_TIMEOUT_S)
                await _wait_until(lambda: semaphore.waiting_at(SlotPriority.OFFER) == 1)

                assert offer_client.calls == 1
                assert semaphore.waiting == QUEUED_JOBS

                # Release the restricted holder, not the offer client: finishing candidate one would let
                # candidate two run for the wrong reason.
                holder.release()
                await _wait_until(lambda: offer_client.calls == 2)

            assert arrivals[-2:] == ["offer", "offer"]
            assert sum(client.calls for client in clients) == 1
            # An offer candidate is never deferred by the reserve, so it logs nothing.
            assert logged_named(records, DEFERRED) == []
        finally:
            await _drain([*clients, offer_client])

    @pytest.mark.asyncio
    async def test_retiring_a_slot_waiting_candidate_leaks_no_slot(
        self, session: AsyncSession, actor_factory: Callable[[], str], monkeypatch: pytest.MonkeyPatch
    ) -> None:
        semaphore = invention_service.model_call_semaphore()
        player_a, player_b = actor_factory(), actor_factory()
        motifs = shipped_motif_ids()
        arrivals: list[str] = []
        offer_client = _serve(monkeypatch, _gated("offer", arrivals))
        clients: list[GatedClient] = []

        try:
            clients = list((await _queue_player_jobs(session, player_a, motifs[:QUEUED_JOBS], arrivals)).values())
            await _one_holder(clients, semaphore)
            await seed_bank_row(session, player_b, motifs[0], score=9.0)
            await seed_bank_row(session, player_b, motifs[1], score=8.0)
            await offer_service.request_offer(
                session, actor=player_b, level=4, offer_id="offer:retire", prefetch=False
            )
            await asyncio.wait_for(offer_client.entered.wait(), timeout=GATE_TIMEOUT_S)
            await _wait_until(lambda: semaphore.waiting_at(SlotPriority.OFFER) == 1)

            await offer_service.resolve_offer_choice(session, offer_id="offer:retire", skill_id=None, declined=True)
            assert semaphore.waiting_at(SlotPriority.OFFER) == 0
        finally:
            await _drain([*clients, offer_client])

        assert semaphore.waiting == 0
        assert semaphore.restricted_held == 0
        async with (
            asyncio.timeout(2),
            semaphore.slot(SlotPriority.OFFER, key="probe-1"),
            semaphore.slot(SlotPriority.OFFER, key="probe-2"),
        ):
            pass
        assert semaphore.waiting == 0
        assert semaphore.restricted_held == 0
