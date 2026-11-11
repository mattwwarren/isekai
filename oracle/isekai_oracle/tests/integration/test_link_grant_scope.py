"""A grant resend and an ack are scoped to the bodies the connection hosts (#849).

The outbound ``seq`` is one counter for the whole process and the delivery
bookkeeping holds every actor, so two things were global that a socket should
never have reached across: a ``hello`` resent the grants of every actor in the
world to whichever socket said it, and a watermark settled the pending grants
of every actor, including ones written to another socket. A socket now hosts
what its latest ``hello`` names plus the actors its event frames report.

Driven over ASGI like ``test_link_capabilities.py``, with the shared readers
from ``tests/integration/support/``; nothing here calls a model (D-LLM).
"""

from __future__ import annotations

import logging
from collections.abc import Awaitable, Callable, Iterable

import pytest
from sqlalchemy.ext.asyncio import AsyncSession

from isekai_oracle.api import link as link_api
from isekai_oracle.core.logging import get_logging_context
from isekai_oracle.domain import social
from isekai_oracle.services import link_service
from isekai_oracle.services.link_service import OwedGrant
from isekai_oracle.tests.helpers.logs import capture_logs, logged_extra_fields, logged_named, logged_text
from isekai_oracle.tests.integration.support.link_frames import (
    DISPATCHED,
    LinkLogs,
    dispatched_ids,
    event_frame,
    granted_ids,
    hello_frame,
    of_type,
    reply_to,
)
from isekai_oracle.tests.integration.support.link_socket import LinkSocket
from isekai_oracle.tests.integration.support.skills import GrantSkillFactory

SKILL_A = "skill:scope-a"
SKILL_B = "skill:scope-b"
CONFIRMED = "link_grant_confirmed"
UNHOSTED_WITHHELD = "link_grant_unhosted_withheld"
# Far past any seq the oracle has sent, so a watermark that reaches a grant covers it.
BEYOND_EVERY_SEQ = 100


@pytest.fixture
def actor_a(actor_factory: Callable[[], str]) -> str:
    return actor_factory()


@pytest.fixture
def actor_b(actor_factory: Callable[[], str]) -> str:
    return actor_factory()


@pytest.fixture
async def granted(grant_skill: GrantSkillFactory, actor_a: str, actor_b: str) -> None:
    await grant_skill(actor_a, id=SKILL_A, motif_id="crowd_intimidate")
    await grant_skill(actor_b, id=SKILL_B, motif_id="crowd_intimidate")


def _dispatched(link_logs: LinkLogs) -> list[tuple[str, str]]:
    """Each ``link_grant_dispatched`` line as ``(actor, skill_id)``, in emission order."""
    return [
        (logged_text(record, "actor"), logged_text(record, "skill_id"))
        for record in logged_named(link_logs.dispatch, DISPATCHED)
    ]


def _confirmed_actors(link_logs: LinkLogs) -> list[str]:
    return [logged_text(record, "actor") for record in logged_named(link_logs.dispatch, CONFIRMED)]


async def _undelivered_ids(session: AsyncSession, actor: str) -> list[str]:
    return [grant.skill.id for grant in await link_service.undelivered_grants(session, [actor])]


