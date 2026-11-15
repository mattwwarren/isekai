"""Skill XP fills from new patterns: accrue it from banked crossings, and report it (RFC 0017 A2).

Proposal D-SKILLXP, not yet in ARCHITECTURE.md. Every number is a starting
value, tuning. Two jobs, each with one definition:

``accrue_banked`` is called by ``link_service._bank_crossings`` only after
``crossing_bank_service.bank_crossings`` has committed, so the bank is durable
before any of this runs, and nothing here can abort it or ``ingest_events``. It
is best-effort, in ``skill_pair_service.record_pairs``'s shape: it stages inside
a SAVEPOINT (``begin_nested``), commits through ``_commit_accrual``, and on a
failure logs ``skill_xp_accrual_failed`` and skips the batch's XP. A staging
failure is unwound by the savepoint alone (it deliberately does not call
``session.rollback()``, which would expire every instance in the link's
connection-lived session); only a failed commit rolls back. A skipped, bounded,
poisoned or failed accrual loses that crossing's XP, accepted: nothing re-derives
it from the bank rows. Skill XP can never exceed the bank, because it is staged
only for entries whose bank commit already succeeded, and each banked row yields
at most one gain.

Only a player (``body_service.has_body``) accrues; the boss's banked crossings
earn nothing. A body's XP lives in its open run's ``Run.skill_xp`` keyed by
actor, folded by ``domain/skill_xp_track.py``: a new motif or a strictly stronger
score earns ``skill_xp_earned(floor)``, a repeat earns nothing. No open run (or
an ambiguous one) means no XP, logged ``skill_xp_skipped_no_open_run``. An
unreadable stored state is never overwritten: that body's crossings are skipped
and logged (``malformed_state``), so the state stays frozen until the run ends.

Locking (``db/LOCK_ORDER.md``): ``run`` (rank 7) alone, on the host session,
after the bank commit and so with every lower rank released, inside the
savepoint, in ``run_id`` order through ``run_service.lock_open_run``, and
committed before returning even when nothing changed, so the row lock is never
left held. Nothing else is locked after ``run``.

A resolved offer spends that XP (RFC 0017 A4, #1140), in two best-effort steps
on the same ``run`` row, both through ``lock_open_run``. ``open_offer`` is called
by ``offer_service.ask_offer`` when an offer's rows are first made and stamps
``{offer_id, required}`` on the body's state: the cost in force when the offer
opened, kept however the deepest floor moves, and the key that makes a resolution
consume once. ``consume_offer`` is called by the resolution (a pick or a decline)
and subtracts that ``required`` from ``earned`` (clamped at 0), advances the
ordinal and clears the record. ``open_offer`` commits itself (and so whatever the
host session has pending); ``consume_offer`` never commits, so the resolution's
final commit persists it and releases the row lock. A failure of either is logged
and costs that offer's consume, never the grant or the decline.

``report`` is the refresh's ``skill_xp`` (``api/link_connection.py``): plain
columns, no lock, ``None`` for a non-player, no open run or an unreadable state.
``required`` is ``skill_xp_required`` at the stored ordinal (which a resolved
offer advances by one), the run's deepest floor (clamped to ``MAX_INPUT``) and the
world seed (``floors.service.seed_for_world``).

This module imports ``run_service`` and ``body_service`` but never
``link_service``, which imports it; ``link_service`` marks the growth due for
the actors ``accrue_banked`` returns.

Every log line names a body by ``body_service.actor_ref``, a pseudonym, never by
its raw actor id: the ECS formatter does not scrub extras.
"""

from __future__ import annotations

import logging
from collections import Counter
from collections.abc import Sequence
from dataclasses import dataclass
from datetime import UTC, datetime

from sqlalchemy.ext.asyncio import AsyncSession

from isekai_oracle.contract.link_growth import SkillXp
from isekai_oracle.core.config import settings
from isekai_oracle.core.logging import get_logging_context
from isekai_oracle.domain import skill_xp_track
from isekai_oracle.domain.skill_xp import MAX_INPUT, skill_xp_required
from isekai_oracle.floors.service import seed_for_world
from isekai_oracle.models.activity_log import ActivityAction, ActivityLog
from isekai_oracle.services import body_service, run_service
from isekai_oracle.services.crossing_bank_service import FlooredCrossing

