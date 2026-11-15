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

A bravest's banked rite (RFC 0017 A5) rides the next offer as a guaranteed card.
Its rules live in ``rite_bank_service``; this module only wires them in: a fresh
build adopts it, a re-ask of a persisted offer tops it up (``_carry_rite``), the
deadline releases a rite still generating instead of retiring it, and a pick
holds back a rite the player was never shown (``_withhold_undelivered_rites``).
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
from isekai_oracle.contract.link_offer import (
    MAX_OFFER_CANDIDATES,
    OfferStatusState,
    offer_exhausted,
)
from isekai_oracle.contract.motif import ContextMotif, FrequencyMotif, SequenceMotif, SocialMotif
from isekai_oracle.core.config import settings
from isekai_oracle.core.logging import get_logging_context
from isekai_oracle.db import session as db_session
from isekai_oracle.domain import social
from isekai_oracle.domain.held_cap import held_cap
from isekai_oracle.domain.offer_evidence import offer_event_ids
from isekai_oracle.domain.offer_mix import plan_mix
from isekai_oracle.domain.upgrade_share import upgrade_share
from isekai_oracle.invention import dominance, offer_progress, stack
from isekai_oracle.invention import service as invention_service
from isekai_oracle.invention.admission import JobShedError
from isekai_oracle.invention.client import SKILL_MODEL_OPTIONS, ModelClient
from isekai_oracle.invention.service import SUPERSEDED_ERROR, FusionParentGoneError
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
    crossing_bank_service,
    invention_gate,
    link_service,
    offer_upgrade_service,
    rite_bank_service,
    run_service,
    skill_pair_service,
    skill_service,
    skill_xp_service,
)
from isekai_oracle.services.crossing_bank_service import BankedMotif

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

RITE_MIX_FIELD = "rite"
"""The ``offer_requested`` mix field for an RFC 0017 A5 rite."""


