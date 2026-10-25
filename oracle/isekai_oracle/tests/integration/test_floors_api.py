"""The game's floor-entered trigger (RFC 0001 D-FLOOR).

The endpoint is world-scoped, not organization-scoped: the Godot client holds
no user or tenant identity, so this is one of the few routes exempt from
tenant isolation, alongside /health and /ping.
"""

from __future__ import annotations

from http import HTTPStatus
from typing import Any

import pytest
from httpx import AsyncClient
from sqlalchemy.ext.asyncio import AsyncSession, async_sessionmaker

from isekai_oracle.contract import validate
from isekai_oracle.core.config import settings
from isekai_oracle.floors import turn
from isekai_oracle.floors.document import build_floor_document
from isekai_oracle.floors.service import default_persona_source, seed_for_world
from isekai_oracle.tests.helpers.contract_fixtures import doc_fixture
from isekai_oracle.tests.helpers.logs import capture_logs, logged_events
from isekai_oracle.tests.integration.support.floors import LegacyFloorFactory, _record_count, _stored_document
from isekai_oracle.tests.integration.support.wheel import commit_world_record, turn_and_commit

FLOOR = 6
"""The floor the stat-block cases store and read, the same floor the legacy cases above use."""
STAT_BLOCK_FIELDS = {"attributes", "resist"}
WORLD_BLOCK_FIELDS = {"ambient", "resilience"}
"""A floor's standing ambient and resilience (RFC 0012 proposal, S4); nothing generates either yet."""
IDENTITY_KEYS = {"id", "world", "floor", "seed"}
"""What ``legacy_floor_record`` writes from its positional arguments; a fixture's own would name another world."""
BODIES_WITH_BLOCKS = 4
"""Fixture 09's hostile spawn, Oreni's neutral spawn, Oreni and the boss; Vess and her spawn carry none."""


def _bodies(document: dict[str, Any]) -> list[dict[str, Any]]:
    """Every spawn, persona and boss in a served or stored floor document."""
    boss = [document["boss"]] if "boss" in document else []
    return [*document["spawns"], *document["personas"], *boss]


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


async def _store_fixture(legacy_floor_record: LegacyFloorFactory, world: str, document: dict[str, Any]) -> None:
    """Store a golden floor as floor ``FLOOR`` of ``world``: identity from the factory, the rest from the fixture."""
    rest = {key: value for key, value in document.items() if key not in IDENTITY_KEYS}
    await legacy_floor_record(world, FLOOR, seed_for_world(world), **rest)


@pytest.mark.asyncio
async def test_get_serves_a_floor_without_stat_blocks_as_stored(
    client: AsyncClient, session: AsyncSession, legacy_floor_record: LegacyFloorFactory
) -> None:
    """RFC 0012 S2: a stored floor that carries no block is served as stored, and gains none."""
    world = settings.world_id
    await _store_fixture(
        legacy_floor_record, world, {**doc_fixture("floor", "valid", "03_with_personas_and_rumors.json"), "events": []}
    )
    stored = await _stored_document(session, world, FLOOR)

    response = await client.get(f"/worlds/{world}/floors/{FLOOR}")

    assert response.status_code == HTTPStatus.OK
    assert response.json() == stored
    assert all(not STAT_BLOCK_FIELDS & set(body) for body in _bodies(response.json()))


@pytest.mark.asyncio
async def test_get_serves_every_stat_block_unchanged(
    client: AsyncClient, session: AsyncSession, legacy_floor_record: LegacyFloorFactory
) -> None:
    """RFC 0012 S2: a stored floor carrying blocks is accepted on read and serves each block as stored."""
    world = settings.world_id
    await _store_fixture(
        legacy_floor_record, world, doc_fixture("floor", "valid", "09_hostile_attributes_and_resist.json")
    )
    stored = await _stored_document(session, world, FLOOR)

    response = await client.get(f"/worlds/{world}/floors/{FLOOR}")

    assert response.status_code == HTTPStatus.OK
    body = response.json()
    assert body == stored
    served = [{key: entry[key] for key in STAT_BLOCK_FIELDS & set(entry)} for entry in _bodies(body)]
    expected = [{key: entry[key] for key in STAT_BLOCK_FIELDS & set(entry)} for entry in _bodies(stored)]
    assert served == expected
    assert sum(1 for blocks in served if blocks) == BODIES_WITH_BLOCKS


