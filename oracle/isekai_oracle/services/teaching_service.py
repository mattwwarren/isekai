"""Turning a broken NPC, or a bested bravest, into a taught skill (RFC 0001 C4, RFC 0008 A3).

Its own module rather than a branch inside ``link_service``: that module's job
is sequencing credit, motifs and invention over a batch, and teaching is a
fourth step on the same events rather than a different kind of crossing. The
decision itself is ``domain.social``'s -- pure, no I/O -- and everything here
is the one floor read that turns a teacher's id into the voice doing the teaching.

Two teachers share the path. A persona teaches from its own crossed motifs and
its own text. Floor five's bravest (D-BRAVEST) teaches from the motif its floor
document names, once per body: talked down, it teaches in its own name; killed
by a player body, the Chorus teaches in its stead -- D-CHORUS's one exception,
recorded in ARCHITECTURE.md on 2026-09-28 and carried by D-BRAVEST.

The body (RFC 0011 A1, ``body_service``) is what "once" is counted
against: the claim is keyed on the body's ordinal, a won claim marks the body's
``bested_bravest_at``, and the claim, the mark and the job commit together in
``enqueue_taught``'s own transaction. A rite job that ends with no rite releases
the claim and nothing else, so besting the bravest again earns another attempt (#1255).

Who may be taught is asked before any of that: the actor allowlist
(``social.invention_withheld_kind``, #869) sits before the claim, so a body that
may not call the model never consumes it.

The bravest's rite is banked, not granted (RFC 0017 A5): for an actor that may ask
for a level-up offer (``rite_bank_service.bank_id_for``) the taught job carries a
bank marker as its ``offer_id``, so it is generated now and held at ``offered``
until the actor's next offer carries it. The boss, which never asks for an offer,
keeps the grant on the spot, as every persona's teaching does.
"""

from __future__ import annotations

import json
import logging
import re
from uuid import UUID

from sqlalchemy.ext.asyncio import AsyncSession

from isekai_oracle.contract.common import SocialBreakState
from isekai_oracle.contract.event import Event
from isekai_oracle.contract.floor import FloorEvent
from isekai_oracle.contract.link_death import DeathPayload
from isekai_oracle.core.config import settings
from isekai_oracle.core.logging import get_logging_context
from isekai_oracle.domain import social
from isekai_oracle.floors import curves, personas
from isekai_oracle.floors import fill as floor_fill
from isekai_oracle.invention import service as invention_service
from isekai_oracle.invention.service import Teaching
from isekai_oracle.services import body_service, ingested_event_service, invention_gate, rite_bank_service

LOGGER = logging.getLogger(__name__)

CHORUS_TEACHER_PREFIX = "chorus:"
"""``taught_by`` for a bravest killed rather than talked down, matching the shipped rites' ``chorus:<name>``."""

DEATH_BREAK_STATE = "death"
"""The ``break_state`` a kill records: not a ``SocialBreakState``, because no verb broke anything."""

SKIP_ALREADY_BESTED = "already_bested"
"""A skip's ``reason`` when the body had already bested this bravest."""

SKIP_KILLER_NOT_A_PLAYER = "killer_not_a_player"
"""A skip's ``reason`` when the bravest's killer is no player body (a hazard, an enemy, an NPC, the bravest itself)."""

BRAVEST_FLOOR = 5
"""D-BRAVEST's reward is reserved for the first bravest floor."""

_NON_SLUG_RUN = re.compile(r"[^a-z0-9]+")


def _refuses_ungated_grantee(event: Event) -> bool:
    """True, after logging once per kind, when ``event.actor`` may not call the model for a skill (#869).

    A helper rather than a branch of ``maybe_enqueue_teaching``, which is at
    ruff's return limit already.
    """
    kind = social.invention_withheld_kind(event.actor)
    if kind is None:
        return False
    invention_gate.log_withheld_once(invention_gate.SOURCE_TEACHING, kind, event.actor, None)
    return True


