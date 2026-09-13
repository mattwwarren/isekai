"""A durable transcript turn and the model answer behind it.

Conversation is synchronous from the game's point of view, but the turn still
needs a row of its own: it is the stable parent for the model-call audit row,
and it lets the next turn recover the transcript without trusting a client to
send history back.
"""

from __future__ import annotations

import enum

import sqlalchemy as sa
from sqlmodel import Field, SQLModel

from isekai_oracle.models.base import TimestampedTable


class ConversationTurnStatus(enum.StrEnum):
    """Where one player message is in its model round-trip."""

    PENDING = "pending"
    COMPLETED = "completed"
    FAILED = "failed"


class ConversationTurnBase(SQLModel):
    world: str = Field(nullable=False)
    floor: int = Field(nullable=False)
    actor: str = Field(nullable=False)
    persona_id: str = Field(nullable=False)
    player_message: str = Field(sa_column=sa.Column(sa.Text, nullable=False))
    npc_response: str | None = Field(default=None, sa_column=sa.Column(sa.Text, nullable=True))
    status: ConversationTurnStatus = Field(
        sa_column=sa.Column(
            sa.Enum(
                ConversationTurnStatus,
                name="conversation_turn_status",
                native_enum=False,
                values_callable=lambda enum_cls: [member.value for member in enum_cls],
            ),
            nullable=False,
        )
    )
    prompt_hash: str | None = Field(default=None, nullable=True)
    attempts: int = Field(default=0, nullable=False)
    error: str | None = Field(default=None, nullable=True)


class ConversationTurn(TimestampedTable, ConversationTurnBase, table=True):
    """One message and its answer, scoped to one world, actor and persona."""

    __tablename__ = "conversation_turn"

    __table_args__ = (
        sa.Index("ix_conversation_turn_world_actor_persona", "world", "actor", "persona_id"),
    )
