"""Runs and deaths: their wire payloads, seeded rows and committed records."""

import logging
from collections.abc import Iterator, Sequence
from datetime import UTC, datetime
from uuid import uuid4

import pytest
from sqlalchemy.ext.asyncio import AsyncSession, async_sessionmaker

from isekai_oracle.contract.common import Verb
from isekai_oracle.contract.link_death import DeathPayload
from isekai_oracle.contract.link_report import RunEndedPayload, RunEndReason
from isekai_oracle.core.config import settings
from isekai_oracle.domain import run_record
from isekai_oracle.domain.run_record import Fact, PersonaKilled, RunRecord, VerbUsed
from isekai_oracle.floors import turn
from isekai_oracle.models.run import Run, RunReason
from isekai_oracle.services import run_service
from isekai_oracle.tests.helpers.logs import capture_logs
from isekai_oracle.tests.helpers.run_records import fold_facts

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


async def stored_skill_xp(session_maker: async_sessionmaker[AsyncSession], run_id: str) -> object:
    """``run_id``'s committed ``skill_xp`` column (RFC 0017 A2), untyped as stored. The row must exist.

    ``object``, not the model's ``dict``: the column is JSONB, and a poisoned value need not be an object.
    """
    row = await run_row(session_maker, run_id)
    assert row is not None, run_id
    return row.skill_xp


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


@pytest.fixture
def run_logs() -> Iterator[list[logging.LogRecord]]:
    """Every line ``run_service`` logged at INFO or above during the test."""
    with capture_logs(logging.getLogger(run_service.__name__), logging.INFO) as captured:
        yield captured
