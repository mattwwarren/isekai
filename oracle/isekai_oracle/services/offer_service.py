"""Level-up offers: a bounded set of candidate skills, invented on demand (#141).

The second trigger for invention, alongside the spontaneous motif crossing.
Nothing about the pipeline changes: each candidate is a synthetic
``MotifCrossing`` fed through the unmodified ``invention.service`` -- the same
prompt, the same validator, the same two-tier balance check -- and only the
last step differs. A candidate stops at ``offered`` instead of being granted,
because the player has not picked it yet.

Collection is a background task with a hard deadline, never awaited inline by
the link. A model call takes tens of seconds and the game has one socket
(D-SPLIT), so blocking the request's own reply on the answer would stall every
other frame behind it. The answer rides a later frame instead, the way a
refresh does. What becomes of a candidate the answer did not wait for is the
offer deadline's (``settings.oracle_offer_deadline_s``) late-candidate rule,
in ``_collect``: retired after an ``exhausted`` answer, demoted after a partial
one, never re-marked ready.
"""

from __future__ import annotations

import asyncio
import dataclasses
import logging
import time
from collections.abc import Iterable, Sequence
from functools import cache, partial
from uuid import UUID

from sqlalchemy import func, select
from sqlalchemy.ext.asyncio import AsyncSession
from sqlmodel import col

from isekai_oracle.contract.common import Verb
from isekai_oracle.contract.link_offer import MAX_OFFER_CANDIDATES, OfferStatusState, offer_exhausted
from isekai_oracle.contract.motif import ContextMotif, FrequencyMotif, SequenceMotif, SocialMotif
from isekai_oracle.contract.skill import Skill
from isekai_oracle.core.config import settings
from isekai_oracle.core.logging import get_logging_context
from isekai_oracle.db import session as db_session
from isekai_oracle.domain import social
from isekai_oracle.invention import dominance, offer_progress, stack
from isekai_oracle.invention import service as invention_service
from isekai_oracle.invention.admission import JobShedError
from isekai_oracle.invention.client import SKILL_MODEL_OPTIONS
from isekai_oracle.models.invention_job import (
    RETIRABLE_STATUSES,
    TERMINAL_STATUSES,
    InventionJob,
    JobStatus,
)
from isekai_oracle.models.skill import GrantedSkill
from isekai_oracle.motifs.compiler import AnyMotif
from isekai_oracle.motifs.loader import load_mined_motifs, load_shipped_motifs
from isekai_oracle.motifs.selection import select_candidates
from isekai_oracle.motifs.tracker import MotifCrossing
from isekai_oracle.services import (
    credit_service,
    invention_gate,
    link_service,
    motif_tracker_service,
    skill_pair_service,
    skill_service,
)

LOGGER = logging.getLogger(__name__)

TOP_K_MOTIFS = MAX_OFFER_CANDIDATES
"""How many candidates one level-up may invent. Aliases the wire contract's own
cap (``contract/schema/link_message.json``): a menu the player reads at a
level-up, not a catalogue."""

OFFER_POLL_INTERVAL_S = 0.25
"""How often collection re-reads the candidate rows. The jobs commit their own
terminal status from tasks of their own, so there is nothing to await -- only a
row to watch."""

_COLLECTING: dict[str, asyncio.Task[None]] = {}

_STACK_PRICING: dict[str, asyncio.Task[None]] = {}
"""The post-ready stack pricing of each offer (RFC 0016 A1), keyed like ``_COLLECTING``.

One live task per ``offer_id``: a prefetch and the real request can each finish ``_collect`` while a
slow pricing still runs, and without the entry the second would start a duplicate simulation.
"""

_STACK_PRICING_DRAINING: set[str] = set()


@dataclasses.dataclass(frozen=True)
class _Flight:
    """Whose offer a running collection is for, and which candidate rows it watches (#687)."""

    actor: str
    job_ids: tuple[UUID, ...]


_FLIGHTS: dict[str, _Flight] = {}
"""Every offer still being collected, keyed like ``_COLLECTING``: what ``offer_statuses`` reports on.

Set beside ``_COLLECTING`` and cleared with it, and popped just before the
answer is marked ready, so an offer is never both answered and in flight. It
only names rows to read: a flight whose rows are gone reports nothing.
"""

_RESOLVED_STATUSES = frozenset({JobStatus.GRANTED, JobStatus.DECLINED})
"""A choice already made for this ``offer_id``. Once any candidate lands here,
the menu is closed and a repeat request has nothing left to do."""


@dataclasses.dataclass(frozen=True)
class EntryPick:
    """What the game named beside ``skill_id`` on an ``offer_choice``, and the actors its socket hosts (RFC 0015 A4).

    One bundle rather than three keywords on ``resolve_offer_choice``: the lint gate caps a
    function at five parameters. ``hosted_actors`` is the scoping the link already applies to
    grants (#849): a pick may only name a skill one of this socket's actors holds. ``fuse_ids`` is
    vetted, claimed against the entries issued on that offer and queued as a fusion (RFC 0015 A5);
    ``reads_offer_entries`` is whether this socket's game declared ``offer_entries``, which a fuse
    pick needs: the issued record is made before the capability filter, so a game that never saw the
    entry still has one, and a fusion for it would delete the parents with the grant withheld. It
    defaults to ``True`` so A4's evolve picks build unchanged; the one production constructor
    (``api/link.py``) passes it explicitly.
    """

    hosted_actors: frozenset[str]
    evolve_id: str | None = None
    fuse_ids: tuple[str, ...] | None = None
    reads_offer_entries: bool = True


