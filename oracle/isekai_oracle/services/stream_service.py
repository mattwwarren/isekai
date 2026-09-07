"""Per-actor fan-out to whatever is watching a skill tree (RFC 0001 C5).

Three lifecycle moments already commit somewhere: a grant leaves through the
link, an evolution is written by the invention pipeline, and a death is settled
by the skill service. Each of them now also drops an event here, and the SSE
route drains it into a browser.

In-memory and process-lifetime, deliberately -- the same shape ``link_service``'s
delivery map is. There is nothing to persist: a viewer that was not connected
when an event fired does not want it replayed later, it wants the tree, which is
what ``GET .../skills`` is for. So a broadcast with nobody listening is a no-op
rather than a backlog, and a restart drops every queue exactly as it drops every
connection that owned one.

Keyed by actor alone, not by ``(world, actor)``: v0.1.0 runs one world per
oracle process (``core/config.py``), the same reason ``GrantedSkill`` carries no
world column. The SSE route still checks the world before it subscribes, so a
request naming another one 404s rather than quietly joining this world's fan-out.
"""

from __future__ import annotations

import asyncio
import logging
from typing import Any, Literal

from isekai_oracle.core.logging import get_logging_context

LOGGER = logging.getLogger(__name__)

StreamEventName = Literal["grant", "evolution", "decay"]
"""The three lifecycle moments this module fans out. Typed so a typo at a call
site is a mypy error rather than a listener name the browser never fires."""

StreamEvent = tuple[str, dict[str, Any]]
"""One frame's ``(event name, payload)``, kept as a tuple so the queue carries
both halves the SSE wire format needs without a class that would only ever
be unpacked."""

_SUBSCRIBERS: dict[str, set[asyncio.Queue[StreamEvent]]] = {}


def subscribe(actor: str) -> asyncio.Queue[StreamEvent]:
    """Open a queue that will receive every later event for ``actor``.

    Unbounded on purpose: ``broadcast`` is called from inside transactions that
    have just committed, so it must never block or fail, and a bound would make
    a slow reader able to stall a grant.
    """
    queue: asyncio.Queue[StreamEvent] = asyncio.Queue()
    _SUBSCRIBERS.setdefault(actor, set()).add(queue)
    LOGGER.info(
        "stream_subscribed",
        extra={**get_logging_context(), "actor": actor, "subscriber_count": subscriber_count(actor)},
    )
    return queue


def unsubscribe(actor: str, queue: asyncio.Queue[StreamEvent]) -> None:
    """Drop ``queue``, and the actor's entry with it once nothing is left.

    Tolerant of a queue that is already gone: the SSE route unsubscribes from a
    ``finally``, which can run after ``reset`` has already cleared the map.
    """
    queues = _SUBSCRIBERS.get(actor)
    if queues is None:
        return
    queues.discard(queue)
    if not queues:
        del _SUBSCRIBERS[actor]
    LOGGER.info(
        "stream_unsubscribed",
        extra={**get_logging_context(), "actor": actor, "subscriber_count": subscriber_count(actor)},
    )


def broadcast(actor: str, event: StreamEventName, payload: dict[str, Any]) -> None:
    """Hand one event to every queue watching ``actor``.

    Synchronous and non-blocking (``put_nowait`` on an unbounded queue), which
    is what lets a caller fire it straight after a commit without making the
    write path await anything.
    """
    queues = _SUBSCRIBERS.get(actor, set())
    for queue in queues:
        queue.put_nowait((event, payload))
    LOGGER.info(
        "stream_broadcast",
        extra={**get_logging_context(), "actor": actor, "event": event, "subscriber_count": len(queues)},
    )


def subscriber_count(actor: str) -> int:
    """How many queues are watching ``actor``. Exists for the tests, which have
    no other way to assert a disconnect actually released its subscription."""
    return len(_SUBSCRIBERS.get(actor, ()))


def reset() -> None:
    """Drop every actor's queues.

    Process-lifetime state has no other owner, so a test that needs a clean one
    has nowhere else to ask.
    """
    _SUBSCRIBERS.clear()
