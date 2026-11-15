"""The link's ingest pipeline and its grant-delivery bookkeeping (RFC 0001 C1).

Two responsibilities, both of which exist because nothing else owns them.

``ingest_events`` is the one place credit, motifs and the crossing bank run in
sequence. Each of the three already existed; none of them had a caller that ran
all three, so the ordering was nowhere written down. It is written here: credit
commits first because a crossing attributed to proficiency the database does
not have yet is a crossing the offer cannot rebuild, the motif engine runs
before the bank because a crossing is what the bank holds, and the bank runs
last of all (RFC 0017 A1, D-ONEDOOR, proposal, not yet in ARCHITECTURE.md): a
crossing banks a candidate and grants nothing, and nothing the bank adds can
abort a step that ran before it. After the bank's own commit, the banked
crossings accrue skill XP (RFC 0017 A2, proposal D-SKILLXP, not yet in
ARCHITECTURE.md, ``skill_xp_service``), best-effort in a SAVEPOINT and a commit
of its own, so a failed accrual costs only that XP and never the bank row.

The delivery state below is in-memory and lives as long as the process, which
matches the operator's scoping of ``seq`` to a sender's process lifetime. On a
restart the counter and the delivery maps empty out together, so the next
``hello`` looks like "nothing has been sent yet" and every skill granted to the
actors that ``hello`` names is resent at fresh seq numbers (#849). A body the
hello does not name waits for its own hello, though a grant that was never
dispatched is also carried by that body's next event reply. That is safe by
construction rather than by luck: the game applies a grant idempotently by
skill id, so over-resending after a restart costs exactly as little as
resending after a reconnect.

A grant is final only once the game is known to hold it whole (#786). For a
game whose latest ``hello`` declared ``grant_report`` that is an ``applied``
``grant_report`` from a connection hosting the actor, never an ack: an ack is
a cumulative received watermark and also covers a frame the game refused. For
any other game it is an ack, as before. Either way a dispatch the oracle
itself degraded (its mined document stripped by the capability gate, or a
``mined:`` trigger with no stored row) stays owed. Every item that stays owed
for a failure (``motif_stripped``, ``motif_unresolved``, ``refused``,
``unreported``) is tracked per ``(actor, skill_id)`` in
``ActorDelivery.attempts`` and resent only at a ``hello``, at most
``MAX_DEGRADED_HELLOS`` hello dispatches to a hosting connection; then it is
marked undeliverable with one WARNING and one counter increment. The
``GrantedSkill`` row is never touched, and nothing pins a watermark. A restart
empties the tracking and the counts with the rest of the delivery state.

A credited fire also decides whether its actor is owed a skills push
(``refresh.skills``, #784): when a skill's displayed percent moved or the skill
left zero, the actor is marked in ``pending_actor_skills``, and the reply drain
in ``api/link.py`` claims it for the actors its own socket hosts.
"""

from __future__ import annotations

import logging
from collections import Counter
from collections.abc import Callable, Iterable, Mapping, Sequence
from dataclasses import dataclass, field
from enum import StrEnum
from typing import NamedTuple
from uuid import UUID

from sqlalchemy import select
from sqlalchemy.ext.asyncio import AsyncSession
from sqlmodel import col

from isekai_oracle.contract.event import Event
from isekai_oracle.contract.link_report import GRANT_REPORT_APPLIED, GrantReportPayload
from isekai_oracle.contract.skill import Skill
from isekai_oracle.core.config import settings
from isekai_oracle.core.logging import get_logging_context
from isekai_oracle.core.metrics import link_grant_reports_total, link_grants_undeliverable_total
from isekai_oracle.domain import social
from isekai_oracle.domain.rounding import round_half_away_from_zero
from isekai_oracle.floors import curves, turn
from isekai_oracle.models.skill import GrantedSkill
from isekai_oracle.motifs.compiler import AnyMotif, CompiledMotif
from isekai_oracle.motifs.engine import MotifEngine, SkillFire
from isekai_oracle.motifs.loader import resolve_mined_motifs
from isekai_oracle.motifs.tracker import MotifCrossing

# The modules, not their names, for mining_service in particular: it imports
# this module back (it calls add_mined_motif when a motif activates), so the two
# form a cycle. Importing the module and resolving the attribute at call time is
# what makes that safe -- the same shape motifs/engine.py keeps for
# motif_tracker_service -- and it is also what lets a suite monkeypatch
# mining_service.maybe_schedule and have this module see the replacement.
from isekai_oracle.services import (
    credit_service,
    crossing_bank_service,
    invention_gate,
    mining_service,
    run_service,
    skill_pair_service,
    skill_service,
    skill_xp_service,
    teaching_service,
)

LOGGER = logging.getLogger(__name__)

LINK_CROSSING_SKIPPED_HELD = "link_crossing_skipped_held"
LINK_CROSSING_SKIP_REASON_HELD_MOTIF = "held_motif"

LINK_OFFER_SKIPPED_HELD = "link_offer_skipped_held"
LINK_OFFER_SKIP_REASON_HELD_BY_OTHER_ACTOR = "held_by_other_actor"

MAX_PENDING_OFFERS = 32
"""The most ready offers held for a connection that has not claimed them yet (#613).

A hello declares at most eight actors and the game keeps one live offer per
actor, so this is four times what a well-behaved game can have outstanding. It
exists because the owner of a held offer may never come back (a
``player:<peer_id>`` churns), and the oracle does not mint the ids it holds.
Eviction is oldest-first and logged, never silent.
"""

MAX_ISSUED_OFFERS = 32
"""The most offers whose issued entries are remembered for a pick (RFC 0015 A4).

A record is held from the offer being marked ready until a pick consumes it, a
re-mark replaces it, or an eviction drops it, so it outlives
``take_ready_offers`` and needs a cap of its own. The same value as
``MAX_PENDING_OFFERS``, for the same reason: four times what a well-behaved game
can have outstanding (a hello names at most eight actors, one live offer each).
Eviction is oldest-first and logged as ``link_offer_entries_dropped``.
"""


DEGRADED_MOTIF_STRIPPED = "motif_stripped"
"""A dispatch the capability gate sent without the mined document the oracle holds (``filter_grants``)."""
DEGRADED_MOTIF_UNRESOLVED = "motif_unresolved"
"""A dispatch of a ``mined:`` trigger whose stored row did not resolve, so it went without a document."""
REASON_REFUSED = "refused"
"""An item the game reported refused (``grant_report``, #786)."""
REASON_UNREPORTED = "unreported"
"""An item a ``grant_report``-capable game was sent and never reported on."""
DEGRADED_REASONS = frozenset({DEGRADED_MOTIF_STRIPPED, DEGRADED_MOTIF_UNRESOLVED})
"""The two reasons the oracle knows of itself; only these are retried after the cap, once the grant can go whole.

All four reason strings are oracle-internal, never contract: the closed set of
``reason`` values on ``link_grant_undeliverable`` and its counter.
"""

MAX_DEGRADED_HELLOS = 3
"""Hello dispatches to a hosting connection an item that stays owed for a failure may take (#786).

3 sends in total when its first dispatch is at a hello, 4 when it was on an
event or pick reply, which never counts. The next hello marks it undeliverable.
"""

REPORT_SETTLED = "settled"
REPORT_KEPT_OWED = "kept_owed"
REPORT_WRONG_HOST = "wrong_host"
REPORT_UNMATCHED = "unmatched"
REPORT_UNDECLARED = "undeclared"
"""The five dispositions of a ``grant_report``; the last three change nothing and log ``link_grant_report_ignored``."""
_IGNORED_DISPOSITIONS = frozenset({REPORT_WRONG_HOST, REPORT_UNMATCHED, REPORT_UNDECLARED})