@dataclasses.dataclass(frozen=True)
class OfferStatusReport:
    """Where one offer still being collected stands, as the link's ``offer_status`` frame carries it (#687).

    ``latency_ms`` is the world-level figure (``offer_progress``), the same for
    every offer in one reply, and ``None`` until a generation has finished.
    """

    offer_id: str
    state: OfferStatusState
    latency_ms: int | None


async def drain_offers() -> None:
    """Wait for every collection, then every stack pricing it started, to finish. For tests that assert on one.

    The pricing drain runs last: a collection spawns its stack task as its final act, so a drain that
    ran first would miss it. Production shutdown drains the pricing alone (``drain_stack_pricing``).
    """
    while _COLLECTING:
        finished = [(offer_id, task) for offer_id, task in _COLLECTING.items() if task.done()]
        if finished:
            await asyncio.gather(*(task for _, task in finished), return_exceptions=True)
            for offer_id, task in finished:
                _collection_done(offer_id, task)
        if _COLLECTING:
            await asyncio.gather(*tuple(_COLLECTING.values()), return_exceptions=True)
    await drain_stack_pricing()


async def drain_stack_pricing() -> None:
    """Stop collections, then wait for every stack pricing to finish (RFC 0016 A1).

    Shutdown sets a barrier before cancelling and awaiting active collections, so no collection can
    spawn a stack task after this drain observes the pricing registry. The collection cancellation is
    safe because each job commits incrementally and unfinished jobs are redriven on the next boot.
    ``drain_offers`` still waits for collections normally; this path is only the bounded shutdown drain.
    """
    _STACK_PRICING_DRAINING.add("shutdown")
    try:
        collections = tuple(_COLLECTING.items())
        for _, task in collections:
            task.cancel()
        if collections:
            await asyncio.gather(*(task for _, task in collections), return_exceptions=True)
            for offer_id, task in collections:
                _collection_done(offer_id, task)

        while _STACK_PRICING:
            finished = [(offer_id, task) for offer_id, task in _STACK_PRICING.items() if task.done()]
            for offer_id, task in finished:
                _stack_pricing_done(offer_id, task)
            if _STACK_PRICING:
                await asyncio.gather(*tuple(_STACK_PRICING.values()), return_exceptions=True)
    finally:
        _STACK_PRICING_DRAINING.discard("shutdown")


def _refuses_non_player(actor: str, offer_id: str) -> bool:
    """True, after answering it, when ``actor`` may not ask for a level-up offer (#879).

    Only ``player:<peer>`` levels up (``social.offer_withheld_kind``). The
    refusal is logged once per kind (``invention_gate``, source ``offer``) and
    answered with the empty, exhausted offer the game already releases and
    falls back to canned upgrades on, so it never waits out its listening
    window. No candidate is built, no job enqueued, no collection started.
    The answer is skipped, not stored, when another actor holds ``offer_id``
    (``link_service.mark_offer_ready``, #883); that sender then waits out its
    window.
    """
    kind = social.offer_withheld_kind(actor)
    if kind is None:
        return False
    invention_gate.log_withheld_once(invention_gate.SOURCE_OFFER, kind, actor, None)
    # A refusal carries no entries by construction, so ``exhausted`` is the literal, not ``offer_exhausted``.
    link_service.mark_offer_ready(offer_id, [], actor=actor, exhausted=True)
    return True


async def request_offer(session: AsyncSession, *, actor: str, level: int, offer_id: str, prefetch: bool) -> None:
    """Invent up to ``TOP_K_MOTIFS`` candidates for ``offer_id``, then collect them in the background.

    A player is the only actor served (#879). Any other actor is refused before
    the first read and answered exhausted (``_refuses_non_player``), so no
    candidate is built and no job enqueued for it. That answer is stored under
    the caller's ``offer_id`` only if no other actor holds that id: a sender
    that reuses another actor's pending ``offer_id`` is skipped and logged
    (``link_offer_skipped_held``, once per sender kind), so it cannot replace
    the owner's offer (#883). The refused sender then gets no frame and falls
    back to canned upgrades after the game's listening window.

    Safe to repeat. A second request for an ``offer_id`` that already has rows
    re-collects those rows rather than inventing a second set, which is what
    makes a prefetch followed by the real ask cost one round of model calls
    instead of two. A request for an ``offer_id`` whose choice is already
    resolved (``GRANTED``/``DECLINED``) is a true no-op -- the menu is closed,
    so there is nothing left to collect or deliver.
    """
    if _refuses_non_player(actor, offer_id):
        return
    existing = await _candidate_jobs(session, offer_id)
    if any(job.status in _RESOLVED_STATUSES for job in existing):
        return
    job_ids: list[UUID] = [job.id for job in existing]
    if not existing:
        client = invention_service.default_model_client(request_options=SKILL_MODEL_OPTIONS)
        # Defence in depth: the actor is a player here (#879), whose jobs are never
        # shed (#860). Were one shed anyway (logged and audited by the producer),
        # it is left out of the offer; if all are, the offer answers exhausted
        # through the ordinary empty-collection path.
        for crossing in await _candidate_crossings(session, actor, offer_id):
            try:
                job_ids.append(await invention_service.enqueue(session, crossing, client))
            except JobShedError:
                continue

    LOGGER.info(
        "offer_requested",
        extra={
            **get_logging_context(),
            "actor": actor,
            "offer_id": offer_id,
            "level": level,
            "prefetch": prefetch,
            "candidates": len(job_ids),
        },
    )
    _start_collection(offer_id, actor, job_ids, level)


