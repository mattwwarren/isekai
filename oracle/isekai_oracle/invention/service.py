"""The crossing-to-grant state machine, and the job row that lets a restart finish it.

Three refusals are deliberately different things. A transport failure is
retried, because the model not answering says nothing about the skill. A
validation failure is not, because asking the same question again gets the same
illegal answer. A balance failure is not either, and it is checked at two tiers
rather than one: a skill that is fair where it was earned and dominant one
floor down is not fair (R1). The bravest's rite is the one exception (#1255,
D-BRAVEST): a validation or balance refusal of its first reply earns one further
ask that says why (``_ask_model``), and a rite job that still ends with no rite
gives back the body's claim on the bravest (``_terminate``). ``ISEKAI_BALANCE_GATE=record`` (#607, tuning only)
lifts that one refusal and nothing else: the check still runs at both tiers
and its verdict is still persisted, but a refused skill is granted.

Work runs in a task of its own with a session of its own, mirroring
``credit_service._generate_floors_below``: a job failing must not roll back the
ingest that produced the crossing.
"""

from __future__ import annotations

import asyncio
import contextlib
import dataclasses
import logging
from collections.abc import AsyncIterator, Awaitable, Callable, Sequence
from dataclasses import asdict
from datetime import UTC, datetime
from typing import Any
from uuid import UUID, uuid4

from sqlalchemy import ColumnElement, func, or_, select, update
from sqlalchemy.exc import DisconnectionError, InterfaceError, OperationalError
from sqlalchemy.exc import TimeoutError as PoolTimeoutError
from sqlalchemy.ext.asyncio import AsyncSession
from sqlmodel import col

from isekai_oracle.balance import check
from isekai_oracle.balance.check import BalanceVerdict
from isekai_oracle.contract.skill import Provenance, Skill
from isekai_oracle.core.config import AUX_JOB_BOUND_ERROR_KEY, INVENTION_JOB_BOUND_ERROR_KEY, settings
from isekai_oracle.core.logging import get_logging_context
from isekai_oracle.db import session as db_session
from isekai_oracle.domain import offer_evidence, social
from isekai_oracle.invention import admission, offer_progress
from isekai_oracle.invention.admission import JobShedError, Reservation
from isekai_oracle.invention.client import (
    LiveModelClient,
    ModelClient,
    ModelOutputError,
    RecordedModelClient,
    prompt_key,
)
from isekai_oracle.invention.model_calls import (
    MALFORMED_RETRY_ROUNDS,
    CallProvenance,
    RecordingModelClient,
    classify_client_kind,
)
from isekai_oracle.invention.model_slots import PrioritySemaphore, SlotPriority
from isekai_oracle.invention.parse import parse_skill_document
from isekai_oracle.invention.prompt import PromptInput, build_prompt
from isekai_oracle.models.activity_log import ActivityAction, ActivityLog
from isekai_oracle.models.invention_job import (
    RETIRABLE_STATUSES,
    UNFINISHED_STATUSES,
    InventionJob,
    JobStatus,
)
from isekai_oracle.models.model_call import ModelCallKind, ModelCallOutcome
from isekai_oracle.models.skill import GrantedSkill
from isekai_oracle.motifs.engine import SkillFire
from isekai_oracle.motifs.loader import UnknownMotifError, resolve_motif
from isekai_oracle.motifs.retire import retire_uncompilable_mined_motifs
from isekai_oracle.motifs.tracker import MAX_DIFFICULTY_TIER, MotifCrossing
from isekai_oracle.services import (
    body_service,
    credit_service,
    ingested_event_service,
    job_runner,
    motif_tracker_service,
    run_service,
    skill_pair_service,
    stream_service,
)
from isekai_oracle.skills import validator
from isekai_oracle.skills.budget import fusion_basis

LOGGER = logging.getLogger(__name__)

INVENTION_JOB_DEFERRED_EVENT = "invention_job_deferred"
INVENTION_JOB_DEFERRED_REASON = "slot_reserved_for_offers"

MAX_ATTEMPTS = 3
BACKOFF_SECONDS = (1.0, 4.0)
"""Waits *between* attempts, so three attempts wait twice. Literal rather than
configurable: C2 tuned these to 1s/4s for a local model that answers in tens of
seconds. The malformed round waits neither -- see ``invention/model_calls.py``
for why the two retry loops have different policies."""

JOB_BOUND_MARGIN_S = 30.0
"""Slack added to the derived job bound. It absorbs the per-attempt provenance write
(``RecordingModelClient._record`` commits a row after each attempt) and scheduling,
so the bound is never equal to the chain it must not cut."""

CLAIM_MARKER_KEY = "_claim_token"
"""The transient response field naming the task which claimed a job. The stored string predates the name."""

RITE_CLAIM_KEY = "rite_claim"
"""The ``ingested_event`` key a bravest's rite was earned under, carried in an unfinished job's ``response_json``.

Only a bravest's rite carries it (``Teaching.claim_key``), so it is also what
marks a job as one: it earns the second ask and the release (#1255). The exact
key, not the body's ordinal re-read at the end: the body may have ended since,
and the next body's claim is not this job's to give back."""

FIRST_REFUSAL_KEY = "first_refusal"
"""Why a rite's first reply was refused, stored before its second ask so a redrive makes only that one (#1255).

Kept in the final ``response_json`` of an answered second ask."""

CARRIED_KEYS = frozenset({RITE_CLAIM_KEY, FIRST_REFUSAL_KEY})
"""What an unfinished rite's ``response_json`` holds beside the claim marker. None of it is an answer."""

BRAVEST_CLAIM_RELEASE_RESOURCE_TYPE = "bravest_claim_release"
"""Activity-log resource type of the audit row a released once-per-body claim writes (#1255)."""

NO_RITE_STATUSES = frozenset({JobStatus.REJECTED, JobStatus.FAILED})
"""The terminal statuses that leave no rite behind, so they release the claim it was earned under."""

INVENTION_JOB_TRANSITION_RESOURCE = "invention_job_transition"
"""Activity-log resource type for terminal crash transitions."""

AUX_JOB_TRANSITION_RESOURCE = "aux_job_transition"
"""Activity-log resource type for bound-triggered auxiliary-job transitions."""

FUSION_RETIREMENT_RESOURCE_TYPE = "skill_fusion_retirement"
"""Activity-log resource type of the audit row a fusion writes for the two parents it retires (RFC 0015 A5).

Its own type rather than ``skill_service.SKILL_DELETION_RESOURCE_TYPE``: ``skill_service`` imports this
module, so sharing the constant would close an import cycle. A later ticket may unify the two."""

SUPERSEDED_ERROR = "offer_superseded"
"""``invention_job.error`` of a candidate retired because a later upgrade-capable ask
replaced its legacy collection (RFC 0017 A4, R7).

The literal is persisted and exported as ``job_error``, so it is fixed here and never renamed."""

EVOLUTION_RETIREMENT_RESOURCE_TYPE = "skill_evolution_retirement"
"""Activity-log resource type of the audit row a one-parent grant writes for the parent it replaces (RFC 0017 A4).

An upgrade evolve pick (reason ``evolution_pick``) or the passive evolution (reason ``evolution``).
Its own type rather than ``skill_service.SKILL_DELETION_RESOURCE_TYPE`` for the fusion constant's
reason: ``skill_service`` imports this module, so sharing the constant would close an import cycle."""

RETRYABLE_POST_CLAIM_ERRORS = (OSError, OperationalError, InterfaceError, DisconnectionError, PoolTimeoutError)
"""Transient infrastructure failures whose row is intentionally left for redrive.

``OSError`` and the database's connectivity faults: operational, interface,
disconnection and pool-timeout errors. ``SQLAlchemyError`` itself is not here,
because it is also the base of integrity, programming and statement errors,
which a redrive would only repeat. Every other ordinary post-claim exception
is terminalized: an unknown application failure must not silently strand a row
in ``running``.
"""


def job_bound_s() -> float:
    """Wall-clock seconds one ask of an invention job may take after it acquires a model-call slot (#861).

    A job asks once, except a bravest's rite asking again after a refusal
    (#1255): the slot is given up between the two, and each is bounded separately.

    ``ISEKAI_INVENTION_JOB_BOUND_S`` when set. Otherwise derived from the model
    timeout ``T`` so that raising the timeout cannot leave a bound that cuts a
    valid retry: one round is ``MAX_ATTEMPTS`` calls of at most ``T`` each plus
    the backoff between them, ``complete_with_provenance`` may run
    ``1 + MALFORMED_RETRY_ROUNDS`` rounds (no backoff between rounds), and the
    margin goes on top. ``2 * (3 * T + 5) + 30`` at the shipped constants: 1840 s
    at ``T = 300``. It is resolved here and not in ``core/config.py`` because
    the constants live here and config cannot import this module.
    """
    explicit = settings.invention_job_bound_s
    if explicit is not None:
        return explicit
    return (1 + MALFORMED_RETRY_ROUNDS) * _retry_chain_s() + JOB_BOUND_MARGIN_S


def aux_job_bound_s() -> float:
    """Wall-clock seconds a backfill, mining or taunt job may spend after it acquires a model-call slot (#873).

    ``ISEKAI_AUX_JOB_BOUND_S`` when set. Otherwise derived from the model
    timeout ``T`` as ``job_bound_s`` is, but for one round: these jobs call
    ``complete_with_retry`` directly and have no malformed re-ask, so
    ``3 * T + 5 + 30``, 935 s at ``T = 300``.
    """
    explicit = settings.aux_job_bound_s
    if explicit is not None:
        return explicit
    return _retry_chain_s() + JOB_BOUND_MARGIN_S


def _retry_chain_s() -> float:
    """The longest one transport round can take: ``MAX_ATTEMPTS`` calls of at most ``T`` plus the backoff."""
    return MAX_ATTEMPTS * settings.oracle_model_timeout_s + sum(BACKOFF_SECONDS)


MAX_INVENTION_JOBS_IN_FLIGHT = 2
"""How many jobs may be inside a model call at once, process-wide.

A reconnect replays a whole fight in one batch, and a batch that crosses five
motifs enqueues five jobs at once. Without a cap all five reach the model
together, which for a live local model is a stampede rather than a queue. The
cap sits at the call, not at scheduling: every job still claims its row and
moves to ``running`` immediately, so a crash still leaves a redriveable trail
for each. ``core/config.py`` pins one world per oracle process at v0.1.0, so
process-global and per-world are the same cap today.

The slots are handed out by priority (#656, ``invention/model_slots.py``): a
player's level-up offer candidates go ahead of every other waiter that has
waited less than the offer window (``ORACLE_OFFER_DEADLINE_S``, default 55 s),
and ahead of non-player invention work of any age, which waits at the
non-aging ``SlotPriority.BACKGROUND`` (#860, ``_slot_priority``). There is no
third slot, because a third concurrent call slows every call on a local model.
Instead ``ORACLE_OFFER_RESERVED_SLOTS`` of these two (default 1, clamped to
one less than the cap) are held back for live offer candidates (#916): every
other model call holds at most the rest, so by default non-offer work runs one
call at a time even with no offer pending, and a live offer candidate takes
the reserved slot at once rather than waiting out a call already in flight.
It still waits for another offer's call in flight. A call is not preempted
and holds its slot across ``complete_with_provenance``'s retries, so one call
can outlast the offer window. An aged default waiter still outranks a live
offer for the unreserved slot, never for the reserved one. A non-offer
invention job deferred by the reserve logs ``invention_job_deferred``
(``_model_call_slot``).

How many non-player invention jobs may queue behind these slots at all is a
separate, pre-row bound: ``invention/admission.py`` (#860). Once a job holds a
slot, the call itself is bounded, from slot acquisition, by ``job_bound_s``
(#861); a backfill, mining or taunt call by ``aux_job_bound_s`` (#873), both
through ``bounded_call``.
"""

MIN_BALANCE_TIER = 1

SLEEP: Callable[[float], Awaitable[None]] = asyncio.sleep

_BACKGROUND_JOBS: set[asyncio.Task[None]] = set()

_MODEL_CALL_SEMAPHORES: dict[asyncio.AbstractEventLoop, PrioritySemaphore] = {}


