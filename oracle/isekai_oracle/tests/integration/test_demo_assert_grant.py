"""The gate the demo loop closes on: did dodge-heavy play actually earn a skill?

Run against the real ASGI app rather than a live ``uvicorn``, for the same
reason every other route suite is: the command's whole job is to read
``GET /worlds/{world}/actors/{actor}/skills`` and judge what came back, and that
judgement is what CI needs pinned. ``scripts/loop-test.sh`` and the ``loop`` CI
job are what exercise it against a real socket.
"""

from __future__ import annotations

import asyncio
from collections.abc import Callable
from typing import Any

import pytest
from httpx import AsyncClient

from isekai_oracle.core.config import settings
from isekai_oracle.demo import assert_grant
from isekai_oracle.tests.integration.support.skills import GrantSkillFactory

pytestmark = pytest.mark.asyncio

DODGE_BURST = "dodge_burst"
PARRY_THEN_STRIKE = "parry_then_strike"
DODGE = "dodge"


async def _find(client: AsyncClient, actor: str, trigger_kind: str = DODGE) -> dict[str, Any]:
    return await assert_grant.find_matching_skill(
        client, world=settings.world_id, actor=actor, trigger_kind=trigger_kind, token=settings.oracle_token
    )


async def test_it_finds_the_skill_a_dodge_motif_earned(
    client: AsyncClient, actor_factory: Callable[[], str], grant_skill: GrantSkillFactory
) -> None:
    actor = actor_factory()
    row = await grant_skill(actor, id="skill:panic-roll", motif_id=DODGE_BURST)

    found = await _find(client, actor)

    assert found["id"] == row.id
    assert found["trigger"] == DODGE_BURST
    assert found["provenance"]["motif_id"] == DODGE_BURST
    assert found["provenance"]["event_ids"], "a granted skill names the events that earned it"


async def test_a_skill_from_another_motif_is_not_a_match(
    client: AsyncClient, actor_factory: Callable[[], str], grant_skill: GrantSkillFactory
) -> None:
    """A parry tree is a real skill and a failed demo run: the bot played dodges."""
    actor = actor_factory()
    await grant_skill(actor, id="skill:riposte", motif_id=PARRY_THEN_STRIKE)

    with pytest.raises(assert_grant.NoMatchingSkillError, match=DODGE):
        await _find(client, actor)


async def test_an_actor_with_no_skills_at_all_is_not_a_match(
    client: AsyncClient, actor_factory: Callable[[], str]
) -> None:
    with pytest.raises(assert_grant.NoMatchingSkillError):
        await _find(client, actor_factory())


async def test_main_returns_zero_when_a_matching_skill_is_found(monkeypatch: pytest.MonkeyPatch) -> None:
    """``main``'s own wiring, with the lookup stubbed.

    Run through ``asyncio.to_thread`` because ``main`` calls ``asyncio.run``,
    which refuses to nest inside this suite's already-running loop.
    """
    calls: list[dict[str, Any]] = []

    async def _stub(_client: AsyncClient, *, world: str, actor: str, trigger_kind: str, token: str) -> dict[str, Any]:
        calls.append({"world": world, "actor": actor, "trigger_kind": trigger_kind, "token": token})
        return {"id": "skill:panic-roll", "name": "Panic Roll", "trigger": DODGE_BURST}

    monkeypatch.setattr(assert_grant, "find_matching_skill", _stub)

    exit_code = await asyncio.to_thread(
        assert_grant.main, ["--actor", "player:1", "--trigger-kind", DODGE, "--token", "test-token"]
    )

    assert exit_code == 0
    assert calls == [{"world": settings.world_id, "actor": "player:1", "trigger_kind": DODGE, "token": "test-token"}]


async def test_main_returns_one_when_nothing_matches(monkeypatch: pytest.MonkeyPatch) -> None:
    calls: list[dict[str, Any]] = []

    async def _stub(_client: AsyncClient, *, world: str, actor: str, trigger_kind: str, token: str) -> dict[str, Any]:
        calls.append({"world": world, "actor": actor, "trigger_kind": trigger_kind, "token": token})
        message = "no skill triggered by a dodge motif"
        raise assert_grant.NoMatchingSkillError(message)

    monkeypatch.setattr(assert_grant, "find_matching_skill", _stub)

    exit_code = await asyncio.to_thread(
        assert_grant.main, ["--actor", "player:1", "--trigger-kind", DODGE, "--token", "test-token"]
    )

    assert exit_code == 1
    assert calls == [{"world": settings.world_id, "actor": "player:1", "trigger_kind": DODGE, "token": "test-token"}]
