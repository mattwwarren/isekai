"""Upgrade candidates, their ``retires`` grants and the capability gate, end to end over the link (RFC 0017 A4).

An offer candidate may carry ``upgrade`` instead of the bare ``evolve``/``fuse`` entries, sent only
to a game that listed both ``offer_upgrade`` and ``offer_entries`` (``GameCapabilities.reads_upgrades``).
A pick of an evolve upgrade, and the passive mid-fight evolution (which now replaces its parent),
are answered by a ``grant`` carrying ``retires``, which ``offer_entries`` gates.

Driven over ASGI like ``test_link_api.py``. D-LLM: no test here reaches a model; the upgrade
candidate's evolution is served by a ``StubClient`` and the balance verdict is accepted.
"""

from __future__ import annotations

from collections.abc import Callable
from typing import Any

import pytest
from sqlalchemy.ext.asyncio import AsyncSession

from isekai_oracle.contract.link_capability import CAPABILITY_OFFER_ENTRIES, CAPABILITY_OFFER_UPGRADE
from isekai_oracle.contract.link_message import LINK_MESSAGE_ADAPTER, GrantMessage, OfferMessage
from isekai_oracle.contract.link_offer import EvolveUpgrade, OfferCandidate
from isekai_oracle.invention import service as invention_service
from isekai_oracle.models.invention_job import JobStatus
from isekai_oracle.services import link_service, offer_service
from isekai_oracle.tests.helpers.effects import make_skill
from isekai_oracle.tests.helpers.invention import DODGE_THEN_STRIKE, StubClient, _serve, valid_response
from isekai_oracle.tests.helpers.logs import logged_named, logged_text
from isekai_oracle.tests.integration.support.crossing_bank import seed_bank_row
from isekai_oracle.tests.integration.support.invention import patch_accepting_balance
from isekai_oracle.tests.integration.support.link_frames import (
    LinkLogs,
    dispatched_ids,
    granted_ids,
    hello_frame,
    of_type,
    reply_to,
    withheld,
)
from isekai_oracle.tests.integration.support.link_socket import LinkSocket
from isekai_oracle.tests.integration.support.offers import _seed_candidate
from isekai_oracle.tests.integration.support.skills import (
    GrantSkillFactory,
    SeededJob,
    _held_ids,
    seed_evolved_child,
)

PARENT = "skill:parent"
OFFER_ID = "offer:upgrade-link:1"
READS_UPGRADES: list[str] = [CAPABILITY_OFFER_ENTRIES, CAPABILITY_OFFER_UPGRADE]
NO_ENTRIES: list[str] = ["shape_effect"]
ENTRIES_ONLY: list[str] = [CAPABILITY_OFFER_ENTRIES]


@pytest.fixture(autouse=True)
def accept_every_skill(monkeypatch: pytest.MonkeyPatch) -> None:
    patch_accepting_balance(monkeypatch)


@pytest.fixture
def stub_model(monkeypatch: pytest.MonkeyPatch) -> StubClient:
    """The one client every candidate and evolution job here resolves."""
    return _serve(monkeypatch, StubClient(valid_response()))


def _gated(link_logs: LinkLogs, surface: str) -> list[tuple[str, str, str]]:
    """The ``link_capability_withheld`` lines of one ``surface``, as ``(surface, actor, skill_id)``.

    A hello also withholds each held skill's proficiency from a game that did not list it, so the
    unfiltered list names the parent under ``skill_proficiency`` too.
    """
    return [line for line in withheld(link_logs.gate) if line[0] == surface]


def _ack(seq: int, watermark: int) -> dict[str, object]:
    return {"type": "ack", "seq": seq, "payload": {"seq": watermark}}


def _candidate_with_upgrade(skill_id: str) -> OfferCandidate:
    """The ``OfferCandidate`` an offer stores for an evolve upgrade of ``PARENT``."""
    document = make_skill(None, id=skill_id, lineage=[PARENT]).model_dump(mode="json", by_alias=True)
    return OfferCandidate.model_validate({**document, "upgrade": {"kind": "evolve", "parents": [PARENT]}})


def _request_frame(seq: int, actor: str, offer_id: str = OFFER_ID, *, prefetch: bool = False) -> dict[str, Any]:
    return {
        "type": "offer_request",
        "seq": seq,
        "payload": {"actor": actor, "level": 3, "offer_id": offer_id, "prefetch": prefetch},
    }


def _choice_frame(seq: int, skill_id: str, offer_id: str = OFFER_ID) -> dict[str, Any]:
    return {"type": "offer_choice", "seq": seq, "payload": {"offer_id": offer_id, "skill_id": skill_id}}