@dataclass(frozen=True, slots=True)
class DispatchInfo:
    """What one dispatch was, fixed when it is written (#786).

    ``degraded`` is the oracle's own marker for a grant that went out without
    the document it holds (``DEGRADED_MOTIF_STRIPPED``,
    ``DEGRADED_MOTIF_UNRESOLVED``), or ``None``. ``awaiting_report`` is true
    when the receiving game declared ``grant_report``, so only its report can
    settle the dispatch. ``hello_attempt`` is true for a dispatch on the hello
    path to a connection that hosts the actor, the only kind the cap counts.
    """

    degraded: str | None = None
    awaiting_report: bool = False
    hello_attempt: bool = False


@dataclass(slots=True)
class GrantAttempts:
    """One ``(actor, skill_id)`` item's tracking (#786): its hello dispatches, why it is still owed, and the cap.

    Created once, at the item's first dispatch, and dropped when a complete
    dispatch of it is settled. ``reason`` is ``None`` until the item stays owed
    for a failure. ``undeliverable`` is the once-flag that guards the one
    WARNING and counter increment per item per process.
    """

    hello_resends: int = 0
    reason: str | None = None
    undeliverable: bool = False


@dataclass(slots=True)
class ActorDelivery:
    """What one actor's grants are still owed, and what has confirmed them.

    ``pending`` is keyed by the outbound seq the grant was dispatched at, so a
    cumulative ack can settle several at once. A skill leaves ``pending`` for
    ``sent_skill_ids`` only when that dispatch is confirmed -- by an ack
    covering its seq, or, for a dispatch to a game that declared
    ``grant_report``, only by an ``applied`` report (#786) -- and only when the
    dispatch was complete; never at dispatch, which is the whole point: a
    grant written into a socket that then died was never delivered, and the
    oracle has to be able to tell the difference.

    ``dispatches`` holds each pending seq's ``DispatchInfo``, with the same
    lifecycle as ``pending``. ``attempts`` holds each item's ``GrantAttempts``.
    Both are process-lifetime like the rest: a restart empties them and the
    counts with them.
    """

    pending: dict[int, str] = field(default_factory=dict)
    sent_skill_ids: set[str] = field(default_factory=set)
    dispatches: dict[int, DispatchInfo] = field(default_factory=dict)
    attempts: dict[str, GrantAttempts] = field(default_factory=dict)


class OwedGrant(NamedTuple):
    """One grant this link owes a game: the actor it belongs to, the skill, and its trigger's mined document.

    ``motif`` is set only when ``skill.trigger`` is a ``mined:`` id whose active
    ``mined_motif`` row resolved and compiled to a document of that same id
    (#781), so the game can evaluate a motif it has never seen; a shipped
    trigger carries none, and neither does a mined one that could not be
    resolved. The capability gate may still strip it (``filter_grants``). A
    NamedTuple, so index access and a two-field build keep working.

    ``degraded`` marks a grant that will go out without the document the oracle
    holds or should hold (#786): ``DEGRADED_MOTIF_UNRESOLVED`` from
    ``_grants``, ``DEGRADED_MOTIF_STRIPPED`` from the capability gate.

    ``retires`` names the two parents a fusion's grant replaces, ``(elder, younger)``
    (RFC 0015 A5). Derived from the granted job row on every ``_grants`` call, so a
    ``hello`` resend carries it every time, and empty for every other grant. The
    capability gate never strips it: a game that did not declare ``offer_entries``
    is not sent the grant at all (``LinkConnection.send_grants``), because the
    oracle has already deleted the parents.
    """

    actor: str
    skill: Skill
    motif: AnyMotif | None = None
    degraded: str | None = None
    retires: tuple[str, ...] = ()


class OfferEntries(NamedTuple):
    """The held skills the menu may evolve and the ordered ``[elder, younger]`` pairs it may fuse (RFC 0015 S4)."""

    evolve: tuple[str, ...] = ()
    fuse: tuple[tuple[str, str], ...] = ()


NO_OFFER_ENTRIES = OfferEntries()
"""An offer with neither entry list: a refusal, and a level-up with no held skill that may evolve."""


class EntryKind(StrEnum):
    """Which ``OfferEntries`` list a pick names."""

    EVOLVE = "evolve"
    FUSE = "fuse"


@dataclass(frozen=True, slots=True)
class IssuedEntries:
    """The entries the oracle listed on one offer, and the actor it listed them for (RFC 0015 A4).

    What a pick is checked against: ``take_ready_offers`` clears the offer itself
    on read, so this is held apart from ``OfferReady`` until a pick claims it.
    """

    actor: str
    entries: OfferEntries


class ShownRite(NamedTuple):
    """The bravest's rite one offer's frame showed as a card (RFC 0017 A5): its job and its skill."""

    job_id: UUID
    skill_id: str


@dataclass(frozen=True, slots=True)
class IssuedRite:
    """The rite an offer showed, and the actor it was shown to (RFC 0017 A5).

    A record, not ownership: the bank row stays the rite's only owner, and two offers may each
    hold one naming the same rite. A later pick or pass-on of ``offer_id`` is attributed only
    through this record, so a rite that landed after the frame is never consumed by it.
    """

    actor: str
    job_id: UUID
    skill_id: str


@dataclass(frozen=True, slots=True)
class OfferReady:
    """One level-up offer the oracle has finished collecting and nothing has carried yet.

    Owned by ``actor``, the one whose ``offer_request`` asked for it: only a
    connection that hosts that actor may carry it (#613).
    """

    offer_id: str
    actor: str
    candidates: tuple[Skill, ...]
    exhausted: bool
    evolve: tuple[str, ...] = ()
    fuse: tuple[tuple[str, str], ...] = ()


@dataclass(slots=True)
class _LinkState:
    """Process-lifetime link state, gathered so mutating it needs no ``global``."""

    engine: MotifEngine | None = None
    outbound_seq: int = 0
    delivery: dict[str, ActorDelivery] = field(default_factory=dict)
    pending_refresh: set[int] = field(default_factory=set)
    """Floors whose stored document has moved and whose refresh no connection has
    carried yet (C4). A set of floors rather than a per-actor map: a floor is a
    place, not a possession, and everyone standing on it needs the same news.
    """
    pending_offers: dict[str, OfferReady] = field(default_factory=dict)
    """Level-up offers collected but not yet carried (#141), by ``offer_id`` and
    oldest first. The ``offer`` frame still names no actor, only the ``offer_id``
    the game minted, but an offer is owned by the actor that requested it and is
    claimed only by a connection hosting that actor (#613): unlike a floor, a
    level-up is a possession. Bounded by ``MAX_PENDING_OFFERS``.
    """
    issued_entries: dict[str, IssuedEntries] = field(default_factory=dict)
    """The ``evolve`` and ``fuse`` entries listed on each offer, by ``offer_id`` and oldest
    first, from ``mark_offer_ready`` until a pick claims them (RFC 0015 A4). Apart from
    ``pending_offers`` because that clears on read and a pick comes later. Only an offer
    with entries has one. Bounded by ``MAX_ISSUED_OFFERS``, and lost to a restart like every
    other in-process offer record: a pick after one takes the game's canned fallback.
    """
    issued_rites: dict[str, IssuedRite] = field(default_factory=dict)
    """The bravest's rite each offer's frame showed (RFC 0017 A5), by ``offer_id`` and oldest
    first: ``offer_service._collect`` records it right after ``mark_offer_ready``. A
    rite-consuming resolution retains it as the terminal marker for a stale re-ask; the deprecated
    evolve and fuse arms discard it. A sibling of ``issued_entries`` with the same bound
    (``MAX_ISSUED_OFFERS``), the same ``reset()`` and the same restart behaviour: lost to a restart,
    after which a pick of the rite reads as unknown and nothing is consumed, so the rite rides the
    next offer.
    """
    offer_skip_kinds_logged: set[str] = field(default_factory=set)
    """The sender kinds (``social.ACTOR_KIND_*``, ``player`` included) whose
    ``link_offer_skipped_held`` line has been logged (#883), so a sender that
    keeps colliding with a held ``offer_id`` costs one line per kind and not one
    per mark. At most seven entries; cleared by ``reset()``.
    """
    pending_actor_growth: set[str] = field(default_factory=set)
    """Actors whose vitals moved and whose growth frame no connection has carried
    yet (A2). Keyed by actor rather than by floor, unlike ``pending_refresh``:
    growth is a possession, not a place. This is the *live* path only -- losing
    it to a restart costs nothing now that ``hello`` reconstructs persisted
    growth for the actors the connecting client names.
    """
    pending_actor_taunts: set[str] = field(default_factory=set)
    """Actors whose taunt was just stored and whose live push no connection has
    carried yet (D-TAUNT). A set of its own rather than a reuse of
    ``pending_actor_growth``: a taunt is sent once, never with the growth, and
    losing it to a restart costs only the live push -- ``hello`` resends the
    stored row.
    """
    pending_actor_skills: set[str] = field(default_factory=set)
    """Actors whose skills' proficiency moved enough to push and whose
    ``refresh.skills`` no connection has carried yet (#784). Claimed per socket,
    like the taunts, by the actors that socket hosts. Losing it to a restart
    costs only the live push: the next ``hello`` sends every hello actor's
    figures from Postgres.
    """


