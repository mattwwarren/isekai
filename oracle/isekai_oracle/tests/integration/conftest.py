"""Shared fixtures for integration tests."""

import asyncio
import contextlib
import json
import logging
from collections.abc import (
    AsyncGenerator,
    Awaitable,
    Callable,
    Generator,
    Iterable,
    Iterator,
    MutableMapping,
    Sequence,
)
from contextlib import contextmanager
from dataclasses import dataclass, field
from datetime import UTC, datetime
from pathlib import Path
from types import ModuleType, TracebackType
from typing import Any, Self, cast
from uuid import UUID, uuid4

import pytest
from fastapi import FastAPI
from prometheus_client import Counter
from pydantic import JsonValue
from sqlalchemy import event, func, select, update
from sqlalchemy.dialects.postgresql import insert as pg_insert
from sqlalchemy.engine import Connection
from sqlalchemy.exc import DBAPIError
from sqlalchemy.ext.asyncio import AsyncEngine, AsyncSession, async_sessionmaker
from sqlmodel import col

from isekai_oracle.api import link_capabilities
from isekai_oracle.balance import check
from isekai_oracle.balance.check import ACCEPTED
from isekai_oracle.contract import validate
from isekai_oracle.contract.common import FloorEventKind, RoomKind, SocialBreakState, Verb
from isekai_oracle.contract.effect import Effect
from isekai_oracle.contract.event import Event
from isekai_oracle.contract.floor import Floor, FloorEvent
from isekai_oracle.contract.link_death import DeathPayload
from isekai_oracle.contract.link_report import RunEndedPayload, RunEndReason
from isekai_oracle.contract.link_session import Account
from isekai_oracle.contract.skill import Skill
from isekai_oracle.core.config import settings
from isekai_oracle.db.session import get_session
from isekai_oracle.domain import run_record
from isekai_oracle.domain.credit import use_count_from_proficiency
from isekai_oracle.domain.run_record import Fact, PersonaKilled, RunRecord, VerbUsed
from isekai_oracle.floors import turn
from isekai_oracle.floors.rotation_moves import StoredMoves, dump_moves
from isekai_oracle.floors.service import (
    GenerationOptions,
    generate_floor,
    register_generation_job_scheduler,
    seed_for_world,
)
from isekai_oracle.invention import offer_progress
from isekai_oracle.invention import service as invention_service
from isekai_oracle.invention.offer_progress import GenerationProgress
from isekai_oracle.invention.service import crossing_to_json
from isekai_oracle.main import app
from isekai_oracle.models.activity_log import ActivityLog
from isekai_oracle.models.actor_event_window import ActorEventWindow
from isekai_oracle.models.actor_progress import ActorProgress
from isekai_oracle.models.body import Body
from isekai_oracle.models.floor import FloorRecord
from isekai_oracle.models.generation_job import GenerationJobKind
from isekai_oracle.models.ingested_event import IngestedEvent
from isekai_oracle.models.invention_job import InventionJob, JobStatus
from isekai_oracle.models.membership import Membership
from isekai_oracle.models.mined_motif import MinedMotif, MinedMotifStatus
from isekai_oracle.models.organization import Organization
from isekai_oracle.models.run import Run, RunReason
from isekai_oracle.models.skill import GrantedSkill
from isekai_oracle.models.user import User
from isekai_oracle.models.verb_proficiency import VerbProficiency
from isekai_oracle.models.vital_credit import VitalCredit, VitalKind
from isekai_oracle.models.world_record import WorldRecord
from isekai_oracle.motifs.engine import MotifEngine, SkillFire
from isekai_oracle.motifs.loader import load_shipped_motifs
from isekai_oracle.motifs.run_summary import record_section
from isekai_oracle.motifs.tracker import MotifCrossing
from isekai_oracle.services import body_service, generation_job_service, link_service, run_service
from isekai_oracle.tests.helpers.asgi import RECEIVE_TIMEOUT_S, AsgiConnection
from isekai_oracle.tests.helpers.contract_fixtures import (
    grant_report_frame,
    link_message_fixture,
    payload_of,
    world_shaped_frame,
)
from isekai_oracle.tests.helpers.effects import make_skill
from isekai_oracle.tests.helpers.events import make_ctx, make_event
from isekai_oracle.tests.helpers.invention import (
    DODGE_THEN_STRIKE,
    FakeClock,
    StubClient,
    _run_one,
    _serve,
    generation_jobs_for,
    jobs_of_kind,
    make_crossing,
    valid_response,
    verdict,
)
from isekai_oracle.tests.helpers.logs import capture_logs, logged_named, logged_text
from isekai_oracle.tests.helpers.run_records import fold_facts

DEFAULT_TEST_ORG_ID = "00000000-0000-0000-0000-000000000000"

FOR_UPDATE_MARKER = "FOR UPDATE"

PROMPT_HASH = "sha256:0000000000000000"


@pytest.fixture
def actor_factory() -> Callable[[], str]:
    """A factory for fresh contract-side actor ids, so rows never collide across the suite.

    Returns a callable rather than a single id: a test that needs two distinct
    actors calls it twice, which a plain value fixture cannot express.
    """

    def _make() -> str:
        return f"player:{uuid4()}"

    return _make


@pytest.fixture
def grant_skill(session: AsyncSession) -> Callable[..., Awaitable[GrantedSkill]]:
    """A factory for persisted ``GrantedSkill`` rows, mirroring ``actor_factory``'s callable shape.

    Builds the row through the same helpers ``invention.service._grant`` uses,
    so a fixture row and a real grant cannot drift apart in the shape of the
    two JSON columns. Keyword overrides set columns directly, which is how a
    test pins a proficiency, a lineage, or an ``evolved_at`` it wants to assert
    against.

    ``motif_id`` is the one override that is *not* a column write: it is popped
    out and steered into the crossing instead, so the trigger, the provenance
    and the column all name the same motif the way a real grant does. Popping it
    is also what stops it colliding with the ``motif_id=`` keyword the
    ``GrantedSkill`` call below already binds.

    ``effects`` is popped the same way, into the skill document rather than a
    column: a test that grants a skill carrying a ``shape`` (RFC 0012 proposal)
    names its effects, and ``skill_json=`` would collide with the keyword below.
    """

    async def _make(actor: str, **overrides: object) -> GrantedSkill:
        skill_id = str(overrides.pop("id", "") or f"skill:{uuid4()}")
        lineage = [str(parent) for parent in cast("Sequence[object]", overrides.pop("lineage", ()))]
        motif_id = overrides.pop("motif_id", None)
        effects = cast("Sequence[Effect] | None", overrides.pop("effects", None))
        crossing = make_crossing(actor=actor, **({"motif_id": motif_id} if motif_id is not None else {}))
        skill = make_skill(
            effects,
            id=skill_id,
            lineage=lineage,
            trigger=crossing.motif_id,
            provenance={
                "motif_id": crossing.motif_id,
                "event_ids": list(crossing.event_ids),
                "prompt_hash": PROMPT_HASH,
            },
        )
        row = GrantedSkill(
            id=skill_id,
            actor=actor,
            skill_json=skill.model_dump(mode="json", by_alias=True),
            motif_id=crossing.motif_id,
            crossing_json=crossing_to_json(crossing),
            prompt_hash=PROMPT_HASH,
            **overrides,
        )
        session.add(row)
        await session.commit()
        await session.refresh(row)
        return row

    return _make


GrantSkillFactory = Callable[..., Awaitable[GrantedSkill]]


async def _taught_jobs(session: AsyncSession, actor: str) -> list[InventionJob]:
    """Return teaching jobs for ``actor`` across the link integration suites."""
    session.expire_all()
    result = await session.execute(
        select(InventionJob).where(col(InventionJob.actor) == actor, col(InventionJob.teacher_persona_id).is_not(None))
    )
    return list(result.scalars().all())


