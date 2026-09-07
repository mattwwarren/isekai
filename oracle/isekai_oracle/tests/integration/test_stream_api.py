"""The tree viewer's live half (RFC 0001 C5).

Server-sent events rather than the Socket.IO server D-LINK originally reserved
for browsers: ``EventSource`` is in the browser already, and adding a Socket.IO
server to carry three one-way event types would be a dependency and a protocol
for a thing HTTP already does. The token therefore arrives as a query
parameter, because ``EventSource`` cannot set a header.

Driven over the ASGI interface directly rather than through httpx, for a
sharper version of the reason ``test_link_api.py`` does the same: httpx's
``ASGITransport`` awaits the whole application before it builds a response
(``body_parts`` is collected, then returned), so it cannot observe a body
incrementally at all. Against a stream that by design never ends, that is not
slow -- it never returns. Raw ASGI is the only way to watch frames arrive one
at a time and then hang up mid-stream, which is exactly what a browser tab does.
"""

from __future__ import annotations

import asyncio
import contextlib
import json
from collections.abc import AsyncGenerator, Callable, MutableMapping
from http import HTTPStatus
from types import TracebackType
from typing import Any

import pytest
from fastapi import FastAPI
from sqlalchemy.ext.asyncio import AsyncEngine, AsyncSession, async_sessionmaker

from isekai_oracle.core.config import settings
from isekai_oracle.db.session import get_session
from isekai_oracle.main import app
from isekai_oracle.services import stream_service

pytestmark = pytest.mark.asyncio

RECEIVE_TIMEOUT_S = 5.0
POLL_INTERVAL_S = 0.01


class SseStream:
    """One SSE connection, spoken over raw ASGI.

    ``receive`` hands over an empty request body once and then parks until the
    test hangs up, which is the shape a real GET with no body has: the server
    is waiting on a client that has nothing more to say.
    """

    def __init__(self, application: FastAPI, path: str, query: str = "") -> None:
        self._app = application
        self._scope: dict[str, Any] = {
            "type": "http",
            "asgi": {"version": "3.0", "spec_version": "2.3"},
            "http_version": "1.1",
            "method": "GET",
            "scheme": "http",
            "path": path,
            "raw_path": path.encode(),
            "query_string": query.encode(),
            "root_path": "",
            "headers": [(b"host", b"testserver"), (b"accept", b"text/event-stream")],
            "client": ("streamtest", 50000),
            "server": ("testserver", 80),
            "state": {},
        }
        self._inbound: asyncio.Queue[MutableMapping[str, Any]] = asyncio.Queue()
        self._outbound: asyncio.Queue[MutableMapping[str, Any]] = asyncio.Queue()
        self._task: asyncio.Task[None] | None = None
        self._buffer = ""

    async def __aenter__(self) -> SseStream:
        await self._inbound.put({"type": "http.request", "body": b"", "more_body": False})
        self._task = asyncio.create_task(self._app(self._scope, self._inbound.get, self._outbound.put))
        return self

    async def __aexit__(
        self, _exc_type: type[BaseException] | None, _exc: BaseException | None, _tb: TracebackType | None
    ) -> None:
        await self.hang_up()

    async def hang_up(self) -> None:
        """Close the connection the way a browser tab does, then let the app notice.

        The disconnect message is delivered first, so the route's own
        ``is_disconnected`` check is what ends the generator on the happy path.
        The cancel behind it covers the case where the generator is parked in
        its heartbeat wait and would not look at ``receive`` for another
        fifteen seconds -- a real server cancels the task there too.
        """
        if self._task is None or self._task.done():
            return
        await self._inbound.put({"type": "http.disconnect"})
        with contextlib.suppress(TimeoutError, asyncio.CancelledError):
            await asyncio.wait_for(asyncio.shield(self._task), 0.2)
        if not self._task.done():
            self._task.cancel()
        with contextlib.suppress(asyncio.CancelledError, TimeoutError):
            await asyncio.wait_for(self._task, RECEIVE_TIMEOUT_S)

    async def start(self) -> MutableMapping[str, Any]:
        """The ``http.response.start`` message: status and headers, before any body."""
        async with asyncio.timeout(RECEIVE_TIMEOUT_S):
            message = await self._outbound.get()
        assert message["type"] == "http.response.start", message
        return message

    async def status(self) -> int:
        return int((await self.start())["status"])

    async def headers(self) -> dict[str, str]:
        raw: list[tuple[bytes, bytes]] = (await self.start())["headers"]
        return {name.decode().lower(): value.decode() for name, value in raw}

    async def body_text(self) -> str:
        """Everything a non-streaming error response carried, as one string."""
        chunks = []
        async with asyncio.timeout(RECEIVE_TIMEOUT_S):
            while True:
                message = await self._outbound.get()
                if message["type"] != "http.response.body":
                    continue
                chunks.append(message.get("body", b"").decode())
                if not message.get("more_body", False):
                    return "".join(chunks)

    async def next_event(self) -> tuple[str, dict[str, Any]]:
        """The next named frame, skipping heartbeat comments.

        Reassembles across chunk boundaries rather than assuming one frame per
        ASGI message: nothing in the protocol promises that alignment, and a
        test that depended on it would be asserting the server's buffering
        rather than its output.
        """
        async with asyncio.timeout(RECEIVE_TIMEOUT_S):
            while True:
                while "\n\n" in self._buffer:
                    frame, self._buffer = self._buffer.split("\n\n", 1)
                    parsed = _parse_frame(frame)
                    if parsed is not None:
                        return parsed
                message = await self._outbound.get()
                if message["type"] == "http.response.body":
                    self._buffer += message.get("body", b"").decode()


