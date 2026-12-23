"""The one raw WebSocket the oracle serves (RFC 0001 C1, D-LINK).

The route is driven over its ASGI interface directly rather than through
Starlette's ``TestClient``: that client runs the app on a portal thread with an
event loop of its own, and this suite's engine is bound to the loop the test
itself runs on. Everything below therefore stays on one loop, and no test opens
a real socket (D-LLM's sibling rule for the link: R9).
"""

from __future__ import annotations

import asyncio
import contextlib
import json
import logging
from collections.abc import Callable, Iterable, Sequence
from datetime import UTC, datetime
from http import HTTPStatus
from typing import Any, ClassVar
from uuid import UUID, uuid4

import pytest
from fastapi import WebSocketDisconnect
from pydantic import JsonValue
from sqlalchemy import func, select
from sqlalchemy.ext.asyncio import AsyncEngine, AsyncSession, async_sessionmaker
from sqlmodel import col

from isekai_oracle.api import link as link_api
from isekai_oracle.api.link import MALFORMED_FRAME_CLOSE_CODE
from isekai_oracle.api.link_connection import LinkConnection
from isekai_oracle.balance import check
from isekai_oracle.balance.check import ACCEPTED
from isekai_oracle.contract.common import ATTRIBUTES, SocialBreakState, Verb
from isekai_oracle.contract.link_death import KEPT_SKILLS_FIELD, DeathPayload
from isekai_oracle.contract.link_message import LINK_MESSAGE_ADAPTER, HelloMessage, OfferStatusMessage
from isekai_oracle.contract.link_offer import MAX_OFFER_STATUS_LATENCY_MS, OfferStatusPayload
from isekai_oracle.contract.link_report import MeditatePayload, RunEndReason
from isekai_oracle.contract.link_session import Account
from isekai_oracle.contract.skill import Skill
from isekai_oracle.core.config import settings
from isekai_oracle.db import session as db_session
from isekai_oracle.domain import run_record
from isekai_oracle.domain.credit import proficiency_from_use_count
from isekai_oracle.domain.skill_progress import decay_debt
from isekai_oracle.domain.vitals import CALM_CREDIT_PER_MEDITATION, calm_bonus, vitals_decay_amount
from isekai_oracle.floors import turn
from isekai_oracle.floors.service import generate_floor, seed_for_world
from isekai_oracle.invention import service
from isekai_oracle.invention.client import ModelClient
from isekai_oracle.invention.offer_progress import QUEUED, THINKING, VALIDATING, GenerationProgress
from isekai_oracle.models.backfill_job import BackfillJob
from isekai_oracle.models.floor import FloorRecord
from isekai_oracle.models.ingested_event import IngestedEvent
from isekai_oracle.models.invention_job import InventionJob
from isekai_oracle.models.run import Run, RunReason, RunTransition
from isekai_oracle.models.skill import GrantedSkill
from isekai_oracle.models.taunt_job import TauntJob
from isekai_oracle.models.vital_credit import VitalCredit, VitalCreditDelta, VitalKind
from isekai_oracle.services import (
    backfill_service,
    credit_service,
    ingested_event_service,
    link_service,
    offer_service,
    skill_service,
    stream_service,
    taunt_service,
)
from isekai_oracle.tests.helpers.asgi import RECEIVE_TIMEOUT_S
from isekai_oracle.tests.helpers.contract_fixtures import link_message_fixture, world_shaped_frame
from isekai_oracle.tests.helpers.db_barriers import StatementGate
from isekai_oracle.tests.helpers.effects import make_skill_doc
from isekai_oracle.tests.helpers.events import make_ctx, make_event
from isekai_oracle.tests.helpers.invention import (
    DODGE_THEN_STRIKE,
    GATE_TIMEOUT_S,
    FakeClock,
    GatedClient,
    StubClient,
    _release_all,
    _serve_mining,
    _settle,
    _wait_until,
    hold_judge,
    park_two_slots,
    valid_response,
    verdict,
)
from isekai_oracle.tests.helpers.logs import (
    capture_logs,
    logged_events,
    logged_list,
    logged_named,
    logged_number,
    logged_text,
)
from isekai_oracle.tests.integration.support.bodies import BESTED, body_rows, seed_body
from isekai_oracle.tests.integration.support.credit import _fire, _seed_vitals, _vital
from isekai_oracle.tests.integration.support.crossing_bank import seed_bank_row
from isekai_oracle.tests.integration.support.floors import (
    BRAVEST_ACTOR,
    BRAVEST_EVENT_ID,
    floor_row,
    floor_with_bravest,
    seed_taunt_line,
)
from isekai_oracle.tests.integration.support.invention import _taught_jobs, patch_accepting_balance, persona_response
from isekai_oracle.tests.integration.support.link_frames import (
    VITALS_FLOOR,
    bravest_besting_frame,
    damage_frame,
    golden_frame,
    granted_ids,
    hello_frame,
    of_type,
    refresh_payloads,
    reply_to,
)
from isekai_oracle.tests.integration.support.link_socket import LinkSocket
from isekai_oracle.tests.integration.support.runs import FLOOR, KILLER, run_ended_payload, run_row, seed_run
from isekai_oracle.tests.integration.support.skills import GrantSkillFactory, _held
from isekai_oracle.tests.integration.support.wheel import PARAGRAPH, commit_world_record, world_record_row
from isekai_oracle.tests.integration.test_taunt_service import LINE as TAUNT_LINE
from isekai_oracle.tests.integration.test_taunt_service import TAUNT_FLOOR


def _event_frame(seq: int, actor: str, t_ticks: int = 0) -> dict[str, Any]:
    event = make_event(actor=actor, verb=Verb.INTIMIDATE, t_ticks=t_ticks)
    return {"type": "event", "seq": seq, "payload": event.model_dump(mode="json", by_alias=True)}


def _social_frame(seq: int, actor: str, target: str, will_pct: float, t_ticks: int) -> dict[str, Any]:
    event = make_event(
        actor=actor,
        target=target,
        verb=Verb.INTIMIDATE,
        t_ticks=t_ticks,
        ctx=make_ctx(target_will_pct=will_pct, floor=VITALS_FLOOR),
    )
    return {"type": "event", "seq": seq, "payload": event.model_dump(mode="json", by_alias=True)}


MEDITATE_EXHAUSTION = {"exhaustion_cleared": 10.0, "exhaustion_residue": 0.0}


def _meditate_frame(seq: int, actor: str, floor: int, t_ms: int) -> dict[str, Any]:
    """Every identifying field required, so a test cannot reuse one frame's ``(actor, floor)`` by accident.

    The two exhaustion figures are fixed at a full clear: no test here reads
    them except the logged-frame table, which is driven from the golden fixture.
    """
    payload = {"actor": actor, "floor": floor, "t_ms": t_ms, **MEDITATE_EXHAUSTION}
    return {"type": "meditate", "seq": seq, "payload": payload}


def _run_ended_frame(
    seq: int, run: str, *, reason: RunEndReason = "death", actors: Sequence[str] = (KILLER,)
) -> dict[str, Any]:
    """A ``run_ended`` frame built from ``run_ended_payload``, so its defaults live in one place."""
    payload = run_ended_payload(run, reason=reason, actors=actors)
    return {"type": "run_ended", "seq": seq, "payload": payload.model_dump(mode="json")}


class TestHandshake:
    async def test_a_rejected_token_never_upgrades_the_socket(
        self, open_link: Callable[..., LinkSocket], monkeypatch: pytest.MonkeyPatch
    ) -> None:
        monkeypatch.setattr(settings, "oracle_token", "a-shared-secret")

        async with open_link(token="nope") as socket:
            first = await socket.receive()

        assert first["type"] != "websocket.accept"
        assert first.get("status") == HTTPStatus.UNAUTHORIZED

    async def test_a_matching_token_is_accepted(
        self, open_link: Callable[..., LinkSocket], monkeypatch: pytest.MonkeyPatch
    ) -> None:
        monkeypatch.setattr(settings, "oracle_token", "a-shared-secret")

        async with open_link(token="a-shared-secret") as socket:
            assert await socket.accepted()

    async def test_an_unknown_world_closes_the_socket(self, open_link: Callable[..., LinkSocket]) -> None:
        async with open_link(world="some-other-world") as socket:
            messages = [await socket.receive()]
            if messages[0]["type"] == "websocket.accept":
                messages.append(await socket.receive())

        assert messages[-1]["type"] == "websocket.close"

    async def test_a_hello_is_answered_with_the_oracles_own_hello(self, open_link: Callable[..., LinkSocket]) -> None:
        async with open_link() as socket:
            assert await socket.accepted()
            await socket.send(hello_frame(1))
            reply = await socket.receive_json()

        assert reply["type"] == "hello"
        assert reply["payload"]["world"] == settings.world_id
        # The watermark names how far the oracle has read this direction, and
        # the hello it is answering is itself the first frame it read.
        assert reply["payload"]["last_ack"] == 1
        assert reply["seq"] >= 1


class TestAccountOnHello:
    """RFC 0010 A4: ``hello`` carries the world's account, with the rotation it was written at."""

    SHIPPED: ClassVar[dict[str, JsonValue]] = {"rotation": 0, "text": turn.SHIPPED_ACCOUNT}

    @staticmethod
    async def _hello(open_link: Callable[..., LinkSocket]) -> dict[str, Any]:
        async with open_link() as socket:
            assert await socket.accepted()
            await socket.send(hello_frame(1))
            reply: dict[str, Any] = await socket.receive_json()
        assert reply["type"] == "hello"
        return reply

    async def test_a_hello_at_rotation_zero_serves_the_shipped_paragraph(
        self, open_link: Callable[..., LinkSocket]
    ) -> None:
        reply = await self._hello(open_link)

        assert reply["payload"]["account"] == self.SHIPPED

    async def test_a_written_paragraph_is_served_with_its_rotation(
        self, open_link: Callable[..., LinkSocket], session_maker: async_sessionmaker[AsyncSession]
    ) -> None:
        await commit_world_record(
            session_maker, settings.world_id, rotation=1, account=Account(rotation=1, text=PARAGRAPH)
        )

        reply = await self._hello(open_link)

        assert reply["payload"]["account"] == {"rotation": 1, "text": PARAGRAPH}

    async def test_a_pending_job_shows_as_the_older_authoring_rotation(
        self, open_link: Callable[..., LinkSocket], session_maker: async_sessionmaker[AsyncSession]
    ) -> None:
        """The world is at rotation 2 and its job is still asking: the lag is visible, never relabelled."""
        await commit_world_record(
            session_maker, settings.world_id, rotation=2, account=Account(rotation=1, text=PARAGRAPH)
        )

        reply = await self._hello(open_link)

        assert reply["payload"]["account"] == {"rotation": 1, "text": PARAGRAPH}

    async def test_the_reply_frame_is_a_contract_hello(
        self, open_link: Callable[..., LinkSocket], session_maker: async_sessionmaker[AsyncSession]
    ) -> None:
        await commit_world_record(
            session_maker, settings.world_id, rotation=1, account=Account(rotation=1, text=PARAGRAPH)
        )

        reply = await self._hello(open_link)

        message = LINK_MESSAGE_ADAPTER.validate_python(reply)
        assert isinstance(message, HelloMessage)
        assert message.payload.account == Account(rotation=1, text=PARAGRAPH)

    async def test_after_a_reset_it_is_the_shipped_paragraph_again(
        self, open_link: Callable[..., LinkSocket], session_maker: async_sessionmaker[AsyncSession]
    ) -> None:
        await commit_world_record(
            session_maker, settings.world_id, rotation=1, account=Account(rotation=1, text=PARAGRAPH)
        )
        async with session_maker() as resetter:
            await turn.reset_world(resetter, settings.world_id)
            await resetter.commit()

        reply = await self._hello(open_link)

        assert reply["payload"]["account"] == self.SHIPPED


class TestMalformedFrames:
    async def test_unparseable_text_closes_with_a_policy_violation(self, open_link: Callable[..., LinkSocket]) -> None:
        async with open_link() as socket:
            assert await socket.accepted()
            await socket.send_text("this is not an envelope")
            closed = await socket.receive()

        assert closed["type"] == "websocket.close"
        assert closed["code"] == MALFORMED_FRAME_CLOSE_CODE

    async def test_an_envelope_outside_the_grammar_closes_with_a_policy_violation(
        self, open_link: Callable[..., LinkSocket]
    ) -> None:
        async with open_link() as socket:
            assert await socket.accepted()
            await socket.send({"type": "ping", "seq": 1, "payload": {}})
            closed = await socket.receive()

        assert closed["type"] == "websocket.close"
        assert closed["code"] == MALFORMED_FRAME_CLOSE_CODE


class TestEventRoundTrip:
    async def test_an_event_is_acknowledged_cumulatively(
        self, open_link: Callable[..., LinkSocket], actor: str
    ) -> None:
        async with open_link() as socket:
            assert await socket.accepted()
            await socket.send(_event_frame(1, actor, t_ticks=0))
            first = await socket.receive_json()
            await socket.send(_event_frame(2, actor, t_ticks=1000))
            second = await socket.receive_json()

        assert first["type"] == "ack"
        assert first["payload"]["seq"] == 1
        assert second["payload"]["seq"] == 2

    async def test_the_ingested_event_reaches_proficiency(
        self, open_link: Callable[..., LinkSocket], session: AsyncSession, actor: str
    ) -> None:
        async with open_link() as socket:
            assert await socket.accepted()
            await socket.send(_event_frame(1, actor))
            await socket.receive_json()

        assert await credit_service.get_verb_proficiencies(session, actor) != {}


class TestGrantDelivery:
    async def test_a_hello_resends_every_grant_no_ack_has_covered(
        self,
        open_link: Callable[..., LinkSocket],
        session: AsyncSession,
        actor: str,
        grant_skill: GrantSkillFactory,
    ) -> None:
        await grant_skill(actor, id="skill:tide-step", motif_id="crowd_intimidate")

        async with open_link() as socket:
            assert await socket.accepted()
            await socket.send(_event_frame(1, actor))
            await socket.receive_json()
            first_grant = await socket.receive_json()

        async with open_link() as socket:
            assert await socket.accepted()
            await socket.send(hello_frame(1, actors=[actor]))
            await socket.receive_json()
            resent = await socket.receive_json()

        assert first_grant["type"] == "grant"
        assert first_grant["payload"]["actor"] == actor
        assert first_grant["payload"]["skill"]["id"] == "skill:tide-step"
        assert resent["type"] == "grant"
        assert resent["payload"]["skill"]["id"] == "skill:tide-step"
        assert resent["seq"] > first_grant["seq"]

    async def test_an_ack_covering_the_grants_seq_stops_the_resend(
        self,
        open_link: Callable[..., LinkSocket],
        session: AsyncSession,
        actor: str,
        grant_skill: GrantSkillFactory,
    ) -> None:
        await grant_skill(actor, id="skill:tide-step", motif_id="crowd_intimidate")

        async with open_link() as socket:
            assert await socket.accepted()
            await socket.send(_event_frame(1, actor))
            await socket.receive_json()
            grant = await socket.receive_json()
            await socket.send({"type": "ack", "seq": 2, "payload": {"seq": grant["seq"]}})
            # Naming the actor also draws its growth snapshot, so the reply is read whole rather than waited out.
            frames = await reply_to(socket, hello_frame(3, actors=[actor]), 4)

        assert len(of_type(frames, "hello")) == 1
        assert granted_ids(frames) == []

    async def test_a_hello_with_a_real_last_ack_stops_the_resend(
        self,
        open_link: Callable[..., LinkSocket],
        session: AsyncSession,
        actor: str,
        grant_skill: GrantSkillFactory,
    ) -> None:
        """The ``last_ack`` here comes from a grant seq actually observed over the
        wire, not a hand-built AckMessage -- exercising the HelloMessage branch's
        own ``apply_ack`` call, symmetric to the game's own receive_frame(). The hello names
        the actor, so it also proves the actors are declared before the ack is applied: the
        ack settles only the actors the hello hosts."""
        await grant_skill(actor, id="skill:tide-step", motif_id="crowd_intimidate")

        async with open_link() as socket:
            assert await socket.accepted()
            await socket.send(_event_frame(1, actor))
            await socket.receive_json()
            grant = await socket.receive_json()

        async with open_link() as socket:
            assert await socket.accepted()
            # Naming the actor also draws its growth snapshot, so the reply is read whole rather than waited out.
            frames = await reply_to(socket, hello_frame(1, last_ack=grant["seq"], actors=[actor]), 2)

        assert len(of_type(frames, "hello")) == 1
        assert granted_ids(frames) == []

    async def test_a_grant_is_not_marked_delivered_at_dispatch(
        self,
        open_link: Callable[..., LinkSocket],
        session: AsyncSession,
        actor: str,
        grant_skill: GrantSkillFactory,
    ) -> None:
        await grant_skill(actor, id="skill:tide-step", motif_id="crowd_intimidate")

        async with open_link() as socket:
            assert await socket.accepted()
            await socket.send(_event_frame(1, actor))
            await socket.receive_json()
            await socket.receive_json()

        assert await link_service.undelivered_grants(session, [actor]) != []

    async def test_a_hello_alone_resends_a_grant_from_before_a_restart(
        self,
        open_link: Callable[..., LinkSocket],
        session: AsyncSession,
        actor: str,
        grant_skill: GrantSkillFactory,
    ) -> None:
        """No event has ever been ingested for ``actor`` in this process -- the
        shape of a hello landing right after a restart, when ``_STATE.delivery``
        is empty. The grant is found through the hello's own actors and read from Postgres,
        not from that map."""
        link_service.reset()
        await grant_skill(actor, id="skill:tide-step", motif_id="crowd_intimidate")

        async with open_link() as socket:
            assert await socket.accepted()
            await socket.send(hello_frame(1, actors=[actor]))
            await socket.receive_json()
            grant = await socket.receive_json()

        assert grant["type"] == "grant"
        assert grant["payload"]["actor"] == actor
        assert grant["payload"]["skill"]["id"] == "skill:tide-step"


