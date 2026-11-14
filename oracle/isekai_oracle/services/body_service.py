"""A player's body: read it, end it, mark it, raise its slots (RFC 0011 A1 #545, A2 #546).

Only players have bodies. ``has_body`` names the player's id space
positively, the way ``skill_service.apply_player_death`` does: an NPC, an
enemy and floor five's bravest have none, and every function here answers for
them without touching the database.

**Rank 9.** ``body`` is rank 9 in ``db/LOCK_ORDER.md``, locked last. Its
locking statements are the lazy ordinal-0 insert, the end's compare-and-set
``UPDATE ... RETURNING`` (and the ordinal + 1 insert after it), the
one-column ``mark_bested_bravest`` ``UPDATE`` and ``buy_slot``'s
compare-and-set ``UPDATE ... SET slots = slots + 1``. ``apply_player_death``
takes it after ``vital_credit`` (2) and ``skills`` (6); no transaction holds
it together with ``run`` or ``world_record``.

**The read rule.** A reader takes no row lock: the open row is read by a plain
column ``SELECT`` -- columns, not entities, so no ``Body`` enters a
connection-long session's identity map to go stale behind the Core
``UPDATE``\\s. ``current_body`` lazily inserts ordinal 0 and commits that insert
at once, which is what keeps its rank-9 tenure to one statement on the ingest
path, where ``skills`` (rank 6) is taken later on the same open transaction.
The commit also persists anything else the caller left pending, so a caller
that is mid-transaction uses ``peek_body``, which never inserts or commits.
The one exception to "a reader takes no row lock" is ``lock_open_body``, the
``FOR SHARE`` re-read a placement takes after its rank-2a rows (RFC 0017 A3).
"""

from __future__ import annotations

import hashlib
import logging
from dataclasses import dataclass, field
from datetime import UTC, datetime

import sqlalchemy as sa
from sqlalchemy import select, update
from sqlalchemy.dialects.postgresql import insert as pg_insert
from sqlalchemy.ext.asyncio import AsyncSession
from sqlmodel import col

from isekai_oracle.core.logging import get_logging_context
from isekai_oracle.domain import social
from isekai_oracle.domain.skill_progress import SLOT_MAX
from isekai_oracle.models.activity_log import ActivityAction, ActivityLog
from isekai_oracle.models.body import Body

LOGGER = logging.getLogger(__name__)

FIRST_ORDINAL = 0
"""Every player's first body. Created lazily by the first read, never by a migration."""

DEFAULT_SLOTS = 1
"""Every body starts with one slot; ``buy_slot`` (A2, #546) raises it by one per purchase, at most to
``skill_progress.SLOT_MAX``. ``models/body.py``'s server default restates it."""

END_BODY_MAX_ATTEMPTS = 8
"""How many compare-and-set statements ``end_current_body`` tries before it gives up.

Each attempt that finds nothing means another death of the same actor ended
the body first, so the bound has to exceed any realistic count of one actor's
simultaneous deaths, not one. Exhausting it raises, and the death's whole
settlement rolls back with it (fail-closed); the resent frame retries.
"""

ACTOR_REF_LENGTH = 12
"""Hex characters of ``actor_ref``, the length ``invention/client.py``'s ``prompt_key`` keeps."""

BODY_BRAVEST_UNLOCK_RESOURCE_TYPE = "body_bravest_unlock"
"""The activity-log resource type for a body's bravest unlock."""

BODY_BRAVEST_UNLOCK_REASON_DEFAULT = "bested_bravest_claim"
"""Fallback audit reason for a body's bravest unlock."""

BODY_BRAVEST_UNLOCK_REASON_WON_CLAIM = "won_claim"
"""Audit reason for a newly won bravest claim."""

BODY_BRAVEST_UNLOCK_REASON_LEGACY_HEAL = "legacy_heal"
"""Audit reason for healing a pre-body-era bravest claim."""

BODY_SLOT_PURCHASE_RESOURCE_TYPE = "body_slot_purchase"
"""The activity-log resource type for a slot a body bought (RFC 0011 A2)."""

BODY_SLOT_PURCHASE_REASON_DEATH = "bought_at_death"
"""Audit reason for a slot bought by a death frame's ``bought_slot``."""


