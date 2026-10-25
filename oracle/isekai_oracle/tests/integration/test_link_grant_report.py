"""A grant is delivered only when the game reports it applied (#786), driven over the link.

An ``ack`` is a cumulative received watermark: the game refuses a frame by
logging and returning before it notes the frame's seq, and then acks the next
frame it accepts, which covers the refused one. So for a game whose ``hello``
declared ``grant_report`` the oracle never settles a grant on an ack; only an
``applied`` ``grant_report`` from a connection hosting the actor does. A
``refused`` report keeps the grant owed, and the next ``hello`` resends it
complete. A grant with no report is resent too. Every item owed for a failure
shares one per-item cap, ``MAX_DEGRADED_HELLOS`` hello dispatches to a hosting
connection, then it is undeliverable with one WARNING and one counter
increment. A game that did not declare the member keeps the ack's old meaning.

Driven over ASGI with the shared frame and log readers
(``tests/integration/support/``); nothing here calls a model (D-LLM).
"""

from __future__ import annotations

import logging
from collections.abc import Callable
from dataclasses import dataclass
from typing import Any

import pytest
from sqlalchemy.ext.asyncio import AsyncSession

from isekai_oracle.api.link import MALFORMED_FRAME_CLOSE_CODE
from isekai_oracle.core.config import settings
from isekai_oracle.core.logging import get_logging_context
from isekai_oracle.core.metrics import link_grant_reports_total, link_grants_undeliverable_total
from isekai_oracle.models.skill import GrantedSkill
from isekai_oracle.services import link_service
from isekai_oracle.tests.helpers.contract_fixtures import grant_report_frame, link_message_fixture
from isekai_oracle.tests.helpers.logs import logged_extra_fields, logged_named, logged_number, logged_text
from isekai_oracle.tests.helpers.mining import MINED_MOTIF_ID, mined_motif_document
from isekai_oracle.tests.integration.support.grant_reports import (
    ANSWER_ACK,
    ANSWER_APPLIED,
    ANSWER_REFUSED,
    ANSWER_SILENT,
    counter_value,
    hello_reply,
    hello_rounds,
)
from isekai_oracle.tests.integration.support.link_frames import (
    LinkLogs,
    event_frame,
    granted_ids,
    hello_frame,
    of_type,
    reply_to,
)
from isekai_oracle.tests.integration.support.link_socket import LinkSocket
from isekai_oracle.tests.integration.support.skills import GrantSkillFactory, MinedMotifRowFactory

CAPABLE = ["shape_effect", "mined_motif", "skill_proficiency", "grant_report"]
"""What a game that reports its grants lists on its ``hello``."""
OLDER = ["shape_effect", "mined_motif", "skill_proficiency"]
"""A game build that predates ``grant_report``."""
SKILL = "skill:report-a"
LATER = "skill:report-b"
CROWD = "crowd_intimidate"
WORLD = settings.world_id
CONFIRMED = "link_grant_confirmed"
DISPATCHED = "link_grant_dispatched"
REFUSED = "link_grant_refused"
IGNORED = "link_grant_report_ignored"
UNDELIVERABLE = "link_grant_undeliverable"
CAP = link_service.MAX_DEGRADED_HELLOS


@pytest.fixture
def actor(actor_factory: Callable[[], str]) -> str:
    return actor_factory()


@pytest.fixture
async def granted(actor: str, grant_skill: GrantSkillFactory) -> GrantedSkill:
    """One shipped-trigger grant owed to ``actor``."""
    return await grant_skill(actor, id=SKILL, motif_id=CROWD)


def _reports(outcome: str, disposition: str) -> float:
    return counter_value(link_grant_reports_total, world=WORLD, outcome=outcome, disposition=disposition)


def _undeliverable(reason: str) -> float:
    return counter_value(link_grants_undeliverable_total, world=WORLD, reason=reason)


def _attempts(actor: str, skill_id: str) -> link_service.GrantAttempts:
    attempts = link_service._STATE.delivery[actor].attempts.get(skill_id)
    assert attempts is not None
    return attempts


def _sent_counts(rounds: list[list[dict[str, Any]]]) -> list[int]:
    return [len(of_type(frames, "grant")) for frames in rounds]


