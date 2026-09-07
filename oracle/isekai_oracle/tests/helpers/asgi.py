"""The raw-ASGI connection plumbing shared by every persistent-connection test harness.

``test_link_api.py``'s ``LinkSocket`` and ``test_stream_api.py``'s ``SseStream``
both drive the app over its ASGI callable directly rather than through httpx,
for the same reason: httpx's ``ASGITransport`` awaits the whole response before
returning it (``body_parts`` is collected, then returned), which cannot observe
a persistent connection -- a websocket, an endless SSE body -- at all. What the
two share is only the queue pair and the task that pumps them; everything past
that (the scope shape, the first inbound message, how a connection ends)
differs enough between a websocket and an SSE response that folding it into one
class would be the wrong kind of DRY.
"""

from __future__ import annotations

import asyncio
from collections.abc import MutableMapping
from typing import Any

from fastapi import FastAPI

RECEIVE_TIMEOUT_S = 5.0


class AsgiConnection:
    """One ASGI application instance driven over ``(scope, receive, send)`` directly.

    ``start`` puts the connection's first inbound message and launches the app
    as a background task reading from ``_inbound`` and writing to
    ``_outbound``; a subclass's own teardown decides how the task ends.
    """

    def __init__(self, application: FastAPI, scope: dict[str, Any]) -> None:
        self._app = application
        self._scope = scope
        self._inbound: asyncio.Queue[MutableMapping[str, Any]] = asyncio.Queue()
        self._outbound: asyncio.Queue[MutableMapping[str, Any]] = asyncio.Queue()
        self._task: asyncio.Task[None] | None = None

    async def _start(self, first_message: MutableMapping[str, Any]) -> None:
        await self._inbound.put(first_message)
        self._task = asyncio.create_task(self._app(self._scope, self._inbound.get, self._outbound.put))

    async def _receive(self) -> MutableMapping[str, Any]:
        async with asyncio.timeout(RECEIVE_TIMEOUT_S):
            return await self._outbound.get()