async def _offer_over_the_socket(socket: LinkSocket, actor: str, capabilities: list[str]) -> dict[str, Any]:
    """Hello with ``capabilities``, request an offer, let its jobs finish, and return the poll's ``offer`` frame."""
    await reply_to(socket, hello_frame(1, actors=[actor], capabilities=capabilities), 2)
    await reply_to(socket, _request_frame(3, actor), 4)
    await invention_service.drain_jobs()
    await offer_service.drain_offers()
    frames = await reply_to(socket, _ack(5, socket.last_received_seq), 6)
    (offer,) = of_type(frames, "offer")
    assert isinstance(LINK_MESSAGE_ADAPTER.validate_python(offer), OfferMessage)
    return offer


async def _picked_grant(socket: LinkSocket, skill_id: str) -> dict[str, Any]:
    """Pick ``skill_id`` (the socket's next seq) and return the one ``grant`` frame the pick's reply carries."""
    seq = socket.last_sent_seq + 1
    frames = await reply_to(socket, _choice_frame(seq, skill_id), seq + 1)
    (grant,) = of_type(frames, "grant")
    assert isinstance(LINK_MESSAGE_ADAPTER.validate_python(grant), GrantMessage)
    return grant


class TestUpgradeOffer:
    """What an offer's frame looks like to a socket that reads upgrades and to one that does not."""

    @pytest.mark.usefixtures("stub_model")
    async def test_a_socket_listing_both_members_gets_the_candidate_with_upgrade_and_no_bare_entries(
        self,
        open_link: Callable[..., LinkSocket],
        actor: str,
        grant_skill: GrantSkillFactory,
        link_logs: LinkLogs,
    ) -> None:
        await grant_skill(actor, id=PARENT, proficiency=30.0)

        async with open_link() as socket:
            assert await socket.accepted()
            offer = await _offer_over_the_socket(socket, actor, READS_UPGRADES)

        payload = offer["payload"]
        (candidate,) = payload["candidates"]
        assert candidate["upgrade"] == {"kind": "evolve", "parents": [PARENT]}
        assert candidate["lineage"][-1:] == [PARENT]
        assert "evolve" not in payload
        assert "fuse" not in payload
        assert payload["exhausted"] is False
        parsed = LINK_MESSAGE_ADAPTER.validate_python(offer)
        assert isinstance(parsed, OfferMessage)
        assert isinstance(parsed.payload.candidates[0].upgrade, EvolveUpgrade)
        assert _gated(link_logs, "offer_upgrade") == []

    @pytest.mark.usefixtures("stub_model")
    async def test_a_socket_listing_only_offer_entries_gets_the_pre_a4_shape(
        self,
        open_link: Callable[..., LinkSocket],
        session: AsyncSession,
        actor: str,
        grant_skill: GrantSkillFactory,
    ) -> None:
        await grant_skill(actor, id=PARENT, proficiency=30.0, motif_id="parry_then_strike")
        await seed_bank_row(session, actor, DODGE_THEN_STRIKE, score=9.0)

        async with open_link() as socket:
            assert await socket.accepted()
            offer = await _offer_over_the_socket(socket, actor, ENTRIES_ONLY)

        payload = offer["payload"]
        assert payload["evolve"] == [PARENT]
        assert len(payload["candidates"]) == 1
        assert all("upgrade" not in candidate for candidate in payload["candidates"])
        assert all(candidate["lineage"] == [] for candidate in payload["candidates"])
        assert "fuse" not in payload
        assert payload["exhausted"] is False

    @pytest.mark.usefixtures("stub_model")
    async def test_a_stored_upgrade_offer_is_withheld_from_a_socket_that_no_longer_lists_both_members(
        self,
        open_link: Callable[..., LinkSocket],
        session: AsyncSession,
        actor: str,
        grant_skill: GrantSkillFactory,
        link_logs: LinkLogs,
    ) -> None:
        """The rollback hazard: an offer built for a reader, re-sent to a build that stopped listing it."""
        await grant_skill(actor, id=PARENT, proficiency=30.0)
        row = await _seed_candidate(
            session,
            actor,
            OFFER_ID,
            "dodge_then_strike",
            JobStatus.OFFERED,
            parents=(PARENT,),
        )
        assert row.skill_id is not None
        link_service.mark_offer_ready(
            OFFER_ID,
            [_candidate_with_upgrade(row.skill_id)],
            actor=actor,
            exhausted=False,
        )
        async with open_link() as socket:
            assert await socket.accepted()
            frames = await reply_to(socket, hello_frame(1, actors=[actor], capabilities=ENTRIES_ONLY), 2)

        (offer,) = of_type(frames, "offer")
        assert offer["payload"] == {"offer_id": OFFER_ID, "candidates": [], "exhausted": True}
        assert _gated(link_logs, "offer_upgrade") == [("offer_upgrade", actor, row.skill_id)]
        (record,) = [
            r
            for r in logged_named(link_logs.gate, "link_capability_withheld")
            if logged_text(r, "surface") == "offer_upgrade"
        ]
        assert logged_text(record, "needs") == CAPABILITY_OFFER_UPGRADE

    @pytest.mark.usefixtures("stub_model")
    async def test_a_prefetched_legacy_offer_uses_the_capabilities_of_the_delivering_socket(
        self,
        open_link: Callable[..., LinkSocket],
        session: AsyncSession,
        actor: str,
        grant_skill: GrantSkillFactory,
    ) -> None:
        """A pending offer does not retain the requester socket's legacy-entry mode."""
        await grant_skill(actor, id=PARENT, proficiency=30.0)
        await seed_bank_row(session, actor, DODGE_THEN_STRIKE, score=9.0)

        async with open_link() as socket:
            assert await socket.accepted()
            await reply_to(socket, hello_frame(1, actors=[actor], capabilities=ENTRIES_ONLY), 2)
            frames = await reply_to(socket, _request_frame(3, actor, prefetch=True), 4)
            assert of_type(frames, "ack")

        await invention_service.drain_jobs()
        await offer_service.drain_offers()

        async with open_link() as socket:
            assert await socket.accepted()
            frames = await reply_to(socket, hello_frame(1, actors=[actor], capabilities=READS_UPGRADES), 2)

        (offer,) = of_type(frames, "offer")
        assert "evolve" not in offer["payload"]
        assert "fuse" not in offer["payload"]
        assert all("upgrade" not in candidate for candidate in offer["payload"]["candidates"])