def _legacy_floor_document(world: str, floor: int, seed: int) -> dict[str, Any]:
    """A floor document in the shape stored before this contract grew room sizes and stats.

    Deliberately hand-built rather than derived by stripping a generated one:
    the point of the fixture is a row that predates the new fields, and a
    stripped document would silently start carrying them the moment the
    generator changed.
    """
    return {
        "id": f"floor:{world}:{floor}",
        "world": world,
        "floor": floor,
        "seed": seed,
        "rooms": [
            {"id": "room:0", "kind": "entry", "depth": 0},
            {"id": "room:1", "kind": "boss", "depth": 1},
        ],
        "edges": [["room:0", "room:1"]],
        "spawns": [
            {
                "room": "room:1",
                "actor_kind": "hostile",
                "archetype": "husk",
                "telegraph_tier": 1,
                "count": 1,
                "persona_id": None,
            }
        ],
        "personas": [],
        "rumors": [],
        "boss": {"room": "room:1", "archetype": "the-warden", "telegraph_tier": 1},
        "checkpoint": "room:0",
    }


@pytest.fixture
def legacy_floor_record(
    session: AsyncSession,
) -> Callable[..., Awaitable[FloorRecord]]:
    """Persist a floor row whose document predates this contract's newer fields.

    Returns a callable rather than a row, like ``actor_factory``: a test that
    needs two floors, or one with pinned personas, cannot express that through
    a fixed-value fixture. Keyword overrides replace top-level document keys,
    so a caller can pin exactly the rooms, personas or boss it wants to assert
    survived the fill untouched. ``drop`` names keys to leave out entirely,
    which an override cannot express -- a bossless floor (D-CADENCE) is the
    absence of a key, not a key set to anything.
    """

    async def _make(world: str, floor: int, seed: int, drop: Sequence[str] = (), **overrides: object) -> FloorRecord:
        document: dict[str, Any] = {**_legacy_floor_document(world, floor, seed), **overrides}
        for key in drop:
            document.pop(key, None)
        record = FloorRecord(world=world, floor=floor, seed=seed, document=document)
        session.add(record)
        await session.commit()
        await session.refresh(record)
        return record

    return _make


LegacyFloorFactory = Callable[..., Awaitable[FloorRecord]]


async def _stored_document(session: AsyncSession, world: str, floor: int, rotation: int = 0) -> dict[str, Any]:
    """Read the row itself, so a persisted fill can be told apart from a filled response."""
    result = await session.execute(
        select(FloorRecord).where(
            col(FloorRecord.world) == world, col(FloorRecord.rotation) == rotation, col(FloorRecord.floor) == floor
        )
    )
    record: FloorRecord = result.scalar_one()
    await session.refresh(record)
    document: dict[str, Any] = record.document
    return document


async def _record_count(session: AsyncSession, world: str, floor: int, rotation: int = 0) -> int:
    """How many rows store ``(world, rotation, floor)``: one once generated, never two."""
    result = await session.execute(
        select(func.count())
        .select_from(FloorRecord)
        .where(col(FloorRecord.world) == world, col(FloorRecord.rotation) == rotation, col(FloorRecord.floor) == floor)
    )
    return int(result.scalar_one())


async def floor_row(session: AsyncSession, world: str, floor: int, rotation: int = 0) -> FloorRecord | None:
    """The stored row of ``(world, rotation, floor)``, re-read rather than taken from the identity map."""
    result = await session.execute(
        select(FloorRecord)
        .where(col(FloorRecord.world) == world, col(FloorRecord.rotation) == rotation, col(FloorRecord.floor) == floor)
        .execution_options(populate_existing=True)
    )
    record: FloorRecord | None = result.scalar_one_or_none()
    return record


async def _job_count(session: AsyncSession, actor: str) -> int:
    result = await session.execute(
        select(func.count()).select_from(InventionJob).where(col(InventionJob.actor) == actor)
    )
    return int(result.scalar_one())


def _fire(actor: str, motif_id: str = DODGE_THEN_STRIKE, **event_overrides: object) -> SkillFire:
    """Build a ``SkillFire`` for ``actor``, with the triggering event's field pinned by override."""
    ev = make_event(actor=actor, **event_overrides)
    return SkillFire(actor=actor, motif_id=motif_id, event_ids=(ev.id,), t_ticks=ev.t_ticks, event=ev)


async def _vital(session: AsyncSession, actor: str, kind: VitalKind) -> VitalCredit | None:
    result = await session.execute(
        select(VitalCredit).where(col(VitalCredit.actor) == actor, col(VitalCredit.kind) == kind)
    )
    row: VitalCredit | None = result.scalar_one_or_none()
    if row is not None:
        await session.refresh(row)
    return row


async def _seed_vitals(
    session: AsyncSession,
    actor: str,
    proficiency: float,
    kinds: Iterable[VitalKind] = tuple(VitalKind),
    updated_at: datetime | None = None,
) -> None:
    """Every kind in ``kinds`` at one proficiency, so a per-kind drop is readable as a per-kind drop.

    Defaults to all of them, which is what a test asserting the decay reaches
    the whole body wants; a caller naming one kind is isolating that kind.
    ``updated_at`` backdates the rows for a retention test (#210); left
    ``None``, the column is omitted and the server default stamps it.
    """
    stamp: dict[str, datetime] = {} if updated_at is None else {"updated_at": updated_at}
    for kind in kinds:
        session.add(
            VitalCredit(
                actor=actor,
                kind=kind,
                use_count=use_count_from_proficiency(proficiency),
                proficiency=proficiency,
                **stamp,
            )
        )
    await session.commit()


async def _seed_actor_progress(  # noqa: PLR0913 - test helper pins all progress fields callers need
    session: AsyncSession,
    actor: str,
    updated_at: datetime,
    *,
    last_hp_pct: float | None = None,
    last_target_will_pct: float | None = None,
    last_seen_floor: int = 0,
) -> None:
    """One ``actor_progress`` row with a pinned ``updated_at``, the idle signal the retention command reads."""
    session.add(
        ActorProgress(
            actor=actor,
            last_hp_pct=last_hp_pct,
            last_target_will_pct=last_target_will_pct,
            last_seen_floor=last_seen_floor,
            updated_at=updated_at,
        )
    )
    await session.commit()


async def _seed_verb(
    session: AsyncSession, actor: str, verb: Verb, use_count: float = 0.0, updated_at: datetime | None = None
) -> None:
    """One ``verb_proficiency`` row; ``updated_at`` follows ``_seed_vitals``'s rule (``None`` omits it)."""
    stamp: dict[str, datetime] = {} if updated_at is None else {"updated_at": updated_at}
    session.add(VerbProficiency(actor=actor, verb=verb, use_count=use_count, **stamp))
    await session.commit()


async def _seed_window(session: AsyncSession, actor: str, updated_at: datetime) -> None:
    """One empty ``actor_event_window`` row with a pinned ``updated_at``, read as liveness only."""
    session.add(ActorEventWindow(actor=actor, events=[], updated_at=updated_at))
    await session.commit()


async def _stamps(session: AsyncSession, actor: str) -> dict[str, list[datetime]]:
    """Every ``updated_at`` the four liveness tables hold for ``actor``, keyed by table name.

    Column selects, not entity loads, so the identity map cannot hand back a
    stamp the write under test already moved in the database.
    """
    columns = (
        ("actor_progress", col(ActorProgress.updated_at), col(ActorProgress.actor)),
        ("vital_credit", col(VitalCredit.updated_at), col(VitalCredit.actor)),
        ("verb_proficiency", col(VerbProficiency.updated_at), col(VerbProficiency.actor)),
        ("actor_event_window", col(ActorEventWindow.updated_at), col(ActorEventWindow.actor)),
    )
    stamps: dict[str, list[datetime]] = {}
    for table, stamp, owner in columns:
        result = await session.execute(select(stamp).where(owner == actor))
        stamps[table] = list(result.scalars().all())
    return stamps


