"""Idempotency ledger for event ingest (RFC 0001 D-CREDIT, R9).

``use_count`` accumulation alone cannot tell a replayed event from a genuine
second use of the same verb, so ingest records every ``event.id`` it credits
here. The unique constraint plus ``INSERT ... ON CONFLICT DO NOTHING RETURNING``
makes "claim this id or skip it" a single atomic statement, closing the
check-then-act race between concurrent ingest calls.
"""

from __future__ import annotations

import sqlalchemy as sa
from sqlmodel import Field, SQLModel

from isekai_oracle.models.base import TimestampedTable


class IngestedEventBase(SQLModel):
    """The contract-side ``Event.id`` that has already been credited."""

    event_id: str = Field(nullable=False)


class IngestedEvent(TimestampedTable, IngestedEventBase, table=True):
    __tablename__ = "ingested_event"

    __table_args__ = (sa.UniqueConstraint("event_id", name="uq_ingested_event_event_id"),)
