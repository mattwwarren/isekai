"""The model-backed NPC conversation path, against Postgres and a stub client.

The stub is intentional: the request, transcript, model-call provenance and
failure boundary are what this suite owns. No integration test should depend on
an LM Studio process or spend a model call (D-LLM).
"""

from __future__ import annotations

import asyncio
from http import HTTPStatus
from uuid import UUID

import pytest
from httpx import AsyncClient
from sqlalchemy import select
from sqlalchemy.ext.asyncio import AsyncSession, async_sessionmaker
from sqlmodel import col

from isekai_oracle.contract.floor import Floor, Persona
from isekai_oracle.core.config import settings
from isekai_oracle.floors import turn
from isekai_oracle.floors.service import generate_floor, seed_for_world
from isekai_oracle.invention import service as invention_service
from isekai_oracle.invention.client import LiveModelClient
from isekai_oracle.invention.prompt import STAIR_RECORD_HEADING, ConversationPromptInput, build_conversation_prompt
from isekai_oracle.models.conversation_turn import ConversationTurn, ConversationTurnStatus
from isekai_oracle.models.model_call import ModelCall, ModelCallKind, ModelCallOutcome
from isekai_oracle.motifs.run_summary import floor_section
from isekai_oracle.services import conversation_service
from isekai_oracle.tests.helpers.invention import StubClient, prompt_system_and_user
from isekai_oracle.tests.integration.support.runs import touched_record
from isekai_oracle.tests.integration.support.wheel import turn_and_commit

pytestmark = pytest.mark.asyncio

FLOOR = 3


class PromptCaptureClient:
    """A deterministic model double that records the prompts it receives."""

    def __init__(self, *responses: str) -> None:
        self.responses = list(responses)
        self.prompts: list[str] = []

    async def complete(self, prompt: str) -> str:
        self.prompts.append(prompt)
        return self.responses[min(len(self.prompts) - 1, len(self.responses) - 1)]


async def _floor_with_persona(session: AsyncSession) -> Floor:
    return await generate_floor(session, settings.world_id, FLOOR, seed_for_world(settings.world_id))


async def test_a_conversation_persists_the_turn_and_model_call_and_recovers_history(
    session: AsyncSession,
) -> None:
    document = await _floor_with_persona(session)
    persona = document.personas[0]
    client = PromptCaptureClient("The wick remembers every hand.", "Ask the lamps when you doubt me.")
    actor = "player:conversation"

    first = await conversation_service.converse(
        session,
        conversation_service.ConversationInput(
            world=settings.world_id,
            actor=actor,
            floor=FLOOR,
            persona_id=persona.id,
            message="Do you know who sealed the east stair?",
        ),
        client,
    )
    second = await conversation_service.converse(
        session,
        conversation_service.ConversationInput(
            world=settings.world_id,
            actor=actor,
            floor=FLOOR,
            persona_id=persona.id,
            message="Then what should I ask the lamps?",
        ),
        client,
    )

    assert first.persona_name == persona.name
    assert first.history == [
        {"role": "player", "content": "Do you know who sealed the east stair?"},
        {"role": "npc", "content": "The wick remembers every hand."},
    ]
    assert second.history[-2:] == [
        {"role": "player", "content": "Then what should I ask the lamps?"},
        {"role": "npc", "content": "Ask the lamps when you doubt me."},
    ]
    assert "The wick remembers every hand." in client.prompts[1]

    turns = list(
        (
            await session.execute(
                select(ConversationTurn)
                .where(
                    col(ConversationTurn.world) == settings.world_id,
                    col(ConversationTurn.actor) == actor,
                )
                .order_by(col(ConversationTurn.created_at))
            )
        ).scalars()
    )
    assert [(turn.status, turn.npc_response, turn.attempts) for turn in turns] == [
        (ConversationTurnStatus.COMPLETED, "The wick remembers every hand.", 1),
        (ConversationTurnStatus.COMPLETED, "Ask the lamps when you doubt me.", 1),
    ]

    calls = list(
        (
            await session.execute(
                select(ModelCall)
                .where(col(ModelCall.conversation_turn_id).in_([turn.id for turn in turns]))
                .order_by(col(ModelCall.attempt))
            )
        ).scalars()
    )
    assert len(calls) == 2
    assert all(call.kind is ModelCallKind.CONVERSATION for call in calls)
    assert all(call.outcome is ModelCallOutcome.OK for call in calls)