def model_call_semaphore() -> PrioritySemaphore:
    """The shared model-call slots, rebuilt whenever the running loop changes.

    A waiter's future belongs to the loop it was created on, so a single
    module-level instance would work in the process and fail across the test
    suite's per-case loops. Only one loop is ever live at a time, so the map
    holds one entry, and an entry already present for the running loop is
    returned as it is.

    Every model call takes one of these slots, except an NPC conversation turn on its own chat backend
    (``ORACLE_CHAT_MODEL_BASE_URL``, ``conversation_service``), which is another host's capacity.
    A player's level-up offer candidate asks at ``SlotPriority.OFFER``, keyed by its job id so
    ``demote_offer_candidates`` can drop it once its offer is answered or
    retired; a non-player's invention job, an offer candidate included, asks at
    the non-aging ``SlotPriority.BACKGROUND`` (#860); every other caller takes
    the default. ``ORACLE_OFFER_RESERVED_SLOTS`` of the slots (default 1)
    are held for live offer candidates (#916), so every caller but a live
    offer shares the rest: a live offer takes a reserved slot at once, and
    waits only for another offer's call in flight. A default waiter that has
    waited the window outranks fresh offers for an unreserved slot, and an
    offer waiter that has waited it, or was demoted, drops to default and is
    restricted. A call is not preempted and holds its slot across
    ``complete_with_provenance``'s retries, so one call can outlast the offer
    window (``ORACLE_OFFER_DEADLINE_S``, default 55 s). The window and the
    reserve are read from the settings once per build, when the gate is
    constructed.
    """
    loop = asyncio.get_running_loop()
    semaphore = _MODEL_CALL_SEMAPHORES.get(loop)
    if semaphore is None:
        _MODEL_CALL_SEMAPHORES.clear()
        semaphore = PrioritySemaphore(MAX_INVENTION_JOBS_IN_FLIGHT)
        _MODEL_CALL_SEMAPHORES[loop] = semaphore
    return semaphore


def compute_prompt_hash(prompt: str) -> str:
    """The job row's hash and the recorded fixture's key are the same function, on purpose."""
    return prompt_key(prompt)


def crossing_to_json(crossing: MotifCrossing) -> dict[str, Any]:
    return asdict(crossing) | {"event_ids": list(crossing.event_ids)}


def crossing_from_json(document: dict[str, Any]) -> MotifCrossing:
    return MotifCrossing(**{**document, "event_ids": tuple(document["event_ids"])})


def default_model_client(*, request_options: dict[str, object] | None = None) -> ModelClient:
    if settings.oracle_model_mode == "live":
        return LiveModelClient.from_settings(settings, request_options=request_options)
    return RecordedModelClient(allow_by_motif_fallback=settings.oracle_demo_mode)


def balance_tiers(crossing: MotifCrossing) -> tuple[int, int]:
    """The two tiers R1 requires: where the skill was earned, and one floor deeper."""
    return (
        max(crossing.difficulty_tier, MIN_BALANCE_TIER),
        min(crossing.difficulty_tier + 1, MAX_DIFFICULTY_TIER),
    )


def harsher_verdict(first: BalanceVerdict, second: BalanceVerdict) -> BalanceVerdict:
    """Whichever of the two tiers judged the skill more severely.

    Record-keeping only: under ``enforce`` a grant already requires both
    verdicts to be accepted, so this never decides an outcome; ``record``
    persists this verdict and grants anyway. A refusal outranks an acceptance;
    between two acceptances the thinner margin to a band edge wins, and an
    exact tie goes to the second (deeper-tier) verdict.
    """
    if first.accepted != second.accepted:
        return second if first.accepted else first
    return second if _band_margin(second) <= _band_margin(first) else first


def _band_margin(verdict: BalanceVerdict) -> float:
    low, high = verdict.band
    return min(high - verdict.delta, verdict.delta - low)


async def _enqueue_and_schedule(
    session: AsyncSession,
    job: InventionJob,
    model_client: ModelClient | None = None,
    reservation: Reservation | None = None,
) -> UUID:
    """Persist ``job``, commit so the task's own session can see it, then schedule it.

    Commits before scheduling: the task opens its own session, so a job row
    that is not yet visible to it is a job that runs against nothing.

    ``reservation`` is the job's admission hold (#860). From here on this
    function owns it: the scheduled task's done-callback gives it back, and
    any exit before the hand-off gives it back here. A ``finally`` on a
    hand-off flag rather than ``except Exception``, because the commit is a
    cancellable await, a ``CancelledError`` is not an ``Exception``, and
    nothing else would ever reap a leaked hold: the cap would shrink for good.
    """
    handed_off = False
    try:
        session.add(job)
        await session.commit()
        await session.refresh(job)
        _schedule(job.id, model_client, reservation=reservation)
        handed_off = True
    finally:
        if not handed_off and reservation is not None:
            reservation.release()
    return job.id


async def _record_shed(session: AsyncSession, shed: JobShedError) -> None:
    """Write a shed job's one ``activity_log`` row and commit it on the producer's own session (#860).

    Committed here, not left to the caller, because the offer, evolution and
    persona-teaching callers never commit after a shed, and an add-only row
    would be lost with their session. Committed before ``JobShedError``
    reaches the caller, so a caller's rollback cannot remove it. The commit
    also flushes whatever the caller had pending, exactly as an admitted
    enqueue's own commit does. A failed commit propagates like one on the
    admitted path.
    """
    session.add(
        ActivityLog(
            action=ActivityAction.UPDATE,
            resource_type=admission.JOB_SHED_RESOURCE_TYPE,
            details={"actor": shed.actor, "motif_id": shed.motif_id, "reason": shed.reason.value, "limit": shed.limit},
        )
    )
    await session.commit()


async def _admit(
    session: AsyncSession, actor: str, *, kind: ModelCallKind, motif_id: str, group: str | None
) -> Reservation:
    """Reserve admission for one job, or audit the shed and re-raise ``JobShedError``.

    The check and the take are synchronous (``JobAdmission.admit``); the only
    ``await`` is the audit write in the shed branch, so a cap cannot overshoot.
    """
    try:
        reservation = admission.job_admission().admit(actor, kind=kind, motif_id=motif_id, group=group)
    except JobShedError as shed:
        await _record_shed(session, shed)
        raise
    return reservation


async def enqueue(session: AsyncSession, crossing: MotifCrossing, model_client: ModelClient | None = None) -> UUID:
    """Record the crossing as a queued job and start working it, returning the job id.

    ``model_client`` overrides the pipeline's own default for this one job. A
    level-up offer is the only caller that passes one: its candidates want the
    non-thinking inference settings, and nothing else about ``_work`` has to
    know an offer from an ordinary crossing to give them that.

    Raises ``JobShedError`` when a non-player's job is shed (#860), after its
    audit row is committed; no ``invention_job`` row is written. The fan-out
    group is the caller's ``admission.fan_out_group()``, else the offer id, else
    none. The job is built before admission, so nothing that can raise sits
    between taking the reservation and handing it to ``_enqueue_and_schedule``.
    """
    job = InventionJob(
        actor=crossing.actor,
        motif_id=crossing.motif_id,
        crossing_json=crossing_to_json(crossing),
        status=JobStatus.QUEUED,
        offer_id=crossing.offer_id,
    )
    reservation = await _admit(
        session,
        crossing.actor,
        kind=_job_kind(None, None, crossing.offer_id),
        motif_id=crossing.motif_id,
        group=admission.current_group() or crossing.offer_id,
    )
    return await _enqueue_and_schedule(session, job, model_client, reservation)


async def enqueue_evolution(session: AsyncSession, parent: GrantedSkill, fire: SkillFire) -> UUID | None:
    """Queue ``parent``'s successor after a fire crossed the evolution threshold, or ``None`` if it already evolved.

    The passive route's entry point; ``_enqueue_evolution_job`` holds the contract
    (the at-most-once ``evolved_at`` claim and the admission order). Since RFC 0017 A4 (R1) the
    grant replaces the parent: the fire's real event ids on the job's crossing are what
    ``_resolve_ancestry`` reads to retire it, in the grant's own transaction.
    """
    return await _enqueue_evolution_job(
        session, parent, actor=fire.actor, motif_id=fire.motif_id, event_ids=fire.event_ids
    )


async def enqueue_picked_evolution(session: AsyncSession, parent: GrantedSkill, *, offer_id: str) -> UUID | None:
    """Queue ``parent``'s successor because the player chose it on the level-up menu (RFC 0015 A4).

    The same claim and job as the passive route, so a skill evolves at most once
    however it was reached. No fire exists, so the crossing's evidence is the offer
    itself, ``offer:<id>`` (``domain.offer_evidence``), and the
    actor and motif are the parent row's: the passive route fires on that same pair.
    That evidence is also why this legacy pick keeps its parent (RFC 0017 A4, R4)
    where the passive route's child replaces it.
    The job's own ``offer_id`` stays unset: setting it would make the offer
    collection and ``_work`` treat the evolution as one of the menu's candidates.
    """
    return await _enqueue_evolution_job(
        session,
        parent,
        actor=parent.actor,
        motif_id=parent.motif_id,
        event_ids=offer_evidence.offer_event_ids(offer_id),
    )


async def enqueue_fusion(
    session: AsyncSession, elder: GrantedSkill, younger: GrantedSkill, *, offer_id: str
) -> UUID | None:
    """Queue the skill that fuses ``elder`` and ``younger``, because the player chose it on the menu (RFC 0015 A5).

    A sibling of ``enqueue_picked_evolution``: the same admission and hand-off, the crossing's
    evidence is the offer itself (``offer:<id>``), and the actor and motif are the elder's, whose
    trigger the child inherits. The job carries ``parent_skill_id=elder`` and
    ``second_parent_skill_id=younger`` and no ``offer_id``, so it is never held as a candidate.

    The claim is the row locks, not ``evolved_at``: both ``skills`` rows are locked sorted by id
    (``_lock_parents``, refreshed, because the pick's vet loaded them into the link's connection-lived
    session), and the crossing and motif are read only from the locked rows. ``None`` when either is
    gone or an unfinished job names either, or the admission sheds; the reservation is given back.
    Neither parent is stamped or changed: a failed fusion leaves both held.

    The crossing's ``difficulty_tier`` is the fusion basis's tier (``skills.budget.fusion_basis``),
    so the job is budgeted against the larger parent, never more.
    """
    try:
        reservation = await _admit(
            session,
            elder.actor,
            kind=_job_kind(elder.id, None, None),
            motif_id=elder.motif_id,
            group=admission.current_group(),
        )
    except JobShedError:
        return None

    try:
        locked = {row.id: row for row in await _lock_parents(session, [elder.id, younger.id])}
        locked_elder, locked_younger = locked.get(elder.id), locked.get(younger.id)
        if (
            locked_elder is None
            or locked_younger is None
            or await _unfinished_job_names(session, [elder.id, younger.id])
        ):
            reservation.release()
            return None
        basis_tier, _ = _fusion_basis_of(locked_elder, locked_younger)
        job = InventionJob(
            actor=locked_elder.actor,
            motif_id=locked_elder.motif_id,
            crossing_json=crossing_to_json(
                dataclasses.replace(
                    crossing_from_json(locked_elder.crossing_json),
                    actor=locked_elder.actor,
                    motif_id=locked_elder.motif_id,
                    event_ids=offer_evidence.offer_event_ids(offer_id),
                    difficulty_tier=basis_tier,
                )
            ),
            status=JobStatus.QUEUED,
            parent_skill_id=locked_elder.id,
            second_parent_skill_id=locked_younger.id,
        )
    except BaseException:
        reservation.release()
        raise
    return await _enqueue_and_schedule(session, job, reservation=reservation)


async def enqueue_upgrade_candidate(
    session: AsyncSession,
    actor: str,
    parent_ids: Sequence[str],
    *,
    offer_id: str,
    model_client: ModelClient | None = None,
) -> UUID | None:
    """Queue one upgrade candidate for ``offer_id``: an evolve of one parent or a fusion of two (RFC 0017 A4).

    An ordinary offer job with ``parent_skill_id`` (the elder, or the single parent),
    ``second_parent_skill_id`` (the younger, or ``None``) and ``offer_id`` set, so ``_work`` builds the
    evolve or fusion prompt, judges it and holds the child ``offered`` without granting it. Nothing
    about the parents changes: no ``evolved_at`` stamp, no delete, no claim beyond the row locks held
    to this call's commit. An unpicked candidate therefore leaves both parents as they were; the pick
    retires them (``grant_offer_candidate``).

    ``actor`` is the offer's actor and the only reference identity: a parent row naming another actor
    is refused, and the job and its crossing carry ``actor``. The parents are locked sorted by id
    (``_lock_parents``). Refused, with ``None`` and one INFO ``offer_upgrade_skipped``, when a row is
    missing, is another actor's, or (one parent) has ``evolved_at`` set (``parent_unavailable``), or an
    unfinished job from another offer, or with no ``offer_id``, names a parent (``parent_busy``). Every
    refusal commits before it returns, writing nothing, so no ``skills`` row lock outlives the call
    (``db/LOCK_ORDER.md``); a commit, not a rollback, because sessions are ``expire_on_commit=False``
    and a rollback would expire the caller's rows. Admission runs after the checks, keyed on the
    locked elder's motif; a shed returns ``None`` (its ``activity_log`` row is the trace).
    """
    ordered = list(parent_ids)
    locked = {row.id: row for row in await _lock_parents(session, ordered)}
    parents = [locked[skill_id] for skill_id in ordered if skill_id in locked and locked[skill_id].actor == actor]
    reason: str | None = None
    if len(parents) != len(ordered) or (len(parents) == 1 and parents[0].evolved_at is not None):
        reason = "parent_unavailable"
    elif await _unfinished_job_names(session, ordered, except_offer=offer_id):
        reason = "parent_busy"
    if reason is not None:
        LOGGER.info(
            "offer_upgrade_skipped",
            extra={
                **get_logging_context(),
                "actor": actor,
                "offer_id": offer_id,
                "parent_ids": ordered,
                "reason": reason,
            },
        )
        await session.commit()
        return None
    job = _upgrade_job(actor, parents, offer_id)
    try:
        reservation = await _admit(
            session,
            actor,
            kind=_job_kind(job.parent_skill_id, None, offer_id),
            motif_id=job.motif_id,
            group=admission.current_group() or offer_id,
        )
    except JobShedError:
        return None
    return await _enqueue_and_schedule(session, job, model_client, reservation)


