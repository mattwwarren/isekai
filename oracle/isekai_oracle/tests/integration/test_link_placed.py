"""The placed layer over the real link (RFC 0017 A3, proposal D-PLACED).

Acceptance bullet 2: a ``placement`` frame is applied, acked and answered
with an absolute ``refresh`` whose ``attributes`` are the use-derived value
on the neutral scale plus the placed points, and whose ``placed`` is the
layer alone. A refusal acks and then pushes the unchanged layer, or nothing
when there is no layer, which a follow-up ``hello`` proves: a hello is always
answered with a hello, so a refresh queued ahead of it would be read first.
"""

from __future__ import annotations

from collections.abc import Callable
from typing import Any

import pytest
from sqlalchemy.ext.asyncio import AsyncSession, async_sessionmaker

from isekai_oracle.api import link
from isekai_oracle.contract.common import ATTRIBUTES, Verb
from isekai_oracle.contract.floor import ATTRIBUTE_SCALE_MAX
from isekai_oracle.contract.link_placed import PLACED_CEILING
from isekai_oracle.domain.placed import POINTS_PER_LEVEL_UP
from isekai_oracle.models.vital_credit import VitalKind
from isekai_oracle.services import body_service, credit_service, placed_service
from isekai_oracle.services.body_service import BodyState
from isekai_oracle.tests.helpers.logs import capture_logs, logged_events, logged_named, logged_text
from isekai_oracle.tests.integration.support.bodies import body_rows
from isekai_oracle.tests.integration.support.credit import _seed_verb, _seed_vitals
from isekai_oracle.tests.integration.support.link_frames import (
    ack_then_refresh,
    golden_frame,
    hello_frame,
    next_is_hello,
    refresh_payloads,
)
from isekai_oracle.tests.integration.support.link_socket import LinkSocket
from isekai_oracle.tests.integration.support.placed import LayerSeed, placed_rows, points_of, seed_layer

PLACEMENT = "170_placement.json"
PLACEMENT_WITH_EPOCH = "195_placement_with_epoch.json"

ActorFactory = Callable[[], str]


def _placement_frame(seq: int, actor: str, attribute: str, points: int, ordinal: int = 1) -> dict[str, Any]:
    return golden_frame(PLACEMENT, seq, actor=actor, attribute=attribute, points=points, level_up_ordinal=ordinal)


def _layer(**points: int) -> dict[str, int]:
    return {**dict.fromkeys(ATTRIBUTES, 0), **points}


async def _seed_use_credit(session: AsyncSession, actor: str) -> None:
    """Verb and vital rows, so every attribute has a use-derived part to sum onto."""
    await _seed_verb(session, actor, Verb.STRIKE, use_count=40.0)
    await _seed_verb(session, actor, Verb.DODGE, use_count=20.0)
    await _seed_vitals(session, actor, 30.0, kinds=[VitalKind.VITALITY, VitalKind.LUCK])


async def _ack_then_nothing(socket: LinkSocket, frame: dict[str, Any]) -> None:
    await socket.send(frame)
    assert (await socket.receive_json())["type"] == "ack"
    await next_is_hello(socket, frame["seq"] + 1)


