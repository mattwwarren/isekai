"""Apply a placement and decay the placed layer (RFC 0017 A3, proposal D-PLACED, not yet in ARCHITECTURE.md).

The math is ``domain/placed.py``'s; this module owns the order, the replay
claim (``ingested_event_service.claim_events``), the locks, the writes, the
three ``placement_*`` log events and the ``placement`` and ``placed_decay``
audit rows, so the logging contract lives in one place.

**Identity.** Every log line and audit row here names the body by
``body_service.actor_ref(actor)`` under the key ``actor_ref``, never the raw
``player:<peer_id>``, beside ``body_ordinal``, so a placement line can be
joined to the body lines (``body_service`` keeps the same rule); every log
call spreads ``get_logging_context()``.

**Locks.** ``placed_attribute`` is rank 2a in ``db/LOCK_ORDER.md``. A
placement takes its six rows (2a), then re-reads the open body under ``FOR
SHARE`` (rank 9, ``body_service.lock_open_body``), and after that waits on
nothing: it only validates and commits. ``decay_layer`` runs inside
``skill_service.apply_player_death`` after ``vital_credit`` (2) and before
``skills`` (6).
"""

from __future__ import annotations

import logging
from dataclasses import dataclass
from datetime import UTC, datetime
from enum import StrEnum

from sqlalchemy import select
from sqlalchemy.dialects.postgresql import insert as pg_insert
from sqlalchemy.ext.asyncio import AsyncSession
from sqlmodel import col

from isekai_oracle.api.link_replay import epoch_parts, replay_key
from isekai_oracle.contract.common import ATTRIBUTES
from isekai_oracle.contract.link_placed import PlacementPayload
from isekai_oracle.core.logging import get_logging_context
from isekai_oracle.domain.placed import (
    LayerState,
    PlacementRefusal,
    decay_placed,
    refusal_for,
    unspent_points,
)
from isekai_oracle.models.activity_log import ActivityAction, ActivityLog
from isekai_oracle.models.body import Body
from isekai_oracle.models.placed_attribute import PlacedAttribute
from isekai_oracle.services import body_service, ingested_event_service

LOGGER = logging.getLogger(__name__)

PLACEMENT_APPLIED = "placement_applied"
"""INFO, once per accepted placement, after its commit."""
PLACEMENT_REFUSED = "placement_refused"
"""WARNING, once per refused placement; nothing was written."""
PLACEMENT_REPLAYED = "placement_replayed"
"""INFO, once per resent placement whose replay claim was already taken."""
PLACEMENT_REPLAY_KIND = "placement"
"""Replay-key kind for placement frames."""

PLACEMENT_RESOURCE_TYPE = "placement"
"""The activity-log resource type for one accepted placement."""
PLACEMENT_REASON = "attribute_placement"
"""Audit reason for a placement the player spent on an attribute."""

PLACED_DECAY_RESOURCE_TYPE = "placed_decay"
"""The activity-log resource type for one placed attribute a death decayed."""
PLACED_DECAY_REASON_DEATH = "player_death"
"""Audit reason for a decay taken by a player's death."""

KEY_FIELDS = ("actor", "body_ordinal", "attribute")
"""``placed_attribute``'s primary key, the conflict target and the rank-2a sort order."""


class PlacementStatus(StrEnum):
    """What ``apply_placement`` did with one frame."""

    APPLIED = "applied"
    REFUSED = "refused"
    REPLAYED = "replayed"


@dataclass(frozen=True, slots=True)
class PlacementOutcome:
    """The status of one placement, and its refusal when it was refused."""

    status: PlacementStatus
    refusal: PlacementRefusal | None = None


def placement_replay_key(world: str, payload: PlacementPayload, seq: int) -> str:
    """The frame's own replay key, with its game-process ``epoch`` when it carries one (R5).

    ``body_ordinal`` is left out, so a resend after a death is still a
    duplicate. The epoch keeps a restarted game, whose ``seq`` restarts at 1,
    from aliasing an earlier placement; absent, the key is the one a frame
    from before the field always had.
    """
    return replay_key(
        PLACEMENT_REPLAY_KIND,
        world,
        payload.actor,
        payload.attribute,
        payload.points,
        payload.level_up_ordinal,
        seq,
        *epoch_parts(payload.epoch),
    )


