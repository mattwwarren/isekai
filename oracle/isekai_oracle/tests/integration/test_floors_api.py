"""The game's floor-entered trigger (RFC 0001 D-FLOOR).

The endpoint is world-scoped, not organization-scoped: the Godot client holds
no user or tenant identity, so this is one of the few routes exempt from
tenant isolation, alongside /health and /ping.
"""

from __future__ import annotations

from http import HTTPStatus

import pytest
from httpx import AsyncClient
from sqlalchemy import func, select
from sqlalchemy.ext.asyncio import AsyncSession
from sqlmodel import col

from isekai_oracle.core.config import settings
from isekai_oracle.models.floor import FloorRecord


async def _record_count(session: AsyncSession, world: str, floor: int) -> int:
    result = await session.execute(
        select(func.count())
        .select_from(FloorRecord)
        .where(col(FloorRecord.world) == world, col(FloorRecord.floor) == floor)
    )
    return int(result.scalar_one())


@pytest.mark.asyncio
async def test_entering_a_floor_generates_the_next_one(client: AsyncClient, session: AsyncSession) -> None:
    world = settings.world_id

    response = await client.post(f"/worlds/{world}/floors/3/entered")

    assert response.status_code == HTTPStatus.ACCEPTED
    assert await _record_count(session, world, 4) == 1


@pytest.mark.asyncio
async def test_a_repeat_entry_is_accepted_and_generates_nothing_further(
    client: AsyncClient, session: AsyncSession
) -> None:
    world = settings.world_id

    first = await client.post(f"/worlds/{world}/floors/3/entered")
    second = await client.post(f"/worlds/{world}/floors/3/entered")

    assert first.status_code == HTTPStatus.ACCEPTED
    assert second.status_code == HTTPStatus.ACCEPTED
    assert await _record_count(session, world, 4) == 1


@pytest.mark.asyncio
async def test_an_unknown_world_is_not_found(client: AsyncClient, session: AsyncSession) -> None:
    """v0.1.0 serves exactly one world; anything else is a client bug, not an empty result."""
    response = await client.post("/worlds/some-other-world/floors/3/entered")

    assert response.status_code == HTTPStatus.NOT_FOUND
    assert await _record_count(session, "some-other-world", 4) == 0