class TestDeathFrame:
    """R3: the game reports a death; the oracle schedules the replacement and acks."""

    @staticmethod
    def _death_frame(seq: int, actor: str, floor: int = 2, t_ms: int = 9000, **optional: JsonValue) -> dict[str, Any]:
        # The optional fields -- kept_skills, bought_slot, epoch -- are passed
        # by name and land only when given, so an absent one is omitted rather
        # than null: DeathPayload refuses an explicit null for each, since
        # absence is what "kept nothing" and "a game from before #335" mean.
        payload: dict[str, Any] = {"actor": actor, "floor": floor, "killer": "player:1", "t_ms": t_ms, **optional}
        return {"type": "death", "seq": seq, "payload": payload}

    @staticmethod
    async def _assert_vitals_decayed(session: AsyncSession, actor: str, *, deaths: int) -> None:
        """Every vital of ``actor`` sits ``deaths`` floor-3 decays below the seeded 40.0."""
        session.expire_all()
        per_death = vitals_decay_amount(decay_debt(3))
        for kind in VitalKind:
            row = await _vital(session, actor, kind)
            assert row is not None
            assert row.proficiency == pytest.approx(40.0 - deaths * per_death)

    async def test_a_death_with_a_kept_skill_leaves_only_that_skill_at_its_prior_proficiency(
        self,
        open_link: Callable[..., LinkSocket],
        session: AsyncSession,
        session_maker: async_sessionmaker[AsyncSession],
        grant_skill: GrantSkillFactory,
    ) -> None:
        await grant_skill("player:1", id="skill:answering-step", proficiency=37.5)
        await grant_skill("player:1", id="skill:let-go", proficiency=12.0)

        async with open_link() as socket:
            assert await socket.accepted()
            await socket.send(link_message_fixture("valid", "37_death_keeps_a_skill.json"))
            assert (await socket.receive_json())["type"] == "ack"

        assert sorted(await _held(session_maker, "player:1")) == ["skill:answering-step"]
        session.expire_all()
        result = await session.execute(select(GrantedSkill).where(col(GrantedSkill.id) == "skill:answering-step"))
        assert result.scalar_one().proficiency == pytest.approx(37.5)

    async def test_a_death_with_no_kept_skill_leaves_no_skills(
        self,
        open_link: Callable[..., LinkSocket],
        session_maker: async_sessionmaker[AsyncSession],
        grant_skill: GrantSkillFactory,
    ) -> None:
        await grant_skill("player:1", id="skill:answering-step", proficiency=37.5)
        await grant_skill("player:1", id="skill:let-go", proficiency=12.0)

        async with open_link() as socket:
            assert await socket.accepted()
            await socket.send(link_message_fixture("valid", "38_death_keeps_nothing.json"))
            assert (await socket.receive_json())["type"] == "ack"

        assert sorted(await _held(session_maker, "player:1")) == []

    async def test_a_death_keeping_two_skills_and_buying_a_slot_keeps_only_the_first(
        self,
        open_link: Callable[..., LinkSocket],
        session: AsyncSession,
        session_maker: async_sessionmaker[AsyncSession],
        grant_skill: GrantSkillFactory,
    ) -> None:
        """RFC 0011 A2: the unbested body's buy is refused (slot_locked), so only the first id stays."""
        await grant_skill("player:1", id="skill:answering-step", proficiency=37.5)
        await grant_skill("player:1", id="skill:let-go", proficiency=12.0)

        async with open_link() as socket:
            assert await socket.accepted()
            await socket.send(link_message_fixture("valid", "53_death_keeps_two_with_bought_slot.json"))
            assert (await socket.receive_json())["type"] == "ack"

        assert sorted(await _held(session_maker, "player:1")) == ["skill:answering-step"]
        session.expire_all()
        result = await session.execute(select(GrantedSkill).where(col(GrantedSkill.id) == "skill:answering-step"))
        assert result.scalar_one().proficiency == pytest.approx(37.5)

    async def test_an_npc_deaths_skills_are_untouched(
        self,
        open_link: Callable[..., LinkSocket],
        session: AsyncSession,
        session_maker: async_sessionmaker[AsyncSession],
        grant_skill: GrantSkillFactory,
    ) -> None:
        floor = await generate_floor(session, settings.world_id, 2, seed_for_world(settings.world_id))
        actor = f"npc:{floor.personas[0].id}"
        await grant_skill(actor, id="skill:npc-held", proficiency=40.0)
        await grant_skill(actor, id="skill:npc-also-held", proficiency=10.0)

        async with open_link() as socket:
            assert await socket.accepted()
            await socket.send(self._death_frame(1, actor, kept_skills=["skill:npc-held"]))
            assert (await socket.receive_json())["type"] == "ack"
        await backfill_service.drain_jobs()

        assert sorted(await _held(session_maker, actor)) == ["skill:npc-also-held", "skill:npc-held"]

    async def test_a_replayed_death_frame_decays_vitals_once_even_across_a_reconnect(
        self, open_link: Callable[..., LinkSocket], session: AsyncSession
    ) -> None:
        actor = "player:death-vitals-replay"
        await _seed_vitals(session, actor, proficiency=40.0)

        async with open_link() as socket:
            assert await socket.accepted()
            await socket.send(self._death_frame(1, actor, floor=3, t_ms=9000))
            assert (await socket.receive_json())["type"] == "ack"

        # A reconnect: a fresh socket, but the game resends the same seq it
        # never saw acked from its own side of the drop.
        async with open_link() as socket:
            assert await socket.accepted()
            await socket.send(self._death_frame(1, actor, floor=3, t_ms=9000))
            assert (await socket.receive_json())["type"] == "ack"

        session.expire_all()
        expected = vitals_decay_amount(decay_debt(3))
        for kind in VitalKind:
            row = await _vital(session, actor, kind)
            assert row is not None
            assert row.proficiency == pytest.approx(40.0 - expected)

    async def test_two_distinct_deaths_for_the_same_actor_both_decay_vitals(
        self, open_link: Callable[..., LinkSocket], session: AsyncSession
    ) -> None:
        """Two real deaths, each its own frame with its own `seq` and `t_ms`, are
        two replay keys and so two drains -- the same guarantee
        `test_two_distinct_panel_resolved_payments_for_the_same_skill_both_drain`
        gives a panel payment."""
        actor = "player:death-vitals-twice"
        await _seed_vitals(session, actor, proficiency=40.0)

        async with open_link() as socket:
            assert await socket.accepted()
            await socket.send(self._death_frame(1, actor, floor=3, t_ms=9000))
            assert (await socket.receive_json())["type"] == "ack"
            # Every player death is followed by a refresh carrying the body's slots (RFC 0011 A2).
            assert (await socket.receive_json())["type"] == "refresh"
            await socket.send(self._death_frame(2, actor, floor=3, t_ms=10000))
            assert (await socket.receive_json())["type"] == "ack"

        session.expire_all()
        per_death = vitals_decay_amount(decay_debt(3))
        for kind in VitalKind:
            row = await _vital(session, actor, kind)
            assert row is not None
            assert row.proficiency == pytest.approx(40.0 - 2 * per_death)

    async def test_a_death_frame_resent_on_a_second_connection_before_its_own_hello_decays_vitals_once(
        self, open_link: Callable[..., LinkSocket], session: AsyncSession
    ) -> None:
        """The game's `LinkBuffer` replays unacked frames ahead of the reconnect's
        own hello, so the resend lands on a connection that has greeted nobody.
        The replay key reads only the frame, epoch included (#335), so that
        ordering cannot change it."""
        actor = "player:death-resend-before-hello"
        await _seed_vitals(session, actor, proficiency=40.0)

        async with open_link() as socket:
            assert await socket.accepted()
            await socket.send(self._death_frame(1, actor, floor=3, t_ms=9000, epoch="epoch-a"))
            assert (await socket.receive_json())["type"] == "ack"

        async with open_link() as socket:
            assert await socket.accepted()
            # No hello on this socket at all: the resend is the first frame.
            await socket.send(self._death_frame(1, actor, floor=3, t_ms=9000, epoch="epoch-a"))
            assert (await socket.receive_json())["type"] == "ack"

        await self._assert_vitals_decayed(session, actor, deaths=1)

    async def test_a_death_frame_resent_after_an_oracle_restart_decays_vitals_once(
        self, open_link: Callable[..., LinkSocket], session: AsyncSession
    ) -> None:
        """The dedup claim is a Postgres row (`IngestedEvent`), which an oracle
        restart -- `link_service.reset()` -- does not touch, so a frame resent to
        a fresh oracle is still recognised by its frame-carried key (#335)."""
        actor = "player:death-resend-after-oracle-restart"
        await _seed_vitals(session, actor, proficiency=40.0)

        async with open_link() as socket:
            assert await socket.accepted()
            await socket.send(self._death_frame(1, actor, floor=3, t_ms=9000, epoch="epoch-a"))
            assert (await socket.receive_json())["type"] == "ack"

        link_service.reset()

        async with open_link() as socket:
            assert await socket.accepted()
            await socket.send(self._death_frame(1, actor, floor=3, t_ms=9000, epoch="epoch-a"))
            assert (await socket.receive_json())["type"] == "ack"

        await self._assert_vitals_decayed(session, actor, deaths=1)

    async def test_two_deaths_identical_but_for_their_epoch_both_decay_vitals(
        self, open_link: Callable[..., LinkSocket], session: AsyncSession
    ) -> None:
        """A restarted game process reuses `seq` 1, and nothing stops its first
        death from matching an earlier process's in every content field too.
        Two epochs are two processes, so two deaths (#335)."""
        actor = "player:death-two-epochs"
        await _seed_vitals(session, actor, proficiency=40.0)

        async with open_link() as socket:
            assert await socket.accepted()
            await socket.send(self._death_frame(1, actor, floor=3, t_ms=9000, epoch="epoch-a"))
            assert (await socket.receive_json())["type"] == "ack"

        async with open_link() as socket:
            assert await socket.accepted()
            await socket.send(self._death_frame(1, actor, floor=3, t_ms=9000, epoch="epoch-b"))
            assert (await socket.receive_json())["type"] == "ack"

        await self._assert_vitals_decayed(session, actor, deaths=2)

    async def test_a_death_frame_is_acked(self, open_link: Callable[..., LinkSocket]) -> None:
        async with open_link() as socket:
            assert await socket.accepted()
            await socket.send(self._death_frame(1, "npc:persona:2:0"))

            reply = await socket.receive_json()

        assert reply["type"] == "ack"
        assert reply["payload"]["seq"] == 1

    async def test_a_death_frame_schedules_a_backfill_job(
        self, open_link: Callable[..., LinkSocket], session: AsyncSession
    ) -> None:
        floor = await generate_floor(session, settings.world_id, 2, seed_for_world(settings.world_id))
        dead = floor.personas[0]

        async with open_link() as socket:
            assert await socket.accepted()
            await socket.send(self._death_frame(1, f"npc:{dead.id}"))
            assert (await socket.receive_json())["type"] == "ack"
        await backfill_service.drain_jobs()

        session.expire_all()
        result = await session.execute(
            select(func.count()).select_from(BackfillJob).where(col(BackfillJob.dead_persona_id) == dead.id)
        )
        assert int(result.scalar_one()) == 1

    async def test_a_wanderers_death_frame_leaves_no_backfill_job(
        self, open_link: Callable[..., LinkSocket], session: AsyncSession, death_spies: dict[str, list[str]]
    ) -> None:
        """RFC 0019 A3: the real ``schedule_backfill`` runs, and a persona carrying a ``kind`` is not replaced."""
        world = settings.world_id
        floor = await generate_floor(session, world, 2, seed_for_world(world))
        dead = floor.personas[0]
        result = await session.execute(
            select(FloorRecord).where(
                col(FloorRecord.world) == world, col(FloorRecord.rotation) == 0, col(FloorRecord.floor) == 2
            )
        )
        record = result.scalars().one()
        record.document = {
            **record.document,
            "personas": [
                {**persona, "kind": "adventurer"} if persona["id"] == dead.id else persona
                for persona in record.document["personas"]
            ],
        }
        session.add(record)
        await session.commit()

        async with open_link() as socket:
            assert await socket.accepted()
            await socket.send(self._death_frame(1, f"npc:{dead.id}"))
            assert (await socket.receive_json())["type"] == "ack"
        await backfill_service.drain_jobs()

        session.expire_all()
        result = await session.execute(
            select(func.count()).select_from(BackfillJob).where(col(BackfillJob.dead_persona_id) == dead.id)
        )
        assert death_spies["schedule_backfill"] == [f"npc:{dead.id}"]
        assert int(result.scalar_one()) == 0

    async def test_a_death_frame_missing_its_killer_closes_the_socket(
        self, open_link: Callable[..., LinkSocket]
    ) -> None:
        """An off-contract frame is a policy violation, the same as any other."""
        async with open_link() as socket:
            assert await socket.accepted()
            await socket.send(
                {"type": "death", "seq": 1, "payload": {"actor": "npc:persona:2:0", "floor": 2, "t_ms": 1}}
            )

            closed = await socket.receive()

        assert closed["type"] == "websocket.close"
        assert closed["code"] == MALFORMED_FRAME_CLOSE_CODE

    async def test_a_death_frame_still_carrying_the_legacy_kept_skill_closes_the_socket(
        self, open_link: Callable[..., LinkSocket]
    ) -> None:
        """No shim: the game and the oracle ship in lockstep, so an unmigrated frame is off-contract."""
        async with open_link() as socket:
            assert await socket.accepted()
            await socket.send(link_message_fixture("invalid", "77_death_legacy_kept_skill.json"))

            closed = await socket.receive()

        assert closed["type"] == "websocket.close"
        assert closed["code"] == MALFORMED_FRAME_CLOSE_CODE

    async def test_a_death_frame_with_a_kept_skill_logs_it(
        self, open_link: Callable[..., LinkSocket], caplog: pytest.LogCaptureFixture
    ) -> None:
        async with open_link() as socket:
            assert await socket.accepted()
            with caplog.at_level(logging.INFO, logger="isekai_oracle.api.link"):
                await socket.send(link_message_fixture("valid", "37_death_keeps_a_skill.json"))
                assert (await socket.receive_json())["type"] == "ack"

        records = [record for record in caplog.records if record.message == "link_death_reported"]
        assert len(records) == 1
        record = records[0]
        assert logged_text(record, "actor") == "player:1"
        assert logged_number(record, "floor") == 3
        assert logged_text(record, "killer") == "npc:persona:3:0"
        assert logged_list(record, KEPT_SKILLS_FIELD) == ["skill:answering-step"]

    async def test_a_death_frame_with_no_kept_skill_omits_it_from_the_log(
        self, open_link: Callable[..., LinkSocket], caplog: pytest.LogCaptureFixture
    ) -> None:
        async with open_link() as socket:
            assert await socket.accepted()
            with caplog.at_level(logging.INFO, logger="isekai_oracle.api.link"):
                await socket.send(link_message_fixture("valid", "38_death_keeps_nothing.json"))
                assert (await socket.receive_json())["type"] == "ack"

        records = [record for record in caplog.records if record.message == "link_death_reported"]
        assert len(records) == 1
        assert KEPT_SKILLS_FIELD not in records[0].__dict__

    async def test_a_death_frame_keeping_two_skills_logs_the_claimed_list(
        self, open_link: Callable[..., LinkSocket], caplog: pytest.LogCaptureFixture
    ) -> None:
        """The link logs what the frame claimed, both ids; ``skill_service`` logs what was actually kept."""
        async with open_link() as socket:
            assert await socket.accepted()
            with caplog.at_level(logging.INFO, logger="isekai_oracle.api.link"):
                await socket.send(link_message_fixture("valid", "53_death_keeps_two_with_bought_slot.json"))
                assert (await socket.receive_json())["type"] == "ack"

        records = [record for record in caplog.records if record.message == "link_death_reported"]
        assert len(records) == 1
        assert logged_list(records[0], KEPT_SKILLS_FIELD) == ["skill:answering-step", "skill:let-go"]

    @pytest.mark.usefixtures("parked_invention_jobs")
    async def test_a_miniboss_death_frame_schedules_no_backfill_and_reaches_no_player_death(
        self, open_link: Callable[..., LinkSocket], session: AsyncSession, death_spies: dict[str, list[str]]
    ) -> None:
        """The bravest is neither a persona to replace nor a player to strip (RFC 0008 A3)."""
        await floor_with_bravest(session, settings.world_id)

        async with open_link() as socket:
            assert await socket.accepted()
            await socket.send(self._death_frame(1, BRAVEST_ACTOR, floor=5, killer="player:reward-1"))
            assert (await socket.receive_json())["type"] == "ack"

        assert death_spies == {"schedule_backfill": [], "apply_player_death": []}

    @pytest.mark.usefixtures("parked_invention_jobs")
    async def test_a_miniboss_death_frame_enqueues_a_chorus_taught_job(
        self, open_link: Callable[..., LinkSocket], session: AsyncSession
    ) -> None:
        """D-BRAVEST's kill reward: the killer is taught from the bravest's own motif, in the Chorus's name.

        D-CHORUS allows a Chorus-attributed reward on a kill, as its one exception
        (operator, 2026-09-28; recorded in ARCHITECTURE.md under D-CHORUS and D-BRAVEST).
        """
        document = await floor_with_bravest(session, settings.world_id)

        async with open_link() as socket:
            assert await socket.accepted()
            await socket.send(self._death_frame(1, BRAVEST_ACTOR, floor=5, killer="player:reward-1"))
            assert (await socket.receive_json())["type"] == "ack"

        [job] = await _taught_jobs(session, "player:reward-1")
        assert job.motif_id == document.events[0].motif_id
        assert job.teacher_persona_id == "chorus:hesk"
        assert job.teacher_text is None

    @pytest.mark.usefixtures("parked_invention_jobs")
    async def test_a_later_miniboss_death_frame_enqueues_no_chorus_reward(
        self, open_link: Callable[..., LinkSocket], session: AsyncSession
    ) -> None:
        await floor_with_bravest(session, settings.world_id)
        async with open_link() as socket:
            assert await socket.accepted()
            await socket.send(self._death_frame(1, BRAVEST_ACTOR, floor=15, killer="player:reward-later"))
            assert (await socket.receive_json())["type"] == "ack"

        assert await _taught_jobs(session, "player:reward-later") == []

    @pytest.mark.usefixtures("parked_invention_jobs")
    async def test_a_second_miniboss_death_for_the_same_bravest_enqueues_nothing(
        self, open_link: Callable[..., LinkSocket], session: AsyncSession
    ) -> None:
        await floor_with_bravest(session, settings.world_id)

        async with open_link() as socket:
            assert await socket.accepted()
            await socket.send(self._death_frame(1, BRAVEST_ACTOR, floor=5, t_ms=9000, killer="player:reward-2"))
            assert (await socket.receive_json())["type"] == "ack"
            # The killer's unlocked slots follow each kill's ack (#633); the body is resent as is.
            assert (await socket.receive_json())["type"] == "refresh"
            await socket.send(self._death_frame(2, BRAVEST_ACTOR, floor=5, t_ms=12000, killer="player:reward-2"))
            assert (await socket.receive_json())["type"] == "ack"
            assert (await socket.receive_json())["type"] == "refresh"

        assert len(await _taught_jobs(session, "player:reward-2")) == 1

    @pytest.mark.parametrize(
        ("actor", "expected"),
        [
            ("npc:persona:2:0", {"schedule_backfill": ["npc:persona:2:0"], "apply_player_death": ["npc:persona:2:0"]}),
            ("player:ordinary", {"schedule_backfill": ["player:ordinary"], "apply_player_death": ["player:ordinary"]}),
        ],
    )
    async def test_an_ordinary_player_death_still_reaches_apply_player_death_and_schedules_a_backfill(
        self,
        open_link: Callable[..., LinkSocket],
        death_spies: dict[str, list[str]],
        actor: str,
        expected: dict[str, list[str]],
    ) -> None:
        """The regression guard: only the bravest's own id space takes the new branch."""
        async with open_link() as socket:
            assert await socket.accepted()
            await socket.send(self._death_frame(1, actor))
            assert (await socket.receive_json())["type"] == "ack"
        await backfill_service.drain_jobs()

        assert death_spies == expected

    @pytest.mark.parametrize("kept_skills", [None, []], ids=["absent", "empty"])
    async def test_a_death_keeping_nothing_ends_the_body_once_even_when_resent(
        self,
        open_link: Callable[..., LinkSocket],
        session_maker: async_sessionmaker[AsyncSession],
        actor: str,
        kept_skills: list[str] | None,
    ) -> None:
        """RFC 0011 A1: absent and ``[]`` are one answer (#544), keep-nothing; the resend is a replay."""
        frame = self._death_frame(1, actor, epoch="epoch-body")
        if kept_skills is not None:
            frame["payload"][KEPT_SKILLS_FIELD] = kept_skills
        async with open_link() as socket:
            assert await socket.accepted()
            await socket.send(frame)
            assert (await socket.receive_json())["type"] == "ack"
        ended = [(row.ordinal, row.ended_at is None) for row in await body_rows(session_maker, actor)]

        async with open_link() as socket:
            assert await socket.accepted()
            await socket.send(frame)
            assert (await socket.receive_json())["type"] == "ack"

        assert ended == [(0, False), (1, True)]
        assert [(row.ordinal, row.ended_at is None) for row in await body_rows(session_maker, actor)] == ended

    async def test_a_death_keeping_a_skill_leaves_the_body(
        self,
        open_link: Callable[..., LinkSocket],
        session: AsyncSession,
        session_maker: async_sessionmaker[AsyncSession],
        grant_skill: GrantSkillFactory,
        actor: str,
    ) -> None:
        held = await grant_skill(actor, proficiency=30.0)
        await seed_body(session, actor)

        async with open_link() as socket:
            assert await socket.accepted()
            await socket.send(self._death_frame(1, actor, kept_skills=[held.id]))
            assert (await socket.receive_json())["type"] == "ack"

        [row] = await body_rows(session_maker, actor)
        assert (row.ordinal, row.ended_at) == (0, None)

    async def test_a_returned_frame_leaves_the_body(
        self,
        open_link: Callable[..., LinkSocket],
        session: AsyncSession,
        session_maker: async_sessionmaker[AsyncSession],
        actor: str,
    ) -> None:
        """A return is not a death: the body walks back up with everything it had."""
        await seed_body(session, actor, slots=2, stamps=BESTED)
        before = [
            (row.ordinal, row.slots, row.ended_at, row.bested_bravest_at)
            for row in await body_rows(session_maker, actor)
        ]

        async with open_link() as socket:
            assert await socket.accepted()
            await socket.send(_returned_frame(1, actor))
            assert (await socket.receive_json())["type"] == "ack"

        after = [
            (row.ordinal, row.slots, row.ended_at, row.bested_bravest_at)
            for row in await body_rows(session_maker, actor)
        ]
        assert after == before


@pytest.fixture
def death_spies(monkeypatch: pytest.MonkeyPatch) -> dict[str, list[str]]:
    """The dying actor of every call ``api/link.py`` makes to the two death handlers, which still run."""
    calls: dict[str, list[str]] = {"schedule_backfill": [], "apply_player_death": []}
    real_backfill = backfill_service.schedule_backfill
    real_player_death = skill_service.apply_player_death

    async def spy_backfill(session: AsyncSession, world: str, death: DeathPayload) -> UUID | None:
        calls["schedule_backfill"].append(death.actor)
        return await real_backfill(session, world, death)

    async def spy_player_death(session: AsyncSession, death: DeathPayload, *, replay_key: str) -> None:
        calls["apply_player_death"].append(death.actor)
        await real_player_death(session, death, replay_key=replay_key)

    monkeypatch.setattr(backfill_service, "schedule_backfill", spy_backfill)
    monkeypatch.setattr(skill_service, "apply_player_death", spy_player_death)
    return calls


FIRST_MEDITATION_CALM = calm_bonus(proficiency_from_use_count(CALM_CREDIT_PER_MEDITATION))


async def _calm_proficiency(session: AsyncSession, actor: str) -> float | None:
    result = await session.execute(
        select(VitalCredit).where(col(VitalCredit.actor) == actor, col(VitalCredit.kind) == VitalKind.CALM)
    )
    row: VitalCredit | None = result.scalar_one_or_none()
    return None if row is None else row.proficiency