_STATE = _LinkState()


def configure(engine: MotifEngine) -> None:
    """Hand the link the same engine the lifespan seeded from Postgres.

    The engine holds every actor's sliding window in memory, so the link must
    use the one the lifespan restored rather than build a second, empty one --
    a fresh engine would silently reset every actor's progress toward a
    crossing on the first connection after a restart.
    """
    _STATE.engine = engine


def reset() -> None:
    """Drop every actor's delivery state, the pending refreshes, the outbound counter and the once-per-kind logs.

    Process-lifetime state has no other owner, so a test that needs a clean one
    has nowhere else to ask. ``invention_gate``'s dedupe set (#869) is cleared
    here too, so the one reset the integration suite runs covers it, as does
    the set of sender kinds whose held-offer skip was logged (#883).
    """
    invention_gate.reset()
    _STATE.delivery.clear()
    _STATE.pending_refresh.clear()
    _STATE.pending_offers.clear()
    _STATE.issued_entries.clear()
    _STATE.issued_rites.clear()
    _STATE.offer_skip_kinds_logged.clear()
    _STATE.pending_actor_growth.clear()
    _STATE.pending_actor_taunts.clear()
    _STATE.pending_actor_skills.clear()
    _STATE.outbound_seq = 0


def next_seq() -> int:
    """The next position in the oracle-to-game stream: monotonic, never restarted."""
    _STATE.outbound_seq += 1
    return _STATE.outbound_seq


def mark_refresh_due(floor: int) -> None:
    """Note that ``floor``'s stored document has moved and the game should re-read it.

    Recorded rather than pushed, because nothing pushes: the link only ever
    replies to an inbound frame (``api/link.py::_dispatch``), so delivery rides
    the next one -- the same shape ``_grants`` already uses for a grant nothing
    has carried yet. A backfill that lands while nobody is connected is
    therefore delivered on the next connection rather than lost.
    """
    _STATE.pending_refresh.add(floor)


def refreshes_due() -> list[int]:
    """Every floor still owed a refresh, shallowest first. Read-only; ``take_refreshes`` clears."""
    return sorted(_STATE.pending_refresh)


def take_refreshes() -> list[int]:
    """Every floor owed a refresh, claimed by the caller about to send them.

    Cleared on read rather than on acknowledgement, unlike a grant: re-reading a
    floor is idempotent and cheap, so a refresh lost to a dying socket costs one
    stale floor until the next backfill, while keeping them would resend the
    same refresh on every subsequent frame forever.
    """
    due = sorted(_STATE.pending_refresh)
    _STATE.pending_refresh.clear()
    return due


def mark_actor_growth_due(actor: str) -> None:
    """Note that ``actor``'s vitals moved and the game should be told (A2).

    Recorded rather than pushed, the same way a floor refresh is: the link only
    ever replies to an inbound frame, so the growth frame rides the next one.
    """
    _STATE.pending_actor_growth.add(actor)


def actor_growth_due() -> list[str]:
    """Every actor still owed a growth frame, in id order. Read-only; ``take_actor_growth`` clears."""
    return sorted(_STATE.pending_actor_growth)


def take_actor_growth() -> list[str]:
    """Every actor owed a growth frame, claimed by the caller about to send them.

    Cleared on read rather than on acknowledgement, like a refresh: vitals are
    an absolute value, so a frame lost to a dying socket is superseded by the
    next one rather than missed, and the following ``hello`` reconstructs the
    persisted figure regardless.
    """
    due = sorted(_STATE.pending_actor_growth)
    _STATE.pending_actor_growth.clear()
    return due


def mark_actor_taunt_due(actor: str) -> None:
    """Note that ``actor``'s taunt was just stored and a connected game should see it (D-TAUNT).

    Called from the taunt job's own background task, the way a backfill marks
    its floor due: the link only ever replies to an inbound frame, so the push
    rides the next one.
    """
    _STATE.pending_actor_taunts.add(actor)


def actor_taunt_due() -> list[str]:
    """Every actor still owed a taunt push, in id order. Read-only; ``take_actor_taunt_due`` clears."""
    return sorted(_STATE.pending_actor_taunts)


def take_actor_taunt_due(actors: Iterable[str] | None = None) -> list[str]:
    """Every actor owed a taunt push, claimed by the caller about to send them.

    When ``actors`` is supplied, only the matching actors are claimed. This is
    important because pending taunts belong to the connection that declared
    those actors in ``hello``, not to whichever socket happens to send the
    next frame. A push lost to a dying socket is not re-queued: ``hello``
    resends the stored taunt on the next connection, which is the only resend
    path.
    """
    due = sorted(_STATE.pending_actor_taunts if actors is None else _STATE.pending_actor_taunts.intersection(actors))
    _STATE.pending_actor_taunts.difference_update(due)
    return due


def mark_actor_skills_due(actor: str) -> None:
    """Note that ``actor``'s skills' proficiency should be pushed to a connected game (#784).

    Marked by a credited fire that moved a skill's displayed percent or took it
    off zero (``_mark_skills_due``), and by the post-ack sacrifice push when its
    send failed, so the next reply retries it.
    """
    _STATE.pending_actor_skills.add(actor)


def actor_skills_due() -> list[str]:
    """Every actor still owed a skills push, in id order. Read-only; ``take_actor_skills_due`` clears."""
    return sorted(_STATE.pending_actor_skills)


def take_actor_skills_due(actors: Iterable[str] | None = None) -> list[str]:
    """Every actor owed a skills push, claimed by the caller about to send them.

    Scoped by ``actors`` the way ``take_actor_taunt_due`` is: a skills push
    belongs to the connection that hosts the body, not to whichever socket
    sends the next frame. A push lost to a dying socket is not re-queued: the
    figures are absolute, so the next push or the next ``hello`` heals it.
    """
    due = sorted(_STATE.pending_actor_skills if actors is None else _STATE.pending_actor_skills.intersection(actors))
    _STATE.pending_actor_skills.difference_update(due)
    return due


def _proficiency_push_due(delta: skill_service.SkillProficiencyDelta) -> bool:
    """Whether one credited fire owes its actor a skills push (#784).

    Pushed when the displayed percent (``round_half_away_from_zero``, the
    game's ``roundi``) moved, or when the skill left zero. The second clause is
    D-SACRIFICE's: any skill above zero can pay, and the game gates on
    ``proficiency > 0.0`` with no tolerance, so its ledger must never read 0.0
    for a skill the oracle holds above zero. A drained row re-earns 0.5 only
    after dozens of fires, and the percent rule alone would push none of them.
    """
    before, after = delta.proficiency_before, delta.proficiency
    return round_half_away_from_zero(before) != round_half_away_from_zero(after) or before <= 0.0 < after


