"""The Oracle-owned half of an NPC conversation.

Godot supplies the actor, persona and player text after the authority has
checked proximity. This service resolves the canonical floor persona, builds
the prompt, records every model attempt and stores the answer before returning
it. Transcript history comes from these rows rather than from the game client.
"""

from __future__ import annotations

import contextlib
import dataclasses
from contextlib import AbstractAsyncContextManager
from pathlib import Path
from uuid import UUID

from sqlalchemy import select, update
from sqlalchemy.ext.asyncio import AsyncSession
from sqlmodel import col

from isekai_oracle.contract.floor import Floor
from isekai_oracle.core.config import settings
from isekai_oracle.floors import fill as floor_fill
from isekai_oracle.floors import personas
from isekai_oracle.floors import turn as floor_turn
from isekai_oracle.invention import service as invention_service
from isekai_oracle.invention.client import (
    NON_THINKING_MODEL_OPTIONS,
    LiveModelClient,
    ModelClient,
    RecordedModelClient,
)
from isekai_oracle.invention.model_calls import CallProvenance, RecordingModelClient, classify_client_kind
from isekai_oracle.invention.prompt import ConversationPromptInput, build_conversation_prompt
from isekai_oracle.models.conversation_turn import ConversationTurn, ConversationTurnStatus
from isekai_oracle.models.model_call import ModelCallKind, ModelCallOutcome
from isekai_oracle.motifs import run_summary

MAX_MESSAGE_LENGTH = 500
MAX_RESPONSE_LENGTH = 800
MAX_HISTORY_TURNS = 8
CHAT_BACKEND_BOUND_S = 90.0
"""Wall-clock bound on one turn's model call when conversation has its own backend (tuning, not contract).

The game stops waiting at 60 s (`ORACLE_CONVERSATION_TIMEOUT_S`), so this lets the oracle give up a little
after it. Without a shared slot nothing else caps a turn: a hung chat host would otherwise hold the turn's
task and its database session for the retry policy's full 3 x ``ORACLE_MODEL_TIMEOUT_S``. Not applied to the
slotted path, which is unchanged.
"""
CONVERSATION_FIXTURE_DIR = Path(__file__).resolve().parents[1] / "tests" / "fixtures" / "conversation"


class ConversationInputError(ValueError):
    """The service was called with a message outside the game contract."""

    def __init__(self) -> None:
        super().__init__(f"message must contain 1-{MAX_MESSAGE_LENGTH} characters")


class ConversationTargetNotFoundError(LookupError):
    """The requested floor or persona is not present in the canonical document."""


class ConversationModelError(RuntimeError):
    """The model did not produce a usable NPC line."""


@dataclasses.dataclass(frozen=True, slots=True)
class ConversationResult:
    turn_id: UUID
    actor: str
    persona_id: str
    persona_name: str
    response: str
    history: list[dict[str, str]]


@dataclasses.dataclass(frozen=True, slots=True)
class ConversationInput:
    """The authority-approved facts needed to ask the Oracle for a line."""

    world: str
    actor: str
    floor: int
    persona_id: str
    message: str


def has_chat_backend() -> bool:
    """Whether conversation has a backend of its own: live mode with ``ORACLE_CHAT_MODEL_BASE_URL`` set.

    Recorded mode never has one, since it calls no endpoint. A turn on its own backend does not take one
    of the shared model-call slots: those two slots are the capacity of the main model's host, and a chat
    turn on another host is not competing for it.
    """
    return settings.oracle_model_mode == "live" and bool(settings.oracle_chat_model_base_url)


def chat_endpoint() -> tuple[str | None, str]:
    """The ``(base_url, model)`` a turn is recorded against: the chat backend's when it has one.

    Read from settings, not from the client, so an injected client (a test double, a tool) is recorded
    against the endpoint a turn would have used. ``CallProvenance`` drops both for a non-live client.
    """
    chat_model = settings.oracle_chat_model_name
    if has_chat_backend() and chat_model is not None:
        return settings.oracle_chat_model_base_url, chat_model
    return settings.oracle_model_base_url, settings.oracle_model_name


def default_model_client() -> ModelClient:
    """Use the same live/recorded switch as invention, with its own captures."""
    if settings.oracle_model_mode == "live":
        base_url, model = chat_endpoint()
        return LiveModelClient.from_settings(
            settings, request_options=NON_THINKING_MODEL_OPTIONS, base_url=base_url, model=model
        )
    return RecordedModelClient(directory=CONVERSATION_FIXTURE_DIR)


def _turn_slot() -> AbstractAsyncContextManager[object]:
    """The shared model-call slot a turn waits on, or nothing when conversation has its own backend."""
    if has_chat_backend():
        return contextlib.nullcontext()
    return invention_service.model_call_semaphore().slot()