async def resolve_offer_choice(
    session: AsyncSession, *, offer_id: str, skill_id: str | None, declined: bool, entry: EntryPick | None = None
) -> None:
    """Grant the candidate the player took and retire every other one that is not already terminal.

    ``entry`` carries the other two outcomes an ``offer_choice`` can name (RFC 0015): an
    ``evolve_id`` is handled by ``_resolve_evolve_pick`` and a ``fuse_ids`` by ``_resolve_fuse_pick``
    (A5), both after the already-resolved check. A decline or a candidate pick discards whatever
    entries the offer issued, since the offer is closed.

    An offer the player answered is closed, so no candidate may still be
    reachable afterwards: one left ``offered`` would be a skill the ledger
    could gain after the menu was dismissed, and one left ``queued`` or
    ``running`` would validate later and become exactly that.

    Locked per ``offer_id`` before the first read, because two resolutions can
    race the same offer -- a stale connection's resend against a fresh one --
    and each pick a *different* candidate to grant. The lock only has to cover
    the read that decides whether the offer is already resolved: a grant is
    visible to every later reader the instant it commits, so a second caller
    that acquires the lock after the first's commit always finds the resolved
    state and stops there, even though ``pg_advisory_xact_lock`` itself
    releases at that same commit rather than staying held for this whole call.

    Everything after the lock sits inside one ``try``/``finally`` so the
    function has a single exit as far as the transaction is concerned: the last
    statement commits, and the ``finally`` rolls back whatever is still open --
    an early return, an exception, or a branch whose own writes were all
    no-ops. The lock's lifetime *is* this transaction, so a path that ended
    without closing it would hold ``pg_advisory_xact_lock`` for the rest of the
    connection and block every later resolution on that socket. There were four
    such paths and one of them leaked; guarding the structure once is what stops
    the fifth from being written.
    """
    await _lock_offer(session, offer_id)
    try:
        candidates = await _candidate_jobs(session, offer_id)
        actor = candidates[0].actor if candidates else None
        pick_fields = _pick_fields(entry)

        if any(job.status in _RESOLVED_STATUSES for job in candidates):
            LOGGER.info(
                "offer_choice_already_resolved",
                extra={
                    **get_logging_context(),
                    "offer_id": offer_id,
                    "skill_id": skill_id,
                    "actor": actor,
                    **pick_fields,
                },
            )
            return

        if entry is not None and (entry.evolve_id is not None or entry.fuse_ids is not None):
            await _resolve_entry_pick(session, offer_id, candidates, entry)
            return

        offered = [job for job in candidates if job.status is JobStatus.OFFERED]
        chosen = None if declined else next((job for job in offered if job.skill_id == skill_id), None)
        if not declined and chosen is None:
            LOGGER.info(
                "offer_choice_unknown_skill",
                extra={
                    **get_logging_context(),
                    "offer_id": offer_id,
                    "skill_id": skill_id,
                    "actor": actor,
                    **pick_fields,
                },
            )
            return
        link_service.discard_issued_entries(offer_id)

        granted_skill_id: str | None = None
        grant_lost = False
        if chosen is not None:
            if await invention_service.grant_offer_candidate(session, chosen):
                granted_skill_id = chosen.skill_id
            else:
                grant_lost = True
                LOGGER.warning(
                    "offer_grant_lost",
                    extra={**get_logging_context(), "offer_id": offer_id, "skill_id": chosen.skill_id, "actor": actor},
                )

        losers = [
            job.id
            for job in candidates
            if job.status in RETIRABLE_STATUSES and (chosen is None or job.id != chosen.id or grant_lost)
        ]
        if losers:
            await invention_service.decline_offer_candidates(session, losers)

        LOGGER.info(
            "offer_resolved",
            extra={
                **get_logging_context(),
                "actor": actor,
                "offer_id": offer_id,
                "skill_id": granted_skill_id,
                "declined": declined,
                **pick_fields,
            },
        )
        await session.commit()
    finally:
        if session.in_transaction():
            await session.rollback()


def _pick_fields(entry: EntryPick | None) -> dict[str, object]:
    """The ``evolve_id`` and ``fuse_ids`` a pick named, as log extras: ``None`` beside a plain choice."""
    return {
        "evolve_id": None if entry is None else entry.evolve_id,
        "fuse_ids": None if entry is None else entry.fuse_ids,
    }


async def _resolve_entry_pick(
    session: AsyncSession, offer_id: str, candidates: Sequence[InventionJob], entry: EntryPick
) -> None:
    """Dispatch an entry pick: an ``evolve_id`` or a ``fuse_ids``.

    The contract allows exactly one of ``skill_id``, ``evolve_id``, ``fuse_ids`` or ``declined``
    (``contract/link_offer.py``), so the two arms never both apply.
    """
    if entry.evolve_id is not None:
        await _resolve_evolve_pick(session, offer_id, candidates, entry.evolve_id, entry.hosted_actors)
    elif entry.fuse_ids is not None:
        await _resolve_fuse_pick(session, offer_id, candidates, entry.fuse_ids, entry)