def _mark_skills_due(deltas: Sequence[skill_service.SkillProficiencyDelta]) -> None:
    """Mark each actor one of ``deltas`` owes a skills push (#784)."""
    for delta in deltas:
        if _proficiency_push_due(delta):
            mark_actor_skills_due(delta.actor)


def _log_offer_skip_once(held: OfferReady, sender: str) -> None:
    """Log ``link_offer_skipped_held`` for ``sender``'s kind, the first time that kind collides (#883)."""
    kind = social.offer_withheld_kind(sender) or social.ACTOR_KIND_PLAYER
    if kind in _STATE.offer_skip_kinds_logged:
        return
    _STATE.offer_skip_kinds_logged.add(kind)
    LOGGER.warning(
        LINK_OFFER_SKIPPED_HELD,
        extra={
            **get_logging_context(),
            "actor": sender,
            "held_actor": held.actor,
            "offer_id": held.offer_id,
            "actor_kind": kind,
            "reason": LINK_OFFER_SKIP_REASON_HELD_BY_OTHER_ACTOR,
        },
    )


def mark_offer_ready(
    offer_id: str,
    candidates: Sequence[Skill],
    *,
    actor: str,
    exhausted: bool,
    entries: OfferEntries = NO_OFFER_ENTRIES,
) -> None:
    """Note that ``offer_id``'s collection finished and ``actor``'s game should be told (#141).

    Recorded rather than pushed, the same way a refresh is: collection ends in a
    background task, and the link only ever replies to an inbound frame. An
    offer whose candidates landed while nobody was connected therefore reaches
    the next connection that hosts ``actor`` instead of being lost. While a game
    idles in a level-up menu the frame it replies to is the ``ack`` the game
    polls with (#609).

    Marking an id again replaces the held offer, since a replayed request
    re-collects the same rows; the newer answer wins and goes to the back.
    That holds for the same ``actor`` only. An id held by a different actor is
    left alone and the call is skipped (#883): the game routes an ``offer``
    frame by ``offer_id`` alone, so storing under a held id would hand the
    owner's menu another sender's answer. The skip is logged once per sender
    kind as ``link_offer_skipped_held``. A skipped call stores nothing (so its
    sender gets no frame) and evicts nothing. An offer already taken is no
    longer held, and its id is free for any actor.

    ``entries`` holds the held skills and ordered pairs the menu may evolve or
    fuse (RFC 0015 S4): ``offer_service._collect`` passes ``evolve`` (A4) and
    ``fuse`` (A5). A game that did not list ``offer_entries`` is sent the offer
    without them (``GameCapabilities.filter_candidates``). They are also
    recorded, on the stored branch only, so a later pick can be held to what was
    listed (``claim_issued_entry``); an offer with none leaves no record.
    """
    held = _STATE.pending_offers.get(offer_id)
    if held is not None and held.actor != actor:
        _log_offer_skip_once(held, actor)
        return
    _STATE.pending_offers.pop(offer_id, None)
    _STATE.pending_offers[offer_id] = OfferReady(
        offer_id=offer_id,
        actor=actor,
        candidates=tuple(candidates),
        exhausted=exhausted,
        evolve=entries.evolve,
        fuse=entries.fuse,
    )
    _record_issued(offer_id, actor, entries)
    while len(_STATE.pending_offers) > MAX_PENDING_OFFERS:
        evicted = _STATE.pending_offers.pop(next(iter(_STATE.pending_offers)))
        # An offer the game was never sent has nothing to pick.
        _STATE.issued_entries.pop(evicted.offer_id, None)
        _STATE.issued_rites.pop(evicted.offer_id, None)
        LOGGER.warning(
            "link_offer_dropped",
            extra={
                **get_logging_context(),
                "actor": evicted.actor,
                "offer_id": evicted.offer_id,
                "reason": "capacity",
                "held": len(_STATE.pending_offers),
            },
        )


def _record_issued(offer_id: str, actor: str, entries: OfferEntries) -> None:
    """Hold ``entries`` for ``offer_id`` until a pick claims them, replacing any earlier record."""
    record = None if entries == NO_OFFER_ENTRIES else IssuedEntries(actor=actor, entries=entries)
    _record_bounded(
        _STATE.issued_entries,
        offer_id,
        record,
        event="link_offer_entries_dropped",
        fields=lambda dropped_id, dropped: {
            "actor": dropped.actor,
            "offer_id": dropped_id,
            "reason": "capacity",
        },
    )


def _record_bounded[T](
    records: dict[str, T],
    offer_id: str,
    record: T | None,
    *,
    event: str,
    fields: Callable[[str, T], Mapping[str, object]],
) -> None:
    """Replace a bounded issued record and evict the oldest record when necessary."""
    records.pop(offer_id, None)
    if record is None:
        return
    records[offer_id] = record
    while len(records) > MAX_ISSUED_OFFERS:
        dropped_id = next(iter(records))
        dropped = records.pop(dropped_id)
        LOGGER.warning(
            event,
            extra={**get_logging_context(), **fields(dropped_id, dropped), "held": len(records)},
        )


def claim_issued_entry(offer_id: str, *, actor: str, kind: EntryKind, entry: str | tuple[str, str]) -> bool:
    """Consume the entries issued on ``offer_id`` if ``actor`` was issued ``entry`` of that ``kind``.

    ``False`` when nothing was issued for the offer (never listed, already
    claimed, discarded, evicted, or lost to a restart), when it was issued to a
    different actor, or when ``entry`` was not one of the listed. A refusal
    leaves the record, so a legitimate pick still works. A claim deletes the
    whole record, not just ``entry``: choosing an entry is the one pick, and a
    stale connection resending a different entry must not evolve a second
    skill from one level-up.

    No ``await``, so the check and the delete cannot interleave with another
    pick on the event loop; one oracle process serves one world (D-WHEEL).
    """
    issued = _STATE.issued_entries.get(offer_id)
    if issued is None or issued.actor != actor or entry not in getattr(issued.entries, kind):
        return False
    del _STATE.issued_entries[offer_id]
    return True


def issued_entry_actor(offer_id: str) -> str | None:
    """The actor ``offer_id``'s entries were issued to, or ``None`` when nothing is held. Consumes nothing.

    Read by the pick-time capability check (``LinkConnection.declared_offer_entries``): with no
    record the claim refuses the pick as ``not_issued`` anyway, so no capability read is needed.
    """
    issued = _STATE.issued_entries.get(offer_id)
    return None if issued is None else issued.actor


def discard_issued_entries(offer_id: str) -> None:
    """Forget ``offer_id``'s issued entries: the offer was resolved by something other than an entry pick."""
    _STATE.issued_entries.pop(offer_id, None)


def record_issued_rite(offer_id: str, actor: str, rite: ShownRite | None) -> None:
    """Record the rite ``offer_id``'s frame showed ``actor`` (RFC 0017 A5), replacing any earlier record.

    Called right after ``mark_offer_ready``, with no ``await`` between. ``rite`` ``None`` (a frame
    without the rite) clears the record. When the offer is held by another actor (the mark was
    skipped, #883) the call changes nothing: the owner's record stays. Over ``MAX_ISSUED_OFFERS``
    the oldest record is dropped and logged ``link_offer_rite_dropped``; its rite stays unconsumed
    and rides the next offer.
    """
    held = _STATE.pending_offers.get(offer_id)
    if held is not None and held.actor != actor:
        return
    record = None if rite is None else IssuedRite(actor=actor, job_id=rite.job_id, skill_id=rite.skill_id)
    _record_bounded(
        _STATE.issued_rites,
        offer_id,
        record,
        event="link_offer_rite_dropped",
        fields=lambda dropped_id, dropped: {
            "actor": dropped.actor,
            "offer_id": dropped_id,
            "job_id": str(dropped.job_id),
            "reason": "capacity",
        },
    )


