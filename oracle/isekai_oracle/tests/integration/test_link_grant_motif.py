"""A grant carries the document of its mined trigger to a game that can read it (#781).

A skill whose trigger is a model-mined motif (an id beginning ``mined:``) can
fire on the game only if the game holds that motif's document, and the game
holds only the shipped ones. So ``link_service._grants`` resolves the stored
document of each ``mined:`` trigger, in one select, and ``send_grants`` adds it
to the frame as ``motif``. The capability gate decides who gets it: a game that
listed ``mined_motif`` on its ``hello`` gets the document, a game whose
``hello`` did not list it gets the grant without it, and a socket that has not
sent a ``hello`` yet is held the grant until it does. A shipped trigger, and
every ``offer``, are byte-identical to before.

A grant sent without its document stays owed (#786): stripped for a game that
did not list ``mined_motif``, or sent bare because its row did not resolve, its
ack settles the seq but not the skill. A hello resends it, complete once the
document can go whole, at most ``MAX_DEGRADED_HELLOS`` hello dispatches; the
next hello marks it undeliverable with one WARNING. Nothing is held behind it.

Driven over ASGI like ``test_link_capabilities.py``, with the same shared
frame and log readers (``tests/integration/support/``); the stored document
is the repo's recorded placeholder mining reply, and nothing here calls a model
(D-LLM).
"""

from __future__ import annotations

from collections.abc import Callable
from typing import Any

import pytest
from sqlalchemy.ext.asyncio import AsyncEngine, AsyncSession

from isekai_oracle.contract.link_message import LINK_MESSAGE_ADAPTER, GrantMessage
from isekai_oracle.contract.skill import Skill
from isekai_oracle.core.config import settings
from isekai_oracle.core.metrics import link_grants_undeliverable_total
from isekai_oracle.models.skill import GrantedSkill
from isekai_oracle.services import link_service
from isekai_oracle.tests.helpers.effects import make_simple, make_skill
from isekai_oracle.tests.helpers.logs import logged_extra_fields, logged_named, logged_number, logged_text
from isekai_oracle.tests.helpers.mining import MINED_MOTIF_ID, mined_motif_document
from isekai_oracle.tests.integration.support.grant_reports import ANSWER_ACK, counter_value, hello_reply, hello_rounds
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
from isekai_oracle.tests.integration.support.skills import GrantSkillFactory, MinedMotifRowFactory
from isekai_oracle.tests.integration.support.statements import _capture_statements

MINED_MOTIF = "mined_motif"
SHAPE_EFFECT = "shape_effect"
UNRESOLVED = "link_grant_motif_unresolved"
MINED_ID = "skill:a-mined"
SHIPPED_ID = "skill:b-shipped"
OFFER_ID = "offer:grant-motif-1"
MINED_MOTIF_TABLE = "FROM mined_motif"

STALE_DOC: dict[str, Any] = {
    "id": MINED_MOTIF_ID,
    "kind": "context",
    "threshold": 3.0,
    "decay_half_life_s": 120.0,
    "pattern": {"verb": "dodge", "where": {"field": "mood", "op": "eq", "value": "angry"}},
}
"""A row the pre-S3 grammar stored (any string field) and the typed grammar no longer compiles."""


@pytest.fixture
def actor(actor_factory: Callable[[], str]) -> str:
    return actor_factory()


def _skill_document(row: GrantedSkill) -> dict[str, Any]:
    """The skill exactly as a grant frame carried it before #781."""
    return Skill.model_validate(row.skill_json).model_dump(mode="json", by_alias=True)


async def _grant_mined(grant_skill: GrantSkillFactory, actor: str, skill_id: str = MINED_ID) -> GrantedSkill:
    return await grant_skill(actor, id=skill_id, motif_id=MINED_MOTIF_ID)


@pytest.fixture
async def mined_grant(
    actor: str, grant_skill: GrantSkillFactory, mined_motif_row: MinedMotifRowFactory
) -> GrantedSkill:
    """The recorded reply's motif stored as an active row, and a skill granted on it."""
    await mined_motif_row(actor, mined_motif_document())
    return await _grant_mined(grant_skill, actor)