def _upgrade_job(actor: str, parents: Sequence[GrantedSkill], offer_id: str) -> InventionJob:
    """The upgrade candidate's job row: the elder's crossing, tier and motif, the offer's evidence and id."""
    elder = parents[0]
    tier = _row_tier(elder) if len(parents) == 1 else _fusion_basis_of(elder, parents[1])[0]
    return InventionJob(
        actor=actor,
        motif_id=elder.motif_id,
        crossing_json=crossing_to_json(
            dataclasses.replace(
                crossing_from_json(elder.crossing_json),
                actor=actor,
                motif_id=elder.motif_id,
                event_ids=offer_evidence.offer_event_ids(offer_id),
                difficulty_tier=tier,
                offer_id=offer_id,
            )
        ),
        status=JobStatus.QUEUED,
        parent_skill_id=elder.id,
        second_parent_skill_id=parents[1].id if len(parents) > 1 else None,
        offer_id=offer_id,
    )


async def _unfinished_job_names(
    session: AsyncSession, skill_ids: Sequence[str], *, fusion_only: bool = False, except_offer: str | None = None
) -> bool:
    """Whether an unfinished invention job names any of ``skill_ids`` as its parent or its second parent.

    A plain column select, so a job's status flip is never hidden by a cached row. ``fusion_only``
    counts only a job that is a fusion (``second_parent_skill_id`` set): an unfinished single-parent
    evolve is already refused by ``evolved_at``. ``except_offer`` leaves out that offer's own jobs,
    so two upgrade candidates of one offer naming one parent do not block each other (RFC 0017 A4);
    a job with no ``offer_id`` (a passive evolution or a legacy fusion) still counts, which is why
    the clause has an explicit ``IS NULL`` arm: ``offer_id != x`` alone drops NULL rows in SQL.
    """
    statement = select(col(InventionJob.id)).where(
        col(InventionJob.status).in_(sorted(UNFINISHED_STATUSES)),
        or_(
            col(InventionJob.parent_skill_id).in_(list(skill_ids)),
            col(InventionJob.second_parent_skill_id).in_(list(skill_ids)),
        ),
    )
    if fusion_only:
        statement = statement.where(col(InventionJob.second_parent_skill_id).is_not(None))
    if except_offer is not None:
        statement = statement.where(
            or_(col(InventionJob.offer_id).is_(None), col(InventionJob.offer_id) != except_offer)
        )
    return (await session.execute(statement.limit(1))).first() is not None


async def _enqueue_evolution_job(
    session: AsyncSession, parent: GrantedSkill, *, actor: str, motif_id: str, event_ids: tuple[str, ...]
) -> UUID | None:
    """Queue ``parent``'s successor, returning the job id -- or ``None`` if it already evolved.

    The at-most-once gate is ``skills.evolved_at``, and it is stamped here, in
    the same transaction as the job row, rather than when the child is granted.
    Stamping on grant would leave the door open for the whole length of a model
    call: a second fire crossing the threshold mid-flight would find
    ``evolved_at`` still null and queue a duplicate. The cost is that a
    rejected evolution does not re-open the door, which is the safer of the
    two failures.

    Nothing about the parent changes here beyond the stamp. Whether the grant
    retires it is decided downstream from the crossing's evidence
    (``_resolve_ancestry``): the passive route's child replaces its parent
    (RFC 0017 A4, R1), a legacy bare ``evolve_id`` pick's child keeps it (R4).

    A refusal commits before it returns (it wrote nothing), so the parent's row
    lock never outlives the call: since RFC 0017 A4 the passive grant locks that
    row to retire it, and a caller that kept the lock while waiting on the job
    would never see it finish (``db/LOCK_ORDER.md``).

    A non-player's evolution is admitted (#860) *before* the stamp, so a shed
    returns ``None`` with ``evolved_at`` still null and the evolution is
    queued again on later credit. From the admit to the hand-off, every exit
    -- a lost claim, a raise, a cancellation -- gives the reservation back.
    """
    try:
        reservation = await _admit(
            session,
            actor,
            kind=_job_kind(parent.id, None, None),
            motif_id=motif_id,
            group=admission.current_group(),
        )
    except JobShedError:
        return None

    try:
        # A parent mid-fusion is refused, with ``evolved_at`` left unstamped: the fusion deletes it
        # on success, and a failed one must not have changed it. The row lock comes first, so the
        # check cannot interleave with a fusion being enqueued (RFC 0015 A5).
        await session.execute(select(col(GrantedSkill.id)).where(col(GrantedSkill.id) == parent.id).with_for_update())
        if await _unfinished_job_names(session, [parent.id], fusion_only=True):
            reservation.release()
            await session.commit()
            return None
        claimed = await session.execute(
            update(GrantedSkill)
            .where(col(GrantedSkill.id) == parent.id, col(GrantedSkill.evolved_at).is_(None))
            .values(evolved_at=func.now())
        )
        if claimed.rowcount != 1:
            reservation.release()
            await session.commit()
            return None

        parent_crossing = crossing_from_json(parent.crossing_json)
        job = InventionJob(
            actor=actor,
            motif_id=motif_id,
            # The evidence carries no threshold score or tier -- it is a match or a
            # pick, not a crossing. The successor inherits the difficulty it was
            # earned at, which is the tier stored on the parent's own crossing.
            crossing_json=crossing_to_json(
                dataclasses.replace(parent_crossing, actor=actor, motif_id=motif_id, event_ids=event_ids)
            ),
            status=JobStatus.QUEUED,
            parent_skill_id=parent.id,
        )
    except BaseException:
        reservation.release()
        raise
    return await _enqueue_and_schedule(session, job, reservation=reservation)


DOCUMENT_MOTIF_SCORE = 1.0
"""The crossing score recorded for a motif a floor document named rather than one a tracker crossed.

Nothing crossed it, so there is no tracked score to copy. ``score`` rides the
crossing into the prompt and the job row only as a record of how the motif was
reached; the balance check reads the tier, not this.
"""


@dataclasses.dataclass(frozen=True)
class Teaching:
    """Everything one teaching hands ``enqueue_taught``: who learned, from whom, and on what evidence.

    The pieces of the teaching rather than a whole ``Event``: a bravest's death
    is a teaching too (RFC 0008 A3), and a death frame carries no ``Event`` to
    hand over -- so its ids and its tier are supplied, not read off one.
    """

    actor: str
    event_ids: tuple[str, ...]
    telegraph_tier: int
    break_state: str
    teacher_persona_id: str
    """The ``taught_by`` the skill will carry: a persona id, a bravest's event id, or ``chorus:<name>``."""
    teacher_text: str | None
    motif_id: str | None = None
    """A motif the floor document already names (D-BRAVEST); ``None`` means look one up among crossings."""
    offer_id: str | None = None
    """The bank marker a bravest's rite is held under (RFC 0017 A5, ``rite_bank_service.bank_offer_id``).

    Set only for a recipient that can ask for an offer: ``_work`` then holds the job at ``offered``, as
    it holds any job with an ``offer_id``, and the actor's next offer carries it. ``None`` grants on the
    spot, as every persona's teaching and the boss's rite still do.
    """
    claim_key: str | None = None
    """The once-per-body ledger key a bravest's rite was earned under (``RITE_CLAIM_KEY``); ``None`` for a persona's.

    Copied onto the job, which gives it back if it ends with no rite (#1255).
    """


async def enqueue_taught(session: AsyncSession, teaching: Teaching) -> UUID | None:
    """Queue the skill a teacher just taught ``teaching.actor``, or ``None`` if nobody has a motif to teach from.

    D-MOTIF names exactly two legitimate sources for a motif id: a shipped
    document, or one mined through the same grammar. A code-literal sentinel
    ("npc_taught_yield") is neither, so without ``motif_id`` the crossing this
    job records is built over a motif somebody has genuinely already crossed --
    the teacher's own highest-scoring one, and failing that the breaking
    player's, which is the thing they just did that broke the NPC.

    ``motif_id`` is the other source: floor five's bravest carries the motif
    its rite is invented from on its own floor document (D-BRAVEST, RFC 0008
    A3), so a bravest's teaching -- talked down or killed -- names that one and
    skips both tracker lookups.

    When neither side has crossed anything and no document named a motif there
    is no honest motif to name, so nothing is enqueued. Skipping is the right
    failure: a taught skill with an invented provenance is worse than no taught
    skill, because nothing downstream could tell it was invented.

    A non-player learner's job is admitted (#860) once the job is built, and a
    shed returns ``None`` too, after its audit row is committed on ``session``.

    ``teaching.offer_id`` (RFC 0017 A5) is copied onto the job: a bravest's rite for a player is
    banked under its marker and stops at ``offered`` instead of being granted. The prompt, the
    capture hash and ``taught_by`` are unchanged (``_job_kind`` still reads it as a teaching).
    """
    if teaching.motif_id is not None:
        picked: tuple[str, float] | None = (teaching.motif_id, DOCUMENT_MOTIF_SCORE)
    else:
        teacher_actor = social.actor_from_persona_id(teaching.teacher_persona_id)
        picked = await motif_tracker_service.highest_crossed(session, teacher_actor)
        if picked is None:
            picked = await motif_tracker_service.highest_crossed(session, teaching.actor)
    if picked is None:
        LOGGER.info(
            "teaching_skipped_no_motif",
            extra={
                **get_logging_context(),
                "actor": teaching.actor,
                "teacher": teaching.teacher_persona_id,
                "break_state": teaching.break_state,
            },
        )
        return None

    motif_id, score = picked
    crossing = MotifCrossing(
        actor=teaching.actor,
        motif_id=motif_id,
        score=score,
        difficulty_tier=max(MIN_BALANCE_TIER, min(teaching.telegraph_tier, MAX_DIFFICULTY_TIER)),
        event_ids=teaching.event_ids,
    )
    job = InventionJob(
        actor=teaching.actor,
        motif_id=motif_id,
        crossing_json=crossing_to_json(crossing),
        status=JobStatus.QUEUED,
        teacher_persona_id=teaching.teacher_persona_id,
        teacher_text=teaching.teacher_text,
        offer_id=teaching.offer_id,
        response_json=None if teaching.claim_key is None else {RITE_CLAIM_KEY: teaching.claim_key},
    )
    try:
        reservation = await _admit(
            session,
            teaching.actor,
            kind=_job_kind(None, teaching.teacher_persona_id, None),
            motif_id=motif_id,
            group=admission.current_group(),
        )
    except JobShedError:
        return None
    return await _enqueue_and_schedule(session, job, reservation=reservation)


async def redrive_unfinished(session: AsyncSession, model_client: ModelClient | None = None) -> int:
    """Restart every job a previous process left queued or running, returning how many.

    Called from the lifespan. A job stuck in ``running`` is the whole reason
    the table exists: the process that owned it died between the model
    answering and the skill landing, and nothing else remembers the call.

    Resets every matched row to ``queued`` before scheduling it: ``_work``'s
    claim only ever accepts a ``queued`` row, so a job already picked up by a
    still-live task (this row genuinely ``running``, not orphaned) is simply
    reclaimed as queued and then re-raced for -- ``_work``'s ``FOR UPDATE``
    claim is what decides which of the resulting tasks, if more than one,
    gets to run the pipeline. Scheduling a duplicate task for a genuinely
    orphaned row (no live task left) is harmless by construction: nothing else
    is racing it. A row that is still genuinely running is a real race, and it
    is *not* this reset that makes it safe -- resetting the status is exactly
    what lets the second task in. What makes it safe is that ``_terminate``
    and ``_grant`` write their terminal status as a compare-and-swap
    (``WHERE status = 'running'``), so whichever of the two tasks commits its
    terminal write first wins the row, and the loser's write affects zero rows
    instead of granting a second, un-traceable skill.

    Every redriven non-player row is adopted into the admission depth (#860):
    counted, never shed, so a rebooting process may start above its caps until
    those rows drain. It writes no shed audit row.
    """
    result = await session.execute(
        update(InventionJob)
        .where(col(InventionJob.status).in_(sorted(UNFINISHED_STATUSES)))
        .values(status=JobStatus.QUEUED)
        .returning(InventionJob.id, InventionJob.actor)
    )
    rows: list[tuple[UUID, str]] = [(row.id, row.actor) for row in result.all()]
    await session.commit()
    gate = admission.job_admission()
    for job_id, actor in rows:
        _schedule(job_id, model_client, reservation=gate.adopt(actor))
    return len(rows)