def issued_rite(offer_id: str) -> IssuedRite | None:
    """The rite ``offer_id``'s frame showed, or ``None``. Consumes nothing."""
    return _STATE.issued_rites.get(offer_id)


def pending_offer_actor(offer_id: str) -> str | None:
    """The actor whose ready frame still owns ``offer_id``, or ``None``."""
    ready = _STATE.pending_offers.get(offer_id)
    return None if ready is None else ready.actor


def discard_issued_rite(offer_id: str, expected: IssuedRite | None = None) -> None:
    """Forget the rite ``offer_id`` showed, if it is still ``expected``.

    With no expected record this keeps the original unconditional cleanup behavior. Callers
    resolving an offer pass the record they observed so a later collection that reused the same
    ``offer_id`` cannot have its newer record erased.
    """
    current = _STATE.issued_rites.get(offer_id)
    if current is not None and (expected is None or current == expected):
        _STATE.issued_rites.pop(offer_id, None)


def take_ready_offers(actors: Iterable[str]) -> list[OfferReady]:
    """The collected offers owned by ``actors``, claimed by the caller about to send them.

    Only the offers whose requester the caller hosts are claimed; the rest wait
    for their own connection rather than riding whichever socket spoke next
    (#613). ``actors`` is required: an unscoped drain is the bug this replaced.

    Cleared on read rather than on acknowledgement, like a refresh and unlike a
    grant: an offer the player never saw is one they re-request, and the
    candidate rows it names are still there to re-collect from. Read by the
    reply to an event, a hello, an offer frame or a polling ``ack`` (#609).
    """
    owned = frozenset(actors)
    ready = [offer for offer in _STATE.pending_offers.values() if offer.actor in owned]
    for offer in ready:
        del _STATE.pending_offers[offer.offer_id]
    return ready


def record_dispatch(actor: str, seq: int, skill_id: str, dispatch: DispatchInfo | None = None) -> None:
    """Note that ``skill_id`` went out at ``seq``, still unconfirmed, as ``dispatch`` describes.

    A resend supersedes its own earlier dispatch: the old seq is dropped, so a
    late ack covering it cannot mark delivered a skill whose newer frame is
    still waiting to be confirmed.

    Called only for an ``actor`` the dispatching connection hosts
    (``LinkConnection.send_grants`` withholds the rest), so the per-item attempt
    counter (#786) lives here: a dispatch counted is a dispatch to a socket
    that hosts the body. A hello dispatch increments it, after the frame was
    written; a degraded one sets the item's ``reason`` to its marker, and a
    complete one leaves the reason as it is. ``dispatch`` defaults to a plain
    ack-mode dispatch.
    """
    info = DispatchInfo() if dispatch is None else dispatch
    delivery = _delivery_for(actor)
    for existing, existing_id in list(delivery.pending.items()):
        if existing_id == skill_id:
            del delivery.pending[existing]
            delivery.dispatches.pop(existing, None)
    delivery.pending[seq] = skill_id
    delivery.dispatches[seq] = info
    attempts = delivery.attempts.setdefault(skill_id, GrantAttempts())
    if info.hello_attempt:
        attempts.hello_resends += 1
    if info.degraded is not None:
        attempts.reason = info.degraded
    LOGGER.info(
        "link_grant_dispatched",
        extra={
            **get_logging_context(),
            "actor": actor,
            "skill_id": skill_id,
            "seq": seq,
            "degraded": info.degraded,
            "awaiting_report": info.awaiting_report,
        },
    )


def apply_ack(watermark: int, actors: Iterable[str]) -> None:
    """Settle every grant dispatched to ``actors`` at or below ``watermark``, unless it awaits a report.

    Cumulative over the actors given. The outbound seq is a property of the
    direction, one process-wide counter shared by every socket, so a watermark
    from one connection also covers seqs that went to another connection for a
    different body. It may only settle the actors its sender hosts, which is why
    ``actors`` is required: a global sweep is the bug it exists to prevent.

    An ack is a received watermark, not an applied one (#786): it also covers a
    frame the game refused. So a dispatch to a game that declared
    ``grant_report`` is skipped and stays pending for its report, and a
    degraded dispatch is settled without becoming final (``_settle``).
    """
    for actor in sorted(set(actors)):
        delivery = _STATE.delivery.get(actor)
        if delivery is None:
            continue
        for seq in sorted(seq for seq in delivery.pending if seq <= watermark):
            if _dispatch_of(delivery, seq).awaiting_report:
                continue
            _settle(actor, delivery, seq, via="ack", watermark=watermark)


def _dispatch_of(delivery: ActorDelivery, seq: int) -> DispatchInfo:
    return delivery.dispatches.get(seq) or DispatchInfo()


def _settle(actor: str, delivery: ActorDelivery, seq: int, *, via: str, watermark: int | None) -> DispatchInfo:
    """Confirm the dispatch at ``seq``: a complete one is final, a degraded one stays owed (#786).

    Shared by an ack (``via="ack"``) and an applied report (``via="report"``,
    no watermark). A complete dispatch moves the skill into
    ``sent_skill_ids`` and drops its tracking; a degraded one leaves the skill
    owed with its marker as the item's reason, to be resent at a hello.
    """
    skill_id = delivery.pending.pop(seq)
    info = delivery.dispatches.pop(seq, None) or DispatchInfo()
    if info.degraded is None:
        delivery.sent_skill_ids.add(skill_id)
        delivery.attempts.pop(skill_id, None)
    else:
        delivery.attempts.setdefault(skill_id, GrantAttempts()).reason = info.degraded
    LOGGER.info(
        "link_grant_confirmed",
        extra={
            **get_logging_context(),
            "actor": actor,
            "skill_id": skill_id,
            "watermark": watermark,
            "via": via,
            "degraded": info.degraded,
        },
    )
    return info


def _at_cap(delivery: ActorDelivery, skill_id: str) -> bool:
    """Whether the item is undeliverable, or owed for a failure with ``MAX_DEGRADED_HELLOS`` hello dispatches spent.

    The one threshold comparison, pure: ``grant_send_allowed`` blocks on it, and
    ``_grants`` reads it to stop warning about an item at the cap.
    """
    attempts = delivery.attempts.get(skill_id)
    if attempts is None:
        return False
    return attempts.undeliverable or (attempts.reason is not None and attempts.hello_resends >= MAX_DEGRADED_HELLOS)


def grant_send_allowed(actor: str, skill_id: str, degraded: str | None) -> bool:
    """Whether ``send_grants`` may dispatch this grant now; the only place an item becomes undeliverable (#786).

    Called for each grant that survived the hosted-actor filter and the
    capability gate, immediately before the send, because it has side effects:
    a pending dispatch still awaiting a report it never got flags the item
    ``unreported`` (a degraded dispatch keeps its own reason), and the first
    call at the cap sets ``undeliverable``, logs ``link_grant_undeliverable``
    once at WARNING and counts it. An undeliverable item is sent again only
    when its reason is one the oracle knows of itself and the grant can now go
    whole (``degraded is None``); a ``refused`` or ``unreported`` one waits for
    a restart.
    """
    delivery = _delivery_for(actor)
    attempts = delivery.attempts.get(skill_id)
    if attempts is None:
        return True
    if _lost_a_report(delivery, skill_id):
        attempts.reason = REASON_UNREPORTED
    if attempts.undeliverable:
        return attempts.reason in DEGRADED_REASONS and degraded is None
    if not _at_cap(delivery, skill_id):
        return True
    attempts.undeliverable = True
    reason = attempts.reason or REASON_UNREPORTED
    LOGGER.warning(
        "link_grant_undeliverable",
        extra={
            **get_logging_context(),
            "actor": actor,
            "skill_id": skill_id,
            "reason": reason,
            "hello_resends": attempts.hello_resends,
        },
    )
    link_grants_undeliverable_total.labels(world=settings.world_id, reason=reason).inc()
    return False