async def _report(socket: LinkSocket, grant: dict[str, Any], reason: str | None = None) -> None:
    """Send one report on ``grant`` and wait for its ack, as the game would."""
    payload = grant["payload"]
    assert isinstance(payload, dict)
    seq = socket.last_sent_seq + 1
    grant_seq = grant["seq"]
    assert isinstance(grant_seq, int)
    frame = grant_report_frame(seq, payload["actor"], payload["skill"]["id"], grant_seq, reason)
    frames = await reply_to(socket, frame, seq + 1)
    assert [ack["payload"]["seq"] for ack in of_type(frames, "ack")] == [seq]


async def _hello_then_grant(socket: LinkSocket, actor: str, capabilities: list[str]) -> dict[str, Any]:
    """A hello on a fresh socket, and the one grant it carried, left unanswered."""
    assert await socket.accepted()
    (grant,) = of_type(await reply_to(socket, hello_frame(1, actors=[actor], capabilities=capabilities), 2), "grant")
    return grant


class TestTheWire:
    @pytest.mark.usefixtures("granted")
    async def test_the_member_is_not_advertised_back(self, open_link: Callable[..., LinkSocket], actor: str) -> None:
        frames = await hello_reply(open_link, [actor], CAPABLE)

        (hello,) = of_type(frames, "hello")
        assert hello["payload"]["capabilities"] == ["world_shaped"]

    @pytest.mark.usefixtures("granted")
    async def test_a_report_is_acked_with_the_inbound_watermark(
        self, open_link: Callable[..., LinkSocket], actor: str
    ) -> None:
        async with open_link() as socket:
            grant = await _hello_then_grant(socket, actor, CAPABLE)
            await _report(socket, grant)

    async def test_an_off_contract_report_closes_the_socket(self, open_link: Callable[..., LinkSocket]) -> None:
        async with open_link() as socket:
            assert await socket.accepted()
            await socket.send(link_message_fixture("invalid", "119_grant_report_refused_without_reason.json"))
            closed = await socket.receive()

        assert closed["type"] == "websocket.close"
        assert closed["code"] == MALFORMED_FRAME_CLOSE_CODE


@pytest.mark.usefixtures("granted")
class TestACapableGame:
    async def test_an_applied_report_is_final(
        self, open_link: Callable[..., LinkSocket], actor: str, link_logs: LinkLogs
    ) -> None:
        async with open_link() as socket:
            assert await socket.accepted()
            rounds = await hello_rounds(socket, 2, actors=[actor], capabilities=CAPABLE, answer=ANSWER_APPLIED)

        assert [granted_ids(frames) for frames in rounds] == [[SKILL], []]
        (confirmed,) = logged_named(link_logs.dispatch, CONFIRMED)
        assert confirmed.__dict__["via"] == "report"
        (dispatched,) = logged_named(link_logs.dispatch, DISPATCHED)
        assert dispatched.__dict__["awaiting_report"] is True

    async def test_an_ack_covering_the_grant_does_not_make_it_delivered(
        self, open_link: Callable[..., LinkSocket], actor: str, link_logs: LinkLogs
    ) -> None:
        """The headline bug: the ack also covers a frame the game refused, so the next hello resends."""
        async with open_link() as socket:
            assert await socket.accepted()
            rounds = await hello_rounds(socket, 2, actors=[actor], capabilities=CAPABLE, answer=ANSWER_ACK)

        assert [granted_ids(frames) for frames in rounds] == [[SKILL], [SKILL]]
        assert logged_named(link_logs.dispatch, CONFIRMED) == []

    async def test_a_refused_grant_does_not_block_a_later_one(
        self, open_link: Callable[..., LinkSocket], actor: str, grant_skill: GrantSkillFactory
    ) -> None:
        """R2 test A at the socket: the later grant is final and the next hello resends only the refused one."""
        async with open_link() as socket:
            assert await socket.accepted()
            await hello_rounds(socket, 1, actors=[actor], capabilities=CAPABLE, answer=ANSWER_REFUSED)
            await grant_skill(actor, id=LATER, motif_id=CROWD)
            seq = socket.last_sent_seq + 1
            (later,) = of_type(await reply_to(socket, event_frame(seq, actor), seq + 1), "grant")
            await _report(socket, later)
            (resend,) = await hello_rounds(socket, 1, actors=[actor], capabilities=CAPABLE, answer=ANSWER_SILENT)

        assert later["payload"]["skill"]["id"] == LATER
        assert granted_ids(resend) == [SKILL]

    async def test_a_refused_grant_stops_after_the_cap(
        self, open_link: Callable[..., LinkSocket], session: AsyncSession, actor: str, link_logs: LinkLogs
    ) -> None:
        """R2 test B at the socket: hellos 1 to 3 send, hello 4 is skipped with the one WARNING, hello 5 is silent."""
        before = _undeliverable(link_service.REASON_REFUSED)
        async with open_link() as socket:
            assert await socket.accepted()
            rounds = await hello_rounds(socket, 5, actors=[actor], capabilities=CAPABLE, answer=ANSWER_REFUSED)

        assert _sent_counts(rounds) == [1, 1, 1, 0, 0]
        assert of_type(rounds[3], "grant") == []
        (line,) = logged_named(link_logs.dispatch, UNDELIVERABLE)
        assert line.levelno == logging.WARNING
        assert logged_text(line, "reason") == link_service.REASON_REFUSED
        assert logged_number(line, "hello_resends") == CAP
        assert len(logged_named(link_logs.dispatch, REFUSED)) == CAP
        assert _undeliverable(link_service.REASON_REFUSED) == before + 1
        assert [grant.skill.id for grant in await link_service.undelivered_grants(session, [actor])] == [SKILL]

    async def test_a_never_reported_grant_is_flagged_and_capped(
        self, open_link: Callable[..., LinkSocket], actor: str, link_logs: LinkLogs
    ) -> None:
        async with open_link() as socket:
            assert await socket.accepted()
            first = await hello_rounds(socket, 2, actors=[actor], capabilities=CAPABLE, answer=ANSWER_SILENT)
            reason = _attempts(actor, SKILL).reason
            rest = await hello_rounds(socket, 3, actors=[actor], capabilities=CAPABLE, answer=ANSWER_SILENT)

        assert reason == link_service.REASON_UNREPORTED
        assert _sent_counts(first + rest) == [1, 1, 1, 0, 0]
        (line,) = logged_named(link_logs.dispatch, UNDELIVERABLE)
        assert logged_text(line, "reason") == link_service.REASON_UNREPORTED