@dataclass(frozen=True)
class BodyState:
    """The open body as a reader sees it: which one, how many slots, and whether it bested the bravest."""

    ordinal: int
    slots: int
    bested_bravest: bool


@dataclass(frozen=True)
class BodyEnded:
    """What a keep-nothing death did to the body: the one it closed, the slots that went with it, the next."""

    ended_ordinal: int
    slots_lost: int
    next_ordinal: int
    bested_bravest: bool = field(compare=False, default=False)


@dataclass(frozen=True)
class SlotPurchase:
    """One accepted purchase as the caller read it: the body, its slots before, and what the death paid.

    ``ordinal`` and ``slots`` are what ``buy_slot`` pins its compare-and-set on;
    ``price`` and ``discarded_proficiency`` are only recorded in the audit row.
    """

    ordinal: int
    slots: int
    price: float
    discarded_proficiency: float


_NO_BODY = BodyState(ordinal=FIRST_ORDINAL, slots=DEFAULT_SLOTS, bested_bravest=False)
"""What any body reads before its row exists, and what a non-player always reads."""


def has_body(actor: str) -> bool:
    """Whether ``actor`` is a player, the only id space that has a body."""
    return social.is_player_actor(actor)


def actor_ref(actor: str) -> str:
    """A stable SHA-256 prefix of ``actor`` for log correlation.

    A pseudonym, not redaction: it keeps the raw ``player:<peer_id>`` out of a
    log line while letting two lines about one body be joined.
    """
    return hashlib.sha256(actor.encode()).hexdigest()[:ACTOR_REF_LENGTH]


def _open_row_clause(actor: str) -> sa.ColumnElement[bool]:
    """``actor``'s open ``body`` row: the one predicate both readers of it share."""
    return sa.and_(col(Body.actor) == actor, col(Body.ended_at).is_(None))


async def _select_open_body(session: AsyncSession, actor: str) -> BodyState | None:
    """The open row of ``actor``, read by plain columns with no lock, or ``None`` when it has none."""
    result = await session.execute(
        select(col(Body.ordinal), col(Body.slots), col(Body.bested_bravest_at).is_not(None)).where(
            _open_row_clause(actor)
        )
    )
    row = result.one_or_none()
    if row is None:
        return None
    ordinal, slots, bested = row
    return BodyState(ordinal=int(ordinal), slots=int(slots), bested_bravest=bool(bested))


async def lock_open_body(session: AsyncSession, actor: str) -> int | None:
    """``actor``'s open ordinal re-read under a ``FOR SHARE`` row lock, or ``None`` if none is visible. No commit.

    The one locking reader of ``body`` (RFC 0017 A3): a write keyed per body
    re-reads the open body under the rank-9 lock before it writes, after any
    rank-2a lock the caller holds. The predicate is ``_open_row_clause``, shared
    with ``_select_open_body``.
    ``FOR SHARE``, not ``FOR KEY SHARE``: ``end_current_body``'s close is a
    non-key ``UPDATE``, which conflicts with the first and not the second, so
    this blocks behind a death already in flight and then sees no open row at
    the ordinal it closed; a death not yet started waits for this caller's
    commit instead. A non-player reads ``FIRST_ORDINAL`` and no statement is
    issued, the ``peek_body`` shape.
    """
    if not has_body(actor):
        return FIRST_ORDINAL
    result = await session.execute(select(col(Body.ordinal)).where(_open_row_clause(actor)).with_for_update(read=True))
    ordinal = result.scalar_one_or_none()
    return None if ordinal is None else int(ordinal)


async def _insert_first_body(session: AsyncSession, actor: str) -> bool:
    """Insert ``actor``'s ordinal 0 unless any row conflicts; whether this statement inserted it.

    No conflict target, so a conflict on the primary key and on the partial
    open-row index are both a quiet no-op.
    """
    result = await session.execute(
        pg_insert(Body)
        .values(actor=actor, ordinal=FIRST_ORDINAL)
        .on_conflict_do_nothing()
        .returning(col(Body.ordinal))
    )
    return result.first() is not None