def _lost_a_report(delivery: ActorDelivery, skill_id: str) -> bool:
    """Whether a complete dispatch of ``skill_id`` is still pending on a report that never came."""
    return any(
        pending_id == skill_id
        and _dispatch_of(delivery, seq).awaiting_report
        and _dispatch_of(delivery, seq).degraded is None
        for seq, pending_id in delivery.pending.items()
    )


def apply_grant_report(report: GrantReportPayload, *, hosted: bool, declared: bool) -> str:
    """Apply one ``grant_report`` (#786) and return its disposition; every call counts once and logs one line.

    ``declared`` is whether the reporting socket's latest hello listed
    ``grant_report``, and ``hosted`` whether that connection hosts
    ``report.actor``. The report is matched on ``(actor, skill_id,
    grant_seq)`` against the pending dispatch it names, which must be awaiting
    a report: anything else (a replay, a superseded dispatch, an oracle
    restart, an ack-mode dispatch) is ``unmatched``. Only a matched report from
    a hosting connection acts: ``applied`` settles the dispatch (``settled``,
    or ``kept_owed`` for a degraded one) and ``refused`` keeps the item owed for
    a complete resend at the next hello (``kept_owed``, ``link_grant_refused``).
    """
    delivery = _STATE.delivery.get(report.actor)
    if not declared:
        disposition = REPORT_UNDECLARED
    elif delivery is None or not _awaits(delivery, report):
        disposition = REPORT_UNMATCHED
    elif not hosted:
        disposition = REPORT_WRONG_HOST
    elif report.outcome == GRANT_REPORT_APPLIED:
        info = _settle(report.actor, delivery, report.grant_seq, via="report", watermark=None)
        disposition = REPORT_SETTLED if info.degraded is None else REPORT_KEPT_OWED
    else:
        disposition = _refuse(delivery, report)
    if disposition in _IGNORED_DISPOSITIONS:
        LOGGER.info(
            "link_grant_report_ignored",
            extra={
                **get_logging_context(),
                "actor": report.actor,
                "skill_id": report.skill_id,
                "grant_seq": report.grant_seq,
                "outcome": report.outcome,
                "disposition": disposition,
            },
        )
    link_grant_reports_total.labels(world=settings.world_id, outcome=report.outcome, disposition=disposition).inc()
    return disposition


def _awaits(delivery: ActorDelivery, report: GrantReportPayload) -> bool:
    return (
        delivery.pending.get(report.grant_seq) == report.skill_id
        and _dispatch_of(delivery, report.grant_seq).awaiting_report
    )


def _refuse(delivery: ActorDelivery, report: GrantReportPayload) -> str:
    """A matched, hosted refusal: drop the dispatch and keep the item owed as ``refused``; its count is unchanged."""
    delivery.pending.pop(report.grant_seq)
    delivery.dispatches.pop(report.grant_seq, None)
    attempts = delivery.attempts.setdefault(report.skill_id, GrantAttempts())
    attempts.reason = REASON_REFUSED
    LOGGER.warning(
        "link_grant_refused",
        extra={
            **get_logging_context(),
            "actor": report.actor,
            "skill_id": report.skill_id,
            "grant_seq": report.grant_seq,
            "reason": report.reason,
            "hello_resends": attempts.hello_resends,
        },
    )
    return REPORT_KEPT_OWED


async def ingest_events(session: AsyncSession, events: Sequence[Event]) -> list[OwedGrant]:
    """Credit, detect, count skill pairs, bank last -- then report the grants this link has yet to dispatch.

    The returned grants are the ones no frame has carried yet, so a caller can
    write each one straight out. Grants a frame already carried but no ack has
    covered are deliberately *not* returned here: resending those is ``hello``'s
    job, on a connection that can actually be believed.
    """
    if not events:
        return []

    deltas, vital_credited_actors = await credit_service.ingest(session, list(events))
    for grown in vital_credited_actors:
        mark_actor_growth_due(grown)
    # MotifEngine.ingest_batch has no event-id idempotency of its own -- it
    # unconditionally folds every event it's given into the sliding window and
    # the tracker score. The link buffer guarantees at-least-once delivery, so
    # an ordinary reconnect replays an event credit_service.ingest already
    # claimed; feeding it to the engine again would double-count it into a
    # crossing. Restrict to the events credit_service actually credited,
    # matching by consumed count rather than set membership -- a set test
    # would let both halves of a within-batch duplicate id through even
    # though credit_service.ingest only credited one of them.
    credited_id_counts = Counter(delta.event_id for delta in deltas)
    credited_events = []
    for event in events:
        if credited_id_counts.get(event.id, 0) > 0:
            credited_events.append(event)
            credited_id_counts[event.id] -= 1
    # The run's record (RFC 0010 D-MEMORY), folded from exactly the
    # events this call newly claimed -- the ledger is what keeps a replay from
    # counting twice. Here, before the engine, teaching and fires, because the
    # claim is already committed: a later step failing must not lose a fold
    # the replay can never redo. It takes no session of ours and never raises.
    await run_service.fold_events(settings.world_id, credited_events)
    # Sorted here too, not just inside ingest_batch (engine.py:231): a reconnect can replay a
    # buffered batch whose t_ticks values are older than what a prior call already folded (#105), and
    # ingest_batch's own sort only orders *this* batch -- it cannot fix disorder across separate
    # calls. Making the ordering contract explicit at the ingestion boundary, even though it is
    # redundant with ingest_batch's sort for a single call. Sorted into a copy, not in place --
    # the teaching and skill-fire loops below reuse credited_events and are order-sensitive
    # themselves (credit_fires' dormancy multiplier and evolution-attribution rely on this
    # batch's original arrival order, not t_ticks order).
    # The crossings are computed here, from the same fold, but banked last (below): the engine has
    # already persisted and latched them, and nothing the bank does may abort the steps between.
    crossings = await _require_engine().ingest_batch(session, sorted(credited_events, key=lambda event: event.t_ticks))
    # A fourth step on the same events: a social break is not a motif crossing,
    # it is a body giving in, and only the credited events are considered so a
    # replayed frame cannot teach the same skill twice.
    for event in credited_events:
        await teaching_service.maybe_enqueue_teaching(session, event)
    # A fifth step, on the same credited events and for the same replay reason:
    # the authority ran its own approximation of trigger matching (D-PREDICT)
    # and named the skills it fired. Credit is still computed here, by the
    # oracle, through the same path a natively-detected crossing takes.
    fires = await _skill_fires_for(session, credited_events)
    if fires:
        skill_deltas = await skill_service.credit_fires(session, fires)
        _mark_skills_due(skill_deltas)
    # A sixth step, still on the credited events: which held skills the authority fired
    # together, counted toward a fusion offer (RFC 0015 A5, D-FUSE). After ``credit_fires``
    # has committed, so its ``skills`` locks are released before the pair rows (6a) are
    # taken, and best-effort inside: a missed count never aborts the grants below.
    await skill_pair_service.record_pairs(session, credited_events)

    actors = {event.actor for event in events}
    for actor in actors:
        _delivery_for(actor)

    # A seventh step, on the windows rather than the events: mining asks what an
    # actor keeps doing, which is a question about the accumulated window the
    # engine already holds, not about this batch. Read from the engine rather
    # than re-queried, because the engine's copy is the one every crossing was
    # just judged against.
    await _offer_windows_to_the_miner(session, actors)

    # Last, the crossing bank (RFC 0017 A1): every read and write that is new here runs after
    # every step above has landed, and a failure propagates loudly with no try/except.
    banking = await _bank_crossings(session, crossings, credited_events)

    # Every crossing is exactly one of skipped, test floor or banked:
    # crossings == crossings_skipped + crossings_test_floor + crossings_banked.
    LOGGER.info(
        "link_events_ingested",
        extra={
            **get_logging_context(),
            "events": len(events),
            "crossings": len(crossings),
            "crossings_skipped": banking.skipped,
            "crossings_test_floor": banking.test_floor,
            "crossings_banked": banking.banked,
        },
    )
    return await undispatched_grants(session, actors)