async def converse(
    session: AsyncSession,
    request: ConversationInput,
    model_client: ModelClient | None = None,
) -> ConversationResult:
    """Persist one turn, ask the model, and return the canonical transcript."""
    clean_message = request.message.strip()
    if not clean_message or len(clean_message) > MAX_MESSAGE_LENGTH:
        raise ConversationInputError

    # The persona id names its rotation (RFC 0010 D-WHEEL),
    # so a conversation reads its own rotation's floor and never waits on a turn.
    document = await floor_fill.read_floor(
        session, request.world, request.floor, rotation=personas.persona_rotation(request.persona_id)
    )
    if document is None:
        detail = "floor not generated"
        raise ConversationTargetNotFoundError(detail)
    persona = document.persona(request.persona_id)
    if persona is None or persona.retired:
        detail = "persona not available"
        raise ConversationTargetNotFoundError(detail)

    history = await _read_history(session, request.world, request.actor, request.persona_id)
    rumor_texts = _rumor_texts(document, persona.rumors)
    # From rotation one the persona speaks knowing what happened on this floor
    # last time (RFC 0010 A3); rotation zero reads no record.
    previous = await floor_turn.previous_run(session, request.world, document.rotation or 0)
    prompt = build_conversation_prompt(
        ConversationPromptInput(
            world_flavor=settings.world_flavor,
            floor=request.floor,
            npc_name=persona.name,
            archetype=persona.archetype,
            persona_text=persona.text,
            disposition=persona.disposition,
            rumors=rumor_texts,
            history=history,
            player_message=clean_message,
            stair_record=run_summary.floor_section(previous, request.floor),
        )
    )
    prompt_hash = invention_service.compute_prompt_hash(prompt)

    turn = ConversationTurn(
        world=request.world,
        floor=request.floor,
        actor=request.actor,
        persona_id=request.persona_id,
        player_message=clean_message,
        status=ConversationTurnStatus.PENDING,
        prompt_hash=prompt_hash,
    )
    session.add(turn)
    await session.commit()
    await session.refresh(turn)

    client = model_client or default_model_client()
    recorded_base_url, recorded_model = chat_endpoint()
    recorder = RecordingModelClient(
        client,
        CallProvenance(
            kind=ModelCallKind.CONVERSATION,
            conversation_turn_id=turn.id,
            client_kind=classify_client_kind(client),
            motif_id=None,
            event_ids=[request.actor, f"floor:{request.floor}", f"persona:{request.persona_id}"],
            prompt_hash=prompt_hash,
            model=recorded_model,
            base_url=recorded_base_url,
        ),
        malformed_check=_conversation_is_malformed,
    )

    async with _turn_slot():
        if has_chat_backend():
            raw, attempts, transport_error = await invention_service.bounded_call(
                recorder,
                prompt,
                invention_service.complete_with_provenance,
                bound=CHAT_BACKEND_BOUND_S,
                bound_name="CHAT_BACKEND_BOUND_S",
            )
        else:
            raw, attempts, transport_error = await invention_service.complete_with_provenance(recorder, prompt)

    if raw is None:
        reason = str(transport_error or "the model did not answer")
        await _finish_failed(session, turn.id, attempts, reason)
        raise ConversationModelError(reason)
    if recorder.last_outcome is ModelCallOutcome.MALFORMED:
        reason = "the model did not produce a usable NPC line"
        await _finish_failed(session, turn.id, attempts, reason)
        raise ConversationModelError(reason)

    response = raw.strip()
    turn.npc_response = response
    turn.status = ConversationTurnStatus.COMPLETED
    turn.attempts = attempts
    turn.error = None
    session.add(turn)
    await session.commit()

    complete_history = await _read_history(session, request.world, request.actor, request.persona_id)
    return ConversationResult(
        turn_id=turn.id,
        actor=request.actor,
        persona_id=request.persona_id,
        persona_name=persona.name,
        response=response,
        history=complete_history,
    )


async def _finish_failed(session: AsyncSession, turn_id: UUID, attempts: int, reason: str) -> None:
    await session.execute(
        update(ConversationTurn)
        .where(col(ConversationTurn.id) == turn_id)
        .values(status=ConversationTurnStatus.FAILED, attempts=attempts, error=reason[:1000])
    )
    await session.commit()


async def _read_history(session: AsyncSession, world: str, actor: str, persona_id: str) -> list[dict[str, str]]:
    result = await session.execute(
        select(ConversationTurn)
        .where(
            col(ConversationTurn.world) == world,
            col(ConversationTurn.actor) == actor,
            col(ConversationTurn.persona_id) == persona_id,
            col(ConversationTurn.status) == ConversationTurnStatus.COMPLETED,
        )
        .order_by(col(ConversationTurn.created_at).desc())
        .limit(MAX_HISTORY_TURNS)
    )
    turns = list(reversed(result.scalars().all()))
    history: list[dict[str, str]] = []
    for turn in turns:
        history.append({"role": "player", "content": turn.player_message})
        if turn.npc_response:
            history.append({"role": "npc", "content": turn.npc_response})
    return history


def _rumor_texts(document: Floor, rumor_ids: list[str]) -> list[str]:
    by_id = {rumor.id: rumor.text for rumor in document.rumors}
    return [by_id[rumor_id] for rumor_id in rumor_ids if rumor_id in by_id]


def _conversation_is_malformed(raw: str) -> bool:
    text = raw.strip()
    return not text or len(text) > MAX_RESPONSE_LENGTH
