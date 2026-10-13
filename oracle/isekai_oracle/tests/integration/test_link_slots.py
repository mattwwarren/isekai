"""A body's slots on the link (RFC 0011 (proposed) A2, #546).

The game learns what a death kept from one ``refresh`` that follows every
player death's ack, replays included, carrying the actor and ``slots``. A
refused purchase is visible to it only as ``held`` not rising (#567 reconciles
on that), so no ``kept_skills`` field and no new frame type exist for it.
Outside a death, ``slots`` rides every growth refresh, and a hello sends it
alone only for a body whose slots are not the default. A bravest's kill
follows its ack with the killer's slots too, because the unlock lands on that
frame (#633); the bravest itself has no body and gets no refresh. A bravest
talked down follows its ack with the speaker's slots in the same way (#650).

Absence is proven with a follow-up frame whose reply is the very next frame:
a ``hello`` is always answered with a ``hello``, so a refresh queued ahead of it
would be read first.
"""

from __future__ import annotations

from collections.abc import Callable
from datetime import UTC, datetime
from typing import Any

import pytest
from pydantic import JsonValue
from sqlalchemy.ext.asyncio import AsyncSession, async_sessionmaker

from isekai_oracle.contract.common import SocialBreakState
from isekai_oracle.core.config import settings
from isekai_oracle.domain.skill_progress import SLOT_MAX, slot_price
from isekai_oracle.floors.service import generate_floor, seed_for_world
from isekai_oracle.services import credit_service, taunt_service
from isekai_oracle.tests.helpers.contract_fixtures import (
    DEATH_TO_REFRESH_SCENARIOS,
    death_to_refresh_scenario,
    link_message_fixture,
    payload_of,
)
from isekai_oracle.tests.integration.conftest import (
    BESTED,
    BRAVEST_ACTOR,
    OPEN,
    GrantSkillFactory,
    LinkSocket,
    _held,
    _seed_actor_progress,
    _seed_vitals,
    body_rows,
    bravest_besting_frame,
    damage_frame,
    floor_with_bravest,
    hello_frame,
    refresh_payloads,
    seed_body,
    slot_purchase_rows,
)

PLAYER = "player:1"
"""The actor every golden death fixture (37, 38, 53) names."""

KEEPS_ONE = "37_death_keeps_a_skill.json"
KEEPS_NOTHING = "38_death_keeps_nothing.json"
KEEPS_TWO_AND_BUYS = "53_death_keeps_two_with_bought_slot.json"


def _death(fixture: str, *, seq: int | None = None, **payload: JsonValue) -> dict[str, Any]:
    """A golden death frame with its payload edited by keyword, so no new frame builder is needed."""
    frame = link_message_fixture("valid", fixture)
    frame["payload"] = {**payload_of(frame), **payload}
    if seq is not None:
        frame["seq"] = seq
    return frame


def _slots(held: int, *, unlocked: bool) -> dict[str, Any]:
    return {"held": held, "unlocked": unlocked, "next_price": slot_price(held) if held < SLOT_MAX else 0.0}


async def _grant_fixture_skills(grant_skill: GrantSkillFactory, *, discard: float) -> None:
    """The two skills fixture 53 names, plus one pruned skill worth ``discard``."""
    await grant_skill(PLAYER, id="skill:answering-step", proficiency=37.5)
    await grant_skill(PLAYER, id="skill:let-go", proficiency=12.0)
    await grant_skill(PLAYER, id="skill:discarded", proficiency=discard)


async def _ack_then_refresh(socket: LinkSocket, frame: dict[str, Any]) -> dict[str, Any]:
    await socket.send(frame)
    assert (await socket.receive_json())["type"] == "ack"
    refresh = await socket.receive_json()
    assert refresh["type"] == "refresh"
    payload: dict[str, Any] = refresh["payload"]
    return payload


async def _next_is_hello(socket: LinkSocket, seq: int) -> None:
    """Nothing was queued: a hello's reply is the next frame read."""
    await socket.send(hello_frame(seq))
    assert (await socket.receive_json())["type"] == "hello"