LOGGER = logging.getLogger(__name__)

SKILL_XP_ACCRUED = "skill_xp_accrued"
"""INFO, once per body that gained, after the accrual's commit."""
SKILL_XP_SKIPPED_NO_OPEN_RUN = "skill_xp_skipped_no_open_run"
"""INFO, once per body per batch whose banked crossings found no open run."""
SKILL_XP_ACCRUAL_FAILED = "skill_xp_accrual_failed"
"""WARNING for a data-driven skip, ERROR with the traceback for an exception or a failed commit."""
SKILL_XP_STATE_UNREADABLE = "skill_xp_state_unreadable"
"""WARNING, from ``report``, when a body's stored state cannot be read."""
SKILL_XP_OFFER_OPENED = "skill_xp_offer_opened"
"""INFO, once per body whose open offer was stamped or replaced, after the stamp's commit.

Fields: ``world``, ``actor_ref``, ``run``, ``offer_id``, ``required``.
"""
SKILL_XP_CONSUMED = "skill_xp_consumed"
"""INFO, once per resolved offer that consumed, logged after the caller's commit.

Fields: ``world``, ``actor_ref``, ``run``, ``offer_id``, ``taken``, ``earned``, ``required``, ``ordinal``.
"""
SKILL_XP_CONSUME_SKIPPED = "skill_xp_consume_skipped"
"""INFO, once per resolved offer that consumed nothing for a stored reason.

Fields: ``world``, ``actor_ref``, ``offer_id``, ``reason`` (``no_open_run``, ``no_open_offer`` or ``malformed_state``).
"""
SKILL_XP_CONSUME_FAILED = "skill_xp_consume_failed"
"""ERROR, once per open or consume that raised, without a traceback: a driver message can echo a raw actor id.

Fields: ``world``, ``actor_ref``, ``offer_id``, ``stage`` (``open`` or ``consume``), ``error_type``.
"""

REASON_MALFORMED_STATE = "malformed_state"
REASON_NO_OPEN_RUN = "no_open_run"
REASON_NO_OPEN_OFFER = "no_open_offer"
STAGE_OPEN = "open"
STAGE_CONSUME = "consume"
REASON_EXCEPTION = "exception"
REASON_COMMIT_FAILED = "commit_failed"
SKILL_XP_CONSUMPTION_RESOURCE_TYPE = "skill_xp_consumption"


@dataclass(frozen=True, slots=True)
class Accrued:
    """One body whose skill XP moved in a batch, and where it now stands."""

    actor: str
    run: str
    gained: int
    earned: int
    required: int
    ordinal: int


@dataclass(frozen=True, slots=True)
class Consumption:
    """What a resolved offer took from one body, and where its XP and ordinal now stand (staged, not yet committed)."""

    actor: str
    run: str
    offer_id: str
    taken: int
    required: int
    earned: int
    ordinal: int


async def accrue_banked(session: AsyncSession, entries: Sequence[FlooredCrossing]) -> list[Accrued]:
    """Fold the batch's just-banked crossings into each player's skill XP; the bodies that gained.

    Call only after the bank's commit. Never raises (``CancelledError`` aside):
    every failure is logged and costs that batch's XP. A batch with no player's
    crossing reads nothing.
    """
    by_actor: dict[str, list[FlooredCrossing]] = {}
    for entry in entries:
        if body_service.has_body(entry.crossing.actor):
            by_actor.setdefault(entry.crossing.actor, []).append(entry)
    if not by_actor:
        return []
    try:
        async with session.begin_nested():
            accrued = await _stage(session, by_actor)
    except Exception as error:
        _log_failed(REASON_EXCEPTION, sorted(by_actor), None, _count(by_actor), error)
        return []
    try:
        await _commit_accrual(session)
    except Exception as error:
        _log_failed(REASON_COMMIT_FAILED, sorted(by_actor), None, _count(by_actor), error)
        await session.rollback()
        return []
    for each in accrued:
        LOGGER.info(
            SKILL_XP_ACCRUED,
            extra={
                **get_logging_context(),
                "world": settings.world_id,
                "actor_ref": body_service.actor_ref(each.actor),
                "run": each.run,
                "gained": each.gained,
                "earned": each.earned,
                "required": each.required,
                "ordinal": each.ordinal,
            },
        )
    return accrued