async def maybe_enqueue_teaching(session: AsyncSession, event: Event) -> UUID | None:
    """Queue the skill ``event``'s social break taught, or ``None`` if it taught none.

    Three ways to teach nothing, and they are deliberately different things: the
    event was not a teaching break at all (most events), the floor no longer
    knows the teacher that broke, or nobody involved has crossed a motif this
    skill could honestly come out of. Only the last one is logged here -- and it
    is logged by ``enqueue_taught``, which is where the decision is actually
    made. A bravest adds a fourth: it already taught this player's current body once.
    A fifth: the grantee, ``event.actor``, is not a body the invention gate admits
    -- only a player and exactly the boss are taught through the model (#869). It
    is asked only of a real teaching break, and before any branch, so a refused
    grantee costs no floor read and never takes ``_claim_bested``'s claim.
    """
    break_state = social.detect_taught_break(event)
    if break_state is None or _refuses_ungated_grantee(event):
        return None

    bravest_event_id = social.miniboss_event_id_from_actor(event.target)
    if bravest_event_id is not None:
        if event.ctx.floor != BRAVEST_FLOOR:
            return None
        return await _enqueue_bravest_teaching(session, event, break_state, bravest_event_id)

    teacher_persona_id = social.persona_id_from_actor(event.target)
    if teacher_persona_id is None:  # pragma: no cover - detect_taught_break already required one
        return None

    # Resolved by persona id, whose rotation names the document the teacher stands on
    # (RFC 0010 D-WHEEL); never a wait.
    document = await floor_fill.read_floor(
        session, settings.world_id, event.ctx.floor, rotation=personas.persona_rotation(teacher_persona_id)
    )
    teacher = None if document is None else document.persona(teacher_persona_id)
    job_id = await invention_service.enqueue_taught(
        session,
        Teaching(
            actor=event.actor,
            event_ids=(event.id,),
            telegraph_tier=event.ctx.telegraph_tier,
            break_state=break_state.value,
            teacher_persona_id=teacher_persona_id,
            teacher_text=None if teacher is None else teacher.text,
        ),
    )
    if job_id is None:
        return None

    _log_enqueued(job_id, actor=event.actor, teacher=teacher_persona_id, break_state=break_state.value)
    return job_id


async def maybe_enqueue_chorus_reward(session: AsyncSession, world: str, death: DeathPayload) -> UUID | None:
    """Queue the rite the Chorus teaches whoever killed floor five's bravest, or ``None``.

    ``death.killer`` is the one credited, and only a player body is: a kill has
    one killer on the wire, and co-op credit is not this path's to invent. A
    hazard, an enemy, an NPC or the dying body itself bests nothing
    (D-BRAVEST), so that kill returns ``None`` before any claim or write. The
    frame carries no ``Event`` and no telegraph tier of its own, so the tier is
    the floor's (``curves.telegraph_tier``), the same base every hostile's tier
    builds on. The teacher is the Chorus, named for the bravest it speaks for,
    and it brings no text: the bravest is dead and says nothing.

    A player killer's rite is banked for its next offer (RFC 0017 A5,
    ``rite_bank_service.bank_id_for``); a killer that can never ask for an offer
    (the ``player:`` id with an empty peer) is granted it on the spot.
    """
    event_id = social.miniboss_event_id_from_actor(death.actor)
    if event_id is None or death.floor != BRAVEST_FLOOR:
        return None
    if not body_service.has_body(death.killer):
        _log_skipped(
            actor=death.killer, event_id=event_id, break_state=DEATH_BREAK_STATE, reason=SKIP_KILLER_NOT_A_PLAYER
        )
        return None
    bravest = await _bravest(session, world, death.floor, event_id)
    if bravest is None or bravest.motif_id is None or bravest.name is None:
        return None
    claim_key = await _claim_bested(session, world, death.killer, event_id)
    if claim_key is None:
        _log_skipped(actor=death.killer, event_id=event_id, break_state=DEATH_BREAK_STATE, reason=SKIP_ALREADY_BESTED)
        return None

    teacher = f"{CHORUS_TEACHER_PREFIX}{_slug(bravest.name)}"
    bank_id = rite_bank_service.bank_id_for(death.killer)
    job_id = await invention_service.enqueue_taught(
        session,
        Teaching(
            actor=death.killer,
            event_ids=(f"death:{death.actor}:{death.t_ms}",),
            telegraph_tier=curves.telegraph_tier(death.floor),
            break_state=DEATH_BREAK_STATE,
            teacher_persona_id=teacher,
            teacher_text=None,
            motif_id=bravest.motif_id,
            offer_id=bank_id,
            claim_key=claim_key,
        ),
    )
    if job_id is None:
        # enqueue_taught commits only when it enqueues; the won claim and its
        # body mark (rank 9) must not stay pending past this call.
        await session.commit()
        return None
    _log_enqueued(
        job_id, actor=death.killer, teacher=teacher, break_state=DEATH_BREAK_STATE, banked=bank_id is not None
    )
    return job_id