class TestMeditateFrame:
    """RFC 0006 A1: a meditation credits calm, and the calm-driven refresh rides the same reply.

    A credited meditation replies ``ack`` then ``refresh``; one a bound stops
    replies ``ack`` alone. These tests send no hello, so no run is bound and
    they exercise the per-socket fallback when no run is open: at most one
    credit per ``(actor, floor)`` per socket. The per-run bound is
    ``TestMeditateBoundPerRun``'s.
    """

    async def test_a_first_meditation_is_acked_and_answered_with_its_calm(
        self, open_link: Callable[..., LinkSocket], actor: str
    ) -> None:
        async with open_link() as socket:
            assert await socket.accepted()
            await socket.send(_meditate_frame(1, actor, floor=3, t_ms=9000))
            frames = [await socket.receive_json(), await socket.receive_json()]

        assert frames[0]["type"] == "ack"
        assert frames[0]["payload"]["seq"] == 1
        refreshes = refresh_payloads(frames)
        assert len(refreshes) == 1
        assert refreshes[0]["actor"] == actor
        assert refreshes[0]["floor"] == 3
        assert set(refreshes[0]["vitals"]) == TestVitalsDelivery.VITALS_KEYS | {"calm_bonus"}
        assert refreshes[0]["vitals"]["hp_max_bonus"] == 0.0
        assert refreshes[0]["vitals"]["will_max_bonus"] == 0.0
        assert refreshes[0]["vitals"]["mana_max_bonus"] == 0.0
        assert refreshes[0]["vitals"]["calm_bonus"] == pytest.approx(FIRST_MEDITATION_CALM)
        assert "attributes" not in refreshes[0]
        assert "verbs" not in refreshes[0]

    async def test_meditating_on_more_floors_raises_the_calm_each_frame_reports(
        self, open_link: Callable[..., LinkSocket], actor: str
    ) -> None:
        """AC1 over the wire: distinct floors each credit, so calm climbs across a descent."""
        frames: list[dict[str, Any]] = []
        async with open_link() as socket:
            assert await socket.accepted()
            for floor in (1, 2, 3):
                await socket.send(_meditate_frame(floor, actor, floor=floor, t_ms=floor * 1000))
                assert (await socket.receive_json())["type"] == "ack"
                frames.append(await socket.receive_json())

        refreshes = refresh_payloads(frames)
        assert [payload["floor"] for payload in refreshes] == [1, 2, 3]
        bonuses = [payload["vitals"]["calm_bonus"] for payload in refreshes]
        assert bonuses == sorted(bonuses)
        assert len(set(bonuses)) == len(bonuses)

    @pytest.mark.parametrize("repeat_t_ms", [9000, 12000], ids=["same_t_ms", "new_t_ms"])
    async def test_a_repeat_on_one_floor_is_acked_and_credits_nothing(
        self, open_link: Callable[..., LinkSocket], session: AsyncSession, actor: str, repeat_t_ms: int
    ) -> None:
        """The bound keys on ``(actor, floor)`` alone, so the clock cannot buy a second credit."""
        async with open_link() as socket:
            assert await socket.accepted()
            await socket.send(_meditate_frame(1, actor, floor=1, t_ms=9000))
            assert (await socket.receive_json())["type"] == "ack"
            assert (await socket.receive_json())["type"] == "refresh"
            await socket.send(_meditate_frame(2, actor, floor=1, t_ms=repeat_t_ms))
            assert (await socket.receive_json())["type"] == "ack"
            await socket.send(hello_frame(3))
            after = await socket.receive_json()

        assert after["type"] == "hello"
        assert await _calm_proficiency(session, actor) == pytest.approx(
            proficiency_from_use_count(CALM_CREDIT_PER_MEDITATION)
        )

    async def test_a_new_floor_still_credits_after_a_repeat_was_stopped(
        self, open_link: Callable[..., LinkSocket], actor: str
    ) -> None:
        async with open_link() as socket:
            assert await socket.accepted()
            await socket.send(_meditate_frame(1, actor, floor=1, t_ms=1000))
            assert (await socket.receive_json())["type"] == "ack"
            first = await socket.receive_json()
            await socket.send(_meditate_frame(2, actor, floor=1, t_ms=2000))
            assert (await socket.receive_json())["type"] == "ack"
            await socket.send(_meditate_frame(3, actor, floor=2, t_ms=3000))
            assert (await socket.receive_json())["type"] == "ack"
            second = await socket.receive_json()

        assert second["type"] == "refresh"
        assert second["payload"]["floor"] == 2
        assert second["payload"]["vitals"]["calm_bonus"] > first["payload"]["vitals"]["calm_bonus"]

    async def test_a_body_with_recorded_depth_is_told_the_floor_it_meditated_on(
        self, open_link: Callable[..., LinkSocket], actor: str
    ) -> None:
        """Since D-ASCENT gave floors stairs up, deepest-ever is no longer where the player stands."""
        async with open_link() as socket:
            assert await socket.accepted()
            await socket.send(damage_frame(1, actor, hp_pct=100.0, t_ticks=0))
            assert (await socket.receive_json())["type"] == "ack"
            await socket.send(damage_frame(2, actor, hp_pct=60.0, t_ticks=1000))
            assert (await socket.receive_json())["type"] == "ack"
            earned = await socket.receive_json()
            await socket.send(_meditate_frame(3, actor, floor=1, t_ms=2000))
            assert (await socket.receive_json())["type"] == "ack"
            meditated = await socket.receive_json()

        assert earned["payload"]["floor"] == VITALS_FLOOR
        assert meditated["payload"]["floor"] == 1
        for key in TestVitalsDelivery.VITALS_KEYS:
            assert meditated["payload"]["vitals"][key] == pytest.approx(earned["payload"]["vitals"][key])
        assert meditated["payload"]["vitals"]["hp_max_bonus"] > 0.0
        assert "calm_bonus" in meditated["payload"]["vitals"]

    @pytest.mark.parametrize("second_t_ms", [1000, 2000], ids=["replay", "fresh"])
    async def test_without_a_bound_run_a_new_socket_credits_the_same_floor_again(
        self, open_link: Callable[..., LinkSocket], actor: str, second_t_ms: int
    ) -> None:
        """With no open run the bound lives on the socket and fails open (#283's fallback).

        The oracle cannot tell a replayed frame from a fresh meditation, so both
        cost the same one extra credit per ``(actor, floor)`` per reconnect.
        """
        async with open_link() as first_socket:
            assert await first_socket.accepted()
            await first_socket.send(_meditate_frame(1, actor, floor=1, t_ms=1000))
            assert (await first_socket.receive_json())["type"] == "ack"
            first = await first_socket.receive_json()

        async with open_link() as second_socket:
            assert await second_socket.accepted()
            await second_socket.send(_meditate_frame(1, actor, floor=1, t_ms=second_t_ms))
            assert (await second_socket.receive_json())["type"] == "ack"
            second = await second_socket.receive_json()

        assert second["type"] == "refresh"
        assert second["payload"]["vitals"]["calm_bonus"] > first["payload"]["vitals"]["calm_bonus"]

    async def test_a_hello_on_a_new_socket_resends_the_persisted_calm(
        self, open_link: Callable[..., LinkSocket], actor: str
    ) -> None:
        """The figure is durable: a dropped socket loses the bound, never the growth.

        The floor this frame names is ``last_seen_floor``, which a meditation
        deliberately never advances, so it is not asserted here.
        """
        async with open_link() as first_socket:
            assert await first_socket.accepted()
            await first_socket.send(_meditate_frame(1, actor, floor=1, t_ms=1000))
            assert (await first_socket.receive_json())["type"] == "ack"
            assert (await first_socket.receive_json())["type"] == "refresh"

        async with open_link() as second_socket:
            assert await second_socket.accepted()
            await second_socket.send(hello_frame(1, actors=[actor]))
            frames = [await second_socket.receive_json(), await second_socket.receive_json()]

        assert frames[0]["type"] == "hello"
        refreshes = refresh_payloads(frames)
        assert [payload["actor"] for payload in refreshes] == [actor]
        assert refreshes[0]["vitals"]["calm_bonus"] == pytest.approx(FIRST_MEDITATION_CALM)

    async def test_a_meditate_frame_missing_its_actor_closes_the_socket(
        self, open_link: Callable[..., LinkSocket]
    ) -> None:
        """An off-contract frame is a policy violation, the same as any other."""
        async with open_link() as socket:
            assert await socket.accepted()
            await socket.send({"type": "meditate", "seq": 1, "payload": {"floor": 2, "t_ms": 9000}})

            closed = await socket.receive()

        assert closed["type"] == "websocket.close"
        assert closed["code"] == MALFORMED_FRAME_CLOSE_CODE


class TestDownedFrames:
    """RFC 0006 S2: the game reports a body downed and each panel option it takes; the oracle acks and logs.

    The meditate precedent, widened: the oracle is told a world fact so a later
    ticket can read it. A downing alone is still log-only. A panel resolution
    paid for with a skill is not (RFC 0007 A1, D-SACRIFICE): it is applied via
    ``skill_service.apply_panel_sacrifice`` before the ack, which is what the
    log line is asserted field by field rather than by substring for -- the
    other payers still change nothing. The at-least-once link can redeliver the
    same frame (a resend after a reconnect); the sacrifice is keyed on the
    frame's own content -- world, actor, floor, option, ``t_ms``, ``seq`` and
    any game-process ``epoch`` -- so a redelivery drains the skill once, not
    once per delivery, and a ``seq`` that collides with an earlier payment
    after a game process restart is not mistaken for that earlier payment
    (RFC 0007 review #4, #335).
    """

    NUMERIC_FIELDS: ClassVar[set[str]] = {
        "floor",
        "hp_max",
        "cost",
        "exhaustion_cleared",
        "exhaustion_residue",
        "downing_ordinal",
    }
    PLAIN_STRING_FIELDS: ClassVar[set[str]] = {"option", "outcome", "paid_with"}
    LOGGED_FRAMES: ClassVar[list[tuple[str, str, tuple[str, ...]]]] = [
        (
            "14_meditate.json",
            "link_meditate_reported",
            ("actor", "floor", "exhaustion_cleared", "exhaustion_residue"),
        ),
        (
            "23_downed.json",
            "link_downed_reported",
            ("actor", "floor", "downed_by", "hp_max", "downing_ordinal"),
        ),
        (
            "25_panel_struggle.json",
            "link_panel_resolved_reported",
            ("actor", "floor", "option", "outcome", "cost", "hp_max"),
        ),
        (
            "33_panel_paid_with_hp_max.json",
            "link_panel_resolved_reported",
            ("actor", "floor", "option", "outcome", "cost", "hp_max", "paid_with"),
        ),
        (
            "34_panel_paid_with_skill.json",
            "link_panel_resolved_reported",
            ("actor", "floor", "option", "outcome", "cost", "hp_max", "paid_with", "skill_id"),
        ),
    ]

    async def test_a_downed_frame_is_acked(self, open_link: Callable[..., LinkSocket]) -> None:
        async with open_link() as socket:
            assert await socket.accepted()
            await socket.send(golden_frame("23_downed.json", 1))

            reply = await socket.receive_json()

        assert reply["type"] == "ack"
        assert reply["payload"]["seq"] == 1

    async def test_a_panel_resolved_frame_is_acked(self, open_link: Callable[..., LinkSocket]) -> None:
        async with open_link() as socket:
            assert await socket.accepted()
            await socket.send(golden_frame("25_panel_struggle.json", 1))

            reply = await socket.receive_json()

        assert reply["type"] == "ack"
        assert reply["payload"]["seq"] == 1

    async def test_a_panel_resolved_paid_with_a_skill_lowers_that_skills_proficiency(
        self, open_link: Callable[..., LinkSocket], session: AsyncSession, grant_skill: GrantSkillFactory
    ) -> None:
        await grant_skill("player:1", id="skill:answering-step", proficiency=50.0)

        async with open_link() as socket:
            assert await socket.accepted()
            await socket.send(golden_frame("34_panel_paid_with_skill.json", 1))
            assert (await socket.receive_json())["type"] == "ack"

        session.expire_all()
        result = await session.execute(select(GrantedSkill).where(col(GrantedSkill.id) == "skill:answering-step"))
        assert result.scalar_one().proficiency == pytest.approx(45.0)

    async def test_a_panel_resolved_paid_with_hp_max_changes_no_proficiency(
        self, open_link: Callable[..., LinkSocket], session: AsyncSession, grant_skill: GrantSkillFactory
    ) -> None:
        await grant_skill("player:1", id="skill:untouched-by-hp-max", proficiency=50.0)

        async with open_link() as socket:
            assert await socket.accepted()
            await socket.send(golden_frame("33_panel_paid_with_hp_max.json", 1))
            assert (await socket.receive_json())["type"] == "ack"

        session.expire_all()
        result = await session.execute(select(GrantedSkill).where(col(GrantedSkill.id) == "skill:untouched-by-hp-max"))
        assert result.scalar_one().proficiency == pytest.approx(50.0)

    async def test_a_panel_resolved_paid_with_a_scar_changes_no_proficiency(
        self, open_link: Callable[..., LinkSocket], session: AsyncSession, grant_skill: GrantSkillFactory
    ) -> None:
        await grant_skill("player:1", id="skill:untouched-by-scar", proficiency=50.0)

        async with open_link() as socket:
            assert await socket.accepted()
            await socket.send(golden_frame("35_panel_paid_with_scar.json", 1))
            assert (await socket.receive_json())["type"] == "ack"

        session.expire_all()
        result = await session.execute(select(GrantedSkill).where(col(GrantedSkill.id) == "skill:untouched-by-scar"))
        assert result.scalar_one().proficiency == pytest.approx(50.0)

    async def test_a_panel_resolved_with_no_paid_with_changes_no_proficiency(
        self, open_link: Callable[..., LinkSocket], session: AsyncSession, grant_skill: GrantSkillFactory
    ) -> None:
        """An absent `paid_with` means the ceiling paid (RFC 0007 S1), the same as an explicit `hp_max`."""
        await grant_skill("player:1", id="skill:untouched-by-struggle", proficiency=50.0)

        async with open_link() as socket:
            assert await socket.accepted()
            await socket.send(golden_frame("25_panel_struggle.json", 1))
            assert (await socket.receive_json())["type"] == "ack"

        session.expire_all()
        result = await session.execute(
            select(GrantedSkill).where(col(GrantedSkill.id) == "skill:untouched-by-struggle")
        )
        assert result.scalar_one().proficiency == pytest.approx(50.0)

    async def test_a_replayed_panel_resolved_frame_drains_the_skill_once_even_across_a_reconnect(
        self, open_link: Callable[..., LinkSocket], session: AsyncSession, grant_skill: GrantSkillFactory
    ) -> None:
        await grant_skill("player:1", id="skill:answering-step", proficiency=50.0)

        async with open_link() as socket:
            assert await socket.accepted()
            await socket.send(golden_frame("34_panel_paid_with_skill.json", 1))
            assert (await socket.receive_json())["type"] == "ack"

        # A reconnect: a fresh socket, but the game resends the same seq it
        # never saw acked from its own side of the drop.
        async with open_link() as socket:
            assert await socket.accepted()
            await socket.send(golden_frame("34_panel_paid_with_skill.json", 1))
            assert (await socket.receive_json())["type"] == "ack"

        session.expire_all()
        result = await session.execute(select(GrantedSkill).where(col(GrantedSkill.id) == "skill:answering-step"))
        assert result.scalar_one().proficiency == pytest.approx(45.0)

    async def test_two_distinct_panel_resolved_payments_for_the_same_skill_both_drain(
        self, open_link: Callable[..., LinkSocket], session: AsyncSession, grant_skill: GrantSkillFactory
    ) -> None:
        await grant_skill("player:1", id="skill:answering-step", proficiency=50.0)

        async with open_link() as socket:
            assert await socket.accepted()
            await socket.send(golden_frame("34_panel_paid_with_skill.json", 1))
            assert (await socket.receive_json())["type"] == "ack"
            await socket.send(golden_frame("34_panel_paid_with_skill.json", 2))
            assert (await socket.receive_json())["type"] == "ack"

        session.expire_all()
        result = await session.execute(select(GrantedSkill).where(col(GrantedSkill.id) == "skill:answering-step"))
        assert result.scalar_one().proficiency == pytest.approx(40.0)

    async def test_two_panel_resolved_frames_sharing_a_seq_after_a_game_restart_both_drain(
        self, open_link: Callable[..., LinkSocket], session: AsyncSession, grant_skill: GrantSkillFactory
    ) -> None:
        """A game process restart resets its in-memory `seq` counter to 1
        (game/net/link_buffer.gd), so a second frame that happens to share a
        `seq` with an earlier payment is a distinct real payment, not a
        replay, as long as its own content -- here `t_ms` -- differs."""
        await grant_skill("player:1", id="skill:answering-step", proficiency=50.0)

        async with open_link() as socket:
            assert await socket.accepted()
            await socket.send(golden_frame("34_panel_paid_with_skill.json", 1))
            assert (await socket.receive_json())["type"] == "ack"

        # A restart, not a reconnect: seq starts back at 1, but t_ms is a
        # fresh process's own low tick count, not the prior process's.
        async with open_link() as socket:
            assert await socket.accepted()
            await socket.send(golden_frame("34_panel_paid_with_skill.json", 1, t_ms=100))
            assert (await socket.receive_json())["type"] == "ack"

        session.expire_all()
        result = await session.execute(select(GrantedSkill).where(col(GrantedSkill.id) == "skill:answering-step"))
        assert result.scalar_one().proficiency == pytest.approx(40.0)

    @staticmethod
    async def _proficiency(session: AsyncSession, skill_id: str) -> float:
        session.expire_all()
        result = await session.execute(select(GrantedSkill).where(col(GrantedSkill.id) == skill_id))
        granted: GrantedSkill = result.scalar_one()
        return granted.proficiency

    async def test_a_panel_resolved_frame_resent_on_a_second_connection_before_its_own_hello_drains_once(
        self, open_link: Callable[..., LinkSocket], session: AsyncSession, grant_skill: GrantSkillFactory
    ) -> None:
        """The death test's twin: the resend is the new socket's first frame, ahead of any hello (#335)."""
        await grant_skill("player:1", id="skill:answering-step", proficiency=50.0)

        async with open_link() as socket:
            assert await socket.accepted()
            await socket.send(golden_frame("34_panel_paid_with_skill.json", 1, epoch="epoch-a"))
            assert (await socket.receive_json())["type"] == "ack"

        async with open_link() as socket:
            assert await socket.accepted()
            # No hello on this socket at all: the resend is the first frame.
            await socket.send(golden_frame("34_panel_paid_with_skill.json", 1, epoch="epoch-a"))
            assert (await socket.receive_json())["type"] == "ack"

        assert await self._proficiency(session, "skill:answering-step") == pytest.approx(45.0)

    async def test_a_panel_resolved_frame_resent_after_an_oracle_restart_drains_once(
        self, open_link: Callable[..., LinkSocket], session: AsyncSession, grant_skill: GrantSkillFactory
    ) -> None:
        """The dedup claim is a Postgres row that `link_service.reset()` does not touch (#335)."""
        await grant_skill("player:1", id="skill:answering-step", proficiency=50.0)

        async with open_link() as socket:
            assert await socket.accepted()
            await socket.send(golden_frame("34_panel_paid_with_skill.json", 1, epoch="epoch-a"))
            assert (await socket.receive_json())["type"] == "ack"

        link_service.reset()

        async with open_link() as socket:
            assert await socket.accepted()
            await socket.send(golden_frame("34_panel_paid_with_skill.json", 1, epoch="epoch-a"))
            assert (await socket.receive_json())["type"] == "ack"

        assert await self._proficiency(session, "skill:answering-step") == pytest.approx(45.0)

    async def test_two_panel_resolved_payments_identical_but_for_their_epoch_both_drain(
        self, open_link: Callable[..., LinkSocket], session: AsyncSession, grant_skill: GrantSkillFactory
    ) -> None:
        """Same seq, same content, even the same `t_ms`: only the epoch says a
        restarted process sent the second, and that is enough for two drains (#335)."""
        await grant_skill("player:1", id="skill:answering-step", proficiency=50.0)

        async with open_link() as socket:
            assert await socket.accepted()
            await socket.send(golden_frame("34_panel_paid_with_skill.json", 1, epoch="epoch-a"))
            assert (await socket.receive_json())["type"] == "ack"

        async with open_link() as socket:
            assert await socket.accepted()
            await socket.send(golden_frame("34_panel_paid_with_skill.json", 1, epoch="epoch-b"))
            assert (await socket.receive_json())["type"] == "ack"

        assert await self._proficiency(session, "skill:answering-step") == pytest.approx(40.0)

    async def test_a_panel_resolved_naming_a_skill_the_actor_does_not_hold_is_acked_and_changes_nothing(
        self, open_link: Callable[..., LinkSocket], session: AsyncSession
    ) -> None:
        async with open_link() as socket:
            assert await socket.accepted()
            await socket.send(golden_frame("34_panel_paid_with_skill.json", 1))
            reply = await socket.receive_json()

        assert reply["type"] == "ack"
        session.expire_all()
        result = await session.execute(select(GrantedSkill).where(col(GrantedSkill.id) == "skill:answering-step"))
        assert result.scalar_one_or_none() is None

    async def test_neither_frame_schedules_a_backfill(
        self, open_link: Callable[..., LinkSocket], session: AsyncSession
    ) -> None:
        """Downed is not death: the persona is still standing, so nothing is queued to replace it.

        The actor is overridden to the id shape a death *would* schedule for,
        so a job appearing could only mean the frame was mistaken for a death.
        """
        floor = await generate_floor(session, settings.world_id, 2, seed_for_world(settings.world_id))
        dead = floor.personas[0]

        async with open_link() as socket:
            assert await socket.accepted()
            await socket.send(golden_frame("23_downed.json", 1, actor=f"npc:{dead.id}"))
            assert (await socket.receive_json())["type"] == "ack"
            await socket.send(golden_frame("25_panel_struggle.json", 2, actor=f"npc:{dead.id}"))
            assert (await socket.receive_json())["type"] == "ack"
        await backfill_service.drain_jobs()

        session.expire_all()
        result = await session.execute(select(func.count()).select_from(BackfillJob))
        assert int(result.scalar_one()) == 0

    async def test_a_panel_option_outside_the_set_closes_the_socket(
        self, open_link: Callable[..., LinkSocket]
    ) -> None:
        """An off-contract frame is a policy violation, the same as any other."""
        async with open_link() as socket:
            assert await socket.accepted()
            await socket.send(link_message_fixture("invalid", "24_panel_option_outside_the_set.json"))

            closed = await socket.receive()

        assert closed["type"] == "websocket.close"
        assert closed["code"] == MALFORMED_FRAME_CLOSE_CODE

    async def test_a_panel_resolved_frame_with_no_paid_with_logs_a_null_payer_and_no_skill_id(
        self, open_link: Callable[..., LinkSocket], caplog: pytest.LogCaptureFixture
    ) -> None:
        async with open_link() as socket:
            assert await socket.accepted()
            with caplog.at_level(logging.INFO, logger="isekai_oracle.api.link"):
                await socket.send(golden_frame("25_panel_struggle.json", 1))
                assert (await socket.receive_json())["type"] == "ack"

        records = [record for record in caplog.records if record.message == "link_panel_resolved_reported"]
        assert len(records) == 1
        record = records[0]
        assert record.__dict__["paid_with"] is None
        assert "skill_id" not in record.__dict__

    async def test_a_panel_resolved_paid_with_a_scar_logs_no_skill_id(
        self, open_link: Callable[..., LinkSocket], caplog: pytest.LogCaptureFixture
    ) -> None:
        async with open_link() as socket:
            assert await socket.accepted()
            with caplog.at_level(logging.INFO, logger="isekai_oracle.api.link"):
                await socket.send(golden_frame("35_panel_paid_with_scar.json", 1))
                assert (await socket.receive_json())["type"] == "ack"

        records = [record for record in caplog.records if record.message == "link_panel_resolved_reported"]
        assert len(records) == 1
        assert "skill_id" not in records[0].__dict__

    @pytest.mark.parametrize(("name", "event", "fields"), LOGGED_FRAMES)
    async def test_a_reported_frame_logs_its_own_payload(
        self,
        open_link: Callable[..., LinkSocket],
        caplog: pytest.LogCaptureFixture,
        name: str,
        event: str,
        fields: tuple[str, ...],
    ) -> None:
        """The three report frames share one dispatch helper, so all three are pinned here together."""
        payload = link_message_fixture("valid", name)["payload"]
        assert isinstance(payload, dict)

        async with open_link() as socket:
            assert await socket.accepted()
            with caplog.at_level(logging.INFO, logger="isekai_oracle.api.link"):
                await socket.send(golden_frame(name, 1))
                assert (await socket.receive_json())["type"] == "ack"

        records = [record for record in caplog.records if record.message == event]
        assert len(records) == 1, f"{name} logged {len(records)} {event} records"
        record = records[0]
        assert logged_text(record, "world") == settings.world_id
        for field in fields:
            if field in self.NUMERIC_FIELDS:
                assert logged_number(record, field) == payload[field]
            else:
                assert logged_text(record, field) == payload[field]
            if field in self.PLAIN_STRING_FIELDS:
                # A StrEnum member would satisfy logged_text and still reach a
                # log consumer as "DownedOption.STRUGGLE"; this pins the value.
                assert type(record.__dict__[field]) is str


