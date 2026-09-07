"""The tree viewer's fan-out queues (RFC 0001 C5).

Unit rather than integration because the module holds no database at all: the
queues are process-lifetime state, the same shape ``link_service``'s delivery
map is, and every assertion below is about that dict and the queues in it.
"""

from __future__ import annotations

import asyncio
from collections.abc import Generator

import pytest

from isekai_oracle.services import stream_service

ACTOR = "player:stream"
OTHER = "player:elsewhere"


@pytest.fixture(autouse=True)
def fresh_stream_state() -> Generator[None]:
    """The queue map is process-lifetime state; a test must not inherit another's."""
    stream_service.reset()
    yield
    stream_service.reset()


def test_a_broadcast_reaches_a_subscribed_queue() -> None:
    queue = stream_service.subscribe(ACTOR)

    stream_service.broadcast(ACTOR, "grant", {"actor": ACTOR})

    assert queue.get_nowait() == ("grant", {"actor": ACTOR})


def test_every_subscriber_on_one_actor_receives_the_same_event() -> None:
    """Fan-out, not hand-off: two browser tabs on one actor are two queues."""
    first = stream_service.subscribe(ACTOR)
    second = stream_service.subscribe(ACTOR)

    stream_service.broadcast(ACTOR, "decay", {"actor": ACTOR})

    assert first.get_nowait() == ("decay", {"actor": ACTOR})
    assert second.get_nowait() == ("decay", {"actor": ACTOR})


def test_a_broadcast_to_another_actor_is_not_delivered() -> None:
    queue = stream_service.subscribe(ACTOR)

    stream_service.broadcast(OTHER, "grant", {"actor": OTHER})

    with pytest.raises(asyncio.QueueEmpty):
        queue.get_nowait()


def test_a_broadcast_with_no_subscribers_neither_raises_nor_leaks_an_entry() -> None:
    """Every grant path broadcasts unconditionally; nobody watching is the ordinary case."""
    stream_service.broadcast(ACTOR, "grant", {"actor": ACTOR})

    assert stream_service.subscriber_count(ACTOR) == 0


def test_unsubscribe_drops_the_queue_and_the_actors_entry() -> None:
    queue = stream_service.subscribe(ACTOR)
    assert stream_service.subscriber_count(ACTOR) == 1

    stream_service.unsubscribe(ACTOR, queue)

    assert stream_service.subscriber_count(ACTOR) == 0


def test_unsubscribing_one_of_two_leaves_the_other_subscribed() -> None:
    first = stream_service.subscribe(ACTOR)
    second = stream_service.subscribe(ACTOR)

    stream_service.unsubscribe(ACTOR, first)

    assert stream_service.subscriber_count(ACTOR) == 1
    stream_service.broadcast(ACTOR, "grant", {"actor": ACTOR})
    assert second.get_nowait() == ("grant", {"actor": ACTOR})


def test_unsubscribing_a_queue_twice_is_not_an_error() -> None:
    """The SSE route unsubscribes in a ``finally``, which can run after a reset."""
    queue = stream_service.subscribe(ACTOR)
    stream_service.unsubscribe(ACTOR, queue)

    stream_service.unsubscribe(ACTOR, queue)

    assert stream_service.subscriber_count(ACTOR) == 0


def test_reset_drops_every_actors_queues() -> None:
    stream_service.subscribe(ACTOR)
    stream_service.subscribe(OTHER)

    stream_service.reset()

    assert stream_service.subscriber_count(ACTOR) == 0
    assert stream_service.subscriber_count(OTHER) == 0