async def _vet_evolve_pick(
    session: AsyncSession, evolve_id: str, hosted_actors: frozenset[str]
) -> tuple[GrantedSkill | None, str | None]:
    """The held skill an evolve pick names and the reason it may not be evolved, if any: ``(row, reason)``.

    Reads only, so a refusal here consumes nothing. Eligibility is recomputed, uncapped, from
    the same definition the offer listed from (``evolvable_skill_ids``): the issued record settles
    whether the skill was *listed*, this settles whether it still *qualifies*. Refreshed from the
    row, because the link's session is connection-lived and its identity map may hold a copy the
    passive route has since stamped.
    """
    row = await session.get(GrantedSkill, evolve_id, populate_existing=True)
    if row is None:
        return None, "no_such_skill"
    if row.actor not in hosted_actors:
        return row, "not_hosted"
    if social.invention_withheld_kind(row.actor) is not None:
        return row, "withheld_actor"
    if row.id not in await skill_service.evolvable_skill_ids(session, row.actor):
        return row, "not_qualifying"
    return row, None


async def _resolve_evolve_pick(
    session: AsyncSession,
    offer_id: str,
    candidates: Sequence[InventionJob],
    evolve_id: str,
    hosted_actors: frozenset[str],
) -> None:
    """Act on an ``evolve_id`` pick: retire the menu's candidates and queue the picked skill's successor (RFC 0015 A4).

    Inside ``resolve_offer_choice``'s ``try``, so every exit here -- a refusal, a lost claim, a
    shed -- ends in its ``finally``. Check order: the vet (reads only), then the issued-entry claim
    (synchronous, so a concurrent resolver that wins it makes the other see ``not_issued``), then
    the writes. A refusal at either check leaves the record and the candidates untouched, so a
    legitimate pick on the same offer still works. The child is granted when its job lands; the
    parent is kept and stamped ``evolved_at``, as on the passive route.
    """
    row, reason = await _vet_evolve_pick(session, evolve_id, hosted_actors)
    if row is not None and reason is None:
        issued = link_service.claim_issued_entry(
            offer_id, actor=row.actor, kind=link_service.EntryKind.EVOLVE, entry=row.id
        )
        reason = None if issued else "not_issued"
    owner = None if row is None else row.actor
    if row is None or reason is not None:
        LOGGER.info(
            "offer_choice_unknown_skill",
            extra={
                **get_logging_context(),
                "offer_id": offer_id,
                "skill_id": None,
                "evolve_id": evolve_id,
                "actor": owner,
                "reason": reason,
            },
        )
        return

    losers = [job.id for job in candidates if job.status in RETIRABLE_STATUSES]
    if losers:
        await invention_service.decline_offer_candidates(session, losers)
    job_id = await invention_service.enqueue_picked_evolution(session, row, offer_id=offer_id)
    if job_id is None:
        LOGGER.warning(
            "offer_evolve_lost",
            extra={**get_logging_context(), "offer_id": offer_id, "actor": owner, "parent_skill_id": row.id},
        )
    else:
        LOGGER.info(
            "offer_evolve_enqueued",
            extra={
                **get_logging_context(),
                "offer_id": offer_id,
                "actor": owner,
                "parent_skill_id": row.id,
                "job_id": str(job_id),
            },
        )
    LOGGER.info(
        "offer_resolved",
        extra={
            **get_logging_context(),
            "actor": owner,
            "offer_id": offer_id,
            "skill_id": None,
            "declined": False,
            "evolve_id": evolve_id,
            "parent_skill_id": row.id,
        },
    )
    await session.commit()


async def _vet_fuse_pick(
    session: AsyncSession, fuse_ids: tuple[str, ...], entry: EntryPick
) -> tuple[str | None, tuple[GrantedSkill, GrantedSkill] | None, str | None]:
    """A fuse pick's ``(owner, pair, reason)``: the owner, the canonical ``(elder, younger)`` rows, the refusal.

    Reads only, so a refusal here consumes nothing. ``owner`` is ``None`` when either row is missing and
    otherwise the first row's actor; ``pair`` is set only when ``reason`` is ``None``. Both rows are
    refreshed (``populate_existing``): the link's session is connection-lived. Eligibility is recomputed
    through ``skill_pair_service.fusable_pair``, the definition the offer listed from, and returns the
    canonical order, so a pick in reverse order is accepted. The issued record settles whether the pair
    was *listed*; this settles whether it still *qualifies*.
    """
    first = await session.get(GrantedSkill, fuse_ids[0], populate_existing=True)
    second = await session.get(GrantedSkill, fuse_ids[1], populate_existing=True)
    if first is None or second is None:
        return None, None, "no_such_skill"
    owner = first.actor
    if first.actor != second.actor or owner not in entry.hosted_actors:
        return owner, None, "not_hosted"
    if social.invention_withheld_kind(owner) is not None:
        return owner, None, "withheld_actor"
    if not entry.reads_offer_entries:
        return owner, None, "not_declared"
    canonical = await skill_pair_service.fusable_pair(session, owner, first.id, second.id)
    if canonical is None:
        return owner, None, "not_qualifying"
    rows = {first.id: first, second.id: second}
    return owner, (rows[canonical[0]], rows[canonical[1]]), None


