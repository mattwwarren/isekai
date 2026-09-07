"""The two routes a death exchanges (RFC 0001 D-DEATH).

World-scoped and tenant-exempt for the same reason the floor routes are: the
Godot client holds no user or tenant identity, so ``X-Isekai-Token`` stands in
front of these instead of ``AuthMiddleware``.
"""

from __future__ import annotations

from collections.abc import Callable, Generator
from http import HTTPStatus
from typing import Any

import pytest
from httpx import AsyncClient
from sqlalchemy.ext.asyncio import AsyncSession

from isekai_oracle.contract import validate
from isekai_oracle.core.config import settings
from isekai_oracle.domain.skill_progress import DECAY_CAP, decay_debt
from isekai_oracle.models.skill import GrantedSkill
from isekai_oracle.services import stream_service
from isekai_oracle.tests.integration.conftest import GrantSkillFactory

pytestmark = pytest.mark.asyncio

_DEEP_FLOOR = 3
_CAPPING_FLOOR = 20


async def _proficiencies(session: AsyncSession, rows: list[GrantedSkill]) -> list[float]:
    for row in rows:
        await session.refresh(row)
    return [row.proficiency for row in rows]


async def test_a_death_returns_a_contract_shaped_debt(
    client: AsyncClient, actor_factory: Callable[[], str], grant_skill: GrantSkillFactory
) -> None:
    actor = actor_factory()
    await grant_skill(actor, proficiency=40.0)

    response = await client.post(f"/worlds/{settings.world_id}/actors/{actor}/deaths", json={"floor": _DEEP_FLOOR})

    assert response.status_code == HTTPStatus.OK
    body = response.json()
    check = validate.check_document("decay_debt", body)
    assert check.schema_valid, check.detail
    assert check.pydantic_valid, check.detail
    assert body["actor"] == actor
    assert body["floor"] == _DEEP_FLOOR
    assert body["pending_decay"] == pytest.approx(decay_debt(_DEEP_FLOOR))
    assert [skill["proficiency"] for skill in body["skills"]] == [pytest.approx(40.0)]


async def test_a_second_death_accumulates_the_debt(client: AsyncClient, actor_factory: Callable[[], str]) -> None:
    """The debt sits on the actor until it is answered, so dying again adds to it."""
    actor = actor_factory()
    url = f"/worlds/{settings.world_id}/actors/{actor}/deaths"

    first = await client.post(url, json={"floor": _DEEP_FLOOR})
    second = await client.post(url, json={"floor": _DEEP_FLOOR})

    assert first.json()["pending_decay"] == pytest.approx(decay_debt(_DEEP_FLOOR))
    assert second.json()["pending_decay"] == pytest.approx(2 * decay_debt(_DEEP_FLOOR))


async def test_the_accumulated_debt_is_capped(client: AsyncClient, actor_factory: Callable[[], str]) -> None:
    """One deep death plus another cannot erase more than the cap allows."""
    actor = actor_factory()
    url = f"/worlds/{settings.world_id}/actors/{actor}/deaths"

    await client.post(url, json={"floor": _CAPPING_FLOOR})
    second = await client.post(url, json={"floor": _CAPPING_FLOOR})

    assert second.json()["pending_decay"] == pytest.approx(DECAY_CAP)


async def test_a_matching_distribution_drains_the_named_skills(
    client: AsyncClient, session: AsyncSession, actor_factory: Callable[[], str], grant_skill: GrantSkillFactory
) -> None:
    actor = actor_factory()
    left = await grant_skill(actor, proficiency=40.0)
    right = await grant_skill(actor, proficiency=40.0)
    await client.post(f"/worlds/{settings.world_id}/actors/{actor}/deaths", json={"floor": 0})
    owed = decay_debt(0)

    response = await client.post(
        f"/worlds/{settings.world_id}/actors/{actor}/decay",
        json={"actor": actor, "distribution": {left.id: owed}},
    )

    assert response.status_code == HTTPStatus.NO_CONTENT
    assert await _proficiencies(session, [left, right]) == [pytest.approx(40.0 - owed), pytest.approx(40.0)]


async def test_a_mismatched_sum_is_refused_with_the_offending_numbers(
    client: AsyncClient, actor_factory: Callable[[], str], grant_skill: GrantSkillFactory
) -> None:
    """A distribution that does not add up means the two sides disagree about what was owed."""
    actor = actor_factory()
    skill = await grant_skill(actor, proficiency=40.0)
    await client.post(f"/worlds/{settings.world_id}/actors/{actor}/deaths", json={"floor": 0})

    response = await client.post(
        f"/worlds/{settings.world_id}/actors/{actor}/decay",
        json={"actor": actor, "distribution": {skill.id: decay_debt(0) + 1.0}},
    )

    assert response.status_code == HTTPStatus.UNPROCESSABLE_ENTITY
    assert "pending_decay" in response.json()["detail"]


async def test_a_reset_zeroes_every_skill(
    client: AsyncClient, session: AsyncSession, actor_factory: Callable[[], str], grant_skill: GrantSkillFactory
) -> None:
    actor = actor_factory()
    left = await grant_skill(actor, proficiency=40.0)
    right = await grant_skill(actor, proficiency=12.0)
    await client.post(f"/worlds/{settings.world_id}/actors/{actor}/deaths", json={"floor": 0})

    response = await client.post(
        f"/worlds/{settings.world_id}/actors/{actor}/decay",
        json={"actor": actor, "reset": True},
    )

    assert response.status_code == HTTPStatus.NO_CONTENT
    assert await _proficiencies(session, [left, right]) == [pytest.approx(0.0), pytest.approx(0.0)]


