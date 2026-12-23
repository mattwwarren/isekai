"""Generate a floor once, and decide when to generate the next one (D-FLOOR).

Two things trigger generation, deliberately: the ingest path, when an actor's
recorded depth increases, and the floor-entered endpoint. They key on
different facts -- progress increasing versus the floor's row existing -- so a
generation the ingest path drops is still recoverable through the endpoint.

A floor is keyed ``(world, rotation, floor)`` (RFC 0010 D-WHEEL). ``generate_floor`` and
``floors.fill.read_floor`` serve the world's current rotation unless told one,
through ``floors.turn.current_rotation``, which never waits; the one read that
may wait on a turn is the GET route, which resolves
``floors.turn.serving_rotation`` itself and passes the result in. A rotation's
seed is the world seed turned by keyed RNG (``seed_for_rotation``), the
identity at rotation zero, so rotation zero generates exactly what it generated
before the wheel. From rotation one, a floor generated on a miss reads the run
that turned the wheel to its rotation (``floors.turn.previous_run``) and
carries that record's rumors whenever the record is non-empty, for every world;
rotation zero never reads the record (RFC 0010 D-MEMORY). On the same miss it reads the rotation
grammar's stored moves for its rotation (``floors.turn.stored_moves``, RFC 0010
A5), rechecks them against that record and builds the floor with them; moves
that fail the recheck, or fail to apply, build it without them, and never fail
the serve. The world's answer (RFC 0013 A5), stored beside them by the wipe,
is read before the recheck and survives a refusal; it applies only under the
producer gate (``MintContext.stat_blocks``), and off it is dropped whole, so
the floor is byte-identical to one with no answer. Floor 0 of a rotation is
built by the close after the answer is stored, so it takes the answer too. A
stored floor is never edited by a move, so a lean
(D-LEAN in ARCHITECTURE.md) aimed at a floor already stored
is inert there, as any move is. The same miss reads the lost persona stored
for this floor of its rotation (``floors.turn.stored_lost``, RFC 0019 A2) and
places her on it; she reaches no floor already stored.

A stored document is immutable except where a writer in ``floors.writers``
says otherwise. Generation itself stays sync and pure and stores the recorded
text; when the gate is on, the winning insert enqueues one ``generation_job``
per persona, and from rotation one a floor-name job for a floor the previous
run touched, in its own transaction, and a scheduler registered by
``main.lifespan`` starts them after the commit. This module imports no
service, so it owns no model call.
"""

from __future__ import annotations

import hashlib
import logging
from collections.abc import Callable, Sequence
from dataclasses import dataclass, replace
from functools import cache
from typing import Any
from uuid import UUID

from sqlalchemy.dialects.postgresql import insert as pg_insert
from sqlalchemy.ext.asyncio import AsyncSession
from sqlmodel import col

from isekai_oracle.contract.common import FloorEventKind
from isekai_oracle.contract.floor import Floor, FloorEvent, Persona
from isekai_oracle.contract.rotation import RotationMove
from isekai_oracle.core.logging import get_logging_context
from isekai_oracle.domain.run_record import PreviousRun
from isekai_oracle.floors import curves, encounters, fill, rotation_moves, stat_block, turn
from isekai_oracle.floors import personas as personas_module
from isekai_oracle.floors.document import build_remembered_floor_document
from isekai_oracle.floors.keyed_rng import keyed_random
from isekai_oracle.floors.persona_source import PersonaSource, RecordedPersonaSource
from isekai_oracle.floors.store import read_record
from isekai_oracle.models.floor import FloorRecord
from isekai_oracle.models.generation_job import GenerationJob, GenerationJobKind
from isekai_oracle.models.invention_job import JobStatus

LOGGER = logging.getLogger(__name__)

