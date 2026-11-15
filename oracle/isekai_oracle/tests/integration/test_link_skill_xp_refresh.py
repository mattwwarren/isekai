"""A body's skill XP, carried on ``refresh.skill_xp`` behind the ``skill_xp`` capability (RFC 0017 A2).

Proposal D-SKILLXP, not yet in ARCHITECTURE.md. A player's refresh carries
``skill_xp {earned, required}`` from its open run's stored state, only to a game
that listed ``skill_xp`` on this socket's latest hello. ``required`` is
``skill_xp_required`` at the stored ordinal, the run's deepest floor and the
world seed. A growth refresh always carries it; with nothing else to send it
goes alone only when ``earned`` is above zero. Absent means no open run. A game
that did not list the member gets byte-identical frames, and the withhold is
logged once per socket. No test here calls a model (D-LLM): the state is seeded
on the run row.

Absence is proven by ``reply_to``'s barrier: the frames ahead of its ack are the
whole reply.
"""

from __future__ import annotations

import logging
from collections.abc import Callable
from typing import Any

import pytest
from sqlalchemy import update
from sqlalchemy.ext.asyncio import AsyncSession
from sqlmodel import col

from isekai_oracle.contract import validate
from isekai_oracle.core.config import settings
from isekai_oracle.domain.skill_xp import skill_xp_required
from isekai_oracle.floors.service import seed_for_world
from isekai_oracle.models.invention_job import JobStatus
from isekai_oracle.models.run import Run
from isekai_oracle.services import run_service, skill_xp_service
from isekai_oracle.tests.helpers.logs import capture_logs, logged_named, logged_text
from isekai_oracle.tests.integration.support.link_frames import (
    LinkLogs,
    damage_frame,
    hello_frame,
    refresh_payloads,
    reply_to,
    skill_xp_withheld,
    withheld,
)
from isekai_oracle.tests.integration.support.link_socket import LinkSocket
from isekai_oracle.tests.integration.support.offers import _seed_candidate
from isekai_oracle.tests.integration.support.runs import seed_run

RUN = "run:skill-xp-refresh"
SKILL_XP = "skill_xp"
DECLARED = ["shape_effect", "mined_motif", "skill_proficiency", SKILL_XP]
UNDECLARED: list[list[str] | None] = [None, ["shape_effect", "mined_motif", "skill_proficiency"]]
SERVICE_LOGGER = logging.getLogger(skill_xp_service.__name__)


def _state(earned: int, ordinal: int = 1) -> dict[str, object]:
    return {"earned": earned, "ordinal": ordinal, "banked": {"dodge_then_strike": 1.0}}


def _required(deepest_floor: int, ordinal: int = 1) -> int:
    return skill_xp_required(ordinal, deepest_floor, seed_for_world(settings.world_id))


def _with_skill_xp(frames: list[dict[str, Any]]) -> list[dict[str, Any]]:
    return [payload for payload in refresh_payloads(frames) if SKILL_XP in payload]


async def _hello(
    socket: LinkSocket, actors: list[str], capabilities: list[str] | None, *, seq: int = 1
) -> list[dict[str, Any]]:
    return await reply_to(socket, hello_frame(seq, actors=actors, run=RUN, capabilities=capabilities), seq + 1)


async def _growth(socket: LinkSocket, actor: str, *, seq: int) -> list[dict[str, Any]]:
    """Two damage frames, the second of which grows the body's vitals; the second's reply."""
    await reply_to(socket, damage_frame(seq, actor, hp_pct=90.0, t_ticks=0), seq + 1)
    return await reply_to(socket, damage_frame(seq + 2, actor, hp_pct=40.0, t_ticks=1), seq + 3)