async def _resolve_fuse_pick(
    session: AsyncSession,
    offer_id: str,
    candidates: Sequence[InventionJob],
    fuse_ids: tuple[str, ...],
    entry: EntryPick,
) -> None:
    """Act on a ``fuse_ids`` pick: retire the menu's candidates and queue the fusion of the pair (RFC 0015 A5).

    The mirror of ``_resolve_evolve_pick``, inside ``resolve_offer_choice``'s ``try``. Check order: the
    vet (reads only), then the issued-entry claim (synchronous, so a concurrent resolver that wins it
    makes the other see ``not_issued``), then the writes. A refusal at either check leaves the record
    and the candidates untouched. The fused skill is granted when its job lands and both parents are
    deleted in that same grant; until then, and if the job fails or is rejected, both stay held.
    """
    owner, pair, reason = await _vet_fuse_pick(session, fuse_ids, entry)
    if pair is not None and reason is None:
        issued = link_service.claim_issued_entry(
            offer_id, actor=pair[0].actor, kind=link_service.EntryKind.FUSE, entry=(pair[0].id, pair[1].id)
        )
        reason = None if issued else "not_issued"
    if pair is None or reason is not None:
        LOGGER.info(
            "offer_choice_unknown_skill",
            extra={
                **get_logging_context(),
                "offer_id": offer_id,
                "skill_id": None,
                "evolve_id": None,
                "fuse_ids": fuse_ids,
                "actor": owner,
                "reason": reason,
            },
        )
        return

    elder, younger = pair
    losers = [job.id for job in candidates if job.status in RETIRABLE_STATUSES]
    if losers:
        await invention_service.decline_offer_candidates(session, losers)
    job_id = await invention_service.enqueue_fusion(session, elder, younger, offer_id=offer_id)
    fields = {
        "offer_id": offer_id,
        "actor": owner,
        "fuse_ids": (elder.id, younger.id),
        "elder_id": elder.id,
        "younger_id": younger.id,
    }
    if job_id is None:
        LOGGER.warning("offer_fuse_lost", extra={**get_logging_context(), **fields})
    else:
        LOGGER.info("offer_fuse_enqueued", extra={**get_logging_context(), **fields, "job_id": str(job_id)})
    LOGGER.info(
        "offer_resolved",
        extra={
            **get_logging_context(),
            "actor": owner,
            "offer_id": offer_id,
            "skill_id": None,
            "declined": False,
            "evolve_id": None,
            "fuse_ids": fuse_ids,
            "elder_id": elder.id,
            "younger_id": younger.id,
        },
    )
    await session.commit()


async def _lock_offer(session: AsyncSession, offer_id: str) -> None:
    """Block until any earlier resolution's transaction for this ``offer_id`` has committed.

    Transaction-scoped (``pg_advisory_xact_lock``), the same shape as
    ``_work``'s ``FOR UPDATE`` claim: the lock only has to protect the read
    that decides ownership of the choice, not the whole call.
    """
    await session.execute(select(func.pg_advisory_xact_lock(func.hashtext(offer_id))))


def _start_collection(offer_id: str, actor: str, job_ids: Sequence[UUID], level: int) -> None:
    """Watch this offer's candidates, unless a collection for it is already running.

    The guard is what keeps a prefetch and the real request from racing two
    deliveries of the same offer into the link.
    """
    if _STACK_PRICING_DRAINING:
        return
    running = _COLLECTING.get(offer_id)
    if running is not None and not running.done():
        return
    task = asyncio.create_task(_collect(offer_id, actor, list(job_ids), level))
    _COLLECTING[offer_id] = task
    _FLIGHTS[offer_id] = _Flight(actor=actor, job_ids=tuple(job_ids))
    task.add_done_callback(partial(_collection_done, offer_id))


def _start_stack_pricing(offer_id: str, actor: str, level: int, rows: Sequence[InventionJob]) -> None:
    """Price the offer's delivered candidates as an armed stack, detached, once at a time (RFC 0016 A1).

    Called as the last act of ``_collect``, after ``mark_offer_ready``, so the offer's ready-time is
    unchanged by construction; nothing awaits the task. ``rows`` is every row ``_collect`` read. A
    target is an ``offered`` row not yet priced (``stack_code`` NULL), with a real crossing (a seeded
    or redriven ``running`` row flipped to ``offered`` carries the column's ``{}`` default, which is
    skipped here so it logs nothing). A candidate demoted at the deadline is not a target: it was not
    ``offered`` when read, and its columns stay NULL. The crossing itself is built inside
    ``price_offer_stacks``'s per-candidate ``try``, so a malformed one is a logged failure.
    """
    if _STACK_PRICING_DRAINING:
        return
    running = _STACK_PRICING.get(offer_id)
    if running is not None and not running.done():
        return
    targets = [job for job in rows if job.status is JobStatus.OFFERED and job.stack_code is None and job.crossing_json]
    if not targets:
        return
    sibling_skill_ids = frozenset(job.skill_id for job in rows if job.skill_id)
    task = asyncio.create_task(stack.price_offer_stacks(actor, level, targets, sibling_skill_ids))
    _STACK_PRICING[offer_id] = task
    task.add_done_callback(partial(_stack_pricing_done, offer_id))


def _stack_pricing_done(offer_id: str, task: asyncio.Task[None]) -> None:
    """Forget a finished stack pricing, unless a later one for the same offer has registered since."""
    if _STACK_PRICING.get(offer_id) is task:
        del _STACK_PRICING[offer_id]


def _collection_done(offer_id: str, task: asyncio.Task[None]) -> None:
    """Forget a finished collection, unless a later one for the same offer has registered since.

    A done callback runs a loop turn after its task ends, and in between
    ``_start_collection`` may already have registered a fresh collection (the
    finished task reads as done). That one's entries are not this task's to drop.
    """
    if _COLLECTING.get(offer_id) is task:
        del _COLLECTING[offer_id]
        _FLIGHTS.pop(offer_id, None)