async def current_body(session: AsyncSession, actor: str) -> BodyState:
    """``actor``'s open body, created as ordinal 0 on first read. MAY COMMIT.

    A non-player reads ``BodyState(0, 1, False)`` and no statement is issued.
    For a player with no row, the lazy insert commits at once -- and with it
    anything else the session had pending -- so a caller that is
    mid-transaction (after a replay claim, or holding a rank-2 or rank-6 lock)
    must call ``peek_body`` instead. A racing first read blocks on the winner's
    insert for at most one statement, inserts nothing and finds its row.
    """
    if not has_body(actor):
        return _NO_BODY
    state = await _select_open_body(session, actor)
    if state is not None:
        return state
    if await _insert_first_body(session, actor):
        await session.commit()
    state = await _select_open_body(session, actor)
    if state is None:  # pragma: no cover - the insert, or the row it conflicted with, is the open ordinal 0
        msg = f"body for {actor_ref(actor)} has no open row after its first read"
        raise RuntimeError(msg)
    return state


async def peek_body(session: AsyncSession, actor: str) -> BodyState:
    """``actor``'s open body as ``current_body`` would return it, without creating it. Never commits.

    One plain ``SELECT`` and no lock. A missing row reads ``BodyState(0, 1,
    False)``, exactly what the lazy row would hold; a non-player reads the same
    with no statement. For any caller that must not insert or commit:
    mid-transaction, after a replay claim, or under the rank-2/rank-6 locks.
    """
    if not has_body(actor):
        return _NO_BODY
    state = await _select_open_body(session, actor)
    return _NO_BODY if state is None else state


async def mark_bested_bravest(
    session: AsyncSession,
    actor: str,
    ordinal: int,
    *,
    claim_source: dict[str, str] | None = None,
    reason: str = BODY_BRAVEST_UNLOCK_REASON_DEFAULT,
) -> bool:
    """Stamp ``bested_bravest_at`` on ``actor``'s open body ``ordinal``, if unset; whether a row changed.

    Set-if-null and pinned to the ordinal the caller read: it never rewrites a
    stamp, and once that body has ended it matches nothing, so a claim that
    landed on an old body can never mark the new one. Takes the rank-9 row
    lock and does NOT commit; ``teaching_service._claim_bested`` decides when
    it does. A non-player is never marked and no statement is issued.

    The heal for claims written before bodies existed is partial: a body-zero
    claim from then marks its body only when the player meets floor five's
    bravest again and that claim loses. A2 (#546) must not assume the unlock
    is complete for legacy actors.
    """
    if not has_body(actor):
        return False
    result = await session.execute(
        update(Body)
        .where(
            col(Body.actor) == actor,
            col(Body.ordinal) == ordinal,
            col(Body.ended_at).is_(None),
            col(Body.bested_bravest_at).is_(None),
        )
        .values(bested_bravest_at=sa.func.now())
        .returning(col(Body.ordinal))
        .execution_options(synchronize_session=False)
    )
    if result.first() is None:
        return False
    timestamp = datetime.now(UTC)
    session.add(
        ActivityLog(
            action=ActivityAction.UPDATE,
            resource_type=BODY_BRAVEST_UNLOCK_RESOURCE_TYPE,
            details={
                "actor_ref": actor_ref(actor),
                "body_ordinal": ordinal,
                "before": {"bested_bravest": False},
                "after": {"bested_bravest": True},
                "claim_source": claim_source or {"type": "unknown"},
                "timestamp": timestamp.isoformat(),
                "reason": reason,
            },
        )
    )
    return True