async def _floor_records(session: AsyncSession, floor: int, rotation: int = 0) -> int:
    return await _record_count(session, settings.world_id, floor, rotation)


async def _progress(session: AsyncSession, actor: str) -> ActorProgress | None:
    result = await session.execute(select(ActorProgress).where(col(ActorProgress.actor) == actor))
    row: ActorProgress | None = result.scalar_one_or_none()
    return row


@dataclass(slots=True)
class ForUpdateCounter:
    """How many ``SELECT ... FOR UPDATE`` statements ran while the fixture was live."""

    count: int = 0


def _for_update_counter(engine: AsyncEngine, table: str | None) -> Generator[ForUpdateCounter]:
    """Shared listener body: count ``FOR UPDATE`` statements, optionally scoped to one table.

    ``table=None`` counts every ``FOR UPDATE`` on the engine, regardless of
    which table it locked; naming a table narrows the count to statements
    that also mention it, for a suite that needs to tell two locked tables
    apart in the same batch.
    """
    counter = ForUpdateCounter()

    def _on_execute(
        _conn: Connection,
        _cursor: object,
        statement: str,
        _parameters: object,
        _context: object,
        _executemany: bool,
    ) -> None:
        upper = statement.upper()
        if FOR_UPDATE_MARKER in upper and (table is None or table.upper() in upper):
            counter.count += 1

    event.listen(engine.sync_engine, "before_cursor_execute", _on_execute)
    yield counter
    event.remove(engine.sync_engine, "before_cursor_execute", _on_execute)


@dataclass(slots=True)
class _StatementLog:
    """Every statement issued on the test engine while the capture was live, with its parameters.

    ``parameters[i]`` is what the driver received alongside ``statements[i]``.
    """

    statements: list[str] = field(default_factory=list)
    parameters: list[object] = field(default_factory=list)

    def matching(self, marker: str) -> list[str]:
        return [statement for statement in self.statements if marker in statement]


@contextmanager
def _capture_statements(engine: AsyncEngine) -> Iterator[_StatementLog]:
    """Record statement text, where ``count_for_update_statements`` records only lock counts.

    An N+1 in the ledger claim is an ordinary ``INSERT``, so counting
    ``FOR UPDATE`` alone cannot see it.
    """
    log = _StatementLog()

    def _on_execute(
        _conn: Connection,
        _cursor: object,
        statement: str,
        parameters: object,
        _context: object,
        _executemany: bool,
    ) -> None:
        log.statements.append(statement)
        log.parameters.append(parameters)

    event.listen(engine.sync_engine, "before_cursor_execute", _on_execute)
    try:
        yield log
    finally:
        event.remove(engine.sync_engine, "before_cursor_execute", _on_execute)


@pytest.fixture
def count_for_update_statements(engine: AsyncEngine) -> Generator[ForUpdateCounter]:
    """Count row-lock statements issued on the test engine.

    Deliberately generic (not scoped to one table) so any suite proving a
    ``FOR UPDATE`` discipline -- one lock per distinct key per batch, no N+1 --
    can assert on the count without inventing its own listener.
    """
    yield from _for_update_counter(engine, table=None)


@pytest.fixture
def count_actor_event_window_locks(engine: AsyncEngine) -> Generator[ForUpdateCounter]:
    """Table-scoped, unlike ``count_for_update_statements``.

    The shared counter counts every ``FOR UPDATE`` on the engine, which in a
    batch that also writes ``motif_tracker_state`` cannot tell the two tables
    apart. "One write per actor per batch" is a claim about this table alone.
    """
    yield from _for_update_counter(engine, table="actor_event_window")


def _update_statement_counter(engine: AsyncEngine, table: str) -> Generator[ForUpdateCounter]:
    """Same listener shape as ``_for_update_counter``, but for plain ``UPDATE`` statements.

    Scoped to one table for the same reason ``count_actor_event_window_locks``
    is: a batch that touches more than one table needs to tell them apart.
    """
    counter = ForUpdateCounter()

    def _on_execute(
        _conn: Connection,
        _cursor: object,
        statement: str,
        _parameters: object,
        _context: object,
        _executemany: bool,
    ) -> None:
        upper = statement.upper()
        if upper.startswith("UPDATE") and table.upper() in upper:
            counter.count += 1

    event.listen(engine.sync_engine, "before_cursor_execute", _on_execute)
    yield counter
    event.remove(engine.sync_engine, "before_cursor_execute", _on_execute)


@pytest.fixture
def count_floor_record_updates(engine: AsyncEngine) -> Generator[ForUpdateCounter]:
    """Count ``UPDATE floor_record`` statements issued on the test engine.

    Independent of any log assertion: proves the fill-on-read write itself
    happens once across repeated reads, not just that the log line does.
    """
    yield from _update_statement_counter(engine, table="floor_record")


@pytest.fixture
async def org_a_with_user_a(session: AsyncSession) -> tuple[Organization, User, Membership]:
    """Organization A with User A as a member.

    Represents Tenant A in multi-tenant scenario.
    """
    org_a = Organization(name="Organization A")
    session.add(org_a)
    await session.flush()  # type: ignore[attr-defined]

    user_a = User(name="User A", email="user_a@example.com")
    session.add(user_a)
    await session.flush()  # type: ignore[attr-defined]

    membership_a = Membership(user_id=user_a.id, organization_id=org_a.id)
    session.add(membership_a)
    await session.commit()
    return org_a, user_a, membership_a


@pytest.fixture
async def org_b_with_membership(session: AsyncSession) -> tuple[Organization, User, Membership]:
    """Organization B with User B as a member, owned by a user who is NOT the
    default test user.

    Used to prove the default test user's listings exclude orgs/memberships
    it does not belong to (cross-tenant isolation).
    """
    org_b = Organization(name="Organization B")
    session.add(org_b)
    await session.flush()  # type: ignore[attr-defined]

    user_b = User(name="User B", email="org-b-owner@example.com")
    session.add(user_b)
    await session.flush()  # type: ignore[attr-defined]

    membership_b = Membership(user_id=user_b.id, organization_id=org_b.id)
    session.add(membership_b)
    await session.commit()
    return org_b, user_b, membership_b


FLOOR = 2
KILLER = "player:1"
T_MS = 12_000


def death(
    actor: str, floor: int = FLOOR, kept_skills: list[str] | None = None, *, bought_slot: bool = False
) -> DeathPayload:
    """The wire payload a game sends when a body falls.

    It is what schedules a backfill or a taunt, and what ``apply_player_death`` reads.
    ``bought_slot`` is keyword-only, so every positional caller keeps its meaning.
    """
    # ``None`` means nothing kept; ``DeathPayload`` refuses an explicit null, so
    # it is spelled as the empty list rather than passed through.
    return DeathPayload(
        actor=actor, floor=floor, killer=KILLER, t_ms=T_MS, kept_skills=kept_skills or [], bought_slot=bought_slot
    )


BRAVEST_FLOOR = 5
BRAVEST_EVENT_ID = "event:5:0"
BRAVEST_ACTOR = f"enemy:miniboss:{BRAVEST_EVENT_ID}"


@dataclass(frozen=True, slots=True)
class BravestStats:
    """The bravest's motif and will, one argument so ``floor_with_bravest`` stays at five parameters."""

    motif_id: str = "dodge_then_strike"
    will_max: int = 110


_DEFAULT_BRAVEST = BravestStats()