@pytest.mark.asyncio
async def test_a_filled_legacy_spawn_gains_no_stat_block(
    client: AsyncClient, legacy_floor_record: LegacyFloorFactory
) -> None:
    """Fill-on-read fills ``hp_max`` on a spawn stored before it, and never invents an attribute block or resist."""
    world = settings.world_id
    await legacy_floor_record(world, FLOOR, seed_for_world(world))

    response = await client.get(f"/worlds/{world}/floors/{FLOOR}")

    assert response.status_code == HTTPStatus.OK
    [spawn] = response.json()["spawns"]
    assert "hp_max" in spawn
    assert all(not STAT_BLOCK_FIELDS & set(body) for body in _bodies(response.json()))


@pytest.mark.asyncio
@pytest.mark.usefixtures("spawn_attributes_on")
async def test_a_floor_generated_with_the_gate_on_is_served_with_its_blocks(client: AsyncClient) -> None:
    """RFC 0012 A2: entering a floor generates the next one with blocks, and the route serves them valid."""
    world = settings.world_id

    entered = await client.post(f"/worlds/{world}/floors/3/entered")
    response = await client.get(f"/worlds/{world}/floors/4")

    assert entered.status_code == HTTPStatus.ACCEPTED
    assert response.status_code == HTTPStatus.OK
    body = response.json()
    hostiles = [spawn for spawn in body["spawns"] if spawn["persona_id"] is None]
    assert hostiles
    assert all("attributes" in spawn for spawn in hostiles)
    check = validate.check_document("floor", body)
    assert check.schema_valid, check.detail
    assert check.pydantic_valid, check.detail


@pytest.mark.asyncio
async def test_a_floor_generated_with_the_gate_off_is_served_without_a_block(client: AsyncClient) -> None:
    world = settings.world_id

    await client.post(f"/worlds/{world}/floors/3/entered")
    response = await client.get(f"/worlds/{world}/floors/4")

    assert response.status_code == HTTPStatus.OK
    assert all(not STAT_BLOCK_FIELDS & set(body) for body in _bodies(response.json()))


@pytest.mark.asyncio
async def test_get_serves_a_floors_ambient_and_resilience_unchanged(
    client: AsyncClient, session: AsyncSession, legacy_floor_record: LegacyFloorFactory
) -> None:
    """RFC 0012 proposal S4: a stored floor carrying both blocks is accepted on read and served as stored."""
    world = settings.world_id
    document = doc_fixture("floor", "valid", "11_ambient_and_resilience.json")
    rest = {key: value for key, value in document.items() if key not in IDENTITY_KEYS}
    # The fixture is bossless, so the factory's own legacy boss is dropped rather than left to be filled.
    await legacy_floor_record(world, FLOOR, seed_for_world(world), drop=("boss",), **rest)
    stored = await _stored_document(session, world, FLOOR)

    response = await client.get(f"/worlds/{world}/floors/{FLOOR}")

    assert response.status_code == HTTPStatus.OK
    body = response.json()
    assert body == stored
    assert body["ambient"] == {"damage_type": "shock", "intensity": 40}
    assert body["resilience"] == 60


@pytest.mark.asyncio
async def test_a_filled_legacy_floor_gains_no_ambient_or_resilience(
    client: AsyncClient, legacy_floor_record: LegacyFloorFactory
) -> None:
    """Fill-on-read fills only what a stored document predates, and never invents a world block."""
    world = settings.world_id
    await legacy_floor_record(world, FLOOR, seed_for_world(world))

    response = await client.get(f"/worlds/{world}/floors/{FLOOR}")

    assert response.status_code == HTTPStatus.OK
    assert not WORLD_BLOCK_FIELDS & set(response.json())


@pytest.mark.asyncio
async def test_a_generated_floor_carries_neither_block(client: AsyncClient) -> None:
    """Nothing generates ``ambient`` or ``resilience`` yet: neither the builder nor the served floor names them."""
    world = settings.world_id
    built = build_floor_document(world, 4, seed_for_world(world), default_persona_source(), 0)

    await client.post(f"/worlds/{world}/floors/3/entered")
    response = await client.get(f"/worlds/{world}/floors/4")

    assert built.ambient is None
    assert built.resilience is None
    assert not WORLD_BLOCK_FIELDS & set(built.model_dump(mode="json"))
    assert response.status_code == HTTPStatus.OK
    assert not WORLD_BLOCK_FIELDS & set(response.json())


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
    """RFC 0010 D-WHEEL: floors read after a turn carry it."""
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