class TestFirstDispatchOnAnEventReply:
    async def test_the_item_is_sent_four_times_in_all(
        self, open_link: Callable[..., LinkSocket], actor: str, grant_skill: GrantSkillFactory
    ) -> None:
        async with open_link() as socket:
            assert await socket.accepted()
            assert granted_ids(await reply_to(socket, hello_frame(1, actors=[actor], capabilities=CAPABLE), 2)) == []
            await grant_skill(actor, id=SKILL, motif_id=CROWD)
            (grant,) = of_type(await reply_to(socket, event_frame(3, actor), 4), "grant")
            await _report(socket, grant, "apply_failed")
            rounds = await hello_rounds(socket, 4, actors=[actor], capabilities=CAPABLE, answer=ANSWER_REFUSED)

        assert _sent_counts(rounds) == [1, 1, 1, 0]
        assert _attempts(actor, SKILL).hello_resends == CAP


class TestRefusedIsVisibleAndResentWhole:
    async def test_a_refused_mined_grant_is_resent_with_its_document(
        self,
        open_link: Callable[..., LinkSocket],
        actor: str,
        grant_skill: GrantSkillFactory,
        mined_motif_row: MinedMotifRowFactory,
        link_logs: LinkLogs,
    ) -> None:
        """R1: a skill without its trigger is broken, so the resend carries the document, never stripped."""
        await mined_motif_row(actor, mined_motif_document())
        await grant_skill(actor, id=SKILL, motif_id=MINED_MOTIF_ID)
        before = _reports("refused", "kept_owed")
        async with open_link() as socket:
            assert await socket.accepted()
            (refused,) = await hello_rounds(socket, 1, actors=[actor], capabilities=CAPABLE, answer=ANSWER_REFUSED)
            (resent,) = await hello_rounds(socket, 1, actors=[actor], capabilities=CAPABLE, answer=ANSWER_APPLIED)

        assert of_type(refused, "grant")[0]["payload"]["motif"] == mined_motif_document()
        (again,) = of_type(resent, "grant")
        assert again["payload"]["motif"] == mined_motif_document()
        (line,) = logged_named(link_logs.dispatch, REFUSED)
        assert line.levelno == logging.WARNING
        assert logged_extra_fields(line) == {"actor", "skill_id", "grant_seq", "reason", "hello_resends"}
        assert set(get_logging_context()) <= set(line.__dict__)
        assert logged_text(line, "reason") == "motif_refused"
        assert logged_number(line, "grant_seq") == of_type(refused, "grant")[0]["seq"]
        assert _reports("refused", "kept_owed") == before + 1