async def test_a_body_naming_another_actor_is_refused(client: AsyncClient, actor_factory: Callable[[], str]) -> None:
    """Path and body must name one actor; silently letting one win would decay a stranger."""
    actor = actor_factory()
    other = actor_factory()

    response = await client.post(
        f"/worlds/{settings.world_id}/actors/{actor}/decay",
        json={"actor": other, "reset": True},
    )

    assert response.status_code == HTTPStatus.UNPROCESSABLE_ENTITY


async def test_an_unknown_world_is_not_found(client: AsyncClient, actor_factory: Callable[[], str]) -> None:
    actor = actor_factory()

    death = await client.post(f"/worlds/some-other-world/actors/{actor}/deaths", json={"floor": 0})
    decay = await client.post(f"/worlds/some-other-world/actors/{actor}/decay", json={"actor": actor, "reset": True})

    assert death.status_code == HTTPStatus.NOT_FOUND
    assert decay.status_code == HTTPStatus.NOT_FOUND


async def test_both_routes_reject_a_missing_or_mismatched_token(
    client: AsyncClient, actor_factory: Callable[[], str], monkeypatch: pytest.MonkeyPatch
) -> None:
    """The same shared secret the floor routes require, for the same reason."""
    actor = actor_factory()
    monkeypatch.setattr(settings, "oracle_token", "a-shared-secret")
    deaths = f"/worlds/{settings.world_id}/actors/{actor}/deaths"

    missing = await client.post(deaths, json={"floor": 0})
    wrong = await client.post(deaths, json={"floor": 0}, headers={"X-Isekai-Token": "nope"})
    right = await client.post(deaths, json={"floor": 0}, headers={"X-Isekai-Token": "a-shared-secret"})

    assert missing.status_code == HTTPStatus.UNAUTHORIZED
    assert wrong.status_code == HTTPStatus.UNAUTHORIZED
    assert right.status_code == HTTPStatus.OK


@pytest.fixture(autouse=True)
def fresh_stream_state() -> Generator[None]:
    """The queue map is process-lifetime state; a test must not inherit another's."""
    stream_service.reset()
    yield
    stream_service.reset()


@pytest.fixture
def recorded_broadcasts(monkeypatch: pytest.MonkeyPatch) -> list[tuple[str, str, dict[str, Any]]]:
    """Every ``(actor, event, payload)`` a settled death fanned out to the tree viewer."""
    calls: list[tuple[str, str, dict[str, Any]]] = []
    monkeypatch.setattr(
        stream_service, "broadcast", lambda actor, event, payload: calls.append((actor, event, payload))
    )
    return calls


async def test_a_settled_distribution_is_broadcast_to_the_viewer(
    client: AsyncClient,
    actor_factory: Callable[[], str],
    grant_skill: GrantSkillFactory,
    recorded_broadcasts: list[tuple[str, str, dict[str, Any]]],
) -> None:
    """The viewer redraws proficiency from the distribution rather than refetching the tree."""
    actor = actor_factory()
    skill = await grant_skill(actor, proficiency=40.0)
    await client.post(f"/worlds/{settings.world_id}/actors/{actor}/deaths", json={"floor": 0})
    owed = decay_debt(0)

    await client.post(
        f"/worlds/{settings.world_id}/actors/{actor}/decay",
        json={"actor": actor, "distribution": {skill.id: owed}},
    )

    assert [(name, event) for name, event, _payload in recorded_broadcasts] == [(actor, "decay")]
    payload = recorded_broadcasts[0][2]
    assert payload["actor"] == actor
    assert payload["distribution"] == {skill.id: pytest.approx(owed)}
    assert payload["reset"] is False


async def test_a_reset_is_broadcast_as_a_reset(
    client: AsyncClient,
    actor_factory: Callable[[], str],
    grant_skill: GrantSkillFactory,
    recorded_broadcasts: list[tuple[str, str, dict[str, Any]]],
) -> None:
    """The other branch of a death carries no per-skill amounts, so the flag is what says so."""
    actor = actor_factory()
    await grant_skill(actor, proficiency=40.0)
    await client.post(f"/worlds/{settings.world_id}/actors/{actor}/deaths", json={"floor": 0})

    await client.post(
        f"/worlds/{settings.world_id}/actors/{actor}/decay",
        json={"actor": actor, "reset": True},
    )

    assert [(name, event) for name, event, _payload in recorded_broadcasts] == [(actor, "decay")]
    payload = recorded_broadcasts[0][2]
    assert payload["reset"] is True
    assert payload["distribution"] == {}


async def test_a_refused_distribution_is_not_broadcast(
    client: AsyncClient,
    actor_factory: Callable[[], str],
    grant_skill: GrantSkillFactory,
    recorded_broadcasts: list[tuple[str, str, dict[str, Any]]],
) -> None:
    """A debt the two sides disagree about was never settled; the viewer must not redraw it."""
    actor = actor_factory()
    skill = await grant_skill(actor, proficiency=40.0)
    await client.post(f"/worlds/{settings.world_id}/actors/{actor}/deaths", json={"floor": 0})

    response = await client.post(
        f"/worlds/{settings.world_id}/actors/{actor}/decay",
        json={"actor": actor, "distribution": {skill.id: decay_debt(0) + 1.0}},
    )

    assert response.status_code == HTTPStatus.UNPROCESSABLE_ENTITY
    assert recorded_broadcasts == []
