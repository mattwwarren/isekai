"""Capability advertisement on the link ``hello``, and the gate it puts on shape grants and offers (#739).

RFC 0012 proposal. Each side lists what it can read: a game that can read a
``grant`` or ``offer`` whose skill carries a ``shape`` advertises
``shape_effect``, and the oracle advertises ``world_shaped``. The oracle puts
``capabilities`` in its reply ``hello`` only when the game's own ``hello``
carried the field, so an older game gets the hello it always got.

A shape-bearing grant or offer candidate is withheld from a socket whose game
did not declare ``shape_effect``. A withheld grant is never recorded as
dispatched, so it stays owed and is re-evaluated on every later send; a
withheld candidate is dropped from its offer, and an offer left with none goes
out exhausted. Nothing here closes the socket.

Driven over ASGI like ``test_link_api.py``; nothing here calls a model (D-LLM).
"""

from __future__ import annotations

import logging
from collections.abc import Callable, Iterator
from typing import Any

import pytest
from pydantic import JsonValue
from sqlalchemy.ext.asyncio import AsyncSession

from isekai_oracle.api import link_capabilities
from isekai_oracle.api.link import MALFORMED_FRAME_CLOSE_CODE
from isekai_oracle.contract.common import Verb
from isekai_oracle.contract.link_message import LINK_MESSAGE_ADAPTER, HelloMessage, OfferMessage
from isekai_oracle.contract.skill import Skill
from isekai_oracle.core.config import settings
from isekai_oracle.services import link_service, offer_service
from isekai_oracle.tests.helpers.contract_fixtures import link_message_fixture, world_shaped_frame
from isekai_oracle.tests.helpers.effects import make_shape, make_simple, make_skill
from isekai_oracle.tests.helpers.events import make_event
from isekai_oracle.tests.helpers.logs import capture_logs, logged_named, logged_text
from isekai_oracle.tests.integration.conftest import GrantSkillFactory, LinkSocket, hello_frame

SHAPE_EFFECT = "shape_effect"
WORLD_SHAPED = "world_shaped"
WITHHELD = "link_capability_withheld"
DISPATCHED = "link_grant_dispatched"
# Grant rows are resent in id order, so the plain one sorts ahead of the shape one.
PLAIN_ID = "skill:a-plain"
SHAPE_ID = "skill:b-shape"
OFFER_ID = "offer:capabilities-1"


@pytest.fixture
def actor(actor_factory: Callable[[], str]) -> str:
    return actor_factory()


def _event_frame(seq: int, actor: str) -> dict[str, Any]:
    event = make_event(actor=actor, verb=Verb.INTIMIDATE, t_ticks=0)
    return {"type": "event", "seq": seq, "payload": event.model_dump(mode="json", by_alias=True)}


async def _reply_to(socket: LinkSocket, frame: dict[str, Any], barrier_seq: int) -> list[dict[str, Any]]:
    """Every frame the oracle sent answering ``frame``, ended by a ``world_shaped`` barrier's own ack.

    The oracle dispatches one frame at a time and only acks a ``world_shaped``,
    so the frames ahead of the barrier's ack are the whole reply: no timeout is
    waited out to prove nothing more came. ``barrier_seq`` must be the highest
    seq this socket has sent, since the ack carries the cumulative watermark.
    """
    await socket.send(frame)
    barrier: dict[str, JsonValue] = world_shaped_frame()
    barrier["seq"] = barrier_seq
    await socket.send(barrier)
    frames: list[dict[str, Any]] = []
    while True:
        received = await socket.receive_json()
        if received["type"] == "ack" and received["payload"]["seq"] == barrier_seq:
            return frames
        frames.append(received)


def _of_type(frames: list[dict[str, Any]], frame_type: str) -> list[dict[str, Any]]:
    return [frame for frame in frames if frame["type"] == frame_type]


def _granted_ids(frames: list[dict[str, Any]]) -> list[str]:
    return [frame["payload"]["skill"]["id"] for frame in _of_type(frames, "grant")]


async def _grant_plain_and_shape(grant_skill: GrantSkillFactory, actor: str) -> None:
    await grant_skill(actor, id=PLAIN_ID, motif_id="crowd_intimidate")
    await grant_skill(actor, id=SHAPE_ID, motif_id="crowd_intimidate", effects=[make_shape()])