async def floor_with_bravest(
    session: AsyncSession,
    world: str,
    name: str = "Hesk",
    *,
    stats: BravestStats = _DEFAULT_BRAVEST,
    rotation: int = 0,
) -> Floor:
    """Floor five of ``rotation``, generated, then pinned to carry exactly one named bravest in a chamber.

    Shared by the taunt (RFC 0008 A4) and the reward (A3) suites, which both
    need the same bravest standing behind ``BRAVEST_ACTOR``.
    """
    document = await generate_floor(
        session, world, BRAVEST_FLOOR, seed_for_world(world), GenerationOptions(rotation=rotation)
    )
    room = document.rooms[0].model_copy(update={"kind": RoomKind.CHAMBER})
    bravest = FloorEvent(
        id=BRAVEST_EVENT_ID,
        room=room.id,
        kind=FloorEventKind.MINIBOSS,
        title=f"{name}, the Bravest",
        text=f"{name} stands where the stair narrows.",
        name=name,
        will_max=stats.will_max,
        motif_id=stats.motif_id,
    )
    staged = document.model_copy(update={"rooms": [room, *document.rooms[1:]], "events": [bravest]})
    result = await session.execute(
        select(FloorRecord).where(
            col(FloorRecord.world) == world,
            col(FloorRecord.rotation) == rotation,
            col(FloorRecord.floor) == BRAVEST_FLOOR,
        )
    )
    record: FloorRecord = result.scalars().one()
    record.document = staged.model_dump(mode="json")
    session.add(record)
    await session.commit()
    return staged


RUN_EPOCH = "epoch:test"
"""The link epoch every test ``run_ended`` carries; the frame requires one."""


async def seed_run(session: AsyncSession, run_id: str, actors: Sequence[str] = (), **columns: object) -> Run:
    """One ``run`` row, committed, in this test's world unless ``world`` says otherwise.

    Keyword overrides set columns directly -- ``started_at``, ``ended_at``,
    ``reason``, ``deepest_floor``, ``record`` -- the way ``grant_skill``'s do.
    ``started_at`` left out takes the server default, which is the one a real
    hello gets.
    """
    columns.setdefault("world", settings.world_id)
    row = Run(run_id=run_id, actors=list(actors), **columns)
    session.add(row)
    await session.commit()
    await session.refresh(row)
    return row


async def run_row(session_maker: async_sessionmaker[AsyncSession], run_id: str) -> Run | None:
    """``run_id``'s row as committed, read through a session of its own.

    Not the test's own ``session``: a fold commits in a session of its own
    (R9), so the test's identity map would hand back whatever it last loaded.
    """
    async with session_maker() as fresh:
        row: Run | None = await fresh.get(Run, run_id)
        return row


async def stored_record(session_maker: async_sessionmaker[AsyncSession], run_id: str) -> RunRecord:
    """``run_id``'s committed record, typed: the column is untyped JSONB. The row must exist."""
    row = await run_row(session_maker, run_id)
    assert row is not None, run_id
    return run_record.load(row.record)


def run_ended_payload(
    run: str,
    *,
    reason: RunEndReason = "death",
    deepest_floor: int = 3,
    actors: Sequence[str] = (KILLER,),
    epoch: str = RUN_EPOCH,
) -> RunEndedPayload:
    """The wire payload a game sends when a run is over, by death unless ``reason`` says otherwise."""
    return RunEndedPayload(run=run, reason=reason, deepest_floor=deepest_floor, actors=list(actors), epoch=epoch)


async def die(
    session: AsyncSession, run: str = "run:wiped", *, record: RunRecord | None = None, deepest_floor: int = 3
) -> None:
    """Close a run by ``death``: the one thing that turns the wheel.

    ``record`` is seeded on the open row, because the close never touches a
    run's record; ``deepest_floor`` goes in the close's payload, because the
    close overwrites the column from it.
    """
    await seed_run(session, run, [KILLER], **({} if record is None else {"record": record}))
    await run_service.close_run(session, settings.world_id, run_ended_payload(run, deepest_floor=deepest_floor))


TOUCHED_KILLER = "Old Tam"
"""Who killed the persona ``touched_record`` records, a persona's name rather than a label."""


async def touched_record(
    session: AsyncSession,
    *floors: int,
    world: str | None = None,
    killed: str | None = None,
    extra_facts: Sequence[Fact] = (),
) -> int:
    """Turn ``world``'s wheel by a death whose record touched ``floors``, and return the new rotation.

    Every floor in ``floors`` gets one ``persuade``; with ``killed``, the first
    also records a persona of that name killed by ``TOUCHED_KILLER``.
    ``extra_facts`` are folded after those, so a caller can add what the run
    shaped (``run_records.shaped``, D-LEAN in ARCHITECTURE.md).
    With no floors and no extra facts the record is empty:
    a death that says nothing. The run is seeded closed by ``death`` and the
    wheel is turned in its name, which writes the same ``world_rotation``
    audit row ``turn.previous_run`` reads.

    Unlike ``die``, it builds no floor: ``close_run`` would pre-build the new
    rotation's floor 0 through ``_open_floor_zero`` and hide a floor-0 name
    enqueue, so the caller generates whatever floor it means to look at.
    """
    world = world or settings.world_id
    facts: list[Fact] = [VerbUsed(floor=floor, verb=Verb.PERSUADE, break_state=None) for floor in floors]
    if killed is not None:
        facts.append(
            PersonaKilled(floor=floors[0], persona_id=f"persona:{floors[0]}:0", name=killed, killer=TOUCHED_KILLER)
        )
    facts.extend(extra_facts)
    run_id = f"run:touched:{uuid4().hex[:8]}"
    await seed_run(
        session,
        run_id,
        [KILLER],
        world=world,
        record=fold_facts(facts),
        deepest_floor=max(floors, default=0),
        reason=RunReason.DEATH,
        ended_at=datetime.now(UTC),
    )
    outcome = await turn.turn_world(session, world, source=turn.SOURCE_RUN_ENDED, run=run_id)
    await session.commit()
    return outcome.rotation


def unique_world(prefix: str) -> str:
    """A world id no other test uses, so a suite's turns and rows never meet another's."""
    return f"{prefix}-{uuid4().hex[:8]}"


MARA = "Mara"
"""The persona ``turn_and_queue``'s record shows killed, by ``TOUCHED_KILLER``."""


async def turn_and_queue(
    session: AsyncSession,
    world: str,
    kind: GenerationJobKind,
    *floors: int,
    killed: str | None = MARA,
    extra_facts: Sequence[Fact] = (),
) -> UUID:
    """Turn ``world``'s wheel by a death whose record touched ``floors``; return the ``kind`` job that turn queued.

    For the turn's own jobs (RFC 0010 A4's account, A5's rotation), so the
    caller's gate must be on. With no floors the record is empty and nobody
    is killed. ``extra_facts`` reach ``touched_record`` as they are.
    """
    rotation = await touched_record(
        session, *floors, world=world, killed=killed if floors else None, extra_facts=extra_facts
    )
    jobs = jobs_of_kind(await generation_jobs_for(session, world), kind)
    [job] = [job for job in jobs if job.rotation == rotation]
    assert job.status == JobStatus.QUEUED
    return job.id


async def stair_section(session: AsyncSession, world: str, rotation: int) -> str:
    """The whole previous run's record body a turn job's prompt carries for ``rotation``, asserted present."""
    section = record_section(await turn.previous_run(session, world, rotation))
    assert section is not None
    return section


ROTATION_REPLIES = Path(__file__).resolve().parents[1] / "fixtures" / "rotation" / "replies"


def rotation_reply(name: str) -> str:
    """An authored rotation-grammar reply (RFC 0010 A5), its ``_`` annotations dropped, as the JSON a model sends.

    Every file under ``fixtures/rotation/replies/`` carries a ``_provenance``
    saying it was authored for its ticket (#533, or #705 for a lean) and is not
    a model capture: a live capture is the operator's.
    """
    document = validate.strip_underscore_keys(json.loads((ROTATION_REPLIES / f"{name}.json").read_text()))
    return json.dumps(document)


async def world_record_row(session_maker: async_sessionmaker[AsyncSession], world: str) -> WorldRecord | None:
    """``world``'s wheel as committed, read through a session of its own, the way ``run_row`` reads a run."""
    async with session_maker() as fresh:
        row: WorldRecord | None = await fresh.get(WorldRecord, world)
        return row