async def _commit_accrual(session: AsyncSession) -> None:
    """The commit of the staged XP, one line so a test can fail it alone."""
    await session.commit()


async def _stage(session: AsyncSession, by_actor: dict[str, list[FlooredCrossing]]) -> list[Accrued]:
    """Lock each touched open run in ``run_id`` order and fold its bodies' crossings, without committing."""
    world = settings.world_id
    runs: dict[str, list[str]] = {}
    for actor in sorted(by_actor):
        run_id = await run_service.open_run_for_actor(session, world, actor)
        if run_id is None:
            _log_no_open_run(actor, len(by_actor[actor]))
            continue
        runs.setdefault(run_id, []).append(actor)
    seed = seed_for_world(world)
    accrued: list[Accrued] = []
    for run_id in sorted(runs):
        row = await run_service.lock_open_run(session, world, run_id)
        if row is None:
            for actor in runs[run_id]:
                _log_no_open_run(actor, len(by_actor[actor]))
            continue
        stored = row.skill_xp
        updated: dict[str, object] = dict(stored) if isinstance(stored, dict) else {}
        run_changed = False
        for actor in runs[run_id]:
            moved = _fold(stored, actor, by_actor[actor], run_id)
            if moved is None:
                continue
            state, gained, changed = moved
            if changed:
                updated[actor] = skill_xp_track.dump(state)
                run_changed = True
            required = _required(state["ordinal"], row.deepest_floor, seed)
            accrued.extend(_accrued(actor, run_id, state, gained, required))
        if run_changed:
            # A new dict, assigned: JSONB has no in-place change tracking.
            row.skill_xp = updated
    return accrued


def _fold(
    stored: object, actor: str, entries: Sequence[FlooredCrossing], run_id: str
) -> tuple[skill_xp_track.SkillXpState, int, bool] | None:
    """``actor``'s state after its crossings and their gain; ``None`` when it is unreadable."""
    state = skill_xp_track.load_for(stored, actor)
    if state is None:
        _log_failed(REASON_MALFORMED_STATE, [actor], run_id, len(entries), None)
        return None
    before_banked = dict(state["banked"])
    gained = 0
    skips: Counter[skill_xp_track.Skip] = Counter()
    for entry in entries:
        accrual = skill_xp_track.accrue(state, entry.crossing.motif_id, entry.crossing.score, entry.floor)
        gained += accrual.gained
        if accrual.skip is not None:
            skips[accrual.skip] += 1
    for skip, count in sorted(skips.items()):
        _log_failed(skip.value, [actor], run_id, count, None)
    return state, gained, state["banked"] != before_banked


def _accrued(actor: str, run_id: str, state: skill_xp_track.SkillXpState, gained: int, required: int) -> list[Accrued]:
    """Return the post-commit log result only when XP actually moved."""
    if not gained:
        return []
    return [Accrued(actor, run_id, gained, state["earned"], required, state["ordinal"])]


async def report(session: AsyncSession, actor: str) -> SkillXp | None:
    """``actor``'s ``{earned, required}`` as the refresh carries it, or ``None``.

    ``None`` for a non-player, a body with no open run (or an ambiguous one), and
    a stored state that cannot be read, the last logged
    ``skill_xp_state_unreadable``. Plain columns and no lock; never raises on
    stored data.
    """
    if not body_service.has_body(actor):
        return None
    world = settings.world_id
    run_id = await run_service.open_run_for_actor(session, world, actor)
    if run_id is None:
        return None
    view = await run_service.skill_xp_view(session, world, run_id)
    if view is None:
        return None
    state = skill_xp_track.load_for(view.skill_xp, actor)
    if state is None:
        LOGGER.warning(
            SKILL_XP_STATE_UNREADABLE,
            extra={
                **get_logging_context(),
                "world": world,
                "actor_ref": body_service.actor_ref(actor),
                "run": run_id,
            },
        )
        return None
    required = _required(state["ordinal"], view.deepest_floor, seed_for_world(world))
    return SkillXp(earned=state["earned"], required=required)


