"""Generate a floor once, and decide when to generate the next one (D-FLOOR).

Two things trigger generation, deliberately: the ingest path, when an actor's
recorded depth increases, and the floor-entered endpoint. They key on
different facts -- progress increasing versus the floor's row existing -- so a
generation the ingest path drops is still recoverable through the endpoint.

A floor is keyed ``(world, rotation, floor)`` (RFC 0010 D-WHEEL (proposed;
ARCHITECTURE.md entry pending #538)). ``generate_floor`` and ``read_floor``
serve the world's current rotation unless told one, through
``floors.turn.current_rotation``, which never waits; the one read that may wait
on a turn is the GET route, which resolves ``floors.turn.serving_rotation``
itself and passes the result in. A rotation's seed is the world seed turned by
keyed RNG (``seed_for_rotation``), the identity at rotation zero, so rotation
zero generates exactly what it generated before the wheel. From rotation one,
a floor generated on a miss reads the run that turned the wheel to its rotation
(``floors.turn.previous_run``) and carries that record's rumors whenever the
record is non-empty, for every world; rotation zero never reads the record
(RFC 0010 D-MEMORY (proposed; ARCHITECTURE.md entry pending #538)). On the
same miss it reads the rotation grammar's stored moves for its rotation
(``floors.turn.stored_moves``, RFC 0010 A5), rechecks them against that record
and builds the floor with them; moves that fail the recheck, or fail to apply,
build it without them, and never fail the serve. A stored floor is never
edited by a move.

A stored document is immutable except where a writer below says otherwise:
``apply_backfill`` moves ``personas`` and ``spawns`` after a death,
``apply_persona_text`` (RFC 0010 S3) rewrites one persona's ``text`` and sets
its ``source`` to ``model`` after the floor is first served, and a third
writer, ``apply_floor_name`` (RFC 0010 A3), sets the document's ``name`` once.
Generation itself stays sync and pure and stores the recorded text; when the
gate is on, the winning insert enqueues one ``generation_job`` per persona, and
from rotation one a floor-name job for a floor the previous run touched, in its
own transaction, and a scheduler registered by ``main.lifespan`` starts them
after the commit. This module imports no service, so it owns no model call.
"""

from __future__ import annotations

import enum
import hashlib
import logging
from collections.abc import Callable, Sequence
from copy import deepcopy
from dataclasses import dataclass
from datetime import UTC, datetime
from functools import cache
from typing import Any
from uuid import UUID, uuid4

from pydantic import TypeAdapter
from sqlalchemy import select
from sqlalchemy.dialects.postgresql import insert as pg_insert
from sqlalchemy.ext.asyncio import AsyncSession
from sqlmodel import col

from isekai_oracle.contract.common import ActorKind, FloorEventKind, RoomKind
from isekai_oracle.contract.floor import RESPAWN_AFTER_TICKS_FIELD, Floor, Persona, PersonaName
from isekai_oracle.contract.rotation import RotationMove
from isekai_oracle.core.logging import get_logging_context
from isekai_oracle.domain.run_record import PreviousRun
from isekai_oracle.floors import curves, layout, rotation_moves, turn
from isekai_oracle.floors import events as events_module
from isekai_oracle.floors import personas as personas_module
from isekai_oracle.floors.document import build_remembered_floor_document
from isekai_oracle.floors.keyed_rng import keyed_random
from isekai_oracle.floors.persona_source import PersonaSource, RecordedPersonaSource
from isekai_oracle.models.activity_log import ActivityAction, ActivityLog
from isekai_oracle.models.floor import FloorRecord
from isekai_oracle.models.generation_job import GenerationJob, GenerationJobKind
from isekai_oracle.models.invention_job import JobStatus

LOGGER = logging.getLogger(__name__)

# floor_record.seed is a 32-bit signed column, so the derived seed is masked
# into that range rather than widened -- a world seed has no need of 64 bits.
SEED_MASK = 0x7FFFFFFF

# The seconds-valued field `respawn_after_s` was replaced (RFC 0009 B3). It is
# read only by the explicit operator migration below.
LEGACY_RESPAWN_AFTER_S = "respawn_after_s"
FLOOR_MIGRATION_RESOURCE = "floor_record_migration"
PERSONA_TEXT_RESOURCE = "floor_persona_text"
PERSONA_TEXT_SOURCE_MODEL = "model"
FLOOR_NAME_RESOURCE = "floor_name"

_FLOOR_NAME_ADAPTER: TypeAdapter[str] = TypeAdapter(PersonaName)


class FloorMigrationRequiredError(RuntimeError):
    """A stored floor must be migrated before the strict contract read can serve it."""

    def __init__(self, world: str, floor: int) -> None:
        super().__init__(f"floor {floor} in world {world} requires the explicit floor migration before it can be read")


@cache
def default_persona_source() -> PersonaSource:
    """The only source A7 ships. Cached so the fixture is read once, not per floor."""
    return RecordedPersonaSource()


@dataclass(frozen=True, slots=True)
class GenerationOptions:
    """How ``generate_floor`` builds a floor it does not have yet.

    ``persona_source`` of ``None`` is the shipped recorded source. ``rotation``
    of ``None`` is the world's current rotation (``floors.turn.current_rotation``,
    which never waits); an int is exactly that rotation.

    ``persona_jobs`` is the gate on live persona lines (RFC 0010 S3): ``None``
    follows the model mode (on only when ``ORACLE_MODEL_MODE`` is ``live``),
    and a bool decides outright. Off, generation is exactly what it was before
    the jobs: in ``recorded`` mode every job would fail on a missing capture,
    and the document would gain nothing but failed rows behind it.
    """

    persona_source: PersonaSource | None = None
    rotation: int | None = None
    persona_jobs: bool | None = None


