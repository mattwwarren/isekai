"""What the tree viewer reads before it starts streaming (RFC 0001 C5).

Two routes, one shape between them: the skills route hands over the whole tree
at once so the viewer never has to walk it a node at a time, and the provenance
route answers the one question a node's panel asks. Both stand behind
``X-Isekai-Token`` for the same reason ``api/floors.py`` does -- the viewer holds
no user or tenant identity either.
"""

from __future__ import annotations

from collections.abc import Callable
from http import HTTPStatus

import pytest
from httpx import AsyncClient
from sqlalchemy.ext.asyncio import AsyncSession

from isekai_oracle.core.config import settings
from isekai_oracle.models.invention_job import JobStatus
from isekai_oracle.models.model_call import ModelCall, ModelCallClientKind, ModelCallKind, ModelCallOutcome
from isekai_oracle.tests.helpers.invention import _make_job
from isekai_oracle.tests.integration.support.skills import PROMPT_HASH, GrantSkillFactory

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


async def test_the_skills_route_reports_the_live_proficiency_not_the_granted_one(
    client: AsyncClient, actor_factory: Callable[[], str], grant_skill: GrantSkillFactory
) -> None:
    """``skill_json`` freezes the value the skill was granted at; the column is what moves.

    A viewer drawing proficiency bars off the stored document would show every
    skill at zero forever, however much the player used it.
    """
    actor = actor_factory()
    row = await grant_skill(actor, id="skill:trained", proficiency=30.0)
    assert row.skill_json["proficiency"] != pytest.approx(30.0)

    response = await client.get(_skills_url(actor))

    assert response.json()["skills"][0]["proficiency"] == pytest.approx(30.0)


async def test_the_skills_route_names_the_dormant_skills(
    client: AsyncClient, actor_factory: Callable[[], str], grant_skill: GrantSkillFactory
) -> None:
    """Dormancy is a row flag, and the viewer greys a faded node by it (R5)."""
    actor = actor_factory()
    await grant_skill(actor, id="skill:awake", proficiency=30.0)
    await grant_skill(actor, id="skill:faded", proficiency=0.0, dormant=True)

    response = await client.get(_skills_url(actor))

    assert response.json()["dormant"] == ["skill:faded"]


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
    assert response.json() == {"skills": [], "lineage": {}, "dormant": []}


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


async def test_the_provenance_route_reports_no_captured_calls_for_a_skill_with_none(
    client: AsyncClient, actor_factory: Callable[[], str], grant_skill: GrantSkillFactory
) -> None:
    """A skill granted before C2 (#19), or one whose ``model_call`` row never wrote, joins to nothing."""
    row = await grant_skill(actor_factory(), id="skill:nocalls")

    response = await client.get(_provenance_url(row.id))

    assert response.json()["calls"] == []


async def test_the_provenance_route_lists_the_model_calls_sharing_the_prompt_hash(
    client: AsyncClient, actor_factory: Callable[[], str], grant_skill: GrantSkillFactory, session: AsyncSession
) -> None:
    """C2 (#19) writes one ``model_call`` row per attempt; the panel wants them oldest first."""
    row = await grant_skill(actor_factory(), id="skill:traced-calls")
    job_id = await _make_job(session, status=JobStatus.GRANTED)
    session.add_all(  # type: ignore[attr-defined]
        [
            ModelCall(
                kind=ModelCallKind.INVENTION,
                job_id=job_id,
                client_kind=ModelCallClientKind.LIVE,
                model="qwen3.8-27b",
                base_url="http://lmstudio.local:1234",
                prompt_hash=PROMPT_HASH,
                prompt="invent one skill",
                response="{}",
                latency_ms=1234.5,
                outcome=ModelCallOutcome.MALFORMED,
                attempt=1,
                motif_id=row.motif_id,
                event_ids=["event:1"],
            ),
            ModelCall(
                kind=ModelCallKind.INVENTION,
                job_id=job_id,
                client_kind=ModelCallClientKind.LIVE,
                model="qwen3.8-27b",
                base_url="http://lmstudio.local:1234",
                prompt_hash=PROMPT_HASH,
                prompt="invent one skill, retry",
                response='{"ok": true}',
                latency_ms=987.6,
                outcome=ModelCallOutcome.OK,
                attempt=2,
                motif_id=row.motif_id,
                event_ids=["event:1"],
            ),
        ]
    )
    await session.commit()

    response = await client.get(_provenance_url(row.id))

    calls = response.json()["calls"]
    assert [call["latency_ms"] for call in calls] == [1234.5, 987.6]
    assert calls[1]["model"] == "qwen3.8-27b"
    assert calls[1]["prompt"] == "invent one skill, retry"
    assert calls[1]["response"] == '{"ok": true}'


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
        wrong = await client.get(url, params={"token": "nope"})
        right = await client.get(url, params={"token": "a-shared-secret"})

        assert missing.status_code == HTTPStatus.UNAUTHORIZED, url
        assert wrong.status_code == HTTPStatus.UNAUTHORIZED, url
        assert right.status_code == HTTPStatus.OK, url