async def drain_jobs() -> None:
    """Wait for every scheduled job to finish. For shutdown, and for tests that assert on one."""
    await job_runner.drain_tasks(_BACKGROUND_JOBS)


def _schedule(job_id: UUID, model_client: ModelClient | None = None, reservation: Reservation | None = None) -> None:
    """Start the job's task; its admission ``reservation``, if any, is given back when the task ends (#860)."""
    task = asyncio.create_task(run_job(job_id, model_client))
    _BACKGROUND_JOBS.add(task)
    task.add_done_callback(_BACKGROUND_JOBS.discard)
    if reservation is not None:
        task.add_done_callback(reservation.release)


async def run_job(job_id: UUID, model_client: ModelClient | None = None) -> None:
    """Drive one job to a terminal status, in a session of its own.

    Swallows its own failures the way ``credit_service._generate_floors_below``
    does: this runs detached from whatever produced the crossing, so an
    exception here has no caller left to inform.

    One failure is not a crash: a crossing naming a motif the prompt build
    cannot resolve (``UnknownMotifError``: a stale mined row, or none) ends the
    job ``failed`` through ``_fail_unknown_motif`` (#726). Through the crash
    handler alone the row stayed ``running``, and every boot's
    ``redrive_unfinished`` re-ran it into the same refusal. Anything that
    helper raises still lands in the crash handler below.

    The crash handler ends the row ``failed`` for ordinary application errors
    (``_fail_crashed_job``, #861), with an activity audit. Retryable infrastructure failures leave
    ``running`` for the next boot's redrive.
    A cancelled task (the shutdown drain's abandonment) writes nothing and
    re-raises: its row stays ``running`` for the next boot's redrive.
    """
    claim: dict[str, str] = {}
    async with db_session.async_session_maker() as session:
        try:
            try:
                await _work(session, job_id, model_client, claim)
            except UnknownMotifError as exc:
                await _fail_unknown_motif(session, job_id, exc, claim_token=claim.get("token"))
            except FusionParentGoneError as exc:
                await _fail_fusion_parent_gone(session, job_id, exc, claim_token=claim.get("token"))
        except Exception as exc:
            LOGGER.exception("invention_job_crashed", extra={**get_logging_context(), "job_id": str(job_id)})
            with contextlib.suppress(Exception):
                await session.rollback()
            await _fail_crashed_job(session, job_id, exc, claim_token=claim.get("token"))
        finally:
            # Every exit, a failed claim commit included. A task that bailed at
            # the claim never owned the job, so this ignores it.
            offer_progress.progress.finish(job_id)


async def _fail_unknown_motif(
    session: AsyncSession, job_id: UUID, exc: UnknownMotifError, *, claim_token: str | None = None
) -> None:
    """End a job the prompt build refused for its motif ``failed``, then retire the motif's stale row.

    ``_work`` has already committed the claim (``running``) and raised before
    any model call, so ``attempts`` is 0 and there is no prompt hash. The
    rollback is hygiene: the refusal was raised in Python, so the transaction
    is open, not aborted. ``actor`` is re-read off the row because ``_work``
    held it only as a local; a row gone since reads as ``""``, and the
    compare-and-swap below then affects nothing and logs the lost claim.

    ``failed`` is written first, and the retire second in a transaction of its
    own (``_release_refused_motif``), so a retire that raises cannot leave the
    job redrivable. A raise from the terminal write itself is left to
    ``run_job``'s crash handler, as for every other terminal write.
    """
    await session.rollback()
    actor = (await session.execute(select(InventionJob.actor).where(col(InventionJob.id) == job_id))).scalar()
    context = _job_context(job_id, actor or "", exc.motif_id, 0)
    claimed = await _terminate(
        session,
        _JudgedJob(
            job_id=job_id,
            attempts=0,
            claim_token=claim_token,
            audit=_transition_audit(
                job_id,
                actor=actor or "",
                next_status=JobStatus.FAILED,
                reason=str(exc),
                exception_class=type(exc).__name__,
            ),
        ),
        JobStatus.FAILED,
        error=str(exc),
    )
    if claimed:
        LOGGER.info("invention_job_failed", extra=context | {"error": str(exc)})
    else:
        LOGGER.warning("invention_job_claim_lost", extra=context)
    await _release_refused_motif(session, exc.motif_id, context)


async def _fail_fusion_parent_gone(
    session: AsyncSession, job_id: UUID, exc: FusionParentGoneError, *, claim_token: str | None = None
) -> None:
    """End a fusion job whose parent is gone ``failed``, with its transition audit; it is never retried.

    Modeled on ``_fail_unknown_motif`` without the motif retire. Raised from ``_resolve_ancestry``
    (a parent missing at start, so ``attempts`` is 0 and nothing was asked) or from ``_grant`` (a
    parent deleted mid-call, after the model answered: the grant is rolled back and ``attempts``
    still reads 0, a minor audit gap, since the ``model_call`` row records the attempt). ``actor``
    and ``motif_id`` are re-read off the row; one gone reads as empty and the compare-and-swap then
    affects nothing, which is logged as a lost claim.
    """
    await session.rollback()
    row = (
        await session.execute(
            select(col(InventionJob.actor), col(InventionJob.motif_id)).where(col(InventionJob.id) == job_id)
        )
    ).one_or_none()
    actor, motif_id = ("", "") if row is None else (row[0], row[1])
    context = _job_context(job_id, actor, motif_id, 0)
    claimed = await _terminate(
        session,
        _JudgedJob(
            job_id=job_id,
            attempts=0,
            claim_token=claim_token,
            audit=_transition_audit(
                job_id,
                actor=actor,
                next_status=JobStatus.FAILED,
                reason=str(exc),
                exception_class=type(exc).__name__,
            ),
        ),
        JobStatus.FAILED,
        error=str(exc),
    )
    if claimed:
        LOGGER.info("invention_job_failed", extra=context | {"error": str(exc)})
    else:
        LOGGER.warning("invention_job_claim_lost", extra=context)


async def _fail_crashed_job(session: AsyncSession, job_id: UUID, exc: Exception, *, claim_token: str | None) -> None:
    """End an ordinary post-claim failure ``failed``, best-effort (#861).

    Only known transient infrastructure failures are left ``running`` for
    ``redrive_unfinished``. Unknown application failures fail closed. The
    terminal transition and its append-only activity audit are committed as
    one transaction. ``_terminate`` is a compare-and-swap, so this is a no-op
    when the row is already terminal or a redrive reclaimed it.
    ``CancelledError`` is not an ``Exception``, so a cancelled task never
    reaches here.
    """
    if claim_token is None or isinstance(exc, RETRYABLE_POST_CLAIM_ERRORS):
        if claim_token is not None:
            LOGGER.warning(
                "invention_job_retryable",
                extra={
                    **get_logging_context(),
                    "job_id": str(job_id),
                    "exception_class": type(exc).__name__,
                    "known_retryable": True,
                },
            )
        return
    reason = f"invention job crashed after its claim ({type(exc).__name__}); see invention_job_crashed"
    try:
        actor = (
            await session.execute(select(InventionJob.actor).where(col(InventionJob.id) == job_id))
        ).scalar_one_or_none()
        if actor is None:
            return
        claimed = await _terminate(
            session,
            _JudgedJob(
                job_id=job_id,
                attempts=0,
                claim_token=claim_token,
                audit=_transition_audit(
                    job_id,
                    actor=actor,
                    next_status=JobStatus.FAILED,
                    reason=reason,
                    exception_class=type(exc).__name__,
                ),
            ),
            JobStatus.FAILED,
            error=reason,
        )
    except Exception:
        LOGGER.exception("invention_job_crash_unrecorded", extra={**get_logging_context(), "job_id": str(job_id)})
        with contextlib.suppress(Exception):
            await session.rollback()
        return
    if claimed:
        LOGGER.info("invention_job_failed", extra={**get_logging_context(), "job_id": str(job_id), "error": reason})


def _transition_audit(
    job_id: UUID,
    *,
    actor: str,
    next_status: JobStatus,
    reason: str,
    exception_class: str | None = None,
) -> ActivityLog:
    """Build the append-only audit row committed with its status transition.

    Terminal transitions are only valid from ``running``; derive that prior
    status here so callers cannot supply an inconsistent audit pair.
    """
    prior_status = JobStatus.RUNNING
    details: dict[str, Any] = {
        "job_id": str(job_id),
        "actor": actor,
        "prior_status": prior_status.value,
        "next_status": next_status.value,
        "timestamp": datetime.now(UTC).isoformat(),
        "reason": reason,
    }
    if exception_class is not None:
        details["exception_class"] = exception_class
    return ActivityLog(
        id=uuid4(),
        action=ActivityAction.UPDATE,
        resource_type=INVENTION_JOB_TRANSITION_RESOURCE,
        resource_id=job_id,
        details=details,
    )


async def _release_refused_motif(session: AsyncSession, motif_id: str, context: dict[str, Any]) -> None:
    """Retire ``motif_id``'s stale row, if it has one, so the miner may use the id again; best-effort.

    Runs whether or not this task kept its claim: the row not compiling is a
    fact about the row, not about who owns the job. An id with no row, or a
    row that still compiles, is a no-op. A failure is logged and swallowed,
    because the job is already terminal and the stale row stays skipped on
    every read; the next job blocked on the id retires it.
    """
    try:
        await retire_uncompilable_mined_motifs(session, [motif_id], context)
        await session.commit()
    except Exception:
        LOGGER.exception("mined_motif_retire_failed", extra=context)
        with contextlib.suppress(Exception):
            await session.rollback()


def _job_kind(parent_skill_id: str | None, teacher_persona_id: str | None, offer_id: str | None) -> ModelCallKind:
    """Which of the four pipelines sharing this table produced a job.

    Derived from the three columns rather than read off a stored kind, the same
    way ``InventionJobBase.parent_skill_id``'s own docstring says the job's kind
    is derived: a second source could disagree with the columns, and nothing
    would say which was lying. Evolution wins a job that is more than one,
    because the lineage is the stronger claim about where the skill came from
    -- a taught evolution is still an evolution of something -- and a teacher
    outranks an offer for the same reason: the offer says only *when* the
    oracle was asked, where the teacher says who the answer came from.
    """
    if parent_skill_id is not None:
        return ModelCallKind.EVOLUTION
    if teacher_persona_id is not None:
        return ModelCallKind.TEACHING
    if offer_id is not None:
        return ModelCallKind.OFFER
    return ModelCallKind.INVENTION


def _slot_priority(actor: str, offer_id: str | None) -> SlotPriority:
    """Which class a job waits for its model-call slot in (#860).

    The actor decides first: a non-player's job, an offer candidate included,
    waits at ``BACKGROUND``, which never ages into rank 0, so it can never
    queue ahead of a player's live offer however long it has waited. A
    player's offer candidate is ``OFFER``; a player's ordinary job is
    ``DEFAULT``.
    """
    if not social.is_player_actor(actor):
        return SlotPriority.BACKGROUND
    return SlotPriority.OFFER if offer_id is not None else SlotPriority.DEFAULT


@contextlib.asynccontextmanager
async def _model_call_slot(
    job_id: UUID, actor: str, motif_id: str, offer_id: str | None, kind: ModelCallKind
) -> AsyncIterator[None]:
    """The shared slot ``_work`` holds for its model call, at ``_slot_priority``; only an ``OFFER`` waiter is keyed.

    A non-offer job that asks while the restricted cap is full is deferred by
    the offer reserve (#916), and logs ``invention_job_deferred`` at INFO once,
    at ask time, whether or not a slot is free: a free slot then idles for an
    offer. Nothing is lost, so there is no ``activity_log`` row. A job that
    asks while restricted room exists is not logged, even if it is admitted
    late.
    """
    priority = _slot_priority(actor, offer_id)
    semaphore = model_call_semaphore()
    if semaphore.blocked_by_reserve(priority):
        LOGGER.info(
            INVENTION_JOB_DEFERRED_EVENT,
            extra={
                **get_logging_context(),
                "job_id": str(job_id),
                "actor": actor,
                "motif_id": motif_id,
                "kind": kind.value,
                "reason": INVENTION_JOB_DEFERRED_REASON,
                "reserved": semaphore.reserved_for_offers,
                "held": semaphore.restricted_held,
            },
        )
    async with semaphore.slot(priority, key=job_id if priority is SlotPriority.OFFER else None):
        yield


@dataclasses.dataclass(frozen=True)
class _ClaimedJob:
    """The claimed row's columns as this task read them, so nothing after the claim reads the ORM object."""

    id: UUID
    actor: str
    motif_id: str
    crossing: MotifCrossing
    claim_token: str
    parent_skill_id: str | None
    second_parent_skill_id: str | None
    teacher_persona_id: str | None
    teacher_text: str | None
    offer_id: str | None
    rite_claim: str | None
    """``RITE_CLAIM_KEY``'s value: set only for a bravest's rite."""
    first_refusal: str | None
    """``FIRST_REFUSAL_KEY``'s value: set when an earlier claim of this row already spent the first ask."""