_DEFAULT_OPTIONS = GenerationOptions()

GenerationJobScheduler = Callable[[Sequence[UUID]], None]
"""Starts committed generation jobs by id. Registered by ``main.lifespan``; ``floors/`` imports no service."""

_GENERATION_JOB_SCHEDULER: list[GenerationJobScheduler] = []


def register_generation_job_scheduler(scheduler: GenerationJobScheduler | None) -> None:
    """Install (or, with ``None``, remove) what starts any committed generation job.

    A floor's persona and floor-name jobs after its insert commits, and a
    turn's account job after the death close commits (``schedule_turn_jobs``,
    RFC 0010 A4). Process-global, like ``link_service.configure``:
    ``main.lifespan`` registers ``generation_job_service.schedule_jobs`` before
    serving and removes it at shutdown. With none registered, enqueued rows
    stay ``queued`` and the next boot's redrive starts them, which is the path
    an out-of-server caller of ``generate_floor`` (``demo.seed_floor``) or of
    the turn command takes.
    """
    _GENERATION_JOB_SCHEDULER.clear()
    if scheduler is not None:
        _GENERATION_JOB_SCHEDULER.append(scheduler)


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


def seed_for_rotation(world_seed: int, rotation: int) -> int:
    """A rotation's seed: the world seed turned by keyed RNG of ``(world seed, rotation)``.

    The identity at rotation 0, so a world that never turned generates exactly
    what it did before the wheel. ``keyed_random`` is the one door to a keyed
    stream (``floors/keyed_rng.py``); 31 bits keeps the seed inside the signed
    ``floor_record.seed`` column, as ``SEED_MASK`` does for the world seed.
    """
    if rotation == 0:
        return world_seed
    return keyed_random(world_seed, 0, "rotation", str(rotation)).getrandbits(31)


def seed_for_world(world: str, rotation: int = 0) -> int:
    """Derive a world's seed in ``rotation`` from its id (the base seed at rotation 0).

    A derived seed rather than a stored one: the world id is already the thing
    that identifies a run, so a second stored field could only ever disagree
    with it.
    """
    digest = hashlib.blake2b(world.encode(), digest_size=4).digest()
    return seed_for_rotation(int.from_bytes(digest, "big") & SEED_MASK, rotation)


async def _read_record(session: AsyncSession, world: str, floor: int, rotation: int) -> FloorRecord | None:
    result = await session.execute(
        select(FloorRecord).where(
            col(FloorRecord.world) == world, col(FloorRecord.rotation) == rotation, col(FloorRecord.floor) == floor
        )
    )
    record: FloorRecord | None = result.scalar_one_or_none()
    return record


async def generate_floor(
    session: AsyncSession,
    world: str,
    floor: int,
    seed: int,
    options: GenerationOptions | None = None,
) -> Floor:
    """Return ``(world, rotation, floor)``'s document, generating it only if it does not exist.

    ``seed`` is the WORLD seed; the rotation's own seed is derived here with
    ``seed_for_rotation``. The rotation is ``options.rotation``, or the world's
    current one when that is ``None`` (never a wait).

    ``ON CONFLICT DO NOTHING`` followed by a read makes the check and the claim
    one statement: two concurrent triggers both build a candidate, one insert
    wins, and both callers return the winner's document. Returning two
    different floors under one id is the outcome that must be impossible --
    building one document twice is merely wasted work.

    On a miss this commits and then reads again, which leaves the session it
    was handed inside a new transaction; a caller that must not idle in one
    hands it a session of its own (``run_service._open_floor_zero``).

    The stored document carries the recorded persona text. When the persona
    gate is on (``GenerationOptions.persona_jobs``) and *this* call's insert
    won, one ``generation_job`` per persona is inserted in the same
    transaction, behind a savepoint so a failed job insert can be retried after
    the winning recorded floor commits; the registered scheduler starts them after the commit.
    A losing insert enqueues nothing, so two racing triggers ask once. Beside
    them, under the same gate, a floor the previous run touched gets one
    floor-name job (RFC 0010 A3) behind a savepoint of its own; it is never
    retried, so a failed name enqueue leaves the floor unnamed.
    """
    chosen = options or _DEFAULT_OPTIONS
    served = chosen.rotation if chosen.rotation is not None else await turn.current_rotation(session, world)
    rotation_seed = seed_for_rotation(seed, served)
    existing = await _read_record(session, world, floor, served)
    if existing is not None:
        if _persona_jobs_on(chosen):
            document = Floor.model_validate(existing.document)
            if document.personas:
                repair_job_ids = await _enqueue_in_savepoint(
                    session, _FloorKey(world, floor, served), document.personas
                )
                await session.commit()
                if repair_job_ids:
                    _schedule_persona_jobs(repair_job_ids, _FloorKey(world, floor, served))
        return _cached(existing, rotation_seed)

    persona_source = chosen.persona_source or default_persona_source()
    previous = await turn.previous_run(session, world, served) if served >= 1 else None
    stored_moves = await turn.stored_moves(session, world, served) if served >= 1 else None
    document, moves_note = _build_with_moves(
        personas_module.MintContext(floor, rotation_seed, served), world, persona_source, previous, stored_moves
    )
    inserted = await session.execute(
        pg_insert(FloorRecord)
        .values(
            world=world, rotation=served, floor=floor, seed=rotation_seed, document=document.model_dump(mode="json")
        )
        .on_conflict_do_nothing(index_elements=["world", "rotation", "floor"])
        .returning(col(FloorRecord.id))
    )
    won = inserted.scalar_one_or_none() is not None
    key = _FloorKey(world, floor, served)
    if won and moves_note is not None:
        moves_note.log(key)
    job_ids: list[UUID] = []
    # A multi-row insert needs at least one row; a floor with no persona has no line to ask for.
    if won and document.personas and _persona_jobs_on(chosen):
        # ``None`` means the savepoint has already rolled back the failed job
        # insert. Keep the winning recorded floor durable so a later generation
        # call can retry the missing jobs.
        job_ids = await _enqueue_in_savepoint(session, key, document.personas) or []
    # A floor the previous run touched is named (RFC 0010 A3), whether or not it
    # has personas. There is no repair path: a failed enqueue leaves it unnamed.
    if won and previous is not None and previous.touched(floor) and _persona_jobs_on(chosen):
        job_ids += await _enqueue_floor_name_in_savepoint(session, key, document.id) or []
    await session.commit()
    if job_ids:
        _schedule_persona_jobs(job_ids, key)

    stored = await _read_record(session, world, floor, served)
    if stored is None:  # pragma: no cover - the insert above guarantees a row
        return document
    return _cached(stored, rotation_seed)