@dataclasses.dataclass(frozen=True)
class _Flight:
    """Whose offer a running collection is for, and which candidate rows it watches (#687)."""

    actor: str
    job_ids: tuple[UUID, ...]
    bare_entries: bool = True
    """The mode of the collection this record describes: ``True`` for a legacy socket (the pre-A4
    ``evolve`` and ``fuse`` entries are listed), ``False`` for an upgrade-capable one (RFC 0017 A4, R5)."""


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
    (``api/link.py``) passes it explicitly. ``reads_upgrades`` (RFC 0017 A4) is whether this socket's
    game reads upgrade candidates (``GameCapabilities.reads_upgrades``): a ``skill_id`` pick of an
    upgrade candidate from a socket that does not is refused before any write, as is one for an
    actor the socket does not host. Defaulted ``True`` like its sibling; ``api/link.py`` passes it.
    """

    hosted_actors: frozenset[str]
    evolve_id: str | None = None
    fuse_ids: tuple[str, ...] | None = None
    reads_offer_entries: bool = True
    reads_upgrades: bool = True


@dataclasses.dataclass(frozen=True)
class OfferAsk:
    """One ``offer_request`` as ``ask_offer`` serves it (RFC 0017 A4).

    A bundle because ``request_offer`` already has five parameters, the lint cap, and the socket's
    capability is a sixth. ``reads_upgrades`` is whether the asking socket's game reads upgrade
    candidates: such a socket gets the A4 shape (the held-cap mix of upgrades and new skills, no bare
    entries); any other gets the pre-A4 shape, new skills plus bare ``evolve``/``fuse`` entries.
    """

    actor: str
    level: int
    offer_id: str
    prefetch: bool
    reads_upgrades: bool = False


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
    """Wait for every collection to finish. For shutdown, and for tests that assert on one."""
    while _COLLECTING:
        finished = [(offer_id, task) for offer_id, task in _COLLECTING.items() if task.done()]
        if finished:
            await asyncio.gather(*(task for _, task in finished), return_exceptions=True)
            for offer_id, task in finished:
                _collection_done(offer_id, task)
        if _COLLECTING:
            await asyncio.gather(*tuple(_COLLECTING.values()), return_exceptions=True)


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
    """``ask_offer`` for a socket that does not read upgrade candidates: the pre-A4 offer shape."""
    await ask_offer(session, OfferAsk(actor=actor, level=level, offer_id=offer_id, prefetch=prefetch))


async def ask_offer(session: AsyncSession, ask: OfferAsk) -> None:
    """Invent up to ``TOP_K_MOTIFS`` candidates for ``ask.offer_id``, then collect them in the background.

    A player is the only actor served (#879). Any other actor is refused before
    the first read and answered exhausted (``_refuses_non_player``), so no
    candidate is built and no job enqueued for it. That answer is stored under
    the caller's ``offer_id`` only if no other actor holds that id: a sender
    that reuses another actor's pending ``offer_id`` is skipped and logged
    (``link_offer_skipped_held``, once per sender kind), so it cannot replace
    the owner's offer (#883). The refused sender then gets no frame and falls
    back to canned upgrades after the game's listening window.

    What is enqueued is ``_enqueue_offer_jobs``': new skills from the crossing bank
    for a socket that does not read upgrades, the held-cap mix of upgrades and new
    skills for one that does (RFC 0017 A4).

    Safe to repeat. A second request for an ``offer_id`` that already has rows
    re-collects those rows rather than inventing a second set, which is what
    makes a prefetch followed by the real ask cost one round of model calls
    instead of two. A request for an ``offer_id`` whose choice is already
    resolved (``GRANTED``/``DECLINED``) is a true no-op -- the menu is closed,
    so there is nothing left to collect or deliver.

    The first ask that makes an offer's rows also opens its skill XP (RFC 0017 A4,
    ``skill_xp_service.open_offer``): the ``required`` in force now is stamped on the
    body's state, and ``open_offer`` COMMITS whatever the session has pending. It runs
    after ``_enqueue_offer_jobs``, whose own commits have settled. A re-ask, the R7
    supersede path and an exhausted offer stamp nothing.
    """
    if _refuses_non_player(ask.actor, ask.offer_id):
        return
    existing = await _candidate_jobs(session, ask.offer_id)
    if _offer_closed(existing):
        return
    live = _live_jobs(existing)
    job_ids: list[UUID] = [job.id for job in live]
    mix: dict[str, object] = dict.fromkeys(_MIX_FIELDS)
    if not existing:
        job_ids, mix = await _enqueue_offer_jobs(session, ask)
        if job_ids:
            # The offer opens when its rows are first made (a prefetch included): the XP it will cost is
            # fixed here. An exhausted offer has no rows, so no record, and a re-ask finds the rows above.
            await skill_xp_service.open_offer(session, ask.actor, ask.offer_id)
    elif (
        # R7 (RFC 0017 A4): a legacy-mode build's rows cannot meet D-HELDCAP, so an upgrade-capable
        # ask that finds a running legacy collection cancels it, retires its rows, and builds the
        # mix fresh. The order is fixed: cancel, retire, build, then ``_start_collection`` (rule c).
        ask.reads_upgrades
        and live
        and not any(offer_upgrade_service.job_parents(job) for job in live)
        and _supersede_legacy_collection(ask.actor, ask.offer_id, existing)
    ):
        retired = await invention_service.decline_offer_candidates(
            session, rite_bank_service.without_rites(live), superseded=True, offer_id=ask.offer_id
        )
        LOGGER.info(
            "offer_collection_superseded",
            extra={
                **get_logging_context(),
                "actor": ask.actor,
                "offer_id": ask.offer_id,
                "retired": retired,
                "bare_entries": True,
            },
        )
        job_ids, mix = await _enqueue_offer_jobs(session, ask)
    else:
        job_ids, mix = await _carry_rite(session, ask, live, mix)

    LOGGER.info(
        "offer_requested",
        extra={
            **get_logging_context(),
            "actor": ask.actor,
            "offer_id": ask.offer_id,
            "level": ask.level,
            "prefetch": ask.prefetch,
            "candidates": len(job_ids),
            **mix,
        },
    )
    _start_collection(ask.offer_id, ask.actor, job_ids, ask.level, bare_entries=not ask.reads_upgrades)


_MIX_FIELDS = ("upgrades", "new", "held", "held_cap", "upgrade_share", RITE_MIX_FIELD)
"""The ``offer_requested`` fields the held-cap mix fills; ``None`` for a re-ask or a legacy socket's offer.