class TestWorldShapedFrames:
    """RFC 0012 proposal S4: the game reports the cells one ``shape`` effect wrote; the oracle logs and acks.

    Not an Event: the frame never reaches ingest, credit or motif detection, so
    it leaves no ``VitalCredit`` change and no grant. It is folded into the
    run's record as a claimed count (A8) only when a run is open; with none, as
    here, it claims no ``IngestedEvent`` row either. Nothing emits it yet; the
    fold itself is ``test_run_shaped.py``'s.
    """

    NUMERIC_FIELDS: ClassVar[tuple[str, ...]] = ("floor", "cell_count", "t_ticks")

    @staticmethod
    async def _count(session: AsyncSession, model: type[IngestedEvent | VitalCredit | GrantedSkill]) -> int:
        session.expire_all()
        result = await session.execute(select(func.count()).select_from(model))
        return int(result.scalar_one())

    async def test_a_world_shaped_frame_is_acked_with_its_own_seq(self, open_link: Callable[..., LinkSocket]) -> None:
        frame = world_shaped_frame()

        async with open_link() as socket:
            assert await socket.accepted()
            await socket.send(frame)

            reply = await socket.receive_json()

        assert reply["type"] == "ack"
        assert reply["payload"]["seq"] == frame["seq"]

    async def test_it_logs_its_own_payload_with_the_plain_type_string(
        self, open_link: Callable[..., LinkSocket]
    ) -> None:
        frame = world_shaped_frame()
        payload = frame["payload"]
        assert isinstance(payload, dict)

        with capture_logs(logging.getLogger(LINK_LOGGER), logging.INFO) as records:
            async with open_link() as socket:
                assert await socket.accepted()
                await socket.send(frame)
                assert (await socket.receive_json())["type"] == "ack"

        reported = [record for record in records if record.getMessage() == "link_world_shaped_reported"]
        assert len(reported) == 1
        record = reported[0]
        assert record.levelno == logging.INFO
        assert logged_text(record, "world") == settings.world_id
        assert logged_text(record, "actor") == payload["actor"]
        assert logged_text(record, "epoch") == payload["epoch"]
        # The plain string, not the StrEnum member a log consumer would read as Python.
        assert type(record.__dict__["damage_type"]) is str
        assert record.__dict__["damage_type"] == payload["damage_type"]
        for field in self.NUMERIC_FIELDS:
            assert logged_number(record, field) == payload[field]
        assert "link_unexpected_frame" not in logged_events(records)

    async def test_a_frame_without_epoch_logs_none(self, open_link: Callable[..., LinkSocket]) -> None:
        frame = link_message_fixture("valid", "63_world_shaped_without_epoch.json")

        with capture_logs(logging.getLogger(LINK_LOGGER), logging.INFO) as records:
            async with open_link() as socket:
                assert await socket.accepted()
                await socket.send(frame)
                assert (await socket.receive_json())["type"] == "ack"

        [record] = [record for record in records if record.getMessage() == "link_world_shaped_reported"]
        assert "epoch" not in record.__dict__

    async def test_it_ingests_nothing_credits_nothing_and_grants_nothing(
        self, open_link: Callable[..., LinkSocket], session: AsyncSession
    ) -> None:
        before = [await self._count(session, model) for model in (IngestedEvent, VitalCredit, GrantedSkill)]

        async with open_link() as socket:
            assert await socket.accepted()
            first = world_shaped_frame()
            await socket.send(first)
            assert (await socket.receive_json())["type"] == "ack"
            second = world_shaped_frame(cell_count=0)
            second["seq"] = 28
            await socket.send(second)
            reply = await socket.receive_json()

        assert reply == {"type": "ack", "seq": reply["seq"], "payload": {"seq": 28}}
        after = [await self._count(session, model) for model in (IngestedEvent, VitalCredit, GrantedSkill)]
        assert after == before

    async def test_a_negative_cell_count_closes_the_socket(self, open_link: Callable[..., LinkSocket]) -> None:
        """An off-contract frame is a policy violation, the same as any other."""
        async with open_link() as socket:
            assert await socket.accepted()
            await socket.send(link_message_fixture("invalid", "91_world_shaped_cell_count_negative.json"))

            closed = await socket.receive()

        assert closed["type"] == "websocket.close"
        assert closed["code"] == MALFORMED_FRAME_CLOSE_CODE


class TestRefreshFrame:
    """A refresh only ever flows oracle-to-game, matching ``grant``'s own direction rule."""

    async def test_a_refresh_from_the_game_is_dropped_rather_than_acted_on(
        self, open_link: Callable[..., LinkSocket], caplog: pytest.LogCaptureFixture
    ) -> None:
        async with open_link() as socket:
            assert await socket.accepted()
            with caplog.at_level(logging.WARNING, logger="isekai_oracle.api.link"):
                await socket.send({"type": "refresh", "seq": 1, "payload": {"floor": 2}})
                await socket.send(hello_frame(2))
                # The hello's own reply is what proves the refresh was dropped
                # rather than closing the connection under it.
                reply = await socket.receive_json()

        assert reply["type"] == "hello"
        assert "link_unexpected_frame" in caplog.text

    async def test_a_floor_due_for_a_refresh_is_pushed_alongside_the_next_ack(
        self, open_link: Callable[..., LinkSocket], actor: str
    ) -> None:
        """Nothing pushes unsolicited, so delivery rides the next inbound frame's reply."""
        link_service.mark_refresh_due(4)

        async with open_link() as socket:
            assert await socket.accepted()
            await socket.send(_event_frame(1, actor))
            frames = [await socket.receive_json(), await socket.receive_json()]

        refreshes = refresh_payloads(frames)
        assert [payload["floor"] for payload in refreshes] == [4]

    async def test_a_refresh_is_not_pushed_twice(self, open_link: Callable[..., LinkSocket], actor: str) -> None:
        link_service.mark_refresh_due(4)

        async with open_link() as socket:
            assert await socket.accepted()
            await socket.send(_event_frame(1, actor))
            assert (await socket.receive_json())["type"] == "ack"
            assert (await socket.receive_json())["type"] == "refresh"
            await socket.send(_event_frame(2, actor, t_ticks=1000))
            second = await socket.receive_json()

        assert second["type"] == "ack"


class TestGrantsReachTheViewer:
    """The same dispatch that writes a grant into the socket also fans it out (C5).

    Spied rather than driven through a second real connection: the SSE route
    and this suite's ``LinkSocket`` would need two different transports, and
    what is being pinned here is that the link's dispatch path calls the
    fan-out at all -- ``test_stream_api`` owns what the stream then does with
    it.
    """

    async def test_a_dispatched_grant_is_broadcast_to_the_actors_stream(
        self,
        open_link: Callable[..., LinkSocket],
        session: AsyncSession,
        actor: str,
        grant_skill: GrantSkillFactory,
        monkeypatch: pytest.MonkeyPatch,
    ) -> None:
        broadcasts: list[tuple[str, str, dict[str, Any]]] = []
        monkeypatch.setattr(
            stream_service,
            "broadcast",
            lambda name, event, payload: broadcasts.append((name, event, payload)),
        )
        await grant_skill(actor, id="skill:tide-step", motif_id="crowd_intimidate")

        async with open_link() as socket:
            assert await socket.accepted()
            await socket.send(_event_frame(1, actor))
            await socket.receive_json()
            await socket.receive_json()

        assert [(name, event) for name, event, _payload in broadcasts] == [(actor, "grant")]
        payload = broadcasts[0][2]
        assert payload["actor"] == actor
        assert payload["skill"]["id"] == "skill:tide-step"

    async def test_an_evolutions_grant_dispatch_does_not_rebroadcast_it(
        self,
        open_link: Callable[..., LinkSocket],
        session: AsyncSession,
        actor: str,
        grant_skill: GrantSkillFactory,
        monkeypatch: pytest.MonkeyPatch,
    ) -> None:
        """Regression guard: an evolution reaches the tree viewer exactly once.

        ``invention.service._grant`` broadcasts an evolved skill as 'evolution'
        the moment it commits. ``link_service._grants()`` carries no generation
        filter, so the same still-undelivered row is exactly what the next
        ``hello`` frame's ``send_grants`` picks up -- this drives that real
        sequence end to end, not just each broadcast site in isolation.
        """
        broadcasts: list[tuple[str, str, dict[str, Any]]] = []
        monkeypatch.setattr(
            stream_service,
            "broadcast",
            lambda name, event, payload: broadcasts.append((name, event, payload)),
        )
        monkeypatch.setattr(check, "check_balance", lambda *_a, **_k: verdict(ACCEPTED, 0.01))
        monkeypatch.setattr(
            service,
            "default_model_client",
            lambda: StubClient(json.dumps(make_skill_doc(None, name="Evolved Step"))),
        )
        parent = await grant_skill(actor, id="skill:evolve-parent")

        await service.enqueue_evolution(session, parent, _fire(actor))
        await service.drain_jobs()

        assert [(name, event) for name, event, _payload in broadcasts] == [(actor, "evolution")]
        evolved_id = broadcasts[0][2]["skill"]["id"]

        async with open_link() as socket:
            assert await socket.accepted()
            await socket.send(hello_frame(1, actors=[actor]))
            with contextlib.suppress(TimeoutError):
                while True:
                    await socket.receive_json()

        assert (actor, "grant", evolved_id) not in [
            (name, event, payload["skill"]["id"]) for name, event, payload in broadcasts
        ]


def _spy_on_offer_drains(monkeypatch: pytest.MonkeyPatch) -> list[None]:
    """Record every offer drain the link makes, so a test can wait out one it must not race (#609).

    A hello's reply is followed by its own drain, and an offer marked ready
    before that drain finishes rides the hello rather than the frame under test.
    Left to the caller: the real drain still runs, so the spy changes nothing it
    observes.
    """
    drains: list[None] = []
    take_ready_offers = link_service.take_ready_offers

    def spy(actors: Iterable[str]) -> list[link_service.OfferReady]:
        drains.append(None)
        return take_ready_offers(actors)

    monkeypatch.setattr(link_service, "take_ready_offers", spy)
    return drains


async def _await_drains(drains: list[None], count: int) -> None:
    """Spin until the link has drained offers ``count`` times (see ``_spy_on_offer_drains``)."""
    async with asyncio.timeout(5):
        while len(drains) < count:
            await asyncio.sleep(0)


async def _grant_frame_for(socket: LinkSocket, skill_id: str, *, within: int = 4) -> dict[str, Any]:
    """The ``grant`` frame naming ``skill_id`` among the next ``within`` frames (#614).

    Selected by payload rather than by position: the drain that answers an
    ``offer_choice`` also carries any other undispatched grant owed to a hosted
    actor, ordered by row id, so "ack then grant" is not a safe assumption.
    Fails naming the frame types it saw, rather than a bare timeout.
    """
    seen: list[str] = []
    try:
        for _ in range(within):
            frame = await socket.receive_json()
            if frame["type"] == "grant" and frame["payload"]["skill"]["id"] == skill_id:
                return frame
            seen.append(frame["type"])
    except TimeoutError:
        pass
    pytest.fail(f"no grant frame for {skill_id!r} in the next {within} frames; saw {seen}")


def _grant_when_resolved(
    monkeypatch: pytest.MonkeyPatch, grant_skill: GrantSkillFactory, owner: str, picked: str
) -> None:
    """Make ``resolve_offer_choice`` commit a ``GrantedSkill`` for ``owner``, as a real pick does, with no model."""

    async def resolve(*_args: object, **_kwargs: object) -> None:
        await grant_skill(owner, id=picked, motif_id="crowd_intimidate")

    monkeypatch.setattr(offer_service, "resolve_offer_choice", resolve)


IDLE_OFFER_NAME = "Idle Offer Step"
PICKED_SKILL_ID = "skill:picked"
PICKED_OFFER_ID = "offer:link-15"
IDLE_OFFER_ID = "offer:link-16"
DISPATCHED_GRANT_OFFER_ID = "offer:link-17"


