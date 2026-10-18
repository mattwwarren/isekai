"""A ``world_shaped`` frame, folded into the run's record as a claimed count (RFC 0012 proposal A8, D-LEAN).

The frame is not an Event: it never reaches ingest, credit or motif detection.
What it adds is one count per ``(floor, damage_type)`` on the open run's
record, and the count is idempotent because the fold claims the frame's own
replay key in ``ingested_event`` inside its own transaction, after it has
locked the run row. A resend -- on the same socket or after a reconnect --
loses the claim, rolls back and counts nothing. The pure fold and its caps are
``tests/unit/domain/test_run_record_shaped.py``'s.
"""

from __future__ import annotations

import asyncio
import json
import logging
from collections.abc import Callable, Iterator
from datetime import UTC, datetime
from http import HTTPStatus
from typing import Any

import pytest
from httpx import AsyncClient
from pydantic import JsonValue
from sqlalchemy import func, select
from sqlalchemy.ext.asyncio import AsyncSession, async_sessionmaker

from isekai_oracle.contract.link_message import WorldShapedPayload
from isekai_oracle.core.config import settings
from isekai_oracle.domain import run_record
from isekai_oracle.domain.run_record import Fact, RunRecord
from isekai_oracle.floors import turn
from isekai_oracle.models.ingested_event import IngestedEvent
from isekai_oracle.models.run import RunReason
from isekai_oracle.services import run_service
from isekai_oracle.tests.helpers.contract_fixtures import link_message_fixture, payload_of, world_shaped_frame
from isekai_oracle.tests.helpers.logs import capture_logs, logged_named, logged_number, logged_text
from isekai_oracle.tests.integration.conftest import (
    LinkSocket,
    committed_claim,
    hello_frame,
    run_ended_payload,
    run_row,
    seed_run,
    stored_record,
)

WORLD = settings.world_id
PLAYER = "player:1"
"""The golden frame's actor (``62_world_shaped.json``)."""

RUN_A = "run:a"
SHAPED_FLOOR = 3
ENDED_AT = datetime(2026, 10, 1, 12, 0, tzinfo=UTC)
LINK_LOGGER = "isekai_oracle.api.link"
RUN_SERVICE_LOGGER = "isekai_oracle.services.run_service"


@pytest.fixture
def run_logs() -> Iterator[list[logging.LogRecord]]:
    with capture_logs(logging.getLogger(RUN_SERVICE_LOGGER), logging.INFO) as captured:
        yield captured


def _frame(seq: int, **payload: JsonValue) -> dict[str, JsonValue]:
    """The golden ``world_shaped`` frame at ``seq``, with any payload key overridden."""
    frame = world_shaped_frame(**payload)
    frame["seq"] = seq
    return frame


def _key(frame: dict[str, JsonValue]) -> str:
    """The replay key the link builds for ``frame``, spelled out so a change to it is a visible test change."""
    payload = payload_of(frame)
    epoch = [payload["epoch"]] if "epoch" in payload else []
    return json.dumps(
        [
            "world_shaped",
            WORLD,
            payload["actor"],
            payload["floor"],
            payload["damage_type"],
            payload["cell_count"],
            payload["t_ticks"],
            frame["seq"],
            *epoch,
        ]
    )


def _payload(frame: dict[str, JsonValue]) -> WorldShapedPayload:
    return WorldShapedPayload.model_validate(payload_of(frame))


async def _claims(session_maker: async_sessionmaker[AsyncSession]) -> int:
    """Every committed ``ingested_event`` row: nothing but this test's folds writes one here."""
    async with session_maker() as observer:
        count = (await observer.execute(select(func.count()).select_from(IngestedEvent))).scalar_one()
    return int(count)


async def _acked(socket: LinkSocket, frame: dict[str, JsonValue]) -> dict[str, Any]:
    """Send ``frame`` and return its ack, skipping anything the oracle sends ahead of it."""
    await socket.send(frame)
    while (reply := await socket.receive_json())["type"] != "ack":
        pass
    return reply