``rite`` is how many banked rites a build or a top-up added (RFC 0017 A5): ``None`` on a re-ask that changed nothing.
"""


async def _carry_rite(
    session: AsyncSession, ask: OfferAsk, live: Sequence[InventionJob], mix: dict[str, object]
) -> tuple[list[UUID], dict[str, object]]:
    """Top a banked rite up into an already-persisted offer, or return the offer as it is (RFC 0017 A5, R2).

    No database work when the offer already carries a rite or holds another actor's rows (the defended
    cross-actor reuse), so a repeat re-ask adds nothing; and only one plain read
    (``rite_bank_service.has_adoptable``) when no rite is banked, so a re-ask with nothing to add takes
    no lock and writes nothing, as before A5. Otherwise the offer is locked the way a pick
    locks it (``_lock_offer``) and re-read past the identity map, so a pick that closed it first leaves
    it untouched; the rite then stays banked for the next offer. A top-up stops the running
    collection, so ``ask_offer`` starts a fresh one over the new rows. Every exit ends the lock's
    transaction: a top-up commits it, a no-op commits it (nothing was written), and the ``finally``
    rolls back after an exception, so the advisory lock never outlives the call.
    """
    unchanged = [job.id for job in live]
    busy = frozenset(_COLLECTING)
    if (
        rite_bank_service.carries_rite(live)
        or any(job.actor != ask.actor for job in live)
        or not await rite_bank_service.has_adoptable(session, ask.actor, ask.offer_id, busy=busy)
    ):
        return unchanged, mix
    try:
        await _lock_offer(session, ask.offer_id)
        existing = await _candidate_jobs(session, ask.offer_id, fresh=True)
        topped = (
            None
            if _offer_closed(existing)
            else await rite_bank_service.top_up(session, ask.actor, ask.offer_id, _live_jobs(existing), busy)
        )
        if topped is None:
            # Nothing was written. Commit, not roll back, to end the lock's transaction: a rollback would
            # expire every row the caller's connection-lived session holds.
            await session.commit()
            return unchanged, mix
        # No await from the top-up's commit to ``ask_offer``'s ``_start_collection``: the restarted flight
        # must be registered before any pick can read ``_FLIGHTS``, or ``_withhold_undelivered_rites``
        # would miss the rite it lists.
        _stop_collection(ask.offer_id, ask.actor)
        return topped.job_ids, {**mix, RITE_MIX_FIELD: len(topped.rites)}
    finally:
        if session.in_transaction():
            await session.rollback()


async def _enqueue_offer_jobs(session: AsyncSession, ask: OfferAsk) -> tuple[list[UUID], dict[str, object]]:
    """Enqueue a fresh offer's candidate jobs: their ids, and the mix fields ``offer_requested`` logs.

    A socket that does not read upgrades gets the pre-A4 shape: new skills from the bank
    (``_select_candidates``, its verb fallback included), no held-cap logic and no upgrade job.
    One that does gets ``_enqueue_upgrade_offer``.

    Both first adopt the actor's banked rite (RFC 0017 A5, ``rite_bank_service.adopt_for_offer``),
    which takes one of the offer's slots whatever the held-cap mix; the rest of the offer is built in
    the remaining room, without the rite's motif and without the verb fallback.
    """
    client = invention_service.default_model_client(request_options=SKILL_MODEL_OPTIONS)
    rites = await rite_bank_service.adopt_for_offer(session, ask.actor, ask.offer_id, busy=frozenset(_COLLECTING))
    rite_ids = [rite.job_id for rite in rites]
    if not ask.reads_upgrades:
        picked = await _select_candidates(session, ask.actor, fallback=not rites)
        room = TOP_K_MOTIFS - len(rites)
        new_ids = await _enqueue_new_skills(session, ask, rite_bank_service.excluding(picked, rites)[:room], client)
        return [*rite_ids, *new_ids], {**dict.fromkeys(_MIX_FIELDS), "new": len(new_ids), RITE_MIX_FIELD: len(rites)}
    job_ids, mix = await _enqueue_upgrade_offer(session, ask, client, rites)
    return [*rite_ids, *job_ids], {**mix, RITE_MIX_FIELD: len(rites)}


async def _enqueue_upgrade_offer(
    session: AsyncSession, ask: OfferAsk, client: ModelClient, rites: Sequence[rite_bank_service.RiteCard]
) -> tuple[list[UUID], dict[str, object]]:
    """The A4 offer (proposals D-HELDCAP and D-OFFERGEN, not yet in ARCHITECTURE.md).

    ``held`` (every row the actor holds) against the held cap of the open run's deepest floor
    gives the share of upgrade cards (``domain.offer_mix.plan_mix``). Upgrades are enqueued in
    rotation order, a refused one skipped; new skills from the bank fill the rest; the verb
    fallback runs only when the offer would otherwise be empty and the body is below its cap. At or
    over the cap no new skill is offered, and with no upgrade either the offer answers exhausted at
    once, with no model call.

    ``rites`` (RFC 0017 A5) already hold one slot each, even at or over the cap (R1): the mix is
    planned over the remaining room, the rites' motifs are left out of the bank's new skills, and no
    verb fallback runs beside a rite. At the cap with no upgrade the offer is the rite alone.
    """
    actor, offer_id = ask.actor, ask.offer_id
    room = TOP_K_MOTIFS - len(rites)
    held = await skill_service.held_skill_count(session, actor)
    cap = held_cap(await run_service.deepest_floor_for_actor(session, settings.world_id, actor))
    options = offer_upgrade_service.rank(
        await offer_upgrade_service.list_upgrades(session, actor),
        await offer_upgrade_service.passed_on(session, actor, offer_id),
    )
    banked = rite_bank_service.excluding(await _select_candidates(session, actor, fallback=False), rites)
    mix = plan_mix(held, cap, limit=room, upgrades_available=len(options), news_available=len(banked))
    upgrade_ids = await offer_upgrade_service.enqueue_upgrades(
        session, offer_upgrade_service.UpgradeSlots(actor, offer_id, options, mix.upgrades), client
    )
    news = [] if held >= cap else banked[: room - len(upgrade_ids)]
    if not upgrade_ids and not news and held < cap and not rites:
        news = await _fallback_candidates(session, actor)
    new_ids = await _enqueue_new_skills(session, ask, news, client)
    return [*upgrade_ids, *new_ids], {
        "upgrades": len(upgrade_ids),
        "new": len(new_ids),
        "held": held,
        "held_cap": cap,
        "upgrade_share": upgrade_share(held, cap),
    }


async def _enqueue_new_skills(
    session: AsyncSession, ask: OfferAsk, picked: Sequence[BankedMotif], client: ModelClient
) -> list[UUID]:
    """Enqueue one new-skill candidate per picked motif, returning the job ids that were admitted.

    Defence in depth: the actor is a player here (#879), whose jobs are never shed (#860). Were one
    shed anyway (logged and audited by the producer), it is left out of the offer; if all are, the
    offer answers exhausted through the ordinary empty-collection path.
    """
    job_ids: list[UUID] = []
    for crossing in _candidate_crossings(ask.actor, ask.offer_id, picked):
        try:
            job_ids.append(await invention_service.enqueue(session, crossing, client))
        except JobShedError:
            continue
    return job_ids


async def resolve_offer_choice(
    session: AsyncSession, *, offer_id: str, skill_id: str | None, declined: bool, entry: EntryPick | None = None
) -> None:
    """Grant the candidate the player took and retire every other one that is not already terminal.

    ``entry`` carries the other two outcomes an ``offer_choice`` can name (RFC 0015): an
    ``evolve_id`` is handled by ``_resolve_evolve_pick`` and a ``fuse_ids`` by ``_resolve_fuse_pick``
    (A5), both after the already-resolved check. A decline or a candidate pick discards whatever
    entries the offer issued, since the offer is closed.

    A resolution spends the body's skill XP (RFC 0017 A4, #1140, ``_consume_skill_xp``): it
    takes the ``required`` as it stood when the offer opened (``ask_offer``), clamps ``earned``
    at 0, advances the ordinal, and marks the body's growth due. A decline, a granted pick and
    an entry pick that queued its child consume; a refusal, a lost claim, an unusable candidate
    and a lost entry do not. The consume runs after ``_grant``'s and the decline's own commits
    and is staged, so this function's final commit persists it. A replay returns at the
    already-resolved check before any write, so nothing consumes twice.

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

    A banked rite the player has not been shown (RFC 0017 A5) is held back before any arm runs
    (``_withhold_undelivered_rites``): it is released to the bank, uncommitted, and left out of the
    candidates every arm retires from, so a pick, a decline, an evolve or a fuse never consumes it.
    A proceeding arm commits the release; a refusal's rollback undoes it.
    """
    await _lock_offer(session, offer_id)
    try:
        candidates = await _candidate_jobs(session, offer_id)
        actor = candidates[0].actor if candidates else None
        pick_fields = _pick_fields(entry)

        if _offer_closed(candidates):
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

        candidates = await _withhold_undelivered_rites(session, offer_id, actor, candidates)
        if entry is not None and (entry.evolve_id is not None or entry.fuse_ids is not None):
            await _resolve_entry_pick(session, offer_id, candidates, entry)
            return

        offered = [job for job in candidates if job.status is JobStatus.OFFERED]
        chosen = None if declined else next((job for job in offered if job.skill_id == skill_id), None)
        refusal = "unknown" if not declined and chosen is None else _vet_upgrade_pick(chosen, entry)
        if refusal is not None:
            LOGGER.info(
                "offer_choice_unknown_skill",
                extra={
                    **get_logging_context(),
                    "offer_id": offer_id,
                    "skill_id": skill_id,
                    "actor": actor,
                    **pick_fields,
                    **({} if refusal == "unknown" else {"reason": refusal}),
                },
            )
            return

        granted_skill_id, stale = await _grant_chosen(session, offer_id, candidates, chosen)
        if stale:
            return
        link_service.discard_issued_entries(offer_id)
        consumption = None
        if chosen is None or granted_skill_id is not None:
            consumption = await _consume_skill_xp(session, actor, offer_id)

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
        if consumption is not None:
            skill_xp_service.log_consumed(consumption)
    finally:
        if session.in_transaction():
            await session.rollback()


async def _withhold_undelivered_rites(
    session: AsyncSession, offer_id: str, actor: str | None, candidates: Sequence[InventionJob]
) -> list[InventionJob]:
    """``candidates`` less any rite the player has not been shown, which is released to the bank (RFC 0017 A5).

    Undelivered is ``rite_bank_service.undelivered``: queued or running, or ``offered`` but still in
    this offer's registered flight, read here with no await after the caller's candidate read. The
    release is uncommitted and rides the resolution's own commit or rollback, so
    ``offer_rite_held_back`` is logged at detection and the row moves only if the pick proceeds.
    """
    flight = _FLIGHTS.get(offer_id)
    held = rite_bank_service.undelivered(candidates, () if flight is None else flight.job_ids)
    if not held:
        return list(candidates)
    try:
        await rite_bank_service.release(session, offer_id, held, commit=False)
    except Exception:
        await session.rollback()
        await rite_bank_service.mark_release_pending(session, offer_id, held)
        LOGGER.exception(
            "offer_rite_release_failed",
            extra={
                **get_logging_context(),
                "actor": actor,
                "offer_id": offer_id,
                "job_ids": [str(job_id) for job_id in held],
            },
        )
        raise
    LOGGER.info(
        "offer_rite_held_back",
        extra={
            **get_logging_context(),
            "actor": actor,
            "offer_id": offer_id,
            "job_ids": [str(job_id) for job_id in held],
        },
    )
    return [job for job in candidates if job.id not in held]


async def _consume_skill_xp(
    session: AsyncSession, actor: str | None, offer_id: str
) -> skill_xp_service.Consumption | None:
    """Spend the resolved offer's skill XP and mark the body's growth due (RFC 0017 A4, #1140).

    Staged, never committed: every caller commits right after, and that commit persists the
    consume and releases the ``run`` row lock (rank 7). It runs after the grant's and the
    decline's own commits, so a crash between the two loses this one consume and never
    doubles it. ``actor`` is ``None`` for an offer with no rows, which has nothing to consume.
    """
    if actor is None:
        return None
    consumption = await skill_xp_service.consume_offer(session, actor, offer_id)
    if consumption is not None:
        link_service.mark_actor_growth_due(actor)
    return consumption


def _vet_upgrade_pick(chosen: InventionJob | None, entry: EntryPick | None) -> str | None:
    """Why a ``skill_id`` pick of an upgrade candidate may not proceed on this socket, or ``None`` (RFC 0017 A4).

    Reads only, so a refusal consumes nothing and a legitimate pick afterwards still works. Only an
    upgrade candidate (a row naming parents) is vetted, and only when the link passed ``entry``:
    ``not_declared`` when the socket's game does not read upgrades (a game that never saw the
    upgrade must not have parents retired for it), ``not_hosted`` when it does not host the actor.
    """
    if chosen is None or entry is None or not offer_upgrade_service.job_parents(chosen):
        return None
    if not entry.reads_upgrades:
        return "not_declared"
    if chosen.actor not in entry.hosted_actors:
        return "not_hosted"
    return None


async def _grant_chosen(
    session: AsyncSession, offer_id: str, candidates: Sequence[InventionJob], chosen: InventionJob | None
) -> tuple[str | None, bool]:
    """Grant the chosen candidate and decline the rest: ``(granted skill id, stale)``.

    Every field read off a row is captured before the grant: a grant that finds a parent gone
    rolls the session back, which expires every ORM instance, and a read of one afterwards is a
    ``MissingGreenlet`` on an async session. Three outcomes:

    - Granted: the other retirable candidates are declined.
    - Claim lost (someone else resolved): every retirable candidate, the chosen one included, is
      declined as before, logged ``offer_grant_lost`` with ``reason`` ``claim_lost``.
    - Stale (``FusionParentGoneError``, an upgrade whose parent went since it was listed): only the
      chosen row is failed (``fail_stale_offer_candidate``) and the siblings stay ``offered``, so the
      offer is not closed and a sibling pick still grants; logged ``offer_grant_lost`` with
      ``reason`` ``parent_gone``. ``stale`` is True and nothing else is written.
    """
    retirable = [job.id for job in candidates if job.status in RETIRABLE_STATUSES]
    if chosen is None:
        if retirable:
            await invention_service.decline_offer_candidates(session, retirable, offer_id=offer_id)
        return None, False
    chosen_id, chosen_skill_id, actor = chosen.id, chosen.skill_id, chosen.actor
    losers = [job_id for job_id in retirable if job_id != chosen_id]
    fields = {**get_logging_context(), "offer_id": offer_id, "skill_id": chosen_skill_id, "actor": actor}
    try:
        granted = await invention_service.grant_offer_candidate(session, chosen)
    except FusionParentGoneError as gone:
        await invention_service.fail_stale_offer_candidate(session, chosen_id, gone.missing)
        LOGGER.warning("offer_grant_lost", extra={**fields, "reason": "parent_gone", "missing": list(gone.missing)})
        return None, True
    if not granted:
        LOGGER.warning("offer_grant_lost", extra={**fields, "reason": "claim_lost"})
        losers = retirable
    if losers:
        await invention_service.decline_offer_candidates(session, losers, offer_id=offer_id)
    return (chosen_skill_id if granted else None), False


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
    parent is kept and stamped ``evolved_at``, as the pre-A4 passive route did; this legacy path
    keeps its parent until B1 and the removal ticket (RFC 0017 A4, R4).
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
        await invention_service.decline_offer_candidates(session, losers, offer_id=offer_id)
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
    consumption = None if job_id is None else await _consume_skill_xp(session, owner, offer_id)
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
    if consumption is not None:
        skill_xp_service.log_consumed(consumption)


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
        await invention_service.decline_offer_candidates(session, losers, offer_id=offer_id)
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
    consumption = None if job_id is None else await _consume_skill_xp(session, owner, offer_id)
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
    if consumption is not None:
        skill_xp_service.log_consumed(consumption)


async def _lock_offer(session: AsyncSession, offer_id: str) -> None:
    """Block until any earlier resolution's transaction for this ``offer_id`` has committed.

    Transaction-scoped (``pg_advisory_xact_lock``), the same shape as
    ``_work``'s ``FOR UPDATE`` claim: the lock only has to protect the read
    that decides ownership of the choice, not the whole call.
    """
    await session.execute(select(func.pg_advisory_xact_lock(func.hashtext(offer_id))))


def _start_collection(offer_id: str, actor: str, job_ids: Sequence[UUID], level: int, *, bare_entries: bool) -> None:
    """Watch this offer's candidates, unless a collection for it is already running.

    The guard is what keeps a prefetch and the real request from racing two
    deliveries of the same offer into the link. ``bare_entries`` is whether the
    answer lists the pre-A4 ``evolve`` and ``fuse`` entries (``_collect``).
    """
    running = _COLLECTING.get(offer_id)
    if running is not None and not running.done():
        # Rule (c), RFC 0017 A4 (R5): an upgrade-capable ask replaces a running legacy-mode collection.
        # Anything else (same mode, or a legacy ask into an upgrade collection, or no flight record) is absorbed.
        flight = _FLIGHTS.get(offer_id)
        if flight is None or flight.actor != actor or not flight.bare_entries or bare_entries:
            return
        running.cancel()
    task = asyncio.create_task(_collect(offer_id, actor, list(job_ids), level, bare_entries=bare_entries))
    _COLLECTING[offer_id] = task
    _FLIGHTS[offer_id] = _Flight(actor=actor, job_ids=tuple(job_ids), bare_entries=bare_entries)
    task.add_done_callback(partial(_collection_done, offer_id))


def _stop_collection(offer_id: str, actor: str) -> None:
    """Cancel and unregister ``offer_id``'s running collection, so the next start watches new rows (RFC 0017 A5).

    For a re-ask that topped a rite into the offer: ``_start_collection`` would absorb a same-mode ask, and
    the running ``_collect`` watches the old ids. Synchronous, so nothing interleaves with the registry
    writes. A collection of another actor's is left alone. The cancelled task's ``_collection_done``
    finds a different task registered (or none) and drops nothing. A collection already answered and
    pricing is cancelled too; a later ``_collect`` re-prices a row with no stack columns.
    """
    running = _COLLECTING.get(offer_id)
    flight = _FLIGHTS.get(offer_id)
    if running is None or (flight is not None and flight.actor != actor):
        return
    del _COLLECTING[offer_id]
    _FLIGHTS.pop(offer_id, None)
    running.cancel()


def _supersede_legacy_collection(actor: str, offer_id: str, existing: Sequence[InventionJob]) -> bool:
    """Cancel the running legacy-mode collection for ``offer_id``, if there is one (R7, RFC 0017 A4).

    The registry check and the cancel share no await, so they cannot interleave with a
    replacement. The flight and every existing row must belong to the asking actor; otherwise
    this is the defended cross-actor reuse case and the request is absorbed. Only the cancel is
    requested here: the registry entries are replaced by ``_start_collection`` (rule c), and a
    cancelled ``_collect`` never reaches its own cleanup.
    Returns whether a collection was cancelled.
    """
    running = _COLLECTING.get(offer_id)
    flight = _FLIGHTS.get(offer_id)
    if (
        running is None
        or running.done()
        or flight is None
        or flight.actor != actor
        or any(job.actor != actor for job in existing)
        or not flight.bare_entries
    ):
        return False
    running.cancel()
    return True


def _superseded(job: InventionJob) -> bool:
    """Whether a candidate was retired by an R7 supersede rather than by a choice or a deadline."""
    return job.status is JobStatus.DECLINED and job.error == SUPERSEDED_ERROR


def _live_jobs(rows: Sequence[InventionJob]) -> list[InventionJob]:
    """The rows an offer's collection watches: every row except the superseded ones."""
    return [job for job in rows if not _superseded(job)]


def _offer_closed(rows: Sequence[InventionJob]) -> bool:
    """Whether a choice is already made for this offer: a grant, or a decline that was not a supersede."""
    return any(
        job.status is JobStatus.GRANTED or (job.status is JobStatus.DECLINED and not _superseded(job)) for job in rows
    )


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


async def _collect(offer_id: str, actor: str, job_ids: Sequence[UUID], level: int, *, bare_entries: bool) -> None:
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
    - A banked rite (RFC 0017 A5) is neither: one still generating is released back to the bank
      (``_release_rites``, a fresh marker), so the next offer carries it. ``offer_collected`` counts it
      in ``unfinished`` and in ``rites_released``.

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

    RFC 0017 A4: each delivered row becomes an ``OfferCandidate``
    (``offer_upgrade_service.candidate_from_job``), carrying ``upgrade`` when the
    row names parents. An upgrade whose parents no longer qualify is dropped and
    logged ``offer_upgrade_withdrawn`` (``still_deliverable``), so a short or
    exhausted offer leaves a trace; the row stays ``offered``. ``bare_entries``
    lists the pre-A4 ``evolve`` and ``fuse`` entries, for a socket that does not
    read upgrades; an upgrade-capable offer carries none. ``offer_collected``
    counts the delivered upgrades in ``upgrades``.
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
        offered = await offer_upgrade_service.still_deliverable(
            session, [job for job in rows if job.status is JobStatus.OFFERED]
        )
    candidates = [offer_upgrade_service.candidate_from_job(job) for job in offered]
    unfinished = [job for job in rows if job.status not in TERMINAL_STATUSES]
    deadline_hit = deadline_hit and bool(unfinished)
    # An upgrade-capable collection never runs the legacy bare-entry queries (not "call and discard", R5).
    if bare_entries:
        all_evolve, all_fuse = await _bare_entries(offer_id, actor)
    else:
        all_evolve, all_fuse = [], []
    evolve, fuse = all_evolve, all_fuse
    rite_ids = rite_bank_service.rite_ids(unfinished)
    retired, released = (
        await _settle_late(offer_id, actor, unfinished, delivered=bool(candidates or evolve or fuse))
        if deadline_hit
        else (0, 0)
    )
    if deadline_hit and rite_ids and released != len(rite_ids):
        LOGGER.warning(
            "offer_rite_collection_quarantined",
            extra={
                **get_logging_context(),
                "actor": actor,
                "offer_id": offer_id,
                "job_ids": [str(job_id) for job_id in sorted(rite_ids)],
            },
        )
        return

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
            "unfinished": len(unfinished),
            "retired": retired,
            "rites_released": released,
            "deadline_hit": deadline_hit,
            "upgrades": sum(1 for candidate in candidates if candidate.upgrade is not None),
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
        entries=link_service.OfferEntries(evolve=tuple(all_evolve), fuse=tuple(all_fuse)),
    )
    await _price_stacks(actor, level, offered)