def _frame_fields(payload: PlacementPayload, body_ordinal: int | None) -> dict[str, object]:
    """The fields every ``placement_*`` line carries, the identity rule applied."""
    return {
        **get_logging_context(),
        "actor_ref": body_service.actor_ref(payload.actor),
        "attribute": payload.attribute,
        "points": payload.points,
        "level_up_ordinal": payload.level_up_ordinal,
        "body_ordinal": body_ordinal,
    }


def _refuse(
    payload: PlacementPayload, body_ordinal: int | None, reason: PlacementRefusal, **extra: object
) -> PlacementOutcome:
    LOGGER.warning(PLACEMENT_REFUSED, extra={**_frame_fields(payload, body_ordinal), "reason": reason.value, **extra})
    return PlacementOutcome(PlacementStatus.REFUSED, reason)


async def _lock_layer(
    session: AsyncSession, actor: str, body_ordinal: int
) -> dict[tuple[object, ...], PlacedAttribute]:
    """Create-if-absent and lock one body's six rows (rank 2a) in two statements, keyed ``(actor, ordinal, attr)``.

    The rank-2a order is ``attribute`` ascending within one ``(actor,
    body_ordinal)``. The insert writes ``sorted(ATTRIBUTES)`` because
    ``ATTRIBUTES`` is not alphabetical and Postgres applies ``VALUES`` in the
    order given, so the insert and the lock take the rows in the same order.
    One bulk insert and one locking select replace the insert-and-select pair
    per key that ``db.locking.lock_or_create_rows`` issues (twelve statements).
    """
    await session.execute(
        pg_insert(PlacedAttribute)
        .values(
            [
                {"actor": actor, "body_ordinal": body_ordinal, "attribute": attribute}
                for attribute in sorted(ATTRIBUTES)
            ]
        )
        .on_conflict_do_nothing(index_elements=list(KEY_FIELDS))
    )
    result = await session.execute(
        select(PlacedAttribute)
        .where(col(PlacedAttribute.actor) == actor, col(PlacedAttribute.body_ordinal) == body_ordinal)
        .order_by(col(PlacedAttribute.attribute))
        .with_for_update()
        .execution_options(populate_existing=True)
    )
    return {(row.actor, row.body_ordinal, row.attribute): row for row in result.scalars().all()}


def _layer(rows: dict[tuple[object, ...], PlacedAttribute]) -> dict[str, LayerState]:
    return {
        row.attribute: LayerState(points=row.points, life_spent=row.life_spent, life_ordinal=row.life_ordinal)
        for row in rows.values()
    }


async def apply_placement(
    session: AsyncSession, world: str, payload: PlacementPayload, *, seq: int
) -> PlacementOutcome:
    """Spend ``payload.points`` on one attribute of the actor's open body, or refuse and write nothing.

    1. A non-player is refused ``not_a_player`` with no database work.
    2. The body is read with ``current_body`` before anything is pending (its
       lazy insert may commit), then the frame's replay key is claimed; a lost
       claim rolls back and is ``placement_replayed``.
    3. The six rows are created if absent and locked by ``_lock_layer`` (rank 2a), then the open body is
       re-read under ``FOR SHARE`` (rank 9). A different ordinal (a death
       ended the body in between) rolls back the claim and the rows together
       and is refused ``body_moved``: a refusal, not a re-run, because a moved
       body means a death and unspent points die with the life (R2).
    4. ``refusal_for`` judges the six rows; a refusal rolls back the same way.
    5. Accepted: the target row gains the points and one ``placement`` audit
       row is added; the one commit writes both and releases both locks, and
       ``placement_applied`` is logged.
    """
    if not body_service.has_body(payload.actor):
        return _refuse(payload, None, PlacementRefusal.NOT_A_PLAYER)
    state = await body_service.current_body(session, payload.actor)
    key = placement_replay_key(world, payload, seq)
    claimed = await ingested_event_service.claim_events(session, {key})
    if not claimed[key]:
        await session.rollback()
        LOGGER.info(PLACEMENT_REPLAYED, extra={**_frame_fields(payload, state.ordinal), "replay_key": key})
        return PlacementOutcome(PlacementStatus.REPLAYED)

    rows = await _lock_layer(session, payload.actor, state.ordinal)
    open_ordinal = await body_service.lock_open_body(session, payload.actor)
    if open_ordinal != state.ordinal:
        await session.rollback()
        return _refuse(payload, state.ordinal, PlacementRefusal.BODY_MOVED, open_ordinal=open_ordinal)

    layer = _layer(rows)
    refusal = refusal_for(layer, payload.attribute, payload.points, payload.level_up_ordinal)
    if refusal is not None:
        await session.rollback()
        return _refuse(payload, state.ordinal, refusal)

    row = rows[(payload.actor, state.ordinal, payload.attribute)]
    before = row.points
    row.points += payload.points
    row.life_spent += payload.points
    row.life_ordinal = max(row.life_ordinal, payload.level_up_ordinal)
    placed_now = row.points
    unspent_after = unspent_points(_layer(rows), payload.level_up_ordinal)
    session.add(_placement_audit(payload, state.ordinal, before, placed_now, key))
    await session.commit()
    LOGGER.info(
        PLACEMENT_APPLIED,
        extra={**_frame_fields(payload, state.ordinal), "placed_now": placed_now, "unspent_after": unspent_after},
    )
    return PlacementOutcome(PlacementStatus.APPLIED)