class TestAnAppliedPlacement:
    async def test_the_refresh_sums_placed_onto_the_use_derived_attribute(
        self, open_link: Callable[..., LinkSocket], session: AsyncSession, actor_factory: ActorFactory
    ) -> None:
        actor = actor_factory()
        await _seed_use_credit(session, actor)
        use_derived = await credit_service.get_attribute_profile(session, actor)

        async with open_link() as socket:
            assert await socket.accepted()
            payload = await ack_then_refresh(socket, _placement_frame(1, actor, "con", POINTS_PER_LEVEL_UP))

        placed = _layer(con=POINTS_PER_LEVEL_UP)
        assert payload["actor"] == actor
        assert payload["placed"] == placed
        assert set(payload["attributes"]) == set(ATTRIBUTES)
        for attribute in ATTRIBUTES:
            expected = min(ATTRIBUTE_SCALE_MAX, use_derived[attribute] + placed[attribute])
            assert payload["attributes"][attribute] == pytest.approx(expected), attribute

    async def test_a_placed_only_body_still_reports_attributes_and_placed(
        self, open_link: Callable[..., LinkSocket], session: AsyncSession, actor_factory: ActorFactory
    ) -> None:
        actor = actor_factory()
        neutral = await credit_service.get_attribute_profile(session, actor)

        async with open_link() as socket:
            assert await socket.accepted()
            payload = await ack_then_refresh(socket, _placement_frame(1, actor, "wis", 2))

        assert payload["placed"] == _layer(wis=2)
        assert payload["attributes"]["wis"] == pytest.approx(neutral["wis"] + 2)
        assert payload["attributes"]["dex"] == pytest.approx(neutral["dex"])

    async def test_the_invention_prompts_view_carries_the_same_sum(
        self, open_link: Callable[..., LinkSocket], session: AsyncSession, actor_factory: ActorFactory
    ) -> None:
        actor = actor_factory()
        await _seed_use_credit(session, actor)

        async with open_link() as socket:
            assert await socket.accepted()
            payload = await ack_then_refresh(socket, _placement_frame(1, actor, "str", POINTS_PER_LEVEL_UP))

        profile = await credit_service.get_attribute_profile(session, actor)
        assert profile == pytest.approx(payload["attributes"])

    async def test_no_unexpected_frame_warning_for_placement(
        self, open_link: Callable[..., LinkSocket], actor_factory: ActorFactory
    ) -> None:
        with capture_logs(link.LOGGER) as records:
            async with open_link() as socket:
                assert await socket.accepted()
                await ack_then_refresh(socket, _placement_frame(1, actor_factory(), "dex", 1))

        assert "link_unexpected_frame" not in logged_events(records)


class TestAPlacementWithAnEpoch:
    """R5: the optional game-process epoch rides the frame; the socket accepts it and keys the replay on it."""

    async def test_a_stamped_placement_applies_and_its_identical_resend_is_a_duplicate(
        self,
        open_link: Callable[..., LinkSocket],
        session_maker: async_sessionmaker[AsyncSession],
        actor_factory: ActorFactory,
    ) -> None:
        actor = actor_factory()
        frame = golden_frame(PLACEMENT_WITH_EPOCH, 1, actor=actor, attribute="dex", points=1, level_up_ordinal=1)
        assert frame["payload"]["epoch"] == "epoch:abc123"

        async with open_link() as socket:
            assert await socket.accepted()
            payload = await ack_then_refresh(socket, frame)
        assert payload["placed"] == _layer(dex=1)

        async with open_link() as socket:
            assert await socket.accepted()
            resent = await ack_then_refresh(socket, frame)

        assert resent["placed"] == _layer(dex=1)
        assert points_of(await placed_rows(session_maker, actor)) == _layer(dex=1)


