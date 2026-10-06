"""The model-backed NPC conversation path, against Postgres and a stub client.

The stub is intentional: the request, transcript, model-call provenance and
failure boundary are what this suite owns. No integration test should depend on
an LM Studio process or spend a model call (D-LLM).
"""

from __future__ import annotations

from http import HTTPStatus

import pytest
from httpx import AsyncClient
from sqlalchemy import select
from sqlalchemy.ext.asyncio import AsyncSession, async_sessionmaker
from sqlmodel import col

from isekai_oracle.contract.floor import Floor
from isekai_oracle.core.config import settings
from isekai_oracle.floors.service import generate_floor, seed_for_world
from isekai_oracle.models.conversation_turn import ConversationTurn, ConversationTurnStatus
from isekai_oracle.models.model_call import ModelCall, ModelCallKind, ModelCallOutcome
from isekai_oracle.services import conversation_service
from isekai_oracle.tests.helpers.invention import StubClient
from isekai_oracle.tests.integration.conftest import turn_and_commit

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

    RFC 0010 D-WHEEL (proposed; ARCHITECTURE.md entry pending #538). History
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