class TestAfterAPlayerDeath:
    async def test_the_ack_comes_first_then_a_refresh_naming_the_actor(
        self, open_link: Callable[..., LinkSocket]
    ) -> None:
        async with open_link() as socket:
            assert await socket.accepted()
            payload = await _ack_then_refresh(socket, _death(KEEPS_NOTHING))

        assert payload["actor"] == PLAYER

    async def test_keeping_nothing_shows_a_fresh_body(
        self, open_link: Callable[..., LinkSocket], session_maker: async_sessionmaker[AsyncSession]
    ) -> None:
        async with open_link() as socket:
            assert await socket.accepted()
            payload = await _ack_then_refresh(socket, _death(KEEPS_NOTHING))

        assert payload["slots"] == _slots(1, unlocked=False)
        assert [row.ordinal for row in await body_rows(session_maker, PLAYER)] == [0, 1]

    async def test_the_refresh_names_the_deepest_floor_and_carries_no_growth(
        self, open_link: Callable[..., LinkSocket], session: AsyncSession
    ) -> None:
        """``floor=None``: the death floor would make the game re-fetch a floor it is not on."""
        async with open_link() as socket:
            assert await socket.accepted()
            payload = await _ack_then_refresh(socket, _death(KEEPS_ONE))

        assert payload["floor"] == await credit_service.get_last_seen_floor(session, PLAYER)
        assert payload["floor"] != _death(KEEPS_ONE)["payload"]["floor"]
        assert "vitals" not in payload
        assert "verbs" not in payload
        assert "attributes" not in payload

    async def test_a_bought_slot_shows_the_new_count_and_the_body_row_agrees(
        self,
        open_link: Callable[..., LinkSocket],
        session: AsyncSession,
        session_maker: async_sessionmaker[AsyncSession],
        grant_skill: GrantSkillFactory,
    ) -> None:
        """AC5: ``held``, ``unlocked`` and ``next_price`` are the body row's, read after the purchase."""
        await _grant_fixture_skills(grant_skill, discard=slot_price(1))
        await seed_body(session, PLAYER, stamps=BESTED)

        async with open_link() as socket:
            assert await socket.accepted()
            payload = await _ack_then_refresh(socket, _death(KEEPS_TWO_AND_BUYS))

        [row] = await body_rows(session_maker, PLAYER)
        assert row.slots == 2
        assert payload["slots"] == {"held": row.slots, "unlocked": True, "next_price": float(slot_price(row.slots))}

    async def test_a_refused_purchase_shows_held_unchanged(
        self, open_link: Callable[..., LinkSocket], session: AsyncSession, grant_skill: GrantSkillFactory
    ) -> None:
        """The #567 signal: the game sent two ids and ``bought_slot``; ``held`` staying at one is the refusal."""
        await _grant_fixture_skills(grant_skill, discard=slot_price(1))
        await seed_body(session, PLAYER)

        async with open_link() as socket:
            assert await socket.accepted()
            payload = await _ack_then_refresh(socket, _death(KEEPS_TWO_AND_BUYS))

        assert payload["slots"] == _slots(1, unlocked=False)

    async def test_a_replayed_death_on_a_new_connection_is_refreshed_again_and_buys_once(
        self,
        open_link: Callable[..., LinkSocket],
        session: AsyncSession,
        session_maker: async_sessionmaker[AsyncSession],
        grant_skill: GrantSkillFactory,
    ) -> None:
        await _grant_fixture_skills(grant_skill, discard=slot_price(1))
        await seed_body(session, PLAYER, stamps=BESTED)
        frame = _death(KEEPS_TWO_AND_BUYS)

        async with open_link() as socket:
            assert await socket.accepted()
            first = await _ack_then_refresh(socket, frame)
        async with open_link() as socket:
            assert await socket.accepted()
            second = await _ack_then_refresh(socket, frame)

        assert first["slots"] == second["slots"] == _slots(2, unlocked=True)
        assert [row.slots for row in await body_rows(session_maker, PLAYER)] == [2]
        assert len(await slot_purchase_rows(session_maker, PLAYER)) == 1