def _asking(actor: str, persona_id: str, message: str) -> conversation_service.ConversationInput:
    return conversation_service.ConversationInput(
        world=settings.world_id, actor=actor, floor=FLOOR, persona_id=persona_id, message=message
    )


async def test_a_conversation_never_crosses_a_turn(
    session: AsyncSession, session_maker: async_sessionmaker[AsyncSession]
) -> None:
    """AC6: the rotation-one persona at the same floor and index reads no turn of rotation zero's.

    RFC 0010 D-WHEEL. History
    is keyed on the persona id, and from rotation one the id carries its rotation.
    """
    actor = "player:wheel"
    old = (await _floor_with_persona(session)).personas[0]
    client = PromptCaptureClient("Before the wheel.", "After the wheel.", "Still here.")
    await conversation_service.converse(session, _asking(actor, old.id, "Who are you?"), client)

    await turn_and_commit(session_maker, settings.world_id)
    new = (await _floor_with_persona(session)).personas[0]
    after = await conversation_service.converse(session, _asking(actor, new.id, "Who are you now?"), client)
    again = await conversation_service.converse(session, _asking(actor, old.id, "And you?"), client)

    assert (old.id, new.id) == (f"persona:{FLOOR}:0", f"persona:r1:{FLOOR}:0")
    assert after.persona_name == new.name
    assert after.history == [
        {"role": "player", "content": "Who are you now?"},
        {"role": "npc", "content": "After the wheel."},
    ]
    assert again.persona_name == old.name
    assert again.history == [
        {"role": "player", "content": "Who are you?"},
        {"role": "npc", "content": "Before the wheel."},
        {"role": "player", "content": "And you?"},
        {"role": "npc", "content": "Still here."},
    ]


async def test_the_conversation_route_returns_a_canonical_turn(
    client: AsyncClient,
    session: AsyncSession,
    monkeypatch: pytest.MonkeyPatch,
) -> None:
    document = await _floor_with_persona(session)
    persona = document.personas[0]
    monkeypatch.setattr(settings, "oracle_token", "conversation-secret")
    monkeypatch.setattr(conversation_service, "default_model_client", lambda: StubClient("A guarded answer."))

    response = await client.post(
        f"/worlds/{settings.world_id}/conversations",
        headers={"X-Isekai-Token": "conversation-secret"},
        json={
            "actor": "player:api",
            "floor": FLOOR,
            "persona_id": persona.id,
            "message": "Will you let me pass?",
        },
    )

    assert response.status_code == HTTPStatus.OK
    body = response.json()
    assert body["actor"] == "player:api"
    assert body["persona_id"] == persona.id
    assert body["persona_name"] == persona.name
    assert body["response"] == "A guarded answer."
    assert body["history"][-1] == {"role": "npc", "content": "A guarded answer."}


async def test_a_missing_persona_is_not_found(
    client: AsyncClient,
    session: AsyncSession,
) -> None:
    await _floor_with_persona(session)

    response = await client.post(
        f"/worlds/{settings.world_id}/conversations",
        json={
            "actor": "player:missing",
            "floor": FLOOR,
            "persona_id": "persona:missing",
            "message": "Are you there?",
        },
    )

    assert response.status_code == HTTPStatus.NOT_FOUND


async def test_a_whitespace_only_message_is_unprocessable(
    client: AsyncClient,
    session: AsyncSession,
    monkeypatch: pytest.MonkeyPatch,
) -> None:
    document = await _floor_with_persona(session)
    persona = document.personas[0]
    monkeypatch.setattr(settings, "oracle_token", "conversation-secret")

    response = await client.post(
        f"/worlds/{settings.world_id}/conversations",
        headers={"X-Isekai-Token": "conversation-secret"},
        json={
            "actor": "player:blank",
            "floor": FLOOR,
            "persona_id": persona.id,
            "message": "   ",
        },
    )

    assert response.status_code == HTTPStatus.UNPROCESSABLE_ENTITY
    assert response.json()["detail"] == "message must contain 1-500 characters"


STAIR_QUESTION = "What happened down here?"


async def _stair_call(session: AsyncSession, persona: Persona, actor: str) -> ModelCall:
    """Converse once and return the ``model_call`` row the turn wrote, with its stored prompt."""
    result = await conversation_service.converse(
        session, _asking(actor, persona.id, STAIR_QUESTION), PromptCaptureClient("I was here for it.")
    )
    call: ModelCall = (
        await session.execute(select(ModelCall).where(col(ModelCall.conversation_turn_id) == result.turn_id))
    ).scalar_one()
    return call


