"""Fixtures and helpers the ``link_service`` suites share.

The ``actor``, ``crowd_engine`` and ``enqueued`` fixtures, and the crowd motif's constants and
run, are used across the suites; the test files import the non-fixture helpers
from here, as ``tests/unit/floors/`` does.
"""

from __future__ import annotations

from collections.abc import Callable
from typing import Any, cast
from uuid import UUID, uuid4

import pytest
from sqlalchemy.ext.asyncio import AsyncSession

from isekai_oracle.contract.common import Outcome, SocialBreakState, Verb
from isekai_oracle.contract.event import Event
from isekai_oracle.invention import service as invention_service
from isekai_oracle.motifs.compiler import CompiledMotif
from isekai_oracle.motifs.engine import MotifEngine
from isekai_oracle.motifs.loader import load_shipped_motifs
from isekai_oracle.motifs.tracker import MotifCrossing
from isekai_oracle.services import link_service
from isekai_oracle.tests.helpers.events import make_ctx, make_event
from isekai_oracle.tests.integration.support.floors import BRAVEST_ACTOR, BRAVEST_FLOOR

CROWD = "crowd_intimidate"
HITS_TO_CROSS = 7
STEP_MS = 1000

FREQUENCY_MOTIF = "dodge_burst"


def _crowd_motifs() -> list[CompiledMotif]:
    """Only ``crowd_intimidate``, so one batch produces exactly one crossing."""
    return [compiled for compiled in load_shipped_motifs() if compiled.motif.id == CROWD]


def _crossing_run(actor: str) -> list[Event]:
    return [
        make_event(actor=actor, verb=Verb.INTIMIDATE, t_ticks=index * STEP_MS, ctx=make_ctx(enemies_in_range=3))
        for index in range(HITS_TO_CROSS)
    ]


@pytest.fixture
def crowd_engine() -> MotifEngine:
    engine = MotifEngine(_crowd_motifs())
    link_service.configure(engine)
    return engine


@pytest.fixture
def actor(actor_factory: Callable[[], str]) -> str:
    return actor_factory()


def _in_transaction(session: AsyncSession) -> bool:
    """Whether ``session`` has an open transaction, bypassing the project's local
    ``AsyncSession`` stub -- which, being a deliberately narrow typed surface
    (``stubs/sqlalchemy/ext/asyncio/__init__.pyi``), never declared this method.
    """
    return bool(cast(Any, session).in_transaction())


async def _no_enqueue(_session: AsyncSession, _crossing: MotifCrossing) -> UUID:
    """Stand in for the invention job runner: A5's pipeline is not what these tests pin."""
    return uuid4()


@pytest.fixture
def enqueued(monkeypatch: pytest.MonkeyPatch) -> list[MotifCrossing]:
    """Every crossing ``invention_service.enqueue`` was handed, in order; no job is written and no model runs."""
    recorded: list[MotifCrossing] = []

    async def record_enqueue(_db: AsyncSession, crossing: MotifCrossing) -> UUID:
        recorded.append(crossing)
        return uuid4()

    monkeypatch.setattr(invention_service, "enqueue", record_enqueue)
    return recorded


def _bravest_break(actor: str, state: SocialBreakState, *, target: str = BRAVEST_ACTOR) -> Event:
    return make_event(
        actor=actor,
        verb=Verb.PERSUADE,
        outcome=Outcome.SUCCESS,
        target=target,
        ctx=make_ctx(floor=BRAVEST_FLOOR, social_break=state),
    )
