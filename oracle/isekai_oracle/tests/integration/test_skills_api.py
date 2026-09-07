"""What the tree viewer reads before it starts streaming (RFC 0001 C5).

Two routes, one shape between them: the skills route hands over the whole tree
at once so the viewer never has to walk it a node at a time, and the provenance
route answers the one question a node's panel asks. Both stand behind
``X-Isekai-Token`` for the same reason ``api/decay.py`` does -- the viewer holds
no user or tenant identity either.
"""

from __future__ import annotations

from collections.abc import Callable
from http import HTTPStatus

import pytest
from httpx import AsyncClient

from isekai_oracle.core.config import settings
from isekai_oracle.tests.integration.conftest import PROMPT_HASH, GrantSkillFactory

pytestmark = pytest.mark.asyncio


def _skills_url(actor: str, world: str | None = None) -> str:
    return f"/worlds/{world or settings.world_id}/actors/{actor}/skills"


def _provenance_url(skill_id: str, world: str | None = None) -> str:
    return f"/worlds/{world or settings.world_id}/skills/{skill_id}/provenance"


async def test_the_skills_route_returns_every_granted_skill(
    client: AsyncClient, actor_factory: Callable[[], str], grant_skill: GrantSkillFactory
) -> None:
    actor = actor_factory()
    first = await grant_skill(actor, id="skill:aaa", proficiency=30.0)
    second = await grant_skill(actor, id="skill:bbb")

    response = await client.get(_skills_url(actor))

    assert response.status_code == HTTPStatus.OK
    body = response.json()
    assert [skill["id"] for skill in body["skills"]] == [first.id, second.id]
    assert body["skills"][0]["proficiency"] == pytest.approx(30.0)


async def test_the_skills_route_returns_the_lineage_adjacency(
    client: AsyncClient, actor_factory: Callable[[], str], grant_skill: GrantSkillFactory
) -> None:
    """Keyed by immediate parent, which is the shape the DAG's edges are drawn from."""
    actor = actor_factory()
    parent = await grant_skill(actor, id="skill:parent")
    child = await grant_skill(actor, id="skill:child", lineage=(parent.id,))

    response = await client.get(_skills_url(actor))

    assert response.json()["lineage"] == {parent.id: [child.id]}


async def test_another_actors_skills_are_not_returned(
    client: AsyncClient, actor_factory: Callable[[], str], grant_skill: GrantSkillFactory
) -> None:
    mine = actor_factory()
    theirs = actor_factory()
    await grant_skill(mine, id="skill:mine")
    await grant_skill(theirs, id="skill:theirs")

    response = await client.get(_skills_url(mine))

    assert [skill["id"] for skill in response.json()["skills"]] == ["skill:mine"]


async def test_an_actor_with_no_skills_is_an_empty_tree_not_a_404(
    client: AsyncClient, actor_factory: Callable[[], str]
) -> None:
    """A player who has not earned anything yet still has a tree to look at."""
    response = await client.get(_skills_url(actor_factory()))

    assert response.status_code == HTTPStatus.OK
    assert response.json() == {"skills": [], "lineage": {}}


async def test_the_skills_route_rejects_an_unknown_world(
    client: AsyncClient, actor_factory: Callable[[], str]
) -> None:
    response = await client.get(_skills_url(actor_factory(), world="some-other-world"))

    assert response.status_code == HTTPStatus.NOT_FOUND


async def test_the_provenance_route_returns_the_play_that_earned_the_skill(
    client: AsyncClient, actor_factory: Callable[[], str], grant_skill: GrantSkillFactory
) -> None:
    row = await grant_skill(actor_factory(), id="skill:traced")

    response = await client.get(_provenance_url(row.id))

    assert response.status_code == HTTPStatus.OK
    body = response.json()
    assert body["motif_id"] == row.motif_id
    assert body["prompt_hash"] == PROMPT_HASH
    assert body["event_ids"]


async def test_the_provenance_route_reports_no_captured_calls_yet(
    client: AsyncClient, actor_factory: Callable[[], str], grant_skill: GrantSkillFactory
) -> None:
    """C2 (#19) adds the prompt/model/latency columns; until it lands there is nothing to list."""
    row = await grant_skill(actor_factory(), id="skill:nocalls")

    response = await client.get(_provenance_url(row.id))

    assert response.json()["calls"] == []


async def test_the_provenance_route_rejects_an_unknown_skill(client: AsyncClient) -> None:
    response = await client.get(_provenance_url("skill:never-granted"))

    assert response.status_code == HTTPStatus.NOT_FOUND


async def test_the_provenance_route_rejects_an_unknown_world(
    client: AsyncClient, actor_factory: Callable[[], str], grant_skill: GrantSkillFactory
) -> None:
    row = await grant_skill(actor_factory(), id="skill:wrongworld")

    response = await client.get(_provenance_url(row.id, world="some-other-world"))

    assert response.status_code == HTTPStatus.NOT_FOUND


async def test_both_routes_reject_a_missing_or_mismatched_token(
    client: AsyncClient,
    actor_factory: Callable[[], str],
    grant_skill: GrantSkillFactory,
    monkeypatch: pytest.MonkeyPatch,
) -> None:
    actor = actor_factory()
    row = await grant_skill(actor, id="skill:guarded")
    monkeypatch.setattr(settings, "oracle_token", "a-shared-secret")

    for url in (_skills_url(actor), _provenance_url(row.id)):
        missing = await client.get(url)
        wrong = await client.get(url, headers={"X-Isekai-Token": "nope"})
        right = await client.get(url, headers={"X-Isekai-Token": "a-shared-secret"})

        assert missing.status_code == HTTPStatus.UNAUTHORIZED, url
        assert wrong.status_code == HTTPStatus.UNAUTHORIZED, url
        assert right.status_code == HTTPStatus.OK, url
