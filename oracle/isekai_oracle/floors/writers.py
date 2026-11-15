"""The writers that may change a stored floor document after it is first served (D-FLOOR).

A stored document is immutable except where a writer here says otherwise, and
each moves only what it names: ``apply_backfill`` moves ``personas`` and
``spawns`` after a death (never a wanderer's, RFC 0019 A3), ``apply_persona_text`` (RFC 0010 S3) rewrites one
persona's ``text`` and sets its ``source`` to ``model``, and
``apply_floor_name`` (RFC 0010 A3) sets the document's ``name`` once. Each
takes its row lock through ``floors.store.read_record_for_update``. The jobs
that call the last two are enqueued by ``floors.service.generate_floor``.
"""

from __future__ import annotations

import enum
import logging
from datetime import UTC, datetime
from typing import Any
from uuid import uuid4

from pydantic import TypeAdapter
from sqlalchemy import select
from sqlalchemy.ext.asyncio import AsyncSession

from isekai_oracle.contract.floor import Floor, Persona, PersonaName
from isekai_oracle.core.logging import get_logging_context
from isekai_oracle.floors import personas as personas_module
from isekai_oracle.floors.fill import fill_missing_fields, fill_persona
from isekai_oracle.floors.store import read_record_for_update
from isekai_oracle.models.activity_log import ActivityAction, ActivityLog
from isekai_oracle.models.generation_job import GenerationJob, GenerationJobKind

LOGGER = logging.getLogger(__name__)

PERSONA_TEXT_RESOURCE = "floor_persona_text"
PERSONA_TEXT_SOURCE_MODEL = "model"
FLOOR_NAME_RESOURCE = "floor_name"

_FLOOR_NAME_ADAPTER: TypeAdapter[str] = TypeAdapter(PersonaName)


class PersonaTextOutcome(enum.StrEnum):
    """What ``apply_persona_text`` did, so a job can tell "already written" from "nobody to write for"."""

    APPLIED = "applied"
    ALREADY_MODEL = "already_model"
    NOT_APPLICABLE = "not_applicable"


class FloorNameOutcome(enum.StrEnum):
    """What ``apply_floor_name`` did, so a job can tell "already named" from "no floor to name"."""

    APPLIED = "applied"
    ALREADY_NAMED = "already_named"
    NOT_APPLICABLE = "not_applicable"