@dataclasses.dataclass(frozen=True)
class _Answer:
    """What one ask came to: the model's reply and how it was judged, or the error that left it unanswered."""

    raw: str | None
    attempts: int
    error: Exception | None
    prompt_hash: str
    refusal: str | None = None
    """Why the reply before this one was refused, when this was a rite's second ask."""
    outcome: _Outcome | None = None
    """``None`` exactly when ``raw`` is: an unanswered ask has nothing to judge."""


async def _work(session: AsyncSession, job_id: UUID, model_client: ModelClient | None, claim: dict[str, str]) -> None:
    """Claim one job and drive it to a terminal status.

    The claim only ever accepts a ``queued`` row: ``queued -> running`` is a
    real transition, so of two tasks racing the ``FOR UPDATE`` lock on the
    same row, the second to acquire it always re-reads ``running`` and bails
    here. Accepting ``running`` too (as if it might still be unclaimed) is
    exactly the gap that let two tasks both run the pipeline and both grant.

    Everything from here on works off the ``_ClaimedJob`` snapshot, not the ORM object:
    the row's claim can be reset out from under this task by a redrive that
    lands while it is genuinely still working (a rolling restart is the
    realistic trigger), so re-reading ``row`` after the claim commit would
    silently pick up someone else's state. ``_terminate``/``_grant`` are the
    only writes left, and both are a compare-and-swap on ``status='running'``
    -- if this task's claim was stolen, that update affects zero rows and
    nothing is written. The claim token is kept in the transient
    ``response_json`` marker so a crash handler from an old task cannot fail a
    newer redriven claim.

    The prompt-hash commit below (in ``_stamp_prompt``) also ends this task's
    transaction *before* the model-call retry loop, rather than after: holding a checked-out DB
    connection for the several minutes a live model retry can take is how a
    burst of jobs (a redrive after a crash, say) exhausts the pool.

    A player's level-up offer candidate waits for its slot at offer priority
    (#656; a non-player's waits at background, #860), and it is ``running``
    while it waits: the claim above lands first. So a choice
    or a collection cap can retire it before it ever reaches the model, and
    only the re-check inside the slot stops that call. A candidate re-run by a
    redrive enqueues a fresh waiter here, so a stale one is offer rank for one
    more window and then lapses to default; if its row was retired meanwhile,
    the same re-check skips the call.

    A crossing whose motif the prompt build cannot resolve raises
    ``UnknownMotifError`` out of here, after the claim and before any model
    call; ``run_job`` ends that job ``failed`` (#726).

    A bravest's rite whose first reply the validator or the balance gate refused
    is asked for once more (``_ask_model``, #1255).

    Each ask is bounded by ``job_bound_s`` after the job holds its slot
    and passes the retirement re-check (``bounded_call``, #861); time queued
    for a slot, with the row already ``running``, is not counted. The attempt
    the bound cuts writes one ``timeout`` ``model_call`` row
    (``RecordingModelClient.record_cancelled``, #873).
    """
    row: InventionJob | None = await session.get(InventionJob, job_id, with_for_update=True)
    if row is None or row.status != JobStatus.QUEUED:
        return

    # Before the claim, with no await since the guard above: no reader can see
    # this row ``running`` before its marker exists (#687).
    job = _claim_job(row, claim)
    await session.commit()

    ancestry = await _resolve_ancestry(session, job.parent_skill_id, job.second_parent_skill_id, job.crossing)
    answer = await _ask_model(session, job, ancestry, model_client)
    if answer is None:
        return
    context = _job_context(job.id, job.actor, job.motif_id, answer.attempts)
    outcome = answer.outcome
    if outcome is None:
        await _end_unanswered(session, job, answer, context)
        return

    skill_document = None if outcome.skill is None else outcome.skill.model_dump(mode="json", by_alias=True)
    judged = _JudgedJob(
        job_id=job.id,
        attempts=answer.attempts,
        # ``document`` is the model's raw answer; ``skill`` is the validated,
        # budget-scaled one. An offer's grant happens later, from the row alone,
        # and only the second of those is the thing that would be granted.
        response_json={"raw": answer.raw, "document": outcome.document, "skill": skill_document}
        | ({} if answer.refusal is None else {FIRST_REFUSAL_KEY: answer.refusal}),
        balance_code=outcome.balance_code,
        balance_delta=outcome.balance_delta,
        skill_id=None if outcome.skill is None else outcome.skill.id,
        prompt_hash=answer.prompt_hash,
        claim_token=job.claim_token,
        retires=ancestry.retires,
    )

    if outcome.skill is None:
        claimed = await _terminate(session, judged, JobStatus.REJECTED, error=outcome.message)
        if claimed:
            LOGGER.info("invention_job_rejected", extra=context | {"reason": outcome.message})
        else:
            LOGGER.warning("invention_job_claim_lost", extra=context)
        return

    if job.offer_id is not None:
        if await _hold_as_candidate(session, judged, context, offer_id=job.offer_id, skill_id=outcome.skill.id):
            _log_balance_gate_recorded(context, outcome)
        return

    granted = await _grant(session, judged, job.crossing, outcome.skill)
    if granted:
        LOGGER.info(
            "skill_granted",
            extra=context
            | {"skill_id": outcome.skill.id, "skill_name": outcome.skill.name, "power_total": outcome.power_total},
        )
        _log_balance_gate_recorded(context, outcome)
    else:
        LOGGER.warning("invention_job_claim_lost", extra=context)


def _claim_job(row: InventionJob, claim: dict[str, str]) -> _ClaimedJob:
    """Mark ``row`` claimed and snapshot the columns the rest of ``_work`` needs."""
    carried = row.response_json or {}
    return _ClaimedJob(
        id=row.id,
        actor=row.actor,
        motif_id=row.motif_id,
        crossing=crossing_from_json(row.crossing_json),
        claim_token=_mark_claim(row, claim),
        parent_skill_id=row.parent_skill_id,
        second_parent_skill_id=row.second_parent_skill_id,
        teacher_persona_id=row.teacher_persona_id,
        teacher_text=row.teacher_text,
        offer_id=row.offer_id,
        rite_claim=carried.get(RITE_CLAIM_KEY),
        first_refusal=carried.get(FIRST_REFUSAL_KEY),
    )


async def _ask_model(
    session: AsyncSession, job: _ClaimedJob, ancestry: _Ancestry, model_client: ModelClient | None
) -> _Answer | None:
    """The job's ask, and for a bravest's rite the one further ask a refusal earns (#1255, D-BRAVEST).

    Only a reply the validator or the balance gate refused qualifies
    (``_Outcome.retry_reason``); one that was lost, rejected by the client or
    unparseable does not. The reason is stored on the row before the second
    call, so a redrive repeats only the ask it interrupted, and a task that lost
    its claim makes no second call. The second answer is final: it is judged by
    the same gate and never asked about again. ``attempts`` counts both asks.
    ``None`` when there is nothing left for ``_work`` to write.
    """
    refusal, spent = job.first_refusal, 0
    if refusal is None:
        first = await _ask_once(session, job, ancestry, model_client, None)
        if first is None or first.outcome is None or job.rite_claim is None:
            return first
        refusal, spent = first.outcome.retry_reason, first.attempts
        if refusal is None:
            return first
        context = _job_context(job.id, job.actor, job.motif_id, spent)
        if not await _hold_first_refusal(session, job, refusal):
            LOGGER.warning("invention_job_claim_lost", extra=context)
            return None
        LOGGER.info("invention_rite_reasked", extra=context | {"reason": refusal})
    second = await _ask_once(session, job, ancestry, model_client, refusal)
    return None if second is None else dataclasses.replace(second, attempts=spent + second.attempts)


async def _hold_first_refusal(session: AsyncSession, job: _ClaimedJob, reason: str) -> bool:
    """Store why the first reply was refused, if this task still owns the claim. Returns whether it does."""
    result = await session.execute(
        update(InventionJob)
        .where(
            col(InventionJob.id) == job.id,
            col(InventionJob.status) == JobStatus.RUNNING,
            _claim_is(job.claim_token),
        )
        .values(
            response_json={
                CLAIM_MARKER_KEY: job.claim_token,
                RITE_CLAIM_KEY: job.rite_claim,
                FIRST_REFUSAL_KEY: reason,
            }
        )
    )
    await session.commit()
    return bool(result.rowcount == 1)


async def _ask_once(
    session: AsyncSession,
    job: _ClaimedJob,
    ancestry: _Ancestry,
    model_client: ModelClient | None,
    refusal: str | None,
) -> _Answer | None:
    """One ask of the model, slot and bound included, and its judgement off the slot.

    ``refusal`` makes it a rite's second ask (``_ask_model``): the prompt says why
    the first reply was refused, and the call gets transport retries but no
    malformed round, which is what keeps it one ask.

    ``None`` when the candidate was retired while it waited for its slot, so no call was made.
    """
    prompt, prompt_hash = await _stamp_prompt(session, job, ancestry, refusal)

    client = model_client or default_model_client()
    # One derivation for the provenance row and the slot's deferral log (#916).
    kind = _job_kind(job.parent_skill_id, job.teacher_persona_id, job.offer_id)
    recorder = RecordingModelClient(
        client,
        # ``model``/``base_url`` are passed unconditionally and nulled by
        # ``CallProvenance`` for anything but a live client, so the "an endpoint
        # only appears on a real capture" rule has one home rather than two.
        CallProvenance(
            kind=kind,
            job_id=job.id,
            client_kind=classify_client_kind(client),
            motif_id=job.motif_id,
            event_ids=job.crossing.event_ids,
            prompt_hash=prompt_hash,
            model=settings.oracle_model_name,
            base_url=settings.oracle_model_base_url,
        ),
    )
    async with _model_call_slot(job.id, job.actor, job.motif_id, job.offer_id, kind):
        if await _retired_while_waiting(
            session, job.id, offer_id=job.offer_id, actor=job.actor, motif_id=job.motif_id
        ):
            return None
        offer_progress.progress.thinking(job.id)
        raw, attempts, error = await bounded_call(
            recorder,
            prompt,
            complete_with_provenance if refusal is None else complete_with_retry,
            bound=job_bound_s(),
            bound_name=INVENTION_JOB_BOUND_ERROR_KEY,
        )
    if raw is None:
        return _Answer(raw=None, attempts=attempts, error=error, prompt_hash=prompt_hash)

    offer_progress.progress.validating(job.id)
    outcome = await asyncio.to_thread(_judge, raw, job.crossing, prompt_hash, ancestry, job.teacher_persona_id)
    return _Answer(raw=raw, attempts=attempts, error=None, prompt_hash=prompt_hash, refusal=refusal, outcome=outcome)


async def _end_unanswered(session: AsyncSession, job: _ClaimedJob, answer: _Answer, context: dict[str, Any]) -> None:
    """End a job whose ask got no usable reply ``failed``. Only the job bound is audited."""
    error = answer.error
    bound_audit = (
        _transition_audit(
            job.id,
            actor=job.actor,
            next_status=JobStatus.FAILED,
            reason=str(error),
            exception_class=type(error).__name__,
        )
        if isinstance(error, JobBoundExceededError)
        else None
    )
    judged = _JudgedJob(
        job_id=job.id,
        attempts=answer.attempts,
        prompt_hash=answer.prompt_hash,
        claim_token=job.claim_token,
        audit=bound_audit,
    )
    if await _terminate(session, judged, JobStatus.FAILED, error=str(error)):
        LOGGER.info("invention_job_failed", extra=context | {"error": str(error)})
    else:
        LOGGER.warning("invention_job_claim_lost", extra=context)


def _mark_claim(job: InventionJob, claim: dict[str, str]) -> str:
    """Mark the offer progress and persist the token that identifies this claim, keeping what a rite carries."""
    _mark_offer_claim(job.id, job.offer_id)
    token = uuid4().hex
    claim["token"] = token
    job.status = JobStatus.RUNNING
    carried = {key: value for key, value in (job.response_json or {}).items() if key in CARRIED_KEYS}
    job.response_json = carried | {CLAIM_MARKER_KEY: token}
    return token


def _claim_is(token: str | None) -> ColumnElement[bool]:
    """The row still carries ``token``'s claim, whatever else its ``response_json`` holds.

    No token compares as ``""``, which no claim holds: a bare ``None`` would
    render ``IS NULL`` and match every row that was never claimed.
    """
    return col(InventionJob.response_json)[CLAIM_MARKER_KEY].astext == (token or "")


def _mark_offer_claim(job_id: UUID, offer_id: str | None) -> None:
    """Start the progress marker of an offer candidate being claimed (#687).

    Offer candidates only: no other kind of job is reported in an
    ``offer_status`` frame, so none enters the latency window either.
    """
    if offer_id is not None:
        offer_progress.progress.begin(job_id)