class TestADeclaredGame:
    async def test_the_hello_snapshot_carries_skill_xp_alone_when_earned_is_above_zero(
        self, open_link: Callable[..., LinkSocket], session: AsyncSession, actor: str
    ) -> None:
        await seed_run(session, RUN, [actor], deepest_floor=3, skill_xp={actor: _state(3)})

        async with open_link() as socket:
            assert await socket.accepted()
            frames = await _hello(socket, [actor], DECLARED)

        [payload] = _with_skill_xp(frames)
        assert payload["actor"] == actor
        assert payload[SKILL_XP] == {"earned": 3, "required": _required(3)}
        assert set(payload) == {"floor", "actor", "slots", SKILL_XP}
        [frame] = [frame for frame in frames if frame["type"] == "refresh"]
        assert validate.round_trip("link_message", frame) == frame

    async def test_a_growth_refresh_carries_skill_xp_even_at_zero(
        self, open_link: Callable[..., LinkSocket], session: AsyncSession, actor: str
    ) -> None:
        await seed_run(session, RUN, [actor], deepest_floor=1)

        async with open_link() as socket:
            assert await socket.accepted()
            await _hello(socket, [actor], DECLARED)
            frames = await _growth(socket, actor, seq=3)

        grown = [payload for payload in refresh_payloads(frames) if "vitals" in payload]
        assert grown
        assert grown[0][SKILL_XP] == {"earned": 0, "required": _required(1)}

    async def test_earned_zero_with_no_growth_sends_no_frame(
        self, open_link: Callable[..., LinkSocket], session: AsyncSession, actor: str
    ) -> None:
        await seed_run(session, RUN, [actor], deepest_floor=1)

        async with open_link() as socket:
            assert await socket.accepted()
            frames = await _hello(socket, [actor], DECLARED)

        assert refresh_payloads(frames) == []

    async def test_past_floor_ten_required_follows_the_deepest_floor_between_frames(
        self, open_link: Callable[..., LinkSocket], session: AsyncSession, actor: str
    ) -> None:
        await seed_run(session, RUN, [actor], deepest_floor=20, skill_xp={actor: _state(2)})

        async with open_link() as socket:
            assert await socket.accepted()
            first = _with_skill_xp(await _hello(socket, [actor], DECLARED))
            await session.execute(update(Run).where(col(Run.run_id) == RUN).values(deepest_floor=30))
            await session.commit()
            second = _with_skill_xp(await _hello(socket, [actor], DECLARED, seq=3))

        assert first[0][SKILL_XP]["required"] == _required(20)
        assert second[0][SKILL_XP]["required"] == _required(30)
        assert first[0][SKILL_XP]["required"] != second[0][SKILL_XP]["required"]

    async def test_no_open_run_means_the_field_is_absent(
        self, open_link: Callable[..., LinkSocket], actor: str
    ) -> None:
        async with open_link() as socket:
            assert await socket.accepted()
            await reply_to(socket, hello_frame(1, actors=[actor], capabilities=DECLARED), 2)
            frames = await _growth(socket, actor, seq=3)

        grown = refresh_payloads(frames)
        assert grown
        assert all(SKILL_XP not in payload for payload in grown)

    async def test_no_open_run_reports_nothing_and_reads_no_run_columns(
        self, session: AsyncSession, actor: str, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        async def no_read(*_args: object) -> run_service.SkillXpView | None:
            msg = "with no open run the report must not read the run's columns"
            raise AssertionError(msg)

        monkeypatch.setattr(run_service, "skill_xp_view", no_read)

        assert await skill_xp_service.report(session, actor) is None

    async def test_a_run_closed_between_the_two_reads_reports_nothing(
        self, session: AsyncSession, actor: str, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        await seed_run(session, RUN, [actor], skill_xp={actor: _state(3)})

        async def closed(*_args: object) -> run_service.SkillXpView | None:
            return None

        monkeypatch.setattr(run_service, "skill_xp_view", closed)

        assert await skill_xp_service.report(session, actor) is None

    async def test_a_non_player_reports_nothing(self, session: AsyncSession) -> None:
        await seed_run(session, RUN, ["enemy:boss"], skill_xp={"enemy:boss": _state(4)})

        assert await skill_xp_service.report(session, "enemy:boss") is None

    async def test_an_unreadable_state_leaves_the_field_out_and_is_logged(
        self, open_link: Callable[..., LinkSocket], session: AsyncSession, actor: str
    ) -> None:
        await seed_run(session, RUN, [actor], skill_xp={actor: {"earned": "x"}})

        with capture_logs(SERVICE_LOGGER, logging.INFO) as records:
            async with open_link() as socket:
                assert await socket.accepted()
                await _hello(socket, [actor], DECLARED)
                frames = await _growth(socket, actor, seq=3)

        grown = refresh_payloads(frames)
        assert grown
        assert all(SKILL_XP not in payload for payload in grown)
        unreadable = logged_named(records, skill_xp_service.SKILL_XP_STATE_UNREADABLE)
        assert unreadable
        assert logged_text(unreadable[0], "run") == RUN
        assert unreadable[0].levelno == logging.WARNING


class TestAResolvedOffer:
    async def test_a_declined_offer_choice_is_answered_with_the_consumed_and_advanced_skill_xp(
        self, open_link: Callable[..., LinkSocket], session: AsyncSession, actor: str
    ) -> None:
        """RFC 0017 A4, #1140: the resolution spends ``required`` as it opened, and the reply carries the result."""
        opened = {"offer_id": "offer:wire:xp", "required": _required(3)}
        state = {**_state(7), "offer": opened}
        await seed_run(session, RUN, [actor], deepest_floor=3, skill_xp={actor: state})
        await _seed_candidate(session, actor, "offer:wire:xp", "dodge_then_strike", JobStatus.OFFERED)
        decline = {"type": "offer_choice", "seq": 3, "payload": {"offer_id": "offer:wire:xp", "declined": True}}

        async with open_link() as socket:
            assert await socket.accepted()
            await _hello(socket, [actor], DECLARED)
            frames = await reply_to(socket, decline, 4)

        refreshes = _with_skill_xp(frames)
        assert refreshes, "the choice's reply must carry the new skill XP"
        assert refreshes[-1]["actor"] == actor
        assert refreshes[-1][SKILL_XP] == {"earned": 7 - _required(3), "required": _required(3, ordinal=2)}
        refresh = next(frame for frame in frames if frame["type"] == "refresh" and SKILL_XP in frame["payload"])
        assert validate.round_trip("link_message", refresh) == refresh


class TestTheGate:
    @pytest.mark.parametrize("capabilities", UNDECLARED, ids=["no-capabilities", "other-members"])
    async def test_a_game_that_did_not_declare_it_gets_no_field_and_no_xp_only_frame(
        self,
        open_link: Callable[..., LinkSocket],
        session: AsyncSession,
        actor: str,
        capabilities: list[str] | None,
    ) -> None:
        await seed_run(session, RUN, [actor], deepest_floor=1, skill_xp={actor: _state(3)})

        async with open_link() as socket:
            assert await socket.accepted()
            snapshot = await _hello(socket, [actor], capabilities)
            frames = await _growth(socket, actor, seq=3)

        assert refresh_payloads(snapshot) == [], "a skill-XP-only frame is not sent at all"
        grown = refresh_payloads(frames)
        assert grown
        assert all(SKILL_XP not in payload for payload in grown)

    async def test_the_withhold_is_logged_once_per_socket(
        self,
        open_link: Callable[..., LinkSocket],
        session: AsyncSession,
        actor_factory: Callable[[], str],
        link_logs: LinkLogs,
    ) -> None:
        first, second = actor_factory(), actor_factory()
        await seed_run(session, RUN, [first, second], skill_xp={first: _state(3), second: _state(1)})

        async with open_link() as socket:
            assert await socket.accepted()
            await _hello(socket, [first, second], ["shape_effect"])
            await _growth(socket, first, seq=3)
            await _growth(socket, second, seq=7)

        assert withheld(link_logs.gate) == skill_xp_withheld(first)

    async def test_before_the_first_hello_nothing_carries_the_field(
        self, open_link: Callable[..., LinkSocket], session: AsyncSession, actor: str
    ) -> None:
        await seed_run(session, RUN, [actor], skill_xp={actor: _state(3)})

        async with open_link() as socket:
            assert await socket.accepted()
            frames = await _growth(socket, actor, seq=1)

        assert all(SKILL_XP not in payload for payload in refresh_payloads(frames))
