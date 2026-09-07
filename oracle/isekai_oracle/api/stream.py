"""The tree viewer's live half, as server-sent events (RFC 0001 C5, D-LINK).

D-LINK reserved the template's Socket.IO server for browsers; C5 supersedes
that for this route. Nothing here is bidirectional -- three one-way event types
flow oracle-to-browser and the browser answers none of them -- so SSE carries
it with the client the browser already ships, and the oracle grows no
Socket.IO server and no new dependency to serve it.

The one cost of that choice is the token: ``EventSource`` cannot set a request
header, so this is the single world route that takes ``X-Isekai-Token``'s value
as a query parameter instead (``core.auth.require_isekai_token_query``).
"""

from __future__ import annotations

import asyncio
import json
import logging
from collections.abc import AsyncGenerator
from typing import Annotated

from fastapi import APIRouter, Path, Request
from fastapi.responses import StreamingResponse

from isekai_oracle.core.auth import IsekaiTokenQueryDep
from isekai_oracle.core.logging import get_logging_context
from isekai_oracle.core.worlds import require_known_world
from isekai_oracle.services import stream_service

LOGGER = logging.getLogger(__name__)

router = APIRouter(prefix="/worlds/{world}/actors/{actor}", tags=["stream"])

ActorPath = Annotated[str, Path(min_length=1)]

HEARTBEAT_S = 15.0
"""How long to wait for an event before writing a comment line instead.

A skill tree can sit quiet for a whole floor, and an idle connection is exactly
what a proxy reaps. The comment costs two bytes and is ignored by EventSource,
which is the protocol's own answer to this."""


async def _events(request: Request, actor: str) -> AsyncGenerator[str]:
    """Drain one subscriber's queue onto the wire until the client goes away.

    The ``finally`` is the whole reason this is written as a generator rather
    than a loop somewhere else: a browser tab closing cancels the response mid-
    iteration, and a queue nobody will ever drain again has to be released on
    that path as surely as on a clean exit.
    """
    queue = stream_service.subscribe(actor)
    try:
        while not await request.is_disconnected():
            try:
                event, payload = await asyncio.wait_for(queue.get(), timeout=HEARTBEAT_S)
            except TimeoutError:
                yield ": heartbeat\n\n"
                continue
            yield f"event: {event}\ndata: {json.dumps(payload)}\n\n"
    finally:
        stream_service.unsubscribe(actor, queue)
        LOGGER.info("stream_disconnected", extra={**get_logging_context(), "actor": actor})


@router.get("/stream")
async def stream_actor_events(
    request: Request, world: str, actor: ActorPath, _token: IsekaiTokenQueryDep
) -> StreamingResponse:
    """Every grant, evolution and decay for ``actor``, as they happen.

    The world check runs before the response starts, so an unknown world is a
    plain 404 rather than a stream that opens and then carries an error.
    """
    require_known_world(world)

    return StreamingResponse(
        _events(request, actor),
        media_type="text/event-stream",
        headers={"Cache-Control": "no-cache", "X-Accel-Buffering": "no"},
    )
