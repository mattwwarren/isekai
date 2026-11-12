"""A poll ``ack`` drains the grant an evolve or fuse pick owes a hosted actor (#1014, RFC 0015 A4/A5, B6).

A level-up pick queues a model job and its reply is only the ``ack``. The child is granted when the
job lands, after that reply has gone, and the game sends nothing else while its menu waits. The poll
``ack`` is the only frame it sends, so the owed grant rides that ack, once, after the offers and
offer statuses the ack already drained.

D-LLM: no test here reaches a model. The pick's evolution and fusion are answered from captures
the test writes into ``tmp_path``, keyed by the real prompt, through ``RecordedModelClient``.
"""

from __future__ import annotations

import json
from collections.abc import Callable
from dataclasses import dataclass
from pathlib import Path

import pytest
from sqlalchemy import select
from sqlalchemy.ext.asyncio import AsyncSession
from sqlmodel import col

from isekai_oracle.contract.skill import Skill
from isekai_oracle.core.config import settings
from isekai_oracle.invention import service as invention_service
from isekai_oracle.invention.client import RecordedModelClient
from isekai_oracle.invention.prompt import build_prompt
from isekai_oracle.models.invention_job import InventionJob, JobStatus
from isekai_oracle.models.skill import GrantedSkill
from isekai_oracle.services import link_service, offer_service
from isekai_oracle.services.offer_service import OfferStatusReport
from isekai_oracle.tests.helpers.effects import make_skill_doc
from isekai_oracle.tests.helpers.invention import (
    WORLD_FLAVOR,
    make_fusion_prompt_input,
    make_prompt_input,
    write_recorded_response,
)
from isekai_oracle.tests.integration.support.invention import patch_accepting_balance
from isekai_oracle.tests.integration.support.link_frames import (
    LinkLogs,
    dispatched_ids,
    granted_ids,
    hello_frame,
    of_type,
    reply_to,
)
from isekai_oracle.tests.integration.support.link_socket import LinkSocket
from isekai_oracle.tests.integration.support.skills import (
    GrantSkillFactory,
    seed_fused_child,
    seed_runnable_pair,
)

ELDER, YOUNGER = "skill:elder", "skill:younger"
PAIR = (ELDER, YOUNGER)
FUSED = "skill:fused"
PARENT = "skill:parent"
CHILD_OF_PARENT = f"skill:child:{PARENT}"
EVOLVE_OFFER = "offer:evolve:drain:1"
FUSE_OFFER = "offer:fuse:drain:1"


@pytest.fixture(autouse=True)
def pinned_world_flavor(monkeypatch: pytest.MonkeyPatch) -> None:
    monkeypatch.setattr(settings, "world_flavor", WORLD_FLAVOR)


@pytest.fixture(autouse=True)
def accept_every_skill(monkeypatch: pytest.MonkeyPatch) -> None:
    patch_accepting_balance(monkeypatch)


@pytest.fixture
def capture_dir(tmp_path: Path, monkeypatch: pytest.MonkeyPatch) -> Path:
    """The model client every job resolves reads captures the test writes into ``tmp_path``."""
    monkeypatch.setattr(
        invention_service, "default_model_client", lambda *_a, **_kw: RecordedModelClient(directory=tmp_path)
    )
    return tmp_path


def _record_evolution_of(parent: GrantedSkill, directory: Path) -> None:
    """The capture for ``parent``'s evolution, keyed by the prompt the service rebuilds for it."""
    parent_skill = Skill.model_validate(parent.skill_json)
    prompt = build_prompt(
        make_prompt_input(motif_id=parent.motif_id, existing_skills=[parent_skill], parent=parent_skill)
    )
    write_recorded_response(directory, prompt, json.dumps(make_skill_doc(id=CHILD_OF_PARENT)))


def _record_fusion_of(elder: GrantedSkill, younger: GrantedSkill, directory: Path) -> None:
    """The capture for the pair's fusion, keyed by the prompt the service rebuilds for the pair."""
    prompt = build_prompt(
        make_fusion_prompt_input(
            elder=Skill.model_validate(elder.skill_json),
            younger=Skill.model_validate(younger.skill_json),
            world_flavor=WORLD_FLAVOR,
        )
    )
    write_recorded_response(directory, prompt, json.dumps(make_skill_doc(id=FUSED)))


def _ack(seq: int, watermark: int) -> dict[str, object]:
    return {"type": "ack", "seq": seq, "payload": {"seq": watermark}}


