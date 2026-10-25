"""The world's wheel: turns, the jobs a turn queues, and the committed world record."""

import json
from collections.abc import Sequence
from pathlib import Path
from uuid import UUID, uuid4

from sqlalchemy.dialects.postgresql import insert as pg_insert
from sqlalchemy.ext.asyncio import AsyncSession, async_sessionmaker

from isekai_oracle.contract import validate
from isekai_oracle.contract.link_session import Account
from isekai_oracle.domain.run_record import Fact
from isekai_oracle.floors import turn
from isekai_oracle.floors.rotation_moves import StoredMoves, dump_moves
from isekai_oracle.models.generation_job import GenerationJobKind
from isekai_oracle.models.invention_job import JobStatus
from isekai_oracle.models.world_record import WorldRecord
from isekai_oracle.motifs.run_summary import record_section
from isekai_oracle.tests.helpers.invention import generation_jobs_for, jobs_of_kind
from isekai_oracle.tests.integration.support.runs import touched_record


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


ROTATION_REPLIES = Path(__file__).resolve().parents[2] / "fixtures" / "rotation" / "replies"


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


async def turn_and_commit(session_maker: async_sessionmaker[AsyncSession], world: str) -> int:
    """Turn ``world``'s wheel with no run, the way the management command does, and return the new rotation."""
    async with session_maker() as turner:
        outcome = await turn.turn_world(turner, world)
        await turner.commit()
    return outcome.rotation
