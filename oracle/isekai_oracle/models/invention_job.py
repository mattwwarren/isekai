"""One crossing's trip through the invention pipeline, persisted so a restart can finish it.

The row is the durable half of a call that has no other record: a process that
dies between "the model answered" and "the skill was granted" leaves a
``running`` row, and ``invention.service.redrive_unfinished`` is what turns
that back into a terminal status (D-TEMPLATE).

Not in ``db/LOCK_ORDER.md``: every touch is a single ``SELECT ... FOR UPDATE``
by primary key, never part of a sorted multi-key batch, so a job row cannot be
half of a circular wait -- except ``offer_service.resolve_offer_choice``'s
batch retirement of a level-up offer's losing candidates (#141), which is
exempt for a narrower reason: two batches for the same ``offer_id`` can never
both run. ``pg_advisory_xact_lock(hashtext(offer_id))`` only ever protects the
read that decides whether the offer is already resolved -- it releases at the
first caller's own commit, before that caller's batch ``UPDATE`` runs -- but a
grant is visible to every later reader the instant it commits, so a second
caller that acquires the lock next always finds the resolved state and
returns before reaching its own batch. Nothing else on this table may batch on
that reasoning -- only a call guarded by that same resolved-state check is
covered.

A bravest's banked rite (RFC 0017 A5) adds one more single-row touch: the
guarded consume (``services.rite_bank_service.consume``), an ``UPDATE`` by
primary key with ``consumed_at IS NULL`` in its ``WHERE``. It is never part of a
batch, so the exemption above still holds.
"""

from __future__ import annotations

import enum
from datetime import datetime
from typing import Any

import sqlalchemy as sa
from sqlalchemy.dialects.postgresql import JSONB
from sqlmodel import Field, SQLModel

from isekai_oracle.models.base import TimestampedTable

DOMINANCE_TIER_SQL = "COALESCE((crossing_json ->> 'difficulty_tier'::text)::integer, 1)"
"""Read the stored tier, with tier 1 for jobs predating the field (#931).

The key and fallback stay literal for generic plans. Spell the nested cast
as PostgreSQL reflects it so Alembic can compare the index expressions.
"""


class JobStatus(enum.StrEnum):
    QUEUED = "queued"
    RUNNING = "running"
    GRANTED = "granted"
    REJECTED = "rejected"
    FAILED = "failed"
    OFFERED = "offered"
    """Validated and balanced, but held as a level-up candidate rather than
    written into the ledger: the player has not chosen it yet (#141). Terminal
    for the pipeline -- ``offered -> granted`` and ``offered -> declined`` are
    the choice's own transitions, not the job's."""
    DECLINED = "declined"


TERMINAL_STATUSES = frozenset(
    {JobStatus.GRANTED, JobStatus.REJECTED, JobStatus.FAILED, JobStatus.OFFERED, JobStatus.DECLINED}
)
UNFINISHED_STATUSES = frozenset({JobStatus.QUEUED, JobStatus.RUNNING})

RETIRABLE_STATUSES = UNFINISHED_STATUSES | {JobStatus.OFFERED}
"""Every status a level-up decline may retire (#141).

Wider than ``offered`` on purpose: a candidate still queued or mid-model-call
when the player answers has nothing left to be offered *to*, and one left
unfinished would validate afterwards and land at ``offered`` permanently --
a status no later choice reaches and ``_RESOLVED_STATUSES`` does not count as
resolved. The already-terminal statuses are absent for the opposite reason: a
rejection or a failure is a verdict the pipeline already reached, and a decline
is not entitled to rewrite it."""


