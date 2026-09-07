"""Turning a broken NPC into a taught skill (RFC 0001 C4).

Its own module rather than a branch inside ``link_service``: that module's job
is sequencing credit, motifs and invention over a batch, and teaching is a
fourth step on the same events rather than a different kind of crossing. The
decision itself is ``domain.social``'s -- pure, no I/O -- and everything here
is the one floor read that turns a persona id into the voice doing the teaching.
"""

from __future__ import annotations

import logging
from uuid import UUID

from sqlalchemy.ext.asyncio import AsyncSession

from isekai_oracle.contract.event import Event
from isekai_oracle.core.config import settings
from isekai_oracle.core.logging import get_logging_context
from isekai_oracle.domain import social
from isekai_oracle.floors import service as floor_service
from isekai_oracle.invention import service as invention_service

LOGGER = logging.getLogger(__name__)


async def maybe_enqueue_teaching(session: AsyncSession, event: Event) -> UUID | None:
    """Queue the skill ``event``'s social break taught, or ``None`` if it taught none.

    Three ways to teach nothing, and they are deliberately different things: the
    event was not a teaching break at all (most events), the floor no longer
    knows the persona that broke, or nobody involved has crossed a motif this
    skill could honestly come out of. Only the last one is logged here -- and it
    is logged by ``enqueue_taught``, which is where the decision is actually
    made.
    """
    break_state = social.detect_taught_break(event)
    if break_state is None:
        return None

    teacher_persona_id = social.persona_id_from_actor(event.target)
    if teacher_persona_id is None:  # pragma: no cover - detect_taught_break already required one
        return None

    document = await floor_service.read_floor(session, settings.world_id, event.ctx.floor)
    teacher = None if document is None else document.persona(teacher_persona_id)
    job_id = await invention_service.enqueue_taught(
        session,
        event,
        break_state.value,
        teacher_persona_id,
        None if teacher is None else teacher.text,
    )
    if job_id is None:
        return None

    LOGGER.info(
        "teaching_enqueued",
        extra={
            **get_logging_context(),
            "job_id": str(job_id),
            "actor": event.actor,
            "teacher": teacher_persona_id,
            "break_state": break_state.value,
        },
    )
    return job_id