def _parse_frame(frame: str) -> tuple[str, dict[str, Any]] | None:
    """One SSE frame as ``(event, payload)``, or ``None`` for a comment."""
    event = ""
    data = ""
    for line in frame.splitlines():
        if line.startswith("event: "):
            event = line.removeprefix("event: ")
        elif line.startswith("data: "):
            data = line.removeprefix("data: ")
    if not event:
        return None
    payload: dict[str, Any] = json.loads(data)
    return event, payload


@pytest.fixture
async def stream_app(engine: AsyncEngine, session_maker: async_sessionmaker[AsyncSession]) -> AsyncGenerator[FastAPI]:
    """The real app, wired to this worker's database, with the fan-out map emptied.

    Mirrors ``test_link_api.py``'s ``link_app``, including resetting the
    process-lifetime state on both sides of the yield: a subscriber a
    disconnect-timing assertion left open would otherwise be counted by the
    next test.
    """

    async def get_session_override() -> AsyncGenerator[AsyncSession]:
        async with session_maker() as db:
            yield db

    app.state.engine = engine
    app.state.async_session_maker = session_maker
    app.dependency_overrides[get_session] = get_session_override
    stream_service.reset()
    yield app
    stream_service.reset()
    app.dependency_overrides.clear()


@pytest.fixture
def open_stream(stream_app: FastAPI) -> Callable[..., SseStream]:
    def _open(actor: str, *, world: str | None = None, token: str | None = None) -> SseStream:
        path = f"/worlds/{world or settings.world_id}/actors/{actor}/stream"
        return SseStream(stream_app, path, "" if token is None else f"token={token}")

    return _open


@pytest.fixture
def actor(actor_factory: Callable[[], str]) -> str:
    return actor_factory()


async def _wait_for_subscribers(actor: str, expected: int) -> None:
    """Poll rather than sleep a fixed span: the generator subscribes on its first pull.

    Which pull that is depends on how the response body gets scheduled, so the
    only honest wait is one on the condition itself.
    """
    async with asyncio.timeout(RECEIVE_TIMEOUT_S):
        while stream_service.subscriber_count(actor) != expected:
            await asyncio.sleep(POLL_INTERVAL_S)


async def test_an_unknown_world_is_not_found_before_any_frame(
    open_stream: Callable[..., SseStream], actor: str
) -> None:
    async with open_stream(actor, world="some-other-world") as stream:
        assert await stream.status() == HTTPStatus.NOT_FOUND

    assert stream_service.subscriber_count(actor) == 0


async def test_a_missing_or_mismatched_token_is_rejected(
    open_stream: Callable[..., SseStream], actor: str, monkeypatch: pytest.MonkeyPatch
) -> None:
    monkeypatch.setattr(settings, "oracle_token", "a-shared-secret")

    async with open_stream(actor) as missing:
        assert await missing.status() == HTTPStatus.UNAUTHORIZED
    async with open_stream(actor, token="nope") as wrong:
        assert await wrong.status() == HTTPStatus.UNAUTHORIZED

    assert stream_service.subscriber_count(actor) == 0


async def test_a_matching_query_token_opens_the_stream(
    open_stream: Callable[..., SseStream], actor: str, monkeypatch: pytest.MonkeyPatch
) -> None:
    """The token rides the query string because ``EventSource`` cannot set a header."""
    monkeypatch.setattr(settings, "oracle_token", "a-shared-secret")

    async with open_stream(actor, token="a-shared-secret") as stream:
        headers = await stream.headers()

    assert headers["content-type"].startswith("text/event-stream")


async def test_a_broadcast_reaches_a_streaming_client_as_a_named_frame(
    open_stream: Callable[..., SseStream], actor: str
) -> None:
    async with open_stream(actor) as stream:
        assert await stream.status() == HTTPStatus.OK
        await _wait_for_subscribers(actor, 1)

        stream_service.broadcast(actor, "grant", {"actor": actor, "skill": {"id": "skill:tide-step"}})
        event, payload = await stream.next_event()

    assert event == "grant"
    assert payload == {"actor": actor, "skill": {"id": "skill:tide-step"}}


async def test_each_event_type_carries_its_own_name(open_stream: Callable[..., SseStream], actor: str) -> None:
    """The viewer routes on the name, so three lifecycle moments stay three frames."""
    async with open_stream(actor) as stream:
        assert await stream.status() == HTTPStatus.OK
        await _wait_for_subscribers(actor, 1)

        stream_service.broadcast(actor, "evolution", {"actor": actor})
        stream_service.broadcast(actor, "decay", {"actor": actor})
        first, _ = await stream.next_event()
        second, _ = await stream.next_event()

    assert [first, second] == ["evolution", "decay"]


async def test_another_actors_broadcast_is_not_delivered(
    open_stream: Callable[..., SseStream], actor: str, actor_factory: Callable[[], str]
) -> None:
    stranger = actor_factory()

    async with open_stream(actor) as stream:
        assert await stream.status() == HTTPStatus.OK
        await _wait_for_subscribers(actor, 1)

        stream_service.broadcast(stranger, "grant", {"actor": stranger})
        stream_service.broadcast(actor, "grant", {"actor": actor})
        event, payload = await stream.next_event()

    assert event == "grant"
    assert payload == {"actor": actor}


async def test_a_disconnect_releases_the_subscription(open_stream: Callable[..., SseStream], actor: str) -> None:
    """A tab that closes must not leave a queue nothing will ever drain."""
    stream = open_stream(actor)
    async with stream:
        assert await stream.status() == HTTPStatus.OK
        await _wait_for_subscribers(actor, 1)

    await _wait_for_subscribers(actor, 0)