async def _stamp_prompt(
    session: AsyncSession, job: _ClaimedJob, ancestry: _Ancestry, refusal: str | None
) -> tuple[str, str]:
    """Build the job's prompt and commit its hash onto the row; returns the prompt and the hash.

    A step of ``_work`` lifted out whole, unchanged, to keep that function
    inside the lint gate's statement count once it gained its progress
    markers (#687). The commit here is the one ``_work``'s docstring means.
    """
    prompt_input = await _prompt_input_for(
        session,
        job.crossing,
        parent=ancestry.parent,
        second_parent=ancestry.second_parent,
        teacher_text=job.teacher_text,
    )
    prompt = build_prompt(dataclasses.replace(prompt_input, refusal=refusal))
    prompt_hash = compute_prompt_hash(prompt)
    await session.execute(update(InventionJob).where(col(InventionJob.id) == job.id).values(prompt_hash=prompt_hash))
    await session.commit()
    return prompt, prompt_hash


def _log_balance_gate_recorded(context: dict[str, Any], outcome: _Outcome) -> None:
    """Say that ``record`` let a refused verdict through, once the row that carries it has landed.

    Called only after a terminal write that persisted the verdict succeeded, so
    one event is one overridden row and a task that lost its claim logs none.
    An accepted verdict is never overridden and logs nothing, so a flagged but
    accepted verdict shows only on an evaluation's judged row.

    ``balance_unmodeled`` and ``unmodeled_fields`` are the union over both
    tiers' verdicts (D-NET in ARCHITECTURE.md):
    closed-enum ``when`` field names, plus the code-constant form sentinels
    ``"shape"`` (``modeled.SHAPE_UNMODELED``, RFC 0012 A7) and ``"rider"``
    (``modeled.RIDER_UNMODELED``, RFC 0014 A1), never model-authored text.
    """
    if outcome.balance_overridden:
        LOGGER.warning(
            "invention_balance_gate_recorded",
            extra=context
            | {
                "balance_code": outcome.balance_code,
                "balance_delta": outcome.balance_delta,
                "balance_unmodeled": outcome.unmodeled,
                "unmodeled_fields": list(outcome.unmodeled_fields),
            },
        )


@dataclasses.dataclass(frozen=True)
class _Outcome:
    """What judging one response decided. ``message`` is ``None`` only on a grant."""

    document: dict[str, Any] | None = None
    skill: Skill | None = None
    power_total: float = 0.0
    balance_code: str | None = None
    balance_delta: float | None = None
    message: str | None = None
    balance_overridden: bool = False
    """A grant whose recorded verdict was a refusal; only ``record`` produces one."""
    unmodeled: bool = False
    """Some tier's verdict judged a ``when`` the sim could not measure (``check.merge_unmodeled``)."""
    unmodeled_fields: tuple[str, ...] = ()
    """The fields those verdicts named, sorted: the union over both tiers, not the recorded verdict's alone."""
    retry_reason: str | None = None
    """What a rite's second ask is told (#1255). Set only by a validator refusal and a balance refusal."""


def _judge(
    raw: str,
    crossing: MotifCrossing,
    prompt_hash: str,
    ancestry: _Ancestry,
    taught_by: str | None = None,
) -> _Outcome:
    """Parse, validate, and balance-check one response. Never retries: the same question gets the same answer.

    A validator refusal and a balance refusal say why in ``retry_reason``, for the
    one caller that asks a different question next (a bravest's rite, ``_ask_model``).
    An unparseable reply does not: it already had its own round (D-SCHEMA).

    ``ancestry.lineage`` is empty for a grant and the parent's ancestry for an
    evolution. Its *length* is what reaches ``compute_budget``, so depth is not
    bookkeeping: a third-generation skill is allowed to be stronger than a
    first-generation one, and this is the only place that permission is granted.
    A fusion carries an explicit ``budget_depth`` instead (``skills.budget.fusion_basis``):
    its lineage is two longer than the elder's, and the plain length would let the child
    out-spend both parents.
    """
    lineage = ancestry.lineage
    # An untaught skill omits ``taught_by`` rather than naming it null: the
    # schema has no null branch for it, and neither does the model.
    teacher = {} if taught_by is None else {"taught_by": taught_by}
    try:
        document = parse_skill_document(
            raw,
            provenance=Provenance(
                motif_id=crossing.motif_id,
                event_ids=list(crossing.event_ids),
                prompt_hash=prompt_hash,
                **teacher,
            ),
            lineage=lineage,
        )
    except ValueError as exc:  # JSONDecodeError is one of these
        return _Outcome(message=f"unparseable: {exc}")

    depth = len(lineage) if ancestry.budget_depth is None else ancestry.budget_depth
    result = validator.validate(document, difficulty_tier=crossing.difficulty_tier, lineage_depth=depth)
    if result.accepted is None:
        # Already logged once inside the validator; this only carries it onto the row.
        errors = "; ".join(f"{error.code} at {error.path}: {error.message}" for error in result.errors)
        return _Outcome(document=document, message=errors, retry_reason=f"validation: {errors}")

    low_tier, high_tier = balance_tiers(crossing)
    verdicts = [
        check.check_balance(result.accepted, dataclasses.replace(crossing, difficulty_tier=tier))
        for tier in (low_tier, high_tier)
    ]
    recorded = harsher_verdict(*verdicts)
    unmodeled, unmodeled_fields = check.merge_unmodeled(verdicts)

    # Fails closed: anything but an explicit ``record`` refuses.
    refused = not all(verdict.accepted for verdict in verdicts)
    if refused and settings.balance_gate != "record":
        low, high = recorded.band
        return _Outcome(
            document=document,
            balance_code=recorded.code,
            balance_delta=recorded.delta,
            message=f"{recorded.code}/{recorded.delta:.4f}",
            unmodeled=unmodeled,
            unmodeled_fields=unmodeled_fields,
            retry_reason=(
                f"{recorded.code}: the skill changed its owner's win rate by {recorded.delta:+.4f}; "
                f"it must stay between {low} and {high}"
            ),
        )

    return _Outcome(
        document=document,
        skill=result.accepted,
        power_total=result.power_total,
        balance_code=recorded.code,
        balance_delta=recorded.delta,
        balance_overridden=refused,
        unmodeled=unmodeled,
        unmodeled_fields=unmodeled_fields,
    )


async def complete_with_retry(client: ModelClient, prompt: str) -> tuple[str | None, int, Exception | None]:
    """Up to ``MAX_ATTEMPTS`` calls, backing off between them. Only transport failures are retried.

    Public since C4, alongside ``model_call_semaphore``: a backfill call fails
    the same three ways a skill call does, and a second copy of this policy
    would be a second thing to retune.
    """
    last_error: Exception | None = None
    for attempt in range(1, MAX_ATTEMPTS + 1):
        try:
            response = await asyncio.wait_for(client.complete(prompt), settings.oracle_model_timeout_s)
        except ModelOutputError as exc:
            return None, attempt, exc
        # Broad on purpose: every way a transport can fail is retryable, and
        # narrowing this to httpx's hierarchy would make the retry policy a
        # property of whichever client happens to be installed.
        except Exception as exc:
            last_error = exc
            if attempt < MAX_ATTEMPTS:
                await SLEEP(BACKOFF_SECONDS[attempt - 1])
        else:
            return response, attempt, None
    return None, MAX_ATTEMPTS, last_error


async def complete_with_provenance(
    recorder: RecordingModelClient, prompt: str
) -> tuple[str | None, int, Exception | None]:
    """``complete_with_retry``, plus one further round if the model answered with prose.

    Layered *around* the transport loop rather than folded into it, for two
    reasons. The transport loop is retrying a call that never landed, so it
    backs off; this is asking the same question again after a reply that
    landed and was useless, so it does not. And a re-asked question deserves
    its own full transport budget rather than the remains of the first one --
    the cost is a longer worst case for a single job, which ``_work``'s
    one-task-per-job architecture keeps off every other job.

    ``recorder.attempts`` is not reused as the return value: the tuple's
    ``attempts`` is what lands on the job row, and it is summed across rounds
    so a job that asked twice reads as two attempts, matching the two rows the
    recorder wrote.
    """
    raw, attempts, transport_error = await complete_with_retry(recorder, prompt)

    for _ in range(MALFORMED_RETRY_ROUNDS):
        if raw is None or recorder.last_outcome is not ModelCallOutcome.MALFORMED:
            break
        raw, retried, transport_error = await complete_with_retry(recorder, prompt)
        attempts += retried

    return raw, attempts, transport_error


class JobBoundExceededError(TimeoutError):
    """``bounded_call``'s wall-clock bound elapsed, so a caller can tell that failure from a transport one."""


def aux_job_bound_transition_audit(
    job_id: UUID,
    *,
    kind: ModelCallKind,
    bound: float,
    attempts: int,
    service_account: str,
) -> ActivityLog:
    """Build the append-only audit for a backfill, mining or taunt job its bound failed (#873)."""
    timestamp = datetime.now(UTC)
    return ActivityLog(
        id=uuid4(),
        action=ActivityAction.UPDATE,
        resource_type=AUX_JOB_TRANSITION_RESOURCE,
        resource_id=job_id,
        details={
            "job_id": str(job_id),
            "kind": kind.value,
            "prior_status": JobStatus.RUNNING.value,
            "next_status": JobStatus.FAILED.value,
            "bound_name": AUX_JOB_BOUND_ERROR_KEY,
            "bound_s": bound,
            "attempt": attempts,
            "timestamp": timestamp.isoformat(),
            "service_account": service_account,
        },
    )


async def bounded_call(
    recorder: RecordingModelClient,
    prompt: str,
    ask: Callable[[RecordingModelClient, str], Awaitable[tuple[str | None, int, Exception | None]]],
    *,
    bound: float,
    bound_name: str,
) -> tuple[str | None, int, Exception | None]:
    """Run a slot-held model call under a wall-clock bound (#861, #873).

    ``ask`` is ``complete_with_provenance`` for invention and
    ``complete_with_retry`` for every other kind; ``bound_name`` is the
    setting the error names. The caller holds its model-call slot around this, so queueing behind
    other calls is outside the bound (#860 owns the queue); invention also
    starts it after its retirement re-check and progress update. Every
    slot-held call goes through here: invention's, backfill's, mining's,
    taunt's and every generation job's.

    A timeout cancels the in-flight attempt, and the attempt it cut is
    written as one ``timeout`` ``model_call`` row (``record_cancelled``); the
    job row's ``error`` carries the reason and ``attempts`` counts it. A
    task cancel (the shutdown drain) makes ``wait_for`` raise
    ``CancelledError``, which passes the ``except`` below, so it writes
    nothing and the next boot's redrive recovers the job.
    """
    try:
        # wall-clock: a bounded wait on a downstream round-trip (D-WALL); no run clock waits on this job.
        return await asyncio.wait_for(ask(recorder, prompt), bound)
    except TimeoutError:
        await recorder.record_cancelled()
        return None, recorder.attempts, JobBoundExceededError(f"no reply within {bound_name} ({bound} s)")


@dataclasses.dataclass(frozen=True)
class _JudgedJob:
    """The fields a terminal write sets, gathered so the CAS calls below take one argument, not five."""

    job_id: UUID
    attempts: int
    claim_token: str | None = None
    prompt_hash: str = ""
    """The hash the job's own row already carries, gathered here because
    ``_grant`` copies it onto the ``GrantedSkill`` row it writes. Read by
    ``_grant`` alone; ``_terminate`` never rewrites the column. Empty for a job
    refused before its prompt was built; ``_grant`` is never reached by such a
    job."""
    response_json: dict[str, Any] | None = None
    balance_code: str | None = None
    balance_delta: float | None = None
    skill_id: str | None = None
    """The validated skill's id, for a terminal status that has one without a
    grant behind it (``offered``). A rejection and a failure leave it ``None``,
    which is what they persisted before this field existed."""
    audit: ActivityLog | None = None
    """An optional transition audit to commit atomically with the terminal write."""
    retires: tuple[str, ...] = ()
    """The skills ``_grant`` deletes in the same transaction: a fusion's two parents, elder first (RFC 0015 A5),
    or one replaced parent (an upgrade evolve pick or the passive evolution, RFC 0017 A4)."""
    picked: bool = False
    """Whether this grant is a player's pick of an upgrade candidate (RFC 0017 A4): it labels the
    retirement audit ``evolution_pick`` and refuses a single parent evolved since it was listed."""