async def _send_all(open_link: Callable[..., LinkSocket], frames: list[dict[str, JsonValue]]) -> None:
    """One connection, every frame in order, each acked."""
    async with open_link() as socket:
        assert await socket.accepted()
        for frame in frames:
            await _acked(socket, frame)


class TestCounting:
    async def test_two_shapings_bound_by_a_hello_count_two(
        self, open_link: Callable[..., LinkSocket], session_maker: async_sessionmaker[AsyncSession]
    ) -> None:
        first = _frame(27, t_ticks=4200)
        second = _frame(28, t_ticks=4300)

        async with open_link() as socket:
            assert await socket.accepted()
            await socket.send(hello_frame(1, actors=[PLAYER], run=RUN_A))
            assert (await socket.receive_json())["type"] == "hello"
            acks = [await _acked(socket, frame) for frame in (first, second)]

        assert [ack["payload"]["seq"] for ack in acks] == [27, 28]
        assert (await stored_record(session_maker, RUN_A))["shaped"] == {"3": {"shock": 2}}
        assert await _claims(session_maker) == 2
        assert await committed_claim(session_maker, _key(first))
        assert await committed_claim(session_maker, _key(second))

    async def test_a_resend_counts_nothing_on_the_same_socket_or_after_a_reconnect(
        self,
        open_link: Callable[..., LinkSocket],
        session: AsyncSession,
        session_maker: async_sessionmaker[AsyncSession],
        run_logs: list[logging.LogRecord],
    ) -> None:
        await seed_run(session, RUN_A, [PLAYER])
        first = _frame(27, t_ticks=4200)
        second = _frame(28, t_ticks=4300)

        await _send_all(open_link, [first, second, first])
        await _send_all(open_link, [second, first])

        assert (await stored_record(session_maker, RUN_A))["shaped"] == {"3": {"shock": 2}}
        assert await _claims(session_maker) == 2
        replayed = logged_named(run_logs, "run_shaped_replayed")
        assert [logged_text(record, "replay_key") for record in replayed] == [
            _key(first),
            _key(second),
            _key(first),
        ]

    async def test_back_to_back_casts_with_equal_content_both_count(
        self,
        open_link: Callable[..., LinkSocket],
        session: AsyncSession,
        session_maker: async_sessionmaker[AsyncSession],
    ) -> None:
        """Only ``seq`` tells two identical casts apart; neither is a resend of the other."""
        await seed_run(session, RUN_A, [PLAYER])

        await _send_all(open_link, [_frame(27), _frame(28)])

        assert (await stored_record(session_maker, RUN_A))["shaped"] == {"3": {"shock": 2}}
        assert await _claims(session_maker) == 2

    async def test_another_epoch_is_another_frame(
        self,
        open_link: Callable[..., LinkSocket],
        session: AsyncSession,
        session_maker: async_sessionmaker[AsyncSession],
    ) -> None:
        """A restarted game process starts ``seq`` over; its epoch keeps its cast from reading as a resend."""
        await seed_run(session, RUN_A, [PLAYER])

        await _send_all(open_link, [_frame(27, epoch="epoch:one"), _frame(27, epoch="epoch:two")])

        assert (await stored_record(session_maker, RUN_A))["shaped"] == {"3": {"shock": 2}}

    async def test_a_frame_without_an_epoch_counts_and_its_resend_does_not(
        self,
        open_link: Callable[..., LinkSocket],
        session: AsyncSession,
        session_maker: async_sessionmaker[AsyncSession],
    ) -> None:
        await seed_run(session, RUN_A, [PLAYER])
        frame = link_message_fixture("valid", "63_world_shaped_without_epoch.json")
        assert isinstance(frame, dict)

        await _send_all(open_link, [frame, frame])

        assert (await stored_record(session_maker, RUN_A))["shaped"] == {"3": {"heat": 1}}
        assert await committed_claim(session_maker, _key(frame))