class TestTheCapCountsOnlyHostingDispatches:
    async def test_a_second_socket_neither_receives_nor_advances_the_item(
        self,
        open_link: Callable[..., LinkSocket],
        actor_factory: Callable[[], str],
        grant_skill: GrantSkillFactory,
        link_logs: LinkLogs,
    ) -> None:
        """R5, green on arrival: #849 already keeps another socket's hellos from dispatching this grant."""
        actor_a, actor_b = actor_factory(), actor_factory()
        await grant_skill(actor_a, id=SKILL, motif_id=CROWD)
        async with open_link() as a_sock, open_link() as b_sock:
            grant = await _hello_then_grant(a_sock, actor_a, CAPABLE)
            assert await b_sock.accepted()
            rounds = await hello_rounds(b_sock, 5, actors=[actor_b], capabilities=CAPABLE, answer=ANSWER_SILENT)
            hello_resends = _attempts(actor_a, SKILL).hello_resends
            undeliverable = _attempts(actor_a, SKILL).undeliverable
            wrong_before = _reports("applied", "wrong_host")
            await _report(b_sock, grant)
            still_pending = dict(link_service._STATE.delivery[actor_a].pending)
            await _report(a_sock, grant)

        assert [granted_ids(frames) for frames in rounds] == [[]] * 5
        assert (hello_resends, undeliverable) == (1, False)
        assert _reports("applied", "wrong_host") == wrong_before + 1
        (ignored,) = logged_named(link_logs.dispatch, IGNORED)
        assert ignored.levelno == logging.INFO
        assert logged_text(ignored, "disposition") == link_service.REPORT_WRONG_HOST
        assert still_pending == {grant["seq"]: SKILL}
        assert SKILL in link_service._STATE.delivery[actor_a].sent_skill_ids


@dataclass(frozen=True)
class _CapCase:
    """One reason an item stays owed, and the game that makes it: who reads what, and how it answers."""

    reason: str
    capabilities: list[str]
    answer: str
    stored: bool
    """Whether the mined trigger's row is stored; without it the grant goes out unresolved."""


CAP_CASES = [
    pytest.param(_CapCase(link_service.REASON_REFUSED, CAPABLE, ANSWER_REFUSED, True), id="refused"),
    pytest.param(_CapCase(link_service.DEGRADED_MOTIF_STRIPPED, ["shape_effect"], ANSWER_ACK, True), id="stripped"),
    pytest.param(
        _CapCase(link_service.DEGRADED_MOTIF_UNRESOLVED, ["mined_motif"], ANSWER_ACK, False), id="unresolved"
    ),
]


@pytest.fixture
async def cap_case(
    request: pytest.FixtureRequest, actor: str, grant_skill: GrantSkillFactory, mined_motif_row: MinedMotifRowFactory
) -> _CapCase:
    """The case ``request.param`` names, with its mined grant (and row, when stored) owed to ``actor``."""
    case = request.param
    assert isinstance(case, _CapCase)
    if case.stored:
        await mined_motif_row(actor, mined_motif_document())
    await grant_skill(actor, id=SKILL, motif_id=MINED_MOTIF_ID)
    return case


class TestOneWarningPerLifecycle:
    @pytest.mark.parametrize("cap_case", CAP_CASES, indirect=True)
    async def test_many_hellos_after_the_cap_add_nothing(
        self, open_link: Callable[..., LinkSocket], actor: str, link_logs: LinkLogs, cap_case: _CapCase
    ) -> None:
        """R5: one WARNING and one counter increment per item per process, however many hellos follow."""
        before = _undeliverable(cap_case.reason)
        async with open_link() as socket:
            assert await socket.accepted()
            rounds = await hello_rounds(
                socket, CAP + 5, actors=[actor], capabilities=cap_case.capabilities, answer=cap_case.answer
            )

        assert _sent_counts(rounds) == [1] * CAP + [0] * 5
        (line,) = logged_named(link_logs.dispatch, UNDELIVERABLE)
        assert logged_text(line, "reason") == cap_case.reason
        assert _undeliverable(cap_case.reason) == before + 1