async def _run_queued_job(session: AsyncSession, parent_skill_id: str) -> None:
    """Find the pick's job by the parent it names (an evolve job leaves ``offer_id`` unset), run it.

    The job must still be ``queued`` after the pick, so the grant cannot ride the pick reply.
    """
    session.expire_all()
    result = await session.execute(select(InventionJob).where(col(InventionJob.parent_skill_id) == parent_skill_id))
    job = result.scalar_one()
    assert job.status == JobStatus.QUEUED
    await invention_service.run_job(job.id)
    session.expire_all()


async def _owed_ids(session: AsyncSession, actor: str) -> list[str]:
    return [grant.skill.id for grant in await link_service.undispatched_grants(session, [actor])]


async def _hello_and_settle(socket: LinkSocket, actor: str, offer_id: str, entries: link_service.OfferEntries) -> None:
    """Hello the actor declaring ``offer_entries``, settle its own grants, and get one ready offer out."""
    await reply_to(socket, hello_frame(1, actors=[actor], capabilities=["offer_entries"]), 2)
    link_service.mark_offer_ready(offer_id, [], actor=actor, exhausted=False, entries=entries)
    await reply_to(socket, _ack(3, socket.last_received_seq), 4)


@dataclass(frozen=True)
class _Picked:
    """One level-up offer ready for a pick: the entry listed, the pick's payload, and the parent its job names."""

    offer_id: str
    parent_id: str
    entries: link_service.OfferEntries
    payload: dict[str, object]
    fused: bool


@pytest.fixture(params=["evolve", "fuse"])
async def picked(
    request: pytest.FixtureRequest,
    session: AsyncSession,
    actor: str,
    grant_skill: GrantSkillFactory,
    capture_dir: Path,
) -> _Picked:
    if request.param == "evolve":
        parent = await grant_skill(actor, id=PARENT, proficiency=30.0)
        _record_evolution_of(parent, capture_dir)
        return _Picked(
            EVOLVE_OFFER,
            PARENT,
            link_service.OfferEntries(evolve=(PARENT,)),
            {"offer_id": EVOLVE_OFFER, "evolve_id": PARENT},
            fused=False,
        )
    elder, younger = await seed_runnable_pair(session, actor, grant_skill)
    _record_fusion_of(elder, younger, capture_dir)
    return _Picked(
        FUSE_OFFER,
        ELDER,
        link_service.OfferEntries(fuse=(PAIR,)),
        {"offer_id": FUSE_OFFER, "fuse_ids": list(PAIR)},
        fused=True,
    )