def _withheld(records: list[logging.LogRecord]) -> list[tuple[str, str, str]]:
    return [
        (logged_text(record, "surface"), logged_text(record, "actor"), logged_text(record, "skill_id"))
        for record in logged_named(records, WITHHELD)
    ]


def _dispatched_ids(records: list[logging.LogRecord]) -> list[str]:
    return [logged_text(record, "skill_id") for record in logged_named(records, DISPATCHED)]


async def _undispatched_ids(session: AsyncSession, actor: str) -> list[str]:
    return [skill.id for _, skill in await link_service.undispatched_grants(session, [actor])]


class _Logs:
    """The withheld and dispatched lines one test emitted, from the two loggers that write them."""

    def __init__(self) -> None:
        self.gate: list[logging.LogRecord] = []
        self.dispatch: list[logging.LogRecord] = []


@pytest.fixture
def logs() -> Iterator[_Logs]:
    captured = _Logs()
    with (
        capture_logs(logging.getLogger(link_capabilities.__name__), logging.INFO) as gate,
        capture_logs(logging.getLogger(link_service.__name__), logging.INFO) as dispatch,
    ):
        captured.gate = gate
        captured.dispatch = dispatch
        yield captured


class TestHelloCapabilities:
    """The handshake: the oracle advertises only to a game that advertised."""

    async def test_a_hello_advertising_capabilities_is_answered_with_the_oracles(
        self, open_link: Callable[..., LinkSocket]
    ) -> None:
        async with open_link() as socket:
            assert await socket.accepted()
            frames = await _reply_to(socket, hello_frame(1, capabilities=[SHAPE_EFFECT]), 2)

        hello = _of_type(frames, "hello")[0]
        assert hello["payload"]["capabilities"] == [WORLD_SHAPED]
        message = LINK_MESSAGE_ADAPTER.validate_python(hello)
        assert isinstance(message, HelloMessage)
        assert message.payload.capabilities == [WORLD_SHAPED]

    async def test_a_hello_without_the_field_is_answered_without_it(
        self, open_link: Callable[..., LinkSocket]
    ) -> None:
        async with open_link() as socket:
            assert await socket.accepted()
            frames = await _reply_to(socket, hello_frame(1), 2)

        hello = _of_type(frames, "hello")[0]
        assert "capabilities" not in hello["payload"]
        assert set(hello["payload"]) == {"world", "last_ack", "account"}

    async def test_a_later_hello_without_the_field_withdraws_the_oracles(
        self, open_link: Callable[..., LinkSocket]
    ) -> None:
        async with open_link() as socket:
            assert await socket.accepted()
            first = await _reply_to(socket, hello_frame(1, capabilities=[SHAPE_EFFECT]), 2)
            second = await _reply_to(socket, hello_frame(3), 4)

        assert _of_type(first, "hello")[0]["payload"]["capabilities"] == [WORLD_SHAPED]
        assert "capabilities" not in _of_type(second, "hello")[0]["payload"]

    async def test_a_null_capabilities_closes_the_socket(self, open_link: Callable[..., LinkSocket]) -> None:
        async with open_link() as socket:
            assert await socket.accepted()
            await socket.send(link_message_fixture("invalid", "98_hello_capabilities_null.json"))
            closed = await socket.receive()

        assert closed["type"] == "websocket.close"
        assert closed["code"] == MALFORMED_FRAME_CLOSE_CODE

    @pytest.mark.parametrize("capabilities", [None, [SHAPE_EFFECT], [WORLD_SHAPED]], ids=["absent", "game", "both"])
    async def test_a_world_shaped_frame_is_acked_whatever_the_game_advertised(
        self, open_link: Callable[..., LinkSocket], capabilities: list[str] | None
    ) -> None:
        async with open_link() as socket:
            assert await socket.accepted()
            await _reply_to(socket, hello_frame(1, capabilities=capabilities), 2)
            frame: dict[str, JsonValue] = world_shaped_frame()
            frame["seq"] = 3
            await socket.send(frame)
            reply = await socket.receive_json()

        assert reply == {"type": "ack", "seq": reply["seq"], "payload": {"seq": 3}}