async def _partition_held_crossings(
    session: AsyncSession, crossings: Sequence[MotifCrossing]
) -> tuple[list[MotifCrossing], list[MotifCrossing]]:
    """Split ``crossings`` into those to bank and those skipped: refused actor or held motif.

    Why these checks: #869, only a player body and the boss may call the model for a skill
    (``social.invention_withheld_kind``), so no other actor's crossing is a candidate; RFC 0013
    D-GRANT, a crossing on a motif its actor already holds a skill from grants nothing new. The
    filter lives here and not in the bank because the level-up offer applies its own exclusion
    (``offer_service``). Since RFC 0017 A1 it runs at bank time, after every other ingest step.

    Two checks, gate first. The actor allowlist (#869, ``social.invention_withheld_kind``): only a
    player body and exactly the boss may call the model, so every other actor's crossing is
    skipped and logged once per kind (``invention_gate``), with no held read and no held log for
    it -- an all-refused batch makes no session read at all. Then held (#783):
    ``skill_service.held_motif_ids``, the level-up path's own definition, read once per distinct
    admitted crossing actor (none when there are no crossings), so a held set is up front and a
    crossing enqueued earlier in the batch does not count for a later one.

    No dominance check (RFC 0017 A4, #931): a crossing on a dominant-suppressed motif is banked
    like any other, so nothing the tracker latched is lost; the tier-keyed policy is applied where
    candidates are chosen, at offer time (``offer_service._select_candidates``).

    Order of ``to_bank`` is preserved; ``skipped`` lists refused crossings, then held ones in
    arrival order, and only its length is read. A skipped crossing is already latched and
    persisted by the engine, so it does not fire again until its score decays and re-arms.
    """
    if not crossings:
        return list(crossings), []
    skipped: list[MotifCrossing] = []
    candidates: list[MotifCrossing] = []
    for crossing in crossings:
        kind = social.invention_withheld_kind(crossing.actor)
        if kind is None:
            candidates.append(crossing)
            continue
        skipped.append(crossing)
        invention_gate.log_withheld_once(
            invention_gate.SOURCE_CROSSING, kind, crossing.actor, crossing.motif_id, crossing.score
        )
    held = {
        actor: await skill_service.held_motif_ids(session, actor) for actor in sorted({c.actor for c in candidates})
    }
    to_bank: list[MotifCrossing] = []
    for crossing in candidates:
        if crossing.motif_id in held[crossing.actor]:
            skipped.append(crossing)
            LOGGER.info(
                LINK_CROSSING_SKIPPED_HELD,
                extra={
                    **get_logging_context(),
                    "actor": crossing.actor,
                    "motif_id": crossing.motif_id,
                    "score": crossing.score,
                    "reason": LINK_CROSSING_SKIP_REASON_HELD_MOTIF,
                },
            )
        else:
            to_bank.append(crossing)
    return to_bank, skipped


class _BankOutcome(NamedTuple):
    """How one batch's crossings split: ``skipped + test_floor + banked`` is every crossing."""

    skipped: int
    test_floor: int
    banked: int


def _floor_maps(credited_events: Sequence[Event]) -> tuple[dict[str, int], dict[str, int]]:
    """Each credited event's floor by id, and each subject's newest floor, filled in ``t_ticks`` order.

    A subject is the event's actor and every observer (last write wins), so a
    crossing an NPC made by watching resolves the same way an actor's does.
    """
    by_id: dict[str, int] = {}
    newest: dict[str, int] = {}
    for event in sorted(credited_events, key=lambda event: event.t_ticks):
        by_id[event.id] = event.ctx.floor
        for subject in (event.actor, *event.observers):
            newest[subject] = event.ctx.floor
    return by_id, newest


def _crossing_floor(
    crossing: MotifCrossing, events_by_id: Mapping[str, int], newest_floor_by_actor: Mapping[str, int]
) -> int:
    """The floor a crossing completed on: its last matched event's, else its subject's newest credited event's.

    The last matched event can come from an earlier batch (the window spans
    calls). The fallback always exists: a crossing arises only while the engine
    folds one of this batch's credited events for that subject
    (``motifs/engine.py``, ``_subjects``).
    """
    floor = events_by_id.get(crossing.event_ids[-1]) if crossing.event_ids else None
    return floor if floor is not None else newest_floor_by_actor[crossing.actor]


async def _bank_crossings(
    session: AsyncSession, crossings: Sequence[MotifCrossing], credited_events: Sequence[Event]
) -> _BankOutcome:
    """Bank the batch's crossings (RFC 0017 A1); the last step of ``ingest_events``.

    The test-floor filter runs first (D-TESTFLOOR, RFC 0017, proposal, not yet in
    ARCHITECTURE.md), so a crossing on a boss or miniboss floor costs no held
    read and no gate log; a refused actor's
    crossing there counts as ``test_floor``, not ``skipped``. Then the
    partition, then one rotation read and the bank, only when something is
    left to bank. No crossings makes no read: the partition returns at once.

    The bank commits first and is unchanged: a bank failure propagates as in A1
    and the skill XP step never runs. Only after that commit, the banked entries
    accrue skill XP (RFC 0017 A2, proposal D-SKILLXP, not yet in ARCHITECTURE.md,
    ``_accrue_skill_xp``), best-effort, in a SAVEPOINT and a commit of its own, so
    it never aborts the bank write or ``ingest_events``.
    """
    by_id, newest = _floor_maps(credited_events)
    floored = [
        crossing_bank_service.FlooredCrossing(crossing, _crossing_floor(crossing, by_id, newest))
        for crossing in crossings
    ]
    on_test_floors = [entry for entry in floored if curves.is_test_floor(entry.floor)]
    crossing_bank_service.log_skipped_test_floor(on_test_floors)
    ordinary = [entry for entry in floored if not curves.is_test_floor(entry.floor)]
    to_bank, skipped = await _partition_held_crossings(session, [entry.crossing for entry in ordinary])
    banked = 0
    if to_bank:
        # Keyed by value (``MotifCrossing`` is frozen): two equal crossings name the same events, so one floor.
        floor_of = {entry.crossing: entry.floor for entry in ordinary}
        entries = [crossing_bank_service.FlooredCrossing(crossing, floor_of[crossing]) for crossing in to_bank]
        rotation = await turn.current_rotation(session, settings.world_id)
        banked = await crossing_bank_service.bank_crossings(session, entries, rotation=rotation)
        await _accrue_skill_xp(session, entries)
    return _BankOutcome(skipped=len(skipped), test_floor=len(on_test_floors), banked=banked)


async def _accrue_skill_xp(session: AsyncSession, entries: Sequence[crossing_bank_service.FlooredCrossing]) -> None:
    """Accrue the just-banked entries' skill XP and mark each body whose XP moved as owed a growth frame.

    ``skill_xp_service`` cannot mark the growth itself: this module imports it,
    so it returns the bodies and the mark is made here, after its commit. It
    never raises (``accrue_banked`` is best-effort).
    """
    for accrued in await skill_xp_service.accrue_banked(session, entries):
        mark_actor_growth_due(accrued.actor)


