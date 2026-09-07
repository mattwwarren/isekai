"""The tree viewer's live half (RFC 0001 C5).

Server-sent events rather than the Socket.IO server D-LINK originally reserved
for browsers: ``EventSource`` is in the browser already, and adding a Socket.IO
server to carry three one-way event types would be a dependency and a protocol
for a thing HTTP already does. The token therefore arrives as a query
parameter, because ``EventSource`` cannot set a header.

Driven through httpx's streaming interface so the response body is consumed
incrementally -- an ordinary ``client.get`` would wait for a stream that by
design never ends.
"""

from __future__ import annotations

import asyncio
import json
from collections.abc import AsyncGenerator, Callable, Generator
from http import HTTPStatus

import pytest
from httpx import AsyncClient

from isekai_oracle.core.config import settings
from isekai_oracle.services import stream_service

pytestmark = pytest.mark.asyncio

SUBSCRIBE_TIMEOUT_S = 5.0
POLL_INTERVAL_S = 0.01


@pytest.fixture(autouse=True)
def fresh_stream_state() -> Generator[None]:
    """The queue map is process-lifetime state; a test must not inherit another's."""
    stream_service.reset()
    yield
    stream_service.reset()


@pytest.fixture
def actor(actor_factory: Callable[[], str]) -> str:
    return actor_factory()


def _stream_url(actor: str, world: str | None = None, token: str | None = None) -> str:
    url = f"/worlds/{world or settings.world_id}/actors/{actor}/stream"
    return url if token is None else f"{url}?token={token}"


async def _wait_for_subscribers(actor: str, expected: int) -> None:
    """Poll rather than sleep a fixed span: the generator subscribes on its first pull.

    Which pull that is depends on how the transport schedules the response
    body, so the only honest wait is one on the condition itself.
    """
    async with asyncio.timeout(SUBSCRIBE_TIMEOUT_S):
        while stream_service.subscriber_count(actor) != expected:
            await asyncio.sleep(POLL_INTERVAL_S)


async def _next_event(lines: AsyncGenerator[str]) -> tuple[str, dict[str, object]]:
    """The next real frame, skipping heartbeat comments and the blank line between frames."""
    name = ""
    async with asyncio.timeout(SUBSCRIBE_TIMEOUT_S):
        async for line in lines:
            if line.startswith("event: "):
                name = line.removeprefix("event: ")
            elif line.startswith("data: "):
                payload: dict[str, object] = json.loads(line.removeprefix("data: "))
                return name, payload
    msg = "the stream ended before it carried an event"
    raise AssertionError(msg)


async def test_an_unknown_world_is_not_found_before_any_frame(client: AsyncClient, actor: str) -> None:
    async with client.stream("GET", _stream_url(actor, world="some-other-world")) as response:
        assert response.status_code == HTTPStatus.NOT_FOUND
    assert stream_service.subscriber_count(actor) == 0


async def test_a_missing_or_mismatched_token_is_rejected(
    client: AsyncClient, actor: str, monkeypatch: pytest.MonkeyPatch
) -> None:
    monkeypatch.setattr(settings, "oracle_token", "a-shared-secret")

    async with client.stream("GET", _stream_url(actor)) as missing:
        assert missing.status_code == HTTPStatus.UNAUTHORIZED
    async with client.stream("GET", _stream_url(actor, token="nope")) as wrong:
        assert wrong.status_code == HTTPStatus.UNAUTHORIZED
    assert stream_service.subscriber_count(actor) == 0


async def test_a_matching_query_token_opens_the_stream(
    client: AsyncClient, actor: str, monkeypatch: pytest.MonkeyPatch
) -> None:
    """The token rides the query string because ``EventSource`` cannot set a header."""
    monkeypatch.setattr(settings, "oracle_token", "a-shared-secret")

    async with client.stream("GET", _stream_url(actor, token="a-shared-secret")) as response:
        assert response.status_code == HTTPStatus.OK
        assert response.headers["content-type"].startswith("text/event-stream")


async def test_a_broadcast_reaches_a_streaming_client_as_a_named_frame(
    client: AsyncClient, actor: str
) -> None:
    async with client.stream("GET", _stream_url(actor)) as response:
        lines = response.aiter_lines()
        await _wait_for_subscribers(actor, 1)

        stream_service.broadcast(actor, "grant", {"actor": actor, "skill": {"id": "skill:tide-step"}})
        name, payload = await _next_event(lines)

    assert name == "grant"
    assert payload == {"actor": actor, "skill": {"id": "skill:tide-step"}}


async def test_each_event_type_carries_its_own_name(client: AsyncClient, actor: str) -> None:
    """The viewer routes on the name, so three lifecycle moments stay three frames."""
    async with client.stream("GET", _stream_url(actor)) as response:
        lines = response.aiter_lines()
        await _wait_for_subscribers(actor, 1)

        stream_service.broadcast(actor, "evolution", {"actor": actor})
        stream_service.broadcast(actor, "decay", {"actor": actor})
        first = await _next_event(lines)
        second = await _next_event(lines)

    assert [first[0], second[0]] == ["evolution", "decay"]


async def test_another_actors_broadcast_is_not_delivered(
    client: AsyncClient, actor: str, actor_factory: Callable[[], str]
) -> None:
    stranger = actor_factory()

    async with client.stream("GET", _stream_url(actor)) as response:
        lines = response.aiter_lines()
        await _wait_for_subscribers(actor, 1)

        stream_service.broadcast(stranger, "grant", {"actor": stranger})
        stream_service.broadcast(actor, "grant", {"actor": actor})
        name, payload = await _next_event(lines)

    assert name == "grant"
    assert payload == {"actor": actor}


async def test_a_disconnect_releases_the_subscription(client: AsyncClient, actor: str) -> None:
    """A tab that closes must not leave a queue nothing will ever drain."""
    async with client.stream("GET", _stream_url(actor)) as response:
        response.aiter_lines()
        await _wait_for_subscribers(actor, 1)

    await _wait_for_subscribers(actor, 0)