async def offer_statuses(actors: Iterable[str]) -> list[OfferStatusReport]:
    """Where each offer ``actors`` are still waiting on stands, for the link's ``offer_status`` reply (#687).

    Scoped to ``actors`` the way the offer drain is (#613). An offer with no
    candidate rows left to read, or whose choice is already made, is not
    reported; nor is one answered while its rows were being read, so a status
    never trails the answer it describes. One short session of its own, as
    ``_collect`` polls, never the link's connection-lived one; no DB touch at
    all when no hosted actor has an offer in flight.
    """
    hosted = set(actors)
    flights = {offer_id: flight for offer_id, flight in _FLIGHTS.items() if flight.actor in hosted and flight.job_ids}
    if not flights:
        return []
    async with db_session.async_session_maker() as session:
        statuses = dict(
            await _candidate_rows(session, [job_id for flight in flights.values() for job_id in flight.job_ids])
        )
    latency_ms = offer_progress.progress.latency_ms()
    reports = []
    for offer_id, flight in flights.items():
        if offer_id not in _FLIGHTS:
            continue
        rows = [(job_id, statuses[job_id]) for job_id in flight.job_ids if job_id in statuses]
        state = offer_progress.offer_state(rows, offer_progress.progress.phase, closed=_RESOLVED_STATUSES)
        if state is not None:
            reports.append(OfferStatusReport(offer_id=offer_id, state=state, latency_ms=latency_ms))
    return reports


async def _collect(offer_id: str, actor: str, job_ids: Sequence[UUID], level: int) -> None:
    """Wait for the candidates to settle, then hand the link whatever validated.

    The wait is bounded by the offer deadline (``settings.oracle_offer_deadline_s``,
    ``ORACLE_OFFER_DEADLINE_S``, default 55 s), read once per collection. A
    hard cap, not a hint, but not a wait either: collection answers the moment
    every candidate is terminal. The cap exists only to stop collecting for a
    menu nobody is still waiting on.

    A guaranteed cadence was the right goal pinned to the wrong number (#656).
    The player-facing bound is the game's listening window
    (``LISTENING_DEADLINE_MS`` in ``game/run/run_level_up.gd``, 60 s, polled
    for an ack every 2 s), so the default sits just under that rather than
    under typical model latency; the margin covers the game's poll and a round
    trip. At the old 15 s, one offer in eleven was delivered. An operator who
    raises the setting must raise the game's window too, to at least this
    value plus its poll headroom; nothing ties the two.

    The same setting is the slot-priority window in ``invention/model_slots.py``:
    one number, two clock anchors. The cap is measured from the start of
    ``_collect``; the window from the moment a candidate's ``_work`` queues for
    a model-call slot, after its claim and prompt build. The skew is that
    pre-slot prep time, and it is absorbed because this cap retires or demotes
    every unfinished candidate itself when it lapses. A live candidate takes
    the slot held back for offers (``ORACLE_OFFER_RESERVED_SLOTS``, #916) at
    once, so non-offer calls already in flight no longer delay the first one;
    a candidate can still wait behind another offer's call in flight, and,
    with the reserve set to 0, behind non-offer calls in flight and default
    waiters aged past the window, so the cap can lapse before any candidate
    started.

    The late-candidate rule, once the cap lapses with candidates unfinished:

    - Nothing delivered: the answer is ``exhausted`` and every unfinished
      candidate is retired to ``declined``. The game releases an offer id on
      ``exhausted``, so re-marking it ready later would be dropped unread. A
      retired candidate still waiting for a slot skips its call; one already
      inside its call lands as a ``declined`` straggler with its answer kept,
      and is never re-marked.
    - Some delivered (an ``evolve`` or ``fuse`` entry counts, RFC 0015 A4, A5): the rest are demoted, not
      retired, and stay reachable only as rows. Retiring one would make the player's pick of a delivered
      candidate read as already resolved. A demoted one that finishes lands
      ``offered``, unread, and the player's choice retires it.

    An ``exhausted`` frame lost before the game reads it -- the socket dropping
    at the send, or ``link_service.mark_offer_ready`` evicting it over
    ``MAX_PENDING_OFFERS`` (warning ``link_offer_dropped``), or
    ``link_service.mark_offer_ready`` skipping it because a different actor
    holds the same ``offer_id`` (warning ``link_offer_skipped_held``, #883) -- is not
    re-delivered: the request was acked before collection began so it is not
    replayed, and a repeat request finds the rows ``declined`` and does
    nothing. The game waits out its listening window and falls back to canned
    upgrades, the same outcome as an ``exhausted`` that arrived.

    A session per poll rather than one held open across the wait, matching
    ``run_job``'s discipline: the jobs are committing from tasks of their own,
    and a connection parked here for the deadline is a connection the pool
    cannot give them.

    After the wait, one read of the offer's rows is the single source for
    everything decided and logged: which candidates are delivered, which are
    unfinished (and so retired or demoted, per the late-candidate rule above),
    and the ``offer_collected`` event's counts. A second read could disagree
    with the first. ``candidates`` is the delivered skills; ``candidate_jobs``
    in the log is the row count, a different quantity.
    """
    started = time.monotonic()
    # D-WALL: the cap bounds a wait on downstream model calls, so it is measured on the wall clock.
    deadline = started + settings.oracle_offer_deadline_s
    deadline_hit = False
    while job_ids:
        async with db_session.async_session_maker() as session:
            statuses = await _candidate_statuses(session, job_ids)
        if all(status in TERMINAL_STATUSES for status in statuses):
            break
        if time.monotonic() >= deadline:
            deadline_hit = True
            break
        await asyncio.sleep(OFFER_POLL_INTERVAL_S)

    async with db_session.async_session_maker() as session:
        rows = await _candidate_jobs(session, offer_id)
    offered = [job for job in rows if job.status is JobStatus.OFFERED]
    candidates = [Skill.model_validate((job.response_json or {})["skill"]) for job in offered]
    unfinished_ids = [job.id for job in rows if job.status not in TERMINAL_STATUSES]
    deadline_hit = deadline_hit and bool(unfinished_ids)
    evolve = await _evolve_entries(offer_id, actor)
    fuse = await _fuse_entries(offer_id, actor)
    retired = (
        await _close_unfinished(offer_id, actor, unfinished_ids, delivered=bool(candidates or evolve or fuse))
        if deadline_hit
        else 0
    )

    exhausted = offer_exhausted(candidates, evolve, fuse)
    LOGGER.info(
        "offer_collected",
        extra={
            **get_logging_context(),
            "actor": actor,
            "offer_id": offer_id,
            "waited_s": round(time.monotonic() - started, 3),
            "candidate_jobs": len(rows),
            "ready": len(candidates),
            "unfinished": len(unfinished_ids),
            "retired": retired,
            "deadline_hit": deadline_hit,
            "evolve": len(evolve),
            "fuse": len(fuse),
            "exhausted": exhausted,
        },
    )
    if exhausted:
        LOGGER.info(
            "offer_exhausted",
            extra={
                **get_logging_context(),
                "actor": actor,
                "offer_id": offer_id,
                "job_ids": [str(job_id) for job_id in job_ids],
                "non_validated_count": len(job_ids),
            },
        )
    # No await between the two: an offer is never both answered and in flight.
    _FLIGHTS.pop(offer_id, None)
    link_service.mark_offer_ready(
        offer_id,
        candidates,
        actor=actor,
        exhausted=exhausted,
        entries=link_service.OfferEntries(evolve=tuple(evolve), fuse=tuple(fuse)),
    )
    _start_stack_pricing(offer_id, actor, level, rows)