def _placement_audit(payload: PlacementPayload, body_ordinal: int, before: int, after: int, key: str) -> ActivityLog:
    """The append-only audit row of one accepted placement, written in its own transaction (comment R6)."""
    return ActivityLog(
        action=ActivityAction.UPDATE,
        resource_type=PLACEMENT_RESOURCE_TYPE,
        details={
            "actor_ref": body_service.actor_ref(payload.actor),
            "attribute": payload.attribute,
            "points": payload.points,
            "level_up_ordinal": payload.level_up_ordinal,
            "body_ordinal": body_ordinal,
            "before": {"points": before},
            "after": {"points": after},
            "replay_key": key,
            "timestamp": datetime.now(UTC).isoformat(),
            "reason": PLACEMENT_REASON,
        },
    )


async def decay_layer(
    session: AsyncSession, actor: str, proficiency_decay: float, *, death_replay_key: str
) -> dict[str, int]:
    """Decay the open body's layer for one death; ``{attribute: points taken}`` for the rows that moved.

    Neither commits nor rolls back: this runs inside
    ``skill_service.apply_player_death``'s transaction, under its replay
    claim, after ``vital_credit`` (2) and before ``skills`` (6), and takes its
    rank-2a lock in one ``FOR UPDATE OF placed_attribute`` over the rows of the
    actor's open body. Every row loses ``decay_placed(points,
    proficiency_decay)`` (all six evenly, R3) and has ``life_spent`` and
    ``life_ordinal`` zeroed (R2); a row decayed to zero is kept. Each row whose
    points moved writes a ``placed_decay`` audit row naming the body by
    ``actor_ref`` and the ordinal the join found open; ``death_replay_key`` is
    mandatory, as ``credit_service.decay_vitals_by``'s is. No layer, no rows,
    an empty dict.
    """
    audit_timestamp = datetime.now(UTC).isoformat()
    result = await session.execute(
        select(PlacedAttribute, col(Body.ordinal))
        .join(
            Body,
            (col(Body.actor) == col(PlacedAttribute.actor)) & (col(Body.ordinal) == col(PlacedAttribute.body_ordinal)),
        )
        .where(col(PlacedAttribute.actor) == actor, col(Body.ended_at).is_(None))
        .order_by(col(PlacedAttribute.attribute))
        .with_for_update(of=PlacedAttribute)
        .execution_options(populate_existing=True)
    )
    taken: dict[str, int] = {}
    for row, body_ordinal in result.all():
        before = row.points
        before_life_spent = row.life_spent
        before_life_ordinal = row.life_ordinal
        amount = decay_placed(before, proficiency_decay)
        row.points = before - amount
        row.life_spent = 0
        row.life_ordinal = 0
        if amount == 0 and before_life_spent == 0 and before_life_ordinal == 0:
            continue
        if amount:
            taken[row.attribute] = amount
        session.add(
            ActivityLog(
                action=ActivityAction.UPDATE,
                resource_type=PLACED_DECAY_RESOURCE_TYPE,
                details={
                    "actor_ref": body_service.actor_ref(actor),
                    "attribute": row.attribute,
                    "body_ordinal": int(body_ordinal),
                    "before": {
                        "points": before,
                        "life_spent": before_life_spent,
                        "life_ordinal": before_life_ordinal,
                    },
                    "after": {
                        "points": row.points,
                        "life_spent": row.life_spent,
                        "life_ordinal": row.life_ordinal,
                    },
                    "amount_taken": amount,
                    "proficiency_decay": proficiency_decay,
                    "replay_key": death_replay_key,
                    "timestamp": audit_timestamp,
                    "reason": PLACED_DECAY_REASON_DEATH,
                },
            )
        )
    return taken