def _expected_prompt(document: Floor, persona: Persona, stair_record: str | None = None) -> str:
    """The prompt ``converse`` builds for a first turn with ``persona``, with or without the floor's slice."""
    return build_conversation_prompt(
        ConversationPromptInput(
            world_flavor=settings.world_flavor,
            floor=FLOOR,
            npc_name=persona.name,
            archetype=persona.archetype,
            persona_text=persona.text,
            disposition=persona.disposition,
            rumors=conversation_service._rumor_texts(document, persona.rumors),
            history=[],
            player_message=STAIR_QUESTION,
            stair_record=stair_record,
        )
    )


async def test_a_rotation_one_persona_speaks_knowing_what_happened_on_its_floor(session: AsyncSession) -> None:
    """RFC 0010 A3: the floor's slice of the previous run is one system section, after the world."""
    await touched_record(session, FLOOR, killed="Mara")
    document = await _floor_with_persona(session)
    persona = document.personas[0]

    call = await _stair_call(session, persona, "player:stair-one")

    system, user = prompt_system_and_user(call.prompt)
    assert system.count(STAIR_RECORD_HEADING) == 1
    assert STAIR_RECORD_HEADING not in user
    assert system.index("## The world") < system.index(f"## {STAIR_RECORD_HEADING}")
    assert "Mara (by Old Tam)" in system
    section = floor_section(await turn.previous_run(session, settings.world_id, 1), FLOOR)
    assert section is not None
    assert call.prompt == _expected_prompt(document, persona, section)
    assert user == prompt_system_and_user(_expected_prompt(document, persona))[1]


async def test_a_rotation_zero_persona_speaks_with_no_record(session: AsyncSession) -> None:
    """Rotation zero reads no record: the prompt is built exactly as before RFC 0010 A3."""
    document = await _floor_with_persona(session)
    persona = document.personas[0]

    call = await _stair_call(session, persona, "player:stair-zero")

    assert call.prompt == _expected_prompt(document, persona)
    assert STAIR_RECORD_HEADING not in call.prompt


def _count_slot_requests(monkeypatch: pytest.MonkeyPatch) -> list[int]:
    """Count how often a turn asks for the shared model-call gate, leaving the gate itself real."""
    asked: list[int] = []
    real = invention_service.model_call_semaphore

    def counting() -> object:
        asked.append(1)
        return real()

    monkeypatch.setattr(invention_service, "model_call_semaphore", counting)
    return asked


class _LiveSpeaker(LiveModelClient):
    """A live-kind client that answers from memory, so the row records the backend it was built against."""

    async def complete(self, prompt: str) -> str:
        return "Only me."


async def _only_call(session: AsyncSession, turn_id: UUID) -> ModelCall:
    result = await session.execute(select(ModelCall).where(col(ModelCall.conversation_turn_id) == turn_id))
    call: ModelCall = result.scalars().one()
    return call


async def test_a_turn_on_the_main_model_waits_for_a_shared_slot(
    session: AsyncSession, monkeypatch: pytest.MonkeyPatch
) -> None:
    asked = _count_slot_requests(monkeypatch)
    persona = (await _floor_with_persona(session)).personas[0]

    result = await conversation_service.converse(
        session, _asking("player:main-model", persona.id, "Who is there?"), PromptCaptureClient("Only me.")
    )

    assert asked == [1]
    assert result.response == "Only me."


async def test_a_turn_on_its_own_chat_backend_takes_no_shared_slot_and_is_recorded_against_it(
    session: AsyncSession, monkeypatch: pytest.MonkeyPatch
) -> None:
    """The chat host is not the invention host, so a backlog of invention jobs cannot hold the turn."""
    monkeypatch.setattr(settings, "oracle_model_mode", "live")
    monkeypatch.setattr(settings, "oracle_chat_model_base_url", "http://192.0.2.24:1234/v1")
    monkeypatch.setattr(settings, "oracle_chat_model_name", "google/gemma-4-12b-qat")
    asked = _count_slot_requests(monkeypatch)
    persona = (await _floor_with_persona(session)).personas[0]

    client = conversation_service.default_model_client()
    assert isinstance(client, LiveModelClient)
    speaker = _LiveSpeaker(base_url=client.base_url, model=client.model, timeout_s=client.timeout_s, temperature=0.0)

    result = await conversation_service.converse(
        session, _asking("player:chat-model", persona.id, "Who is there?"), speaker
    )

    assert asked == []
    assert result.response == "Only me."
    call = await _only_call(session, result.turn_id)
    assert (call.model, call.base_url) == ("google/gemma-4-12b-qat", "http://192.0.2.24:1234/v1")
    assert (call.model, call.base_url) == (speaker.model, speaker.base_url)


