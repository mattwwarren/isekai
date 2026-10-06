"""Turning a broken NPC, or a bested bravest, into a taught skill (RFC 0001 C4, RFC 0008 A3).

Its own module rather than a branch inside ``link_service``: that module's job
is sequencing credit, motifs and invention over a batch, and teaching is a
fourth step on the same events rather than a different kind of crossing. The
decision itself is ``domain.social``'s -- pure, no I/O -- and everything here
is the one floor read that turns a teacher's id into the voice doing the teaching.

Two teachers share the path. A persona teaches from its own crossed motifs and
its own text. Floor five's bravest (D-BRAVEST) teaches from the motif its floor
document names, once per player: talked down, it teaches in its own name; killed,
the Chorus teaches in its stead -- D-CHORUS's one exception, recorded in
ARCHITECTURE.md on 2026-09-28 and carried by D-BRAVEST.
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
from isekai_oracle.contract.link_message import DeathPayload
from isekai_oracle.core.config import settings
from isekai_oracle.core.logging import get_logging_context
from isekai_oracle.domain import social
from isekai_oracle.floors import curves, personas
from isekai_oracle.floors import service as floor_service
from isekai_oracle.invention import service as invention_service
from isekai_oracle.invention.service import Teaching
from isekai_oracle.services import credit_service

LOGGER = logging.getLogger(__name__)

CHORUS_TEACHER_PREFIX = "chorus:"
"""``taught_by`` for a bravest killed rather than talked down, matching the shipped rites' ``chorus:<name>``."""

DEATH_BREAK_STATE = "death"
"""The ``break_state`` a kill records: not a ``SocialBreakState``, because no verb broke anything."""

BRAVEST_FLOOR = 5
"""D-BRAVEST's reward is reserved for the first bravest floor."""

_NON_SLUG_RUN = re.compile(r"[^a-z0-9]+")


async def maybe_enqueue_teaching(session: AsyncSession, event: Event) -> UUID | None:
    """Queue the skill ``event``'s social break taught, or ``None`` if it taught none.

    Three ways to teach nothing, and they are deliberately different things: the
    event was not a teaching break at all (most events), the floor no longer
    knows the teacher that broke, or nobody involved has crossed a motif this
    skill could honestly come out of. Only the last one is logged here -- and it
    is logged by ``enqueue_taught``, which is where the decision is actually
    made. A bravest adds a fourth: it already taught this player once.
    """
    break_state = social.detect_taught_break(event)
    if break_state is None:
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
    # (RFC 0010 D-WHEEL (proposed; ARCHITECTURE.md entry pending #538)); never a wait.
    document = await floor_service.read_floor(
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

    ``death.killer`` is the one credited: a kill has one killer on the wire,
    and co-op credit is not this path's to invent. The frame carries no
    ``Event`` and no telegraph tier of its own, so the tier is the floor's
    (``curves.telegraph_tier``), the same base every hostile's tier builds on.
    The teacher is the Chorus, named for the bravest it speaks for, and it
    brings no text: the bravest is dead and says nothing.
    """
    event_id = social.miniboss_event_id_from_actor(death.actor)
    if event_id is None or death.floor != BRAVEST_FLOOR:
        return None
    bravest = await _bravest(session, world, death.floor, event_id)
    if bravest is None or bravest.motif_id is None or bravest.name is None:
        return None
    if not await _claim_bested(session, world, death.killer, event_id):
        _log_skipped(actor=death.killer, event_id=event_id, break_state=DEATH_BREAK_STATE)
        return None

    teacher = f"{CHORUS_TEACHER_PREFIX}{_slug(bravest.name)}"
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
        ),
    )
    if job_id is not None:
        _log_enqueued(job_id, actor=death.killer, teacher=teacher, break_state=DEATH_BREAK_STATE)
    return job_id


async def _enqueue_bravest_teaching(
    session: AsyncSession, event: Event, break_state: SocialBreakState, event_id: str
) -> UUID | None:
    """The bravest talked down teaches in its own name: ``taught_by`` is its floor event's id."""
    bravest = await _bravest(session, settings.world_id, event.ctx.floor, event_id)
    if bravest is None or bravest.motif_id is None:
        return None
    if not await _claim_bested(session, settings.world_id, event.actor, event_id):
        _log_skipped(actor=event.actor, event_id=event_id, break_state=break_state.value)
        return None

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
        ),
    )
    if job_id is not None:
        _log_enqueued(job_id, actor=event.actor, teacher=event_id, break_state=break_state.value)
    return job_id


async def _bravest(session: AsyncSession, world: str, floor: int, event_id: str) -> FloorEvent | None:
    """The floor event a bravest stands for, or ``None`` if the floor does not name it."""
    document = await floor_service.read_floor(session, world, floor)
    return None if document is None else document.event(event_id)


async def _claim_bested(session: AsyncSession, world: str, actor: str, event_id: str) -> bool:
    """Whether this is the first time ``actor`` bested this bravest -- claimed, so a second call says no.

    Permanent, and shared by both ways of besting it: a bravest talked down
    and then killed by the same player rewards once, not twice.
    """
    key = _bravest_bested_key(world, actor, event_id)
    claimed = await credit_service._claim_events(session, {key})
    return claimed[key]


def _bravest_bested_key(world: str, actor: str, event_id: str) -> str:
    """A ledger key for one player besting one bravest, JSON-joined like ``api/link.py``'s ``_replay_key``.

    Actor and event ids both carry colons, so a colon-joined key could alias;
    a JSON list keeps each field its own element. ``world`` is in it because
    floor event ids repeat across worlds and the ledger does not.
    """
    return json.dumps(["bravest_bested", world, actor, event_id])


def _slug(name: str) -> str:
    """``"Mira Ashcroft"`` -> ``"mira-ashcroft"``: lowercase, non-alphanumeric runs collapsed to one ``-``."""
    return _NON_SLUG_RUN.sub("-", name.lower()).strip("-")


def _log_enqueued(job_id: UUID, *, actor: str, teacher: str, break_state: str) -> None:
    LOGGER.info(
        "teaching_enqueued",
        extra={
            **get_logging_context(),
            "job_id": str(job_id),
            "actor": actor,
            "teacher": teacher,
            "break_state": break_state,
        },
    )


def _log_skipped(*, actor: str, event_id: str, break_state: str) -> None:
    """Debug, not info: a player besting a bravest it already bested is expected traffic."""
    LOGGER.debug(
        "teaching_enqueue_skipped",
        extra={**get_logging_context(), "actor": actor, "event_id": event_id, "break_state": break_state},
    )