async def _price_stacks(actor: str, level: int, rows: Sequence[InventionJob]) -> None:
    """Price the armed stack of each delivered candidate, inline, after the offer is ready (RFC 0016 A1).

    Awaited as the last act of ``_collect``, so the offer's ready-time is unchanged and the collection
    stays in ``_COLLECTING`` until pricing returns: a repeat request sees it and the shutdown drain
    covers it. Only an ``offered`` candidate with a crossing is priced; a demoted one keeps NULL columns.
    """
    targets = [job for job in rows if job.status is JobStatus.OFFERED and job.stack_code is None and job.crossing_json]
    if not targets:
        return
    sibling_skill_ids = frozenset(job.skill_id for job in rows if job.skill_id)
    await stack.price_offer_stacks(actor, level, targets, sibling_skill_ids)


async def _bare_entries(offer_id: str, actor: str) -> tuple[list[str], list[tuple[str, str]]]:
    """The pre-A4 ``evolve`` and ``fuse`` entries, for a socket that does not read upgrade candidates.

    Deprecated, not removed (contract/README): a build that lists ``offer_entries`` but not
    ``offer_upgrade`` still evolves and fuses through them until B1 and the removal ticket.
    """
    return await _evolve_entries(offer_id, actor), await _fuse_entries(offer_id, actor)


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