async def commit_world_record(  # noqa: PLR0913
    session_maker: async_sessionmaker[AsyncSession],
    world: str,
    *,
    rotation: int,
    turning: bool = False,
    account: Account | str | None = None,
    moves: StoredMoves | str | None = None,
) -> None:
    """Upsert ``world``'s wheel and commit it in a session of its own.

    The one writer of a committed ``turning = true``: A1's own turn sets and
    clears the flag in one transaction, so no reader can ever see it set, and
    the bounded wait is exercised only through a row written here.

    ``account`` is written only when given, so a caller that leaves it out
    keeps whatever paragraph the row holds. An ``Account`` is stored as the
    account job stores it (``model_dump_json``); a ``str`` is stored raw, for
    the unreadable values ``served_account`` must degrade over.

    ``moves`` is written only when given, so a caller that leaves it out keeps
    whatever rotation reply the row holds. A ``StoredMoves`` is serialized
    through ``dump_moves``; a ``str`` is stored raw for unreadable values.
    """
    values: dict[str, object] = {"rotation": rotation, "turning": turning}
    if account is not None:
        values["account"] = account if isinstance(account, str) else account.model_dump_json()
    if moves is not None:
        values["moves"] = moves if isinstance(moves, str) else dump_moves(moves.rotation, moves.moves)
    await _upsert_world_record(session_maker, world, values)


async def _upsert_world_record(
    session_maker: async_sessionmaker[AsyncSession], world: str, values: dict[str, object]
) -> None:
    statement = pg_insert(WorldRecord).values(world=world, **values)
    async with session_maker() as writer:
        await writer.execute(statement.on_conflict_do_update(index_elements=["world"], set_=values))
        await writer.commit()


PARAGRAPH = (
    "We say Mara fell on floor 3, and that Old Tam was standing over her. We say the monsters came back anyway."
)
"""A model-shaped account from above (RFC 0010 A4), shared by the account, wheel and hello suites."""


LOCK_NOT_AVAILABLE = "55P03"
"""The SQLSTATE a ``FOR UPDATE NOWAIT`` raises when another transaction holds the row."""


async def body_rows(session_maker: async_sessionmaker[AsyncSession], actor: str) -> list[Body]:
    """Every ``body`` row of ``actor`` as committed, in ordinal order, read through a session of its own.

    Not the test's own ``session``, for ``run_row``'s reason: the body is ended
    and marked by Core statements and committed by the death path, so the test's
    identity map would hand back whatever it last loaded.
    """
    async with session_maker() as fresh:
        result = await fresh.execute(select(Body).where(col(Body.actor) == actor).order_by(col(Body.ordinal)))
        return list(result.scalars().all())


async def _held(session_maker: async_sessionmaker[AsyncSession], actor: str) -> dict[str, tuple[float, float]]:
    """Every committed skill of ``actor`` as ``id -> (proficiency, use_count)``, through a session of its own."""
    async with session_maker() as observer:
        result = await observer.execute(select(GrantedSkill).where(col(GrantedSkill.actor) == actor))
        return {row.id: (row.proficiency, row.use_count) for row in result.scalars().all()}


async def slot_purchase_rows(session_maker: async_sessionmaker[AsyncSession], actor: str) -> list[ActivityLog]:
    """Every committed slot-purchase audit row of ``actor``, oldest first, read through a session of its own.

    Matched on the row's ``actor_ref``, the only actor the audit carries: the
    raw ``player:<peer_id>`` is never written to it.
    """
    async with session_maker() as observer:
        result = await observer.execute(
            select(ActivityLog)
            .where(col(ActivityLog.resource_type) == body_service.BODY_SLOT_PURCHASE_RESOURCE_TYPE)
            .order_by(col(ActivityLog.created_at))
        )
        rows = list(result.scalars().all())
    return [row for row in rows if row.details.get("actor_ref") == body_service.actor_ref(actor)]


async def committed_claim(session_maker: async_sessionmaker[AsyncSession], key: str) -> bool:
    """Whether ``key`` is in the committed ledger, read through a fresh session."""
    async with session_maker() as observer:
        count = (
            await observer.execute(
                select(func.count()).select_from(IngestedEvent).where(col(IngestedEvent.event_id) == key)
            )
        ).scalar_one()
    return int(count) == 1


async def _claims(session_maker: async_sessionmaker[AsyncSession]) -> int:
    """Every committed ``ingested_event`` row: nothing but this test's folds writes one here."""
    async with session_maker() as observer:
        count = (await observer.execute(select(func.count()).select_from(IngestedEvent))).scalar_one()
    return int(count)


@pytest.fixture
def run_logs() -> Iterator[list[logging.LogRecord]]:
    """Every line ``run_service`` logged at INFO or above during the test."""
    with capture_logs(logging.getLogger(run_service.__name__), logging.INFO) as captured:
        yield captured


@dataclass(frozen=True, slots=True)
class BodyStamps:
    """Which of a seeded body's moments are set, one argument so ``seed_body`` stays at five parameters.

    ``ended`` stamps ``ended_at`` and ``bested`` stamps ``bested_bravest_at``.
    """

    ended: bool = False
    bested: bool = False


OPEN = BodyStamps()
ENDED = BodyStamps(ended=True)
BESTED = BodyStamps(bested=True)
ENDED_AND_BESTED = BodyStamps(ended=True, bested=True)


async def seed_body(
    session: AsyncSession, actor: str, *, ordinal: int = 0, slots: int = 1, stamps: BodyStamps = OPEN
) -> Body:
    """One committed ``body`` row, columns set directly, the way ``seed_run`` seeds a run.

    ``started_at`` takes the server default, the one a lazy insert gets.
    """
    now = datetime.now(UTC)
    row = Body(
        actor=actor,
        ordinal=ordinal,
        slots=slots,
        ended_at=now if stamps.ended else None,
        bested_bravest_at=now if stamps.bested else None,
    )
    session.add(row)
    await session.commit()
    await session.refresh(row)
    return row


async def body_row_is_locked(session_maker: async_sessionmaker[AsyncSession], actor: str) -> bool:
    """Whether another transaction holds ``actor``'s open ``body`` row, asked with ``FOR UPDATE NOWAIT``.

    ``True`` only for SQLSTATE 55P03 (lock not available), which SQLAlchemy's
    asyncpg dialect carries on the translated error's ``orig``; any other
    error is re-raised. ``False`` when the lock was granted, and also when the
    actor has no open row at all (no row, no lock), so a caller seeds or lazily
    creates the row first. The probe's session is closed on the way out, so it
    holds nothing afterwards.
    """
    async with session_maker() as probe:
        try:
            await probe.execute(
                select(col(Body.actor))
                .where(col(Body.actor) == actor, col(Body.ended_at).is_(None))
                .with_for_update(nowait=True)
            )
        except DBAPIError as error:
            if getattr(error.orig, "sqlstate", None) == LOCK_NOT_AVAILABLE:
                return True
            raise
        return False


async def turn_and_commit(session_maker: async_sessionmaker[AsyncSession], world: str) -> int:
    """Turn ``world``'s wheel with no run, the way the management command does, and return the new rotation."""
    async with session_maker() as turner:
        outcome = await turn.turn_world(turner, world)
        await turner.commit()
    return outcome.rotation


def patch_accepting_balance(monkeypatch: pytest.MonkeyPatch) -> None:
    """Make balance checks accept for a grant-focused integration helper."""
    monkeypatch.setattr(check, "check_balance", lambda *_a, **_k: verdict(ACCEPTED, 0.01))


RiteGranter = Callable[..., Awaitable[str]]