@dataclass(frozen=True, slots=True)
class _FloorKey:
    """The row a set of persona jobs is for, carried whole so no helper takes three loose scalars."""

    world: str
    floor: int
    rotation: int

    def log_fields(self) -> dict[str, Any]:
        return {**get_logging_context(), "world": self.world, "floor": self.floor, "rotation": self.rotation}


REASON_NO_PREVIOUS_RUN = "no_previous_run"
REASON_APPLICATION_ERROR = "application_error"


@dataclass(frozen=True, slots=True)
class _MovesNote:
    """What the rotation grammar's stored moves did to one built floor, logged only if its insert won.

    ``reason`` is ``None`` when the moves applied; otherwise why none did:
    ``REASON_NO_PREVIOUS_RUN``, a ``rotation_moves.RefusalCode`` value, or
    ``REASON_APPLICATION_ERROR`` with the exception's class in ``error_type``.
    """

    moves: rotation_moves.FloorMoves
    move_count: int
    reason: str | None = None
    error_type: str | None = None

    def log(self, key: _FloorKey) -> None:
        if self.reason is None:
            LOGGER.info(
                "rotation_moves_applied",
                extra={
                    **key.log_fields(),
                    "shift": self.moves.shift,
                    "extra_personas": len(self.moves.lineages),
                },
            )
            return
        # Counts and a class name only: a pydantic error's text would echo what the model wrote.
        LOGGER.warning(
            "rotation_moves_unapplied",
            extra={
                **key.log_fields(),
                "reason": self.reason,
                "move_count": self.move_count,
                "error_type": self.error_type,
            },
        )


def _build_with_moves(
    context: personas_module.MintContext,
    world: str,
    persona_source: PersonaSource,
    previous: PreviousRun | None,
    stored: Sequence[RotationMove] | None,
) -> tuple[Floor, _MovesNote | None]:
    """Build the floor with the rotation grammar's stored moves (RFC 0010 A5), or without them if they cannot apply.

    No stored moves, or none for this floor, builds exactly what generation
    built before the grammar, and an error in that build propagates as it
    always has. Moves that fail the recheck (``_floor_moves``) apply none. Any
    error while rechecking or applying moves builds the floor again without
    them: a stored move never fails a floor serve (R5). ``Exception`` only,
    never ``BaseException``, so a cancellation still cancels.
    """
    note: _MovesNote | None = None
    if stored:
        try:
            moves, reason = _floor_moves(stored, previous, context.floor)
            if reason is not None:
                note = _MovesNote(moves, len(stored), reason)
            elif moves != rotation_moves.NO_MOVES:
                built = build_remembered_floor_document(context, world, persona_source, previous, moves=moves)
                return built, _MovesNote(moves, len(stored))
        except Exception as exc:
            note = _MovesNote(rotation_moves.NO_MOVES, len(stored), REASON_APPLICATION_ERROR, type(exc).__name__)
    return build_remembered_floor_document(context, world, persona_source, previous), note


def _floor_moves(
    stored: Sequence[RotationMove], previous: PreviousRun | None, floor: int
) -> tuple[rotation_moves.FloorMoves, str | None]:
    """``floor``'s view of the stored moves after the recheck, or no moves and why (fail closed, R6).

    A rotation with no previous run has no record to check a lineage against,
    so none apply. Otherwise the whole stored list is rechecked: over the
    budget, or any ``add_standing`` naming nobody the record shows killed on
    its floor, and none of the list applies.
    """
    if previous is None:
        return rotation_moves.NO_MOVES, REASON_NO_PREVIOUS_RUN
    refusals = rotation_moves.check_moves(stored, rotation_moves.record_lineages(previous.record))
    if refusals:
        return rotation_moves.NO_MOVES, refusals[0].code.value
    return rotation_moves.floor_moves(stored, floor), None


def _persona_jobs_on(options: GenerationOptions) -> bool:
    """The gate (RFC 0010 S3): an explicit choice wins, and ``None`` follows the model mode (``turn.model_jobs_on``).

    One definition of the mode gate, shared with the turn's account job (RFC 0010 A4).
    """
    if options.persona_jobs is not None:
        return options.persona_jobs
    return turn.model_jobs_on()