class TestTheDocumentRidesTheGrant:
    async def test_a_game_that_listed_mined_motif_gets_the_stored_document(
        self, open_link: Callable[..., LinkSocket], actor: str, mined_grant: GrantedSkill, link_logs: LinkLogs
    ) -> None:
        frames = await hello_reply(open_link, [actor], [SHAPE_EFFECT, MINED_MOTIF])

        (grant,) = of_type(frames, "grant")
        assert grant["payload"]["motif"] == mined_motif_document()
        assert grant["payload"]["skill"] == _skill_document(mined_grant)
        message = LINK_MESSAGE_ADAPTER.validate_python(grant)
        assert isinstance(message, GrantMessage)
        assert message.payload.motif is not None
        assert message.payload.motif.id == MINED_MOTIF_ID
        assert dispatched_ids(link_logs.dispatch) == [MINED_ID]
        assert withheld(link_logs.gate) == proficiency_withheld(actor, MINED_ID)

    @pytest.mark.parametrize("capabilities", [None, [SHAPE_EFFECT]], ids=["absent", "shape_effect"])
    async def test_a_game_that_did_not_list_it_gets_the_grant_without_the_document(
        self,
        open_link: Callable[..., LinkSocket],
        actor: str,
        mined_grant: GrantedSkill,
        link_logs: LinkLogs,
        capabilities: list[str] | None,
    ) -> None:
        frames = await hello_reply(open_link, [actor], capabilities)

        (grant,) = of_type(frames, "grant")
        assert set(grant["payload"]) == {"actor", "skill"}
        assert grant["payload"]["skill"] == _skill_document(mined_grant)
        assert dispatched_ids(link_logs.dispatch) == [MINED_ID]
        assert withheld(link_logs.gate) == [("grant_motif", actor, MINED_ID), *proficiency_withheld(actor, MINED_ID)]
        (stripped, _proficiency) = logged_named(link_logs.gate, "link_capability_withheld")
        assert logged_text(stripped, "needs") == MINED_MOTIF

    @pytest.mark.parametrize("capabilities", [None, [MINED_MOTIF]], ids=["older", "capable"])
    async def test_a_shipped_trigger_carries_no_document(
        self,
        open_link: Callable[..., LinkSocket],
        actor: str,
        grant_skill: GrantSkillFactory,
        link_logs: LinkLogs,
        capabilities: list[str] | None,
    ) -> None:
        row = await grant_skill(actor, id=SHIPPED_ID, motif_id="crowd_intimidate")

        frames = await hello_reply(open_link, [actor], capabilities)

        (grant,) = of_type(frames, "grant")
        assert grant["payload"] == {"actor": actor, "skill": _skill_document(row)}
        assert withheld(link_logs.gate) == proficiency_withheld(actor, SHIPPED_ID)
        assert logged_named(link_logs.dispatch, UNRESOLVED) == []


class TestHeldUntilTheHello:
    """An event's reply before any hello holds the grant, and the hello that follows sends it."""

    @staticmethod
    async def _event_then_hello(
        open_link: Callable[..., LinkSocket],
        session: AsyncSession,
        actor: str,
        link_logs: LinkLogs,
        capabilities: list[str] | None,
    ) -> dict[str, Any]:
        """The one grant the hello sent, after asserting the event's reply held it."""
        async with open_link() as socket:
            assert await socket.accepted()
            before = await reply_to(socket, event_frame(1, actor), 2)
            held = [grant.skill.id for grant in await link_service.undispatched_grants(session, [actor])]
            dispatched_before = dispatched_ids(link_logs.dispatch)
            after = await reply_to(socket, hello_frame(3, actors=[actor], capabilities=capabilities), 4)

        assert before[0]["type"] == "ack"
        assert granted_ids(before) == []
        assert dispatched_before == []
        # Never recorded as dispatched, so it is still owed.
        assert held == [MINED_ID]
        assert withheld(link_logs.gate)[0] == ("grant_motif_held", actor, MINED_ID)
        assert dispatched_ids(link_logs.dispatch) == [MINED_ID]
        (grant,) = of_type(after, "grant")
        return grant

    @pytest.mark.usefixtures("mined_grant")
    async def test_a_capable_game_gets_the_document_after_its_hello(
        self, open_link: Callable[..., LinkSocket], session: AsyncSession, actor: str, link_logs: LinkLogs
    ) -> None:
        grant = await self._event_then_hello(open_link, session, actor, link_logs, [MINED_MOTIF])

        assert grant["payload"]["motif"] == mined_motif_document()

    @pytest.mark.usefixtures("mined_grant")
    async def test_an_older_game_gets_the_grant_without_it_after_its_hello(
        self, open_link: Callable[..., LinkSocket], session: AsyncSession, actor: str, link_logs: LinkLogs
    ) -> None:
        grant = await self._event_then_hello(open_link, session, actor, link_logs, None)

        assert set(grant["payload"]) == {"actor", "skill"}
        assert withheld(link_logs.gate) == [
            ("grant_motif_held", actor, MINED_ID),
            ("grant_motif", actor, MINED_ID),
            *proficiency_withheld(actor, MINED_ID),
        ]