async def _terminate(session: AsyncSession, judged: _JudgedJob, status: JobStatus, *, error: str | None) -> bool:
    """Move ``judged.job_id`` from ``running`` to a terminal status, if this task still owns the claim.

    A compare-and-swap, not a blind write: the ``WHERE status = 'running'``
    is what makes a claim a redrive stole out from under this task safe --
    the row has already moved on (to someone else's terminal write, or back
    through ``queued`` and into a fresh ``running``), so this affects zero
    rows and the caller must not treat its own terminal status as having
    landed. Returns whether it did.

    A bravest's rite that ends with no rite (``NO_RITE_STATUSES``) gives back the
    once-per-body claim it was earned under, in this same transaction (#1255), so
    besting the bravest again earns another attempt. Only the ledger row goes; the
    body's bested mark, and with it the slot-purchase unlock, stays (D-BRAVEST).
    Every ``rejected`` and ``failed`` write comes through here, so none can forget.
    """
    earned = await _lock_earned_rite(session, judged) if status in NO_RITE_STATUSES else None
    released = False
    result = await session.execute(
        update(InventionJob)
        .where(
            col(InventionJob.id) == judged.job_id,
            col(InventionJob.status) == JobStatus.RUNNING,
            _claim_is(judged.claim_token),
        )
        .values(
            status=status,
            error=error,
            attempts=judged.attempts,
            response_json=judged.response_json,
            balance_code=judged.balance_code,
            balance_delta=judged.balance_delta,
            skill_id=judged.skill_id,
        )
    )
    landed = bool(result.rowcount == 1)
    if landed and judged.audit is not None:
        session.add(judged.audit)
    if landed and earned is not None:
        released = await ingested_event_service.release_claim(session, earned.claim_key)
        if released:
            session.add(_claim_release_audit(judged.job_id, earned.actor, status))
    await session.commit()
    if released and earned is not None:
        LOGGER.info(
            "invention_bravest_claim_released",
            extra=_job_context(judged.job_id, earned.actor, earned.motif_id, judged.attempts)
            | {"next_status": status.value},
        )
    return landed


@dataclasses.dataclass(frozen=True)
class _EarnedRite:
    """Whose rite an unfinished job was making, and the ledger key it was earned under."""

    actor: str
    motif_id: str
    claim_key: str


async def _lock_earned_rite(session: AsyncSession, judged: _JudgedJob) -> _EarnedRite | None:
    """Lock the job row this task still owns and read the claim it carries; ``None`` if it carries none.

    The lock is what lets ``_terminate`` overwrite ``response_json`` and still
    release the key that was in it: nothing can move the row in between.
    """
    row = (
        await session.execute(
            select(col(InventionJob.actor), col(InventionJob.motif_id), col(InventionJob.response_json))
            .where(
                col(InventionJob.id) == judged.job_id,
                col(InventionJob.status) == JobStatus.RUNNING,
                _claim_is(judged.claim_token),
            )
            .with_for_update()
        )
    ).one_or_none()
    claim_key = None if row is None else row.response_json.get(RITE_CLAIM_KEY)
    return None if claim_key is None else _EarnedRite(actor=row.actor, motif_id=row.motif_id, claim_key=claim_key)


def _claim_release_audit(job_id: UUID, actor: str, status: JobStatus) -> ActivityLog:
    """The audit row of a released claim. It names the actor by ``actor_ref`` and never the raw ledger key."""
    return ActivityLog(
        action=ActivityAction.DELETE,
        resource_type=BRAVEST_CLAIM_RELEASE_RESOURCE_TYPE,
        resource_id=job_id,
        details={
            "actor_ref": body_service.actor_ref(actor),
            "job_id": str(job_id),
            "next_status": status.value,
            "timestamp": datetime.now(UTC).isoformat(),
        },
    )


async def _hold_as_candidate(
    session: AsyncSession,
    judged: _JudgedJob,
    context: dict[str, Any],
    *,
    offer_id: str,
    skill_id: str,
) -> bool:
    """Stop a level-up candidate at ``offered`` instead of granting it (#141).

    The skill is invented, validated and balanced by this point -- it is simply
    not the player's yet, and writing all three candidates into the ledger
    before they picked one is exactly what an offer exists to avoid.

    Unless the player already answered. ``_terminate`` is a compare-and-swap on
    ``running``, so a candidate the choice retired while this job was inside its
    model call cannot be promoted -- but the answer it finally gave still has to
    land somewhere, or a straggler is the one call in the pipeline with no
    record of what it cost. ``_record_declined_straggler`` writes that answer
    onto the row it already occupies, without reviving it.

    Returns whether a write landed: the ``offered`` status, or the straggler's
    answer on its ``declined`` row. ``False`` is a lost claim.
    """
    if await _terminate(session, judged, JobStatus.OFFERED, error=None):
        LOGGER.info(
            "invention_offer_candidate_ready",
            extra=context | {"offer_id": offer_id, "skill_id": skill_id},
        )
        return True
    if await _record_declined_straggler(session, judged):
        LOGGER.info(
            "invention_offer_candidate_declined",
            extra=context | {"offer_id": offer_id, "skill_id": skill_id},
        )
        return True
    LOGGER.warning("invention_job_claim_lost", extra=context)
    return False


async def _record_declined_straggler(session: AsyncSession, judged: _JudgedJob) -> bool:
    """Keep a late candidate's answer on the ``declined`` row it landed on. Returns whether it did.

    Deliberately not a status transition: ``declined`` is where the player's
    choice put this row and where it stays. Guarded on that status rather than
    written blindly, so a row that moved on for some *other* reason -- a
    redrive's reclaim, say -- still reads as a lost claim instead of being
    quietly overwritten.
    """
    result = await session.execute(
        update(InventionJob)
        .where(
            col(InventionJob.id) == judged.job_id,
            col(InventionJob.status) == JobStatus.DECLINED,
            _claim_is(judged.claim_token),
        )
        .values(
            attempts=judged.attempts,
            response_json=judged.response_json,
            balance_code=judged.balance_code,
            balance_delta=judged.balance_delta,
            skill_id=judged.skill_id,
        )
    )
    await session.commit()
    return bool(result.rowcount == 1)


async def _grant(
    session: AsyncSession,
    judged: _JudgedJob,
    crossing: MotifCrossing,
    skill: Skill,
    *,
    from_status: JobStatus = JobStatus.RUNNING,
) -> bool:
    """Write the skill row and the job's ``granted`` status in one transaction, if the claim still holds.

    The job update is the same compare-and-swap ``_terminate`` uses: it lands
    only ``WHERE status = from_status``. ``from_status`` is ``running`` for the
    pipeline's own grant and ``offered`` for a level-up candidate the player
    just chose -- one writer either way, so a second grant of the same
    candidate finds the row already moved on and writes nothing.

    Checking that *before* adding the
    ``GrantedSkill`` row -- and rolling back instead of committing when it
    affects zero rows -- is what makes a stolen claim safe here. A skill
    nobody can trace back to a granted job, or a job claiming a grant with no
    skill behind it, are both worse than the whole thing failing and being
    re-driven; a lost race granting nothing is neither. Returns whether this
    call is the one that granted.
    """
    statement = update(InventionJob).where(
        col(InventionJob.id) == judged.job_id, col(InventionJob.status) == from_status
    )
    if from_status is JobStatus.RUNNING:
        statement = statement.where(_claim_is(judged.claim_token))
    result = await session.execute(
        statement.values(
            status=JobStatus.GRANTED,
            skill_id=skill.id,
            error=None,
            attempts=judged.attempts,
            response_json=judged.response_json,
            balance_code=judged.balance_code,
            balance_delta=judged.balance_delta,
        )
    )
    if result.rowcount != 1:
        await session.rollback()
        return False

    if judged.retires:
        await _retire_parents(session, judged, crossing)
    session.add(
        GrantedSkill(
            id=skill.id,
            actor=crossing.actor,
            skill_json=skill.model_dump(mode="json", by_alias=True),
            motif_id=crossing.motif_id,
            crossing_json=crossing_to_json(crossing),
            prompt_hash=judged.prompt_hash,
        )
    )
    await session.commit()

    # A Rite of the run (RFC 0010 D-MEMORY): this is the one writer
    # of a GrantedSkill, so every grant path -- the pipeline's own and a
    # chosen level-up candidate -- folds here, once, after the commit that
    # made it a grant. In a session of its own: on the offer path this
    # session is still the caller's. Never raises.
    await run_service.fold_rite(settings.world_id, crossing.actor, skill, crossing.motif_id)

    # Only an evolution: a first grant reaches the tree viewer through the
    # link's own dispatch (api/link.py), which skips its own 'grant' broadcast
    # for a lineage-bearing skill precisely so the two do not draw the same
    # node twice under two different event names. After the commit, so a
    # viewer never sees a node the database does not yet hold.
    #
    # Read off the skill's own lineage rather than the job's parent_skill_id.
    # `_work` builds that lineage from the parent it actually resolved, so the
    # two agree except when the parent row has gone -- and a child with no
    # parent to hang from is a root on the viewer's canvas, which is what the
    # 'grant' shape already means.
    if skill.lineage:
        stream_service.broadcast(
            crossing.actor,
            "evolution",
            # ``retires`` names what this grant replaced (RFC 0017 A4), so the viewer drops the same nodes a
            # reseed of the ledger would: ``[]`` for a legacy pick that kept its parent.
            {
                "actor": crossing.actor,
                "skill": skill.model_dump(mode="json", by_alias=True),
                "retires": list(judged.retires),
            },
        )
    return True


async def _lock_parents(session: AsyncSession, ids: Sequence[str]) -> list[GrantedSkill]:
    """Lock the named ``skills`` rows, sorted by id, refreshed from the database.

    The shape of ``skill_service._lock_skills``, which locks by actor and cannot be reused here
    because ``skill_service`` imports this module. ``populate_existing=True`` is required, not
    decoration: the job's session loaded both parents before a model call that can last minutes,
    and ``credit_fires`` may have changed ``proficiency`` and ``use_count`` since; without it the
    lock would hand back the stale copies, and the retirement audit would record them.
    """
    result = await session.execute(
        select(GrantedSkill)
        .where(col(GrantedSkill.id).in_(sorted(ids)))
        .order_by(col(GrantedSkill.id))
        .with_for_update()
        .execution_options(populate_existing=True)
    )
    return list(result.scalars().all())


async def _retire_parents(session: AsyncSession, judged: _JudgedJob, crossing: MotifCrossing) -> None:
    """Delete the parents a grant replaces in the grant's transaction, auditing what they were.

    One or two parents: a fusion's two (an upgrade fuse pick included), an upgrade evolve pick's
    one, or the passive evolution's one (RFC 0017 A4). Locks the rows (sorted by id) and verifies
    each exists and still belongs to the actor and, for a picked single parent, has not been
    evolved since it was listed (the passive route stamps its own parent at enqueue, so the check
    applies only to a pick). If so, snapshots them as locked and refreshed, elder first, adds one
    audit row (``_retirement_audit``), deletes the rows and their pair counts. If not, the whole
    grant is rolled back (the compare-and-swap included) and ``FusionParentGoneError`` is raised.
    The rollback expires every ORM instance the session holds, so a caller reads nothing off one
    afterwards.
    """
    rows = {row.id: row for row in await _lock_parents(session, judged.retires)}
    gone = tuple(skill_id for skill_id in judged.retires if not _retirable(rows.get(skill_id), judged, crossing))
    if gone:
        await session.rollback()
        raise FusionParentGoneError(gone)
    session.add(_retirement_audit(judged, crossing, [rows[skill_id] for skill_id in judged.retires]))
    for skill_id in judged.retires:
        await session.delete(rows[skill_id])
    await skill_pair_service.delete_pairs_for(session, judged.retires)


def _retirable(row: GrantedSkill | None, judged: _JudgedJob, crossing: MotifCrossing) -> bool:
    """Whether a locked parent row may be retired by this grant: held, the actor's, and unevolved if picked."""
    if row is None or row.actor != crossing.actor:
        return False
    return not (judged.picked and len(judged.retires) == 1 and row.evolved_at is not None)


def _retirement_audit(judged: _JudgedJob, crossing: MotifCrossing, rows: Sequence[GrantedSkill]) -> ActivityLog:
    """The one audit row a retiring grant writes; its ``details.skills`` is the only restore path.

    Two parents: ``skill_fusion_retirement``, reason ``fusion``. One parent:
    ``skill_evolution_retirement``, reason ``evolution_pick`` for an upgrade pick and ``evolution``
    for the passive route. The same ``details`` shape either way.
    """
    if len(rows) == 1:
        resource_type = EVOLUTION_RETIREMENT_RESOURCE_TYPE
        reason = "evolution_pick" if judged.picked else "evolution"
    else:
        resource_type, reason = FUSION_RETIREMENT_RESOURCE_TYPE, "fusion"
    details: dict[str, object] = {
        "actor_ref": body_service.actor_ref(crossing.actor),
        "job_id": str(judged.job_id),
        "timestamp": datetime.now(UTC).isoformat(),
        "reason": reason,
        "skills": [row.model_dump(mode="json") for row in rows],
    }
    if len(rows) == 1:
        details.update(
            {
                "child_skill_id": judged.skill_id,
                "route": "pick" if judged.picked else "passive",
            }
        )
    return ActivityLog(
        action=ActivityAction.DELETE,
        resource_type=resource_type,
        resource_id=judged.job_id,
        details=details,
    )