async def buy_slot(session: AsyncSession, actor: str, purchase: SlotPurchase) -> bool:
    """Raise ``actor``'s open body ``purchase.ordinal`` from ``purchase.slots`` by one; whether a row changed.

    One compare-and-set ``UPDATE ... RETURNING``, pinned on everything the
    caller read: the ordinal, an open body, the slots it holds now, the bested
    mark (the unlock) and a count below ``SLOT_MAX``. Under READ COMMITTED a
    racing purchase blocks on this row and then re-checks ``slots`` against the
    winner's version, so two buys from the same read change one row. A miss is
    the caller's refusal, never a retry. Takes the rank-9 row lock after
    ``skills`` (6) and does NOT commit; ``skill_service.apply_player_death``
    commits it with the rest of the death. A hit appends a
    ``body_slot_purchase`` audit row naming the body by ``actor_ref``, never by
    the raw ``player:<peer_id>``. A non-player buys nothing and no statement is
    issued.
    """
    if not has_body(actor):
        return False
    result = await session.execute(
        update(Body)
        .where(
            col(Body.actor) == actor,
            col(Body.ordinal) == purchase.ordinal,
            col(Body.ended_at).is_(None),
            col(Body.slots) == purchase.slots,
            col(Body.bested_bravest_at).is_not(None),
            col(Body.slots) < SLOT_MAX,
        )
        .values(slots=col(Body.slots) + 1)
        .returning(col(Body.slots))
        .execution_options(synchronize_session=False)
    )
    if result.first() is None:
        return False
    timestamp = datetime.now(UTC)
    session.add(
        ActivityLog(
            action=ActivityAction.UPDATE,
            resource_type=BODY_SLOT_PURCHASE_RESOURCE_TYPE,
            details={
                "actor_ref": actor_ref(actor),
                "body_ordinal": purchase.ordinal,
                "before": {"slots": purchase.slots},
                "after": {"slots": purchase.slots + 1},
                "price": purchase.price,
                "discarded_proficiency": purchase.discarded_proficiency,
                "timestamp": timestamp.isoformat(),
                "reason": BODY_SLOT_PURCHASE_REASON_DEATH,
            },
        )
    )
    return True


async def _close_open_body(session: AsyncSession, actor: str) -> tuple[int, int, bool] | None:
    """Close ``actor``'s open body by compare-and-set; its state, or ``None`` if none was open.

    Under READ COMMITTED a statement that waited on another ender's row lock
    re-checks ``ended_at IS NULL`` against the winner's row version, skips it,
    and cannot see the winner's freshly opened body: ``None`` then means "try
    again with a fresh statement", not "this actor has no body".
    """
    result = await session.execute(
        update(Body)
        .where(col(Body.actor) == actor, col(Body.ended_at).is_(None))
        .values(ended_at=sa.func.now())
        .returning(col(Body.ordinal), col(Body.slots), col(Body.bested_bravest_at))
        .execution_options(synchronize_session=False)
    )
    row = result.first()
    if row is None:
        return None
    ordinal, slots, bested_bravest_at = row
    return int(ordinal), int(slots), bested_bravest_at is not None


async def end_current_body(session: AsyncSession, actor: str) -> BodyEnded:
    """End ``actor``'s open body and open the next, in the caller's transaction. Does NOT commit.

    The caller is ``skill_service.apply_player_death``, a player's death that
    kept nothing; it holds ``vital_credit`` (2) and ``skills`` (6) already, and
    this takes ``body`` (9). An actor never read still gets an ordinal 0 to
    close. The next body starts with ``DEFAULT_SLOTS`` and no bested mark, and
    its ``started_at`` is the closing row's ``ended_at`` (one transaction, one
    ``now()``).

    A close that finds nothing open is retried up to ``END_BODY_MAX_ATTEMPTS``
    times, each logged; exhausting them raises ``RuntimeError``, and because
    nothing here commits, the caller's whole death rolls back with it.
    """
    await _insert_first_body(session, actor)
    for attempt in range(1, END_BODY_MAX_ATTEMPTS + 1):
        closed = await _close_open_body(session, actor)
        if closed is not None:
            ended_ordinal, slots, bested_bravest = closed
            next_ordinal = ended_ordinal + 1
            await session.execute(pg_insert(Body).values(actor=actor, ordinal=next_ordinal, slots=DEFAULT_SLOTS))
            return BodyEnded(
                ended_ordinal=ended_ordinal,
                slots_lost=slots,
                next_ordinal=next_ordinal,
                bested_bravest=bested_bravest,
            )
        if attempt < END_BODY_MAX_ATTEMPTS:
            LOGGER.info(
                "body_end_retry",
                extra={
                    **get_logging_context(),
                    "actor_ref": actor_ref(actor),
                    "attempt": attempt,
                    "max_attempts": END_BODY_MAX_ATTEMPTS,
                },
            )
    msg = f"body for {actor_ref(actor)} has no open row after {END_BODY_MAX_ATTEMPTS} attempts"
    raise RuntimeError(msg)