async def test_the_default_client_for_a_live_turn_is_built_against_the_chat_backend(
    monkeypatch: pytest.MonkeyPatch,
) -> None:
    monkeypatch.setattr(settings, "oracle_model_mode", "live")
    monkeypatch.setattr(settings, "oracle_model_base_url", "http://192.0.2.32:1234/v1")
    monkeypatch.setattr(settings, "oracle_chat_model_base_url", "http://192.0.2.24:1234/v1")
    monkeypatch.setattr(settings, "oracle_chat_model_name", "google/gemma-4-12b-qat")

    client = conversation_service.default_model_client()

    assert isinstance(client, LiveModelClient)
    assert (client.base_url, client.model) == ("http://192.0.2.24:1234/v1", "google/gemma-4-12b-qat")


async def test_recorded_mode_ignores_a_chat_backend(monkeypatch: pytest.MonkeyPatch) -> None:
    monkeypatch.setattr(settings, "oracle_model_mode", "recorded")
    monkeypatch.setattr(settings, "oracle_chat_model_base_url", "http://192.0.2.24:1234/v1")
    monkeypatch.setattr(settings, "oracle_chat_model_name", "google/gemma-4-12b-qat")

    assert conversation_service.has_chat_backend() is False


async def test_a_chat_backend_turn_proceeds_while_both_shared_slots_are_held(
    session: AsyncSession, monkeypatch: pytest.MonkeyPatch
) -> None:
    """The point of the change: a backlog on the main model's slots cannot hold a chat turn."""
    monkeypatch.setattr(settings, "oracle_model_mode", "live")
    monkeypatch.setattr(settings, "oracle_chat_model_base_url", "http://192.0.2.24:1234/v1")
    monkeypatch.setattr(settings, "oracle_chat_model_name", "google/gemma-4-12b-qat")
    persona = (await _floor_with_persona(session)).personas[0]
    gate = invention_service.model_call_semaphore()

    async with gate.slot(), gate.slot():
        result = await asyncio.wait_for(
            conversation_service.converse(
                session, _asking("player:backlog", persona.id, "Who is there?"), PromptCaptureClient("Only me.")
            ),
            timeout=10,
        )

    assert result.response == "Only me."


async def test_a_turn_on_the_main_model_waits_while_both_shared_slots_are_held(
    session: AsyncSession,
) -> None:
    """The contrast: without a chat backend the same turn queues, which is the failure the setting removes."""
    persona = (await _floor_with_persona(session)).personas[0]
    gate = invention_service.model_call_semaphore()

    async with gate.slot(), gate.slot():
        with pytest.raises(TimeoutError):
            await asyncio.wait_for(
                conversation_service.converse(
                    session, _asking("player:queued", persona.id, "Who is there?"), PromptCaptureClient("Only me.")
                ),
                timeout=0.5,
            )


class _HungSpeaker(LiveModelClient):
    async def complete(self, prompt: str) -> str:
        await asyncio.sleep(30)
        return "never"


async def test_a_chat_backend_turn_that_hangs_is_cut_at_the_bound_and_fails(
    session: AsyncSession, monkeypatch: pytest.MonkeyPatch
) -> None:
    monkeypatch.setattr(settings, "oracle_model_mode", "live")
    monkeypatch.setattr(settings, "oracle_chat_model_base_url", "http://192.0.2.24:1234/v1")
    monkeypatch.setattr(settings, "oracle_chat_model_name", "google/gemma-4-12b-qat")
    monkeypatch.setattr(conversation_service, "CHAT_BACKEND_BOUND_S", 0.2)
    persona = (await _floor_with_persona(session)).personas[0]
    hung = _HungSpeaker(base_url="http://192.0.2.24:1234/v1", model="google/gemma-4-12b-qat")

    with pytest.raises(conversation_service.ConversationModelError, match="CHAT_BACKEND_BOUND_S"):
        await conversation_service.converse(session, _asking("player:hung", persona.id, "Anyone?"), hung)

    turn = (
        (await session.execute(select(ConversationTurn).where(col(ConversationTurn.actor) == "player:hung")))
        .scalars()
        .one()
    )
    assert turn.status is ConversationTurnStatus.FAILED
    call = (
        (await session.execute(select(ModelCall).where(col(ModelCall.conversation_turn_id) == turn.id)))
        .scalars()
        .one()
    )
    assert call.outcome is ModelCallOutcome.TIMEOUT