@pytest.fixture
def rite_granter(monkeypatch: pytest.MonkeyPatch, session: AsyncSession) -> RiteGranter:
    """Grant ``actor`` one skill through the real invention pipeline and return its id.

    A Rite (RFC 0010) is a ``GrantedSkill``, and ``invention.service._grant`` is
    its only writer, so this drives that writer rather than inserting a row the
    way ``grant_skill`` does: what a run's record keeps of a Rite is folded at
    the grant, and a seeded row never reaches the fold.
    """
    patch_accepting_balance(monkeypatch)

    async def _grant(actor: str, *, name: str = "Answering Step", motif_id: str = DODGE_THEN_STRIKE) -> str:
        _serve(monkeypatch, StubClient(valid_response(name=name)))
        job_id = await _run_one(session, actor=actor, motif_id=motif_id)
        session.expire_all()
        job: InventionJob | None = await session.get(InventionJob, job_id)
        assert job is not None
        assert job.skill_id is not None, job.status
        return job.skill_id

    return _grant


@pytest.fixture
def parked_invention_jobs(monkeypatch: pytest.MonkeyPatch) -> None:
    """Leave every enqueued invention job ``queued``: for tests pinning what is enqueued, not what a model says."""
    monkeypatch.setattr(invention_service, "_schedule", lambda *_args, **_kwargs: None)


def persona_response(text: str) -> str:
    """The one-key ``{"text": ...}`` reply a spoken-line prompt asks for, wrapped in a model's prose."""
    return f"Certainly:\n```json\n{json.dumps({'text': text})}\n```"


@pytest.fixture
def serve_persona(monkeypatch: pytest.MonkeyPatch) -> Callable[..., StubClient]:
    """Answer one service's model calls from a script.

    Takes the service module whose own ``default_model_client`` to replace:
    backfill and taunt each resolve their client through their own indirection,
    so a stub installed on one never answers the other's prompts.
    """

    def _serve(module: ModuleType, *script: str | Exception) -> StubClient:
        client = StubClient(*script)
        monkeypatch.setattr(module, "default_model_client", lambda: client)
        return client

    return _serve


@pytest.fixture
def no_backoff(monkeypatch: pytest.MonkeyPatch) -> None:
    async def instant(_seconds: float) -> None:
        return None

    monkeypatch.setattr(invention_service, "SLEEP", instant)


@pytest.fixture(autouse=True)
def no_generation_job_scheduler() -> Iterator[None]:
    """No generation-job scheduler is registered unless a test asks for one (the post-commit seam, RFC 0010 S3, A4).

    ``register_generation_job_scheduler`` is process-global: a scheduler a test
    registered, or one a unit test's ``main.lifespan`` left behind, would
    otherwise start jobs in a later test on the same worker, and a test that
    expects its rows to stay ``queued`` would flake.
    """
    register_generation_job_scheduler(None)
    yield
    register_generation_job_scheduler(None)


@pytest.fixture
def generation_jobs_scheduled() -> None:
    """Start generation jobs through the production post-commit seam, as ``main.lifespan`` does.

    Teardown is ``no_generation_job_scheduler``'s reset, which runs after this.
    """
    register_generation_job_scheduler(generation_job_service.schedule_jobs)


@pytest.fixture
def configured_engine() -> MotifEngine:
    """``add_mined_motif`` reaches the process-lifetime engine; a suite needs its own.

    Not autouse: only a test that drives a mining job to acceptance reaches
    ``link_service._require_engine``. ``quiet_refresh_state``'s ``reset()``
    leaves the engine alone, so a test that needs one must ask for it rather
    than inherit whatever an earlier suite configured.
    """
    engine = MotifEngine(load_shipped_motifs())
    link_service.configure(engine)
    return engine


@pytest.fixture(autouse=True)
def quiet_refresh_state() -> Iterator[None]:
    """``link_service.mark_refresh_due`` writes process-lifetime state; every integration test needs a clean one.

    This is the one reset of that state, before and after each test; a module
    must not redefine it (``test_link_state_isolation.py`` fails on a fixture that does).

    The offer-progress tracker's latency window is process-lifetime too, and
    every suite that runs a real offer candidate feeds it, so it is emptied
    here as well (#687); ``tracked_progress`` swaps in a private one instead.
    """
    link_service.reset()
    offer_progress.progress.reset()
    yield
    link_service.reset()
    offer_progress.progress.reset()


@pytest.fixture
def tracked_progress(monkeypatch: pytest.MonkeyPatch) -> tuple[GenerationProgress, FakeClock]:
    """A fresh offer-progress tracker on a hand-advanced clock, installed where ``_work`` and the offer service look.

    Both read ``offer_progress.progress`` at call time, so swapping the module
    attribute is enough. The clock is the tracker's alone: it moves no slot
    gate and no collection deadline (``_gated_collection`` patches
    ``offer_service.time`` separately), so a test advances it only to make a
    latency sample read a known figure (D-WALL: presentation only).
    """
    clock = FakeClock()
    tracked = GenerationProgress(clock=clock)
    monkeypatch.setattr(offer_progress, "progress", tracked)
    return tracked, clock


_STANDARD_LOG_RECORD_FIELDS = set(logging.LogRecord("", logging.INFO, "", 0, "", None, None).__dict__) | {
    "message",
    "asctime",
}


def extra_log_fields(record: logging.LogRecord) -> set[str]:
    """Every ``extra`` key a log line carried, ``get_logging_context()``'s included.

    For asserting a line's field set exactly. ``helpers/logs.py``'s
    ``logged_extra_fields`` is the variant that also drops the context keys.
    """
    return set(record.__dict__) - _STANDARD_LOG_RECORD_FIELDS


class LinkSocket(AsgiConnection):
    """A websocket client for one link connection, spoken over raw ASGI."""

    def __init__(self, application: FastAPI, path: str, headers: dict[str, str]) -> None:
        super().__init__(
            application,
            {
                "type": "websocket",
                "asgi": {"version": "3.0", "spec_version": "2.3"},
                "http_version": "1.1",
                "scheme": "ws",
                "path": path,
                "raw_path": path.encode(),
                "query_string": b"",
                "root_path": "",
                "headers": [(name.lower().encode(), value.encode()) for name, value in headers.items()],
                "client": ("linktest", 50000),
                "server": ("testserver", 80),
                "subprotocols": [],
                "state": {},
            },
        )
        # The highest seq this client sent and received, so a helper that drives
        # several exchanges on one socket (``hello_rounds``) numbers its own frames
        # after the test's and answers with the watermark a real game would.
        self.last_sent_seq = 0
        self.last_received_seq = 0

    async def __aenter__(self) -> Self:
        await self._start({"type": "websocket.connect"})
        return self

    async def __aexit__(
        self, _exc_type: type[BaseException] | None, _exc: BaseException | None, _tb: TracebackType | None
    ) -> None:
        await self._inbound.put({"type": "websocket.disconnect", "code": 1000})
        if self._task is not None:
            with contextlib.suppress(TimeoutError, asyncio.CancelledError):
                await asyncio.wait_for(self._task, RECEIVE_TIMEOUT_S)

    async def receive(self) -> MutableMapping[str, Any]:
        return await self._receive()

    async def accepted(self) -> bool:
        return bool((await self.receive())["type"] == "websocket.accept")

    async def send(self, document: dict[str, Any]) -> None:
        seq = document.get("seq")
        if isinstance(seq, int):
            self.last_sent_seq = max(self.last_sent_seq, seq)
        await self._inbound.put({"type": "websocket.receive", "text": json.dumps(document)})

    async def send_text(self, text: str) -> None:
        await self._inbound.put({"type": "websocket.receive", "text": text})

    async def receive_json(self) -> dict[str, Any]:
        message = await self.receive()
        assert message["type"] == "websocket.send", message
        document: dict[str, Any] = json.loads(message["text"])
        seq = document.get("seq")
        if isinstance(seq, int):
            self.last_received_seq = max(self.last_received_seq, seq)
        return document


