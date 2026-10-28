"""The grant-delivery suites' Prometheus reader, grant-report readers and hello drivers."""

from collections.abc import Callable
from typing import Any

from prometheus_client import Counter

from isekai_oracle.core.config import settings
from isekai_oracle.core.metrics import link_grant_reports_total, link_grants_undeliverable_total
from isekai_oracle.services import link_service
from isekai_oracle.tests.helpers.contract_fixtures import grant_report_frame
from isekai_oracle.tests.integration.support.link_frames import hello_frame, of_type, reply_to
from isekai_oracle.tests.integration.support.link_socket import LinkSocket


def counter_value(counter: Counter, **labels: str) -> float:
    """One labelled Prometheus series' current value; the single typed reader of ``_value.get()``."""
    value: float = counter.labels(**labels)._value.get()
    return value


def _reports(outcome: str, disposition: str) -> float:
    """This world's ``link_grant_reports_total`` for one outcome and disposition."""
    return counter_value(link_grant_reports_total, world=settings.world_id, outcome=outcome, disposition=disposition)


def _undeliverable(reason: str) -> float:
    """This world's ``link_grants_undeliverable_total`` for one reason."""
    return counter_value(link_grants_undeliverable_total, world=settings.world_id, reason=reason)


def _attempts_or_none(actor: str, skill_id: str) -> link_service.GrantAttempts | None:
    """The link's per-item delivery attempts for ``actor``'s ``skill_id``, or ``None`` when none are tracked."""
    return link_service._STATE.delivery[actor].attempts.get(skill_id)


def _attempts(actor: str, skill_id: str) -> link_service.GrantAttempts:
    """The link's per-item delivery attempts for ``actor``'s ``skill_id``, which must be tracked."""
    attempts = _attempts_or_none(actor, skill_id)
    assert attempts is not None
    return attempts


# The grant-delivery suites' shared multi-hello drivers (#786): the motif suite
# and the report suite both need one hello's reply on a fresh socket, and the
# hello, answer, hello loop that walks an item up to its cap.

ANSWER_ACK = "ack"
ANSWER_APPLIED = "applied"
ANSWER_REFUSED = "refused"
ANSWER_SILENT = "silent"
ANSWER_REFUSED_REASON = "motif_refused"
"""The reason ``hello_rounds`` refuses with: a grant whose mined document the game refused."""


async def hello_reply(
    open_link: Callable[..., LinkSocket],
    actors: list[str],
    capabilities: list[str] | None,
    *,
    seq: int = 1,
    last_ack: int = 0,
) -> list[dict[str, Any]]:
    """Every frame the oracle sent answering one ``hello`` on a fresh socket, which then closes."""
    async with open_link() as socket:
        assert await socket.accepted()
        return await reply_to(
            socket, hello_frame(seq, last_ack=last_ack, actors=actors, capabilities=capabilities), seq + 1
        )


def _answers(socket: LinkSocket, grants: list[dict[str, Any]], answer: str) -> list[dict[str, Any]]:
    """The frames a game sends back for ``grants``, numbered after everything ``socket`` has sent."""
    if answer == ANSWER_SILENT or not grants:
        return []
    seq = socket.last_sent_seq
    if answer == ANSWER_ACK:
        return [{"type": "ack", "seq": seq + 1, "payload": {"seq": socket.last_received_seq}}]
    reason = ANSWER_REFUSED_REASON if answer == ANSWER_REFUSED else None
    return [
        grant_report_frame(
            seq + index, grant["payload"]["actor"], grant["payload"]["skill"]["id"], grant["seq"], reason
        )
        for index, grant in enumerate(grants, start=1)
    ]


async def hello_rounds(
    socket: LinkSocket,
    rounds: int,
    *,
    actors: list[str],
    capabilities: list[str] | None,
    answer: str = ANSWER_ACK,
) -> list[list[dict[str, Any]]]:
    """``rounds`` hellos on one open socket, each grant they carry answered the way ``answer`` says.

    Reuses ``socket``: a repeated hello on the same socket counts toward the cap
    again, so this is a faithful way to reach hello 4 and hello 5. Each hello's
    ``last_ack`` is the highest oracle seq received so far, which is what a real
    game sends. ``answer`` is ``"ack"`` (one cumulative ``ack``), ``"applied"`` or
    ``"refused"`` (one ``grant_report`` per grant, the refusal ``motif_refused``)
    or ``"silent"`` (nothing). Inbound seqs continue from whatever the test
    already sent on the socket. One list of frames per round comes back, the
    oracle's own ``ack`` frames dropped.
    """
    result: list[list[dict[str, Any]]] = []
    for _round in range(rounds):
        seq = socket.last_sent_seq + 1
        hello = hello_frame(seq, last_ack=socket.last_received_seq, actors=actors, capabilities=capabilities)
        frames = await reply_to(socket, hello, seq + 1)
        answers = _answers(socket, of_type(frames, "grant"), answer)
        for frame in answers[:-1]:
            await socket.send(frame)
        if answers:
            frames += await reply_to(socket, answers[-1], answers[-1]["seq"] + 1)
        result.append([frame for frame in frames if frame["type"] != "ack"])
    return result