class TestGoldenDeathToRefresh:
    """The death-to-refresh pair (#587) through the real link: the refresh the oracle sends and the rows it keeps.

    Each scenario is its own test, so each gets the autouse truncate. The game
    suite ``test_slot_refusal_golden.gd`` delivers the same ``refresh`` and
    asserts it forgets exactly what this keeps no longer.
    """

    @pytest.mark.parametrize("name", DEATH_TO_REFRESH_SCENARIOS)
    async def test_the_refresh_and_the_kept_rows_are_the_scenarios(
        self,
        name: str,
        open_link: Callable[..., LinkSocket],
        session: AsyncSession,
        session_maker: async_sessionmaker[AsyncSession],
        grant_skill: GrantSkillFactory,
    ) -> None:
        scenario = death_to_refresh_scenario(name)
        actor = scenario.actor
        for skill_id, proficiency in scenario.skills.items():
            await grant_skill(actor, id=skill_id, proficiency=proficiency)
        await seed_body(session, actor, slots=scenario.slots, stamps=BESTED if scenario.unlocked else OPEN)
        await _seed_actor_progress(
            session, actor, updated_at=datetime.now(UTC), last_seen_floor=scenario.last_seen_floor
        )
        before = await _held(session_maker, actor)

        async with open_link() as socket:
            assert await socket.accepted()
            payload = await _ack_then_refresh(socket, scenario.death)

        expected = payload_of(scenario.refresh)
        assert payload == expected, scenario.why(f"the oracle refreshed with {payload}")
        after = await _held(session_maker, actor)
        assert after == {skill: before[skill] for skill in scenario.kept}, scenario.why(f"the oracle kept {after}")
        [row] = await body_rows(session_maker, actor)
        slots = expected["slots"]
        assert isinstance(slots, dict)
        assert row.slots == slots["held"], scenario.why(f"the body row holds {row.slots}")


class TestNoRefreshForOtherDeaths:
    async def test_an_npc_death_is_acked_and_nothing_follows(
        self, open_link: Callable[..., LinkSocket], session: AsyncSession
    ) -> None:
        floor = await generate_floor(session, settings.world_id, 2, seed_for_world(settings.world_id))
        npc = f"npc:{floor.personas[0].id}"

        async with open_link() as socket:
            assert await socket.accepted()
            await socket.send(_death(KEEPS_TWO_AND_BUYS, actor=npc))
            assert (await socket.receive_json())["type"] == "ack"
            await _next_is_hello(socket, 29)


