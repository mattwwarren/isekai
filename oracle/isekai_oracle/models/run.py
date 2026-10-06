"""One run of the stair, as the oracle keeps it (RFC 0010 D-RUN (proposed; ARCHITECTURE.md entry pending #538)).

The game names a run on ``hello.run`` and closes it with ``run_ended``; this
row is the oracle's side of both. ``run_id`` is the game's own id, so it is
the natural key the way ``Skill.id`` is ``GrantedSkill``'s: a surrogate beside
it would let two rows claim one run. One world per instance, so ``world`` is a
column rather than part of the key.

``actors`` are the bodies the run has been seen to hold -- unioned from every
hello that names it while it is open, replaced by ``run_ended``'s own list at
the close -- and are what a frame is routed to a run by. ``ended_at`` is set
only by a trusted close. When a newer run claims one of its bodies, the
oracle records an ``abandoned`` candidate in ``run_transition`` while leaving
the run open to continue folding. An open run is ``ended_at IS NULL``, which
the partial index serves.

``record`` is the run's memory (RFC 0010 D-MEMORY (proposed; ARCHITECTURE.md
entry pending #538)), shaped and bounded by ``domain/run_record.py``. It never
holds a skill document, an effect, a proficiency or a player's actor id.

No ``updated_at``, after ``GrantedSkill`` and ``ActorEventWindow``: the row's
two moments are ``started_at`` and ``ended_at``. Never pruned -- see the
retention clause in ``oracle/CLAUDE.md``.

``run`` is rank 7 in ``db/LOCK_ORDER.md``; only ``world_record`` (rank 8,
which a ``death`` close's turn takes) comes after it.
"""

from __future__ import annotations

import enum
from datetime import datetime
from uuid import UUID

import sqlalchemy as sa
from sqlalchemy.dialects.postgresql import JSONB
from sqlalchemy.dialects.postgresql import UUID as PGUUID
from sqlmodel import Field, SQLModel


class RunReason(enum.StrEnum):
    """How a run ended. ``death`` and ``returned`` travel on ``run_ended``; ``abandoned`` never does."""

    DEATH = "death"
    RETURNED = "returned"
    ABANDONED = "abandoned"


class Run(SQLModel, table=True):
    __tablename__ = "run"

    run_id: str = Field(primary_key=True)
    world: str = Field(nullable=False)
    actors: list[str] = Field(
        default_factory=list,
        sa_column=sa.Column(JSONB, nullable=False, server_default="[]"),
    )
    started_at: datetime = Field(
        sa_type=sa.DateTime(timezone=True),
        sa_column_kwargs={
            "server_default": sa.func.now(),
            "nullable": False,
        },
    )
    ended_at: datetime | None = Field(default=None, sa_type=sa.DateTime(timezone=True), nullable=True)
    reason: RunReason | None = Field(
        default=None,
        sa_column=sa.Column(
            sa.Enum(
                RunReason,
                name="run_reason",
                native_enum=False,
                values_callable=lambda enum_cls: [member.value for member in enum_cls],
            ),
            nullable=True,
        ),
    )
    deepest_floor: int = Field(default=0, nullable=False, sa_column_kwargs={"server_default": "0"})
    record: dict[str, object] = Field(
        default_factory=dict,
        sa_column=sa.Column(JSONB, nullable=False, server_default="{}"),
    )

    __table_args__ = (
        sa.Index(
            "ix_run_world_open",
            "world",
            postgresql_where=sa.text("ended_at IS NULL"),
        ),
    )


class RunTransition(SQLModel, table=True):
    """Append-only evidence for oracle-side transition candidates and closes."""

    __tablename__ = "run_transition"

    id: UUID = Field(  # type: ignore[call-overload]
        primary_key=True,
        sa_type=PGUUID(as_uuid=True),
        sa_column_kwargs={"server_default": sa.text("gen_random_uuid()"), "nullable": False},
    )
    world: str = Field(nullable=False)
    run_id: str = Field(nullable=False)
    triggering_run_id: str = Field(nullable=False)
    source_frame: str = Field(nullable=False)
    prior_reason: str | None = Field(default=None, nullable=True)
    new_reason: str = Field(nullable=False)
    actor_match_basis: str | None = Field(default=None, nullable=True)
    occurred_at: datetime = Field(
        sa_type=sa.DateTime(timezone=True),
        sa_column_kwargs={"server_default": sa.func.now(), "nullable": False},
    )