class TestPollAckDrainsTheOwedGrant:
    @pytest.mark.usefixtures("no_model", "parked_invention_jobs")
    async def test_a_bare_ack_delivers_the_owed_grant_once(
        self,
        picked: _Picked,
        open_link: Callable[..., LinkSocket],
        session: AsyncSession,
        actor: str,
        link_logs: LinkLogs,
    ) -> None:
        async with open_link() as socket:
            assert await socket.accepted()
            await _hello_and_settle(socket, actor, picked.offer_id, picked.entries)
            pick_seq = socket.last_sent_seq + 1
            pick = {"type": "offer_choice", "seq": pick_seq, "payload": picked.payload}
            reply = await reply_to(socket, pick, pick_seq + 1)
            assert [frame["type"] for frame in reply] == ["ack"]

            await _run_queued_job(session, picked.parent_id)
            (child_id,) = await _owed_ids(session, actor)

            ack_seq = socket.last_sent_seq + 1
            frames = await reply_to(socket, _ack(ack_seq, socket.last_received_seq), ack_seq + 1)

        assert granted_ids(frames) == [child_id]
        if picked.fused:
            (grant,) = of_type(frames, "grant")
            assert grant["payload"]["retires"] == list(PAIR)
        assert dispatched_ids(link_logs.dispatch).count(child_id) == 1
        assert await _owed_ids(session, actor) == []

    @pytest.mark.usefixtures("no_model", "parked_invention_jobs")
    async def test_a_replayed_ack_after_delivery_sends_nothing(
        self,
        open_link: Callable[..., LinkSocket],
        session: AsyncSession,
        actor: str,
        grant_skill: GrantSkillFactory,
        capture_dir: Path,
    ) -> None:
        parent = await grant_skill(actor, id=PARENT, proficiency=30.0)
        _record_evolution_of(parent, capture_dir)
        entries = link_service.OfferEntries(evolve=(PARENT,))

        async with open_link() as socket:
            assert await socket.accepted()
            await _hello_and_settle(socket, actor, EVOLVE_OFFER, entries)
            pick_seq = socket.last_sent_seq + 1
            pick = {
                "type": "offer_choice",
                "seq": pick_seq,
                "payload": {"offer_id": EVOLVE_OFFER, "evolve_id": PARENT},
            }
            await reply_to(socket, pick, pick_seq + 1)
            await _run_queued_job(session, PARENT)
            (child_id,) = await _owed_ids(session, actor)

            first_seq = socket.last_sent_seq + 1
            delivered = await reply_to(socket, _ack(first_seq, socket.last_received_seq), first_seq + 1)
            assert granted_ids(delivered) == [child_id]
            grant_seq = of_type(delivered, "grant")[0]["seq"]

            # The same watermark again: nothing settles the grant and nothing is dispatched twice.
            replay_seq = socket.last_sent_seq + 1
            replayed = await reply_to(socket, _ack(replay_seq, socket.last_received_seq), replay_seq + 1)
            assert granted_ids(replayed) == []

            # Only an ack covering the grant's own seq confirms it.
            covering_seq = socket.last_sent_seq + 1
            covering = await reply_to(socket, _ack(covering_seq, grant_seq), covering_seq + 1)
            assert granted_ids(covering) == []

        assert await link_service.undelivered_grants(session, [actor]) == []

    @pytest.mark.usefixtures("no_model")
    async def test_an_ack_with_no_owed_grant_for_a_hosted_actor_sends_nothing(
        self,
        open_link: Callable[..., LinkSocket],
        session: AsyncSession,
        actor: str,
        actor_factory: Callable[[], str],
        grant_skill: GrantSkillFactory,
    ) -> None:
        """An unhosted actor's undispatched grant is not this socket's to send (#849)."""
        other = actor_factory()
        await grant_skill(other, id="skill:not-hosted")

        async with open_link() as socket:
            assert await socket.accepted()
            await reply_to(socket, hello_frame(1, actors=[actor]), 2)
            frames = await reply_to(socket, _ack(3, socket.last_received_seq), 4)

        assert frames == []
        assert await _owed_ids(session, other) == ["skill:not-hosted"]

    @pytest.mark.usefixtures("no_model")
    async def test_offers_then_statuses_then_grants_in_that_order(
        self,
        open_link: Callable[..., LinkSocket],
        actor: str,
        grant_skill: GrantSkillFactory,
        monkeypatch: pytest.MonkeyPatch,
    ) -> None:
        async with open_link() as socket:
            assert await socket.accepted()
            await reply_to(socket, hello_frame(1, actors=[actor], capabilities=["offer_entries"]), 2)

            # Created after hello, so the grant is owed at the ack rather than resent by the hello.
            await grant_skill(actor, id="skill:owed-before-ack")
            link_service.mark_offer_ready(
                "offer:order:1",
                [],
                actor=actor,
                exhausted=False,
                entries=link_service.OfferEntries(evolve=("skill:owed-before-ack",)),
            )

            async def one_status(_actors: object) -> list[OfferStatusReport]:
                return [OfferStatusReport(offer_id="offer:order:1", state="queued", latency_ms=None)]

            monkeypatch.setattr(offer_service, "offer_statuses", one_status)
            frames = await reply_to(socket, _ack(3, socket.last_received_seq), 4)

        assert [frame["type"] for frame in frames] == ["offer", "offer_status", "grant"]
        assert granted_ids(frames) == ["skill:owed-before-ack"]


class TestFuseGrantStaysWithheld:
    @pytest.mark.usefixtures("no_model")
    async def test_a_fuse_grant_stays_withheld_from_a_game_that_did_not_declare_offer_entries_on_an_ack(
        self,
        open_link: Callable[..., LinkSocket],
        session: AsyncSession,
        actor: str,
        grant_skill: GrantSkillFactory,
    ) -> None:
        """Withheld, never stripped: the grant names its parents, which only a declared game may see."""
        child = await seed_fused_child(session, actor, grant_skill, child_id=FUSED)

        async with open_link() as socket:
            assert await socket.accepted()
            await reply_to(socket, hello_frame(1, actors=[actor]), 2)
            frames = await reply_to(socket, _ack(3, socket.last_received_seq), 4)

        assert granted_ids(frames) == []
        assert await _owed_ids(session, actor) == [child]