async def apply_backfill(
    session: AsyncSession,
    world: str,
    floor: int,
    dead_persona_id: str,
    replacement: Persona,
) -> Floor:
    """Retire a killed persona and put ``replacement`` on the floor in their place (C4).

    The immutability rule this module exists to enforce is specific, not blanket:
    no value already stored in ``rooms``, ``edges``, ``seed``, ``boss``,
    ``checkpoint``, ``stairs_room``, ``heal_on_kill``, ``pool_on_defeat`` or ``rumors`` ever changes,
    because a player may be standing in those rooms and the rumor pool is a
    floor's own record. A document that predates a contract field first gets the
    same fill as the explicit migration, from the same keyed functions, so a
    missing field is added and nothing present moves. ``personas`` and ``spawns``
    are the two lists a death legitimately moves.

    The replacement's spawn mirrors whatever attribute block the replacement
    holds (``personas.spawn_for``, RFC 0012 A2); this writer never reads the
    ``ISEKAI_SPAWN_ATTRIBUTES`` gate, which decided only how the replacement
    was drafted.

    The dead persona is retired in place rather than deleted. A rumor naming
    them still has someone to name, and a game holding the old document does not
    have an entry vanish out from under it -- what disappears is their *spawn*,
    which is the thing that would otherwise stand them back up.

    Idempotent by construction, which is what makes a redrive safe: an already
    retired persona has no spawn left to drop, and a replacement already in the
    list is not appended twice. Locked with ``FOR UPDATE`` because two deaths on
    one floor would otherwise read the same document and each write their own
    replacement over the other's.

    The row is the dead persona's own rotation, read off its id: a persona id
    always carries the rotation of the document it stands on, so this is the
    row the backfill job read, even after the wheel has turned past it.

    A wanderer is never retired (RFC 0019 A3, D-WANDER as proposed): a persona
    carrying a ``kind`` raises ``ValueError`` before anything is written.
    ``kind`` is immutable under D-FLOOR, so the backfill job's own gate makes
    this unreachable in practice; it locks the invariant at the write point.
    """
    record = await read_record_for_update(session, world, floor, personas_module.persona_rotation(dead_persona_id))
    if record is None:
        msg = f"no floor {floor} in world {world} to backfill"
        raise LookupError(msg)

    document: dict[str, Any] = dict(record.document)
    document, _, _ = fill_missing_fields(document, record.seed, floor)
    personas: list[dict[str, Any]] = [dict(entry) for entry in document["personas"]]
    for entry in personas:
        if entry["id"] == dead_persona_id and personas_module.is_wanderer(Persona.model_validate(entry)):
            msg = f"persona {dead_persona_id} on floor {floor} is a wanderer and is not backfilled"
            raise ValueError(msg)

    if any(entry["id"] == replacement.id for entry in personas):
        return Floor.model_validate(document)

    retired_any = False
    for entry in personas:
        if entry["id"] == dead_persona_id:
            entry["retired"] = True
            retired_any = True
    if not retired_any:
        msg = f"floor {floor} in world {world} has no persona {dead_persona_id}"
        raise LookupError(msg)

    spawns = [entry for entry in document["spawns"] if entry.get("persona_id") != dead_persona_id]
    personas.append(replacement.model_dump(mode="json"))
    spawns.append(personas_module.spawn_for(replacement).model_dump(mode="json"))

    record.document = {**document, "personas": personas, "spawns": spawns}
    session.add(record)
    await session.commit()
    LOGGER.info(
        "floor_backfilled",
        extra={
            **get_logging_context(),
            "world": world,
            "floor": floor,
            "rotation": record.rotation,
            "dead_persona_id": dead_persona_id,
            "new_persona_id": replacement.id,
        },
    )
    return Floor.model_validate(record.document)


async def apply_persona_text(
    session: AsyncSession, world: str, floor: int, persona_id: str, text: str
) -> PersonaTextOutcome:
    """Rewrite one persona's ``text`` and mark it ``source: model`` (RFC 0010 S3), and nothing else.

    The second legitimate writer of a stored document, after ``apply_backfill``,
    and narrower than it: one persona's ``text`` and ``source`` move, and every
    other value -- the other personas, the count, ``rooms``, ``spawns`` -- is
    written back exactly as stored. No missing-field fill is written either;
    a stored persona that predates ``disposition``/``will_max``/``hp_max`` is
    validated on a filled *copy*, so a legacy entry can neither raise here nor
    gain a field.

    The row is the persona's own rotation, read off its id, as
    ``apply_backfill`` reads it. Locked through ``read_record_for_update``
    (``floors.store``), which refreshes the row: a job read this floor before
    its model call, in this same session, and without the refresh it would
    write over a sibling's line. ``source: recorded`` is never written --
    absent means recorded.

    ``NOT_APPLICABLE`` when the floor or the persona is gone or the persona is
    retired, ``ALREADY_MODEL`` when a concurrent or redriven job already wrote
    it, ``APPLIED`` otherwise. Every return ends the transaction, so the row
    lock is released before the caller's own terminal write.
    """
    record = await read_record_for_update(session, world, floor, personas_module.persona_rotation(persona_id))
    stored = None if record is None else next((p for p in record.document["personas"] if p["id"] == persona_id), None)
    if record is None or stored is None or stored.get("retired"):
        await session.commit()
        return PersonaTextOutcome.NOT_APPLICABLE
    if stored.get("source") == PERSONA_TEXT_SOURCE_MODEL:
        await session.commit()
        return PersonaTextOutcome.ALREADY_MODEL

    rewritten = {**stored, "text": text, "source": PERSONA_TEXT_SOURCE_MODEL}
    filled, _ = fill_persona(rewritten, record.seed, floor)
    Persona.model_validate(filled)
    record.document = {
        **record.document,
        "personas": [rewritten if entry["id"] == persona_id else entry for entry in record.document["personas"]],
    }
    session.add(record)
    generation_job_result = await session.execute(
        select(GenerationJob.id).where(
            GenerationJob.world == world,
            GenerationJob.rotation == record.rotation,
            GenerationJob.floor == floor,
            GenerationJob.kind == GenerationJobKind.PERSONA,
            GenerationJob.subject == persona_id,
        )
    )
    generation_job = generation_job_result.scalar_one_or_none()
    if generation_job is not None:
        session.add(
            ActivityLog(
                id=uuid4(),
                action=ActivityAction.UPDATE,
                resource_type=PERSONA_TEXT_RESOURCE,
                resource_id=record.id,
                details={
                    "world": world,
                    "floor": floor,
                    "rotation": record.rotation,
                    "persona_id": persona_id,
                    "job_id": str(generation_job),
                    "before": {"text": stored.get("text"), "source": stored.get("source")},
                    "after": {"text": text, "source": PERSONA_TEXT_SOURCE_MODEL},
                    "timestamp": datetime.now(UTC).isoformat(),
                    "reason": "live persona generation",
                },
            )
        )
    await session.commit()
    LOGGER.info(
        "floor_persona_text_applied",
        extra={
            **get_logging_context(),
            "world": world,
            "floor": floor,
            "rotation": record.rotation,
            "persona_id": persona_id,
        },
    )
    return PersonaTextOutcome.APPLIED


