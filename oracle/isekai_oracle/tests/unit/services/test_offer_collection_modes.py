"""One offer's collection modes (RFC 0017 A4, R5 and R7): the registry rules and the superseded row."""

from __future__ import annotations

import asyncio
from types import SimpleNamespace
from typing import cast
from uuid import uuid4

import pytest

from isekai_oracle.invention.service import SUPERSEDED_ERROR
from isekai_oracle.models.invention_job import InventionJob, JobStatus
from isekai_oracle.services import offer_service


def _row(status: JobStatus, error: str | None = None, actor: str = "player:p") -> InventionJob:
    return cast(InventionJob, SimpleNamespace(id=uuid4(), status=status, error=error, actor=actor))


class TestTheClosedTestIgnoresSupersededRows:
    def test_a_superseded_decline_leaves_the_offer_open(self) -> None:
        rows = [_row(JobStatus.DECLINED, SUPERSEDED_ERROR), _row(JobStatus.OFFERED)]
        assert not offer_service._offer_closed(rows)

    def test_a_plain_decline_closes_the_offer(self) -> None:
        assert offer_service._offer_closed([_row(JobStatus.DECLINED, None)])

    def test_a_grant_closes_the_offer(self) -> None:
        assert offer_service._offer_closed([_row(JobStatus.GRANTED)])

    def test_live_rows_drop_only_the_superseded_ones(self) -> None:
        kept = _row(JobStatus.OFFERED)
        plain = _row(JobStatus.DECLINED, None)
        superseded = _row(JobStatus.DECLINED, SUPERSEDED_ERROR)
        assert offer_service._live_jobs([superseded, kept, plain]) == [kept, plain]


@pytest.fixture
def registry(monkeypatch: pytest.MonkeyPatch) -> dict[str, offer_service._Flight]:
    """A fresh registry and a ``_collect`` that waits until cancelled, so tasks stay running."""
    monkeypatch.setattr(offer_service, "_COLLECTING", {})
    flights: dict[str, offer_service._Flight] = {}
    monkeypatch.setattr(offer_service, "_FLIGHTS", flights)

    async def parked(*_args: object, **_kwargs: object) -> None:
        await asyncio.Event().wait()

    monkeypatch.setattr(offer_service, "_collect", parked)
    return flights


async def _settle() -> None:
    await asyncio.sleep(0)


class TestTheRegistryRules:
    async def test_an_upgrade_ask_replaces_a_running_legacy_collection(
        self, registry: dict[str, offer_service._Flight]
    ) -> None:
        offer_service._start_collection("offer:a", "player:p", [], 2, bare_entries=True)
        legacy = offer_service._COLLECTING["offer:a"]
        await _settle()

        offer_service._start_collection("offer:a", "player:p", [], 2, bare_entries=False)
        await _settle()

        assert legacy.cancelled()
        assert offer_service._COLLECTING["offer:a"] is not legacy
        assert registry["offer:a"].bare_entries is False

    async def test_a_legacy_ask_is_absorbed_by_a_running_upgrade_collection(
        self, registry: dict[str, offer_service._Flight]
    ) -> None:
        offer_service._start_collection("offer:b", "player:p", [], 2, bare_entries=False)
        running = offer_service._COLLECTING["offer:b"]

        offer_service._start_collection("offer:b", "player:p", [], 2, bare_entries=True)

        assert offer_service._COLLECTING["offer:b"] is running
        assert registry["offer:b"].bare_entries is False
        running.cancel()

    async def test_a_same_mode_ask_is_absorbed(self, registry: dict[str, offer_service._Flight]) -> None:
        offer_service._start_collection("offer:c", "player:p", [], 2, bare_entries=True)
        running = offer_service._COLLECTING["offer:c"]

        offer_service._start_collection("offer:c", "player:p", [], 2, bare_entries=True)

        assert offer_service._COLLECTING["offer:c"] is running
        running.cancel()

    async def test_a_running_task_without_a_flight_record_is_absorbed(
        self, registry: dict[str, offer_service._Flight]
    ) -> None:
        offer_service._start_collection("offer:d", "player:p", [], 2, bare_entries=True)
        running = offer_service._COLLECTING["offer:d"]
        registry.pop("offer:d")

        offer_service._start_collection("offer:d", "player:p", [], 2, bare_entries=False)

        assert offer_service._COLLECTING["offer:d"] is running
        running.cancel()

    async def test_a_foreign_upgrade_ask_does_not_replace_a_legacy_collection(
        self, registry: dict[str, offer_service._Flight]
    ) -> None:
        offer_service._start_collection("offer:foreign", "player:owner", [], 2, bare_entries=True)
        running = offer_service._COLLECTING["offer:foreign"]
        await _settle()

        assert not offer_service._supersede_legacy_collection(
            "player:other", "offer:foreign", [_row(JobStatus.RUNNING, actor="player:owner")]
        )
        offer_service._start_collection("offer:foreign", "player:other", [], 2, bare_entries=False)
        await _settle()

        assert offer_service._COLLECTING["offer:foreign"] is running
        assert registry["offer:foreign"].actor == "player:owner"
        running.cancel()

    async def test_a_legacy_flight_of_another_actor_blocks_supersede_on_its_own(
        self, registry: dict[str, offer_service._Flight]
    ) -> None:
        offer_service._start_collection("offer:own", "player:owner", [], 2, bare_entries=True)
        running = offer_service._COLLECTING["offer:own"]
        await _settle()

        assert not offer_service._supersede_legacy_collection(
            "player:other", "offer:own", [_row(JobStatus.RUNNING, actor="player:other")]
        )
        assert not running.cancelled()
        running.cancel()

    async def test_a_row_of_another_actor_blocks_supersede_on_its_own(
        self, registry: dict[str, offer_service._Flight]
    ) -> None:
        offer_service._start_collection("offer:mixed", "player:p", [], 2, bare_entries=True)
        running = offer_service._COLLECTING["offer:mixed"]
        await _settle()

        assert not offer_service._supersede_legacy_collection(
            "player:p", "offer:mixed", [_row(JobStatus.RUNNING, actor="player:foreign")]
        )
        assert not running.cancelled()
        running.cancel()

    def test_supersede_cancels_only_a_running_legacy_collection(
        self, registry: dict[str, offer_service._Flight]
    ) -> None:
        assert not offer_service._supersede_legacy_collection("player:p", "offer:none", ())