class InventionJobBase(SQLModel):
    actor: str = Field(nullable=False)
    motif_id: str = Field(nullable=False)
    crossing_json: dict[str, Any] = Field(
        default_factory=dict,
        sa_column=sa.Column(JSONB, nullable=False, server_default="{}"),
    )
    status: JobStatus = Field(
        sa_column=sa.Column(
            # values_callable, as in VerbProficiencyBase.verb: a row read raw
            # out of Postgres should say "queued", not "QUEUED".
            sa.Enum(
                JobStatus,
                name="invention_job_status",
                native_enum=False,
                values_callable=lambda enum_cls: [member.value for member in enum_cls],
            ),
            nullable=False,
        )
    )
    attempts: int = Field(default=0, nullable=False)
    prompt_hash: str | None = Field(default=None, nullable=True)
    response_json: dict[str, Any] | None = Field(default=None, sa_column=sa.Column(JSONB, nullable=True))
    error: str | None = Field(default=None, nullable=True)
    balance_delta: float | None = Field(default=None, nullable=True)
    balance_code: str | None = Field(default=None, nullable=True)
    stack_code: str | None = Field(default=None, nullable=True)
    """The armed stack's verdict (RFC 0016 A1, proposal D-STACK, not yet in ARCHITECTURE.md): the
    ``balance_code`` vocabulary (``balance_accepted``, ``balance_dominant``, ``balance_harmful``),
    classified with the candidate's decay-class band. Recorded only, never gating. ``None`` on every
    row that was never priced: a crossing grant, a straggler demoted at the offer deadline, a pricing
    that failed, or one cancelled before its COMMIT was sent. A pricing cancelled inside or just after
    COMMIT may leave the columns written (accepted: nothing gates on them)."""
    stack_delta: float | None = Field(default=None, nullable=True)
    """The stack's win rate minus the bare baseline's at the crossing's tier. It is not the
    candidate's marginal contribution over the held-only stack."""
    stack_size: int | None = Field(default=None, nullable=True)
    """How many skills the simulated stack held, the candidate included: at most ``armed_cap(level)``."""
    stack_unmodeled: bool | None = Field(default=None, nullable=True)
    """True when any member of the stack carried an unmodeled condition, a shape or a rider, the
    union over every member (the field names are in the ``offer_stack_priced`` event)."""
    skill_id: str | None = Field(default=None, nullable=True)
    teacher_persona_id: str | None = Field(default=None, nullable=True)
    """The persona whose broken will taught this skill (C4), or ``None`` for a job
    nobody taught. Set together with ``teacher_text``; a redrive rebuilds the
    prompt from both, which is what lets a teaching job replay as faithfully as
    a motif-driven one."""
    teacher_text: str | None = Field(default=None, nullable=True)
    """The teacher persona's own line, copied onto the row rather than re-read
    from the floor: the floor document can be backfilled out from under a
    running job, and a prompt that rebuilt differently would not find its
    recorded capture."""
    offer_id: str | None = Field(default=None, nullable=True, index=True)
    """The level-up offer this job is a candidate for (#141), or ``None`` for a
    job a real crossing produced. Indexed because the collection loop and the
    choice both read every candidate of one offer, which is the only way this
    column is ever queried."""
    parent_skill_id: str | None = Field(default=None, nullable=True)
    """The skill this job evolves, or ``None`` for a first-generation grant (A6).

    The job's *kind* is derived from this rather than stored beside it: a
    separate enum could disagree with the column, and there would be no way to
    tell which of the two was lying.
    """
    second_parent_skill_id: str | None = Field(default=None, nullable=True)
    """The younger skill of a fusion (RFC 0015 A5), or ``None`` for every other job.

    A job is a fusion when this is set; ``parent_skill_id`` is then the elder, so
    the kind is still derived from ``parent_skill_id`` and ``_job_kind`` is
    unchanged. The fused skill's lineage is the elder's, then both ids.
    """
    consumed_by_offer: str | None = Field(default=None, nullable=True)
    """The offer whose resolution consumed this bravest's rite (RFC 0017 A5), or ``None``.

    Set only by ``rite_bank_service.consume``, with ``consumed_at`` and ``consumed_reason``, in
    one guarded ``UPDATE``; ``NULL`` on every other row. The three columns are the rite's audit."""
    consumed_at: datetime | None = Field(default=None, sa_type=sa.DateTime(timezone=True), nullable=True)
    """When the rite was consumed; ``NULL`` means never. Set only by ``rite_bank_service.consume``."""
    consumed_reason: str | None = Field(default=None, nullable=True)
    """Why the rite was consumed: ``picked``, ``declined`` or ``body_ended``
    (``rite_bank_service.Consumed``). Set only by ``rite_bank_service.consume``."""


class InventionJob(TimestampedTable, InventionJobBase, table=True):
    __tablename__ = "invention_job"

    __table_args__ = (
        sa.Index("ix_invention_job_status", "status"),
        sa.Index("ix_invention_job_actor", "actor"),
        sa.Index("ix_invention_job_actor_consumed_by_offer", "actor", "consumed_by_offer"),
        sa.Index(
            "ix_invention_job_dominance_history",
            "motif_id",
            sa.text(DOMINANCE_TIER_SQL),
            sa.column("created_at").desc(),
            postgresql_where=sa.text(
                "balance_code IS NOT NULL AND parent_skill_id IS NULL AND teacher_persona_id IS NULL"
            ),
        ),
    )