async def grant_offer_candidate(session: AsyncSession, job: InventionJob) -> bool:
    """Write the skill an ``offered`` candidate holds, if this call is the one that claims it.

    Everything the grant needs is on the row: a level-up choice can arrive on a
    connection opened after a restart, so rebuilding from the job is the only
    construction that always works -- the same reason ``_prompt_input_for``
    rebuilds its prompt from the crossing rather than from live state. Returns
    whether this call granted; a second call for the same candidate does not.

    An upgrade candidate (RFC 0017 A4) retires the parents its row names, in the grant's own
    transaction, with ``picked`` set: a parent gone, retired elsewhere or evolved since rolls the
    grant back and raises ``FusionParentGoneError`` (``offer_service._grant_chosen`` fails only
    this row). A plain candidate names no parent and retires nothing.
    """
    document = (job.response_json or {}).get("skill")
    if document is None or job.prompt_hash is None:
        LOGGER.warning(
            "offer_candidate_unusable",
            extra={**get_logging_context(), "job_id": str(job.id), "offer_id": job.offer_id},
        )
        return False

    judged = _JudgedJob(
        job_id=job.id,
        attempts=job.attempts,
        prompt_hash=job.prompt_hash,
        response_json=job.response_json,
        balance_code=job.balance_code,
        balance_delta=job.balance_delta,
        retires=tuple(parent for parent in (job.parent_skill_id, job.second_parent_skill_id) if parent is not None),
        picked=True,
    )
    return await _grant(
        session,
        judged,
        crossing_from_json(job.crossing_json),
        Skill.model_validate(document),
        from_status=JobStatus.OFFERED,
    )


async def fail_stale_offer_candidate(session: AsyncSession, job_id: UUID, missing: Sequence[str]) -> bool:
    """Fail one ``offered`` candidate whose pick found a parent gone, leaving its siblings open (RFC 0017 A4).

    A compare-and-swap on ``offered`` with an ``error`` naming the missing ids, then a commit.
    ``failed`` is not a resolved status, so the offer stays open and a sibling pick still grants.
    No transition audit row: ``_transition_audit`` describes only a move out of ``running``, and the
    row's own ``error`` plus the caller's ``offer_grant_lost`` log are the record. Returns whether
    this call moved the row.
    """
    result = await session.execute(
        update(InventionJob)
        .where(col(InventionJob.id) == job_id, col(InventionJob.status) == JobStatus.OFFERED)
        .values(status=JobStatus.FAILED, error=f"upgrade parent(s) no longer held: {', '.join(missing)}")
    )
    await session.commit()
    return int(result.rowcount) == 1


async def decline_offer_candidate(session: AsyncSession, job_id: UUID) -> bool:
    """Retire one candidate the player did not take. Returns whether this call retired it."""
    return await decline_offer_candidates(session, [job_id]) == 1


async def decline_offer_candidates(session: AsyncSession, job_ids: Sequence[UUID], *, superseded: bool = False) -> int:
    """Retire every one of these candidates in one statement. Returns how many actually retired.

    ``superseded`` marks the retire as an R7 supersede (RFC 0017 A4): the rows are declined with
    ``error = SUPERSEDED_ERROR`` so the offer they belong to stays open for the fresh mix.

    One ``UPDATE ... WHERE id IN (...) AND status IN (...)`` instead of N
    sequential compare-and-swaps, since a level-up offer's losers all retire
    together.

    The ``IN`` over ``RETIRABLE_STATUSES`` rather than ``= 'offered'`` is what
    makes the batch, not its caller, the authority on which rows may retire: a
    candidate read as ``running`` can commit ``offered`` between that read and
    this statement, and both are retirable, so the transition lands either way.
    An already-terminal row is excluded by the same clause, so passing one
    costs a filtered row rather than an overwritten verdict.

    Every retire path -- the player's choice, its decline, and the collection
    cap -- comes through here, so this is also where a retired candidate still
    waiting for a model-call slot loses its offer priority (#656), after the
    commit, so ``_work``'s re-check inside the slot already reads ``declined``.
    """
    result = await session.execute(
        update(InventionJob)
        .where(col(InventionJob.id).in_(job_ids), col(InventionJob.status).in_(sorted(RETIRABLE_STATUSES)))
        .values(status=JobStatus.DECLINED, error=SUPERSEDED_ERROR if superseded else None)
    )
    await session.commit()
    demote_offer_candidates(job_ids)
    return int(result.rowcount)


def demote_offer_candidates(job_ids: Sequence[UUID]) -> None:
    """Drop these candidates' model-call slot waiters from offer priority to default (#656).

    For a candidate whose offer no longer waits on it: retired by
    ``decline_offer_candidates``, or left unfinished when collection answered
    with a partial menu (which must not retire it, or the player's pick of a
    delivered candidate would read as already resolved). A candidate already
    inside its model call, or not waiting at all, is unaffected.
    """
    model_call_semaphore().demote(job_ids)


async def _retired_while_waiting(
    session: AsyncSession, job_id: UUID, *, offer_id: str | None, actor: str, motif_id: str
) -> bool:
    """Whether a level-up candidate was retired while it waited for its slot, logging the skip if so.

    Only an offer candidate can be retired by anyone but itself (its offer was
    answered or capped), so every other job skips the read. A skipped candidate
    makes no call and writes no provenance row; its row stays ``declined`` with
    no answer on it (this task's claim marker is taken off), and the slot passes
    on the moment the caller returns.
    """
    if offer_id is None or await _still_running(session, job_id):
        return False
    await _clear_claim_marker(session, job_id)
    LOGGER.info(
        "invention_offer_candidate_skipped",
        extra=_job_context(job_id, actor, motif_id, 0) | {"offer_id": offer_id},
    )
    return True


async def _clear_claim_marker(session: AsyncSession, job_id: UUID) -> None:
    """Take the claim marker off a candidate that was retired while it waited for its slot.

    ``decline_offer_candidates`` retires a ``running`` row without touching
    ``response_json``, so the marker ``_mark_claim`` wrote would stay on a
    ``declined`` row whose answer is, by contract, empty. Only a ``declined``
    row holding the marker and at most what a rite carries (``CARRIED_KEYS``, which
    go with it: a ``declined`` row is never redriven) is cleared, and the write is a
    compare-and-swap on the value read, so a row that has since moved on, or
    holds an answer, is left alone.
    """
    held = (await session.execute(select(InventionJob.response_json).where(col(InventionJob.id) == job_id))).scalar()
    if isinstance(held, dict) and CLAIM_MARKER_KEY in held and set(held) <= CARRIED_KEYS | {CLAIM_MARKER_KEY}:
        await session.execute(
            update(InventionJob)
            .where(
                col(InventionJob.id) == job_id,
                col(InventionJob.status) == JobStatus.DECLINED,
                InventionJob.response_json == held,
            )
            .values(response_json=None)
        )
    await session.commit()


async def _still_running(session: AsyncSession, job_id: UUID) -> bool:
    """Whether a claimed job's row still reads ``running``, re-read inside its model-call slot.

    Committed before returning, so this read holds no pool connection across
    the model call that follows -- the same discipline as the prompt-hash write.
    """
    result = await session.execute(select(InventionJob.status).where(col(InventionJob.id) == job_id))
    status: JobStatus | None = result.scalar_one_or_none()
    await session.commit()
    return status is JobStatus.RUNNING


async def _prompt_input_for(
    session: AsyncSession,
    crossing: MotifCrossing,
    *,
    parent: Skill | None = None,
    second_parent: Skill | None = None,
    teacher_text: str | None = None,
) -> PromptInput:
    """Rebuild everything the prompt conditions on from the crossing and the job's parent.

    One construction path rather than two. A redrive after a restart has only
    the job row to work from, and a fixture is keyed by the prompt's hash, so a
    second path that built the prompt even slightly differently would mean a
    restart could not replay the job it exists to resume. ``parent`` comes off
    that same row, which is why an evolution replays as faithfully as a grant.
    ``teacher_text`` comes off the row for the same reason rather than being
    re-read from the floor: a backfill can rewrite that floor while this job
    is in flight, and a prompt that rebuilt differently would not find its
    own capture.
    """
    return PromptInput(
        # Either of D-MOTIF's two sources: since C3 a crossing can name a
        # model-mined motif, and a shipped-only lookup would fail every
        # invention the miner's own work produced.
        motif=await resolve_motif(session, crossing.motif_id),
        existing_skills=await _existing_skills(session, crossing.actor),
        attribute_profile=await credit_service.get_attribute_profile(session, crossing.actor),
        world_flavor=settings.world_flavor,
        parent=parent,
        second_parent=second_parent,
        teacher_text=teacher_text,
    )


class FusionParentGoneError(LookupError):
    """A parent the grant would retire is no longer held, so the child cannot be granted (RFC 0015 A5).

    Named for the fusion it was written for; since RFC 0017 A4 it covers any retiring grant: a
    fusion, an upgrade pick of either kind and the passive single-parent evolution. Raised before
    the model call when a fusion's parent row is missing at ``_work`` start, and at grant time when
    a locked parent is missing, belongs to somebody else (a death deleted one during the call) or,
    for a picked single parent, has been evolved since. ``run_job`` ends the job ``failed`` and
    never retries; an offer pick fails only the chosen candidate
    (``offer_service._grant_chosen``). ``missing`` names the ids that are gone.
    """

    def __init__(self, missing: tuple[str, ...]) -> None:
        super().__init__(f"fusion parent(s) no longer held: {', '.join(missing)}")
        self.missing = missing


@dataclasses.dataclass(frozen=True)
class _Ancestry:
    """What a job's skill descends from, gathered so ``_judge`` and ``_stamp_prompt`` take one argument.

    Empty for a first-generation grant, ``parent`` alone for an evolution, and both parents for a
    fusion, in which case ``budget_depth`` is ``fusion_basis``'s depth. ``retires`` names the
    parents ``_grant`` deletes: a fusion's two, elder first, or a passive evolution's one
    (RFC 0017 A4, R1); a legacy bare ``evolve_id`` pick retires none.
    """

    parent: Skill | None = None
    second_parent: Skill | None = None
    budget_depth: int | None = None
    retires: tuple[str, ...] = ()

    @property
    def lineage(self) -> list[str]:
        """``[]``, ``[*parent.lineage, parent.id]``, or for a fusion that plus the younger's id."""
        if self.parent is None:
            return []
        lineage = [*self.parent.lineage, self.parent.id]
        return lineage if self.second_parent is None else [*lineage, self.second_parent.id]


def _row_tier(row: GrantedSkill) -> int:
    return crossing_from_json(row.crossing_json).difficulty_tier


def _fusion_basis_of(elder: GrantedSkill, younger: GrantedSkill) -> tuple[int, int]:
    """The ``(tier, depth)`` a fusion of these two rows is budgeted at: the larger-budget parent's."""
    return fusion_basis(
        [
            (_row_tier(elder), len(elder.skill_json.get("lineage") or ())),
            (_row_tier(younger), len(younger.skill_json.get("lineage") or ())),
        ]
    )


async def _resolve_ancestry(
    session: AsyncSession, parent_skill_id: str | None, second_parent_skill_id: str | None, crossing: MotifCrossing
) -> _Ancestry:
    """The job's ``_Ancestry``: the single parent's, or both a fusion's. The one place ``retires`` is computed.

    A single parent gone at the start is an empty ancestry, as before. A single parent that is held
    is retired by the grant (``retires=(parent,)``) unless ``crossing``'s evidence is an offer
    (``domain.offer_evidence``): the passive mid-fight evolution carries the fire's real event ids
    and replaces its parent (RFC 0017 A4, R1), while a legacy bare ``evolve_id`` pick carries
    ``offer:<id>`` and keeps its parent (R4). An upgrade evolve candidate carries offer evidence too;
    its retire is set at pick time by ``grant_offer_candidate``. Read off the persisted crossing, so a
    redrive derives the same answer. A fusion needs both rows: either missing raises
    ``FusionParentGoneError`` before any model call.
    """
    if second_parent_skill_id is None:
        row = None if parent_skill_id is None else await session.get(GrantedSkill, parent_skill_id)
        if row is None:
            return _Ancestry()
        retires: tuple[str, ...] = ()
        if not offer_evidence.is_offer_evidence(crossing.event_ids):
            retires = (row.id,)
        return _Ancestry(parent=Skill.model_validate(row.skill_json), retires=retires)
    elder = None if parent_skill_id is None else await session.get(GrantedSkill, parent_skill_id)
    younger = await session.get(GrantedSkill, second_parent_skill_id)
    if elder is None or younger is None:
        gone = tuple(
            str(skill_id)
            for skill_id, row in ((parent_skill_id, elder), (second_parent_skill_id, younger))
            if row is None
        )
        raise FusionParentGoneError(gone)
    _, depth = _fusion_basis_of(elder, younger)
    return _Ancestry(
        parent=Skill.model_validate(elder.skill_json),
        second_parent=Skill.model_validate(younger.skill_json),
        budget_depth=depth,
        retires=(elder.id, younger.id),
    )


async def _existing_skills(session: AsyncSession, actor: str) -> list[Skill]:
    result = await session.execute(
        select(GrantedSkill).where(col(GrantedSkill.actor) == actor).order_by(col(GrantedSkill.id))
    )
    return [Skill.model_validate(row.skill_json) for row in result.scalars().all()]


def _job_context(job_id: UUID, actor: str, motif_id: str, attempts: int) -> dict[str, Any]:
    return {
        **get_logging_context(),
        "job_id": str(job_id),
        "actor": actor,
        "motif_id": motif_id,
        "attempts": attempts,
    }