async def _settle_late(
    offer_id: str, actor: str, unfinished: Sequence[InventionJob], *, delivered: bool
) -> tuple[int, int]:
    """The late-candidate rule at the deadline: ``(retired, released)``.

    A banked rite still generating is released (``_release_rites``), never retired or demoted (RFC
    0017 A5); every other unfinished candidate goes to ``_close_unfinished`` as before.
    """
    rites = rite_bank_service.rite_ids(unfinished)
    retired = await _close_unfinished(
        offer_id, actor, [job.id for job in unfinished if job.id not in rites], delivered=delivered
    )
    return retired, await _release_rites(offer_id, actor, rites)


async def _release_rites(offer_id: str, actor: str, rite_ids: Iterable[UUID]) -> int:
    """Move the offer's unfinished rites back to the bank at the deadline. Returns how many moved.

    In a session and a ``try`` of its own, like ``_close_unfinished``: this runs in the collection task,
    and a raise here would end it before ``mark_offer_ready``. A failure leaves the rite under the
    offer, where the player's choice may retire it, and is logged ``offer_rite_release_failed``.
    """
    job_ids = sorted(rite_ids)
    if not job_ids:
        return 0
    fields = {
        **get_logging_context(),
        "actor": actor,
        "offer_id": offer_id,
        "job_ids": [str(job_id) for job_id in job_ids],
    }
    try:
        async with db_session.async_session_maker() as session:
            released = await rite_bank_service.release(session, offer_id, job_ids)
    except Exception:
        LOGGER.exception("offer_rite_release_failed", extra=fields)
        try:
            async with db_session.async_session_maker() as session:
                await rite_bank_service.mark_release_pending(session, offer_id, job_ids)
        except Exception:
            LOGGER.exception("offer_rite_release_quarantine_failed", extra=fields)
        return 0
    LOGGER.info("offer_rite_released", extra=fields)
    return released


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