@pytest.mark.usefixtures("granted")
class TestReportsThatSettleNothing:
    async def test_a_stale_report_after_a_restart_is_unmatched(
        self, open_link: Callable[..., LinkSocket], actor: str, link_logs: LinkLogs
    ) -> None:
        before = _reports("applied", "unmatched")
        async with open_link() as socket:
            grant = await _hello_then_grant(socket, actor, CAPABLE)
            link_service.reset()
            await _report(socket, grant)

        assert _reports("applied", "unmatched") == before + 1
        (ignored,) = logged_named(link_logs.dispatch, IGNORED)
        assert logged_text(ignored, "disposition") == link_service.REPORT_UNMATCHED
        assert logged_named(link_logs.dispatch, CONFIRMED) == []

    @pytest.mark.parametrize("reason", [None, "motif_refused"], ids=["applied", "refused"])
    async def test_a_report_replayed_ahead_of_the_hello_is_undeclared(
        self, open_link: Callable[..., LinkSocket], actor: str, link_logs: LinkLogs, reason: str | None
    ) -> None:
        """A reconnect replays an unacked report before its new hello; the hello's resend is reported again."""
        outcome = "applied" if reason is None else "refused"
        before = _reports(outcome, "undeclared")
        async with open_link() as first:
            grant = await _hello_then_grant(first, actor, CAPABLE)
        async with open_link() as second:
            assert await second.accepted()
            await _report(second, grant, reason)
            pending = dict(link_service._STATE.delivery[actor].pending)
            refused_before_hello = logged_named(link_logs.dispatch, REFUSED)
            answer = ANSWER_APPLIED if reason is None else ANSWER_REFUSED
            (resent,) = await hello_rounds(second, 1, actors=[actor], capabilities=CAPABLE, answer=answer)
            flagged = _attempts(actor, SKILL).reason if reason is not None else None

        assert _reports(outcome, "undeclared") == before + 1
        assert pending == {grant["seq"]: SKILL}
        assert refused_before_hello == []
        assert granted_ids(resent) == [SKILL]
        (ignored,) = logged_named(link_logs.dispatch, IGNORED)
        assert logged_text(ignored, "disposition") == link_service.REPORT_UNDECLARED
        if reason is None:
            assert SKILL in link_service._STATE.delivery[actor].sent_skill_ids
        else:
            assert len(logged_named(link_logs.dispatch, REFUSED)) == 1
            assert flagged == link_service.REASON_REFUSED


@pytest.mark.usefixtures("granted")
class TestAGameThatDoesNotReport:
    async def test_its_ack_still_finalizes_and_a_report_it_sends_anyway_is_undeclared(
        self, open_link: Callable[..., LinkSocket], actor: str, link_logs: LinkLogs
    ) -> None:
        before = _reports("applied", "undeclared")
        async with open_link() as socket:
            assert await socket.accepted()
            (first,) = await hello_rounds(socket, 1, actors=[actor], capabilities=OLDER, answer=ANSWER_APPLIED)
            (second,) = await hello_rounds(socket, 1, actors=[actor], capabilities=OLDER, answer=ANSWER_SILENT)

        assert granted_ids(first) == [SKILL]
        assert granted_ids(second) == [], "the second hello's last_ack settled it, as before"
        assert _reports("applied", "undeclared") == before + 1
        (confirmed,) = logged_named(link_logs.dispatch, CONFIRMED)
        assert confirmed.__dict__["via"] == "ack"

    async def test_a_dispatch_before_any_hello_is_ack_settled(
        self, open_link: Callable[..., LinkSocket], actor: str, link_logs: LinkLogs
    ) -> None:
        """The pre-hello window (settled decision): a socket that has declared nothing is in ack mode."""
        async with open_link() as socket:
            assert await socket.accepted()
            assert granted_ids(await reply_to(socket, event_frame(1, actor), 2)) == [SKILL]
            (after,) = await hello_rounds(socket, 1, actors=[actor], capabilities=CAPABLE, answer=ANSWER_SILENT)

        (dispatched,) = logged_named(link_logs.dispatch, DISPATCHED)
        assert dispatched.__dict__["awaiting_report"] is False
        assert granted_ids(after) == []