async def apply_floor_name(
    session: AsyncSession, world: str, floor: int, rotation: int, name: str
) -> FloorNameOutcome:
    """Set the document's one ``name`` field (RFC 0010 A3), once, and nothing else.

    The third legitimate writer of a stored document, after ``apply_backfill``
    and ``apply_persona_text``, and the narrowest: ``name`` is added and every
    other value is written back exactly as stored. No missing-field fill is
    written, so a legacy document gains nothing but its name. ``rotation`` is
    passed in, not read off an id: a floor's id carries none.

    Locked through ``read_record_for_update`` (``floors.store``) for
    ``apply_persona_text``'s reason. ``name`` is checked against
    ``PersonaName`` (1 to 40 characters) before the lock is taken, and raises
    ``ValidationError`` when it is not one; it is never cut.

    ``NOT_APPLICABLE`` when the floor is gone, ``ALREADY_NAMED`` when a
    concurrent or redriven job already named it, ``APPLIED`` otherwise. Every
    return ends the transaction, so the row lock is released before the
    caller's own terminal write.
    """
    valid = _FLOOR_NAME_ADAPTER.validate_python(name)
    record = await read_record_for_update(session, world, floor, rotation)
    if record is None:
        await session.commit()
        return FloorNameOutcome.NOT_APPLICABLE
    if record.document.get("name") is not None:
        await session.commit()
        return FloorNameOutcome.ALREADY_NAMED

    generation_job_result = await session.execute(
        select(GenerationJob.id).where(
            GenerationJob.world == world,
            GenerationJob.rotation == record.rotation,
            GenerationJob.floor == floor,
            GenerationJob.kind == GenerationJobKind.FLOOR_NAME,
            GenerationJob.subject == record.document["id"],
        )
    )
    generation_job = generation_job_result.scalar_one_or_none()
    record.document = {**record.document, "name": valid}
    session.add(record)
    audit_details: dict[str, Any] = {
        "world": world,
        "floor": floor,
        "rotation": record.rotation,
        "before": {"name": None},
        "after": {"name": valid},
        "timestamp": datetime.now(UTC).isoformat(),
    }
    if generation_job is None:
        # A persisted activity_log.details.initiator value that predates this module: it names
        # where apply_floor_name lived when the first rows were written, and is kept as stored.
        audit_details.update(
            {"initiator": "floors.service.apply_floor_name", "reason": "direct floor name application"}
        )
    else:
        audit_details.update({"job_id": str(generation_job), "reason": "live floor name generation"})
    session.add(
        ActivityLog(
            id=uuid4(),
            action=ActivityAction.UPDATE,
            resource_type=FLOOR_NAME_RESOURCE,
            resource_id=record.id,
            details=audit_details,
        )
    )
    await session.commit()
    LOGGER.info(
        "floor_name_applied",
        extra={**get_logging_context(), "world": world, "floor": floor, "rotation": record.rotation},
    )
    return FloorNameOutcome.APPLIED
