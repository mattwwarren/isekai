"""Stored floor rows: the legacy document, its readers, and the floor that carries a bravest."""

from collections.abc import Awaitable, Callable, Sequence
from dataclasses import dataclass
from typing import Any

import pytest
from sqlalchemy import func, select
from sqlalchemy.ext.asyncio import AsyncSession
from sqlmodel import col

from isekai_oracle.contract.common import FloorEventKind, RoomKind
from isekai_oracle.contract.floor import Floor, FloorEvent
from isekai_oracle.core.config import settings
from isekai_oracle.floors.service import GenerationOptions, generate_floor, seed_for_world
from isekai_oracle.models.floor import FloorRecord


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


async def _floor_records(session: AsyncSession, floor: int, rotation: int = 0) -> int:
    return await _record_count(session, settings.world_id, floor, rotation)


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
