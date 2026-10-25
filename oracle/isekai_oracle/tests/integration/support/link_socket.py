"""A raw-ASGI link client, and the app it connects to."""

import asyncio
import contextlib
import json
from collections.abc import (
    AsyncGenerator,
    Callable,
    MutableMapping,
)
from types import TracebackType
from typing import Any, Self

import pytest
from fastapi import FastAPI
from pydantic import JsonValue
from sqlalchemy.ext.asyncio import AsyncEngine, AsyncSession, async_sessionmaker

from isekai_oracle.core.config import settings
from isekai_oracle.db.session import get_session
from isekai_oracle.main import app
from isekai_oracle.motifs.engine import MotifEngine
from isekai_oracle.motifs.loader import load_shipped_motifs
from isekai_oracle.services import link_service
from isekai_oracle.tests.helpers.asgi import RECEIVE_TIMEOUT_S, AsgiConnection


class LinkSocket(AsgiConnection):
    """A websocket client for one link connection, spoken over raw ASGI."""

    def __init__(self, application: FastAPI, path: str, headers: dict[str, str]) -> None:
        super().__init__(
            application,
            {
                "type": "websocket",
                "asgi": {"version": "3.0", "spec_version": "2.3"},
                "http_version": "1.1",
                "scheme": "ws",
                "path": path,
                "raw_path": path.encode(),
                "query_string": b"",
                "root_path": "",
                "headers": [(name.lower().encode(), value.encode()) for name, value in headers.items()],
                "client": ("linktest", 50000),
                "server": ("testserver", 80),
                "subprotocols": [],
                "state": {},
            },
        )
        # The highest seq this client sent and received, so a helper that drives
        # several exchanges on one socket (``hello_rounds``) numbers its own frames
        # after the test's and answers with the watermark a real game would.
        self.last_sent_seq = 0
        self.last_received_seq = 0

    async def __aenter__(self) -> Self:
        await self._start({"type": "websocket.connect"})
        return self

    async def __aexit__(
        self, _exc_type: type[BaseException] | None, _exc: BaseException | None, _tb: TracebackType | None
    ) -> None:
        await self._inbound.put({"type": "websocket.disconnect", "code": 1000})
        if self._task is not None:
            with contextlib.suppress(TimeoutError, asyncio.CancelledError):
                await asyncio.wait_for(self._task, RECEIVE_TIMEOUT_S)

    async def receive(self) -> MutableMapping[str, Any]:
        return await self._receive()

    async def accepted(self) -> bool:
        return bool((await self.receive())["type"] == "websocket.accept")

    async def send(self, document: dict[str, Any]) -> None:
        seq = document.get("seq")
        if isinstance(seq, int):
            self.last_sent_seq = max(self.last_sent_seq, seq)
        await self._inbound.put({"type": "websocket.receive", "text": json.dumps(document)})

    async def send_text(self, text: str) -> None:
        await self._inbound.put({"type": "websocket.receive", "text": text})

    async def receive_json(self) -> dict[str, Any]:
        message = await self.receive()
        assert message["type"] == "websocket.send", message
        document: dict[str, Any] = json.loads(message["text"])
        seq = document.get("seq")
        if isinstance(seq, int):
            self.last_received_seq = max(self.last_received_seq, seq)
        return document


async def _acked(socket: LinkSocket, frame: dict[str, JsonValue]) -> dict[str, Any]:
    """Send ``frame`` and return its ack, skipping anything the oracle sends ahead of it."""
    await socket.send(frame)
    while (reply := await socket.receive_json())["type"] != "ack":
        pass
    return reply


async def _send_all(open_link: Callable[..., LinkSocket], frames: list[dict[str, JsonValue]]) -> None:
    """One connection, every frame in order, each acked."""
    async with open_link() as socket:
        assert await socket.accepted()
        for frame in frames:
            await _acked(socket, frame)


@pytest.fixture
async def link_app(engine: AsyncEngine, session_maker: async_sessionmaker[AsyncSession]) -> AsyncGenerator[FastAPI]:
    """The real app, wired to this worker's database, with the motif engine loaded.

    Mirrors the ``client`` fixture's app.state/dependency plumbing; the HTTP
    middleware it also installs is irrelevant here because every one of them is
    a ``BaseHTTPMiddleware``, which passes a non-http scope straight through.
    Link state is cleared by the autouse ``quiet_refresh_state``.
    """

    async def get_session_override() -> AsyncGenerator[AsyncSession]:
        async with session_maker() as db:
            yield db

    app.state.engine = engine
    app.state.async_session_maker = session_maker
    app.dependency_overrides[get_session] = get_session_override
    link_service.configure(MotifEngine(load_shipped_motifs()))
    yield app
    app.dependency_overrides.clear()


@pytest.fixture
def open_link(link_app: FastAPI) -> Callable[..., LinkSocket]:
    def _open(*, world: str | None = None, token: str | None = None) -> LinkSocket:
        headers = {} if token is None else {"X-Isekai-Token": token}
        return LinkSocket(link_app, f"/worlds/{world or settings.world_id}/link", headers)

    return _open