async def _candidate_jobs(session: AsyncSession, offer_id: str, *, fresh: bool = False) -> list[InventionJob]:
    """Every row of ``offer_id`` by motif; ``fresh`` refreshes rows this session already holds (``_carry_rite``)."""
    statement = select(InventionJob).where(col(InventionJob.offer_id) == offer_id).order_by(col(InventionJob.motif_id))
    if fresh:
        statement = statement.execution_options(populate_existing=True)
    result = await session.execute(statement)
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


def _candidate_crossings(actor: str, offer_id: str, picked: Sequence[BankedMotif]) -> list[MotifCrossing]:
    """One synthetic crossing per picked motif, tagged with the offer that asked.

    The bank row's ``difficulty_tier`` and ``score`` ride the crossing (RFC 0017 A4), so the
    dominance key and the balance budget follow the tier the pattern was earned at; a verb
    fallback row carries ``MIN_BALANCE_TIER``. ``event_ids`` are the bank row's, the events that
    crossed it, or the offer itself (``offer_evidence.offer_event_ids``) when there are none.
    """
    return [
        MotifCrossing(
            actor=actor,
            motif_id=row.motif_id,
            score=row.score,
            difficulty_tier=row.difficulty_tier,
            event_ids=row.event_ids or offer_event_ids(offer_id),
            offer_id=offer_id,
        )
        for row in picked
    ]