@pytest.mark.usefixtures("parked_invention_jobs")
class TestAfterABravestKill:
    """The bravest has no body, so its death refreshes no one of its own; its killer's unlock is the news (#633).

    The Chorus reward job is parked, so no grant frame lands between the
    frames each test counts.
    """

    async def test_the_killers_unlocked_slots_follow_the_ack(
        self, open_link: Callable[..., LinkSocket], session: AsyncSession
    ) -> None:
        await floor_with_bravest(session, settings.world_id)

        async with open_link() as socket:
            assert await socket.accepted()
            payload = await _ack_then_refresh(
                socket, _death(KEEPS_NOTHING, actor=BRAVEST_ACTOR, floor=5, killer=PLAYER)
            )

        assert payload["actor"] == PLAYER
        assert payload["actor"] != BRAVEST_ACTOR
        assert payload["slots"] == _slots(1, unlocked=True)
        assert payload["floor"] == await credit_service.get_last_seen_floor(session, PLAYER)
        assert "vitals" not in payload
        assert "verbs" not in payload
        assert "attributes" not in payload

    async def test_the_refresh_agrees_with_the_committed_body_row(
        self,
        open_link: Callable[..., LinkSocket],
        session: AsyncSession,
        session_maker: async_sessionmaker[AsyncSession],
    ) -> None:
        await floor_with_bravest(session, settings.world_id)

        async with open_link() as socket:
            assert await socket.accepted()
            payload = await _ack_then_refresh(
                socket, _death(KEEPS_NOTHING, actor=BRAVEST_ACTOR, floor=5, killer=PLAYER)
            )

        rows = [
            (row.ordinal, row.slots, row.bested_bravest_at is not None)
            for row in await body_rows(session_maker, PLAYER)
        ]
        assert rows == [(0, 1, True)]
        assert payload["slots"] == _slots(1, unlocked=True)

    async def test_a_replayed_kill_is_refreshed_again_with_the_same_slots(
        self, open_link: Callable[..., LinkSocket], session: AsyncSession
    ) -> None:
        """The refresh is an absolute value, so a resend after a dropped socket is safe."""
        await floor_with_bravest(session, settings.world_id)
        frame = _death(KEEPS_NOTHING, actor=BRAVEST_ACTOR, floor=5, killer=PLAYER)

        async with open_link() as socket:
            assert await socket.accepted()
            first = await _ack_then_refresh(socket, frame)
        async with open_link() as socket:
            assert await socket.accepted()
            second = await _ack_then_refresh(socket, frame)

        assert first["slots"] == second["slots"] == _slots(1, unlocked=True)

    async def test_a_kill_with_no_bravest_in_the_floor_document_sends_nothing(
        self,
        open_link: Callable[..., LinkSocket],
        session_maker: async_sessionmaker[AsyncSession],
    ) -> None:
        async with open_link() as socket:
            assert await socket.accepted()
            await socket.send(_death(KEEPS_NOTHING, actor=BRAVEST_ACTOR, floor=5, killer=PLAYER))
            assert (await socket.receive_json())["type"] == "ack"
            await _next_is_hello(socket, 29)

        assert all(row.bested_bravest_at is None for row in await body_rows(session_maker, PLAYER))

    async def test_a_non_player_killer_sends_nothing(
        self, open_link: Callable[..., LinkSocket], session: AsyncSession
    ) -> None:
        """Vitals are seeded, so only the ``has_body`` gate on the killer keeps its growth from being sent."""
        killer = "enemy:rival"
        await _seed_vitals(session, killer, proficiency=40.0)

        async with open_link() as socket:
            assert await socket.accepted()
            await socket.send(_death(KEEPS_NOTHING, actor=BRAVEST_ACTOR, floor=5, killer=killer))
            assert (await socket.receive_json())["type"] == "ack"
            await _next_is_hello(socket, 29)


