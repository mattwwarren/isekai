"""Fixtures and helpers the ``link_service`` suites share.

The ``crowd_engine``, ``banked`` and ``no_floor_generation`` fixtures, and the crowd
motif's constants and run, are used across the suites; the test files import the non-fixture helpers
from here, as ``tests/unit/floors/`` does.
"""

from __future__ import annotations

from collections.abc import Sequence
from typing import Any, cast
from uuid import UUID, uuid4

import pytest
from sqlalchemy.ext.asyncio import AsyncSession

from isekai_oracle.contract.common import Outcome, SocialBreakState, Verb
from isekai_oracle.contract.event import Event
from isekai_oracle.motifs.compiler import CompiledMotif
from isekai_oracle.motifs.engine import MotifEngine
from isekai_oracle.motifs.loader import load_shipped_motifs
from isekai_oracle.motifs.tracker import MotifCrossing
from isekai_oracle.services import credit_service, crossing_bank_service, link_service
from isekai_oracle.services.crossing_bank_service import FlooredCrossing
from isekai_oracle.tests.helpers.events import make_ctx, make_event
from isekai_oracle.tests.integration.support.floors import BRAVEST_ACTOR, BRAVEST_FLOOR

CROWD = "crowd_intimidate"
HITS_TO_CROSS = 7
STEP_MS = 1000

FREQUENCY_MOTIF = "dodge_burst"


def _crowd_motifs() -> list[CompiledMotif]:
    """Only ``crowd_intimidate``, so one batch produces exactly one crossing."""
    return [compiled for compiled in load_shipped_motifs() if compiled.motif.id == CROWD]


def _crossing_run(actor: str, *, floor: int = 1) -> list[Event]:
    return [
        make_event(
            actor=actor,
            verb=Verb.INTIMIDATE,
            t_ticks=index * STEP_MS,
            ctx=make_ctx(enemies_in_range=3, floor=floor),
        )
        for index in range(HITS_TO_CROSS)
    ]


@pytest.fixture
def crowd_engine() -> MotifEngine:
    engine = MotifEngine(_crowd_motifs())
    link_service.configure(engine)
    return engine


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
def banked(monkeypatch: pytest.MonkeyPatch) -> list[MotifCrossing]:
    """Every crossing ``crossing_bank_service.bank_crossings`` was handed, in order; no bank row is written."""
    recorded: list[MotifCrossing] = []

    async def record_bank(_db: AsyncSession, entries: Sequence[FlooredCrossing], *, rotation: int) -> int:
        assert rotation >= 0
        recorded.extend(entry.crossing for entry in entries)
        return len(entries)

    monkeypatch.setattr(crossing_bank_service, "bank_crossings", record_bank)
    return recorded


@pytest.fixture
def no_floor_generation(monkeypatch: pytest.MonkeyPatch) -> None:
    """Keep ``credit_service.ingest`` from generating floors for events on a floor past the first few."""

    async def no_floor_entered(*_args: object, **_kwargs: object) -> None:
        return None

    monkeypatch.setattr(credit_service, "on_floor_entered", no_floor_entered)


def _bravest_break(actor: str, state: SocialBreakState, *, target: str = BRAVEST_ACTOR) -> Event:
    return make_event(
        actor=actor,
        verb=Verb.PERSUADE,
        outcome=Outcome.SUCCESS,
        target=target,
        ctx=make_ctx(floor=BRAVEST_FLOOR, social_break=state),
    )