async def open_offer(session: AsyncSession, actor: str, offer_id: str) -> None:
    """Stamp ``offer_id`` as ``actor``'s open offer at the ``required`` in force now; best-effort, never raises.

    Called by ``offer_service.ask_offer`` after the offer's rows are first made, and only
    then: a repeat for the open ``offer_id`` keeps the stamped ``required``, a different one
    replaces the record (an offer abandoned without a resolution is overwritten). It does
    nothing for a non-player, a body with no open run (or an ambiguous one) and an
    unreadable stored state, which is never overwritten.

    COMMITS whatever the host session has pending, even when nothing changes, so the
    ``run`` row lock (rank 7, ``db/LOCK_ORDER.md``) is never left held; call it only
    where every pending write is meant to land. A failure is logged
    ``skill_xp_consume_failed`` (stage ``open``), unwound by the savepoint, and the
    offer's later resolution then finds no record and consumes nothing.
    """
    if not body_service.has_body(actor):
        return
    try:
        async with session.begin_nested():
            opened = await _stage_open(session, actor, offer_id)
    except Exception as error:
        _log_consume_failed(STAGE_OPEN, actor, offer_id, error)
        return
    try:
        await _commit_open(session)
    except Exception as error:
        _log_consume_failed(STAGE_OPEN, actor, offer_id, error)
        await session.rollback()
        return
    if opened is not None:
        LOGGER.info(
            SKILL_XP_OFFER_OPENED,
            extra={**_consume_fields(actor, offer_id), "run": opened[0], "required": opened[1]},
        )


async def _commit_open(session: AsyncSession) -> None:
    """The commit of the stamped record, one line so a test can fail it alone."""
    await session.commit()


async def _stage_open(session: AsyncSession, actor: str, offer_id: str) -> tuple[str, int] | None:
    """Stamp the record on ``actor``'s open run; ``(run, required)`` when it changed the state, else ``None``."""
    world = settings.world_id
    run_id = await run_service.open_run_for_actor(session, world, actor)
    if run_id is None:
        return None
    row = await run_service.lock_open_run(session, world, run_id)
    if row is None:
        return None
    state = skill_xp_track.load_for(row.skill_xp, actor)
    if state is None:
        _log_failed(REASON_MALFORMED_STATE, [actor], run_id, 0, None)
        return None
    required = _required(state["ordinal"], row.deepest_floor, seed_for_world(world))
    if not skill_xp_track.open_offer(state, offer_id, required):
        return None
    row.skill_xp = _replaced(row.skill_xp, actor, state)
    return run_id, state["offer"]["required"]


async def consume_offer(session: AsyncSession, actor: str, offer_id: str) -> Consumption | None:
    """Take the open offer's ``required`` from ``actor``'s ``earned`` and advance its ordinal; ``None`` if nothing.

    Called by ``offer_service`` when ``offer_id`` resolves, a pick or a decline, after the
    grant's and the decline's own commits. It stages inside a SAVEPOINT and DOES NOT COMMIT:
    the caller's resolution commit persists it and releases the ``run`` row lock (rank 7,
    ``db/LOCK_ORDER.md``, nothing is locked after it), and a rollback undoes it. A replay,
    an offer another one overwrote and an offer never stamped match no open record and
    consume nothing (``skill_xp_consume_skipped``, ``no_open_offer``), as do a non-player
    (silent), a body with no open run and an unreadable stored state. Never raises
    (``CancelledError`` aside): a failure is logged ``skill_xp_consume_failed``, unwound by
    the savepoint, and costs this one consume, never the resolution.
    """
    if not body_service.has_body(actor):
        return None
    try:
        async with session.begin_nested():
            consumption = await _stage_consume(session, actor, offer_id)
    except Exception as error:
        _log_consume_failed(STAGE_CONSUME, actor, offer_id, error)
        return None
    return consumption


