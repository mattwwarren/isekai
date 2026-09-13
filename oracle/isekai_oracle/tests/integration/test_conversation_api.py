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
from sqlalchemy.ext.asyncio import AsyncSession
from sqlmodel import col

from isekai_oracle.contract.floor import Floor
from isekai_oracle.core.config import settings
from isekai_oracle.floors.service import generate_floor, seed_for_world
from isekai_oracle.models.conversation_turn import ConversationTurn, ConversationTurnStatus
from isekai_oracle.models.model_call import ModelCall, ModelCallKind, ModelCallOutcome
from isekai_oracle.services import conversation_service
from isekai_oracle.tests.helpers.invention import StubClient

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