@pytest.mark.usefixtures("parked_invention_jobs")
class TestAfterABravestTalkedDown:
    """A bravest talked down unlocks its speaker's slots on that very frame, so the news follows the ack (#650).

    The taught job is parked so no grant frame lands between the frames each
    test counts, and the taunt job is parked for the same reason: a finished
    taunt would push a refresh of its own.
    """

    @pytest.fixture(autouse=True)
    def parked_taunt_jobs(self, monkeypatch: pytest.MonkeyPatch) -> None:
        """Leave every taunt job the besting schedules ``queued``: a finished job would push its own refresh."""
        monkeypatch.setattr(taunt_service, "_schedule", lambda *_args, **_kwargs: None)

    @pytest.mark.parametrize("state", [SocialBreakState.YIELD, SocialBreakState.FOLLOW])
    async def test_the_speakers_unlocked_slots_follow_the_ack(
        self, open_link: Callable[..., LinkSocket], session: AsyncSession, actor: str, state: SocialBreakState
    ) -> None:
        await floor_with_bravest(session, settings.world_id)

        async with open_link() as socket:
            assert await socket.accepted()
            payload = await _ack_then_refresh(socket, bravest_besting_frame(1, actor, state))

        assert payload["actor"] == actor
        assert payload["actor"] != BRAVEST_ACTOR
        assert payload["slots"] == _slots(1, unlocked=True)
        assert payload["floor"] == await credit_service.get_last_seen_floor(session, actor)
        assert "vitals" not in payload
        assert "verbs" in payload

    async def test_the_refresh_agrees_with_the_committed_body_row(
        self,
        open_link: Callable[..., LinkSocket],
        session: AsyncSession,
        session_maker: async_sessionmaker[AsyncSession],
        actor: str,
    ) -> None:
        await floor_with_bravest(session, settings.world_id)

        async with open_link() as socket:
            assert await socket.accepted()
            payload = await _ack_then_refresh(socket, bravest_besting_frame(1, actor, SocialBreakState.YIELD))

        rows = [
            (row.ordinal, row.slots, row.bested_bravest_at is not None)
            for row in await body_rows(session_maker, actor)
        ]
        assert rows == [(0, 1, True)]
        assert payload["slots"] == _slots(1, unlocked=True)

    async def test_a_replayed_besting_is_refreshed_again_with_the_same_slots(
        self, open_link: Callable[..., LinkSocket], session: AsyncSession, actor: str
    ) -> None:
        """The refresh is an absolute value, so a resend after a dropped socket is safe."""
        await floor_with_bravest(session, settings.world_id)
        frame = bravest_besting_frame(1, actor, SocialBreakState.YIELD)

        async with open_link() as socket:
            assert await socket.accepted()
            first = await _ack_then_refresh(socket, frame)
        async with open_link() as socket:
            assert await socket.accepted()
            second = await _ack_then_refresh(socket, frame)

        assert first["slots"] == second["slots"] == _slots(1, unlocked=True)

    async def test_a_speaker_already_owed_growth_gets_one_refresh_not_two(
        self, open_link: Callable[..., LinkSocket], session: AsyncSession, actor: str
    ) -> None:
        """The besting's hp drop puts the speaker in the due-set, so the drain already carries its slots."""
        await floor_with_bravest(session, settings.world_id)

        async with open_link() as socket:
            assert await socket.accepted()
            await socket.send(damage_frame(1, actor, hp_pct=100.0, t_ticks=0))
            assert (await socket.receive_json())["type"] == "ack"
            payload = await _ack_then_refresh(
                socket, bravest_besting_frame(2, actor, SocialBreakState.YIELD, hp_pct=60.0, t_ticks=1000)
            )
            await _next_is_hello(socket, 3)

        assert "vitals" in payload
        assert payload["slots"] == _slots(1, unlocked=True)

    async def test_a_besting_with_no_bravest_in_the_floor_document_sends_nothing(
        self,
        open_link: Callable[..., LinkSocket],
        session_maker: async_sessionmaker[AsyncSession],
        actor: str,
    ) -> None:
        async with open_link() as socket:
            assert await socket.accepted()
            await socket.send(bravest_besting_frame(1, actor, SocialBreakState.YIELD))
            assert (await socket.receive_json())["type"] == "ack"
            await _next_is_hello(socket, 2)

        assert all(row.bested_bravest_at is None for row in await body_rows(session_maker, actor))

    async def test_a_non_player_speaker_sends_nothing(
        self, open_link: Callable[..., LinkSocket], session: AsyncSession
    ) -> None:
        """A non-player never reads as unlocked, so only the peek gate keeps its verbs row from being sent."""
        await floor_with_bravest(session, settings.world_id)

        async with open_link() as socket:
            assert await socket.accepted()
            await socket.send(bravest_besting_frame(1, "enemy:rival", SocialBreakState.YIELD))
            assert (await socket.receive_json())["type"] == "ack"
            await _next_is_hello(socket, 2)

    async def test_a_bravest_that_fled_sends_nothing(
        self, open_link: Callable[..., LinkSocket], session: AsyncSession, actor: str
    ) -> None:
        """The body is already unlocked, so only the shape gate on the besting itself holds the refresh back."""
        await seed_body(session, actor, stamps=BESTED)

        async with open_link() as socket:
            assert await socket.accepted()
            await socket.send(bravest_besting_frame(1, actor, SocialBreakState.FLEE))
            assert (await socket.receive_json())["type"] == "ack"
            await _next_is_hello(socket, 2)

    async def test_a_later_floors_bravest_sends_nothing(
        self, open_link: Callable[..., LinkSocket], session: AsyncSession, actor: str
    ) -> None:
        """The body is already unlocked, so only the floor gate holds the refresh back: no unlock lands past 5."""
        await seed_body(session, actor, stamps=BESTED)

        async with open_link() as socket:
            assert await socket.accepted()
            await socket.send(bravest_besting_frame(1, actor, SocialBreakState.YIELD, floor=15))
            assert (await socket.receive_json())["type"] == "ack"
            await _next_is_hello(socket, 2)