async def _enqueue_in_savepoint(session: AsyncSession, key: _FloorKey, people: Sequence[Persona]) -> list[UUID] | None:
    """Insert persona jobs behind a savepoint, returning their ids or ``None`` on failure.

    The ``try`` encloses the savepoint rather than sitting inside it, so the
    savepoint has already rolled back -- and the floor insert's transaction is
    usable again -- by the time the failure is logged and swallowed. The caller
    commits the recorded floor and leaves the missing jobs for a later generation retry.
    """
    try:
        async with session.begin_nested():
            return await _enqueue_persona_jobs(session, key, people)
    except Exception as exc:
        LOGGER.exception(
            "persona_jobs_enqueue_failed",
            extra={**key.log_fields(), "persona_count": len(people), "error_type": type(exc).__name__},
        )
        return None


async def _enqueue_persona_jobs(session: AsyncSession, key: _FloorKey, people: Sequence[Persona]) -> list[UUID]:
    """One ``queued`` persona job per persona, keyed so a second insert for the same persona is a no-op."""
    result = await session.execute(
        pg_insert(GenerationJob)
        .values(
            [
                {
                    "kind": GenerationJobKind.PERSONA,
                    "world": key.world,
                    "rotation": key.rotation,
                    "floor": key.floor,
                    "subject": persona.id,
                    "status": JobStatus.QUEUED,
                    "attempts": 0,
                }
                for persona in people
            ]
        )
        .on_conflict_do_nothing(index_elements=["world", "rotation", "kind", "subject"])
        .returning(col(GenerationJob.id))
    )
    return list(result.scalars().all())


async def _enqueue_floor_name_in_savepoint(session: AsyncSession, key: _FloorKey, subject: str) -> list[UUID] | None:
    """Insert the floor-name job behind a savepoint of its own, returning its id or ``None`` on failure.

    ``_enqueue_in_savepoint``'s shape, and a sibling of it rather than a second
    row in its insert, so a failed name enqueue never costs the persona jobs.
    There is no repair path (RFC 0010 A3): the failure is logged and the floor
    stays unnamed.
    """
    try:
        async with session.begin_nested():
            return await _enqueue_floor_name_job(session, key, subject)
    except Exception as exc:
        LOGGER.exception("floor_name_job_enqueue_failed", extra={**key.log_fields(), "error_type": type(exc).__name__})
        return None


async def _enqueue_floor_name_job(session: AsyncSession, key: _FloorKey, subject: str) -> list[UUID]:
    """One ``queued`` floor-name job for the floor document ``subject``, a no-op if it is already queued."""
    result = await session.execute(
        pg_insert(GenerationJob)
        .values(
            kind=GenerationJobKind.FLOOR_NAME,
            world=key.world,
            rotation=key.rotation,
            floor=key.floor,
            subject=subject,
            status=JobStatus.QUEUED,
            attempts=0,
        )
        .on_conflict_do_nothing(index_elements=["world", "rotation", "kind", "subject"])
        .returning(col(GenerationJob.id))
    )
    return list(result.scalars().all())


def _schedule_persona_jobs(job_ids: Sequence[UUID], key: _FloorKey) -> None:
    """Hand a floor's committed generation jobs to the registered scheduler. Never raises: the floor is stored.

    A scheduler that fails leaves the rows ``queued``, and the next boot's
    redrive starts them; generation must not fail over text it already has.
    """
    _schedule_committed(job_ids, "persona_job_schedule_failed", key.log_fields())


def schedule_turn_jobs(job_ids: Sequence[UUID], *, world: str, rotation: int) -> None:
    """Hand a turn's committed generation jobs to the registered scheduler (RFC 0010 A4). Never raises.

    ``run_service.close_run`` calls it after the death close commits, with the
    ids ``turn.turn_world``'s hook enqueued (``TurnOutcome.jobs``): ``floors/``
    imports no service, so the turn path reaches the scheduler only through
    here. A no-op for no ids or no scheduler; a scheduler that fails logs
    ``turn_job_schedule_failed`` and leaves the rows ``queued`` for the next
    boot's redrive, and the close, already committed, never fails over it.
    """
    _schedule_committed(
        job_ids, "turn_job_schedule_failed", {**get_logging_context(), "world": world, "rotation": rotation}
    )


def _schedule_committed(job_ids: Sequence[UUID], failed_event: str, fields: dict[str, Any]) -> None:
    """The one body both schedulers share: start ``job_ids``, or log ``failed_event`` with ``fields``. Never raises."""
    if not job_ids or not _GENERATION_JOB_SCHEDULER:
        return
    try:
        _GENERATION_JOB_SCHEDULER[0](job_ids)
    except Exception as exc:
        LOGGER.exception(
            failed_event,
            extra={**fields, "job_count": len(job_ids), "error_type": type(exc).__name__},
        )


def _cached(record: FloorRecord, seed: int) -> Floor:
    if record.seed != seed:
        # Not an error: the stored floor wins. Regenerating under a new seed
        # would move rooms the player may already be standing in.
        LOGGER.warning(
            "floor_seed_mismatch",
            extra={
                **get_logging_context(),
                "world": record.world,
                "floor": record.floor,
                "rotation": record.rotation,
                "stored_seed": record.seed,
                "requested_seed": seed,
            },
        )
    return Floor.model_validate(record.document)