# floor_record.seed is a 32-bit signed column, so the derived seed is masked
# into that range rather than widened -- a world seed has no need of 64 bits.
SEED_MASK = 0x7FFFFFFF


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

    ``ISEKAI_SPAWN_ATTRIBUTES`` (RFC 0012 A2) is read once per build, on a miss
    only, so one floor never mixes derived and absent blocks; a stored row is
    returned as stored whichever way the gate is set. ``ISEKAI_FLOOR_POINTS``
    (RFC 0021 A1) is read the same way, once on a miss, and both builds
    ``_build_with_moves`` may make share that one answer.
    """
    chosen = options or _DEFAULT_OPTIONS
    served = chosen.rotation if chosen.rotation is not None else await turn.current_rotation(session, world)
    rotation_seed = seed_for_rotation(seed, served)
    existing = await read_record(session, world, floor, served)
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
    lost = await turn.stored_lost(session, world, served, floor)
    floor_points = encounters.floor_points_enabled()
    document, moves_note = _build_with_moves(
        personas_module.MintContext(
            floor, rotation_seed, served, stat_block.derivation_enabled(), lost, floor_points=floor_points
        ),
        world,
        persona_source,
        previous,
        stored_moves,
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
    if won:
        _log_build_notes(key, document, moves_note, floor_points=floor_points)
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

    stored = await read_record(session, world, floor, served)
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
    A refused list can still carry the world's answer (RFC 0013 A5), which
    applied: ``moves`` is then the answer alone, logged on the unapplied
    event. ``move_count`` is ``len(stored)``, so it counts a stored answer,
    where ``turn``'s ``rotation_moves_stored`` counts offered moves only.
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
                    # Kin moves this floor stored but could not apply: the decade had no headroom (RFC 0019 A1).
                    "kin_dropped": self.moves.kin_dropped,
                    # A lean's enum and ints (RFC 0012 proposal D-LEAN), never model text; None where none applied.
                    "ambient_type": None if self.moves.ambient is None else self.moves.ambient.damage_type.value,
                    "ambient_intensity": None if self.moves.ambient is None else self.moves.ambient.intensity,
                    "resilience": self.moves.resilience,
                    **self._answer_fields(),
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
                **self._answer_fields(),
            },
        )

    def _answer_fields(self) -> dict[str, int | str | None]:
        """The answer that applied (RFC 0013 A5): an int and two enum values, never model text; None where none did."""
        answer = self.moves.answer
        if answer is None:
            return {"answer_strength": None, "answer_attribute": None, "answer_damage_type": None}
        return {
            "answer_strength": answer.strength,
            "answer_attribute": answer.attribute,
            "answer_damage_type": None if answer.damage_type is None else answer.damage_type.value,
        }


def _log_build_notes(key: _FloorKey, document: Floor, moves_note: _MovesNote | None, *, floor_points: bool) -> None:
    """Say what the winning build did that its document does not: called once, only for the insert that won.

    What became of the stored moves, always. Under the point pool (RFC 0021
    A1), two things more: ``roster_shift_deferred``, a ``roster_mix`` this
    floor did not take because the pool does not scale until A2 (#1286), which
    ``rotation_moves_applied`` alone would report as applied; and
    ``floor_points_unplaced``, the points the floor's rooms had no space for.
    """
    if moves_note is not None:
        moves_note.log(key)
        if floor_points and moves_note.moves.shift:
            LOGGER.warning("roster_shift_deferred", extra={**key.log_fields(), "shift": moves_note.moves.shift})
    pool = encounters.floor_pool(key.floor)
    if document.point_total is not None and document.point_total < pool:
        LOGGER.warning(
            "floor_points_unplaced",
            extra={
                **key.log_fields(),
                "pool": pool,
                "placed": document.point_total,
                "unplaced": pool - document.point_total,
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

    The world's answer (RFC 0013 A5) survives a refused list (``_floor_moves``
    keeps it), so a refused list with an answer builds with the answer alone
    and logs the refusal. With the producer gate off (``context.stat_blocks``)
    the answer is dropped here, before anything is built or logged, so an
    answer-only list builds and logs exactly what no moves would (R1); the
    roster ignores it too, so the floor is byte-identical either way. The
    application-error rebuild drops it with everything else.

    Kin spend from the decade's budget (RFC 0019 A1): the headroom is
    ``curves.kin_headroom`` under the same unlock that draws the floor's own
    personas (``personas_module.admits(previous)``), so a rotation that admits
    no one applies no kin, and an admitted decade never holds more than two. A
    floor whose only effect is a dropped kin move differs from ``NO_MOVES``
    through ``kin_dropped``, so it builds here and logs it.
    """
    note: _MovesNote | None = None
    if stored:
        try:
            headroom = curves.kin_headroom(
                context.seed,
                context.rotation,
                curves.decade_of(context.floor),
                admitted=personas_module.admits(previous),
            )
            moves, reason = _floor_moves(stored, previous, context.floor, headroom)
            if not context.stat_blocks:
                moves = replace(moves, answer=None)
            if moves != rotation_moves.NO_MOVES:
                built = build_remembered_floor_document(context, world, persona_source, previous, moves=moves)
                return built, _MovesNote(moves, len(stored), reason)
            if reason is not None:
                note = _MovesNote(moves, len(stored), reason)
        except Exception as exc:
            note = _MovesNote(rotation_moves.NO_MOVES, len(stored), REASON_APPLICATION_ERROR, type(exc).__name__)
    return build_remembered_floor_document(context, world, persona_source, previous), note


def _floor_moves(
    stored: Sequence[RotationMove], previous: PreviousRun | None, floor: int, headroom: int
) -> tuple[rotation_moves.FloorMoves, str | None]:
    """``floor``'s view of the stored moves after the recheck, or no moves and why (fail closed, R6).

    A rotation with no previous run has no record to check a lineage against,
    so none apply. Otherwise the whole stored list is rechecked: over the
    budget, any ``add_standing`` naming nobody the record shows killed on its
    floor, or any lean the reply's check would refuse (a floor the record does
    not show shaped, a type the vocabulary does not offer, a second lean on a
    floor; D-LEAN in ARCHITECTURE.md), and none of
    the list's offered moves applies.

    The world's answer (RFC 0013 A5) is read before the recheck and kept on
    both refusal paths: it is derived, not offered, needs no previous run and
    has no record check, so a refused list never voids it. Those paths return
    the answer alone (``NO_MOVES`` when none is stored).
    """
    held = rotation_moves.FloorMoves(answer=rotation_moves.stored_answer(stored))
    if previous is None:
        return held, REASON_NO_PREVIOUS_RUN
    refusals = rotation_moves.check_moves(
        stored,
        rotation_moves.record_lineages(previous.record),
        rotation_moves.record_shaped_floors(previous.record),
    )
    if refusals:
        return held, refusals[0].code.value
    return rotation_moves.floor_moves(stored, floor, kin_headroom=headroom), None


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
    return await _enqueue_document_job(session, key, GenerationJobKind.FLOOR_NAME, subject)


async def _enqueue_document_job(
    session: AsyncSession, key: _FloorKey, kind: GenerationJobKind, subject: str
) -> list[UUID]:
    """One ``queued`` job of ``kind`` for the floor document ``subject``; empty when the key already has one."""
    result = await session.execute(
        pg_insert(GenerationJob)
        .values(
            kind=kind,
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


async def on_floor_entered(session: AsyncSession, world: str, floor: int) -> None:
    """Entering floor N generates floor N+1, and near floor five prepares its taunt; never raising.

    The taunt's line (D-TAUNT) is asked for on entering floor four, which is
    when floor five is generated, so the model has two floors of headroom
    before anybody can best its bravest (#1256). Entering floor five asks
    again, which reaches a floor stored before this existed; the job's unique
    key makes the second ask a no-op. Live mode only, like every generation job.
    """
    await _generate_next_floor(session, world, floor)
    if floor in (curves.TAUNT_FLOOR - 1, curves.TAUNT_FLOOR) and turn.model_jobs_on():
        await _ensure_taunt_line(session, world)


async def _generate_next_floor(session: AsyncSession, world: str, floor: int) -> None:
    """Generate floor N+1 of the current rotation, at most once, never raising.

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
        if await read_record(session, world, next_floor, rotation) is not None:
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


def named_bravest(document: Floor) -> FloorEvent | None:
    """The bravest a floor holds (D-BRAVEST): its named miniboss event, or ``None``, as most floor fives have."""
    return next(
        (event for event in document.events if event.kind is FloorEventKind.MINIBOSS and event.name is not None), None
    )


async def _ensure_taunt_line(session: AsyncSession, world: str) -> None:
    """Enqueue the current rotation's ``taunt_line`` job once floor five is stored and holds a bravest (#1256).

    Gated on the bravest here, although the job's handler refuses such a floor
    too: a floor five without one is the ordinary case, and a job for it would
    end ``rejected`` and log a fallback for nothing wrong. A failure is logged
    as ``taunt_line_job_enqueue_failed`` and swallowed, for
    ``_generate_next_floor``'s reason; the taunt is then asked for on demand.
    """
    rotation: int | None = None
    try:
        rotation = await turn.current_rotation(session, world)
        key = _FloorKey(world, curves.TAUNT_FLOOR, rotation)
        document = await fill.read_floor(session, world, key.floor, rotation=rotation)
        if document is None or named_bravest(document) is None:
            return
        job_ids = await _enqueue_taunt_line_job(session, key, document.id)
        await session.commit()
    except Exception as exc:
        # Rolled back for the caller's sake, as in ``_generate_next_floor``.
        await session.rollback()
        LOGGER.warning(
            "taunt_line_job_enqueue_failed",
            extra={
                **get_logging_context(),
                "world": world,
                "floor": curves.TAUNT_FLOOR,
                "rotation": rotation,
                "error_type": type(exc).__name__,
            },
        )
        return
    _schedule_committed(job_ids, "taunt_line_job_schedule_failed", key.log_fields())


async def _enqueue_taunt_line_job(session: AsyncSession, key: _FloorKey, subject: str) -> list[UUID]:
    """One ``queued`` taunt-line job for the floor document ``subject``, a no-op if it already has one."""
    return await _enqueue_document_job(session, key, GenerationJobKind.TAUNT_LINE, subject)