async def _enqueue_bravest_teaching(
    session: AsyncSession, event: Event, break_state: SocialBreakState, event_id: str
) -> UUID | None:
    """The bravest talked down teaches in its own name: ``taught_by`` is its floor event's id.

    For a player the rite is banked for the next offer (RFC 0017 A5); the boss is granted it on the spot.
    """
    bravest = await _bravest(session, settings.world_id, event.ctx.floor, event_id)
    if bravest is None or bravest.motif_id is None:
        return None
    claim_key = await _claim_bested(session, settings.world_id, event.actor, event_id)
    if claim_key is None:
        _log_skipped(actor=event.actor, event_id=event_id, break_state=break_state.value, reason=SKIP_ALREADY_BESTED)
        return None

    bank_id = rite_bank_service.bank_id_for(event.actor)
    job_id = await invention_service.enqueue_taught(
        session,
        Teaching(
            actor=event.actor,
            event_ids=(event.id,),
            telegraph_tier=event.ctx.telegraph_tier,
            break_state=break_state.value,
            teacher_persona_id=event_id,
            teacher_text=bravest.text,
            motif_id=bravest.motif_id,
            offer_id=bank_id,
            claim_key=claim_key,
        ),
    )
    if job_id is None:
        # As in maybe_enqueue_chorus_reward: on the ingest path credit_fires
        # takes skills (rank 6) next on this same transaction, and a body lock
        # (rank 9) carried into it would invert db/LOCK_ORDER.md.
        await session.commit()
        return None
    _log_enqueued(
        job_id, actor=event.actor, teacher=event_id, break_state=break_state.value, banked=bank_id is not None
    )
    return job_id


async def _bravest(session: AsyncSession, world: str, floor: int, event_id: str) -> FloorEvent | None:
    """The floor event a bravest stands for, or ``None`` if the floor does not name it."""
    document = await floor_fill.read_floor(session, world, floor)
    return None if document is None else document.event(event_id)


async def _claim_bested(session: AsyncSession, world: str, actor: str, event_id: str) -> str | None:
    """The ledger key won the first time ``actor``'s current body bests this bravest; ``None`` when it is taken.

    Once per body (RFC 0011 A1), and shared by both ways of besting
    it: a bravest talked down and then killed by the same body rewards once,
    not twice. A keep-nothing death opens a new body, whose key differs. The
    key goes on the rite's job, because a job that ends with no rite gives it
    back (``invention_service._terminate``, #1255) and the body then wins it again.

    Order, and who commits what (operator option (c)): read the body
    (``current_body`` may lazily insert ordinal 0 and commit that), claim the
    ledger row, then -- unless the body already reads bested -- mark it
    (``mark_bested_bravest``, rank 9). A WON claim's mark is left pending, so
    the caller's ``enqueue_taught`` commits claim, mark and job in one
    transaction and a failure before that commit loses neither the reward nor
    the unlock; each caller commits itself if ``enqueue_taught`` returns
    ``None``. A LOST claim that still marked the body -- this body's own key
    was already in the ledger, a claim written before bodies existed -- is
    committed here, because no job follows to commit it. A lost claim on a
    body already marked issues no statement at all.
    """
    state = await body_service.current_body(session, actor)
    key = _bravest_bested_key(world, actor, event_id, state.ordinal)
    claimed = await ingested_event_service.claim_events(session, {key})
    won = claimed[key]
    if not state.bested_bravest:
        marked = await body_service.mark_bested_bravest(
            session,
            actor,
            state.ordinal,
            claim_source={"world": world, "event_id": event_id},
            reason=(
                body_service.BODY_BRAVEST_UNLOCK_REASON_WON_CLAIM
                if won
                else body_service.BODY_BRAVEST_UNLOCK_REASON_LEGACY_HEAL
            ),
        )
        if marked and not won:
            await session.commit()
    return key if won else None


