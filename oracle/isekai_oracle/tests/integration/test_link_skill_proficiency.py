"""A skill's proficiency, pushed to the game on ``refresh.skills`` (#784).

The oracle owns proficiency (D-SPLIT, D-CREDIT); the game's ledger only shows
and reads it. A refresh carries ``skills``, the complete absolute set for its
``actor``, only to a game that listed ``skill_proficiency`` on this socket's
latest hello, and in three cases:

- after a credited fire, when a skill's displayed percent moved or the skill
  left zero, riding the event's reply;
- after a ``panel_resolved`` paid with a skill, following its ack;
- on a hello, for each actor the hello names.

A game that did not list the member gets byte-identical frames, and each skill
withheld from it is logged once per socket. No test here calls a model
(D-LLM): skills are seeded rows and fired by id.

Choreography: a declared hello is answered by ``hello``, the seeded rows'
grants and the snapshot refresh, so every test that then reads "the next
frame" drains that hello first with ``reply_to``. Absence is proven by
``next_is_hello``: a hello naming no actors is answered by a ``hello`` first.
"""

from __future__ import annotations

import logging
from collections.abc import Callable, Sequence
from typing import Any

import pytest
from pydantic import JsonValue
from sqlalchemy import select
from sqlalchemy.ext.asyncio import AsyncSession
from sqlmodel import col

from isekai_oracle.api import link as link_api
from isekai_oracle.api.link_capabilities import SKILL_PROFICIENCY_SURFACE
from isekai_oracle.core.config import settings
from isekai_oracle.domain.skill_progress import use_count_from_proficiency
from isekai_oracle.invention import service as invention_service
from isekai_oracle.models.skill import GrantedSkill
from isekai_oracle.motifs.tracker import MotifCrossing
from isekai_oracle.services import link_service, skill_service
from isekai_oracle.tests.helpers.logs import capture_logs, logged_extra_fields, logged_named, logged_text
from isekai_oracle.tests.integration.support.link_frames import (
    WITHHELD,
    LinkLogs,
    ack_then_refresh,
    damage_frame,
    event_frame,
    golden_frame,
    hello_frame,
    next_is_hello,
    of_type,
    refresh_payloads,
    reply_to,
    skills_fired_frame,
    withheld,
)
from isekai_oracle.tests.integration.support.link_socket import LinkSocket
from isekai_oracle.tests.integration.support.skills import GrantSkillFactory

DECLARED = ["shape_effect", "mined_motif", "skill_proficiency"]
UNDECLARED: list[list[str] | None] = [None, ["shape_effect", "mined_motif"]]
SKILLS = "skills"
PUSH_SKIPPED = "link_skills_push_skipped"

PANEL_ACTOR = "player:1"
"""The actor golden panel fixtures 25, 33 and 34 name."""
PANEL_SKILL = "skill:answering-step"
"""The skill fixture 34 pays with, at a cost of 5.0."""
PAID_WITH_SKILL = "34_panel_paid_with_skill.json"

# Ids sort in this order, which is the order a skills list carries them in.
CROSSING_ID = "skill:a-crossing"
STEADY_ID = "skill:b-steady"


@pytest.fixture
def actor(actor_factory: Callable[[], str]) -> str:
    return actor_factory()


async def _no_enqueue(_session: AsyncSession, _crossing: MotifCrossing) -> object:
    """Stand in for the invention job runner: a dodge crossing a motif is not what these tests pin."""
    return None


@pytest.fixture(autouse=True)
def _no_invention(monkeypatch: pytest.MonkeyPatch) -> None:
    monkeypatch.setattr(invention_service, "enqueue", _no_enqueue)


async def _seed(
    grant_skill: GrantSkillFactory, actor: str, skill_id: str, proficiency: float, **extra: object
) -> None:
    """One row at ``proficiency``, its ``use_count`` on the same curve point unless ``extra`` says otherwise."""
    columns: dict[str, object] = {"use_count": use_count_from_proficiency(proficiency), **extra}
    await grant_skill(actor, id=skill_id, proficiency=proficiency, **columns)


async def _stored(session: AsyncSession, actor: str) -> list[dict[str, Any]]:
    """``actor``'s rows as the wire carries them, read past the session's identity map."""
    session.expire_all()
    result = await session.execute(
        select(GrantedSkill).where(col(GrantedSkill.actor) == actor).order_by(col(GrantedSkill.id))
    )
    return [{"id": row.id, "proficiency": row.proficiency} for row in result.scalars().all()]