@pytest.mark.usefixtures("granted")
class TestGrantsAreScopedToTheHostingConnection:
    async def test_a_hello_resends_only_the_grants_of_the_actors_it_names(
        self,
        open_link: Callable[..., LinkSocket],
        link_logs: LinkLogs,
        actor_a: str,
        actor_b: str,
    ) -> None:
        with capture_logs(logging.getLogger(link_api.__name__)) as api_records:
            async with open_link() as a_sock, open_link() as b_sock:
                assert await a_sock.accepted()
                assert await b_sock.accepted()
                a_frames = await reply_to(a_sock, hello_frame(1, actors=[actor_a]), 2)
                b_frames = await reply_to(b_sock, hello_frame(1, actors=[actor_b]), 2)

        assert granted_ids(a_frames) == [SKILL_A]
        assert granted_ids(b_frames) == [SKILL_B]
        assert _dispatched(link_logs) == [(actor_a, SKILL_A), (actor_b, SKILL_B)]
        # Scoped at the source, not caught by the defensive filter in send_grants.
        assert logged_named(api_records, UNHOSTED_WITHHELD) == []

    async def test_a_hello_last_ack_releases_only_the_hello_connections_actors(
        self,
        open_link: Callable[..., LinkSocket],
        session: AsyncSession,
        link_logs: LinkLogs,
        actor_a: str,
        actor_b: str,
    ) -> None:
        async with open_link() as a_sock, open_link() as b_sock:
            assert await a_sock.accepted()
            assert await b_sock.accepted()
            [grant] = of_type(await reply_to(a_sock, hello_frame(1, actors=[actor_a]), 2), "grant")
            seq = grant["seq"]

            await reply_to(b_sock, hello_frame(1, last_ack=seq + BEYOND_EVERY_SEQ, actors=[actor_b]), 2)

            assert actor_a not in _confirmed_actors(link_logs)
            assert await _undelivered_ids(session, actor_a) == [SKILL_A]

            resent = await reply_to(a_sock, hello_frame(3, last_ack=seq, actors=[actor_a]), 4)

        assert _confirmed_actors(link_logs) == [actor_a]
        assert await _undelivered_ids(session, actor_a) == []
        assert granted_ids(resent) == []

    async def test_an_ack_frame_from_a_connection_that_does_not_host_the_actor_releases_nothing(
        self,
        open_link: Callable[..., LinkSocket],
        session: AsyncSession,
        actor_a: str,
        actor_b: str,
    ) -> None:
        async with open_link() as a_sock, open_link() as b_sock:
            assert await a_sock.accepted()
            assert await b_sock.accepted()
            [grant] = of_type(await reply_to(a_sock, hello_frame(1, actors=[actor_a]), 2), "grant")
            seq = grant["seq"]
            await reply_to(b_sock, hello_frame(1, actors=[actor_b]), 2)

            # Frames are handled in order, so the barrier proves the ack was.
            await reply_to(b_sock, {"type": "ack", "seq": 3, "payload": {"seq": seq + BEYOND_EVERY_SEQ}}, 4)

            assert await _undelivered_ids(session, actor_a) == [SKILL_A]

            await reply_to(a_sock, {"type": "ack", "seq": 3, "payload": {"seq": seq}}, 4)

            assert await _undelivered_ids(session, actor_a) == []

    async def test_a_hello_naming_no_actors_resends_nothing(
        self,
        open_link: Callable[..., LinkSocket],
        link_logs: LinkLogs,
    ) -> None:
        async with open_link() as socket:
            assert await socket.accepted()
            frames = await reply_to(socket, hello_frame(1), 2)

        assert granted_ids(frames) == []
        assert logged_named(link_logs.dispatch, DISPATCHED) == []

    async def test_send_grants_withholds_and_logs_a_grant_for_an_actor_the_socket_does_not_host(
        self,
        open_link: Callable[..., LinkSocket],
        link_logs: LinkLogs,
        actor_a: str,
        actor_b: str,
    ) -> None:
        """The regression guard on the choke point: whatever a caller asks for, only a hosted actor's grant leaves."""
        undelivered_grants = link_service.undelivered_grants

        async def one_more(session: AsyncSession, actors: Iterable[str]) -> list[OwedGrant]:
            return await undelivered_grants(session, [*actors, actor_b])

        with (
            pytest.MonkeyPatch.context() as patch,
            capture_logs(logging.getLogger(link_api.__name__)) as api_records,
        ):
            patch.setattr(link_service, "undelivered_grants", one_more)
            async with open_link() as socket:
                assert await socket.accepted()
                frames = await reply_to(socket, hello_frame(1, actors=[actor_a]), 2)

        # Never dispatched, so it stays owed to the socket that does host it.
        assert granted_ids(frames) == [SKILL_A]
        assert dispatched_ids(link_logs.dispatch) == [SKILL_A]
        [line] = logged_named(api_records, UNHOSTED_WITHHELD)
        assert line.levelno == logging.WARNING
        assert logged_extra_fields(line) == {"world", "actor", "skill_id"}
        assert logged_text(line, "actor") == actor_b
        assert logged_text(line, "skill_id") == SKILL_B
        assert set(get_logging_context()) <= set(line.__dict__)