def _fill_room(stored_room: dict[str, Any], seed: int, floor: int) -> tuple[dict[str, Any], bool]:
    """Fill ``w``/``h`` independently -- a room stored with only one must not have it clobbered."""
    missing_w = "w" not in stored_room
    missing_h = "h" not in stored_room
    if not missing_w and not missing_h:
        return stored_room, False
    room = dict(stored_room)
    derived_w, derived_h = layout.room_size(seed, floor, room["id"], RoomKind(room["kind"]))
    if missing_w:
        room["w"] = derived_w
    if missing_h:
        room["h"] = derived_h
    return room, True


def _fill_persona(stored_persona: dict[str, Any], seed: int, floor: int) -> tuple[dict[str, Any], bool]:
    """Fill disposition/will_max/hp_max independently, each from its own presence check."""
    missing_disposition = "disposition" not in stored_persona
    missing_will_max = "will_max" not in stored_persona
    missing_hp_max = "hp_max" not in stored_persona
    if not (missing_disposition or missing_will_max or missing_hp_max):
        return stored_persona, False
    persona = dict(stored_persona)
    if missing_disposition:
        persona["disposition"] = personas_module.persona_disposition(seed, floor, persona["id"], persona["archetype"])
    if missing_will_max:
        persona["will_max"] = curves.persona_will_max(floor)
    if missing_hp_max:
        persona["hp_max"] = curves.persona_hp_max(floor)
    return persona, True


def _fill_boss(stored_boss: dict[str, Any], floor: int) -> tuple[dict[str, Any], bool]:
    """Fill hp_max/will_max independently, each from its own presence check."""
    missing_hp = "hp_max" not in stored_boss
    missing_will = "will_max" not in stored_boss
    if not missing_hp and not missing_will:
        return stored_boss, False
    boss = dict(stored_boss)
    if missing_hp:
        boss["hp_max"] = curves.boss_hp_max(floor)
    if missing_will:
        boss["will_max"] = curves.boss_will_max(floor)
    return boss, True


def _fill_spawn(stored_spawn: dict[str, Any], floor: int) -> tuple[dict[str, Any], bool]:
    """Fill hp_max/strike_power independently, each from its own presence check.

    A hostile's pair comes from the floor's D-FODDER curves, which is the same
    arithmetic ``roster.generate_roster`` runs; anything else keeps the flat
    numbers a persona's neutral spawn is generated with. Neither depends on the
    spawn's own key -- both are pure functions of ``floor`` -- so there is no
    stream to draw from and nothing for generation and fill to disagree about.
    """
    missing_hp = "hp_max" not in stored_spawn
    missing_strike = "strike_power" not in stored_spawn
    if not missing_hp and not missing_strike:
        return stored_spawn, False
    hostile = stored_spawn.get("actor_kind") == ActorKind.HOSTILE.value
    spawn = dict(stored_spawn)
    if missing_hp:
        spawn["hp_max"] = curves.hostile_hp_max(floor) if hostile else curves.HOSTILE_HP_MAX_DEFAULT
    if missing_strike:
        spawn["strike_power"] = curves.hostile_strike_power(floor) if hostile else curves.HOSTILE_STRIKE_POWER_DEFAULT
    return spawn, True


_BRAVEST_FIELDS = ("name", "will_max", "motif_id")


def _missing_bravest_fields(stored_event: dict[str, Any]) -> list[str]:
    """The D-BRAVEST fields a stored miniboss predates; always none for any other kind."""
    if stored_event["kind"] != FloorEventKind.MINIBOSS.value:
        return []
    return [field for field in _BRAVEST_FIELDS if field not in stored_event]


def _fill_bravest(
    stored_event: dict[str, Any], missing: list[str], seed: int, floor: int, existing: list[Persona]
) -> dict[str, Any]:
    """Fill each missing field independently; the copy is rewritten only alongside a newly drawn name."""
    derived = events_module.bravest_fields(seed, floor, stored_event["id"], existing)
    event = dict(stored_event)
    for field in missing:
        event[field] = derived[field]
    if "name" in missing:
        event["title"] = derived["title"]
        event["text"] = derived["text"]
    return event


def _fill_events(
    stored_events: list[dict[str, Any]], people: list[dict[str, Any]], seed: int, floor: int
) -> tuple[list[dict[str, Any]], list[str]]:
    """Fill every stored miniboss that predates D-BRAVEST, naming each filled event's id for the audit log."""
    floor_events = []
    filled_ids: list[str] = []
    # Validated lazily: only a miniboss needing a fill needs the collision check.
    existing_personas: list[Persona] | None = None
    for stored_event in stored_events:
        missing = _missing_bravest_fields(stored_event)
        if not missing:
            floor_events.append(stored_event)
            continue
        if existing_personas is None:
            existing_personas = [Persona.model_validate(persona) for persona in people]
        floor_events.append(_fill_bravest(stored_event, missing, seed, floor, existing_personas))
        filled_ids.append(stored_event["id"])
    return floor_events, filled_ids