class TestSlotsOutsideADeath:
    async def test_a_growth_refresh_carries_the_default_slots(
        self, open_link: Callable[..., LinkSocket], actor: str
    ) -> None:
        async with open_link() as socket:
            assert await socket.accepted()
            await socket.send(damage_frame(1, actor, hp_pct=100.0, t_ticks=0))
            assert (await socket.receive_json())["type"] == "ack"
            await socket.send(damage_frame(2, actor, hp_pct=60.0, t_ticks=1000))
            assert (await socket.receive_json())["type"] == "ack"
            refresh = await socket.receive_json()

        assert refresh["type"] == "refresh"
        assert refresh["payload"]["actor"] == actor
        assert "vitals" in refresh["payload"]
        assert refresh["payload"]["slots"] == _slots(1, unlocked=False)

    async def test_a_body_at_the_most_slots_has_no_next_price(
        self, open_link: Callable[..., LinkSocket], session: AsyncSession, actor: str
    ) -> None:
        await seed_body(session, actor, slots=SLOT_MAX, stamps=BESTED)

        async with open_link() as socket:
            assert await socket.accepted()
            await socket.send(hello_frame(1, actors=[actor]))
            frames = [await socket.receive_json(), await socket.receive_json()]

        assert frames[0]["type"] == "hello"
        [payload] = refresh_payloads(frames)
        assert payload["slots"] == {"held": SLOT_MAX, "unlocked": True, "next_price": 0.0}


class TestHelloGating:
    async def test_an_ungrown_default_body_gets_only_the_hello(
        self, open_link: Callable[..., LinkSocket], session: AsyncSession, actor: str
    ) -> None:
        await seed_body(session, actor)

        async with open_link() as socket:
            assert await socket.accepted()
            await socket.send(hello_frame(1, actors=[actor]))
            assert (await socket.receive_json())["type"] == "hello"
            await _next_is_hello(socket, 2)

    @pytest.mark.parametrize(
        ("slots", "bested"),
        [pytest.param(2, False, id="held-above-one"), pytest.param(1, True, id="unlocked")],
    )
    async def test_an_ungrown_body_with_non_default_slots_gets_them_on_reconnect(
        self,
        open_link: Callable[..., LinkSocket],
        session: AsyncSession,
        actor: str,
        slots: int,
        bested: bool,
    ) -> None:
        """The reconnect reads the body row, so slots bought before a dropped socket are not lost with it."""
        await seed_body(session, actor, slots=slots, stamps=BESTED if bested else OPEN)

        async with open_link() as socket:
            assert await socket.accepted()
            await socket.send(hello_frame(1, actors=[actor]))
            frames = [await socket.receive_json(), await socket.receive_json()]

        assert frames[0]["type"] == "hello"
        [payload] = refresh_payloads(frames)
        assert payload["actor"] == actor
        assert payload["slots"] == _slots(slots, unlocked=bested)
        assert "vitals" not in payload

    async def test_an_ungrown_non_player_gets_only_the_hello(self, open_link: Callable[..., LinkSocket]) -> None:
        async with open_link() as socket:
            assert await socket.accepted()
            await socket.send(hello_frame(1, actors=["npc:persona:x:0"]))
            assert (await socket.receive_json())["type"] == "hello"
            await _next_is_hello(socket, 2)

    async def test_a_non_player_never_carries_slots(
        self, open_link: Callable[..., LinkSocket], session: AsyncSession
    ) -> None:
        npc = "npc:persona:x:0"
        await _seed_vitals(session, npc, proficiency=40.0)

        async with open_link() as socket:
            assert await socket.accepted()
            await socket.send(hello_frame(1, actors=[npc]))
            frames = [await socket.receive_json(), await socket.receive_json()]

        [payload] = refresh_payloads(frames)
        assert payload["actor"] == npc
        assert "slots" not in payload


@pytest.fixture
def actor(actor_factory: Callable[[], str]) -> str:
    return actor_factory()