async def _acked(socket: LinkSocket, frame: dict[str, JsonValue]) -> dict[str, Any]:
    """Send ``frame`` and return its ack, skipping anything the oracle sends ahead of it."""
    await socket.send(frame)
    while (reply := await socket.receive_json())["type"] != "ack":
        pass
    return reply


async def _send_all(open_link: Callable[..., LinkSocket], frames: list[dict[str, JsonValue]]) -> None:
    """One connection, every frame in order, each acked."""
    async with open_link() as socket:
        assert await socket.accepted()
        for frame in frames:
            await _acked(socket, frame)


@pytest.fixture
async def link_app(engine: AsyncEngine, session_maker: async_sessionmaker[AsyncSession]) -> AsyncGenerator[FastAPI]:
    """The real app, wired to this worker's database, with the motif engine loaded.

    Mirrors the ``client`` fixture's app.state/dependency plumbing; the HTTP
    middleware it also installs is irrelevant here because every one of them is
    a ``BaseHTTPMiddleware``, which passes a non-http scope straight through.
    Link state is cleared by the autouse ``quiet_refresh_state``.
    """

    async def get_session_override() -> AsyncGenerator[AsyncSession]:
        async with session_maker() as db:
            yield db

    app.state.engine = engine
    app.state.async_session_maker = session_maker
    app.dependency_overrides[get_session] = get_session_override
    link_service.configure(MotifEngine(load_shipped_motifs()))
    yield app
    app.dependency_overrides.clear()


@pytest.fixture
def open_link(link_app: FastAPI) -> Callable[..., LinkSocket]:
    def _open(*, world: str | None = None, token: str | None = None) -> LinkSocket:
        headers = {} if token is None else {"X-Isekai-Token": token}
        return LinkSocket(link_app, f"/worlds/{world or settings.world_id}/link", headers)

    return _open


def hello_frame(
    seq: int,
    last_ack: int = 0,
    actors: list[str] | None = None,
    run: str | None = None,
    capabilities: list[str] | None = None,
) -> dict[str, Any]:
    payload: dict[str, Any] = {"world": settings.world_id, "last_ack": last_ack}
    if actors is not None:
        payload["actors"] = actors
    # Omitted rather than null when absent: the contract refuses an explicit null run.
    if run is not None:
        payload["run"] = run
    # Omitted rather than null for the same reason (RFC 0012 proposal): absent advertises nothing.
    if capabilities is not None:
        payload["capabilities"] = capabilities
    return {"type": "hello", "seq": seq, "payload": payload}


VITALS_FLOOR = 2


def damage_frame(seq: int, actor: str, hp_pct: float, t_ticks: int) -> dict[str, Any]:
    """An event whose only interesting field is the actor's own remaining HP."""
    ev = make_event(actor=actor, verb=Verb.DODGE, t_ticks=t_ticks, ctx=make_ctx(hp_pct=hp_pct, floor=VITALS_FLOOR))
    return {"type": "event", "seq": seq, "payload": ev.model_dump(mode="json", by_alias=True)}


def bravest_besting_frame(
    seq: int, actor: str, state: SocialBreakState, *, t_ticks: int = 0, **ctx: object
) -> dict[str, Any]:
    """A persuasion whose ``social_break`` is ``state``, aimed at ``BRAVEST_ACTOR``.

    Lands on the bravest's floor unless ``ctx`` names another; every other
    ``ctx`` field (``hp_pct``, ``floor``) is passed to ``make_ctx`` as given.
    """
    ev = make_event(
        actor=actor,
        target=BRAVEST_ACTOR,
        verb=Verb.PERSUADE,
        t_ticks=t_ticks,
        ctx=make_ctx(**{"floor": BRAVEST_FLOOR, "social_break": state, **ctx}),
    )
    return {"type": "event", "seq": seq, "payload": ev.model_dump(mode="json", by_alias=True)}


def refresh_payloads(frames: list[dict[str, Any]]) -> list[dict[str, Any]]:
    """Every refresh payload in a batch of received frames, in the order they arrived."""
    return [frame["payload"] for frame in frames if frame["type"] == "refresh"]


# The capability-gate suites' shared reading of one link exchange (#739, #781):
# lifted out of `test_link_capabilities.py`, which held the only copy, when the
# grant-motif suite needed the same frames, replies and log lines.

WITHHELD = "link_capability_withheld"
DISPATCHED = "link_grant_dispatched"


def event_frame(seq: int, actor: str) -> dict[str, Any]:
    """One ``intimidate`` event from ``actor``, the frame whose reply carries that actor's undispatched grants."""
    ev = make_event(actor=actor, verb=Verb.INTIMIDATE, t_ticks=0)
    return {"type": "event", "seq": seq, "payload": ev.model_dump(mode="json", by_alias=True)}


async def reply_to(socket: LinkSocket, frame: dict[str, Any], barrier_seq: int) -> list[dict[str, Any]]:
    """Every frame the oracle sent answering ``frame``, ended by a ``world_shaped`` barrier's own ack.

    The oracle dispatches one frame at a time and only acks a ``world_shaped``,
    so the frames ahead of the barrier's ack are the whole reply: no timeout is
    waited out to prove nothing more came. ``barrier_seq`` must be the highest
    seq this socket has sent, since the ack carries the cumulative watermark.
    """
    await socket.send(frame)
    barrier: dict[str, Any] = world_shaped_frame()
    barrier["seq"] = barrier_seq
    await socket.send(barrier)
    frames: list[dict[str, Any]] = []
    while True:
        received = await socket.receive_json()
        if received["type"] == "ack" and received["payload"]["seq"] == barrier_seq:
            return frames
        frames.append(received)


def skills_fired_event(actor: str, skill_ids: list[str], **overrides: object) -> Event:
    """A ``dodge`` from ``actor`` whose ``skills_fired`` names ``skill_ids``, the event that credits those skills."""
    return make_event(actor=actor, verb=Verb.DODGE, skills_fired=skill_ids, **overrides)


def skills_fired_frame(seq: int, actor: str, skill_ids: list[str], **overrides: object) -> dict[str, Any]:
    """``skills_fired_event`` as one link ``event`` frame."""
    ev = skills_fired_event(actor, skill_ids, **overrides)
    return {"type": "event", "seq": seq, "payload": ev.model_dump(mode="json", by_alias=True)}


def golden_frame(name: str, seq: int | None = None, **payload: JsonValue) -> dict[str, Any]:
    """One golden ``link_message`` frame, resequenced when ``seq`` is given, with any payload key overridden.

    Built from a fixture rather than a literal so the frames a route is driven
    with are the same ones both validators judge.
    """
    frame = link_message_fixture("valid", name)
    frame["payload"] = {**payload_of(frame), **payload}
    if seq is not None:
        frame["seq"] = seq
    return frame


async def ack_then_refresh(socket: LinkSocket, frame: dict[str, Any]) -> dict[str, Any]:
    """Send ``frame``; its ack is the next frame read, and the refresh after it is returned."""
    await socket.send(frame)
    assert (await socket.receive_json())["type"] == "ack"
    refresh = await socket.receive_json()
    assert refresh["type"] == "refresh"
    payload: dict[str, Any] = refresh["payload"]
    return payload


async def next_is_hello(socket: LinkSocket, seq: int) -> None:
    """Nothing was queued: a hello's reply is the next frame read."""
    await socket.send(hello_frame(seq))
    assert (await socket.receive_json())["type"] == "hello"


def of_type(frames: list[dict[str, Any]], frame_type: str) -> list[dict[str, Any]]:
    return [frame for frame in frames if frame["type"] == frame_type]


def granted_ids(frames: list[dict[str, Any]]) -> list[str]:
    return [frame["payload"]["skill"]["id"] for frame in of_type(frames, "grant")]


def counter_value(counter: Counter, **labels: str) -> float:
    """One labelled Prometheus series' current value; the single typed reader of ``_value.get()``."""
    value: float = counter.labels(**labels)._value.get()
    return value