class TestWhatIsNotCounted:
    async def test_a_shaping_that_wrote_no_cell_is_acked_logged_and_neither_counted_nor_claimed(
        self,
        open_link: Callable[..., LinkSocket],
        session: AsyncSession,
        session_maker: async_sessionmaker[AsyncSession],
    ) -> None:
        await seed_run(session, RUN_A, [PLAYER])
        frame = link_message_fixture("valid", "64_world_shaped_cell_count_zero.json")
        assert isinstance(frame, dict)

        with capture_logs(logging.getLogger(LINK_LOGGER), logging.INFO) as records:
            async with open_link() as socket:
                assert await socket.accepted()
                ack = await _acked(socket, frame)

        assert ack["payload"]["seq"] == frame["seq"]
        [reported] = logged_named(records, "link_world_shaped_reported")
        assert logged_number(reported, "cell_count") == 0
        row = await run_row(session_maker, RUN_A)
        assert row is not None
        assert row.record == {}
        assert await _claims(session_maker) == 0

    async def test_nobody_but_a_player_shapes_the_record(
        self,
        open_link: Callable[..., LinkSocket],
        session: AsyncSession,
        session_maker: async_sessionmaker[AsyncSession],
    ) -> None:
        await seed_run(session, RUN_A, [PLAYER])

        await _send_all(open_link, [_frame(27, actor="enemy:husk:1"), _frame(28, actor="npc:persona:3:0")])

        row = await run_row(session_maker, RUN_A)
        assert row is not None
        assert row.record == {}
        assert await _claims(session_maker) == 0

    async def test_with_no_open_run_nothing_is_claimed(
        self,
        open_link: Callable[..., LinkSocket],
        session_maker: async_sessionmaker[AsyncSession],
        run_logs: list[logging.LogRecord],
    ) -> None:
        await _send_all(open_link, [_frame(27)])

        [skipped] = logged_named(run_logs, "run_fold_skipped")
        assert logged_text(skipped, "why") == run_service.SKIPPED_NO_OPEN_RUN
        assert await _claims(session_maker) == 0

    async def test_a_late_frame_after_the_run_ended_takes_the_no_open_run_path(
        self,
        open_link: Callable[..., LinkSocket],
        session: AsyncSession,
        session_maker: async_sessionmaker[AsyncSession],
        run_logs: list[logging.LogRecord],
    ) -> None:
        """Routing selects only open runs, so ``run_closed`` is not this path: that is the race below."""
        await seed_run(session, RUN_A, [PLAYER], reason=RunReason.DEATH, ended_at=ENDED_AT)

        await _send_all(open_link, [_frame(27)])

        [skipped] = logged_named(run_logs, "run_fold_skipped")
        assert logged_text(skipped, "why") == run_service.SKIPPED_NO_OPEN_RUN
        row = await run_row(session_maker, RUN_A)
        assert row is not None
        assert row.record == {}
        assert await _claims(session_maker) == 0

    async def test_a_run_closed_between_routing_and_locking_claims_nothing(
        self,
        session: AsyncSession,
        session_maker: async_sessionmaker[AsyncSession],
        run_logs: list[logging.LogRecord],
        monkeypatch: pytest.MonkeyPatch,
    ) -> None:
        await seed_run(session, RUN_A, [PLAYER])
        real_route = run_service._route

        async def route_then_close(own: AsyncSession, world: str, bodies: set[str]) -> str | None:
            target = await real_route(own, world, bodies)
            assert target is not None
            async with session_maker() as other:
                await run_service.close_run(other, world, run_ended_payload(target, reason="returned"))
            return target

        monkeypatch.setattr(run_service, "_route", route_then_close)
        frame = _frame(27)

        await run_service.fold_shaped(WORLD, _payload(frame), _key(frame))

        [skipped] = logged_named(run_logs, "run_fold_skipped")
        assert logged_text(skipped, "why") == run_service.SKIPPED_RUN_CLOSED
        assert not await committed_claim(session_maker, _key(frame))
        row = await run_row(session_maker, RUN_A)
        assert row is not None
        assert row.record == {}