async def _declared_hello(socket: LinkSocket, actor: str, *, seq: int = 1) -> list[dict[str, Any]]:
    return await reply_to(socket, hello_frame(seq, actors=[actor], capabilities=DECLARED), seq + 1)


def _skills_payloads(frames: list[dict[str, Any]]) -> list[dict[str, Any]]:
    return [payload for payload in refresh_payloads(frames) if SKILLS in payload]


def _assert_unique_ids(payloads: Sequence[dict[str, Any]]) -> None:
    for payload in payloads:
        ids = [entry["id"] for entry in payload[SKILLS]]
        assert len(ids) == len(set(ids)), payload


class TestLivePushAfterAFire:
    async def test_a_fire_that_moves_the_displayed_percent_is_pushed_after_the_ack(
        self,
        open_link: Callable[..., LinkSocket],
        session: AsyncSession,
        actor: str,
        grant_skill: GrantSkillFactory,
    ) -> None:
        await _seed(grant_skill, actor, CROSSING_ID, 49.499)
        await _seed(grant_skill, actor, STEADY_ID, 12.0)

        async with open_link() as socket:
            assert await socket.accepted()
            await _declared_hello(socket, actor)
            payload = await ack_then_refresh(socket, skills_fired_frame(3, actor, [CROSSING_ID]))
            await next_is_hello(socket, 4)

        assert set(payload) == {"floor", "actor", SKILLS}
        assert payload["actor"] == actor
        # The complete set, at the exact figures, not only the skill that moved.
        assert payload[SKILLS] == await _stored(session, actor)
        assert payload[SKILLS][0]["proficiency"] > 49.5
        _assert_unique_ids([payload])

    async def test_a_drained_skill_leaving_zero_is_pushed_at_its_tiny_figure(
        self,
        open_link: Callable[..., LinkSocket],
        session: AsyncSession,
        actor: str,
        grant_skill: GrantSkillFactory,
    ) -> None:
        """The figure a game comparing within a tolerance would drop: non-zero, and below 1e-5."""
        await _seed(grant_skill, actor, CROSSING_ID, 0.0, dormant=True)

        async with open_link() as socket:
            assert await socket.accepted()
            await _declared_hello(socket, actor)
            payload = await ack_then_refresh(socket, skills_fired_frame(3, actor, [CROSSING_ID]))

        (entry,) = payload[SKILLS]
        assert entry == (await _stored(session, actor))[0]
        assert 0.0 < entry["proficiency"] < 1e-5

    async def test_a_fire_that_neither_moves_the_percent_nor_leaves_zero_sends_no_refresh(
        self, open_link: Callable[..., LinkSocket], actor: str, grant_skill: GrantSkillFactory
    ) -> None:
        await _seed(grant_skill, actor, STEADY_ID, 1.0)

        async with open_link() as socket:
            assert await socket.accepted()
            await _declared_hello(socket, actor)
            await socket.send(skills_fired_frame(3, actor, [STEADY_ID]))
            assert (await socket.receive_json())["type"] == "ack"
            await next_is_hello(socket, 4)

        assert link_service.actor_skills_due() == []

    async def test_growth_and_skills_due_in_one_reply_share_one_refresh(
        self, open_link: Callable[..., LinkSocket], actor: str, grant_skill: GrantSkillFactory
    ) -> None:
        await _seed(grant_skill, actor, CROSSING_ID, 49.499)

        async with open_link() as socket:
            assert await socket.accepted()
            await _declared_hello(socket, actor)
            await reply_to(socket, damage_frame(3, actor, hp_pct=90.0, t_ticks=0), 4)
            frames = await reply_to(
                socket,
                skills_fired_frame(5, actor, [CROSSING_ID], ctx=damage_frame(5, actor, 40.0, 1)["payload"]["ctx"]),
                6,
            )

        (payload,) = refresh_payloads(frames)
        assert payload["actor"] == actor
        assert "vitals" in payload
        assert SKILLS in payload

    async def test_a_vitals_only_growth_refresh_reads_no_skill_rows(
        self,
        open_link: Callable[..., LinkSocket],
        actor: str,
        grant_skill: GrantSkillFactory,
        monkeypatch: pytest.MonkeyPatch,
    ) -> None:
        await _seed(grant_skill, actor, STEADY_ID, 12.0)
        calls: list[str] = []
        real = skill_service.proficiencies_for

        async def spy(session: AsyncSession, who: str) -> list[tuple[str, float]]:
            calls.append(who)
            return await real(session, who)

        monkeypatch.setattr(skill_service, "proficiencies_for", spy)

        async with open_link() as socket:
            assert await socket.accepted()
            await reply_to(socket, damage_frame(1, actor, hp_pct=90.0, t_ticks=0), 2)
            frames = await reply_to(socket, damage_frame(3, actor, hp_pct=40.0, t_ticks=1), 4)

        assert any("vitals" in payload for payload in refresh_payloads(frames))
        assert calls == []

    async def test_skills_due_for_another_sockets_actor_is_left_for_that_socket(
        self,
        open_link: Callable[..., LinkSocket],
        actor_factory: Callable[[], str],
        grant_skill: GrantSkillFactory,
    ) -> None:
        mine, theirs = actor_factory(), actor_factory()
        await _seed(grant_skill, mine, STEADY_ID, 12.0)

        async with open_link() as socket:
            assert await socket.accepted()
            await _declared_hello(socket, mine)
            link_service.mark_actor_skills_due(theirs)
            frames = await reply_to(socket, event_frame(3, mine), 4)

        assert _skills_payloads(frames) == []
        assert link_service.actor_skills_due() == [theirs]