async def _skill_fires_for(session: AsyncSession, events: Sequence[Event]) -> list[SkillFire]:
    """Turn the skill ids an event names into the fires ``credit_fires`` credits.

    ``credit_fires`` is keyed on ``(actor, motif_id)`` rather than on a skill id,
    so each named skill is resolved back to the ``GrantedSkill.motif_id`` it was
    granted under -- which is what makes an authority-reported fire and an
    oracle-detected crossing credit identically.

    Two ids are dropped rather than raised on: one this world never granted, and
    one granted to somebody else. Both are the authority naming something whose
    fire the oracle cannot vouch for, and neither is worth failing a whole ingest
    batch over. Skipping the second matters more than it looks -- without it, an
    id belonging to another actor would still resolve to a motif this actor owns
    a skill on, and credit a fire that never happened.
    """
    skill_ids = {skill_id for event in events for skill_id in event.skills_fired}
    if not skill_ids:
        return []
    result = await session.execute(select(GrantedSkill).where(col(GrantedSkill.id).in_(skill_ids)))
    rows = {row.id: row for row in result.scalars().all()}
    fires: list[SkillFire] = []
    for event in events:
        for skill_id in event.skills_fired:
            row = rows.get(skill_id)
            if row is None or row.actor != event.actor:
                continue
            fires.append(
                SkillFire(
                    actor=event.actor,
                    motif_id=row.motif_id,
                    event_ids=(event.id,),
                    t_ticks=event.t_ticks,
                    event=event,
                )
            )
    return fires


async def undelivered_grants(session: AsyncSession, actors: Iterable[str]) -> list[OwedGrant]:
    """Every granted skill no ack has confirmed, dispatched or not -- what a ``hello`` resends."""
    return await _grants(session, actors, include_dispatched=True)


async def undispatched_grants(session: AsyncSession, actors: Iterable[str]) -> list[OwedGrant]:
    """Grants no frame has carried yet; what the reply to an ``offer_choice``, an ``event`` and a poll ``ack`` send."""
    return await _grants(session, actors, include_dispatched=False)


async def _grants(session: AsyncSession, actors: Iterable[str], *, include_dispatched: bool) -> list[OwedGrant]:
    # A non-boss hostile is never owed a skill, whatever Postgres still has for it.
    names = sorted(actor for actor in set(actors) if not social.is_non_boss_hostile(actor))
    owed: list[tuple[str, Skill]] = []
    if names:
        result = await session.execute(
            select(GrantedSkill).where(col(GrantedSkill.actor).in_(names)).order_by(col(GrantedSkill.id))
        )
        for row in result.scalars().all():
            delivery = _delivery_for(row.actor)
            if row.id in delivery.sent_skill_ids:
                continue
            # A tracked item (#786) goes out only at a hello, where it is
            # resolved again and may go out complete.
            if not include_dispatched and (row.id in delivery.pending.values() or _tracked(delivery, row.id)):
                continue
            owed.append((row.actor, Skill.model_validate(row.skill_json)))
    # Resolved here, before `send_grants`' capability filter, because only this
    # function holds the session: a grant that stays owed (held for a hello, or a
    # shape the game cannot read) is resolved, and may warn, again on each send.
    mined = {skill.trigger for _, skill in owed if skill.trigger.startswith(mining_service.MINED_ID_PREFIX)}
    documents = await resolve_mined_motifs(session, mined)
    # Every parent the grant replaced (RFC 0017 A4): a fusion's two, an upgrade evolve's or a passive
    # evolution's one; a legacy bare evolve pick kept its parent and has none.
    retires = await skill_pair_service.retired_parents(session, [skill.id for _, skill in owed])
    grants = [_owed_grant(actor, skill, documents, retires.get(skill.id, ())) for actor, skill in owed]
    # The link's websocket route injects one session for the connection's
    # whole lifetime and then sits idle in `receive_text()` between frames, so
    # a read with no explicit commit leaves that session idle-in-transaction
    # for as long as the socket then sits idle. Committed unconditionally --
    # not just when `names` produced a select above -- because a hello that
    # names no actors reaches here with `names` empty, after the reads earlier
    # in its handler opened a transaction on this same session, and needs the
    # same close. Both are read-only, so a commit and a rollback are equally
    # correct; commit matches the rest of the module's convention.
    await session.commit()
    return grants


def _tracked(delivery: ActorDelivery, skill_id: str) -> bool:
    attempts = delivery.attempts.get(skill_id)
    return attempts is not None and attempts.reason is not None


def _owed_grant(
    actor: str, skill: Skill, documents: Mapping[str, AnyMotif], retires: tuple[str, ...] = ()
) -> OwedGrant:
    """One owed grant, its document resolved and, for a ``mined:`` trigger left without one, marked (#786).

    Resolved on every call, the item at the cap included, because resolution is
    what lets a complete grant go later; only the warning stops at the cap.
    """
    warn = not _at_cap(_delivery_for(actor), skill.id)
    motif = _mined_document(actor, skill, documents, warn=warn)
    unresolved = motif is None and skill.trigger.startswith(mining_service.MINED_ID_PREFIX)
    return OwedGrant(actor, skill, motif, DEGRADED_MOTIF_UNRESOLVED if unresolved else None, retires)


def _mined_document(
    actor: str, skill: Skill, documents: Mapping[str, AnyMotif], *, warn: bool = True
) -> AnyMotif | None:
    """The document a grant of ``skill`` carries: its ``mined:`` trigger's, or ``None``.

    A shipped trigger needs none (the game ships it). A ``mined:`` trigger with
    no usable document -- no active row, a row that no longer compiles, or one
    whose document names another id -- is sent without one rather than held, so
    the skill still applies and only its trigger stays unresolved on the game;
    that is logged ``link_grant_motif_unresolved``, never with model text,
    unless ``warn`` is false: an item at the cap logs only its one
    ``link_grant_undeliverable`` (#786).
    """
    if not skill.trigger.startswith(mining_service.MINED_ID_PREFIX):
        return None
    motif = documents.get(skill.trigger)
    if motif is not None and motif.id == skill.trigger:
        return motif
    if warn:
        LOGGER.warning(
            "link_grant_motif_unresolved",
            extra={**get_logging_context(), "motif_id": skill.trigger, "actor": actor, "skill_id": skill.id},
        )
    return None


async def _offer_windows_to_the_miner(session: AsyncSession, actors: Iterable[str]) -> None:
    """Hand each touched actor's window to ``mining_service``, and never fail the batch for it.

    Mining is opportunistic; ingest is not. The frame this runs inside owes the
    game its crossings and its grants, and a miner that fell over -- a model
    that is down, a window that will not summarise -- must not cost the batch
    either. Logged and swallowed per actor, so one bad window does not stop the
    others being offered.
    """
    windows = _require_engine().actor_windows(actors)
    for actor, events in windows.items():
        try:
            await mining_service.maybe_schedule(session, actor, events)
        except Exception:
            LOGGER.exception("mining_schedule_failed", extra={**get_logging_context(), "actor": actor})


def _delivery_for(actor: str) -> ActorDelivery:
    return _STATE.delivery.setdefault(actor, ActorDelivery())


def add_mined_motif(compiled: CompiledMotif) -> None:
    """Start scoring a motif the miner just activated, on the engine the lifespan configured.

    A pass-through, but not a pointless one: ``mining_service`` must not hold
    the engine itself. The link owns the process-lifetime engine reference
    (``configure``), and a second module reaching for it would be a second
    place that could end up holding a different one.
    """
    _require_engine().add_motifs([compiled])


def _require_engine() -> MotifEngine:
    if _STATE.engine is None:
        msg = "link_service.configure was never called; the lifespan owns that"
        raise RuntimeError(msg)
    return _STATE.engine