# The grant-delivery suites' shared multi-hello drivers (#786): the motif suite
# and the report suite both need one hello's reply on a fresh socket, and the
# hello, answer, hello loop that walks an item up to its cap.

ANSWER_ACK = "ack"
ANSWER_APPLIED = "applied"
ANSWER_REFUSED = "refused"
ANSWER_SILENT = "silent"
ANSWER_REFUSED_REASON = "motif_refused"
"""The reason ``hello_rounds`` refuses with: a grant whose mined document the game refused."""


async def hello_reply(
    open_link: Callable[..., LinkSocket],
    actors: list[str],
    capabilities: list[str] | None,
    *,
    seq: int = 1,
    last_ack: int = 0,
) -> list[dict[str, Any]]:
    """Every frame the oracle sent answering one ``hello`` on a fresh socket, which then closes."""
    async with open_link() as socket:
        assert await socket.accepted()
        return await reply_to(
            socket, hello_frame(seq, last_ack=last_ack, actors=actors, capabilities=capabilities), seq + 1
        )


def _answers(socket: LinkSocket, grants: list[dict[str, Any]], answer: str) -> list[dict[str, Any]]:
    """The frames a game sends back for ``grants``, numbered after everything ``socket`` has sent."""
    if answer == ANSWER_SILENT or not grants:
        return []
    seq = socket.last_sent_seq
    if answer == ANSWER_ACK:
        return [{"type": "ack", "seq": seq + 1, "payload": {"seq": socket.last_received_seq}}]
    reason = ANSWER_REFUSED_REASON if answer == ANSWER_REFUSED else None
    return [
        grant_report_frame(
            seq + index, grant["payload"]["actor"], grant["payload"]["skill"]["id"], grant["seq"], reason
        )
        for index, grant in enumerate(grants, start=1)
    ]


async def hello_rounds(
    socket: LinkSocket,
    rounds: int,
    *,
    actors: list[str],
    capabilities: list[str] | None,
    answer: str = ANSWER_ACK,
) -> list[list[dict[str, Any]]]:
    """``rounds`` hellos on one open socket, each grant they carry answered the way ``answer`` says.

    Reuses ``socket``: a repeated hello on the same socket counts toward the cap
    again, so this is a faithful way to reach hello 4 and hello 5. Each hello's
    ``last_ack`` is the highest oracle seq received so far, which is what a real
    game sends. ``answer`` is ``"ack"`` (one cumulative ``ack``), ``"applied"`` or
    ``"refused"`` (one ``grant_report`` per grant, the refusal ``motif_refused``)
    or ``"silent"`` (nothing). Inbound seqs continue from whatever the test
    already sent on the socket. One list of frames per round comes back, the
    oracle's own ``ack`` frames dropped.
    """
    result: list[list[dict[str, Any]]] = []
    for _round in range(rounds):
        seq = socket.last_sent_seq + 1
        hello = hello_frame(seq, last_ack=socket.last_received_seq, actors=actors, capabilities=capabilities)
        frames = await reply_to(socket, hello, seq + 1)
        answers = _answers(socket, of_type(frames, "grant"), answer)
        for frame in answers[:-1]:
            await socket.send(frame)
        if answers:
            frames += await reply_to(socket, answers[-1], answers[-1]["seq"] + 1)
        result.append([frame for frame in frames if frame["type"] != "ack"])
    return result


def withheld(records: list[logging.LogRecord]) -> list[tuple[str, str, str]]:
    """Each ``link_capability_withheld`` line as ``(surface, actor, skill_id)``, in emission order."""
    return [
        (logged_text(record, "surface"), logged_text(record, "actor"), logged_text(record, "skill_id"))
        for record in logged_named(records, WITHHELD)
    ]


def proficiency_withheld(actor: str, *skill_ids: str) -> list[tuple[str, str, str]]:
    """The ``withheld`` lines a hello snapshot logs for ``actor``'s skills, in id order (#784).

    A game that did not list ``skill_proficiency`` is still queried for each
    hello actor's skills, and each one withheld is logged once per socket.
    """
    return [(link_capabilities.SKILL_PROFICIENCY_SURFACE, actor, skill_id) for skill_id in skill_ids]


def dispatched_ids(records: list[logging.LogRecord]) -> list[str]:
    return [logged_text(record, "skill_id") for record in logged_named(records, DISPATCHED)]


class LinkLogs:
    """The gate's and the delivery bookkeeping's lines one test emitted, from the two loggers that write them."""

    def __init__(self) -> None:
        self.gate: list[logging.LogRecord] = []
        self.dispatch: list[logging.LogRecord] = []


@pytest.fixture
def link_logs() -> Iterator[LinkLogs]:
    captured = LinkLogs()
    with (
        capture_logs(logging.getLogger(link_capabilities.__name__), logging.INFO) as gate,
        capture_logs(logging.getLogger(link_service.__name__), logging.INFO) as dispatch,
    ):
        captured.gate = gate
        captured.dispatch = dispatch
        yield captured


MinedMotifRowFactory = Callable[..., Awaitable[MinedMotif]]


@pytest.fixture
def mined_motif_row(session: AsyncSession) -> MinedMotifRowFactory:
    """A factory for persisted ``MinedMotif`` rows, keyed by the document's own id unless ``motif_id`` says otherwise.

    The shared form of the private ``_add_row`` copies the mining and offer
    suites still keep. ``motif_id`` is a separate keyword so a row can name an
    id its document does not, the drift the link's grant resolution refuses.
    """

    async def _make(
        actor: str,
        document: dict[str, Any],
        status: MinedMotifStatus = MinedMotifStatus.ACTIVE,
        *,
        motif_id: str | None = None,
        world: str = settings.world_id,
    ) -> MinedMotif:
        row = MinedMotif(
            world=world,
            actor=actor,
            motif_id=str(document["id"]) if motif_id is None else motif_id,
            document=document,
            source_window=[],
            prompt_hash="deadbeef",
            status=status,
        )
        session.add(row)
        await session.commit()
        return row

    return _make


async def mined_motif_status(session: AsyncSession, row_id: UUID) -> MinedMotifStatus:
    """One ``mined_motif`` row's status as the table holds it now, past anything this session cached.

    Takes the id, not the row: ``expire_all`` expires a held row's ``id`` too,
    and reading it back outside an awaited call is a ``MissingGreenlet``.
    """
    session.expire_all()
    row: MinedMotif | None = await session.get(MinedMotif, row_id)
    assert row is not None
    return row.status


@pytest.fixture
def stolen_claim(monkeypatch: pytest.MonkeyPatch, session: AsyncSession) -> None:
    """Move the job row back to ``queued`` just before its terminal write, as a redrive reset would.

    The real compare-and-swap then runs against a row that is no longer
    ``running`` and affects zero rows, which is the lost-claim case reached
    deterministically rather than by racing two tasks. Shared by the invention
    suites (#726): a refused stale motif loses its claim the same way.
    """
    real_terminate = invention_service._terminate
    real_grant = invention_service._grant

    async def steal(job_id: UUID) -> None:
        await session.execute(
            update(InventionJob).where(col(InventionJob.id) == job_id).values(status=JobStatus.QUEUED)
        )
        await session.commit()

    async def terminate(
        work_session: AsyncSession, judged: invention_service._JudgedJob, status: JobStatus, *, error: str | None
    ) -> bool:
        await steal(judged.job_id)
        return await real_terminate(work_session, judged, status, error=error)

    async def grant(
        work_session: AsyncSession,
        judged: invention_service._JudgedJob,
        crossing: MotifCrossing,
        skill: Skill,
        *,
        from_status: JobStatus = JobStatus.RUNNING,
    ) -> bool:
        await steal(judged.job_id)
        return await real_grant(work_session, judged, crossing, skill, from_status=from_status)

    monkeypatch.setattr(invention_service, "_terminate", terminate)
    monkeypatch.setattr(invention_service, "_grant", grant)