class TestAGameThatDidNotDeclareIt:
    @pytest.mark.parametrize("capabilities", ["no-hello", *UNDECLARED], ids=["no-hello", "absent", "older-two"])
    async def test_it_gets_no_skills_key_and_no_new_frame(
        self,
        open_link: Callable[..., LinkSocket],
        actor: str,
        grant_skill: GrantSkillFactory,
        link_logs: LinkLogs,
        capabilities: list[str] | str | None,
    ) -> None:
        await _seed(grant_skill, actor, CROSSING_ID, 49.499)
        await _seed(grant_skill, actor, STEADY_ID, 12.0)

        async with open_link() as socket:
            assert await socket.accepted()
            hello: list[dict[str, Any]] = []
            if capabilities != "no-hello":
                assert not isinstance(capabilities, str)
                hello = await reply_to(socket, hello_frame(1, actors=[actor], capabilities=capabilities), 2)
            frames = await reply_to(socket, skills_fired_frame(3, actor, [CROSSING_ID]), 4)

        assert _skills_payloads([*hello, *frames]) == []
        assert refresh_payloads(hello) == []
        assert refresh_payloads(frames) == []
        lines = [line for line in withheld(link_logs.gate) if line[0] == SKILL_PROFICIENCY_SURFACE]
        assert lines == [
            (SKILL_PROFICIENCY_SURFACE, actor, CROSSING_ID),
            (SKILL_PROFICIENCY_SURFACE, actor, STEADY_ID),
        ]
        for record in logged_named(link_logs.gate, WITHHELD):
            if logged_text(record, "surface") == SKILL_PROFICIENCY_SURFACE:
                assert logged_text(record, "needs") == "skill_proficiency"


class TestTheHelloSnapshot:
    async def test_it_carries_skills_for_exactly_the_hellos_actors(
        self,
        open_link: Callable[..., LinkSocket],
        session: AsyncSession,
        actor_factory: Callable[[], str],
        grant_skill: GrantSkillFactory,
    ) -> None:
        named, other, bare = actor_factory(), actor_factory(), actor_factory()
        await _seed(grant_skill, named, STEADY_ID + "-named", 12.0)
        await _seed(grant_skill, other, STEADY_ID + "-other", 30.0)

        async with open_link() as socket:
            assert await socket.accepted()
            frames = await reply_to(socket, hello_frame(1, actors=[named, bare], capabilities=DECLARED), 2)

        (payload,) = _skills_payloads(frames)
        # The snapshot is the hello's growth refresh, which always carries a player body's slots.
        assert set(payload) == {"floor", "actor", "slots", SKILLS}
        assert payload["actor"] == named
        assert payload[SKILLS] == await _stored(session, named)
        # A body with no skill rows gets no extra frame.
        assert [refresh["actor"] for refresh in refresh_payloads(frames)] == [named]

    async def test_a_pending_mark_is_claimed_by_the_hello_and_not_sent_twice(
        self, open_link: Callable[..., LinkSocket], actor: str, grant_skill: GrantSkillFactory
    ) -> None:
        await _seed(grant_skill, actor, STEADY_ID, 12.0)
        link_service.mark_actor_skills_due(actor)

        async with open_link() as socket:
            assert await socket.accepted()
            frames = await _declared_hello(socket, actor)

        assert len(_skills_payloads(frames)) == 1
        assert link_service.actor_skills_due() == []

    async def test_a_lost_frame_is_healed_by_the_next_hello_on_a_fresh_socket(
        self,
        open_link: Callable[..., LinkSocket],
        session: AsyncSession,
        actor: str,
        grant_skill: GrantSkillFactory,
    ) -> None:
        await _seed(grant_skill, actor, CROSSING_ID, 49.499)

        async with open_link() as socket:
            assert await socket.accepted()
            await _declared_hello(socket, actor)
            await ack_then_refresh(socket, skills_fired_frame(3, actor, [CROSSING_ID]))

        # The game never applied that refresh; a fresh socket's hello carries the figure again.
        async with open_link() as socket:
            assert await socket.accepted()
            frames = await _declared_hello(socket, actor, seq=4)

        (payload,) = _skills_payloads(frames)
        assert payload[SKILLS] == await _stored(session, actor)
        assert payload[SKILLS][0]["proficiency"] > 49.5