async def _select_candidates(
    session: AsyncSession, actor: str, *, limit: int = TOP_K_MOTIFS, fallback: bool = True
) -> list[BankedMotif]:
    """Which motifs to invent new skills from: the best banked crossing per motif (RFC 0017 A4).

    The crossing bank first (``crossing_bank_service.best_banked``), through
    ``motifs.selection.select_candidates``: never a motif the actor already holds a skill from
    nor one suppressed as dominant at its banked tier (#862, #931, ``invention.dominance``),
    one motif per primary verb, then the rest by rank (#773). Only crossed patterns are
    candidates. When nothing eligible remains and ``fallback`` is set, the verb fallback runs
    (``_fallback_candidates``). A binary switch, not a per-slot top-up: a fresh actor is the
    case the fallback exists for.
    """
    granted = await skill_service.held_motif_ids(session, actor)
    banked = {row.motif_id: row for row in await crossing_bank_service.best_banked(session, actor)}
    scores = {motif_id: row.score for motif_id, row in banked.items()}
    index = await _motif_index(session)
    # #862, #931: a motif whose latest verdicts at its banked tier were all dominant refusals is not worth one of
    # the offer's slots, so it is left out like a held one and the slot goes to the next-ranked motif. Only motifs
    # the actor does not hold are asked about.
    suppressed = await dominance.suppressed_keys(
        session, {(motif_id, row.difficulty_tier) for motif_id, row in banked.items() if motif_id not in granted}
    )
    dominant = {motif_id for motif_id, _ in suppressed}
    picked = select_candidates(scores, index, limit=limit, excluded=granted | dominant)
    if dominant:
        # Logged for what the policy changed, not for every suppressed row: a motif that would not have made the
        # menu anyway (held, unresolvable, ranked past the top K) was never going to be asked about.
        would_have_picked = {m for m, _ in select_candidates(scores, index, limit=limit, excluded=granted)}
        for suppressed_id in sorted(would_have_picked & dominant):
            dominance.log_skipped(source=invention_gate.SOURCE_OFFER, actor=actor, motif_id=suppressed_id)
    if picked or not fallback:
        return [banked[motif_id] for motif_id, _ in picked]
    return await _fallback_candidates(session, actor, granted)