async def _evolve_entries(offer_id: str, actor: str) -> list[str]:
    """The held skills the menu may offer for evolution, strongest first and capped like candidates (RFC 0015 A4).

    Read in a session of its own, after the rows, so it is the freshest answer under prefetch.
    In a ``try`` of its own like ``_close_unfinished``: this runs in the collection task, and a
    raise here would end it before ``mark_offer_ready``, leaving the game with no answer at all.
    A failed read lists nothing, which is the offer as it was before evolve entries existed.
    """
    try:
        async with db_session.async_session_maker() as session:
            return await skill_service.evolvable_skill_ids(session, actor, limit=MAX_OFFER_CANDIDATES)
    except Exception:
        LOGGER.exception("offer_evolve_failed", extra={**get_logging_context(), "actor": actor, "offer_id": offer_id})
        return []


async def _fuse_entries(offer_id: str, actor: str) -> list[tuple[str, str]]:
    """The ordered ``(elder, younger)`` pairs the menu may fuse, most-paired first and capped (RFC 0015 A5).

    The sibling of ``_evolve_entries``, with the same discipline: a session of its own, read after the
    rows, and a ``try`` of its own, because this runs in the collection task and a raise would end it
    before ``mark_offer_ready``. A failed read lists nothing, which is the offer as it was before
    fuse entries existed.
    """
    try:
        async with db_session.async_session_maker() as session:
            return await skill_pair_service.fusable_pairs(session, actor, limit=MAX_OFFER_CANDIDATES)
    except Exception:
        LOGGER.exception("offer_fuse_failed", extra={**get_logging_context(), "actor": actor, "offer_id": offer_id})
        return []


async def _close_unfinished(offer_id: str, actor: str, unfinished_ids: Sequence[UUID], *, delivered: bool) -> int:
    """Retire, or demote, the candidates an answer did not wait for. Returns how many were retired.

    Retired after an ``exhausted`` answer, demoted after a partial one (see the
    late-candidate rule in ``_collect``). In a session and a ``try`` of its own: this runs in
    the collection task, and a raise here would end it before
    ``mark_offer_ready``, leaving the game with no answer at all.
    """
    if not unfinished_ids:
        return 0
    retired = 0
    try:
        if delivered:
            invention_service.demote_offer_candidates(unfinished_ids)
        else:
            async with db_session.async_session_maker() as session:
                retired = await invention_service.decline_offer_candidates(session, unfinished_ids)
    except Exception:
        LOGGER.exception(
            "offer_retire_failed",
            extra={
                **get_logging_context(),
                "actor": actor,
                "offer_id": offer_id,
                "job_ids": [str(job_id) for job_id in unfinished_ids],
            },
        )
    return retired


async def _candidate_jobs(session: AsyncSession, offer_id: str) -> list[InventionJob]:
    result = await session.execute(
        select(InventionJob).where(col(InventionJob.offer_id) == offer_id).order_by(col(InventionJob.motif_id))
    )
    return list(result.scalars().all())