class TestTheSacrificePush:
    async def _sacrifice(self, socket: LinkSocket, seq: int, **payload: JsonValue) -> dict[str, Any]:
        return await ack_then_refresh(socket, golden_frame(PAID_WITH_SKILL, seq, **payload))

    async def test_a_skill_payment_is_acked_then_pushed_and_a_replay_pushes_the_same_figure(
        self, open_link: Callable[..., LinkSocket], session: AsyncSession, grant_skill: GrantSkillFactory
    ) -> None:
        await grant_skill(PANEL_ACTOR, id=PANEL_SKILL, proficiency=50.0)

        async with open_link() as socket:
            assert await socket.accepted()
            await _declared_hello(socket, PANEL_ACTOR)
            first = await self._sacrifice(socket, 3)
            replayed = await self._sacrifice(socket, 3)

        assert set(first) == {"floor", "actor", SKILLS}
        assert first[SKILLS] == [{"id": PANEL_SKILL, "proficiency": 45.0}]
        assert replayed == first
        assert await _stored(session, PANEL_ACTOR) == [{"id": PANEL_SKILL, "proficiency": 45.0}]

    @pytest.mark.parametrize("fixture", ["25_panel_struggle.json", "33_panel_paid_with_hp_max.json"])
    async def test_a_payment_with_the_ceiling_pushes_nothing(
        self, open_link: Callable[..., LinkSocket], grant_skill: GrantSkillFactory, fixture: str
    ) -> None:
        await grant_skill(PANEL_ACTOR, id=PANEL_SKILL, proficiency=50.0)

        async with open_link() as socket:
            assert await socket.accepted()
            await _declared_hello(socket, PANEL_ACTOR)
            await socket.send(golden_frame(fixture, 3))
            assert (await socket.receive_json())["type"] == "ack"
            await next_is_hello(socket, 4)

    async def test_the_drained_row_clamps_at_zero_and_a_fire_then_pushes_it_leaving_zero(
        self, open_link: Callable[..., LinkSocket], session: AsyncSession, grant_skill: GrantSkillFactory
    ) -> None:
        await grant_skill(PANEL_ACTOR, id=PANEL_SKILL, proficiency=3.0, use_count=use_count_from_proficiency(3.0))

        async with open_link() as socket:
            assert await socket.accepted()
            await _declared_hello(socket, PANEL_ACTOR)
            drained = await self._sacrifice(socket, 3)
            refired = await ack_then_refresh(socket, skills_fired_frame(4, PANEL_ACTOR, [PANEL_SKILL]))

        assert drained[SKILLS] == [{"id": PANEL_SKILL, "proficiency": 0.0}]
        (entry,) = refired[SKILLS]
        assert entry == (await _stored(session, PANEL_ACTOR))[0]
        assert 0.0 < entry["proficiency"] < 1e-5

    async def test_a_second_distinct_payment_against_a_drained_row_costs_nothing_and_pushes_zero_again(
        self, open_link: Callable[..., LinkSocket], session: AsyncSession, grant_skill: GrantSkillFactory
    ) -> None:
        """The game's accepted one-round-trip window (#784 decision 20): the oracle's clamp makes it free."""
        await grant_skill(PANEL_ACTOR, id=PANEL_SKILL, proficiency=5.0)

        async with open_link() as socket:
            assert await socket.accepted()
            await _declared_hello(socket, PANEL_ACTOR)
            first = await self._sacrifice(socket, 3)
            second = await self._sacrifice(socket, 4)

        assert first[SKILLS] == [{"id": PANEL_SKILL, "proficiency": 0.0}]
        assert second[SKILLS] == [{"id": PANEL_SKILL, "proficiency": 0.0}]
        assert await _stored(session, PANEL_ACTOR) == [{"id": PANEL_SKILL, "proficiency": 0.0}]

    async def test_a_failed_push_is_swallowed_logged_and_re_marked(
        self,
        open_link: Callable[..., LinkSocket],
        session: AsyncSession,
        grant_skill: GrantSkillFactory,
        monkeypatch: pytest.MonkeyPatch,
    ) -> None:
        await grant_skill(PANEL_ACTOR, id=PANEL_SKILL, proficiency=50.0)

        async def broken(_session: AsyncSession, _actor: str) -> list[tuple[str, float]]:
            msg = "read failed"
            raise RuntimeError(msg)

        with capture_logs(logging.getLogger(link_api.__name__), logging.WARNING) as records:
            async with open_link() as socket:
                assert await socket.accepted()
                await _declared_hello(socket, PANEL_ACTOR)
                monkeypatch.setattr(skill_service, "proficiencies_for", broken)
                await socket.send(golden_frame(PAID_WITH_SKILL, 3))
                assert (await socket.receive_json())["type"] == "ack"
                assert link_service.actor_skills_due() == [PANEL_ACTOR]
                # The socket stays open, and nothing was sent after the ack.
                await next_is_hello(socket, 4)

        (skipped,) = logged_named(records, PUSH_SKIPPED)
        assert logged_extra_fields(skipped) == {"world", "actor", "skill_id"}
        assert logged_text(skipped, "world") == settings.world_id
        assert logged_text(skipped, "actor") == PANEL_ACTOR
        assert logged_text(skipped, "skill_id") == PANEL_SKILL
        assert await _stored(session, PANEL_ACTOR) == [{"id": PANEL_SKILL, "proficiency": 45.0}]

    async def test_a_skipped_push_is_retried_by_the_next_reply(
        self, open_link: Callable[..., LinkSocket], grant_skill: GrantSkillFactory, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        await grant_skill(PANEL_ACTOR, id=PANEL_SKILL, proficiency=50.0)

        async def broken(_session: AsyncSession, _actor: str) -> list[tuple[str, float]]:
            msg = "read failed"
            raise RuntimeError(msg)

        async with open_link() as socket:
            assert await socket.accepted()
            await _declared_hello(socket, PANEL_ACTOR)
            monkeypatch.setattr(skill_service, "proficiencies_for", broken)
            await socket.send(golden_frame(PAID_WITH_SKILL, 3))
            assert (await socket.receive_json())["type"] == "ack"
            monkeypatch.undo()
            frames = await reply_to(socket, event_frame(4, PANEL_ACTOR), 5)

        assert frames[0]["type"] == "ack"
        (payload,) = _skills_payloads(frames)
        assert payload[SKILLS] == [{"id": PANEL_SKILL, "proficiency": 45.0}]
        assert link_service.actor_skills_due() == []

    async def test_the_push_is_scoped_to_the_sockets_declared_actors(
        self,
        open_link: Callable[..., LinkSocket],
        session: AsyncSession,
        actor: str,
        grant_skill: GrantSkillFactory,
        link_logs: LinkLogs,
    ) -> None:
        await grant_skill(PANEL_ACTOR, id=PANEL_SKILL, proficiency=50.0)

        with capture_logs(logging.getLogger(link_api.__name__), logging.WARNING) as records:
            async with open_link() as socket:
                assert await socket.accepted()
                await _declared_hello(socket, actor)
                await socket.send(golden_frame(PAID_WITH_SKILL, 3))
                assert (await socket.receive_json())["type"] == "ack"
                await next_is_hello(socket, 4)

        assert await _stored(session, PANEL_ACTOR) == [{"id": PANEL_SKILL, "proficiency": 45.0}]
        assert link_service.actor_skills_due() == []
        assert logged_named(link_logs.gate, WITHHELD) == []
        assert logged_named(records, PUSH_SKIPPED) == []

    async def test_an_undeclared_game_gets_only_the_ack(
        self, open_link: Callable[..., LinkSocket], grant_skill: GrantSkillFactory
    ) -> None:
        """The existing panel tests' frames, unchanged: no hello, so nothing follows the ack."""
        await grant_skill(PANEL_ACTOR, id=PANEL_SKILL, proficiency=50.0)

        async with open_link() as socket:
            assert await socket.accepted()
            frames = await reply_to(socket, golden_frame(PAID_WITH_SKILL, 1), 2)

        assert [frame["type"] for frame in frames] == ["ack"]
        assert of_type(frames, "refresh") == []