def _fill_missing_fields(
    document: dict[str, Any], seed: int, floor: int
) -> tuple[dict[str, Any], bool, dict[str, Any]]:
    """Add only the contract fields a stored document predates, deriving each from its own key.

    Keys already present are copied through untouched: a stored floor wins, the
    same rule ``_cached`` applies to the seed. Presence is checked key by key
    rather than by catching a ``ValidationError``, so a document that is
    invalid for some unrelated reason surfaces as an error instead of being
    silently "repaired". An entity needing no fill is appended by reference,
    not copied, so the steady-state (already-filled) case -- the common one on
    this GET hot path -- does no extra per-request allocation.

    The third return value names which entities were actually filled, for the
    caller's audit log -- a bare "something changed" boolean can't tell a
    future reader which rooms or personas gained values. Spawns are named by
    position rather than by id, because a spawn entry has none.
    """
    changed = False
    events_missing = "events" not in document
    changed = changed or events_missing
    filled_room_ids: list[str] = []
    filled_persona_ids: list[str] = []

    rooms = []
    for stored_room in document["rooms"]:
        room, room_changed = _fill_room(stored_room, seed, floor)
        if room_changed:
            changed = True
            filled_room_ids.append(room["id"])
        rooms.append(room)

    people = []
    for stored_persona in document["personas"]:
        persona, persona_changed = _fill_persona(stored_persona, seed, floor)
        if persona_changed:
            changed = True
            filled_persona_ids.append(persona["id"])
        people.append(persona)

    floor_events, filled_miniboss_event_ids = _fill_events(document.get("events", []), people, seed, floor)
    changed = changed or bool(filled_miniboss_event_ids)

    spawns = []
    filled_spawn_indices: list[int] = []
    for index, stored_spawn in enumerate(document["spawns"]):
        spawn, spawn_changed = _fill_spawn(stored_spawn, floor)
        if spawn_changed:
            changed = True
            filled_spawn_indices.append(index)
        spawns.append(spawn)

    # A floor off the boss cadence carries no `boss` at all (D-CADENCE), and an
    # absent boss stays absent: there is nothing to fill and nothing to invent.
    has_boss = "boss" in document
    boss, boss_filled = _fill_boss(document["boss"], floor) if has_boss else ({}, False)
    changed = changed or boss_filled

    heal_on_kill_missing = "heal_on_kill" not in document
    stairs_room_missing = "stairs_room" not in document
    respawn_after_ticks_missing = RESPAWN_AFTER_TICKS_FIELD not in document
    # RFC 0009 B3 renamed the field from seconds to ticks; the old key is not in
    # the contract any more, so a document still carrying it has to lose it.
    legacy_respawn_present = LEGACY_RESPAWN_AFTER_S in document
    changed = (
        changed or heal_on_kill_missing or stairs_room_missing or respawn_after_ticks_missing or legacy_respawn_present
    )

    if not changed:
        return document, False, {}

    delta = {
        "filled_room_ids": filled_room_ids,
        "filled_persona_ids": filled_persona_ids,
        "filled_spawn_indices": filled_spawn_indices,
        "boss_filled": boss_filled,
        "events_filled": events_missing,
        "filled_miniboss_event_ids": filled_miniboss_event_ids,
        "heal_on_kill_filled": heal_on_kill_missing,
        "stairs_room_filled": stairs_room_missing,
        "respawn_after_ticks_filled": respawn_after_ticks_missing,
        "legacy_respawn_after_s_migrated": legacy_respawn_present,
    }
    # The already-filled boss, so a document predating both fields still lands
    # the stairs on a room that exists rather than on a missing key. A bossless
    # document has no such fallback and never needs one: it is generated with a
    # `stairs_room` from the start, so only a legacy boss floor can reach here
    # short of one. A document with neither key is not a legacy shape at all --
    # nothing generates or backfills into that state -- so it is named as a
    # violation here instead of falling through to `boss["room"]`'s KeyError.
    if stairs_room_missing and not has_boss:
        msg = f"floor {floor} document is missing both 'boss' and 'stairs_room' -- cannot backfill stairs_room"
        raise ValueError(msg)
    stairs_room = boss["room"] if stairs_room_missing else document["stairs_room"]
    filled = {
        **document,
        "rooms": rooms,
        "personas": people,
        "spawns": spawns,
        "heal_on_kill": document.get("heal_on_kill", curves.heal_on_kill(floor)),
        "stairs_room": stairs_room,
        RESPAWN_AFTER_TICKS_FIELD: document.get(RESPAWN_AFTER_TICKS_FIELD, _legacy_respawn_after_ticks(document)),
        "events": floor_events,
    }
    filled.pop(LEGACY_RESPAWN_AFTER_S, None)
    if has_boss:
        filled["boss"] = boss
    return filled, True, delta


def _legacy_respawn_after_ticks(document: dict[str, Any]) -> int:
    """A document written in seconds keeps its own wait, converted; one with no wait gets the default."""
    if LEGACY_RESPAWN_AFTER_S not in document:
        return curves.RESPAWN_AFTER_TICKS_DEFAULT
    return round(float(document[LEGACY_RESPAWN_AFTER_S]) * curves.TICKS_PER_LEGACY_SECOND)


async def read_floor(session: AsyncSession, world: str, floor: int, rotation: int | None = None) -> Floor | None:
    """Return ``(world, rotation, floor)``'s document, filling in-memory anything a legacy row predates.

    ``rotation`` of ``None`` is the world's current rotation
    (``floors.turn.current_rotation``, which never waits) -- the contract for a
    reader that resolves by event id, which carries no rotation. A reader that
    resolves by persona id passes the rotation the id carries. Never generates:
    a miss is ``None``.

    The fill is served, never written back here -- the player may already be
    standing on this floor, and a read is not the place to take a row lock or
    grow the audit log. ``migrate_floor_document``/``migrate_all_floor_documents``
    (fronted by ``python -m isekai_oracle.floors.migrate``) are the only path
    that persists a fill, each under its own durable before/after audit a read
    has no reason to create. A document that is invalid for a reason the fill
    cannot repair (missing both ``boss`` and ``stairs_room``, or otherwise not
    shaped like a floor at all) still raises ``FloorMigrationRequiredError``,
    since serving a guess there would be inventing state, not filling it.
    """
    served = rotation if rotation is not None else await turn.current_rotation(session, world)
    record = await _read_record(session, world, floor, served)
    if record is None:
        return None
    try:
        filled, changed, delta = _fill_missing_fields(record.document, record.seed, floor)
        if not changed:
            return _cached(record, record.seed)
        validated = Floor.model_validate(filled)
    except (KeyError, TypeError, ValueError) as exc:
        raise FloorMigrationRequiredError(world, floor) from exc
    LOGGER.warning(
        "floor_document_filled",
        extra={
            **get_logging_context(),
            "world": world,
            "floor": floor,
            "rotation": record.rotation,
            "seed": record.seed,
            **delta,
        },
    )
    return validated


