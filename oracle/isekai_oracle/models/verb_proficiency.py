"""Per-actor, per-verb proficiency: the persisted side of RFC 0001 D-CREDIT.

One row per ``(actor, verb)``. ``actor`` is the opaque contract-side id (e.g.
``"player:1"``), not an ``app_user`` foreign key -- the game addresses NPCs and
players through the same namespace, so there is nothing to reference.
"""

from __future__ import annotations

import sqlalchemy as sa
from sqlmodel import Field, SQLModel

from isekai_oracle.contract.common import Verb
from isekai_oracle.domain.credit import proficiency_from_use_count
from isekai_oracle.models.base import TimestampedTable


class VerbProficiencyBase(SQLModel):
    """Cumulative weighted use, and the proficiency it maps to."""

    actor: str = Field(nullable=False)
    verb: Verb = Field(
        sa_column=sa.Column(
            # values_callable: store the contract's lowercase verb ids ("dodge"),
            # not SQLAlchemy's default of the Python member names ("DODGE"). The
            # contract vocabulary is the source of truth on both sides of the
            # wire, so a row read raw out of Postgres should speak it too.
            sa.Enum(
                Verb,
                name="verb",
                native_enum=False,
                values_callable=lambda enum_cls: [member.value for member in enum_cls],
            ),
            nullable=False,
        )
    )
    use_count: float = Field(default=0.0, nullable=False)
    proficiency: float = Field(default_factory=lambda: proficiency_from_use_count(0.0), nullable=False)


class VerbProficiency(TimestampedTable, VerbProficiencyBase, table=True):
    __tablename__ = "verb_proficiency"

    __table_args__ = (
        sa.UniqueConstraint("actor", "verb", name="uq_verb_proficiency_actor_verb"),
        sa.Index("ix_verb_proficiency_actor", "actor"),
    )


class ProficiencyDelta(VerbProficiencyBase):
    """One credited event's effect on a proficiency row.

    ``use_count`` and ``proficiency`` are the row's values *after* the update --
    a snapshot, not an increment. ``credit`` is the increment this single event
    contributed (``w_outcome * w_difficulty``). A consumer summing ``credit``
    over a batch reconstructs the change; a consumer reading ``use_count`` sees
    the running total.

    ``event_id`` names the event this delta was credited for -- one delta per
    surviving (non-duplicate) event, so a caller can recover exactly which
    input events ``ingest`` actually credited, and filter a duplicate event
    out of any downstream fold that isn't itself idempotent by event id.
    """

    event_id: str
    credit: float
