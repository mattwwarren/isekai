"""The game's floor-entered trigger (RFC 0001 D-FLOOR).

The endpoint is world-scoped, not organization-scoped: the Godot client holds
no user or tenant identity, so this is one of the few routes exempt from
tenant isolation, alongside /health and /ping.
"""

from __future__ import annotations

from http import HTTPStatus

import pytest
from httpx import AsyncClient
from sqlalchemy.ext.asyncio import AsyncSession, async_sessionmaker

from isekai_oracle.contract import validate
from isekai_oracle.core.config import settings
from isekai_oracle.floors import turn
from isekai_oracle.floors.service import seed_for_world
from isekai_oracle.tests.helpers.logs import capture_logs, logged_events
from isekai_oracle.tests.integration.conftest import (
    LegacyFloorFactory,
    _record_count,
    _stored_document,
    commit_world_record,
    turn_and_commit,
)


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


@pytest.mark.asyncio
async def test_get_returns_the_stored_floor_document(client: AsyncClient) -> None:
    world = settings.world_id
    await client.post(f"/worlds/{world}/floors/3/entered")

    response = await client.get(f"/worlds/{world}/floors/4")

    assert response.status_code == HTTPStatus.OK
    check = validate.check_document("floor", response.json())
    assert check.schema_valid, check.detail
    assert check.pydantic_valid, check.detail


@pytest.mark.asyncio
async def test_get_an_ungenerated_floor_is_not_found(client: AsyncClient) -> None:
    """Nothing has triggered this floor's generation, so there is no document to serve."""
    response = await client.get(f"/worlds/{settings.world_id}/floors/12")

    assert response.status_code == HTTPStatus.NOT_FOUND


@pytest.mark.asyncio
async def test_get_an_unknown_world_is_not_found(client: AsyncClient) -> None:
    response = await client.get("/worlds/some-other-world/floors/4")

    assert response.status_code == HTTPStatus.NOT_FOUND


@pytest.mark.asyncio
async def test_get_fills_in_a_legacy_document_missing_new_fields(
    client: AsyncClient, session: AsyncSession, legacy_floor_record: LegacyFloorFactory
) -> None:
    """A floor stored before the contract grew these fields is filled for this response, never rewritten."""
    world = settings.world_id
    await legacy_floor_record(world, 6, seed_for_world(world))
    before = await _stored_document(session, world, 6)

    response = await client.get(f"/worlds/{world}/floors/6")

    assert response.status_code == HTTPStatus.OK
    body = response.json()
    assert all("w" in room and "h" in room for room in body["rooms"])
    assert body["events"] == []
    assert "hp_max" in body["boss"]
    assert "will_max" in body["boss"]

    assert await _stored_document(session, world, 6) == before


@pytest.mark.asyncio
async def test_a_repeat_get_of_a_filled_document_does_not_rewrite_it(
    client: AsyncClient, legacy_floor_record: LegacyFloorFactory
) -> None:
    world = settings.world_id
    await legacy_floor_record(world, 6, seed_for_world(world))

    first = await client.get(f"/worlds/{world}/floors/6")
    second = await client.get(f"/worlds/{world}/floors/6")

    assert first.status_code == HTTPStatus.OK
    assert second.json() == first.json()


@pytest.mark.asyncio
async def test_get_rejects_a_missing_or_mismatched_token_when_oracle_token_is_set(
    client: AsyncClient, monkeypatch: pytest.MonkeyPatch
) -> None:
    world = settings.world_id
    await client.post(f"/worlds/{world}/floors/3/entered")
    monkeypatch.setattr(settings, "oracle_token", "a-shared-secret")

    missing = await client.get(f"/worlds/{world}/floors/4")
    wrong = await client.get(f"/worlds/{world}/floors/4", headers={"X-Isekai-Token": "nope"})
    right = await client.get(f"/worlds/{world}/floors/4", headers={"X-Isekai-Token": "a-shared-secret"})

    assert missing.status_code == HTTPStatus.UNAUTHORIZED
    assert wrong.status_code == HTTPStatus.UNAUTHORIZED
    assert right.status_code == HTTPStatus.OK


@pytest.mark.asyncio
async def test_get_after_a_turn_serves_the_new_rotation_and_rotation_zero_carries_no_key(
    client: AsyncClient, session: AsyncSession, session_maker: async_sessionmaker[AsyncSession]
) -> None:
    """RFC 0010 D-WHEEL (proposed; ARCHITECTURE.md entry pending #538): floors read after a turn carry it."""
    world = settings.world_id
    await client.post(f"/worlds/{world}/floors/3/entered")
    before = await client.get(f"/worlds/{world}/floors/4")

    await turn_and_commit(session_maker, world)
    await client.post(f"/worlds/{world}/floors/3/entered")
    after = await client.get(f"/worlds/{world}/floors/4")

    assert before.status_code == HTTPStatus.OK
    assert "rotation" not in before.json()
    assert after.status_code == HTTPStatus.OK
    assert after.json()["rotation"] == 1
    assert after.json()["id"] == before.json()["id"]
    assert (after.json()["rooms"], after.json()["edges"]) != (before.json()["rooms"], before.json()["edges"])
    assert await _record_count(session, world, 4, rotation=0) == 1
    assert await _record_count(session, world, 4, rotation=1) == 1


@pytest.mark.asyncio
async def test_get_during_a_turn_waits_the_bound_then_serves_the_previous_rotation(
    client: AsyncClient, session_maker: async_sessionmaker[AsyncSession], monkeypatch: pytest.MonkeyPatch
) -> None:
    """The GET route is the one reader that waits; the flag is dormant in A1, so the test commits it."""
    world = settings.world_id
    await client.post(f"/worlds/{world}/floors/3/entered")
    previous = await client.get(f"/worlds/{world}/floors/4")
    await commit_world_record(session_maker, world, rotation=1, turning=True)
    monkeypatch.setattr(turn, "TURN_WAIT_BOUND_S", 0.3)
    monkeypatch.setattr(turn, "TURN_POLL_INTERVAL_S", 0.05)

    with capture_logs(turn.LOGGER) as records:
        response = await client.get(f"/worlds/{world}/floors/4")

    assert response.status_code == HTTPStatus.OK
    assert response.json() == previous.json()
    assert "floor_read_turn_timeout" in logged_events(records)


@pytest.mark.asyncio
async def test_post_entered_rejects_a_missing_or_mismatched_token_when_oracle_token_is_set(
    client: AsyncClient, monkeypatch: pytest.MonkeyPatch
) -> None:
    """The addendum binds both floor routes, not just the new one."""
    world = settings.world_id
    monkeypatch.setattr(settings, "oracle_token", "a-shared-secret")

    missing = await client.post(f"/worlds/{world}/floors/3/entered")
    wrong = await client.post(f"/worlds/{world}/floors/3/entered", headers={"X-Isekai-Token": "nope"})
    right = await client.post(f"/worlds/{world}/floors/3/entered", headers={"X-Isekai-Token": "a-shared-secret"})

    assert missing.status_code == HTTPStatus.UNAUTHORIZED
    assert wrong.status_code == HTTPStatus.UNAUTHORIZED
    assert right.status_code == HTTPStatus.ACCEPTED