class TestAnUnresolvedTriggerSendsTheGrantBare:
    async def _assert_sent_bare(
        self, open_link: Callable[..., LinkSocket], actor: str, row: GrantedSkill, link_logs: LinkLogs
    ) -> None:
        frames = await hello_reply(open_link, [actor], [MINED_MOTIF])

        (grant,) = of_type(frames, "grant")
        assert grant["payload"] == {"actor": actor, "skill": _skill_document(row)}
        assert dispatched_ids(link_logs.dispatch) == [MINED_ID]
        (warning,) = logged_named(link_logs.dispatch, UNRESOLVED)
        assert warning.levelname == "WARNING"
        assert logged_extra_fields(warning) == {"motif_id", "actor", "skill_id"}
        assert logged_text(warning, "motif_id") == MINED_MOTIF_ID
        assert logged_text(warning, "actor") == actor
        assert logged_text(warning, "skill_id") == MINED_ID

    async def test_a_trigger_with_no_row(
        self,
        open_link: Callable[..., LinkSocket],
        actor: str,
        grant_skill: GrantSkillFactory,
        link_logs: LinkLogs,
    ) -> None:
        row = await _grant_mined(grant_skill, actor)

        await self._assert_sent_bare(open_link, actor, row, link_logs)

    async def test_a_row_that_no_longer_compiles(
        self,
        open_link: Callable[..., LinkSocket],
        actor: str,
        grant_skill: GrantSkillFactory,
        mined_motif_row: MinedMotifRowFactory,
        link_logs: LinkLogs,
    ) -> None:
        await mined_motif_row(actor, STALE_DOC)
        row = await _grant_mined(grant_skill, actor)

        await self._assert_sent_bare(open_link, actor, row, link_logs)

    async def test_a_row_whose_document_names_another_id(
        self,
        open_link: Callable[..., LinkSocket],
        actor: str,
        grant_skill: GrantSkillFactory,
        mined_motif_row: MinedMotifRowFactory,
        link_logs: LinkLogs,
    ) -> None:
        await mined_motif_row(actor, {**mined_motif_document(), "id": "mined:other"}, motif_id=MINED_MOTIF_ID)
        row = await _grant_mined(grant_skill, actor)

        await self._assert_sent_bare(open_link, actor, row, link_logs)


class TestOffersAndBatching:
    async def test_an_offer_candidate_carries_no_document(
        self, open_link: Callable[..., LinkSocket], actor: str, mined_motif_row: MinedMotifRowFactory
    ) -> None:
        await mined_motif_row(actor, mined_motif_document())
        candidate = make_skill([make_simple()], id="skill:offer-mined", trigger=MINED_MOTIF_ID)
        link_service.mark_offer_ready(OFFER_ID, [candidate], actor=actor, exhausted=False)

        frames = await hello_reply(open_link, [actor], [MINED_MOTIF])

        (offer,) = of_type(frames, "offer")
        assert offer["payload"] == {
            "offer_id": OFFER_ID,
            "candidates": [candidate.model_dump(mode="json", by_alias=True)],
            "exhausted": False,
        }

    async def test_many_mined_grants_cost_one_mined_motif_select(
        self,
        session: AsyncSession,
        engine: AsyncEngine,
        actor: str,
        grant_skill: GrantSkillFactory,
        mined_motif_row: MinedMotifRowFactory,
    ) -> None:
        motif_ids = [f"{MINED_MOTIF_ID}_{index}" for index in range(3)]
        for index, motif_id in enumerate(motif_ids):
            await mined_motif_row(actor, {**mined_motif_document(), "id": motif_id})
            await grant_skill(actor, id=f"skill:mined-{index}", motif_id=motif_id)

        with _capture_statements(engine) as log:
            grants = await link_service.undelivered_grants(session, [actor])

        assert [grant.motif.id if grant.motif is not None else None for grant in grants] == motif_ids
        assert len(log.matching(MINED_MOTIF_TABLE)) == 1