class TestARefusedPlacement:
    async def test_over_the_ceiling_acks_and_pushes_the_unchanged_layer(
        self,
        open_link: Callable[..., LinkSocket],
        session: AsyncSession,
        session_maker: async_sessionmaker[AsyncSession],
        actor_factory: ActorFactory,
    ) -> None:
        actor = actor_factory()
        await seed_layer(session, actor, LayerSeed(points={"dex": PLACED_CEILING - 1}))

        with capture_logs(placed_service.LOGGER) as records:
            async with open_link() as socket:
                assert await socket.accepted()
                payload = await ack_then_refresh(socket, _placement_frame(1, actor, "dex", 2, 5))

        assert payload["placed"] == _layer(dex=PLACED_CEILING - 1)
        [refused] = logged_named(records, placed_service.PLACEMENT_REFUSED)
        assert logged_text(refused, "reason") == "over_ceiling"
        assert points_of(await placed_rows(session_maker, actor)) == _layer(dex=PLACED_CEILING - 1)

    async def test_past_the_unspent_points_acks_and_pushes_the_unchanged_layer(
        self,
        open_link: Callable[..., LinkSocket],
        session: AsyncSession,
        session_maker: async_sessionmaker[AsyncSession],
        actor_factory: ActorFactory,
    ) -> None:
        actor = actor_factory()
        await seed_layer(
            session,
            actor,
            LayerSeed(points={"dex": POINTS_PER_LEVEL_UP}, life_spent={"dex": POINTS_PER_LEVEL_UP}, life_ordinal=1),
        )

        with capture_logs(placed_service.LOGGER) as records:
            async with open_link() as socket:
                assert await socket.accepted()
                payload = await ack_then_refresh(socket, _placement_frame(1, actor, "str", 1, 1))

        assert payload["placed"] == _layer(dex=POINTS_PER_LEVEL_UP)
        [refused] = logged_named(records, placed_service.PLACEMENT_REFUSED)
        assert logged_text(refused, "reason") == "past_unspent"
        assert points_of(await placed_rows(session_maker, actor))["str"] == 0

    async def test_a_refusal_with_no_layer_acks_and_sends_nothing(
        self,
        open_link: Callable[..., LinkSocket],
        session_maker: async_sessionmaker[AsyncSession],
        actor_factory: ActorFactory,
    ) -> None:
        actor = actor_factory()

        with capture_logs(placed_service.LOGGER) as records:
            async with open_link() as socket:
                assert await socket.accepted()
                await _ack_then_nothing(socket, _placement_frame(1, actor, "dex", PLACED_CEILING, 1))

        assert len(logged_named(records, placed_service.PLACEMENT_REFUSED)) == 1
        assert await placed_rows(session_maker, actor) == []

    async def test_a_body_moved_refusal_acks_and_sends_nothing_for_the_fresh_body(
        self,
        open_link: Callable[..., LinkSocket],
        session_maker: async_sessionmaker[AsyncSession],
        actor_factory: ActorFactory,
        monkeypatch: pytest.MonkeyPatch,
    ) -> None:
        actor = actor_factory()
        real_current_body = body_service.current_body

        async def read_then_die(own: AsyncSession, who: str) -> BodyState:
            state = await real_current_body(own, who)
            async with session_maker() as death:
                await body_service.end_current_body(death, who)
                await death.commit()
            return state

        monkeypatch.setattr(body_service, "current_body", read_then_die)

        with capture_logs(placed_service.LOGGER) as records:
            async with open_link() as socket:
                assert await socket.accepted()
                await _ack_then_nothing(socket, _placement_frame(1, actor, "dex", 1, 1))

        [refused] = logged_named(records, placed_service.PLACEMENT_REFUSED)
        assert logged_text(refused, "reason") == "body_moved"
        assert await placed_rows(session_maker, actor) == []
        assert [row.ordinal for row in await body_rows(session_maker, actor)] == [0, 1]


class TestTheDurableResend:
    async def test_a_hello_naming_the_body_resends_attributes_and_placed(
        self, open_link: Callable[..., LinkSocket], session: AsyncSession, actor_factory: ActorFactory
    ) -> None:
        actor = actor_factory()
        await seed_layer(session, actor, LayerSeed(points={"cha": 4}))

        async with open_link() as socket:
            assert await socket.accepted()
            await socket.send(hello_frame(1, actors=[actor]))
            frames = [await socket.receive_json(), await socket.receive_json()]

        assert frames[0]["type"] == "hello"
        [payload] = refresh_payloads(frames)
        assert payload["placed"] == _layer(cha=4)
        assert "attributes" in payload

    async def test_a_body_with_no_layer_carries_no_placed_and_unchanged_attributes(
        self, open_link: Callable[..., LinkSocket], session: AsyncSession, actor_factory: ActorFactory
    ) -> None:
        actor = actor_factory()
        await _seed_use_credit(session, actor)
        profile = await credit_service.get_attribute_profile(session, actor)

        async with open_link() as socket:
            assert await socket.accepted()
            await socket.send(hello_frame(1, actors=[actor]))
            frames = [await socket.receive_json(), await socket.receive_json()]

        [payload] = refresh_payloads(frames)
        assert "placed" not in payload
        assert payload["attributes"] == pytest.approx(profile)
