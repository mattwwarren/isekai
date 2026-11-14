"""Link frames the suites send, and readers of what the oracle sent back and logged."""

import logging
from collections.abc import Iterator
from typing import Any

import pytest
from pydantic import JsonValue

from isekai_oracle.api import link_capabilities
from isekai_oracle.contract.common import SocialBreakState, Verb
from isekai_oracle.contract.event import Event
from isekai_oracle.core.config import settings
from isekai_oracle.services import link_service
from isekai_oracle.tests.helpers.contract_fixtures import link_message_fixture, payload_of, world_shaped_frame
from isekai_oracle.tests.helpers.events import make_ctx, make_event
from isekai_oracle.tests.helpers.logs import capture_logs, logged_named, logged_text
from isekai_oracle.tests.integration.support.floors import BRAVEST_ACTOR, BRAVEST_FLOOR
from isekai_oracle.tests.integration.support.link_socket import LinkSocket


def hello_frame(
    seq: int,
    last_ack: int = 0,
    actors: list[str] | None = None,
    run: str | None = None,
    capabilities: list[str] | None = None,
) -> dict[str, Any]:
    payload: dict[str, Any] = {"world": settings.world_id, "last_ack": last_ack}
    if actors is not None:
        payload["actors"] = actors
    # Omitted rather than null when absent: the contract refuses an explicit null run.
    if run is not None:
        payload["run"] = run
    # Omitted rather than null for the same reason (RFC 0012 proposal): absent advertises nothing.
    if capabilities is not None:
        payload["capabilities"] = capabilities
    return {"type": "hello", "seq": seq, "payload": payload}


VITALS_FLOOR = 2


def damage_frame(seq: int, actor: str, hp_pct: float, t_ticks: int, *, verb: Verb = Verb.STRIKE) -> dict[str, Any]:
    """An event whose only interesting field is the actor's own remaining HP.

    A non-dex verb by default: a dex verb also credits a BODY row (RFC 0015 A2),
    so a dodge needs ``verb=Verb.DODGE`` on purpose.
    """
    ev = make_event(actor=actor, verb=verb, t_ticks=t_ticks, ctx=make_ctx(hp_pct=hp_pct, floor=VITALS_FLOOR))
    return {"type": "event", "seq": seq, "payload": ev.model_dump(mode="json", by_alias=True)}


def bravest_besting_frame(
    seq: int, actor: str, state: SocialBreakState, *, t_ticks: int = 0, **ctx: object
) -> dict[str, Any]:
    """A persuasion whose ``social_break`` is ``state``, aimed at ``BRAVEST_ACTOR``.

    Lands on the bravest's floor unless ``ctx`` names another; every other
    ``ctx`` field (``hp_pct``, ``floor``) is passed to ``make_ctx`` as given.
    """
    ev = make_event(
        actor=actor,
        target=BRAVEST_ACTOR,
        verb=Verb.PERSUADE,
        t_ticks=t_ticks,
        ctx=make_ctx(**{"floor": BRAVEST_FLOOR, "social_break": state, **ctx}),
    )
    return {"type": "event", "seq": seq, "payload": ev.model_dump(mode="json", by_alias=True)}


def refresh_payloads(frames: list[dict[str, Any]]) -> list[dict[str, Any]]:
    """Every refresh payload in a batch of received frames, in the order they arrived."""
    return [frame["payload"] for frame in frames if frame["type"] == "refresh"]


# The capability-gate suites' shared reading of one link exchange (#739, #781):
# lifted out of `test_link_capabilities.py`, which held the only copy, when the
# grant-motif suite needed the same frames, replies and log lines.

WITHHELD = "link_capability_withheld"
DISPATCHED = "link_grant_dispatched"


def event_frame(seq: int, actor: str) -> dict[str, Any]:
    """One ``intimidate`` event from ``actor``, the frame whose reply carries that actor's undispatched grants."""
    ev = make_event(actor=actor, verb=Verb.INTIMIDATE, t_ticks=0)
    return {"type": "event", "seq": seq, "payload": ev.model_dump(mode="json", by_alias=True)}


async def reply_to(socket: LinkSocket, frame: dict[str, Any], barrier_seq: int) -> list[dict[str, Any]]:
    """Every frame the oracle sent answering ``frame``, ended by a ``world_shaped`` barrier's own ack.

    The oracle dispatches one frame at a time and only acks a ``world_shaped``,
    so the frames ahead of the barrier's ack are the whole reply: no timeout is
    waited out to prove nothing more came. ``barrier_seq`` must be the highest
    seq this socket has sent, since the ack carries the cumulative watermark.
    """
    await socket.send(frame)
    barrier: dict[str, Any] = world_shaped_frame()
    barrier["seq"] = barrier_seq
    await socket.send(barrier)
    frames: list[dict[str, Any]] = []
    while True:
        received = await socket.receive_json()
        if received["type"] == "ack" and received["payload"]["seq"] == barrier_seq:
            return frames
        frames.append(received)