class TestOfferFrames:
    """The level-up trio over the socket (#141).

    What matters here is the timing, not the invention: an ``offer_request`` is
    acked on the frame it arrived on, and the answer rides a later frame the way
    a refresh does. Blocking the reply on a model call would stall every other
    frame on the game's one socket (D-SPLIT).
    """

    @staticmethod
    def _request_frame(seq: int, actor: str, offer_id: str, *, prefetch: bool = False) -> dict[str, Any]:
        return {
            "type": "offer_request",
            "seq": seq,
            "payload": {"actor": actor, "level": 3, "offer_id": offer_id, "prefetch": prefetch},
        }

    @staticmethod
    def _choice_frame(seq: int, offer_id: str, skill_id: str | None = None) -> dict[str, Any]:
        """An ``offer_choice``: the named skill, or a decline when ``skill_id`` is ``None``."""
        payload: dict[str, Any] = {"offer_id": offer_id}
        if skill_id is None:
            payload["declined"] = True
        else:
            payload["skill_id"] = skill_id
        return {"type": "offer_choice", "seq": seq, "payload": payload}

    async def test_an_offer_request_is_acked_without_waiting_for_the_invention(
        self, open_link: Callable[..., LinkSocket], actor: str, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        held = asyncio.Event()

        async def never_returns(*_args: object, **_kwargs: object) -> None:
            await held.wait()

        monkeypatch.setattr(offer_service, "ask_offer", never_returns)

        async with open_link() as socket:
            assert await socket.accepted()
            await socket.send(self._request_frame(1, actor, "offer:link-1"))
            reply = await socket.receive_json()
            held.set()

        assert reply["type"] == "ack"
        assert reply["payload"]["seq"] == 1

    async def test_a_ready_offer_rides_the_next_frame(self, open_link: Callable[..., LinkSocket], actor: str) -> None:
        skill = make_skill_doc(None)
        link_service.mark_offer_ready("offer:link-2", [Skill.model_validate(skill)], actor=actor, exhausted=False)

        async with open_link() as socket:
            assert await socket.accepted()
            await socket.send(_event_frame(1, actor))
            frames = [await socket.receive_json(), await socket.receive_json()]

        offers = [frame for frame in frames if frame["type"] == "offer"]
        assert [frame["payload"]["offer_id"] for frame in offers] == ["offer:link-2"]
        assert [candidate["id"] for candidate in offers[0]["payload"]["candidates"]] == [skill["id"]]
        assert offers[0]["payload"]["exhausted"] is False

    async def test_a_ready_offer_is_delivered_on_an_ack_the_game_sends_while_idle(
        self, open_link: Callable[..., LinkSocket], actor: str, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        """The poll (#609): a menu that is listening sends nothing else, so an ack is the way in."""
        skill = make_skill_doc(None)
        drains = _spy_on_offer_drains(monkeypatch)

        async with open_link() as socket:
            assert await socket.accepted()
            await socket.send(hello_frame(1, actors=[actor]))
            hello = await socket.receive_json()
            assert hello["type"] == "hello"
            # The hello's own reply is followed by its drain, so wait for that to finish
            # before the offer is ready: otherwise it rides the hello, not the ack.
            await _await_drains(drains, 1)
            link_service.mark_offer_ready("offer:link-8", [Skill.model_validate(skill)], actor=actor, exhausted=False)
            await socket.send({"type": "ack", "seq": 2, "payload": {"seq": hello["seq"]}})
            reply = await socket.receive_json()

        assert reply["type"] == "offer"
        assert reply["payload"]["offer_id"] == "offer:link-8"
        assert [candidate["id"] for candidate in reply["payload"]["candidates"]] == [skill["id"]]
        assert reply["payload"]["exhausted"] is False

    async def test_an_ack_with_no_offer_ready_sends_nothing(
        self, open_link: Callable[..., LinkSocket], actor: str
    ) -> None:
        async with open_link() as socket:
            assert await socket.accepted()
            await socket.send({"type": "ack", "seq": 1, "payload": {"seq": 1}})
            await socket.send(_event_frame(2, actor))
            reply = await socket.receive_json()

        assert reply["type"] == "ack"
        assert reply["payload"]["seq"] == 2

    async def test_an_offer_drained_by_an_ack_is_not_delivered_again(
        self, open_link: Callable[..., LinkSocket], actor: str, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        drains = _spy_on_offer_drains(monkeypatch)

        async with open_link() as socket:
            assert await socket.accepted()
            await socket.send(hello_frame(1, actors=[actor]))
            hello = await socket.receive_json()
            assert hello["type"] == "hello"
            await _await_drains(drains, 1)
            link_service.mark_offer_ready("offer:link-9", [], actor=actor, exhausted=True)
            await socket.send({"type": "ack", "seq": 2, "payload": {"seq": hello["seq"]}})
            first = await socket.receive_json()
            await socket.send(_event_frame(3, actor))
            second = await socket.receive_json()

        assert first["type"] == "offer"
        assert second["type"] == "ack"

    @staticmethod
    async def _request_offer_in_flight(
        socket: LinkSocket,
        actor: str,
        monkeypatch: pytest.MonkeyPatch,
        *,
        offer_id: str,
        client: ModelClient,
    ) -> dict[str, Any]:
        """Request an offer on an accepted ``socket``, its candidate served by ``client``, and leave it in flight.

        The real collection path, one candidate (``actor`` is banked on one
        motif, so ``actor`` must be fresh). Sends ``offer_request`` (seq 1) and a
        barrier ``event`` (seq 2) and returns the barrier's ``ack``: the handler
        is serial, so it proves ``request_offer`` returned and the collection
        exists. Nothing is drained. The bank row is committed in a session of
        its own, so the caller's session is not a parameter.
        """
        patch_accepting_balance(monkeypatch)
        monkeypatch.setattr(service, "default_model_client", lambda *_a, **_kw: client)
        async with db_session.async_session_maker() as session:
            await seed_bank_row(session, actor, DODGE_THEN_STRIKE, score=9.0)

        await socket.send(TestOfferFrames._request_frame(1, actor, offer_id))
        assert (await socket.receive_json())["type"] == "ack"
        await socket.send(_event_frame(2, actor))
        barrier = await socket.receive_json()
        assert barrier["type"] == "ack"
        return barrier

    async def _offer_ready_while_idle(
        self,
        socket: LinkSocket,
        actor: str,
        monkeypatch: pytest.MonkeyPatch,
        *,
        offer_id: str,
    ) -> dict[str, Any]:
        """Request an offer on an accepted ``socket`` and let its collection finish with the game idle.

        The real collection path, model stubbed to invent ``IDLE_OFFER_NAME``. Sends ``offer_request`` (seq 1)
        and a barrier ``event`` (seq 2), then drains the invention jobs and the
        offer collection; returns the barrier's ``ack``, which a poll ``ack``
        names to claim the offer.
        """
        client = StubClient(json.dumps(make_skill_doc(None, name=IDLE_OFFER_NAME)))
        barrier = await self._request_offer_in_flight(socket, actor, monkeypatch, offer_id=offer_id, client=client)
        await service.drain_jobs()
        await offer_service.drain_offers()
        return barrier

    async def test_an_offer_whose_collection_finishes_while_idle_rides_the_next_ack(
        self,
        open_link: Callable[..., LinkSocket],
        actor: str,
        monkeypatch: pytest.MonkeyPatch,
    ) -> None:
        """The real collection path, model stubbed: nothing pushes, so the game's poll ack carries the offer."""
        async with open_link() as socket:
            assert await socket.accepted()
            barrier = await self._offer_ready_while_idle(socket, actor, monkeypatch, offer_id="offer:link-10")
            await socket.send({"type": "ack", "seq": 3, "payload": {"seq": barrier["seq"]}})
            reply = await socket.receive_json()

        assert reply["type"] == "offer"
        assert reply["payload"]["offer_id"] == "offer:link-10"
        assert [candidate["name"] for candidate in reply["payload"]["candidates"]] == [IDLE_OFFER_NAME]
        assert reply["payload"]["exhausted"] is False

    async def test_an_exhausted_offer_is_delivered_too(self, open_link: Callable[..., LinkSocket], actor: str) -> None:
        """An empty offer is an answer, so the game's canned fallback knows to run."""
        link_service.mark_offer_ready("offer:link-3", [], actor=actor, exhausted=True)

        async with open_link() as socket:
            assert await socket.accepted()
            await socket.send(hello_frame(1, actors=[actor]))
            frames = [await socket.receive_json(), await socket.receive_json()]

        offers = [frame for frame in frames if frame["type"] == "offer"]
        assert [frame["payload"]["exhausted"] for frame in offers] == [True]
        assert offers[0]["payload"]["candidates"] == []

    async def test_an_offer_request_from_a_non_player_is_answered_exhausted_through_the_real_gate(
        self, open_link: Callable[..., LinkSocket], session: AsyncSession
    ) -> None:
        """#879: the real ``request_offer`` refuses an enemy and the game gets the exhausted frame it falls back on."""
        refused = "enemy:room:1:0:0"
        async with open_link() as socket:
            assert await socket.accepted()
            await socket.send(self._request_frame(1, refused, "offer:link-gate-1"))
            ack = await socket.receive_json()
            reply = await socket.receive_json()

        assert ack["type"] == "ack"
        assert reply["type"] == "offer"
        assert reply["payload"]["offer_id"] == "offer:link-gate-1"
        assert reply["payload"]["exhausted"] is True
        assert reply["payload"]["candidates"] == []
        assert await _offer_job_ids(session, "offer:link-gate-1") == []

    async def test_a_ready_offer_is_not_delivered_twice(
        self, open_link: Callable[..., LinkSocket], actor: str
    ) -> None:
        link_service.mark_offer_ready("offer:link-4", [], actor=actor, exhausted=True)

        async with open_link() as socket:
            assert await socket.accepted()
            await socket.send(_event_frame(1, actor))
            assert (await socket.receive_json())["type"] == "ack"
            assert (await socket.receive_json())["type"] == "offer"
            await socket.send(_event_frame(2, actor, t_ticks=1000))
            second = await socket.receive_json()

        assert second["type"] == "ack"

    async def test_a_hello_drain_claims_only_its_own_actors_offers(
        self, open_link: Callable[..., LinkSocket], actor_factory: Callable[[], str]
    ) -> None:
        """A second player's offer must not be carried, and lost, by the first player's socket (#613)."""
        mine, theirs = actor_factory(), actor_factory()
        link_service.mark_offer_ready("offer:link-11", [], actor=mine, exhausted=True)
        link_service.mark_offer_ready("offer:link-12", [], actor=theirs, exhausted=True)

        async with open_link() as socket:
            assert await socket.accepted()
            await socket.send(hello_frame(1, actors=[mine]))
            frames = [await socket.receive_json(), await socket.receive_json()]
            await socket.send(_event_frame(2, mine))
            frames.append(await socket.receive_json())
            await socket.send(_event_frame(3, mine, t_ticks=1000))
            frames.append(await socket.receive_json())

        assert [frame["type"] for frame in frames] == ["hello", "offer", "ack", "ack"]
        assert frames[1]["payload"]["offer_id"] == "offer:link-11"
        assert [ready.offer_id for ready in link_service.take_ready_offers([theirs])] == ["offer:link-12"]

    async def test_an_offer_for_an_actor_nobody_declared_waits_for_that_actors_hello(
        self, open_link: Callable[..., LinkSocket], actor_factory: Callable[[], str]
    ) -> None:
        """The incident shape: the owner's socket is not the one that happens to be talking."""
        stranger, owner = actor_factory(), actor_factory()
        link_service.mark_offer_ready("offer:link-13", [], actor=owner, exhausted=True)

        async with open_link() as socket:
            assert await socket.accepted()
            await socket.send(hello_frame(1, actors=[stranger]))
            first = [await socket.receive_json()]
            await socket.send(_event_frame(2, stranger))
            first.append(await socket.receive_json())

        async with open_link() as socket:
            assert await socket.accepted()
            await socket.send(hello_frame(1, actors=[owner]))
            second = [await socket.receive_json(), await socket.receive_json()]

        assert [frame["type"] for frame in first] == ["hello", "ack"]
        assert [frame["type"] for frame in second] == ["hello", "offer"]
        assert second[1]["payload"]["offer_id"] == "offer:link-13"

    async def test_an_offer_request_makes_its_actor_this_sockets_to_claim(
        self, open_link: Callable[..., LinkSocket], actor: str, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        """A hello that named nobody must not strand the answer to the socket's own request (#613)."""

        async def collects_later(*_args: object, **_kwargs: object) -> None:
            return None

        monkeypatch.setattr(offer_service, "ask_offer", collects_later)
        drains = _spy_on_offer_drains(monkeypatch)

        async with open_link() as socket:
            assert await socket.accepted()
            await socket.send(hello_frame(1))
            hello = await socket.receive_json()
            assert hello["type"] == "hello"
            await _await_drains(drains, 1)
            await socket.send(self._request_frame(2, actor, "offer:link-14"))
            assert (await socket.receive_json())["type"] == "ack"
            # The request's own drain ran before the offer existed; the answer rides the next ack.
            await _await_drains(drains, 2)
            link_service.mark_offer_ready("offer:link-14", [], actor=actor, exhausted=True)
            await socket.send({"type": "ack", "seq": 3, "payload": {"seq": hello["seq"]}})
            reply = await socket.receive_json()

        assert reply["type"] == "offer"
        assert reply["payload"]["offer_id"] == "offer:link-14"

    @pytest.mark.parametrize(
        "payload",
        [
            {"offer_id": "offer:link-5", "skill_id": "skill:tide-step", "declined": False},
            {"offer_id": "offer:link-5", "declined": True},
        ],
        ids=["chosen", "declined"],
    )
    async def test_an_offer_choice_is_acked(
        self,
        open_link: Callable[..., LinkSocket],
        monkeypatch: pytest.MonkeyPatch,
        payload: dict[str, Any],
    ) -> None:
        seen: list[dict[str, Any]] = []

        async def record(
            _session: object, *, offer_id: str, skill_id: str | None, declined: bool, **_entry: object
        ) -> None:
            seen.append({"offer_id": offer_id, "skill_id": skill_id, "declined": declined})

        monkeypatch.setattr(offer_service, "resolve_offer_choice", record)

        async with open_link() as socket:
            assert await socket.accepted()
            await socket.send({"type": "offer_choice", "seq": 1, "payload": payload})
            reply = await socket.receive_json()

        assert reply["type"] == "ack"
        assert seen == [
            {
                "offer_id": "offer:link-5",
                "skill_id": payload.get("skill_id"),
                "declined": payload.get("declined", False),
            }
        ]

    async def test_an_offer_choice_is_answered_with_the_grant_it_just_created(
        self,
        open_link: Callable[..., LinkSocket],
        actor: str,
        grant_skill: GrantSkillFactory,
        monkeypatch: pytest.MonkeyPatch,
    ) -> None:
        """The pick's grant rides the reply to the pick (#614): the menu waits on it and the game sends nothing."""
        broadcasts: list[tuple[str, str, dict[str, Any]]] = []
        monkeypatch.setattr(
            stream_service,
            "broadcast",
            lambda name, event, payload: broadcasts.append((name, event, payload)),
        )
        _grant_when_resolved(monkeypatch, grant_skill, actor, PICKED_SKILL_ID)

        async with open_link() as socket:
            assert await socket.accepted()
            await socket.send(hello_frame(1, actors=[actor]))
            assert (await socket.receive_json())["type"] == "hello"
            await socket.send(self._choice_frame(2, PICKED_OFFER_ID, PICKED_SKILL_ID))
            frame = await _grant_frame_for(socket, PICKED_SKILL_ID)

        assert frame["payload"]["actor"] == actor
        # The tree viewer sees the pick at pick time, not at the player's next event.
        assert [(name, event, payload["skill"]["id"]) for name, event, payload in broadcasts] == [
            (actor, "grant", PICKED_SKILL_ID)
        ]

    async def test_a_picked_offer_is_granted_while_the_game_sends_no_event(
        self,
        open_link: Callable[..., LinkSocket],
        actor: str,
        monkeypatch: pytest.MonkeyPatch,
    ) -> None:
        """The whole path, model stubbed: offer ready while idle, taken, and granted on the pick's own reply (#614)."""
        async with open_link() as socket:
            assert await socket.accepted()
            barrier = await self._offer_ready_while_idle(socket, actor, monkeypatch, offer_id=IDLE_OFFER_ID)
            await socket.send({"type": "ack", "seq": 3, "payload": {"seq": barrier["seq"]}})
            offer = await socket.receive_json()
            assert offer["type"] == "offer"
            picked = offer["payload"]["candidates"][0]["id"]
            # Nothing is sent between the offer and the choice: no event while the grant is awaited.
            await socket.send(self._choice_frame(4, IDLE_OFFER_ID, picked))
            frame = await _grant_frame_for(socket, picked)

        assert frame["payload"]["skill"]["name"] == IDLE_OFFER_NAME

    async def test_a_picked_grant_is_not_marked_delivered_at_dispatch_and_not_sent_twice(
        self,
        open_link: Callable[..., LinkSocket],
        session: AsyncSession,
        actor: str,
        grant_skill: GrantSkillFactory,
        monkeypatch: pytest.MonkeyPatch,
    ) -> None:
        _grant_when_resolved(monkeypatch, grant_skill, actor, PICKED_SKILL_ID)

        async with open_link() as socket:
            assert await socket.accepted()
            await socket.send(hello_frame(1, actors=[actor]))
            assert (await socket.receive_json())["type"] == "hello"
            await socket.send(self._choice_frame(2, DISPATCHED_GRANT_OFFER_ID, PICKED_SKILL_ID))
            await _grant_frame_for(socket, PICKED_SKILL_ID)

            # Dispatched, not delivered: only an ack that covers its seq confirms it.
            assert await link_service.undelivered_grants(session, [actor]) != []

            await socket.send(_event_frame(3, actor))
            reply = await socket.receive_json()
            assert reply["type"] == "ack"
            assert reply["payload"]["seq"] == 3
            # A dispatched grant is not resent by an event: only hello resends it.
            with pytest.raises(TimeoutError):
                await socket.receive_json()

    async def test_an_offer_choice_for_an_actor_the_socket_does_not_host_leaves_its_grant_for_that_actors_hello(
        self,
        open_link: Callable[..., LinkSocket],
        actor_factory: Callable[[], str],
        grant_skill: GrantSkillFactory,
        monkeypatch: pytest.MonkeyPatch,
    ) -> None:
        """Owner scoping (#613's parity): another socket's grant is not carried, and lost, by this one."""
        mine, theirs = actor_factory(), actor_factory()
        _grant_when_resolved(monkeypatch, grant_skill, theirs, "skill:other")

        async with open_link() as socket:
            assert await socket.accepted()
            await socket.send(hello_frame(1, actors=[mine]))
            assert (await socket.receive_json())["type"] == "hello"
            await socket.send(self._choice_frame(2, "offer:link-18", "skill:other"))
            reply = await socket.receive_json()
            assert reply["type"] == "ack"
            with pytest.raises(TimeoutError):
                await socket.receive_json()

            await socket.send(hello_frame(3, actors=[theirs]))
            assert (await socket.receive_json())["type"] == "hello"
            frame = await _grant_frame_for(socket, "skill:other")

        assert frame["payload"]["actor"] == theirs

    async def test_a_declined_choice_still_drains_a_grant_owed_to_a_hosted_actor(
        self,
        open_link: Callable[..., LinkSocket],
        actor: str,
        grant_skill: GrantSkillFactory,
        monkeypatch: pytest.MonkeyPatch,
    ) -> None:
        """Deliberate (#614): the drain follows ``resolve_offer_choice`` whatever it did, declined or not."""
        drains = _spy_on_offer_drains(monkeypatch)

        async with open_link() as socket:
            assert await socket.accepted()
            await socket.send(hello_frame(1, actors=[actor]))
            assert (await socket.receive_json())["type"] == "hello"
            # The hello's own drain finishes first, so the grant below cannot ride the hello.
            await _await_drains(drains, 1)
            await grant_skill(actor, id="skill:unrelated", motif_id="crowd_intimidate")
            await socket.send(self._choice_frame(2, "offer:link-19"))
            frame = await _grant_frame_for(socket, "skill:unrelated")

        assert frame["payload"]["actor"] == actor

    async def test_an_ack_does_not_drain_a_due_refresh_that_waits_for_the_next_event(
        self, open_link: Callable[..., LinkSocket], actor: str
    ) -> None:
        """Pins the left-alone decision (#614): a poll ack drains offers and owed grants, never a refresh (#1014)."""
        link_service.mark_refresh_due(4)

        async with open_link() as socket:
            assert await socket.accepted()
            await socket.send({"type": "ack", "seq": 1, "payload": {"seq": 1}})
            await socket.send(_event_frame(2, actor))
            reply = await socket.receive_json()
            refresh = await socket.receive_json()

        assert reply["type"] == "ack"
        assert reply["payload"]["seq"] == 2
        assert refresh["type"] == "refresh"
        assert refresh["payload"] == {"floor": 4}

    async def test_an_offer_choice_naming_both_outcomes_closes_the_socket(
        self, open_link: Callable[..., LinkSocket]
    ) -> None:
        async with open_link() as socket:
            assert await socket.accepted()
            await socket.send(
                {
                    "type": "offer_choice",
                    "seq": 1,
                    "payload": {"offer_id": "offer:link-6", "skill_id": "skill:tide-step", "declined": True},
                }
            )
            closed = await socket.receive()

        assert closed["type"] == "websocket.close"
        assert closed["code"] == MALFORMED_FRAME_CLOSE_CODE

    @pytest.mark.parametrize(
        "outcome",
        [
            {"evolve_id": "skill:riptide"},
            {"fuse_ids": ["skill:riptide", "skill:answering-cut"]},
        ],
        ids=["evolve", "fuse"],
    )
    async def test_an_evolve_or_fuse_pick_for_an_offer_that_listed_nothing_grants_nothing(
        self,
        open_link: Callable[..., LinkSocket],
        actor: str,
        caplog: pytest.LogCaptureFixture,
        outcome: dict[str, Any],
    ) -> None:
        """RFC 0015 S4, R3: a pick for an offer the oracle never listed is a logged no-op, never an error frame.

        A4 names the pick in the log: ``evolve_id`` (with the refusal ``reason``) or ``fuse_ids``.
        """
        frame = {"type": "offer_choice", "seq": 2, "payload": {"offer_id": "offer:link-entry", **outcome}}

        async with open_link() as socket:
            assert await socket.accepted()
            await socket.send(hello_frame(1, actors=[actor]))
            assert (await socket.receive_json())["type"] == "hello"
            with caplog.at_level(logging.INFO, logger=offer_service.LOGGER.name):
                frames = await reply_to(socket, frame, 3)
            # The socket survives the refused pick and still answers.
            after = await reply_to(socket, {"type": "ack", "seq": 4, "payload": {"seq": 1}}, 5)

        assert [reply["type"] for reply in frames] == ["ack"]
        assert granted_ids(frames) == []
        assert granted_ids(after) == []
        refused = [record for record in caplog.records if record.message == "offer_choice_unknown_skill"]
        assert len(refused) == 1
        assert logged_text(refused[0], "offer_id") == "offer:link-entry"
        assert vars(refused[0])["skill_id"] is None
        if "evolve_id" in outcome:
            assert logged_text(refused[0], "evolve_id") == "skill:riptide"
            assert logged_text(refused[0], "reason") == "no_such_skill"
        else:
            assert vars(refused[0])["fuse_ids"] == ("skill:riptide", "skill:answering-cut")

    @pytest.mark.usefixtures("parked_invention_jobs")
    async def test_an_evolve_entry_is_sent_to_a_game_that_declared_it_and_its_pick_queues_the_evolution(
        self,
        open_link: Callable[..., LinkSocket],
        actor: str,
        session: AsyncSession,
        grant_skill: GrantSkillFactory,
        monkeypatch: pytest.MonkeyPatch,
    ) -> None:
        """RFC 0015 A4 end to end on the socket: the entry rides the offer frame, the pick is acked and acted on."""
        await grant_skill(actor, id="skill:link-evolve", proficiency=30.0)
        drains = _spy_on_offer_drains(monkeypatch)
        pick = {
            "type": "offer_choice",
            "seq": 3,
            "payload": {"offer_id": "offer:link-evolve", "evolve_id": "skill:link-evolve"},
        }

        async with open_link() as socket:
            assert await socket.accepted()
            await socket.send(hello_frame(1, actors=[actor], capabilities=["offer_entries"]))
            hello = await socket.receive_json()
            assert hello["type"] == "hello"
            await _await_drains(drains, 1)
            link_service.mark_offer_ready(
                "offer:link-evolve",
                [],
                actor=actor,
                exhausted=False,
                entries=link_service.OfferEntries(evolve=("skill:link-evolve",)),
            )
            await socket.send({"type": "ack", "seq": 2, "payload": {"seq": hello["seq"]}})
            # The seeded skill is an undispatched grant, so it rides ahead of the offer.
            offer = await socket.receive_json()
            while offer["type"] != "offer":
                offer = await socket.receive_json()
            frames = await reply_to(socket, pick, 4)

        assert offer["type"] == "offer"
        assert offer["payload"]["evolve"] == ["skill:link-evolve"]
        assert offer["payload"]["exhausted"] is False
        assert [reply["type"] for reply in frames] == ["ack"]
        session.expire_all()
        queued = (await session.execute(select(InventionJob).where(col(InventionJob.actor) == actor))).scalars().all()
        assert [job.parent_skill_id for job in queued] == ["skill:link-evolve"]

    async def test_an_offer_from_the_game_is_dropped_rather_than_acted_on(
        self, open_link: Callable[..., LinkSocket], caplog: pytest.LogCaptureFixture
    ) -> None:
        """``offer`` only ever flows oracle-to-game, matching ``grant``'s direction rule."""
        async with open_link() as socket:
            assert await socket.accepted()
            with caplog.at_level(logging.WARNING, logger="isekai_oracle.api.link"):
                await socket.send(
                    {
                        "type": "offer",
                        "seq": 1,
                        "payload": {"offer_id": "offer:link-7", "candidates": [], "exhausted": True},
                    }
                )
                await socket.send(hello_frame(2))
                reply = await socket.receive_json()

        assert reply["type"] == "hello"
        assert "link_unexpected_frame" in caplog.text

    async def test_an_offer_status_from_the_game_is_dropped_rather_than_acted_on(
        self, open_link: Callable[..., LinkSocket], caplog: pytest.LogCaptureFixture
    ) -> None:
        """``offer_status`` only ever flows oracle-to-game (RFC 0012 S5), matching ``offer``'s direction rule."""
        async with open_link() as socket:
            assert await socket.accepted()
            with caplog.at_level(logging.WARNING, logger="isekai_oracle.api.link"):
                await socket.send(
                    {
                        "type": "offer_status",
                        "seq": 1,
                        "payload": {"offer_id": "offer:link-7", "state": THINKING},
                    }
                )
                await socket.send(hello_frame(2))
                reply = await socket.receive_json()

        assert reply["type"] == "hello"
        assert "link_unexpected_frame" in caplog.text


def _nudge(seq: int, last: dict[str, Any]) -> dict[str, Any]:
    """The game's poll while a menu listens: an ``ack`` naming the last frame it read (#609)."""
    return {"type": "ack", "seq": seq, "payload": {"seq": last["seq"]}}


async def _assert_answered_with_nothing(socket: LinkSocket, seq: int, actor: str) -> None:
    """Prove every frame sent so far drew no reply: the handler is serial, so a flushing ``event``'s ack comes next."""
    await socket.send(_event_frame(seq, actor))
    reply = await socket.receive_json()
    assert reply["type"] == "ack", reply
    assert reply["payload"]["seq"] == seq


def _offer_status(frame: dict[str, Any]) -> OfferStatusPayload:
    """``frame`` as the contract reads it, failing unless it is an ``offer_status``."""
    assert frame["type"] == "offer_status", frame
    message = LINK_MESSAGE_ADAPTER.validate_python(frame)
    assert isinstance(message, OfferStatusMessage)
    return message.payload


async def _offer_job_ids(session: AsyncSession, offer_id: str) -> list[UUID]:
    session.expire_all()
    result = await session.execute(select(col(InventionJob.id)).where(col(InventionJob.offer_id) == offer_id))
    return list(result.scalars().all())


@pytest.mark.usefixtures("tracked_progress")
class TestOfferStatusFrames:
    """The nudge ``ack`` answered with where an in-flight offer stands (#687, RFC 0012 A10).

    The real raw-ASGI socket and the real ``_work`` path, model stubbed:
    ``TestOfferFrames._request_offer_in_flight`` leaves the offer in flight, and
    a ``GatedClient``, ``hold_judge`` or two parked mining jobs hold its one
    candidate at the phase under test. The game acks every non-``ack`` frame,
    so a status is sent once per phase per connection, never once per poll.
    """

    async def test_a_nudge_while_waiting_for_a_slot_is_answered_queued(
        self,
        open_link: Callable[..., LinkSocket],
        session: AsyncSession,
        actor_factory: Callable[[], str],
        monkeypatch: pytest.MonkeyPatch,
    ) -> None:
        actor = actor_factory()
        mining = _serve_mining(monkeypatch, [], count=2)
        client = GatedClient(valid_response())
        semaphore = service.model_call_semaphore()

        async with open_link() as socket:
            assert await socket.accepted()
            try:
                await park_two_slots(session, mining, actor_factory)
                barrier = await TestOfferFrames._request_offer_in_flight(
                    socket, actor, monkeypatch, offer_id="offer:status-link-1", client=client
                )
                await _wait_until(lambda: semaphore.waiting == 1)
                await socket.send(_nudge(3, barrier))
                frame = await socket.receive_json()
            finally:
                await _release_all([*mining, client])

        status = _offer_status(frame)
        assert (status.offer_id, status.state) == ("offer:status-link-1", QUEUED)
        assert "latency_ms" not in frame["payload"]

    async def test_a_nudge_while_the_model_answers_is_answered_thinking(
        self,
        open_link: Callable[..., LinkSocket],
        session: AsyncSession,
        actor: str,
        monkeypatch: pytest.MonkeyPatch,
    ) -> None:
        client = GatedClient(valid_response())

        async with open_link() as socket:
            assert await socket.accepted()
            try:
                barrier = await TestOfferFrames._request_offer_in_flight(
                    socket, actor, monkeypatch, offer_id="offer:status-link-2", client=client
                )
                await asyncio.wait_for(client.entered.wait(), timeout=GATE_TIMEOUT_S)
                await socket.send(_nudge(3, barrier))
                frame = await socket.receive_json()
            finally:
                await _release_all([client])

        status = _offer_status(frame)
        assert (status.offer_id, status.state) == ("offer:status-link-2", THINKING)
        assert "latency_ms" not in frame["payload"]

    async def test_a_nudge_while_the_answer_is_judged_is_answered_validating(
        self,
        open_link: Callable[..., LinkSocket],
        session: AsyncSession,
        actor: str,
        monkeypatch: pytest.MonkeyPatch,
        tracked_progress: tuple[GenerationProgress, FakeClock],
    ) -> None:
        tracked, _ = tracked_progress
        judging = hold_judge(monkeypatch)

        async with open_link() as socket:
            assert await socket.accepted()
            try:
                barrier = await TestOfferFrames._request_offer_in_flight(
                    socket,
                    actor,
                    monkeypatch,
                    offer_id="offer:status-link-3",
                    client=StubClient(valid_response()),
                )
                (job_id,) = await _offer_job_ids(session, "offer:status-link-3")
                await _wait_until(lambda: tracked.phase(job_id) == VALIDATING)
                await socket.send(_nudge(3, barrier))
                frame = await socket.receive_json()
            finally:
                judging.set()
                await _settle()

        status = _offer_status(frame)
        assert (status.offer_id, status.state) == ("offer:status-link-3", VALIDATING)
        assert "latency_ms" not in frame["payload"]

    async def test_after_a_finished_generation_the_status_carries_its_latency(
        self,
        open_link: Callable[..., LinkSocket],
        session: AsyncSession,
        actor_factory: Callable[[], str],
        monkeypatch: pytest.MonkeyPatch,
        tracked_progress: tuple[GenerationProgress, FakeClock],
    ) -> None:
        _, clock = tracked_progress
        first, second = actor_factory(), actor_factory()
        first_client, second_client = GatedClient(valid_response()), GatedClient(valid_response())

        async with open_link() as socket:
            assert await socket.accepted()
            try:
                barrier = await TestOfferFrames._request_offer_in_flight(
                    socket, first, monkeypatch, offer_id="offer:status-link-4", client=first_client
                )
                await asyncio.wait_for(first_client.entered.wait(), timeout=GATE_TIMEOUT_S)
                clock.advance(1.5)
                first_client.release()
                await service.drain_jobs()
                await offer_service.drain_offers()
                # Claim the first answer, so it cannot ride the second request's own reply.
                await socket.send(_nudge(3, barrier))
                assert (await socket.receive_json())["type"] == "offer"

                barrier = await TestOfferFrames._request_offer_in_flight(
                    socket, second, monkeypatch, offer_id="offer:status-link-5", client=second_client
                )
                await asyncio.wait_for(second_client.entered.wait(), timeout=GATE_TIMEOUT_S)
                await socket.send(_nudge(4, barrier))
                frame = await socket.receive_json()
            finally:
                await _release_all([first_client, second_client])

        status = _offer_status(frame)
        assert (status.offer_id, status.state) == ("offer:status-link-5", THINKING)
        latency = frame["payload"]["latency_ms"]
        assert isinstance(latency, int)
        assert latency == 1500
        assert latency <= MAX_OFFER_STATUS_LATENCY_MS

    async def test_a_nudge_after_the_offer_is_delivered_sends_no_status(
        self,
        open_link: Callable[..., LinkSocket],
        session: AsyncSession,
        actor: str,
        monkeypatch: pytest.MonkeyPatch,
    ) -> None:
        async with open_link() as socket:
            assert await socket.accepted()
            barrier = await TestOfferFrames._request_offer_in_flight(
                socket,
                actor,
                monkeypatch,
                offer_id="offer:status-link-6",
                client=StubClient(valid_response()),
            )
            await service.drain_jobs()
            await offer_service.drain_offers()
            await socket.send(_nudge(3, barrier))
            offer = await socket.receive_json()
            await _assert_answered_with_nothing(socket, 4, actor)
            await socket.send(_nudge(5, offer))
            await _assert_answered_with_nothing(socket, 6, actor)

        assert offer["type"] == "offer"
        assert offer["payload"]["offer_id"] == "offer:status-link-6"

    async def test_the_games_ack_of_a_status_draws_no_second_status(
        self,
        open_link: Callable[..., LinkSocket],
        session: AsyncSession,
        actor: str,
        monkeypatch: pytest.MonkeyPatch,
    ) -> None:
        """The echo guard: the game acks every non-``ack`` frame, and that ack must not be answered in kind."""
        client = GatedClient(valid_response())

        async with open_link() as socket:
            assert await socket.accepted()
            try:
                barrier = await TestOfferFrames._request_offer_in_flight(
                    socket, actor, monkeypatch, offer_id="offer:status-link-7", client=client
                )
                await asyncio.wait_for(client.entered.wait(), timeout=GATE_TIMEOUT_S)
                await socket.send(_nudge(3, barrier))
                status = await socket.receive_json()
                await socket.send(_nudge(4, status))
                await _assert_answered_with_nothing(socket, 5, actor)
            finally:
                await _release_all([client])

        assert _offer_status(status).state == THINKING

    async def test_an_unchanged_phase_is_sent_once_and_a_new_phase_is_sent_again(
        self,
        open_link: Callable[..., LinkSocket],
        session: AsyncSession,
        actor: str,
        monkeypatch: pytest.MonkeyPatch,
        tracked_progress: tuple[GenerationProgress, FakeClock],
    ) -> None:
        tracked, _ = tracked_progress
        client = GatedClient(valid_response())
        judging = hold_judge(monkeypatch)

        async with open_link() as socket:
            assert await socket.accepted()
            try:
                barrier = await TestOfferFrames._request_offer_in_flight(
                    socket, actor, monkeypatch, offer_id="offer:status-link-8", client=client
                )
                (job_id,) = await _offer_job_ids(session, "offer:status-link-8")
                await asyncio.wait_for(client.entered.wait(), timeout=GATE_TIMEOUT_S)
                await socket.send(_nudge(3, barrier))
                thinking = await socket.receive_json()
                await socket.send(_nudge(4, barrier))
                await _assert_answered_with_nothing(socket, 5, actor)

                client.release()
                await _wait_until(lambda: tracked.phase(job_id) == VALIDATING)
                await socket.send(_nudge(6, barrier))
                validating = await socket.receive_json()
            finally:
                judging.set()
                await _release_all([client])

        assert _offer_status(thinking).state == THINKING
        assert _offer_status(validating).state == VALIDATING

    async def test_statuses_reach_only_the_socket_hosting_the_offers_actor(
        self,
        open_link: Callable[..., LinkSocket],
        session: AsyncSession,
        actor_factory: Callable[[], str],
        monkeypatch: pytest.MonkeyPatch,
    ) -> None:
        """#613's scoping, for statuses: another socket's nudge sees nothing of this socket's offer."""
        owner, stranger = actor_factory(), actor_factory()
        client = GatedClient(valid_response())

        async with open_link() as hosting, open_link() as other:
            assert await hosting.accepted()
            assert await other.accepted()
            await other.send(hello_frame(1, actors=[stranger]))
            hello = await other.receive_json()
            assert hello["type"] == "hello"
            try:
                barrier = await TestOfferFrames._request_offer_in_flight(
                    hosting, owner, monkeypatch, offer_id="offer:status-link-9", client=client
                )
                await asyncio.wait_for(client.entered.wait(), timeout=GATE_TIMEOUT_S)
                await other.send(_nudge(2, hello))
                await _assert_answered_with_nothing(other, 3, stranger)
                await hosting.send(_nudge(3, barrier))
                frame = await hosting.receive_json()
            finally:
                await _release_all([client])

        assert _offer_status(frame).offer_id == "offer:status-link-9"

    async def test_a_leaked_flight_with_no_rows_sends_nothing(
        self, open_link: Callable[..., LinkSocket], actor: str, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        """R5: the socket hosts the flight's actor, so only the missing rows can keep the status from being sent."""
        flight = offer_service._Flight(actor=actor, job_ids=(uuid4(), uuid4()))
        monkeypatch.setitem(offer_service._FLIGHTS, "offer:status-link-10", flight)

        async with open_link() as socket:
            assert await socket.accepted()
            await socket.send(hello_frame(1, actors=[actor]))
            hello = await socket.receive_json()
            assert hello["type"] == "hello"
            await socket.send(_nudge(2, hello))
            await _assert_answered_with_nothing(socket, 3, actor)

    async def test_a_failing_status_read_skips_the_frame_and_keeps_the_link(
        self, open_link: Callable[..., LinkSocket], actor: str, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        """Presentation only, so it never closes the link: a failed read warns once and the next frame is answered."""

        async def broken(_actors: Iterable[str]) -> list[offer_service.OfferStatusReport]:
            message = "status read failed"
            raise RuntimeError(message)

        monkeypatch.setattr(offer_service, "offer_statuses", broken)

        with capture_logs(link_api.LOGGER, logging.WARNING) as records:
            async with open_link() as socket:
                assert await socket.accepted()
                await socket.send(hello_frame(1, actors=[actor]))
                hello = await socket.receive_json()
                assert hello["type"] == "hello"
                await socket.send(_nudge(2, hello))
                await _assert_answered_with_nothing(socket, 3, actor)

        assert [record.getMessage() for record in records] == ["link_offer_status_skipped"]

    async def test_a_disconnect_while_sending_a_status_is_still_a_disconnect(
        self, open_link: Callable[..., LinkSocket], actor: str, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        """The skip covers a failed status, not a gone socket: that ends the connection as any send would."""

        async def gone(_actors: Iterable[str]) -> list[offer_service.OfferStatusReport]:
            raise WebSocketDisconnect

        monkeypatch.setattr(offer_service, "offer_statuses", gone)

        with capture_logs(link_api.LOGGER, logging.INFO) as records:
            async with open_link() as socket:
                assert await socket.accepted()
                await socket.send(hello_frame(1, actors=[actor]))
                hello = await socket.receive_json()
                assert hello["type"] == "hello"
                await socket.send(_nudge(2, hello))
                await socket.send(_event_frame(3, actor))
                with pytest.raises(TimeoutError):
                    await socket.receive_json()

        assert [record.getMessage() for record in records] == ["link_disconnected"]


class TestVitalsDelivery:
    """The credit engine's grown pools reaching the body they were grown on (#185).

    Two event frames, never one: vitality is the *drop* between two HP readings,
    so the first frame only records the snapshot the second is measured against.
    """

    VITALS_KEYS: ClassVar[set[str]] = {"hp_max_bonus", "will_max_bonus", "mana_max_bonus"}

    async def test_growth_rides_the_next_refresh_frame_and_names_its_actor(
        self, open_link: Callable[..., LinkSocket], actor: str
    ) -> None:
        async with open_link() as socket:
            assert await socket.accepted()
            await socket.send(damage_frame(1, actor, hp_pct=100.0, t_ticks=0))
            assert (await socket.receive_json())["type"] == "ack"
            await socket.send(damage_frame(2, actor, hp_pct=60.0, t_ticks=1000))
            frames = [await socket.receive_json(), await socket.receive_json()]

        refreshes = refresh_payloads(frames)
        assert len(refreshes) == 1
        assert refreshes[0]["actor"] == actor
        assert refreshes[0]["floor"] == VITALS_FLOOR
        assert set(refreshes[0]["vitals"]) == self.VITALS_KEYS
        assert refreshes[0]["vitals"]["hp_max_bonus"] > 0.0

    async def test_an_actor_with_no_growth_carries_no_vitals_frame(
        self, open_link: Callable[..., LinkSocket], actor: str
    ) -> None:
        async with open_link() as socket:
            assert await socket.accepted()
            await socket.send(damage_frame(1, actor, hp_pct=100.0, t_ticks=0))
            first = await socket.receive_json()
            await socket.send(damage_frame(2, actor, hp_pct=100.0, t_ticks=1000))
            second = await socket.receive_json()

        assert first["type"] == "ack"
        assert second["type"] == "ack"

    async def test_a_social_exchange_sends_one_tagged_frame_per_side(
        self, open_link: Callable[..., LinkSocket], actor_factory: Callable[[], str]
    ) -> None:
        speaker, listener = sorted([actor_factory(), actor_factory()])

        async with open_link() as socket:
            assert await socket.accepted()
            await socket.send(_social_frame(1, speaker, listener, will_pct=100.0, t_ticks=0))
            assert (await socket.receive_json())["type"] == "ack"
            await socket.send(_social_frame(2, speaker, listener, will_pct=30.0, t_ticks=1000))
            frames = [await socket.receive_json() for _ in range(3)]

        refreshes = refresh_payloads(frames)
        assert sorted(payload["actor"] for payload in refreshes) == [speaker, listener]
        for payload in refreshes:
            assert payload["vitals"]["will_max_bonus"] > 0.0

    async def test_growth_also_rides_a_hello_reply(self, open_link: Callable[..., LinkSocket], actor: str) -> None:
        """``send_refreshes`` is reached from three branches; the hello one is the second."""
        async with open_link() as socket:
            assert await socket.accepted()
            await socket.send(damage_frame(1, actor, hp_pct=100.0, t_ticks=0))
            assert (await socket.receive_json())["type"] == "ack"
            await socket.send(damage_frame(2, actor, hp_pct=60.0, t_ticks=1000))
            assert (await socket.receive_json())["type"] == "ack"
            assert (await socket.receive_json())["type"] == "refresh"
            link_service.mark_actor_growth_due(actor)
            await socket.send(hello_frame(3))
            frames = [await socket.receive_json(), await socket.receive_json()]

        assert frames[0]["type"] == "hello"
        assert [payload["actor"] for payload in refresh_payloads(frames)] == [actor]

    async def test_growth_also_rides_an_offer_reply(
        self, open_link: Callable[..., LinkSocket], actor: str, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        """The third branch: ``_dispatch_offer``'s shared tail."""

        async def no_invention(*_args: object, **_kwargs: object) -> None:
            return None

        monkeypatch.setattr(offer_service, "ask_offer", no_invention)

        async with open_link() as socket:
            assert await socket.accepted()
            await socket.send(damage_frame(1, actor, hp_pct=100.0, t_ticks=0))
            assert (await socket.receive_json())["type"] == "ack"
            await socket.send(damage_frame(2, actor, hp_pct=60.0, t_ticks=1000))
            assert (await socket.receive_json())["type"] == "ack"
            assert (await socket.receive_json())["type"] == "refresh"
            link_service.mark_actor_growth_due(actor)
            await socket.send(
                {
                    "type": "offer_request",
                    "seq": 3,
                    "payload": {"actor": actor, "level": 2, "offer_id": "offer:vitals-1", "prefetch": False},
                }
            )
            frames = [await socket.receive_json(), await socket.receive_json()]

        assert frames[0]["type"] == "ack"
        assert [payload["actor"] for payload in refresh_payloads(frames)] == [actor]


class TestAttributeDelivery:
    """D-ATTR's six attributes riding the same refresh frame vitals and verbs ride (#191).

    Covered at the wire like its two siblings rather than at ``get_attributes``,
    because the thing worth pinning is the payload key and the three-way gate in
    ``send_actor_growth`` -- neither of which a service-level test can see.
    """

    async def test_a_credited_body_carries_all_six_attributes(
        self, open_link: Callable[..., LinkSocket], actor: str
    ) -> None:
        """All six travel together or the game cannot tell a zero from an absence."""
        async with open_link() as socket:
            assert await socket.accepted()
            await socket.send(damage_frame(1, actor, hp_pct=100.0, t_ticks=0))
            assert (await socket.receive_json())["type"] == "ack"
            await socket.send(damage_frame(2, actor, hp_pct=60.0, t_ticks=1000))
            frames = [await socket.receive_json(), await socket.receive_json()]

        refreshes = refresh_payloads(frames)
        assert len(refreshes) == 1
        assert tuple(refreshes[0]["attributes"]) == ATTRIBUTES
        assert all(isinstance(value, float) for value in refreshes[0]["attributes"].values())

    async def test_no_attributes_to_report_leaves_the_key_off_the_frame(
        self, open_link: Callable[..., LinkSocket], actor: str, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        """The key is optional, exactly as ``vitals`` and ``verbs`` are.

        Stubbed rather than driven, and deliberately so: ``get_attributes``
        gates on the *union* of the other two getters' sources, so a body with
        no attributes has no vitals and no verbs either and is refused the whole
        frame by the test below. The branch is still the one a narrower future
        gate would reach, and an untested optional key is how a payload starts
        carrying ``"attributes": null``.
        """

        async def no_attributes(*_args: object, **_kwargs: object) -> None:
            return None

        monkeypatch.setattr(credit_service, "get_attributes", no_attributes)

        async with open_link() as socket:
            assert await socket.accepted()
            await socket.send(damage_frame(1, actor, hp_pct=100.0, t_ticks=0))
            assert (await socket.receive_json())["type"] == "ack"
            await socket.send(damage_frame(2, actor, hp_pct=60.0, t_ticks=1000))
            frames = [await socket.receive_json(), await socket.receive_json()]

        refreshes = refresh_payloads(frames)
        assert len(refreshes) == 1
        assert "attributes" not in refreshes[0]
        assert refreshes[0]["vitals"]["hp_max_bonus"] > 0.0

    async def test_a_body_with_no_growth_of_any_kind_is_sent_no_frame(
        self, open_link: Callable[..., LinkSocket], actor_factory: Callable[[], str]
    ) -> None:
        """The three-way gate: vitals, verbs and attributes all absent means silence, not an empty frame."""
        stranger = actor_factory()

        async with open_link() as socket:
            assert await socket.accepted()
            await socket.send(hello_frame(1, actors=[stranger]))
            reply = await socket.receive_json()

        assert reply["type"] == "hello"


class TestVitalsHelloResend:
    """Durable delivery: a reconnect reconstructs growth from Postgres, scoped to ``hello.actors``."""

    @staticmethod
    async def _credit_and_forget(socket: LinkSocket, actor: str) -> None:
        """Earn vitality, then drop the in-memory due-set the way a restart would."""
        await socket.send(damage_frame(1, actor, hp_pct=100.0, t_ticks=0))
        assert (await socket.receive_json())["type"] == "ack"
        await socket.send(damage_frame(2, actor, hp_pct=60.0, t_ticks=1000))
        assert (await socket.receive_json())["type"] == "ack"
        assert (await socket.receive_json())["type"] == "refresh"
        link_service.reset()

    async def test_a_hello_naming_an_actor_resends_its_persisted_vitals(
        self, open_link: Callable[..., LinkSocket], actor: str
    ) -> None:
        async with open_link() as socket:
            assert await socket.accepted()
            await self._credit_and_forget(socket, actor)
            await socket.send(hello_frame(3, actors=[actor]))
            frames = [await socket.receive_json(), await socket.receive_json()]

        assert frames[0]["type"] == "hello"
        refreshes = refresh_payloads(frames)
        assert [payload["actor"] for payload in refreshes] == [actor]
        assert refreshes[0]["floor"] == VITALS_FLOOR
        assert refreshes[0]["vitals"]["hp_max_bonus"] > 0.0

    async def test_a_hello_naming_an_uncredited_actor_sends_no_vitals(
        self, open_link: Callable[..., LinkSocket], actor_factory: Callable[[], str]
    ) -> None:
        stranger = actor_factory()

        async with open_link() as socket:
            assert await socket.accepted()
            await socket.send(hello_frame(1, actors=[stranger]))
            assert (await socket.receive_json())["type"] == "hello"
            await socket.send(_event_frame(2, stranger))
            second = await socket.receive_json()

        assert second["type"] == "ack"

    @pytest.mark.parametrize("actors", [None, []], ids=["absent", "empty"])
    async def test_a_hello_that_names_nobody_sends_no_growth_at_all(
        self, open_link: Callable[..., LinkSocket], actor: str, actors: list[str] | None
    ) -> None:
        """The pre-#186 state: the game does not populate ``actors`` yet, so nothing regresses."""
        async with open_link() as socket:
            assert await socket.accepted()
            await self._credit_and_forget(socket, actor)
            await socket.send(hello_frame(3, actors=actors))
            assert (await socket.receive_json())["type"] == "hello"
            await socket.send(damage_frame(4, actor, hp_pct=100.0, t_ticks=2000))
            second = await socket.receive_json()

        assert second["type"] == "ack"


class TestVerbModifierDelivery:
    """Per-verb modifiers reaching the body whose proficiency grew (#188, D-VERBMOD)."""

    async def test_dodge_use_rides_the_next_vitals_triggered_refresh(
        self, open_link: Callable[..., LinkSocket], actor: str
    ) -> None:
        async with open_link() as socket:
            assert await socket.accepted()
            await socket.send(damage_frame(1, actor, hp_pct=100.0, t_ticks=0, verb=Verb.DODGE))
            assert (await socket.receive_json())["type"] == "ack"
            await socket.send(damage_frame(2, actor, hp_pct=60.0, t_ticks=1000, verb=Verb.DODGE))
            frames = [await socket.receive_json(), await socket.receive_json()]

        refreshes = refresh_payloads(frames)
        assert len(refreshes) == 1
        assert refreshes[0]["actor"] == actor
        assert "dodge" in refreshes[0]["verbs"]
        assert refreshes[0]["vitals"]["hp_max_bonus"] > 0.0

    async def test_a_verb_only_event_triggers_no_live_refresh(
        self, open_link: Callable[..., LinkSocket], actor: str
    ) -> None:
        """Verb-only growth rides no due-set of its own (``ingest``'s ``credited`` return, #185)."""
        async with open_link() as socket:
            assert await socket.accepted()
            await socket.send(_event_frame(1, actor, t_ticks=0))
            reply = await socket.receive_json()

        assert reply["type"] == "ack"

    async def test_a_hello_naming_a_verb_only_actor_resends_its_verb_modifiers(
        self, open_link: Callable[..., LinkSocket], actor: str
    ) -> None:
        async with open_link() as socket:
            assert await socket.accepted()
            await socket.send(_event_frame(1, actor, t_ticks=0))
            assert (await socket.receive_json())["type"] == "ack"
            link_service.reset()
            await socket.send(hello_frame(2, actors=[actor]))
            frames = [await socket.receive_json(), await socket.receive_json()]

        assert frames[0]["type"] == "hello"
        refreshes = refresh_payloads(frames)
        assert len(refreshes) == 1
        assert "verbs" in refreshes[0]
        assert "vitals" not in refreshes[0]

    async def test_a_hello_naming_an_untrained_actor_sends_no_growth_at_all(
        self, open_link: Callable[..., LinkSocket], actor_factory: Callable[[], str]
    ) -> None:
        stranger = actor_factory()
        async with open_link() as socket:
            assert await socket.accepted()
            await socket.send(hello_frame(1, actors=[stranger]))
            reply = await socket.receive_json()

        assert reply["type"] == "hello"


def _bravest_death_frame(seq: int, killer: str, floor: int = TAUNT_FLOOR) -> dict[str, Any]:
    payload = {"actor": BRAVEST_ACTOR, "floor": floor, "killer": killer, "t_ms": 9000}
    return {"type": "death", "seq": seq, "payload": payload}


def _returned_frame(seq: int, actor: str, **optional: str) -> dict[str, Any]:
    return {"type": "returned", "seq": seq, "payload": {"actor": actor, "deepest_floor": 7, **optional}}


async def _taunt_jobs(session: AsyncSession, actor: str) -> list[TauntJob]:
    session.expire_all()
    result = await session.execute(select(TauntJob).where(col(TauntJob.actor) == actor))
    return list(result.scalars().all())


class TestTauntFrames:
    """D-TAUNT over the link: both bestings schedule, death and returned re-arm, refresh pushes once."""

    @pytest.fixture(autouse=True)
    def stub_taunts(self, serve_persona: Callable[..., StubClient]) -> None:
        """Every job these frames schedule is answered by a stub, never the recorded client's retries."""
        serve_persona(taunt_service, persona_response(TAUNT_LINE))

    async def test_a_bravest_death_on_five_schedules_a_taunt_for_its_killer(
        self, open_link: Callable[..., LinkSocket], session: AsyncSession, actor: str
    ) -> None:
        async with open_link() as socket:
            assert await socket.accepted()
            await socket.send(_bravest_death_frame(1, actor))
            assert (await socket.receive_json())["type"] == "ack"
        await taunt_service.drain_jobs()

        jobs = await _taunt_jobs(session, actor)
        assert [(job.bravest_actor, job.floor) for job in jobs] == [(BRAVEST_ACTOR, TAUNT_FLOOR)]

    async def test_a_bravest_death_on_fifteen_schedules_nothing(
        self, open_link: Callable[..., LinkSocket], session: AsyncSession, actor: str
    ) -> None:
        async with open_link() as socket:
            assert await socket.accepted()
            await socket.send(_bravest_death_frame(1, actor, floor=15))
            assert (await socket.receive_json())["type"] == "ack"

        assert await _taunt_jobs(session, actor) == []

    async def test_talking_the_bravest_down_schedules_a_taunt_for_the_speaker(
        self, open_link: Callable[..., LinkSocket], session: AsyncSession, actor: str
    ) -> None:
        async with open_link() as socket:
            assert await socket.accepted()
            await socket.send(bravest_besting_frame(1, actor, SocialBreakState.YIELD))
            assert (await socket.receive_json())["type"] == "ack"
        await taunt_service.drain_jobs()

        assert [job.bravest_actor for job in await _taunt_jobs(session, actor)] == [BRAVEST_ACTOR]

    @pytest.mark.usefixtures("parked_invention_jobs")
    async def test_a_bravest_death_frame_also_still_schedules_its_taunt(
        self, open_link: Callable[..., LinkSocket], session: AsyncSession, actor: str
    ) -> None:
        """One kill, two jobs: the boss below taunts the killer, and the Chorus rewards them (RFC 0008 A3, A4)."""
        await floor_with_bravest(session, settings.world_id)

        async with open_link() as socket:
            assert await socket.accepted()
            await socket.send(_bravest_death_frame(1, actor))
            assert (await socket.receive_json())["type"] == "ack"
        await taunt_service.drain_jobs()

        assert [job.bravest_actor for job in await _taunt_jobs(session, actor)] == [BRAVEST_ACTOR]
        [taught] = await _taught_jobs(session, actor)
        assert taught.teacher_persona_id is not None
        assert taught.teacher_persona_id.startswith("chorus:")

    @pytest.mark.usefixtures("parked_invention_jobs")
    async def test_a_game_shaped_bravest_kill_frame_drives_the_taunt_and_the_chorus_reward(
        self, open_link: Callable[..., LinkSocket], session: AsyncSession, actor: str
    ) -> None:
        """The frame RFC 0013 B2 (#799) sends for the bravest, overkill pair included (fixture 44's twin)."""
        await floor_with_bravest(session, settings.world_id)
        frame = _bravest_death_frame(1, actor)
        frame["payload"]["overkill"] = 2.5
        frame["payload"]["verb"] = "strike"

        async with open_link() as socket:
            assert await socket.accepted()
            await socket.send(frame)
            assert (await socket.receive_json())["type"] == "ack"
        await taunt_service.drain_jobs()

        assert [job.bravest_actor for job in await _taunt_jobs(session, actor)] == [BRAVEST_ACTOR]
        [taught] = await _taught_jobs(session, actor)
        assert taught.teacher_persona_id is not None
        assert taught.teacher_persona_id.startswith("chorus:")

    @pytest.mark.usefixtures("parked_invention_jobs")
    async def test_a_yield_break_on_the_bravest_also_enqueues_a_taught_reward(
        self, open_link: Callable[..., LinkSocket], session: AsyncSession, actor: str
    ) -> None:
        """One besting, two jobs, the same as the kill: the taunt and the bravest's own teaching."""
        await floor_with_bravest(session, settings.world_id)

        async with open_link() as socket:
            assert await socket.accepted()
            await socket.send(bravest_besting_frame(1, actor, SocialBreakState.YIELD))
            assert (await socket.receive_json())["type"] == "ack"
            # The talked-down bravest's slots refresh (#650).
            assert (await socket.receive_json())["type"] == "refresh"
        await taunt_service.drain_jobs()

        assert [job.bravest_actor for job in await _taunt_jobs(session, actor)] == [BRAVEST_ACTOR]
        [taught] = await _taught_jobs(session, actor)
        assert taught.teacher_persona_id == BRAVEST_EVENT_ID

    async def test_a_bravest_that_fled_schedules_nothing(
        self, open_link: Callable[..., LinkSocket], session: AsyncSession, actor: str
    ) -> None:
        async with open_link() as socket:
            assert await socket.accepted()
            await socket.send(bravest_besting_frame(1, actor, SocialBreakState.FLEE))
            assert (await socket.receive_json())["type"] == "ack"

        assert await _taunt_jobs(session, actor) == []

    async def test_a_returned_frame_rearms_acks_and_logs_the_return(
        self,
        open_link: Callable[..., LinkSocket],
        session: AsyncSession,
        actor: str,
        caplog: pytest.LogCaptureFixture,
    ) -> None:
        async with open_link() as socket:
            assert await socket.accepted()
            await socket.send(_bravest_death_frame(1, actor))
            assert (await socket.receive_json())["type"] == "ack"
            await taunt_service.drain_jobs()
            with caplog.at_level(logging.INFO, logger="isekai_oracle.api.link"):
                await socket.send(_returned_frame(2, actor, epoch="epoch-1"))
                reply = await socket.receive_json()

        assert reply == {"type": "ack", "seq": reply["seq"], "payload": {"seq": 2}}
        assert [job.rearmed_at is not None for job in await _taunt_jobs(session, actor)] == [True]
        records = [record for record in caplog.records if record.message == "link_returned_reported"]
        assert len(records) == 1
        assert logged_text(records[0], "actor") == actor
        assert logged_number(records[0], "deepest_floor") == 7
        assert logged_text(records[0], "epoch") == "epoch-1"

    async def test_a_returned_frame_without_an_epoch_omits_it_from_the_log(
        self, open_link: Callable[..., LinkSocket], actor: str, caplog: pytest.LogCaptureFixture
    ) -> None:
        async with open_link() as socket:
            assert await socket.accepted()
            with caplog.at_level(logging.INFO, logger="isekai_oracle.api.link"):
                await socket.send(_returned_frame(1, actor))
                assert (await socket.receive_json())["type"] == "ack"

        records = [record for record in caplog.records if record.message == "link_returned_reported"]
        assert len(records) == 1
        assert "epoch" not in records[0].__dict__

    async def test_the_owners_own_death_rearms_its_taunt(
        self, open_link: Callable[..., LinkSocket], session: AsyncSession, actor: str
    ) -> None:
        async with open_link() as socket:
            assert await socket.accepted()
            await socket.send(_bravest_death_frame(1, actor))
            assert (await socket.receive_json())["type"] == "ack"
            await taunt_service.drain_jobs()
            await socket.send(
                {"type": "death", "seq": 2, "payload": {"actor": actor, "floor": 6, "killer": "x", "t_ms": 1}}
            )
            assert (await socket.receive_json())["type"] == "ack"

        assert [job.rearmed_at is not None for job in await _taunt_jobs(session, actor)] == [True]

    # The bravest's death also enqueues the Chorus's reward (RFC 0008 A3);
    # parked, so its grant frame cannot land between the frames this test counts.
    @pytest.mark.usefixtures("parked_invention_jobs")
    async def test_a_stored_taunt_is_pushed_once_and_resent_only_by_hello(
        self,
        open_link: Callable[..., LinkSocket],
        session: AsyncSession,
        actor: str,
    ) -> None:
        await floor_with_bravest(session, settings.world_id)

        async with open_link() as socket:
            assert await socket.accepted()
            await socket.send(_bravest_death_frame(1, actor))
            assert (await socket.receive_json())["type"] == "ack"
            # The bravest kill's slots refresh (#633), not the taunt push.
            slots_refresh = await socket.receive_json()
            assert slots_refresh["type"] == "refresh"
            assert "slots" in slots_refresh["payload"]
            await taunt_service.drain_jobs()

            await socket.send(_event_frame(2, actor))
            assert (await socket.receive_json())["type"] == "ack"
            pushed = await socket.receive_json()

            await socket.send(_event_frame(3, actor, t_ticks=1000))
            assert (await socket.receive_json())["type"] == "ack"
            await socket.send(hello_frame(4))
            unnamed_hello = await socket.receive_json()

            await socket.send(hello_frame(5, actors=[actor]))
            named_hello = await socket.receive_json()

        assert pushed["type"] == "refresh"
        assert set(pushed["payload"]) == {"floor", "taunts"}
        assert [taunt["actor"] for taunt in pushed["payload"]["taunts"]] == [actor]
        assert pushed["payload"]["taunts"][0]["text"] == TAUNT_LINE
        # Nothing between the second ack and the hello reply: the push was not repeated.
        assert unnamed_hello["type"] == "hello"
        assert "taunts" not in unnamed_hello["payload"]
        assert named_hello["type"] == "hello"
        assert named_hello["payload"]["taunts"] == pushed["payload"]["taunts"]

    # The bravest's death also enqueues the Chorus's reward (RFC 0008 A3);
    # parked, so its grant frame cannot land between the frames this test counts.
    @pytest.mark.usefixtures("parked_invention_jobs")
    async def test_an_ack_leaves_a_stored_taunt_for_the_next_event(
        self,
        open_link: Callable[..., LinkSocket],
        session: AsyncSession,
        actor: str,
    ) -> None:
        """Pins the left-alone decision (#614): a late taunt is held behind any menu anyway, so no ack drains it."""
        await floor_with_bravest(session, settings.world_id)

        async with open_link() as socket:
            assert await socket.accepted()
            await socket.send(_bravest_death_frame(1, actor))
            death_ack = await socket.receive_json()
            assert death_ack["type"] == "ack"
            # The bravest kill's slots refresh (#633), not the taunt push.
            slots_refresh = await socket.receive_json()
            assert slots_refresh["type"] == "refresh"
            assert "slots" in slots_refresh["payload"]
            await taunt_service.drain_jobs()

            await socket.send({"type": "ack", "seq": 2, "payload": {"seq": death_ack["seq"]}})
            await socket.send(_event_frame(3, actor))
            reply = await socket.receive_json()
            pushed = await socket.receive_json()

        assert reply["type"] == "ack"
        assert reply["payload"]["seq"] == 3
        assert pushed["type"] == "refresh"
        assert set(pushed["payload"]) == {"floor", "taunts"}

    @pytest.mark.usefixtures("parked_invention_jobs")
    async def test_a_prepared_taunt_rides_the_death_reply_itself(
        self, open_link: Callable[..., LinkSocket], session: AsyncSession, actor: str
    ) -> None:
        """#1256: a killer that walks straight to the stairs sends nothing more, so the kill's own reply carries it."""
        await seed_taunt_line(session, await floor_with_bravest(session, settings.world_id), PREPARED_TAUNT)

        with capture_logs(link_api.LOGGER, logging.INFO) as records:
            async with open_link() as socket:
                assert await socket.accepted()
                await socket.send(hello_frame(1, actors=[actor]))
                assert (await socket.receive_json())["type"] == "hello"
                await socket.send(_bravest_death_frame(2, actor))
                frames = [await socket.receive_json() for _ in range(3)]
                await socket.send(hello_frame(3, actors=[actor]))
                resent = await socket.receive_json()

        assert [frame["type"] for frame in frames] == ["ack", "refresh", "refresh"]
        assert "slots" in frames[1]["payload"]
        assert set(frames[2]["payload"]) == {"floor", "taunts"}
        [taunt] = frames[2]["payload"]["taunts"]
        assert (taunt["actor"], taunt["floor"], taunt["text"]) == (actor, TAUNT_FLOOR, PREPARED_TAUNT)
        assert resent["payload"]["taunts"] == [taunt]
        sent = logged_named(records, "link_taunt_sent")
        assert [(logged_text(r, "actor"), logged_text(r, "via")) for r in sent] == [
            (actor, "refresh"),
            (actor, "hello"),
        ]
        assert not any(hasattr(record, "text") for record in sent)

    @pytest.mark.usefixtures("parked_invention_jobs")
    async def test_a_prepared_taunt_rides_the_talk_downs_reply(
        self, open_link: Callable[..., LinkSocket], session: AsyncSession, actor: str
    ) -> None:
        await seed_taunt_line(session, await floor_with_bravest(session, settings.world_id), PREPARED_TAUNT)

        with capture_logs(link_api.LOGGER, logging.INFO) as records:
            async with open_link() as socket:
                assert await socket.accepted()
                await socket.send(bravest_besting_frame(1, actor, SocialBreakState.YIELD))
                frames = [await socket.receive_json() for _ in range(3)]

        assert frames[0]["type"] == "ack"
        [taunts] = [payload["taunts"] for payload in refresh_payloads(frames) if "taunts" in payload]
        assert [taunt["text"] for taunt in taunts] == [PREPARED_TAUNT]
        # The besting is a credited event on floor five, so that is the deepest floor the oracle has seen.
        [sent] = logged_named(records, "link_taunt_sent")
        assert logged_number(sent, "floor") == TAUNT_FLOOR

    async def test_a_send_logs_the_actors_last_seen_floor_not_the_taunts(
        self, open_link: Callable[..., LinkSocket], session: AsyncSession, actor: str
    ) -> None:
        """What a late card needs from the log: how far the body had walked when its line left."""
        await seed_taunt_line(session, await floor_with_bravest(session, settings.world_id), PREPARED_TAUNT)
        killed = DeathPayload(actor=BRAVEST_ACTOR, floor=TAUNT_FLOOR, killer=actor, t_ms=1)
        await taunt_service.schedule_taunt_for_death(session, settings.world_id, killed)
        deeper = make_event(actor=actor, verb=Verb.INTIMIDATE, ctx=make_ctx(floor=7)).model_dump(
            mode="json", by_alias=True
        )

        with capture_logs(link_api.LOGGER, logging.INFO) as records:
            async with open_link() as socket:
                assert await socket.accepted()
                await socket.send({"type": "event", "seq": 1, "payload": deeper})
                assert (await socket.receive_json())["type"] == "ack"
                assert "taunts" in (await socket.receive_json())["payload"]
                await socket.send(hello_frame(2, actors=[actor]))
                assert "taunts" in (await socket.receive_json())["payload"]

        sent = logged_named(records, "link_taunt_sent")
        assert [(logged_text(r, "via"), logged_number(r, "floor")) for r in sent] == [("refresh", 7), ("hello", 7)]

    async def test_a_taunt_rearmed_before_its_push_is_dropped_and_logged(
        self, open_link: Callable[..., LinkSocket], session: AsyncSession, actor: str
    ) -> None:
        await seed_taunt_line(session, await floor_with_bravest(session, settings.world_id), PREPARED_TAUNT)
        killed = DeathPayload(actor=BRAVEST_ACTOR, floor=TAUNT_FLOOR, killer=actor, t_ms=1)
        await taunt_service.schedule_taunt_for_death(session, settings.world_id, killed)
        await taunt_service.rearm_taunt(session, actor)

        with capture_logs(link_api.LOGGER, logging.INFO) as records:
            async with open_link() as socket:
                assert await socket.accepted()
                await socket.send(_event_frame(1, actor))
                assert (await socket.receive_json())["type"] == "ack"
                await socket.send(hello_frame(2))
                assert (await socket.receive_json())["type"] == "hello"

        [dropped] = logged_named(records, "link_taunt_dropped")
        assert (logged_text(dropped, "actor"), logged_text(dropped, "reason")) == (actor, "rearmed")
        assert "link_taunt_sent" not in logged_events(records)

    async def test_a_death_that_owes_the_killer_nothing_leaves_another_bodys_taunt_due(
        self, open_link: Callable[..., LinkSocket], session: AsyncSession, actor_factory: Callable[[], str]
    ) -> None:
        """The death push is gated on the killer's own line: no other death drains the due-set."""
        await seed_taunt_line(session, await floor_with_bravest(session, settings.world_id), PREPARED_TAUNT)
        owed, killer = actor_factory(), actor_factory()
        killed = DeathPayload(actor=BRAVEST_ACTOR, floor=TAUNT_FLOOR, killer=owed, t_ms=1)

        async with open_link() as socket:
            assert await socket.accepted()
            await socket.send(hello_frame(1, actors=[owed, killer]))
            assert (await socket.receive_json())["type"] == "hello"
            # A whole exchange that drains nothing, so the hello's own drain is over before the taunt is due.
            await socket.send(_returned_frame(2, killer))
            assert (await socket.receive_json())["type"] == "ack"
            await taunt_service.schedule_taunt_for_death(session, settings.world_id, killed)
            husk = {"actor": "enemy:husk:6", "floor": 6, "killer": killer, "t_ms": 1}
            await socket.send({"type": "death", "seq": 3, "payload": husk})
            assert (await socket.receive_json())["type"] == "ack"
            await socket.send(hello_frame(4))
            assert (await socket.receive_json())["type"] == "hello"

        assert link_service.actor_taunt_due() == [owed]


PREPARED_TAUNT = "I heard the one above me go quiet. Come down and hear why."

RUN_A = "run:a"
RUN_B = "run:b"
LINK_LOGGER = "isekai_oracle.api.link"
# How long the winning claim holds its insert open for the losing one to be issued.
CLAIM_GATE_TIMEOUT_S = 2.0
RUN_SERVICE_LOGGER = "isekai_oracle.services.run_service"


async def _run_count(session: AsyncSession) -> int:
    result = await session.execute(select(func.count()).select_from(Run))
    return int(result.scalar_one())


async def _open_run(session_maker: async_sessionmaker[AsyncSession], run_id: str) -> Run:
    row = await run_row(session_maker, run_id)
    assert row is not None, run_id
    return row


@pytest.mark.usefixtures("parked_invention_jobs")
class TestRunBinding:
    """RFC 0010 S2 over the link: ``hello.run`` binds a run, frames fold into it, ``run_ended`` closes it."""

    @pytest.fixture(autouse=True)
    def stub_models(self, serve_persona: Callable[..., StubClient]) -> None:
        """The deaths and bestings here schedule a taunt and a backfill; neither may reach a real client."""
        serve_persona(taunt_service, persona_response(TAUNT_LINE))
        serve_persona(backfill_service, persona_response("A new face stands where the old one fell."))

    async def _hello(self, open_link: Callable[..., LinkSocket], actors: list[str] | None, run: str | None) -> None:
        async with open_link() as socket:
            assert await socket.accepted()
            await socket.send(hello_frame(1, actors=actors, run=run))
            assert (await socket.receive_json())["type"] == "hello"

    async def test_a_hello_naming_a_run_creates_it_once(
        self,
        open_link: Callable[..., LinkSocket],
        session: AsyncSession,
        session_maker: async_sessionmaker[AsyncSession],
        actor: str,
    ) -> None:
        await self._hello(open_link, [actor], RUN_A)
        await self._hello(open_link, [actor], RUN_A)

        assert await _run_count(session) == 1
        row = await _open_run(session_maker, RUN_A)
        assert (row.actors, row.ended_at) == ([actor], None)

    async def test_a_new_run_hello_for_the_same_body_records_an_abandoned_candidate_and_leaves_the_old_run_open(
        self, open_link: Callable[..., LinkSocket], session_maker: async_sessionmaker[AsyncSession], actor: str
    ) -> None:
        await self._hello(open_link, [actor], RUN_A)
        await self._hello(open_link, [actor], RUN_B)

        old = await _open_run(session_maker, RUN_A)
        assert (old.ended_at, old.reason) == (None, None)
        async with session_maker() as fresh:
            transitions = (await fresh.execute(select(RunTransition).where(RunTransition.run_id == RUN_A))).scalars()
            assert [(row.prior_reason, row.new_reason, row.actor_match_basis) for row in transitions] == [
                (None, "abandoned", "actor_intersection")
            ]
        assert (await _open_run(session_maker, RUN_B)).ended_at is None

    async def test_a_hello_naming_no_run_binds_nothing(
        self, open_link: Callable[..., LinkSocket], session: AsyncSession, actor: str
    ) -> None:
        await self._hello(open_link, [actor], None)

        assert await _run_count(session) == 0

    async def test_a_hello_naming_no_bodies_abandons_nothing(
        self,
        open_link: Callable[..., LinkSocket],
        session: AsyncSession,
        session_maker: async_sessionmaker[AsyncSession],
        actor: str,
    ) -> None:
        await seed_run(session, RUN_A, [actor])

        await self._hello(open_link, None, RUN_B)

        assert (await _open_run(session_maker, RUN_A)).ended_at is None
        assert (await _open_run(session_maker, RUN_B)).actors == []

    async def test_three_hellos_union_the_bodies_and_then_record_an_abandoned_candidate(
        self, open_link: Callable[..., LinkSocket], session_maker: async_sessionmaker[AsyncSession], actor: str
    ) -> None:
        """R8 over sockets: the game sends no ``actors`` until it hosts a body."""
        await self._hello(open_link, None, RUN_A)
        await self._hello(open_link, [actor], RUN_A)
        assert (await _open_run(session_maker, RUN_A)).actors == [actor]

        await self._hello(open_link, [actor], RUN_B)

        old = await _open_run(session_maker, RUN_A)
        assert (old.ended_at, old.reason) == (None, None)
        async with session_maker() as fresh:
            transitions = (await fresh.execute(select(RunTransition).where(RunTransition.run_id == RUN_A))).scalars()
            assert [(row.prior_reason, row.new_reason, row.actor_match_basis) for row in transitions] == [
                (None, "abandoned", "actor_intersection")
            ]

    async def test_frames_on_a_bound_socket_fold_once_even_when_replayed_ahead_of_the_next_hello(
        self,
        open_link: Callable[..., LinkSocket],
        session: AsyncSession,
        session_maker: async_sessionmaker[AsyncSession],
        actor: str,
    ) -> None:
        document = await generate_floor(session, settings.world_id, FLOOR, seed_for_world(settings.world_id))
        persona = document.personas[0]
        await floor_with_bravest(session, settings.world_id)
        persona_death = {
            "type": "death",
            "seq": 3,
            "payload": {"actor": f"npc:{persona.id}", "floor": FLOOR, "killer": actor, "t_ms": 9000},
        }
        frames = [
            _event_frame(2, actor),
            persona_death,
            bravest_besting_frame(4, actor, SocialBreakState.YIELD),
            _bravest_death_frame(5, actor),
        ]

        async with open_link() as socket:
            assert await socket.accepted()
            await socket.send(hello_frame(1, actors=[actor], run=RUN_A))
            assert (await socket.receive_json())["type"] == "hello"
            for frame in frames:
                await socket.send(frame)
                while (await socket.receive_json())["type"] != "ack":
                    pass
        first = run_record.load((await _open_run(session_maker, RUN_A)).record)

        with capture_logs(logging.getLogger(RUN_SERVICE_LOGGER), logging.INFO) as records:
            async with open_link() as socket:
                assert await socket.accepted()
                for frame in frames:
                    await socket.send(frame)
                    while (await socket.receive_json())["type"] != "ack":
                        pass
                await socket.send(hello_frame(6, actors=[actor], run=RUN_A))
                while (await socket.receive_json())["type"] != "hello":
                    pass
        await taunt_service.drain_jobs()
        await backfill_service.drain_jobs()

        assert first["floors"][str(FLOOR)]["killed"] == {persona.id: {"name": persona.name, "killers": ["player"]}}
        assert first["bravest"] == {
            BRAVEST_EVENT_ID: {"floor": TAUNT_FLOOR, "name": "Hesk", "paths": ["death", "yield"]}
        }
        assert first["floors"]["1"]["verbs"] == {"intimidate": 1}
        assert run_record.load((await _open_run(session_maker, RUN_A)).record) == first
        assert "run_fold_skipped" not in logged_events(records)

    async def test_frames_ahead_of_a_runs_first_hello_are_dropped(
        self, open_link: Callable[..., LinkSocket], session_maker: async_sessionmaker[AsyncSession], actor: str
    ) -> None:
        with capture_logs(logging.getLogger(RUN_SERVICE_LOGGER), logging.INFO) as records:
            async with open_link() as socket:
                assert await socket.accepted()
                await socket.send(_event_frame(1, actor))
                assert (await socket.receive_json())["type"] == "ack"
                await socket.send(hello_frame(2, actors=[actor], run=RUN_A))
                while (await socket.receive_json())["type"] != "hello":
                    pass

        skipped = [record for record in records if record.getMessage() == "run_fold_skipped"]
        assert [logged_text(record, "why") for record in skipped] == ["no_open_run"]
        assert (await _open_run(session_maker, RUN_A)).record == {}

    async def test_a_run_ended_is_acked_and_closes_the_run_once(
        self, open_link: Callable[..., LinkSocket], session_maker: async_sessionmaker[AsyncSession], actor: str
    ) -> None:
        with (
            capture_logs(logging.getLogger(LINK_LOGGER), logging.INFO) as link_records,
            capture_logs(logging.getLogger(RUN_SERVICE_LOGGER), logging.INFO) as run_records,
        ):
            async with open_link() as socket:
                assert await socket.accepted()
                await socket.send(hello_frame(1, actors=[actor], run=RUN_A))
                assert (await socket.receive_json())["type"] == "hello"
                await socket.send(_run_ended_frame(2, RUN_A, actors=[actor]))
                first = await socket.receive_json()
                closed = await _open_run(session_maker, RUN_A)
                await socket.send(_run_ended_frame(3, RUN_A, reason="returned", actors=[actor]))
                second = await socket.receive_json()

        assert first == {"type": "ack", "seq": first["seq"], "payload": {"seq": 2}}
        assert second == {"type": "ack", "seq": second["seq"], "payload": {"seq": 3}}
        assert closed.ended_at is not None
        assert closed.reason is RunReason.DEATH
        after = await _open_run(session_maker, RUN_A)
        assert (after.ended_at, after.reason) == (closed.ended_at, RunReason.DEATH)
        assert "link_unexpected_frame" not in logged_events(link_records)
        assert [record.getMessage() for record in run_records if "run_ended" in record.getMessage()] == [
            "link_run_ended",
            "link_run_ended_ignored",
        ]

    async def test_a_death_run_ended_is_acked_after_the_new_rotations_floor_zero_exists(
        self, open_link: Callable[..., LinkSocket], session_maker: async_sessionmaker[AsyncSession], actor: str
    ) -> None:
        """R12: floor 0 is built inline before the ack, so the next run's ``GET floors/0`` finds it.

        RFC 0010 D-WHEEL.
        """
        async with open_link() as socket:
            assert await socket.accepted()
            await socket.send(hello_frame(1, actors=[actor], run=RUN_A))
            assert (await socket.receive_json())["type"] == "hello"
            await socket.send(_run_ended_frame(2, RUN_A, actors=[actor]))
            ack = await socket.receive_json()
            async with session_maker() as fresh:
                at_ack = await floor_row(fresh, settings.world_id, 0, 1)

        assert ack == {"type": "ack", "seq": ack["seq"], "payload": {"seq": 2}}
        assert at_ack is not None
        assert at_ack.document["rotation"] == 1

    async def test_a_returned_run_ended_builds_no_floor_zero(
        self, open_link: Callable[..., LinkSocket], session_maker: async_sessionmaker[AsyncSession], actor: str
    ) -> None:
        async with open_link() as socket:
            assert await socket.accepted()
            await socket.send(hello_frame(1, actors=[actor], run=RUN_A))
            assert (await socket.receive_json())["type"] == "hello"
            await socket.send(_run_ended_frame(2, RUN_A, reason="returned", actors=[actor]))
            assert (await socket.receive_json())["type"] == "ack"

        async with session_maker() as fresh:
            assert await floor_row(fresh, settings.world_id, 0, 1) is None
        assert await world_record_row(session_maker, settings.world_id) is None

    async def test_a_run_ended_before_its_hello_closes_the_run(
        self, open_link: Callable[..., LinkSocket], session_maker: async_sessionmaker[AsyncSession], actor: str
    ) -> None:
        async with open_link() as socket:
            assert await socket.accepted()
            await socket.send(_run_ended_frame(1, RUN_A, reason="returned", actors=[actor]))
            assert (await socket.receive_json())["type"] == "ack"
            await socket.send(hello_frame(2, actors=[actor], run=RUN_A))
            assert (await socket.receive_json())["type"] == "hello"

        row = await _open_run(session_maker, RUN_A)
        assert (row.reason, row.actors) == (RunReason.RETURNED, [actor])
        assert row.ended_at is not None

    async def test_the_disconnect_names_the_bound_run(self, open_link: Callable[..., LinkSocket], actor: str) -> None:
        with capture_logs(logging.getLogger(LINK_LOGGER), logging.INFO) as records:
            await self._hello(open_link, [actor], RUN_A)
            await self._hello(open_link, [actor], None)

        disconnects = [record for record in records if record.getMessage() == "link_disconnected"]
        assert [record.__dict__.get("run") for record in disconnects] == [RUN_A, None]


async def _receive(socket: LinkSocket, count: int) -> list[dict[str, Any]]:
    """Exactly ``count`` frames, in arrival order."""
    return [await socket.receive_json() for _ in range(count)]


async def _greet_and_settle(socket: LinkSocket, actor: str, run: str) -> None:
    """Greet as ``actor`` in ``run`` and return once that greeting's whole handler has finished.

    The ``hello`` reply is sent ahead of the vitals snapshot, so receiving it proves nothing
    about the rest. ``reply_to`` reads on to the ack of a ``world_shaped`` barrier, which the
    oracle handles only after the greeting's whole handler has returned.
    """
    frames = await reply_to(socket, hello_frame(1, actors=[actor], run=run), 2)
    assert _types(frames) == ["hello"]


async def _ledger_keys(session: AsyncSession) -> list[str]:
    result = await session.execute(select(col(IngestedEvent.event_id)))
    return sorted(result.scalars().all())


def _types(frames: list[dict[str, Any]]) -> list[str]:
    return [frame["type"] for frame in frames]


class TestMeditateBoundPerRun:
    """#283: the once-per-floor calm bound is per ``(world, run, actor, floor)``, so it survives a reconnect.

    RFC 0010 D-RUN. A ``meditate``
    frame names no run, so the run is found by actor; with none open the
    per-socket set stays as the fail-open fallback. A credited meditation
    replies ``ack`` then ``refresh``; a refused one replies ``ack`` alone, and
    a hello that follows it with no refresh in between proves it. Once an actor
    holds calm, a hello naming it replies ``hello`` then one growth ``refresh``.
    """

    @pytest.mark.parametrize("hello_first", [True, False], ids=["after_hello", "ahead_of_hello"])
    async def test_a_second_meditation_for_the_same_run_actor_and_floor_credits_nothing_after_a_reconnect(
        self, open_link: Callable[..., LinkSocket], session: AsyncSession, actor: str, hello_first: bool
    ) -> None:
        """AC1. The ahead-of-hello shape is what the game's ``LinkBuffer`` replays on reconnect (R2)."""
        async with open_link() as first_socket:
            assert await first_socket.accepted()
            await first_socket.send(hello_frame(1, actors=[actor], run=RUN_A))
            assert (await first_socket.receive_json())["type"] == "hello"
            await first_socket.send(_meditate_frame(2, actor, floor=1, t_ms=1000))
            assert _types(await _receive(first_socket, 2)) == ["ack", "refresh"]

        async with open_link() as second_socket:
            assert await second_socket.accepted()
            if hello_first:
                await second_socket.send(hello_frame(1, actors=[actor], run=RUN_A))
                assert _types(await _receive(second_socket, 2)) == ["hello", "refresh"]
                await second_socket.send(_meditate_frame(2, actor, floor=1, t_ms=1000))
                assert _types(await _receive(second_socket, 1)) == ["ack"]
                await second_socket.send(hello_frame(3))
                assert _types(await _receive(second_socket, 1)) == ["hello"]
            else:
                await second_socket.send(_meditate_frame(1, actor, floor=1, t_ms=1000))
                await second_socket.send(hello_frame(2, actors=[actor], run=RUN_A))
                assert _types(await _receive(second_socket, 3)) == ["ack", "hello", "refresh"]

        assert await _calm_proficiency(session, actor) == pytest.approx(
            proficiency_from_use_count(CALM_CREDIT_PER_MEDITATION)
        )

    async def test_a_new_floor_still_credits_after_a_reconnect_in_the_same_run(
        self, open_link: Callable[..., LinkSocket], actor: str
    ) -> None:
        async with open_link() as first_socket:
            assert await first_socket.accepted()
            await first_socket.send(hello_frame(1, actors=[actor], run=RUN_A))
            assert (await first_socket.receive_json())["type"] == "hello"
            await first_socket.send(_meditate_frame(2, actor, floor=1, t_ms=1000))
            assert (await first_socket.receive_json())["type"] == "ack"
            first = await first_socket.receive_json()

        async with open_link() as second_socket:
            assert await second_socket.accepted()
            await second_socket.send(hello_frame(1, actors=[actor], run=RUN_A))
            assert _types(await _receive(second_socket, 2)) == ["hello", "refresh"]
            await second_socket.send(_meditate_frame(2, actor, floor=2, t_ms=2000))
            assert (await second_socket.receive_json())["type"] == "ack"
            second = await second_socket.receive_json()

        assert second["type"] == "refresh"
        assert second["payload"]["floor"] == 2
        assert second["payload"]["vitals"]["calm_bonus"] > first["payload"]["vitals"]["calm_bonus"]

    async def test_a_second_body_in_the_same_run_is_bound_on_its_own(
        self, open_link: Callable[..., LinkSocket], session: AsyncSession, actor_factory: Callable[[], str]
    ) -> None:
        one, two = actor_factory(), actor_factory()
        async with open_link() as socket:
            assert await socket.accepted()
            await socket.send(hello_frame(1, actors=[one, two], run=RUN_A))
            assert _types(await _receive(socket, 1)) == ["hello"]
            await socket.send(_meditate_frame(2, one, floor=1, t_ms=1000))
            assert _types(await _receive(socket, 2)) == ["ack", "refresh"]
            await socket.send(_meditate_frame(3, two, floor=1, t_ms=1000))
            assert _types(await _receive(socket, 2)) == ["ack", "refresh"]
            await socket.send(_meditate_frame(4, one, floor=1, t_ms=2000))
            assert _types(await _receive(socket, 1)) == ["ack"]
            await socket.send(hello_frame(5))
            assert _types(await _receive(socket, 1)) == ["hello"]

        for body in (one, two):
            assert await _calm_proficiency(session, body) == pytest.approx(
                proficiency_from_use_count(CALM_CREDIT_PER_MEDITATION)
            )

    async def test_a_new_run_credits_the_same_floor_again_on_a_new_socket(
        self, open_link: Callable[..., LinkSocket], session: AsyncSession, actor: str
    ) -> None:
        """AC2. RUN_A stays open (a hello closes nothing); RUN_B is newest and names the body, so it wins."""
        async with open_link() as first_socket:
            assert await first_socket.accepted()
            await first_socket.send(hello_frame(1, actors=[actor], run=RUN_A))
            assert (await first_socket.receive_json())["type"] == "hello"
            await first_socket.send(_meditate_frame(2, actor, floor=1, t_ms=1000))
            assert _types(await _receive(first_socket, 2)) == ["ack", "refresh"]

        async with open_link() as second_socket:
            assert await second_socket.accepted()
            await second_socket.send(hello_frame(1, actors=[actor], run=RUN_B))
            assert _types(await _receive(second_socket, 2)) == ["hello", "refresh"]
            await second_socket.send(_meditate_frame(2, actor, floor=1, t_ms=1000))
            assert _types(await _receive(second_socket, 2)) == ["ack", "refresh"]

        assert await _calm_proficiency(session, actor) == pytest.approx(
            proficiency_from_use_count(2 * CALM_CREDIT_PER_MEDITATION)
        )

    async def test_a_new_run_named_on_the_same_socket_credits_the_same_floor_again(
        self, open_link: Callable[..., LinkSocket], session: AsyncSession, actor: str
    ) -> None:
        """AC2 on a reused socket: the game's ``name_run`` sends a fresh hello, so the socket set cannot decide."""
        async with open_link() as socket:
            assert await socket.accepted()
            await socket.send(hello_frame(1, actors=[actor], run=RUN_A))
            assert _types(await _receive(socket, 1)) == ["hello"]
            await socket.send(_meditate_frame(2, actor, floor=1, t_ms=1000))
            assert _types(await _receive(socket, 2)) == ["ack", "refresh"]
            await socket.send(hello_frame(3, actors=[actor], run=RUN_B))
            assert _types(await _receive(socket, 2)) == ["hello", "refresh"]
            await socket.send(_meditate_frame(4, actor, floor=1, t_ms=2000))
            assert _types(await _receive(socket, 2)) == ["ack", "refresh"]

        assert await _calm_proficiency(session, actor) == pytest.approx(
            proficiency_from_use_count(2 * CALM_CREDIT_PER_MEDITATION)
        )

    async def test_a_stale_run_and_a_newer_run_naming_no_bodies_fail_open_to_the_socket(
        self, open_link: Callable[..., LinkSocket], session: AsyncSession, actor: str
    ) -> None:
        """R4: the actor's run is ambiguous, so the bound stays on the socket and never refuses a credit."""
        async with open_link() as first_socket:
            assert await first_socket.accepted()
            await first_socket.send(hello_frame(1, actors=[actor], run=RUN_A))
            assert (await first_socket.receive_json())["type"] == "hello"
            await first_socket.send(_meditate_frame(2, actor, floor=1, t_ms=1000))
            assert _types(await _receive(first_socket, 2)) == ["ack", "refresh"]

        async with open_link() as second_socket:
            assert await second_socket.accepted()
            await second_socket.send(hello_frame(1, run=RUN_B))
            assert _types(await _receive(second_socket, 1)) == ["hello"]
            await second_socket.send(_meditate_frame(2, actor, floor=1, t_ms=2000))
            assert _types(await _receive(second_socket, 2)) == ["ack", "refresh"]
            await second_socket.send(_meditate_frame(3, actor, floor=1, t_ms=3000))
            assert _types(await _receive(second_socket, 1)) == ["ack"]
            await second_socket.send(hello_frame(4))
            assert _types(await _receive(second_socket, 1)) == ["hello"]

        assert await _calm_proficiency(session, actor) == pytest.approx(
            proficiency_from_use_count(2 * CALM_CREDIT_PER_MEDITATION)
        )
        assert await _ledger_keys(session) == [json.dumps(["meditate", settings.world_id, RUN_A, actor, 1])]

    async def test_a_meditation_claims_one_ledger_row_keyed_on_world_run_actor_and_floor(
        self, open_link: Callable[..., LinkSocket], session: AsyncSession, actor: str
    ) -> None:
        """The key is a JSON list of world, run, actor and floor, so an actor id's colons cannot alias."""
        async with open_link() as socket:
            assert await socket.accepted()
            await socket.send(hello_frame(1, actors=[actor], run=RUN_A))
            assert (await socket.receive_json())["type"] == "hello"
            await socket.send(_meditate_frame(2, actor, floor=1, t_ms=1000))
            assert _types(await _receive(socket, 2)) == ["ack", "refresh"]

        assert await _ledger_keys(session) == [json.dumps(["meditate", settings.world_id, RUN_A, actor, 1])]

    @pytest.mark.parametrize("run_state", ["absent", "closed"])
    async def test_with_no_open_run_the_bound_stays_on_the_socket_and_claims_nothing(
        self, open_link: Callable[..., LinkSocket], session: AsyncSession, actor: str, run_state: str
    ) -> None:
        """Fail-open: no run to key on, so a new socket credits again, exactly as before the ledger bound."""
        if run_state == "closed":
            await seed_run(session, RUN_A, [actor], ended_at=datetime.now(UTC), reason=RunReason.DEATH)

        async with open_link() as first_socket:
            assert await first_socket.accepted()
            await first_socket.send(_meditate_frame(1, actor, floor=1, t_ms=1000))
            assert _types(await _receive(first_socket, 2)) == ["ack", "refresh"]
            await first_socket.send(_meditate_frame(2, actor, floor=1, t_ms=2000))
            assert _types(await _receive(first_socket, 1)) == ["ack"]
            await first_socket.send(hello_frame(3))
            assert _types(await _receive(first_socket, 1)) == ["hello"]

        async with open_link() as second_socket:
            assert await second_socket.accepted()
            await second_socket.send(_meditate_frame(1, actor, floor=1, t_ms=1000))
            assert _types(await _receive(second_socket, 2)) == ["ack", "refresh"]

        assert await _calm_proficiency(session, actor) == pytest.approx(
            proficiency_from_use_count(2 * CALM_CREDIT_PER_MEDITATION)
        )
        assert await _ledger_keys(session) == []

    async def test_a_claimed_meditation_whose_credit_never_lands_is_not_credited_on_the_next_socket(
        self,
        open_link: Callable[..., LinkSocket],
        session: AsyncSession,
        actor: str,
        monkeypatch: pytest.MonkeyPatch,
    ) -> None:
        """R3: the claim commits before the credit, so a credit that fails loses one credit, never doubles it."""
        real_credit = credit_service.credit_meditation
        credit_lands = False

        async def credit(own: AsyncSession, payload: MeditatePayload) -> VitalCreditDelta:
            if credit_lands:
                return await real_credit(own, payload)
            return VitalCreditDelta(
                actor=payload.actor, kind=VitalKind.CALM, event_id="", use_count=0.0, proficiency=0.0, credit=0.0
            )

        monkeypatch.setattr(credit_service, "credit_meditation", credit)

        async with open_link() as first_socket:
            assert await first_socket.accepted()
            await first_socket.send(hello_frame(1, actors=[actor], run=RUN_A))
            assert _types(await _receive(first_socket, 1)) == ["hello"]
            await first_socket.send(_meditate_frame(2, actor, floor=1, t_ms=1000))
            assert _types(await _receive(first_socket, 1)) == ["ack"]
            await first_socket.send(hello_frame(3))
            assert _types(await _receive(first_socket, 1)) == ["hello"]

        credit_lands = True
        async with open_link() as second_socket:
            assert await second_socket.accepted()
            await second_socket.send(hello_frame(1, actors=[actor], run=RUN_A))
            assert _types(await _receive(second_socket, 1)) == ["hello"]
            await second_socket.send(_meditate_frame(2, actor, floor=1, t_ms=1000))
            assert _types(await _receive(second_socket, 1)) == ["ack"]
            await second_socket.send(hello_frame(3))
            assert _types(await _receive(second_socket, 1)) == ["hello"]

        assert await _calm_proficiency(session, actor) is None

    async def test_a_settled_greeting_has_finished_its_vitals_snapshot(
        self, open_link: Callable[..., LinkSocket], actor: str, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        """The ``hello`` reply is sent ahead of the snapshot, so settling must outlast the whole handler."""
        real_send_hello_vitals = LinkConnection.send_hello_vitals
        entered = asyncio.Event()
        release = asyncio.Event()

        async def held(connection: LinkConnection, own: AsyncSession, actors: list[str]) -> None:
            if actors == [actor]:
                entered.set()
                await release.wait()
            await real_send_hello_vitals(connection, own, actors)

        monkeypatch.setattr(LinkConnection, "send_hello_vitals", held)

        async with open_link() as socket:
            assert await socket.accepted()
            task = asyncio.create_task(_greet_and_settle(socket, actor, RUN_A))
            try:
                async with asyncio.timeout(RECEIVE_TIMEOUT_S):
                    await entered.wait()
                done, _ = await asyncio.wait({task}, timeout=0.2)
                assert not done
            finally:
                release.set()
                await task

    async def test_two_sockets_racing_one_pair_credit_it_once(
        self,
        open_link: Callable[..., LinkSocket],
        session: AsyncSession,
        actor: str,
        engine: AsyncEngine,
        monkeypatch: pytest.MonkeyPatch,
    ) -> None:
        """The claim is one ``ON CONFLICT DO NOTHING``, so concurrent claimers of a key cannot both win.

        Each greeting is settled first, so its late vitals snapshot cannot be counted as a
        meditation reply. The claims are gated so the two inserts always contend rather than
        overlapping only when the event loop happens to.
        """
        real_claim = ingested_event_service.claim_events
        gate = StatementGate(engine)
        second: asyncio.Queue[asyncio.Event] = asyncio.Queue()
        arrivals: list[None] = []
        claims: list[bool] = []

        async def contend(own: AsyncSession, event_ids: set[str]) -> dict[str, bool]:
            in_flight = gate.event_for(await own.connection(), statement_contains="INSERT INTO ingested_event")
            first = not arrivals
            arrivals.append(None)
            if not first:
                second.put_nowait(in_flight)
            result = await real_claim(own, event_ids)
            claims.extend(result.values())
            if first:  # hold the winning insert uncommitted until the other one is issued
                async with asyncio.timeout(CLAIM_GATE_TIMEOUT_S):
                    await (await second.get()).wait()
            return result

        async def until_hello(socket: LinkSocket) -> list[str]:
            seen: list[str] = []
            while not seen or seen[-1] != "hello":
                seen.append((await socket.receive_json())["type"])
            return seen

        try:
            async with open_link() as one, open_link() as two:
                for socket in (one, two):
                    assert await socket.accepted()
                    await _greet_and_settle(socket, actor, RUN_A)
                # Installed only now: each settling barrier claims through this same attribute.
                monkeypatch.setattr(ingested_event_service, "claim_events", contend)
                for socket in (one, two):
                    await socket.send(_meditate_frame(3, actor, floor=1, t_ms=1000))
                    await socket.send(hello_frame(4))

                seen = await asyncio.gather(until_hello(one), until_hello(two))
        finally:
            gate.remove_all()

        assert sorted(seen) == [["ack", "hello"], ["ack", "refresh", "hello"]]
        assert sorted(claims) == [False, True]
        assert await _calm_proficiency(session, actor) == pytest.approx(
            proficiency_from_use_count(CALM_CREDIT_PER_MEDITATION)
        )