class TestStoppingACollectionForATopUp:
    """``_stop_collection`` (RFC 0017 A5): a re-ask that tops a rite into an offer restarts its watch."""

    async def test_it_cancels_and_unregisters_a_running_collection_of_the_same_actor(
        self, registry: dict[str, offer_service._Flight]
    ) -> None:
        offer_service._start_collection("offer:top", "player:p", [], 2, bare_entries=False)
        running = offer_service._COLLECTING["offer:top"]
        await _settle()

        offer_service._stop_collection("offer:top", "player:p")
        await _settle()

        assert running.cancelled()
        assert "offer:top" not in offer_service._COLLECTING
        assert "offer:top" not in registry

    async def test_it_leaves_a_foreign_actors_flight_alone(self, registry: dict[str, offer_service._Flight]) -> None:
        offer_service._start_collection("offer:theirs", "player:owner", [], 2, bare_entries=False)
        running = offer_service._COLLECTING["offer:theirs"]
        await _settle()

        offer_service._stop_collection("offer:theirs", "player:other")
        await _settle()

        assert not running.cancelled()
        assert offer_service._COLLECTING["offer:theirs"] is running
        assert registry["offer:theirs"].actor == "player:owner"
        running.cancel()

    def test_it_is_a_no_op_with_nothing_running(self, registry: dict[str, offer_service._Flight]) -> None:
        offer_service._stop_collection("offer:idle", "player:p")

        assert "offer:idle" not in offer_service._COLLECTING
        assert registry == {}

    async def test_a_following_start_registers_a_fresh_watch_the_old_callback_cannot_drop(
        self, registry: dict[str, offer_service._Flight]
    ) -> None:
        first_ids, second_ids = [uuid4()], [uuid4(), uuid4()]
        offer_service._start_collection("offer:again", "player:p", first_ids, 2, bare_entries=False)
        old = offer_service._COLLECTING["offer:again"]
        await _settle()

        offer_service._stop_collection("offer:again", "player:p")
        offer_service._start_collection("offer:again", "player:p", second_ids, 2, bare_entries=False)
        fresh = offer_service._COLLECTING["offer:again"]
        await _settle()
        await _settle()

        assert old.cancelled()
        assert fresh is not old
        assert offer_service._COLLECTING["offer:again"] is fresh
        assert registry["offer:again"].job_ids == tuple(second_ids)
        fresh.cancel()