def skills_fired_event(actor: str, skill_ids: list[str], **overrides: object) -> Event:
    """A ``dodge`` from ``actor`` whose ``skills_fired`` names ``skill_ids``, the event that credits those skills."""
    return make_event(actor=actor, verb=Verb.DODGE, skills_fired=skill_ids, **overrides)


def skills_fired_frame(seq: int, actor: str, skill_ids: list[str], **overrides: object) -> dict[str, Any]:
    """``skills_fired_event`` as one link ``event`` frame."""
    ev = skills_fired_event(actor, skill_ids, **overrides)
    return {"type": "event", "seq": seq, "payload": ev.model_dump(mode="json", by_alias=True)}


def golden_frame(name: str, seq: int | None = None, **payload: JsonValue) -> dict[str, Any]:
    """One golden ``link_message`` frame, resequenced when ``seq`` is given, with any payload key overridden.

    Built from a fixture rather than a literal so the frames a route is driven
    with are the same ones both validators judge.
    """
    frame = link_message_fixture("valid", name)
    frame["payload"] = {**payload_of(frame), **payload}
    if seq is not None:
        frame["seq"] = seq
    return frame


async def ack_then_refresh(socket: LinkSocket, frame: dict[str, Any]) -> dict[str, Any]:
    """Send ``frame``; its ack is the next frame read, and the refresh after it is returned."""
    await socket.send(frame)
    assert (await socket.receive_json())["type"] == "ack"
    refresh = await socket.receive_json()
    assert refresh["type"] == "refresh"
    payload: dict[str, Any] = refresh["payload"]
    return payload


async def next_is_hello(socket: LinkSocket, seq: int) -> None:
    """Nothing was queued: a hello's reply is the next frame read."""
    await socket.send(hello_frame(seq))
    assert (await socket.receive_json())["type"] == "hello"


def of_type(frames: list[dict[str, Any]], frame_type: str) -> list[dict[str, Any]]:
    return [frame for frame in frames if frame["type"] == frame_type]


def granted_ids(frames: list[dict[str, Any]]) -> list[str]:
    return [frame["payload"]["skill"]["id"] for frame in of_type(frames, "grant")]


def withheld(records: list[logging.LogRecord]) -> list[tuple[str, str, str]]:
    """Each ``link_capability_withheld`` line as ``(surface, actor, skill_id)``, in emission order."""
    return [
        (logged_text(record, "surface"), logged_text(record, "actor"), logged_text(record, "skill_id"))
        for record in logged_named(records, WITHHELD)
    ]


def proficiency_withheld(actor: str, *skill_ids: str) -> list[tuple[str, str, str]]:
    """The ``withheld`` lines a hello snapshot logs for ``actor``'s skills, in id order (#784).

    A game that did not list ``skill_proficiency`` is still queried for each
    hello actor's skills, and each one withheld is logged once per socket.
    """
    return [(link_capabilities.SKILL_PROFICIENCY_SURFACE, actor, skill_id) for skill_id in skill_ids]


def skill_xp_withheld(actor: str) -> list[tuple[str, str, str]]:
    """The one ``withheld`` line a socket logs for ``skill_xp`` (RFC 0017 A2): no skill id, the first actor."""
    return [(link_capabilities.SKILL_XP_SURFACE, actor, "")]


def dispatched_ids(records: list[logging.LogRecord]) -> list[str]:
    return [logged_text(record, "skill_id") for record in logged_named(records, DISPATCHED)]


class LinkLogs:
    """The gate's and the delivery bookkeeping's lines one test emitted, from the two loggers that write them."""

    def __init__(self) -> None:
        self.gate: list[logging.LogRecord] = []
        self.dispatch: list[logging.LogRecord] = []


@pytest.fixture
def link_logs() -> Iterator[LinkLogs]:
    captured = LinkLogs()
    with (
        capture_logs(logging.getLogger(link_capabilities.__name__), logging.INFO) as gate,
        capture_logs(logging.getLogger(link_service.__name__), logging.INFO) as dispatch,
    ):
        captured.gate = gate
        captured.dispatch = dispatch
        yield captured