def _bravest_bested_key(world: str, actor: str, event_id: str, ordinal: int) -> str:
    """A ledger key for one body besting one bravest, JSON-joined like ``api/link_replay.py``'s ``replay_key``.

    Actor and event ids both carry colons, so a colon-joined key could alias;
    a JSON list keeps each field its own element. ``world`` is in it because
    floor event ids repeat across worlds and the ledger does not. Body zero's
    key is byte for byte the key every claim before bodies existed was written
    under, so those claims still count for it; a later body appends its
    ordinal, a five-element list no four-element key can equal.
    """
    if ordinal == body_service.FIRST_ORDINAL:
        return json.dumps(["bravest_bested", world, actor, event_id])
    return json.dumps(["bravest_bested", world, actor, event_id, ordinal])


async def current_body_has_bested_bravest(session: AsyncSession, actor: str) -> bool:
    """Whether ``actor``'s current body has bested floor five's bravest (the unlock RFC 0011 A2 reads).

    Reads the open body's ``bested_bravest_at`` and nothing else: no floor
    document, no ledger scan, no rotation, so the answer survives a wheel turn
    and resets only when a keep-nothing death ends the body. Takes no row lock.

    MAY COMMIT: a player with no body row gets ordinal 0 lazily, and that
    insert commits at once, with anything else the session had pending. A2
    (#546) calls it BEFORE the replay claim and the rank-2/rank-6 locks, never
    mid-transaction; a caller that must not insert uses
    ``peek_body_has_bested_bravest``. A2 must not assume the unlock is complete
    for legacy actors: a claim written before bodies existed marks its body
    only when the player meets the bravest again (``body_service.mark_bested_bravest``).
    """
    return (await body_service.current_body(session, actor)).bested_bravest


async def peek_body_has_bested_bravest(session: AsyncSession, actor: str) -> bool:
    """``current_body_has_bested_bravest`` without creating the body: never inserts, never commits, never locks.

    A player with no row reads ``False``, which is what the lazy row would
    hold. For any caller mid-transaction.
    """
    return (await body_service.peek_body(session, actor)).bested_bravest


def _slug(name: str) -> str:
    """``"Mira Ashcroft"`` -> ``"mira-ashcroft"``: lowercase, non-alphanumeric runs collapsed to one ``-``."""
    return _NON_SLUG_RUN.sub("-", name.lower()).strip("-")


def _log_enqueued(job_id: UUID, *, actor: str, teacher: str, break_state: str, banked: bool = False) -> None:
    """``banked`` is whether the taught job waits for the next offer (a bravest's rite, RFC 0017 A5)."""
    LOGGER.info(
        "teaching_enqueued",
        extra={
            **get_logging_context(),
            "job_id": str(job_id),
            "actor": actor,
            "teacher": teacher,
            "break_state": break_state,
            "banked": banked,
        },
    )


def _log_skipped(*, actor: str, event_id: str, break_state: str, reason: str) -> None:
    """Debug, not info: a body besting a bravest twice, or a hazard or enemy killing one, is expected traffic."""
    LOGGER.debug(
        "teaching_enqueue_skipped",
        extra={
            **get_logging_context(),
            "actor": actor,
            "event_id": event_id,
            "break_state": break_state,
            "reason": reason,
        },
    )