async def _candidate_statuses(session: AsyncSession, job_ids: Sequence[UUID]) -> list[JobStatus]:
    result = await session.execute(select(InventionJob.status).where(col(InventionJob.id).in_(job_ids)))
    return list(result.scalars().all())


async def _candidate_rows(session: AsyncSession, job_ids: Sequence[UUID]) -> list[tuple[UUID, JobStatus]]:
    """``_candidate_statuses`` with each status's job id beside it, for a per-offer split."""
    result = await session.execute(
        select(col(InventionJob.id), col(InventionJob.status)).where(col(InventionJob.id).in_(job_ids))
    )
    return [(job_id, status) for job_id, status in result.all()]


async def _candidate_crossings(session: AsyncSession, actor: str, offer_id: str) -> list[MotifCrossing]:
    """One synthetic crossing per candidate motif, tagged with the offer that asked.

    ``difficulty_tier`` is the lowest legal one for every candidate: the actor
    has not just done something hard, they have levelled up, and there is no
    triggering event to read a telegraph tier off. ``event_ids`` names the
    offer for the same reason -- the provenance has to say honestly that no
    events caused this.
    """
    return [
        MotifCrossing(
            actor=actor,
            motif_id=motif_id,
            score=score,
            difficulty_tier=invention_service.MIN_BALANCE_TIER,
            event_ids=(f"offer:{offer_id}",),
            offer_id=offer_id,
        )
        for motif_id, score in await _select_candidates(session, actor)
    ]


async def _select_candidates(session: AsyncSession, actor: str) -> list[tuple[str, float]]:
    """Which motifs to invent from, as ``(motif_id, score)`` pairs.

    The tracker first, through ``motifs.selection.select_candidates``: never a
    motif the actor already holds a skill from nor one suppressed as dominant
    (#862, ``invention.dominance``), one motif per primary verb, then
    the rest by rank (#773). Only when nothing eligible remains -- no tracker
    rows, or every one held or unresolvable -- does the verb fallback run, and
    it skips held motifs too. A binary switch, not a per-slot top-up: a fresh
    actor is the case the fallback exists for.
    """
    granted = await skill_service.held_motif_ids(session, actor)
    scores = await motif_tracker_service.scores_for(session, actor)
    index = await _motif_index(session)
    # #862: a motif whose latest verdicts were all dominant refusals is not worth one of the offer's slots, so
    # it is left out like a held one and the slot goes to the next-ranked motif. Only motifs the actor does not
    # hold are asked about. An offer whose every candidate is suppressed answers exhausted at once, instead of
    # after the deadline.
    dominant = await dominance.suppressed_motifs(session, set(scores) - granted)
    picked = select_candidates(scores, index, limit=TOP_K_MOTIFS, excluded=granted | dominant)
    if dominant:
        # Logged for what the policy changed, not for every suppressed tracker row: a motif that would not have
        # made the menu anyway (held, unresolvable, ranked past the top K) was never going to be asked about.
        would_have_picked = {m for m, _ in select_candidates(scores, index, limit=TOP_K_MOTIFS, excluded=granted)}
        for suppressed_id in sorted(would_have_picked & dominant):
            dominance.log_skipped(source=invention_gate.SOURCE_OFFER, actor=actor, motif_id=suppressed_id)
    if picked:
        return picked

    by_verb = _motifs_by_verb()
    verb_motifs = [
        by_verb.get(verb) for verb in await credit_service.top_verbs_by_use_count(session, actor, TOP_K_MOTIFS)
    ]
    # The fallback's own read, made only when the tracker gave nothing: a fresh actor is its case.
    fallback_dominant = await dominance.suppressed_motifs(
        session, {m for m in verb_motifs if m is not None and m not in granted}
    )
    seen: set[str] = set()
    for motif_id in verb_motifs:
        if motif_id is None or motif_id in seen or motif_id in granted:
            continue
        if motif_id in fallback_dominant:
            dominance.log_skipped(source=invention_gate.SOURCE_OFFER, actor=actor, motif_id=motif_id)
            continue
        seen.add(motif_id)
        picked.append((motif_id, 0.0))
    return picked


@cache
def _shipped_motifs_by_id() -> dict[str, AnyMotif]:
    return {compiled.motif.id: compiled.motif for compiled in load_shipped_motifs()}


async def _motif_index(session: AsyncSession) -> dict[str, AnyMotif]:
    """Every motif a tracker row can name: shipped, then active mined, by id."""
    mined = {compiled.motif.id: compiled.motif for compiled in await load_mined_motifs(session)}
    return {**mined, **_shipped_motifs_by_id()}


@cache
def _motifs_by_verb() -> dict[Verb, str]:
    """The first shipped motif, in id order, whose pattern names each verb.

    The fallback still has to hand the pipeline a real ``Motif`` document --
    ``build_prompt`` and ``resolve_motif`` are anchored on one, and forking
    them for a bare verb is exactly what this ticket rules out. Scanned rather
    than hand-authored so a new shipped motif is covered by shipping it.
    """
    by_verb: dict[Verb, str] = {}
    for compiled in load_shipped_motifs():
        for verb in _verbs_in(compiled.motif):
            by_verb.setdefault(verb, compiled.motif.id)
    return by_verb


def _verbs_in(motif: AnyMotif) -> set[Verb]:
    """Every verb one motif's pattern names, whichever of the four kinds it is."""
    match motif:
        case FrequencyMotif() | ContextMotif():
            return {motif.pattern.verb}
        case SequenceMotif() | SocialMotif():
            return {step.verb for step in motif.pattern.steps}