UNDELIVERABLE = "link_grant_undeliverable"
OLDER_GAME = [SHAPE_EFFECT]
"""A game that cannot read a grant's document: it gets the grant stripped."""
LATER_ID = "skill:c-later"
CAP = link_service.MAX_DEGRADED_HELLOS


def _undeliverable(reason: str) -> float:
    return counter_value(link_grants_undeliverable_total, world=settings.world_id, reason=reason)


def _sent(rounds: list[list[dict[str, Any]]]) -> list[list[str]]:
    return [granted_ids(frames) for frames in rounds]


class TestADegradedGrantStaysOwed:
    async def test_a_stripped_grant_holds_nothing_behind_it(
        self,
        open_link: Callable[..., LinkSocket],
        actor: str,
        mined_grant: GrantedSkill,
        grant_skill: GrantSkillFactory,
    ) -> None:
        """R2 test A (stripped): the shipped grants are final on their acks and the next hello resends only G1."""
        await grant_skill(actor, id=SHIPPED_ID, motif_id="crowd_intimidate")
        async with open_link() as socket:
            assert await socket.accepted()
            (first,) = await hello_rounds(socket, 1, actors=[actor], capabilities=OLDER_GAME, answer=ANSWER_ACK)
            await grant_skill(actor, id=LATER_ID, motif_id="crowd_intimidate")
            seq = socket.last_sent_seq + 1
            event_reply = await reply_to(socket, event_frame(seq, actor), seq + 1)
            ack_seq = socket.last_sent_seq + 1
            await reply_to(
                socket, {"type": "ack", "seq": ack_seq, "payload": {"seq": socket.last_received_seq}}, ack_seq + 1
            )
            (resend,) = await hello_rounds(socket, 1, actors=[actor], capabilities=OLDER_GAME, answer=ANSWER_ACK)

        assert granted_ids(first) == [mined_grant.id, SHIPPED_ID]
        assert "motif" not in of_type(first, "grant")[0]["payload"]
        assert granted_ids(event_reply) == [LATER_ID]
        assert granted_ids(resend) == [mined_grant.id]

    async def test_a_stripped_grant_stops_after_the_cap(
        self,
        open_link: Callable[..., LinkSocket],
        session: AsyncSession,
        actor: str,
        mined_grant: GrantedSkill,
        link_logs: LinkLogs,
    ) -> None:
        """R2 test B (stripped): hellos 1 to 3 send, hello 4 is skipped with the one WARNING, hello 5 is silent."""
        before = _undeliverable(link_service.DEGRADED_MOTIF_STRIPPED)
        async with open_link() as socket:
            assert await socket.accepted()
            rounds = await hello_rounds(socket, 5, actors=[actor], capabilities=OLDER_GAME, answer=ANSWER_ACK)

        assert _sent(rounds) == [[MINED_ID]] * CAP + [[], []]
        assert of_type(rounds[3], "grant") == []
        (line,) = logged_named(link_logs.dispatch, UNDELIVERABLE)
        assert line.levelname == "WARNING"
        assert logged_text(line, "reason") == link_service.DEGRADED_MOTIF_STRIPPED
        assert logged_number(line, "hello_resends") == CAP
        assert _undeliverable(link_service.DEGRADED_MOTIF_STRIPPED) == before + 1
        assert [grant.skill.id for grant in await link_service.undelivered_grants(session, [actor])] == [
            mined_grant.id
        ]

    async def test_an_unresolved_grant_stops_after_the_cap_and_its_warning_with_it(
        self,
        open_link: Callable[..., LinkSocket],
        actor: str,
        grant_skill: GrantSkillFactory,
        link_logs: LinkLogs,
    ) -> None:
        """The stripped shape for a bare grant, and R5: hello 4 logs only the undeliverable line."""
        await _grant_mined(grant_skill, actor)
        unresolved_per_round = []
        async with open_link() as socket:
            assert await socket.accepted()
            rounds = []
            for _hello in range(5):
                rounds += await hello_rounds(socket, 1, actors=[actor], capabilities=[MINED_MOTIF], answer=ANSWER_ACK)
                unresolved_per_round.append(len(logged_named(link_logs.dispatch, UNRESOLVED)))

        assert _sent(rounds) == [[MINED_ID]] * CAP + [[], []]
        assert unresolved_per_round == [1, 2, 3, 3, 3], "absent at hello 4 and hello 5"
        (line,) = logged_named(link_logs.dispatch, UNDELIVERABLE)
        assert logged_text(line, "reason") == link_service.DEGRADED_MOTIF_UNRESOLVED

    async def test_an_undeliverable_stripped_grant_goes_whole_to_a_game_that_can_read_it(
        self, open_link: Callable[..., LinkSocket], actor: str, mined_grant: GrantedSkill
    ) -> None:
        async with open_link() as socket:
            assert await socket.accepted()
            await hello_rounds(socket, CAP + 1, actors=[actor], capabilities=OLDER_GAME, answer=ANSWER_ACK)
            (whole,) = await hello_rounds(socket, 1, actors=[actor], capabilities=[MINED_MOTIF], answer=ANSWER_ACK)
            (after,) = await hello_rounds(socket, 1, actors=[actor], capabilities=[MINED_MOTIF], answer=ANSWER_ACK)

        (grant,) = of_type(whole, "grant")
        assert grant["payload"]["skill"]["id"] == mined_grant.id
        assert grant["payload"]["motif"] == mined_motif_document()
        assert of_type(after, "grant") == []

    async def test_an_undeliverable_unresolved_grant_goes_whole_once_its_row_is_stored(
        self,
        open_link: Callable[..., LinkSocket],
        actor: str,
        grant_skill: GrantSkillFactory,
        mined_motif_row: MinedMotifRowFactory,
    ) -> None:
        await _grant_mined(grant_skill, actor)
        async with open_link() as socket:
            assert await socket.accepted()
            await hello_rounds(socket, CAP + 1, actors=[actor], capabilities=[MINED_MOTIF], answer=ANSWER_ACK)
            await mined_motif_row(actor, mined_motif_document())
            (whole,) = await hello_rounds(socket, 1, actors=[actor], capabilities=[MINED_MOTIF], answer=ANSWER_ACK)
            (after,) = await hello_rounds(socket, 1, actors=[actor], capabilities=[MINED_MOTIF], answer=ANSWER_ACK)

        (grant,) = of_type(whole, "grant")
        assert grant["payload"]["motif"] == mined_motif_document()
        assert of_type(after, "grant") == []

    async def test_a_degraded_grant_is_not_resent_on_an_event_or_pick_reply(
        self, open_link: Callable[..., LinkSocket], session: AsyncSession, actor: str, mined_grant: GrantedSkill
    ) -> None:
        async with open_link() as socket:
            assert await socket.accepted()
            await hello_rounds(socket, 1, actors=[actor], capabilities=OLDER_GAME, answer=ANSWER_ACK)
            seq = socket.last_sent_seq + 1
            event_reply = await reply_to(socket, event_frame(seq, actor), seq + 1)

        assert granted_ids(event_reply) == []
        # The pick's reply sends exactly these (``send_undispatched_grants``).
        assert await link_service.undispatched_grants(session, [actor]) == []
        assert [grant.skill.id for grant in await link_service.undelivered_grants(session, [actor])] == [
            mined_grant.id
        ]

    @pytest.mark.usefixtures("mined_grant")
    async def test_a_capable_games_mined_grant_is_final_on_its_ack(
        self, open_link: Callable[..., LinkSocket], actor: str
    ) -> None:
        async with open_link() as socket:
            assert await socket.accepted()
            rounds = await hello_rounds(socket, 2, actors=[actor], capabilities=[MINED_MOTIF], answer=ANSWER_ACK)

        assert _sent(rounds) == [[MINED_ID], []]

    @pytest.mark.usefixtures("mined_grant")
    async def test_a_grant_stripped_for_an_older_game_reaches_a_capable_one_whole(
        self, open_link: Callable[..., LinkSocket], actor: str
    ) -> None:
        """The original bug: a stripped grant was final on its ack, so no later capable game got the document."""
        async with open_link() as older:
            assert await older.accepted()
            (stripped,) = await hello_rounds(older, 1, actors=[actor], capabilities=OLDER_GAME, answer=ANSWER_ACK)
        async with open_link() as newer:
            assert await newer.accepted()
            (whole,) = await hello_rounds(newer, 1, actors=[actor], capabilities=[MINED_MOTIF], answer=ANSWER_ACK)

        assert "motif" not in of_type(stripped, "grant")[0]["payload"]
        assert of_type(whole, "grant")[0]["payload"]["motif"] == mined_motif_document()