class TestShapeGrants:
    """A grant whose skill carries a shape reaches only a game that declared ``shape_effect``."""

    async def test_the_hello_resend_withholds_the_shape_grant_and_sends_the_plain_one(
        self,
        open_link: Callable[..., LinkSocket],
        session: AsyncSession,
        actor: str,
        grant_skill: GrantSkillFactory,
        logs: _Logs,
    ) -> None:
        await _grant_plain_and_shape(grant_skill, actor)

        async with open_link() as socket:
            assert await socket.accepted()
            frames = await _reply_to(socket, hello_frame(1, actors=[actor]), 2)

        assert [frame["type"] for frame in frames][:2] == ["hello", "grant"]
        assert _granted_ids(frames) == [PLAIN_ID]
        assert _dispatched_ids(logs.dispatch) == [PLAIN_ID]
        assert _withheld(logs.gate) == [("grant", actor, SHAPE_ID)]
        # Never recorded as dispatched, so it is still owed, not pending an ack.
        assert await _undispatched_ids(session, actor) == [SHAPE_ID]

    async def test_the_event_reply_withholds_the_shape_grant(
        self,
        open_link: Callable[..., LinkSocket],
        session: AsyncSession,
        actor: str,
        grant_skill: GrantSkillFactory,
        logs: _Logs,
    ) -> None:
        await _grant_plain_and_shape(grant_skill, actor)

        async with open_link() as socket:
            assert await socket.accepted()
            frames = await _reply_to(socket, _event_frame(1, actor), 2)

        assert frames[0]["type"] == "ack"
        assert _granted_ids(frames) == [PLAIN_ID]
        assert _dispatched_ids(logs.dispatch) == [PLAIN_ID]
        assert _withheld(logs.gate) == [("grant", actor, SHAPE_ID)]
        assert await _undispatched_ids(session, actor) == [SHAPE_ID]

    @pytest.mark.usefixtures("shape_effects_on")
    async def test_the_hello_resend_withholds_the_shape_grant_with_the_flag_on(
        self,
        open_link: Callable[..., LinkSocket],
        session: AsyncSession,
        actor: str,
        grant_skill: GrantSkillFactory,
        logs: _Logs,
    ) -> None:
        """RFC 0012 A7: the producer flag offers shapes to the model; the link gate still decides delivery."""
        await _grant_plain_and_shape(grant_skill, actor)

        async with open_link() as socket:
            assert await socket.accepted()
            frames = await _reply_to(socket, hello_frame(1, actors=[actor]), 2)

        assert [frame["type"] for frame in frames][:2] == ["hello", "grant"]
        assert _granted_ids(frames) == [PLAIN_ID]
        assert _dispatched_ids(logs.dispatch) == [PLAIN_ID]
        assert _withheld(logs.gate) == [("grant", actor, SHAPE_ID)]
        assert await _undispatched_ids(session, actor) == [SHAPE_ID]

    @pytest.mark.usefixtures("shape_effects_on")
    async def test_the_event_reply_withholds_the_shape_grant_with_the_flag_on(
        self,
        open_link: Callable[..., LinkSocket],
        session: AsyncSession,
        actor: str,
        grant_skill: GrantSkillFactory,
        logs: _Logs,
    ) -> None:
        await _grant_plain_and_shape(grant_skill, actor)

        async with open_link() as socket:
            assert await socket.accepted()
            frames = await _reply_to(socket, _event_frame(1, actor), 2)

        assert frames[0]["type"] == "ack"
        assert _granted_ids(frames) == [PLAIN_ID]
        assert _dispatched_ids(logs.dispatch) == [PLAIN_ID]
        assert _withheld(logs.gate) == [("grant", actor, SHAPE_ID)]
        assert await _undispatched_ids(session, actor) == [SHAPE_ID]

    @pytest.mark.parametrize("flag", [False, True])
    def test_skill_needs_does_not_read_the_shape_setting(self, monkeypatch: pytest.MonkeyPatch, flag: bool) -> None:
        monkeypatch.setattr(settings, "shape_effects", flag)

        assert link_capabilities.skill_needs(make_skill([make_shape()])) == SHAPE_EFFECT
        assert link_capabilities.skill_needs(make_skill([make_simple()])) is None

    @pytest.fixture
    def pick_grants_plain_and_shape(
        self, actor: str, grant_skill: GrantSkillFactory, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        """Make ``resolve_offer_choice`` commit both grants, as a real pick commits its own, with no model."""

        async def resolve(*_args: object, **_kwargs: object) -> None:
            await _grant_plain_and_shape(grant_skill, actor)

        monkeypatch.setattr(offer_service, "resolve_offer_choice", resolve)

    @pytest.mark.usefixtures("pick_grants_plain_and_shape")
    async def test_the_offer_choice_reply_withholds_the_shape_grant(
        self,
        open_link: Callable[..., LinkSocket],
        session: AsyncSession,
        actor: str,
        logs: _Logs,
    ) -> None:
        choice = {"type": "offer_choice", "seq": 3, "payload": {"offer_id": OFFER_ID, "skill_id": SHAPE_ID}}

        async with open_link() as socket:
            assert await socket.accepted()
            await _reply_to(socket, hello_frame(1, actors=[actor]), 2)
            frames = await _reply_to(socket, choice, 4)

        assert frames[0]["type"] == "ack"
        assert _granted_ids(frames) == [PLAIN_ID]
        assert _dispatched_ids(logs.dispatch) == [PLAIN_ID]
        assert _withheld(logs.gate) == [("grant", actor, SHAPE_ID)]
        assert await _undispatched_ids(session, actor) == [SHAPE_ID]

    async def test_a_withheld_grant_does_not_wedge_the_ack_or_the_resend(
        self,
        open_link: Callable[..., LinkSocket],
        session: AsyncSession,
        actor: str,
        grant_skill: GrantSkillFactory,
        logs: _Logs,
    ) -> None:
        await _grant_plain_and_shape(grant_skill, actor)

        async with open_link() as socket:
            assert await socket.accepted()
            first = await _reply_to(socket, hello_frame(1, actors=[actor]), 2)
            plain = _of_type(first, "grant")[0]
            await socket.send({"type": "ack", "seq": 3, "payload": {"seq": plain["seq"]}})
            again = await _reply_to(socket, hello_frame(4, actors=[actor]), 5)

        assert _granted_ids(first) == [PLAIN_ID]
        # The ack covered the plain grant, so the later hello resends nothing, and still not the shape.
        assert _granted_ids(again) == []
        assert _dispatched_ids(logs.dispatch) == [PLAIN_ID]
        assert _withheld(logs.gate) == [("grant", actor, SHAPE_ID)]
        assert [skill.id for _, skill in await link_service.undelivered_grants(session, [actor])] == [SHAPE_ID]

    async def test_a_game_that_declares_shape_effect_gets_the_shape_grant(
        self,
        open_link: Callable[..., LinkSocket],
        actor: str,
        grant_skill: GrantSkillFactory,
        logs: _Logs,
    ) -> None:
        await _grant_plain_and_shape(grant_skill, actor)

        async with open_link() as socket:
            assert await socket.accepted()
            frames = await _reply_to(socket, hello_frame(1, actors=[actor], capabilities=[SHAPE_EFFECT]), 2)

        assert _granted_ids(frames) == [PLAIN_ID, SHAPE_ID]
        assert _dispatched_ids(logs.dispatch) == [PLAIN_ID, SHAPE_ID]
        assert _withheld(logs.gate) == []
        grant = LINK_MESSAGE_ADAPTER.validate_python(_of_type(frames, "grant")[1])
        assert grant.type == "grant"

    async def test_the_gate_is_per_socket_and_re_evaluates_a_withheld_grant(
        self,
        open_link: Callable[..., LinkSocket],
        actor: str,
        grant_skill: GrantSkillFactory,
        logs: _Logs,
    ) -> None:
        await _grant_plain_and_shape(grant_skill, actor)

        async with open_link() as older, open_link() as newer:
            assert await older.accepted()
            assert await newer.accepted()
            withheld = await _reply_to(older, hello_frame(1, actors=[actor]), 2)
            delivered = await _reply_to(newer, hello_frame(1, actors=[actor], capabilities=[SHAPE_EFFECT]), 2)
            # The older socket still withholds it, even with the newer one's dispatch pending.
            still_withheld = await _reply_to(older, hello_frame(3, actors=[actor]), 4)

        assert _granted_ids(withheld) == [PLAIN_ID]
        assert _granted_ids(delivered) == [PLAIN_ID, SHAPE_ID]
        assert _granted_ids(still_withheld) == [PLAIN_ID]
        # Logged once for the older socket, however many times it withheld the grant.
        assert _withheld(logs.gate) == [("grant", actor, SHAPE_ID)]


class TestShapeOfferCandidates:
    """A candidate whose skill carries a shape is dropped from the offer of a game that cannot read it."""

    PLAIN_A = "skill:offer-plain-a"
    PLAIN_B = "skill:offer-plain-b"
    SHAPE = "skill:offer-shape"

    def _mixed(self) -> list[Skill]:
        return [
            make_skill([make_simple()], id=self.PLAIN_A),
            make_skill([make_shape()], id=self.SHAPE),
            make_skill([make_simple()], id=self.PLAIN_B),
        ]

    @staticmethod
    async def _offer(
        open_link: Callable[..., LinkSocket], actor: str, capabilities: list[str] | None
    ) -> dict[str, Any]:
        async with open_link() as socket:
            assert await socket.accepted()
            frames = await _reply_to(socket, hello_frame(1, actors=[actor], capabilities=capabilities), 2)
        offers = _of_type(frames, "offer")
        assert len(offers) == 1, frames
        message = LINK_MESSAGE_ADAPTER.validate_python(offers[0])
        assert isinstance(message, OfferMessage)
        return offers[0]

    async def test_a_shape_candidate_is_dropped_and_the_rest_arrive(
        self, open_link: Callable[..., LinkSocket], actor: str, logs: _Logs
    ) -> None:
        link_service.mark_offer_ready(OFFER_ID, self._mixed(), actor=actor, exhausted=False)

        offer = await self._offer(open_link, actor, None)

        assert offer["payload"]["offer_id"] == OFFER_ID
        assert [candidate["id"] for candidate in offer["payload"]["candidates"]] == [self.PLAIN_A, self.PLAIN_B]
        assert offer["payload"]["exhausted"] is False
        assert _withheld(logs.gate) == [("offer", actor, self.SHAPE)]

    async def test_an_offer_of_only_shape_candidates_arrives_exhausted(
        self, open_link: Callable[..., LinkSocket], actor: str, logs: _Logs
    ) -> None:
        only_shape = [make_skill([make_shape()], id=self.SHAPE)]
        link_service.mark_offer_ready(OFFER_ID, only_shape, actor=actor, exhausted=False)

        offer = await self._offer(open_link, actor, None)

        assert offer["payload"]["candidates"] == []
        assert offer["payload"]["exhausted"] is True
        assert _withheld(logs.gate) == [("offer", actor, self.SHAPE)]

    @pytest.mark.usefixtures("shape_effects_on")
    async def test_a_shape_candidate_is_dropped_with_the_flag_on(
        self, open_link: Callable[..., LinkSocket], actor: str, logs: _Logs
    ) -> None:
        link_service.mark_offer_ready(OFFER_ID, self._mixed(), actor=actor, exhausted=False)

        offer = await self._offer(open_link, actor, None)

        assert [candidate["id"] for candidate in offer["payload"]["candidates"]] == [self.PLAIN_A, self.PLAIN_B]
        assert offer["payload"]["exhausted"] is False
        assert _withheld(logs.gate) == [("offer", actor, self.SHAPE)]

    @pytest.mark.usefixtures("shape_effects_on")
    async def test_an_offer_of_only_shape_candidates_arrives_exhausted_with_the_flag_on(
        self, open_link: Callable[..., LinkSocket], actor: str, logs: _Logs
    ) -> None:
        only_shape = [make_skill([make_shape()], id=self.SHAPE)]
        link_service.mark_offer_ready(OFFER_ID, only_shape, actor=actor, exhausted=False)

        offer = await self._offer(open_link, actor, None)

        assert offer["payload"]["candidates"] == []
        assert offer["payload"]["exhausted"] is True
        assert _withheld(logs.gate) == [("offer", actor, self.SHAPE)]

    async def test_a_game_that_declares_shape_effect_gets_every_candidate(
        self, open_link: Callable[..., LinkSocket], actor: str, logs: _Logs
    ) -> None:
        link_service.mark_offer_ready(OFFER_ID, self._mixed(), actor=actor, exhausted=False)

        offer = await self._offer(open_link, actor, [SHAPE_EFFECT])

        assert [candidate["id"] for candidate in offer["payload"]["candidates"]] == [
            self.PLAIN_A,
            self.SHAPE,
            self.PLAIN_B,
        ]
        assert offer["payload"]["exhausted"] is False
        assert _withheld(logs.gate) == []
