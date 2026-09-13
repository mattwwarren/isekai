"""The shared-secret game endpoint for one NPC conversation turn."""

from __future__ import annotations

from typing import Annotated
from uuid import UUID

from fastapi import APIRouter, HTTPException, Path, status
from pydantic import BaseModel, Field

from isekai_oracle.core.auth import IsekaiTokenDep
from isekai_oracle.core.worlds import require_known_world
from isekai_oracle.db.session import SessionDep
from isekai_oracle.services import conversation_service

router = APIRouter(prefix="/worlds/{world}", tags=["conversation"])

WorldPath = Annotated[str, Path(min_length=1)]
CONVERSATION_MESSAGE_MAX_LENGTH = conversation_service.MAX_MESSAGE_LENGTH


class ConversationRequest(BaseModel):
    """The authority's target and the player's latest line."""

    actor: Annotated[str, Field(min_length=1, max_length=100)]
    floor: Annotated[int, Field(ge=0, le=10_000)]
    persona_id: Annotated[str, Field(min_length=1, max_length=100)]
    message: Annotated[str, Field(min_length=1, max_length=CONVERSATION_MESSAGE_MAX_LENGTH)]


class ConversationMessage(BaseModel):
    role: str
    content: str


class ConversationResponse(BaseModel):
    turn_id: UUID
    actor: str
    persona_id: str
    persona_name: str
    response: str
    history: list[ConversationMessage]


@router.post("/conversations", response_model=ConversationResponse)
async def create_conversation_turn(
    world: WorldPath, request: ConversationRequest, session: SessionDep, _token: IsekaiTokenDep
) -> ConversationResponse:
    """Ask the named persona for its next line."""
    require_known_world(world)
    try:
        result = await conversation_service.converse(
            session,
            conversation_service.ConversationInput(
                world=world,
                actor=request.actor,
                floor=request.floor,
                persona_id=request.persona_id,
                message=request.message,
            ),
        )
    except conversation_service.ConversationInputError as exc:
        raise HTTPException(status_code=status.HTTP_422_UNPROCESSABLE_CONTENT, detail=str(exc)) from exc
    except conversation_service.ConversationTargetNotFoundError as exc:
        raise HTTPException(status_code=status.HTTP_404_NOT_FOUND, detail=str(exc)) from exc
    except conversation_service.ConversationModelError as exc:
        raise HTTPException(status_code=status.HTTP_502_BAD_GATEWAY, detail=str(exc)) from exc

    return ConversationResponse(
        turn_id=result.turn_id,
        actor=result.actor,
        persona_id=result.persona_id,
        persona_name=result.persona_name,
        response=result.response,
        history=[ConversationMessage(**entry) for entry in result.history],
    )