async def migrate_all_floor_documents(
    session: AsyncSession,
    world: str,
    *,
    dry_run: bool = False,
    initiator: str = "operator",
    reason: str = "RFC 0009 B3 floor document migration",
) -> list[dict[str, Any]]:
    """Migrate every stored floor in one explicitly selected world.

    The command intentionally snapshots the row keys first: each individual
    migration retains the audited transaction and lock semantics of
    ``migrate_floor_document`` while a concurrent floor insert is left for a
    later invocation.
    """
    result = await session.execute(
        select(FloorRecord.world, FloorRecord.rotation, FloorRecord.floor)
        .where(col(FloorRecord.world) == world)
        .order_by(FloorRecord.world, FloorRecord.rotation, FloorRecord.floor)
    )
    rows = result.all()
    migrated: list[dict[str, Any]] = []
    for row_world, rotation, floor in rows:
        entry = await migrate_floor_document(
            session,
            str(row_world),
            int(floor),
            rotation=int(rotation),
            dry_run=dry_run,
            initiator=initiator,
            reason=reason,
        )
        if entry is not None:
            migrated.append(entry)
    return migrated


async def migrate_floor_document(  # noqa: PLR0913
    session: AsyncSession,
    world: str,
    floor: int,
    *,
    rotation: int = 0,
    dry_run: bool = False,
    initiator: str = "operator",
    reason: str = "RFC 0009 B3 floor document migration",
) -> dict[str, Any] | None:
    """Migrate one stored floor of one rotation explicitly, with a durable before/after audit.

    A dry run computes the exact rewrite without taking a lock or writing. A
    real run records the complete original and rewritten documents in the same
    transaction as the update, so the audit row is the rollback source.
    """
    record = (
        await _read_record(session, world, floor, rotation)
        if dry_run
        else await _read_record_for_update(session, world, floor, rotation)
    )
    if record is None:
        return None

    before = deepcopy(record.document)
    after, changed, delta = _fill_missing_fields(before, record.seed, floor)
    result: dict[str, Any] = {
        "world": world,
        "floor": floor,
        "rotation": rotation,
        "changed": changed,
        "before": before,
        "after": after,
        "delta": delta,
    }
    if dry_run or not changed:
        return result

    # The id is minted here rather than read back from the server default, so
    # the migration id survives the commit without a flush or a refresh.
    migration_id = uuid4()
    audit = ActivityLog(
        id=migration_id,
        action=ActivityAction.UPDATE,
        resource_type=FLOOR_MIGRATION_RESOURCE,
        resource_id=record.id,
        details={
            "world": world,
            "floor": floor,
            "rotation": rotation,
            "before": before,
            "after": after,
            "timestamp": datetime.now(UTC).isoformat(),
            "initiator": initiator,
            "reason": reason,
            "delta": delta,
        },
    )
    record.document = after
    session.add(record)
    session.add(audit)
    await session.commit()
    result["migration_id"] = migration_id
    LOGGER.warning(
        "floor_document_migrated",
        extra={
            **get_logging_context(),
            "world": world,
            "floor": floor,
            "rotation": rotation,
            "seed": record.seed,
            "migration_id": str(migration_id),
            **delta,
        },
    )
    return result