NON_BOSS_HOSTILES = ["enemy:room:6:4:0", "enemy:miniboss:ev-1", "enemy:boss:2"]
"""An ordinary floor hostile, a miniboss, and an id that only looks like the boss."""


class TestANonBossHostileIsOwedNothing:
    """A non-boss hostile's pre-#869 skill rows stay in Postgres but never go to the game.

    Ordinary hostiles carry the same ``enemy:room:<r>:<s>:<i>`` id on every run, so a
    single event naming one resent its whole history into the game's ``SkillLedger``.
    """

    @pytest.mark.parametrize("hostile", NON_BOSS_HOSTILES)
    @pytest.mark.parametrize("read", [link_service.undelivered_grants, link_service.undispatched_grants])
    async def test_neither_read_returns_a_hostiles_rows(
        self,
        grant_skill: GrantSkillFactory,
        session: AsyncSession,
        actor_a: str,
        hostile: str,
        read: Callable[..., Awaitable[list[OwedGrant]]],
    ) -> None:
        await grant_skill(hostile, id="skill:hostile-old", motif_id="crowd_intimidate")
        await grant_skill(actor_a, id=SKILL_A, motif_id="crowd_intimidate")

        assert [grant.skill.id for grant in await read(session, [hostile, actor_a])] == [SKILL_A]

    @pytest.mark.parametrize("read", [link_service.undelivered_grants, link_service.undispatched_grants])
    async def test_the_boss_is_still_owed_its_grants(
        self, grant_skill: GrantSkillFactory, session: AsyncSession, read: Callable[..., Awaitable[list[OwedGrant]]]
    ) -> None:
        await grant_skill(social.BOSS_ACTOR_ID, id="skill:boss", motif_id="crowd_intimidate")

        assert [grant.skill.id for grant in await read(session, [social.BOSS_ACTOR_ID])] == ["skill:boss"]

    @pytest.mark.parametrize("hostile", NON_BOSS_HOSTILES)
    async def test_a_hello_naming_a_hostile_sends_no_grant_for_it(
        self,
        open_link: Callable[..., LinkSocket],
        grant_skill: GrantSkillFactory,
        link_logs: LinkLogs,
        actor_a: str,
        hostile: str,
    ) -> None:
        await grant_skill(hostile, id="skill:hostile-old", motif_id="crowd_intimidate")
        await grant_skill(actor_a, id=SKILL_A, motif_id="crowd_intimidate")

        async with open_link() as socket:
            assert await socket.accepted()
            frames = await reply_to(socket, hello_frame(1, actors=[hostile, actor_a]), 2)

        assert granted_ids(frames) == [SKILL_A]
        assert _dispatched(link_logs) == [(actor_a, SKILL_A)]

    @pytest.mark.parametrize("hostile", NON_BOSS_HOSTILES)
    async def test_an_event_naming_a_hostile_sends_no_grant_for_it(
        self,
        open_link: Callable[..., LinkSocket],
        grant_skill: GrantSkillFactory,
        link_logs: LinkLogs,
        actor_a: str,
        hostile: str,
    ) -> None:
        """The path the game took: it names a hostile in an event, never in a ``hello``."""
        await grant_skill(hostile, id="skill:hostile-old", motif_id="crowd_intimidate")

        async with open_link() as socket:
            assert await socket.accepted()
            await reply_to(socket, hello_frame(1, actors=[actor_a]), 2)
            frames = await reply_to(socket, event_frame(3, hostile), 4)

        assert granted_ids(frames) == []
        assert _dispatched(link_logs) == []