class TestUpgradePick:
    """A pick of an upgrade candidate: the grant that answers it, and who may make it."""

    @pytest.mark.usefixtures("stub_model")
    async def test_the_evolve_upgrade_pick_is_answered_with_a_grant_retiring_the_parent(
        self,
        open_link: Callable[..., LinkSocket],
        session: AsyncSession,
        actor: str,
        grant_skill: GrantSkillFactory,
    ) -> None:
        await grant_skill(actor, id=PARENT, proficiency=30.0)

        async with open_link() as socket:
            assert await socket.accepted()
            offer = await _offer_over_the_socket(socket, actor, READS_UPGRADES)
            (candidate,) = offer["payload"]["candidates"]
            grant = await _picked_grant(socket, candidate["id"])

        assert grant["payload"]["skill"]["id"] == candidate["id"]
        assert grant["payload"]["retires"] == [PARENT]
        assert [row.skill.id for row in await link_service.undelivered_grants(session, [actor])] == [candidate["id"]]

    async def test_a_pick_of_an_upgrade_from_a_socket_that_cannot_read_upgrades_is_refused(
        self,
        open_link: Callable[..., LinkSocket],
        session: AsyncSession,
        actor: str,
        grant_skill: GrantSkillFactory,
    ) -> None:
        await grant_skill(actor, id=PARENT, proficiency=30.0)
        row = await _seed_candidate(
            session,
            actor,
            OFFER_ID,
            "dodge_then_strike",
            JobStatus.OFFERED,
            parents=(PARENT,),
        )
        assert row.skill_id is not None

        async with open_link() as socket:
            assert await socket.accepted()
            await reply_to(socket, hello_frame(1, actors=[actor], capabilities=ENTRIES_ONLY), 2)
            frames = await reply_to(socket, _choice_frame(3, row.skill_id), 4)

        assert granted_ids(frames) == []
        # Refused before any write: the parent is still held and the candidate still offered.
        assert await _held_ids(session, actor) == [PARENT]

    async def test_the_same_pick_from_a_socket_that_reads_upgrades_grants_and_retires(
        self,
        open_link: Callable[..., LinkSocket],
        session: AsyncSession,
        actor: str,
        grant_skill: GrantSkillFactory,
    ) -> None:
        await grant_skill(actor, id=PARENT, proficiency=30.0)
        row = await _seed_candidate(
            session,
            actor,
            OFFER_ID,
            "dodge_then_strike",
            JobStatus.OFFERED,
            parents=(PARENT,),
        )
        assert row.skill_id is not None

        async with open_link() as socket:
            assert await socket.accepted()
            await reply_to(socket, hello_frame(1, actors=[actor], capabilities=READS_UPGRADES), 2)
            grant = await _picked_grant(socket, row.skill_id)

        assert grant["payload"]["retires"] == [PARENT]
        assert await _held_ids(session, actor) == [row.skill_id]