async def rollback_floor_migration(
    session: AsyncSession,
    migration_id: UUID,
    *,
    initiator: str = "operator",
    reason: str = "rollback of RFC 0009 B3 floor document migration",
) -> dict[str, Any]:
    """Restore a migrated floor from its durable audit snapshot.

    Rollback refuses to overwrite a subsequent change: the stored document
    must still equal the audited ``after`` value. It returns the restored
    document as stored, not a ``Floor``: the snapshot is the pre-migration
    shape, which the strict contract read rejects until it is migrated again.
    An audit row written before the wheel carries no ``rotation`` and is
    rotation 0, which is the only rotation that existed then.
    """
    result = await session.execute(
        select(ActivityLog).where(
            ActivityLog.id == migration_id,
            ActivityLog.resource_type == FLOOR_MIGRATION_RESOURCE,
        )
    )
    audit: ActivityLog | None = result.scalar_one_or_none()
    if audit is None:
        message = f"floor migration {migration_id} was not found"
        raise LookupError(message)

    details = audit.details
    record = await _read_record_for_update(
        session, str(details["world"]), int(details["floor"]), int(details.get("rotation", 0))
    )
    if record is None:
        message = f"floor {details['floor']} in world {details['world']} was not found"
        raise LookupError(message)
    if record.document != details["after"]:
        message = "floor document changed after migration; refusing unsafe rollback"
        raise RuntimeError(message)

    before = deepcopy(record.document)
    after: dict[str, Any] = deepcopy(details["before"])
    rollback_audit = ActivityLog(
        action=ActivityAction.UPDATE,
        resource_type=FLOOR_MIGRATION_RESOURCE,
        resource_id=record.id,
        details={
            "world": record.world,
            "floor": record.floor,
            "rotation": record.rotation,
            "before": before,
            "after": after,
            "timestamp": datetime.now(UTC).isoformat(),
            "initiator": initiator,
            "reason": reason,
            "rollback_of": str(migration_id),
        },
    )
    record.document = after
    session.add(record)
    session.add(rollback_audit)
    await session.commit()
    return after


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
    ``checkpoint``, ``stairs_room``, ``heal_on_kill`` or ``rumors`` ever changes,
    because a player may be standing in those rooms and the rumor pool is a
    floor's own record. A document that predates a contract field first gets the
    same fill as the explicit migration, from the same keyed functions, so a
    missing field is added and nothing present moves. ``personas`` and ``spawns``
    are the two lists a death legitimately moves.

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
    """
    record = await _read_record_for_update(session, world, floor, personas_module.persona_rotation(dead_persona_id))
    if record is None:
        msg = f"no floor {floor} in world {world} to backfill"
        raise LookupError(msg)

    document: dict[str, Any] = dict(record.document)
    document, _, _ = _fill_missing_fields(document, record.seed, floor)
    personas: list[dict[str, Any]] = [dict(entry) for entry in document["personas"]]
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
    ``apply_backfill`` reads it. Locked through ``_read_record_for_update``,
    which refreshes the row: a job read this floor before its model call, in
    this same session, and without the refresh it would write over a sibling's
    line. ``source: recorded`` is never written -- absent means recorded.

    ``NOT_APPLICABLE`` when the floor or the persona is gone or the persona is
    retired, ``ALREADY_MODEL`` when a concurrent or redriven job already wrote
    it, ``APPLIED`` otherwise. Every return ends the transaction, so the row
    lock is released before the caller's own terminal write.
    """
    record = await _read_record_for_update(session, world, floor, personas_module.persona_rotation(persona_id))
    stored = None if record is None else next((p for p in record.document["personas"] if p["id"] == persona_id), None)
    if record is None or stored is None or stored.get("retired"):
        await session.commit()
        return PersonaTextOutcome.NOT_APPLICABLE
    if stored.get("source") == PERSONA_TEXT_SOURCE_MODEL:
        await session.commit()
        return PersonaTextOutcome.ALREADY_MODEL

    rewritten = {**stored, "text": text, "source": PERSONA_TEXT_SOURCE_MODEL}
    filled, _ = _fill_persona(rewritten, record.seed, floor)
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

    Locked through ``_read_record_for_update`` for ``apply_persona_text``'s
    reason. ``name`` is checked against ``PersonaName`` (1 to 40 characters)
    before the lock is taken, and raises ``ValidationError`` when it is not
    one; it is never cut.

    ``NOT_APPLICABLE`` when the floor is gone, ``ALREADY_NAMED`` when a
    concurrent or redriven job already named it, ``APPLIED`` otherwise. Every
    return ends the transaction, so the row lock is released before the
    caller's own terminal write.
    """
    valid = _FLOOR_NAME_ADAPTER.validate_python(name)
    record = await _read_record_for_update(session, world, floor, rotation)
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


async def _read_record_for_update(session: AsyncSession, world: str, floor: int, rotation: int) -> FloorRecord | None:
    """``_read_record`` with the row lock a read-modify-write of the document needs.

    ``populate_existing`` refreshes a row already in the session's identity
    map. Sessions use ``expire_on_commit=False`` (``db/session.py``), so
    ``FOR UPDATE`` alone returns the locked row's *stale* ``record.document``
    to a session that loaded it earlier and still holds it, and that writer
    would put its change on top of the old document, wiping whatever landed in
    between -- a sibling persona's line, or a backfill. The identity map holds
    a row weakly, so whether a session still has it depends on who kept a
    reference; a lock that is only correct when nobody did is not one.
    """
    result = await session.execute(
        select(FloorRecord)
        .where(col(FloorRecord.world) == world, col(FloorRecord.rotation) == rotation, col(FloorRecord.floor) == floor)
        .with_for_update()
        .execution_options(populate_existing=True)
    )
    record: FloorRecord | None = result.scalar_one_or_none()
    return record


async def on_floor_entered(session: AsyncSession, world: str, floor: int) -> None:
    """Entering floor N generates floor N+1 of the current rotation, at most once, never raising.

    A floor the oracle cannot build must not take the fight down with it: the
    game is mid-descent and has nothing useful to do with the exception, so it
    is logged here and swallowed. The player only meets the failure on arrival,
    by which time the endpoint trigger has had another chance to fix it.

    Reachable from the credit ingest path, so the rotation is
    ``turn.current_rotation`` -- never the bounded wait -- and its lookup sits
    inside the guard with everything else.
    """
    next_floor = floor + 1
    stage = "read"
    rotation: int | None = None
    try:
        rotation = await turn.current_rotation(session, world)
        if await _read_record(session, world, next_floor, rotation) is not None:
            return
        stage = "generate"
        await generate_floor(
            session,
            world,
            next_floor,
            seed_for_world(world),
            GenerationOptions(rotation=rotation),
        )
    except Exception:
        # Rolled back before logging: swallowing the exception without also
        # clearing the failed transaction would hand the caller a session that
        # rejects every subsequent statement.
        await session.rollback()
        LOGGER.warning(
            "floor_generation_failed",
            extra={
                **get_logging_context(),
                "world": world,
                "floor": next_floor,
                "rotation": rotation,
                "stage": stage,
            },
            exc_info=True,
        )