async def _stage_consume(session: AsyncSession, actor: str, offer_id: str) -> Consumption | None:
    """Lock ``actor``'s open run and fold the consume into its state, without committing."""
    world = settings.world_id
    run_id = await run_service.open_run_for_actor(session, world, actor)
    row = None if run_id is None else await run_service.lock_open_run(session, world, run_id)
    if run_id is None or row is None:
        _log_consume_skipped(actor, offer_id, REASON_NO_OPEN_RUN)
        return None
    state = skill_xp_track.load_for(row.skill_xp, actor)
    if state is None:
        _log_consume_skipped(actor, offer_id, REASON_MALFORMED_STATE)
        return None
    before_earned = state["earned"]
    before_ordinal = state["ordinal"]
    consumed = skill_xp_track.consume(state, offer_id)
    if consumed is None:
        _log_consume_skipped(actor, offer_id, REASON_NO_OPEN_OFFER)
        return None
    row.skill_xp = _replaced(row.skill_xp, actor, state)
    session.add(
        ActivityLog(
            action=ActivityAction.UPDATE,
            resource_type=SKILL_XP_CONSUMPTION_RESOURCE_TYPE,
            details={
                "actor_ref": body_service.actor_ref(actor),
                "run": run_id,
                "offer_id": offer_id,
                "before": {"earned": before_earned, "ordinal": before_ordinal},
                "after": {"earned": state["earned"], "ordinal": state["ordinal"]},
                "required": consumed.required,
                "taken": consumed.taken,
                "timestamp": datetime.now(UTC).isoformat(),
                "outcome": "consumed",
            },
        )
    )
    return Consumption(actor, run_id, offer_id, consumed.taken, consumed.required, state["earned"], state["ordinal"])


def _replaced(stored: object, actor: str, state: skill_xp_track.SkillXpState) -> dict[str, object]:
    """The run's whole ``skill_xp`` with ``actor``'s entry replaced: a new dict, as JSONB has no in-place tracking."""
    updated: dict[str, object] = dict(stored) if isinstance(stored, dict) else {}
    updated[actor] = skill_xp_track.dump(state)
    return updated


def _consume_fields(actor: str, offer_id: str) -> dict[str, object]:
    return {
        **get_logging_context(),
        "world": settings.world_id,
        "actor_ref": body_service.actor_ref(actor),
        "offer_id": offer_id,
    }


def log_consumed(consumption: Consumption) -> None:
    """Emit the success line after the caller has committed the staged mutation and audit row."""
    LOGGER.info(
        SKILL_XP_CONSUMED,
        extra={
            **_consume_fields(consumption.actor, consumption.offer_id),
            "run": consumption.run,
            "taken": consumption.taken,
            "earned": consumption.earned,
            "required": consumption.required,
            "ordinal": consumption.ordinal,
        },
    )


def _log_consume_skipped(actor: str, offer_id: str, reason: str) -> None:
    LOGGER.info(SKILL_XP_CONSUME_SKIPPED, extra={**_consume_fields(actor, offer_id), "reason": reason})


def _log_consume_failed(stage: str, actor: str, offer_id: str, error: Exception) -> None:
    """ERROR with the error's class only: a driver message can carry the raw actor id the log must not."""
    LOGGER.error(
        SKILL_XP_CONSUME_FAILED,
        extra={**_consume_fields(actor, offer_id), "stage": stage, "error_type": type(error).__name__},
    )


def _required(ordinal: int, deepest_floor: int, seed: int) -> int:
    """The next offer's cost: the stored ordinal, the run's deepest floor clamped to the curve's ceiling, the seed."""
    return skill_xp_required(ordinal, min(deepest_floor, MAX_INPUT), seed)


def _count(by_actor: dict[str, list[FlooredCrossing]]) -> int:
    return sum(len(entries) for entries in by_actor.values())


def _log_no_open_run(actor: str, crossings: int) -> None:
    LOGGER.info(
        SKILL_XP_SKIPPED_NO_OPEN_RUN,
        extra={
            **get_logging_context(),
            "world": settings.world_id,
            "actor_ref": body_service.actor_ref(actor),
            "crossings": crossings,
        },
    )


def _log_failed(
    reason: str, actors: Sequence[str], run_id: str | None, crossings: int, error: Exception | None
) -> None:
    """One ``skill_xp_accrual_failed``: WARNING for a data-driven skip, ERROR with the traceback for an error."""
    extra = {
        **get_logging_context(),
        "world": settings.world_id,
        "reason": reason,
        "actor_refs": sorted(body_service.actor_ref(actor) for actor in actors),
        "run": run_id,
        "crossings": crossings,
        "error_type": type(error).__name__ if error is not None else None,
    }
    if error is None:
        LOGGER.warning(SKILL_XP_ACCRUAL_FAILED, extra=extra)
    else:
        LOGGER.exception(SKILL_XP_ACCRUAL_FAILED, extra=extra)