class TestCallSitesPassTheSocketsCapability:
    """Both ``api/link.py`` call sites hand the offer service the answer of ``reads_upgrades()``."""

    @pytest.mark.parametrize(
        ("capabilities", "reads"),
        [(READS_UPGRADES, True), (ENTRIES_ONLY, False)],
        ids=["both-members", "entries-only"],
    )
    async def test_the_offer_request_and_the_pick_carry_the_sockets_answer(
        self,
        open_link: Callable[..., LinkSocket],
        actor: str,
        monkeypatch: pytest.MonkeyPatch,
        capabilities: list[str],
        reads: bool,
    ) -> None:
        asks: list[offer_service.OfferAsk] = []
        picks: list[offer_service.EntryPick | None] = []

        async def ask(_session: object, offer_ask: offer_service.OfferAsk) -> None:
            asks.append(offer_ask)

        async def resolve(_session: object, *, entry: offer_service.EntryPick | None = None, **_rest: object) -> None:
            picks.append(entry)

        monkeypatch.setattr(offer_service, "ask_offer", ask)
        monkeypatch.setattr(offer_service, "resolve_offer_choice", resolve)

        async with open_link() as socket:
            assert await socket.accepted()
            await reply_to(socket, hello_frame(1, actors=[actor], capabilities=capabilities), 2)
            await reply_to(socket, _request_frame(3, actor), 4)
            await reply_to(socket, _choice_frame(5, "skill:any"), 6)

        assert [offer_ask.reads_upgrades for offer_ask in asks] == [reads]
        assert [entry.reads_upgrades for entry in picks if entry is not None] == [reads]
        assert len(picks) == 1


class TestPassiveEvolutionGrant:
    """A passive evolution replaces its parent (R1), so its grant carries ``retires`` like an upgrade pick does."""

    PASSIVE_CHILD = "skill:passive-child"

    async def _seed(self, session: AsyncSession, actor: str, grant_skill: GrantSkillFactory) -> None:
        """The child as the pipeline leaves it: granted, its parent never granted and so not held."""
        await seed_evolved_child(session, actor, grant_skill, PARENT, SeededJob(child_id=self.PASSIVE_CHILD))

    async def test_the_grant_carries_the_retired_parent_to_a_game_that_listed_offer_entries(
        self,
        open_link: Callable[..., LinkSocket],
        session: AsyncSession,
        actor: str,
        grant_skill: GrantSkillFactory,
        link_logs: LinkLogs,
    ) -> None:
        await self._seed(session, actor, grant_skill)

        async with open_link() as socket:
            assert await socket.accepted()
            frames = await reply_to(socket, hello_frame(1, actors=[actor], capabilities=ENTRIES_ONLY), 2)

        (grant,) = of_type(frames, "grant")
        assert grant["payload"]["skill"]["id"] == self.PASSIVE_CHILD
        assert grant["payload"]["retires"] == [PARENT]
        message = LINK_MESSAGE_ADAPTER.validate_python(grant)
        assert isinstance(message, GrantMessage)
        assert message.payload.retires == [PARENT]
        assert _gated(link_logs, "offer_entries") == []

    async def test_a_hello_resend_carries_it_again(
        self,
        open_link: Callable[..., LinkSocket],
        session: AsyncSession,
        actor: str,
        grant_skill: GrantSkillFactory,
    ) -> None:
        await self._seed(session, actor, grant_skill)

        async with open_link() as socket:
            assert await socket.accepted()
            first = await reply_to(socket, hello_frame(1, actors=[actor], capabilities=ENTRIES_ONLY), 2)
        # The grant was never acked, so the next connection's hello resends it, derived from the job row again.
        async with open_link() as socket:
            assert await socket.accepted()
            second = await reply_to(socket, hello_frame(1, actors=[actor], capabilities=ENTRIES_ONLY), 2)

        assert [grant["payload"]["retires"] for grant in of_type(first, "grant")] == [[PARENT]]
        assert [grant["payload"]["retires"] for grant in of_type(second, "grant")] == [[PARENT]]

    async def test_it_is_withheld_from_a_game_that_did_not_list_offer_entries_until_one_connects(
        self,
        open_link: Callable[..., LinkSocket],
        session: AsyncSession,
        actor: str,
        grant_skill: GrantSkillFactory,
        link_logs: LinkLogs,
    ) -> None:
        await self._seed(session, actor, grant_skill)

        async with open_link() as socket:
            assert await socket.accepted()
            frames = await reply_to(socket, hello_frame(1, actors=[actor], capabilities=NO_ENTRIES), 2)

        assert granted_ids(frames) == []
        assert dispatched_ids(link_logs.dispatch) == []
        assert [grant.skill.id for grant in await link_service.undispatched_grants(session, [actor])] == [
            self.PASSIVE_CHILD
        ]
        assert _gated(link_logs, "offer_entries") == [("offer_entries", actor, PARENT)]

        async with open_link() as declaring:
            assert await declaring.accepted()
            delivered = await reply_to(declaring, hello_frame(1, actors=[actor], capabilities=ENTRIES_ONLY), 2)

        (grant,) = of_type(delivered, "grant")
        assert grant["payload"]["retires"] == [PARENT]