async def _fallback_candidates(
    session: AsyncSession, actor: str, granted: set[str] | None = None
) -> list[BankedMotif]:
    """The verb fallback: one shipped motif per top verb, at ``MIN_BALANCE_TIER`` and score 0, no evidence.

    It skips held motifs, and motifs suppressed as dominant at that tier, with a read of its own.
    """
    if granted is None:
        granted = await skill_service.held_motif_ids(session, actor)
    by_verb = _motifs_by_verb()
    verb_motifs = [
        by_verb.get(verb) for verb in await credit_service.top_verbs_by_use_count(session, actor, TOP_K_MOTIFS)
    ]
    tier = invention_service.MIN_BALANCE_TIER
    fallback_dominant = await dominance.suppressed_keys(
        session, {(m, tier) for m in verb_motifs if m is not None and m not in granted}
    )
    seen: set[str] = set()
    picked: list[BankedMotif] = []
    for motif_id in verb_motifs:
        if motif_id is None or motif_id in seen or motif_id in granted:
            continue
        if (motif_id, tier) in fallback_dominant:
            dominance.log_skipped(source=invention_gate.SOURCE_OFFER, actor=actor, motif_id=motif_id)
            continue
        seen.add(motif_id)
        picked.append(BankedMotif(motif_id=motif_id, score=0.0, difficulty_tier=tier, event_ids=()))
    return picked


@cache
def _shipped_motifs_by_id() -> dict[str, AnyMotif]:
    return {compiled.motif.id: compiled.motif for compiled in load_shipped_motifs()}


async def _motif_index(session: AsyncSession) -> dict[str, AnyMotif]:
    """Every motif a bank row can name: shipped, then active mined, by id."""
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
