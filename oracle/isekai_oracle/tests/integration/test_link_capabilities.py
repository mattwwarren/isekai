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
The frame builders, the reply reader and the log readers live in
``tests/integration/support/``, shared with ``test_link_grant_motif.py``, and
an owed grant is an ``OwedGrant`` (#781), read by name rather than unpacked.
"""

from __future__ import annotations

from collections.abc import Callable
from typing import Any
from unittest.mock import create_autospec

import pytest
from fastapi import WebSocket
from pydantic import JsonValue
from sqlalchemy.ext.asyncio import AsyncSession

from isekai_oracle.api import link_capabilities
from isekai_oracle.api.link import MALFORMED_FRAME_CLOSE_CODE
from isekai_oracle.api.link_connection import LinkConnection
from isekai_oracle.contract.link_capability import Capability
from isekai_oracle.contract.link_message import LINK_MESSAGE_ADAPTER, HelloMessage, OfferMessage
from isekai_oracle.contract.link_offer import OfferCandidate
from isekai_oracle.contract.skill import Skill
from isekai_oracle.core.config import settings
from isekai_oracle.services import link_service, offer_service
from isekai_oracle.tests.helpers.contract_fixtures import link_message_fixture, world_shaped_frame
from isekai_oracle.tests.helpers.effects import make_shape, make_simple, make_skill
from isekai_oracle.tests.helpers.logs import logged_text
from isekai_oracle.tests.integration.support.link_frames import (
    LinkLogs,
    dispatched_ids,
    event_frame,
    granted_ids,
    hello_frame,
    of_type,
    proficiency_withheld,
    reply_to,
    withheld,
)
from isekai_oracle.tests.integration.support.link_socket import LinkSocket
from isekai_oracle.tests.integration.support.skills import GrantSkillFactory

SHAPE_EFFECT = "shape_effect"
WORLD_SHAPED = "world_shaped"
OFFER_ENTRIES = "offer_entries"
OFFER_UPGRADE = "offer_upgrade"
# Grant rows are resent in id order, so the plain one sorts ahead of the shape one.
PLAIN_ID = "skill:a-plain"
SHAPE_ID = "skill:b-shape"
OFFER_ID = "offer:capabilities-1"


async def _grant_plain_and_shape(grant_skill: GrantSkillFactory, actor: str) -> None:
    await grant_skill(actor, id=PLAIN_ID, motif_id="crowd_intimidate")
    await grant_skill(actor, id=SHAPE_ID, motif_id="crowd_intimidate", effects=[make_shape()])


async def _undispatched_ids(session: AsyncSession, actor: str) -> list[str]:
    # Each owed grant is an `OwedGrant` (#781), read by name rather than unpacked as a pair.
    return [grant.skill.id for grant in await link_service.undispatched_grants(session, [actor])]


class TestHelloCapabilities:
    """The handshake: the oracle advertises only to a game that advertised."""

    async def test_a_hello_advertising_capabilities_is_answered_with_the_oracles(
        self, open_link: Callable[..., LinkSocket]
    ) -> None:
        async with open_link() as socket:
            assert await socket.accepted()
            frames = await reply_to(socket, hello_frame(1, capabilities=[SHAPE_EFFECT]), 2)

        hello = of_type(frames, "hello")[0]
        assert hello["payload"]["capabilities"] == [WORLD_SHAPED]
        message = LINK_MESSAGE_ADAPTER.validate_python(hello)
        assert isinstance(message, HelloMessage)
        assert message.payload.capabilities == [WORLD_SHAPED]

    async def test_a_hello_without_the_field_is_answered_without_it(
        self, open_link: Callable[..., LinkSocket]
    ) -> None:
        async with open_link() as socket:
            assert await socket.accepted()
            frames = await reply_to(socket, hello_frame(1), 2)

        hello = of_type(frames, "hello")[0]
        assert "capabilities" not in hello["payload"]
        assert set(hello["payload"]) == {"world", "last_ack", "account"}

    async def test_a_later_hello_without_the_field_withdraws_the_oracles(
        self, open_link: Callable[..., LinkSocket]
    ) -> None:
        async with open_link() as socket:
            assert await socket.accepted()
            first = await reply_to(socket, hello_frame(1, capabilities=[SHAPE_EFFECT]), 2)
            second = await reply_to(socket, hello_frame(3), 4)

        assert of_type(first, "hello")[0]["payload"]["capabilities"] == [WORLD_SHAPED]
        assert "capabilities" not in of_type(second, "hello")[0]["payload"]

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
            await reply_to(socket, hello_frame(1, capabilities=capabilities), 2)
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
        link_logs: LinkLogs,
    ) -> None:
        await _grant_plain_and_shape(grant_skill, actor)

        async with open_link() as socket:
            assert await socket.accepted()
            frames = await reply_to(socket, hello_frame(1, actors=[actor]), 2)

        assert [frame["type"] for frame in frames][:2] == ["hello", "grant"]
        assert granted_ids(frames) == [PLAIN_ID]
        assert dispatched_ids(link_logs.dispatch) == [PLAIN_ID]
        assert withheld(link_logs.gate) == [
            ("grant", actor, SHAPE_ID),
            *proficiency_withheld(actor, PLAIN_ID, SHAPE_ID),
        ]
        # Never recorded as dispatched, so it is still owed, not pending an ack.
        assert await _undispatched_ids(session, actor) == [SHAPE_ID]

    async def test_the_event_reply_withholds_the_shape_grant(
        self,
        open_link: Callable[..., LinkSocket],
        session: AsyncSession,
        actor: str,
        grant_skill: GrantSkillFactory,
        link_logs: LinkLogs,
    ) -> None:
        await _grant_plain_and_shape(grant_skill, actor)

        async with open_link() as socket:
            assert await socket.accepted()
            frames = await reply_to(socket, event_frame(1, actor), 2)

        assert frames[0]["type"] == "ack"
        assert granted_ids(frames) == [PLAIN_ID]
        assert dispatched_ids(link_logs.dispatch) == [PLAIN_ID]
        assert withheld(link_logs.gate) == [("grant", actor, SHAPE_ID)]
        assert await _undispatched_ids(session, actor) == [SHAPE_ID]

    @pytest.mark.usefixtures("shape_effects_on")
    async def test_the_hello_resend_withholds_the_shape_grant_with_the_flag_on(
        self,
        open_link: Callable[..., LinkSocket],
        session: AsyncSession,
        actor: str,
        grant_skill: GrantSkillFactory,
        link_logs: LinkLogs,
    ) -> None:
        """RFC 0012 A7: the producer flag offers shapes to the model; the link gate still decides delivery."""
        await _grant_plain_and_shape(grant_skill, actor)

        async with open_link() as socket:
            assert await socket.accepted()
            frames = await reply_to(socket, hello_frame(1, actors=[actor]), 2)

        assert [frame["type"] for frame in frames][:2] == ["hello", "grant"]
        assert granted_ids(frames) == [PLAIN_ID]
        assert dispatched_ids(link_logs.dispatch) == [PLAIN_ID]
        assert withheld(link_logs.gate) == [
            ("grant", actor, SHAPE_ID),
            *proficiency_withheld(actor, PLAIN_ID, SHAPE_ID),
        ]
        assert await _undispatched_ids(session, actor) == [SHAPE_ID]

    @pytest.mark.usefixtures("shape_effects_on")
    async def test_the_event_reply_withholds_the_shape_grant_with_the_flag_on(
        self,
        open_link: Callable[..., LinkSocket],
        session: AsyncSession,
        actor: str,
        grant_skill: GrantSkillFactory,
        link_logs: LinkLogs,
    ) -> None:
        await _grant_plain_and_shape(grant_skill, actor)

        async with open_link() as socket:
            assert await socket.accepted()
            frames = await reply_to(socket, event_frame(1, actor), 2)

        assert frames[0]["type"] == "ack"
        assert granted_ids(frames) == [PLAIN_ID]
        assert dispatched_ids(link_logs.dispatch) == [PLAIN_ID]
        assert withheld(link_logs.gate) == [("grant", actor, SHAPE_ID)]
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
        link_logs: LinkLogs,
    ) -> None:
        choice = {"type": "offer_choice", "seq": 3, "payload": {"offer_id": OFFER_ID, "skill_id": SHAPE_ID}}

        async with open_link() as socket:
            assert await socket.accepted()
            await reply_to(socket, hello_frame(1, actors=[actor]), 2)
            frames = await reply_to(socket, choice, 4)

        assert frames[0]["type"] == "ack"
        assert granted_ids(frames) == [PLAIN_ID]
        assert dispatched_ids(link_logs.dispatch) == [PLAIN_ID]
        assert withheld(link_logs.gate) == [("grant", actor, SHAPE_ID)]
        assert await _undispatched_ids(session, actor) == [SHAPE_ID]

    async def test_a_withheld_grant_does_not_wedge_the_ack_or_the_resend(
        self,
        open_link: Callable[..., LinkSocket],
        session: AsyncSession,
        actor: str,
        grant_skill: GrantSkillFactory,
        link_logs: LinkLogs,
    ) -> None:
        await _grant_plain_and_shape(grant_skill, actor)

        async with open_link() as socket:
            assert await socket.accepted()
            first = await reply_to(socket, hello_frame(1, actors=[actor]), 2)
            plain = of_type(first, "grant")[0]
            await socket.send({"type": "ack", "seq": 3, "payload": {"seq": plain["seq"]}})
            again = await reply_to(socket, hello_frame(4, actors=[actor]), 5)

        assert granted_ids(first) == [PLAIN_ID]
        # The ack covered the plain grant, so the later hello resends nothing, and still not the shape.
        assert granted_ids(again) == []
        assert dispatched_ids(link_logs.dispatch) == [PLAIN_ID]
        assert withheld(link_logs.gate) == [
            ("grant", actor, SHAPE_ID),
            *proficiency_withheld(actor, PLAIN_ID, SHAPE_ID),
        ]
        assert [grant.skill.id for grant in await link_service.undelivered_grants(session, [actor])] == [SHAPE_ID]

    async def test_a_game_that_declares_shape_effect_gets_the_shape_grant(
        self,
        open_link: Callable[..., LinkSocket],
        actor: str,
        grant_skill: GrantSkillFactory,
        link_logs: LinkLogs,
    ) -> None:
        await _grant_plain_and_shape(grant_skill, actor)

        async with open_link() as socket:
            assert await socket.accepted()
            frames = await reply_to(socket, hello_frame(1, actors=[actor], capabilities=[SHAPE_EFFECT]), 2)

        assert granted_ids(frames) == [PLAIN_ID, SHAPE_ID]
        assert dispatched_ids(link_logs.dispatch) == [PLAIN_ID, SHAPE_ID]
        assert withheld(link_logs.gate) == proficiency_withheld(actor, PLAIN_ID, SHAPE_ID)
        grant = LINK_MESSAGE_ADAPTER.validate_python(of_type(frames, "grant")[1])
        assert grant.type == "grant"

    async def test_the_gate_is_per_socket_and_re_evaluates_a_withheld_grant(
        self,
        open_link: Callable[..., LinkSocket],
        actor: str,
        grant_skill: GrantSkillFactory,
        link_logs: LinkLogs,
    ) -> None:
        await _grant_plain_and_shape(grant_skill, actor)

        async with open_link() as older, open_link() as newer:
            assert await older.accepted()
            assert await newer.accepted()
            first_withheld = await reply_to(older, hello_frame(1, actors=[actor]), 2)
            delivered = await reply_to(newer, hello_frame(1, actors=[actor], capabilities=[SHAPE_EFFECT]), 2)
            # The older socket still withholds it, even with the newer one's dispatch pending.
            still_withheld = await reply_to(older, hello_frame(3, actors=[actor]), 4)

        assert granted_ids(first_withheld) == [PLAIN_ID]
        assert granted_ids(delivered) == [PLAIN_ID, SHAPE_ID]
        assert granted_ids(still_withheld) == [PLAIN_ID]
        # The grant is logged once for the older socket, however many times it withheld it. Neither socket
        # declared skill_proficiency, so each hello snapshot withholds both skills, logged once per socket.
        assert withheld(link_logs.gate) == [
            ("grant", actor, SHAPE_ID),
            *proficiency_withheld(actor, PLAIN_ID, SHAPE_ID),
            *proficiency_withheld(actor, PLAIN_ID, SHAPE_ID),
        ]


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
            frames = await reply_to(socket, hello_frame(1, actors=[actor], capabilities=capabilities), 2)
        offers = of_type(frames, "offer")
        assert len(offers) == 1, frames
        message = LINK_MESSAGE_ADAPTER.validate_python(offers[0])
        assert isinstance(message, OfferMessage)
        return offers[0]

    async def test_a_shape_candidate_is_dropped_and_the_rest_arrive(
        self, open_link: Callable[..., LinkSocket], actor: str, link_logs: LinkLogs
    ) -> None:
        link_service.mark_offer_ready(OFFER_ID, self._mixed(), actor=actor, exhausted=False)

        offer = await self._offer(open_link, actor, None)

        assert offer["payload"]["offer_id"] == OFFER_ID
        assert [candidate["id"] for candidate in offer["payload"]["candidates"]] == [self.PLAIN_A, self.PLAIN_B]
        assert offer["payload"]["exhausted"] is False
        assert withheld(link_logs.gate) == [("offer", actor, self.SHAPE)]

    async def test_an_offer_of_only_shape_candidates_arrives_exhausted(
        self, open_link: Callable[..., LinkSocket], actor: str, link_logs: LinkLogs
    ) -> None:
        only_shape = [make_skill([make_shape()], id=self.SHAPE)]
        link_service.mark_offer_ready(OFFER_ID, only_shape, actor=actor, exhausted=False)

        offer = await self._offer(open_link, actor, None)

        assert offer["payload"]["candidates"] == []
        assert offer["payload"]["exhausted"] is True
        assert withheld(link_logs.gate) == [("offer", actor, self.SHAPE)]

    @pytest.mark.usefixtures("shape_effects_on")
    async def test_a_shape_candidate_is_dropped_with_the_flag_on(
        self, open_link: Callable[..., LinkSocket], actor: str, link_logs: LinkLogs
    ) -> None:
        link_service.mark_offer_ready(OFFER_ID, self._mixed(), actor=actor, exhausted=False)

        offer = await self._offer(open_link, actor, None)

        assert [candidate["id"] for candidate in offer["payload"]["candidates"]] == [self.PLAIN_A, self.PLAIN_B]
        assert offer["payload"]["exhausted"] is False
        assert withheld(link_logs.gate) == [("offer", actor, self.SHAPE)]

    @pytest.mark.usefixtures("shape_effects_on")
    async def test_an_offer_of_only_shape_candidates_arrives_exhausted_with_the_flag_on(
        self, open_link: Callable[..., LinkSocket], actor: str, link_logs: LinkLogs
    ) -> None:
        only_shape = [make_skill([make_shape()], id=self.SHAPE)]
        link_service.mark_offer_ready(OFFER_ID, only_shape, actor=actor, exhausted=False)

        offer = await self._offer(open_link, actor, None)

        assert offer["payload"]["candidates"] == []
        assert offer["payload"]["exhausted"] is True
        assert withheld(link_logs.gate) == [("offer", actor, self.SHAPE)]

    async def test_a_game_that_declares_shape_effect_gets_every_candidate(
        self, open_link: Callable[..., LinkSocket], actor: str, link_logs: LinkLogs
    ) -> None:
        link_service.mark_offer_ready(OFFER_ID, self._mixed(), actor=actor, exhausted=False)

        offer = await self._offer(open_link, actor, [SHAPE_EFFECT])

        assert [candidate["id"] for candidate in offer["payload"]["candidates"]] == [
            self.PLAIN_A,
            self.SHAPE,
            self.PLAIN_B,
        ]
        assert offer["payload"]["exhausted"] is False
        assert withheld(link_logs.gate) == []


class TestOfferEntries:
    """``evolve`` and ``fuse`` reach only a game that declared ``offer_entries`` (RFC 0015 S4)."""

    PLAIN = "skill:entry-plain"
    ELDER = "skill:entry-elder"
    YOUNGER = "skill:entry-younger"

    @staticmethod
    async def _offer(
        open_link: Callable[..., LinkSocket], actor: str, capabilities: list[str] | None
    ) -> dict[str, Any]:
        async with open_link() as socket:
            assert await socket.accepted()
            frames = await reply_to(socket, hello_frame(1, actors=[actor], capabilities=capabilities), 2)
        offers = of_type(frames, "offer")
        assert len(offers) == 1, frames
        assert isinstance(LINK_MESSAGE_ADAPTER.validate_python(offers[0]), OfferMessage)
        return offers[0]

    def _mark(self, actor: str, *, candidates: bool = True, evolve: tuple[str, ...] = (), fuse: bool = False) -> None:
        link_service.mark_offer_ready(
            OFFER_ID,
            [make_skill([make_simple()], id=self.PLAIN)] if candidates else [],
            actor=actor,
            exhausted=False,
            entries=link_service.OfferEntries(evolve=evolve, fuse=((self.ELDER, self.YOUNGER),) if fuse else ()),
        )

    async def test_a_game_that_declared_offer_entries_gets_evolve_and_fuse(
        self, open_link: Callable[..., LinkSocket], actor: str, link_logs: LinkLogs
    ) -> None:
        self._mark(actor, evolve=(self.ELDER,), fuse=True)

        offer = await self._offer(open_link, actor, [OFFER_ENTRIES])

        assert offer["payload"]["evolve"] == [self.ELDER]
        assert offer["payload"]["fuse"] == [[self.ELDER, self.YOUNGER]]
        assert offer["payload"]["exhausted"] is False
        assert withheld(link_logs.gate) == []

    async def test_an_entry_only_offer_reaches_a_capable_game_not_exhausted(
        self, open_link: Callable[..., LinkSocket], actor: str
    ) -> None:
        self._mark(actor, candidates=False, fuse=True)

        offer = await self._offer(open_link, actor, [OFFER_ENTRIES])

        assert offer["payload"]["candidates"] == []
        assert offer["payload"]["fuse"] == [[self.ELDER, self.YOUNGER]]
        assert "evolve" not in offer["payload"]
        assert offer["payload"]["exhausted"] is False

    @pytest.mark.parametrize("capabilities", [None, [SHAPE_EFFECT]], ids=["no-capabilities", "other-members"])
    async def test_a_game_without_offer_entries_gets_the_offer_without_them(
        self, open_link: Callable[..., LinkSocket], actor: str, link_logs: LinkLogs, capabilities: list[str] | None
    ) -> None:
        self._mark(actor, evolve=(self.ELDER,), fuse=True)

        offer = await self._offer(open_link, actor, capabilities)

        assert [candidate["id"] for candidate in offer["payload"]["candidates"]] == [self.PLAIN]
        assert "evolve" not in offer["payload"]
        assert "fuse" not in offer["payload"]
        assert offer["payload"]["exhausted"] is False
        assert withheld(link_logs.gate) == [
            ("offer_entries", actor, self.ELDER),
            ("offer_entries", actor, f"{self.ELDER}+{self.YOUNGER}"),
        ]

    async def test_an_entry_only_offer_to_a_game_without_offer_entries_arrives_exhausted(
        self, open_link: Callable[..., LinkSocket], actor: str
    ) -> None:
        self._mark(actor, candidates=False, evolve=(self.ELDER,))

        offer = await self._offer(open_link, actor, None)

        assert offer["payload"] == {"offer_id": OFFER_ID, "candidates": [], "exhausted": True}

    async def test_an_offer_with_no_entries_is_the_frame_it_always_was(
        self, open_link: Callable[..., LinkSocket], actor: str
    ) -> None:
        self._mark(actor)

        offer = await self._offer(open_link, actor, [OFFER_ENTRIES])

        assert set(offer["payload"]) == {"offer_id", "candidates", "exhausted"}


class TestOfferUpgradeCandidates:
    """An upgrade candidate reaches only a game that listed ``offer_upgrade`` and ``offer_entries`` (RFC 0017 A4)."""

    PLAIN = "skill:up-plain"
    UPGRADE = "skill:up-evolved"
    PARENT = "skill:up-parent"

    def _mark(self, actor: str) -> None:
        upgrade = make_skill([make_simple()], id=self.UPGRADE, lineage=[self.PARENT]).model_dump(
            mode="json", by_alias=True
        )
        link_service.mark_offer_ready(
            OFFER_ID,
            [
                make_skill([make_simple()], id=self.PLAIN),
                OfferCandidate.model_validate({**upgrade, "upgrade": {"kind": "evolve", "parents": [self.PARENT]}}),
            ],
            actor=actor,
            exhausted=False,
        )

    @staticmethod
    async def _offer(
        open_link: Callable[..., LinkSocket], actor: str, capabilities: list[str] | None
    ) -> dict[str, Any]:
        async with open_link() as socket:
            assert await socket.accepted()
            frames = await reply_to(socket, hello_frame(1, actors=[actor], capabilities=capabilities), 2)
        (offer,) = of_type(frames, "offer")
        assert isinstance(LINK_MESSAGE_ADAPTER.validate_python(offer), OfferMessage)
        return offer

    async def test_a_game_listing_both_members_gets_the_upgrade_candidate(
        self, open_link: Callable[..., LinkSocket], actor: str, link_logs: LinkLogs
    ) -> None:
        self._mark(actor)

        offer = await self._offer(open_link, actor, [OFFER_ENTRIES, OFFER_UPGRADE])

        candidates = offer["payload"]["candidates"]
        assert [candidate["id"] for candidate in candidates] == [self.PLAIN, self.UPGRADE]
        assert candidates[1]["upgrade"] == {"kind": "evolve", "parents": [self.PARENT]}
        assert "upgrade" not in candidates[0]
        assert [line for line in withheld(link_logs.gate) if line[0] == OFFER_UPGRADE] == []

    @pytest.mark.parametrize(
        ("capabilities", "needs"),
        [
            ([OFFER_ENTRIES], OFFER_UPGRADE),
            ([OFFER_UPGRADE], OFFER_ENTRIES),
            (None, OFFER_UPGRADE),
            ([SHAPE_EFFECT], OFFER_UPGRADE),
        ],
        ids=["entries-only", "upgrade-only", "nothing-declared", "other-members"],
    )
    async def test_any_other_game_loses_the_upgrade_candidate_and_the_log_names_the_first_missing_member(
        self,
        open_link: Callable[..., LinkSocket],
        actor: str,
        link_logs: LinkLogs,
        capabilities: list[str] | None,
        needs: str,
    ) -> None:
        self._mark(actor)

        offer = await self._offer(open_link, actor, capabilities)

        assert [candidate["id"] for candidate in offer["payload"]["candidates"]] == [self.PLAIN]
        assert offer["payload"]["exhausted"] is False
        records = [record for record in link_logs.gate if logged_text(record, "surface") == OFFER_UPGRADE]
        assert [(logged_text(r, "actor"), logged_text(r, "skill_id"), logged_text(r, "needs")) for r in records] == [
            (actor, self.UPGRADE, needs)
        ]


class TestOneIdRetiresGate:
    """``LinkConnection._declares_offer_entries`` takes one id: an upgrade evolve or the passive evolution."""

    PARENT = "skill:gate-parent"

    @pytest.mark.parametrize(
        ("declared", "answer"),
        [([OFFER_ENTRIES], True), ([OFFER_UPGRADE], False), ([SHAPE_EFFECT], False), (None, False)],
        ids=["offer-entries", "upgrade-only", "other-members", "nothing-declared"],
    )
    def test_one_id_does_not_raise_and_answers_by_offer_entries(
        self, actor: str, declared: list[Capability] | None, answer: bool
    ) -> None:
        connection = LinkConnection(create_autospec(WebSocket, instance=True), settings.world_id)
        connection.capabilities.declare(declared)

        assert connection._declares_offer_entries(actor, (self.PARENT,)) is answer