class TestReplay:
    async def test_a_replay_logs_its_world_actor_and_key(
        self, session: AsyncSession, run_logs: list[logging.LogRecord]
    ) -> None:
        await seed_run(session, RUN_A, [PLAYER])
        frame = _frame(27)

        await run_service.fold_shaped(WORLD, _payload(frame), _key(frame))
        assert logged_named(run_logs, "run_shaped_replayed") == []
        await run_service.fold_shaped(WORLD, _payload(frame), _key(frame))

        [replayed] = logged_named(run_logs, "run_shaped_replayed")
        assert replayed.levelno == logging.INFO
        assert logged_text(replayed, "world") == WORLD
        assert logged_text(replayed, "actor") == PLAYER
        assert logged_text(replayed, "replay_key") == _key(frame)

    async def test_two_racing_folds_of_one_frame_count_once(
        self, session: AsyncSession, session_maker: async_sessionmaker[AsyncSession]
    ) -> None:
        await seed_run(session, RUN_A, [PLAYER])
        frame = _frame(27)

        await asyncio.gather(
            run_service.fold_shaped(WORLD, _payload(frame), _key(frame)),
            run_service.fold_shaped(WORLD, _payload(frame), _key(frame)),
        )

        assert (await stored_record(session_maker, RUN_A))["shaped"] == {"3": {"shock": 1}}
        assert await _claims(session_maker) == 1

    async def test_a_failed_fold_is_acked_logged_and_leaves_no_claim_so_a_resend_retries(
        self,
        open_link: Callable[..., LinkSocket],
        session: AsyncSession,
        session_maker: async_sessionmaker[AsyncSession],
        run_logs: list[logging.LogRecord],
        monkeypatch: pytest.MonkeyPatch,
    ) -> None:
        await seed_run(session, RUN_A, [PLAYER])
        frame = _frame(27)

        def explode(_record: RunRecord, _fact: Fact) -> None:
            msg = "the fold fell over"
            raise RuntimeError(msg)

        with monkeypatch.context() as patched:
            patched.setattr(run_record, "apply", explode)
            async with open_link() as socket:
                assert await socket.accepted()
                ack = await _acked(socket, frame)

        assert ack["payload"]["seq"] == frame["seq"]
        [failed] = logged_named(run_logs, "run_fold_failed")
        assert logged_text(failed, "run") == RUN_A
        assert not await committed_claim(session_maker, _key(frame))

        await _send_all(open_link, [frame])

        assert (await stored_record(session_maker, RUN_A))["shaped"] == {"3": {"shock": 1}}
        assert await committed_claim(session_maker, _key(frame))


class TestTheNextRotation:
    async def test_a_shaped_floor_is_not_touched_and_its_floor_serves_no_shaped_data(
        self,
        session: AsyncSession,
        session_maker: async_sessionmaker[AsyncSession],
        client: AsyncClient,
    ) -> None:
        """What was shaped is A9's to read: the record keeps it, and nothing that reads a touched floor sees it."""
        await seed_run(session, RUN_A, [PLAYER])
        frame = _frame(27)
        await run_service.fold_shaped(WORLD, _payload(frame), _key(frame))

        close = await run_service.close_run(session, WORLD, run_ended_payload(RUN_A, actors=[PLAYER]))
        previous = await turn.previous_run(session, WORLD, 1)
        # A floor is generated one ahead, when the floor above it is entered.
        await client.post(f"/worlds/{WORLD}/floors/{SHAPED_FLOOR - 1}/entered")
        response = await client.get(f"/worlds/{WORLD}/floors/{SHAPED_FLOOR}")

        assert close.rotation == 1
        assert previous is not None
        assert run_record.shaped_counts(previous.record) == {SHAPED_FLOOR: {"shock": 1}}
        assert previous.touched(SHAPED_FLOOR) is False
        assert previous.has_facts is False
        assert response.status_code == HTTPStatus.OK
        assert "shaped" not in response.text
