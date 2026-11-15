"""A fixed-seed scripted run, reporting where the skill XP thresholds land (RFC 0017 A2, proposal D-SKILLXP).

``tests/fixtures/skill_xp/recorded_run.json`` stands in for an operator-recorded
run (its ``_reason`` says why). Each row is pushed through the real bank path,
one crossing and one credited event, with the run's deepest floor advanced as
the script goes. When ``earned`` reaches ``required`` the run opens an offer and
resolves it through the real ``skill_xp_service.open_offer`` and ``consume_offer``
(RFC 0017 A4, #1140), committing as the resolution does: it records the floor,
takes the offer's ``required`` from ``earned`` and advances the ordinal.

The floors of the first and second thresholds are reported, through
``record_property`` and a log line, and never asserted as tuning (acceptance 2:
"reported by test, not asserted as tuning"). Only invariants are asserted: both
thresholds are reached, the second is deeper than the first, a fresh replay
under the same seed reports the same floors, every reported ``required`` is
``skill_xp_required``'s, each consume leaves ``earned`` at what it was less that
offer's ``required`` and the ordinal one higher, and the XP taken plus the XP
left never exceeds the bank.
"""

from __future__ import annotations

import json
import logging
from collections.abc import Callable
from dataclasses import dataclass
from pathlib import Path
from typing import Any

import pytest
from sqlalchemy import update
from sqlalchemy.ext.asyncio import AsyncSession, async_sessionmaker
from sqlmodel import col

from isekai_oracle.core.config import settings
from isekai_oracle.domain import skill_xp_track
from isekai_oracle.domain.skill_xp import skill_xp_earned, skill_xp_required
from isekai_oracle.floors.service import seed_for_world
from isekai_oracle.models.run import Run
from isekai_oracle.services import link_service, skill_xp_service
from isekai_oracle.tests.helpers.events import make_ctx, make_event
from isekai_oracle.tests.helpers.invention import make_crossing
from isekai_oracle.tests.integration.support.crossing_bank import bank_rows
from isekai_oracle.tests.integration.support.runs import seed_run, stored_skill_xp

pytestmark = pytest.mark.usefixtures("no_floor_generation")

RECORDED_RUN = Path(__file__).resolve().parents[2] / "fixtures" / "skill_xp" / "recorded_run.json"
LOGGER = logging.getLogger(__name__)


def _script() -> list[dict[str, Any]]:
    loaded: dict[str, Any] = json.loads(RECORDED_RUN.read_text(encoding="utf-8"))
    crossings: list[dict[str, Any]] = loaded["crossings"]
    return crossings


async def _play(
    session: AsyncSession, session_maker: async_sessionmaker[AsyncSession], actor: str, run_id: str
) -> list[int]:
    """Replay the script for ``actor`` in ``run_id``; the floor of each threshold the consumer opened."""
    await seed_run(session, run_id, [actor])
    seed = seed_for_world(settings.world_id)
    thresholds: list[int] = []
    deepest = 0
    taken_total = 0
    for index, row in enumerate(_script()):
        floor = int(row["floor"])
        if floor > deepest:
            deepest = floor
            await session.execute(update(Run).where(col(Run.run_id) == run_id).values(deepest_floor=deepest))
            await session.commit()
        event_id = f"e-recorded-{run_id}-{index}"
        crossing = make_crossing(
            actor=actor, motif_id=row["motif_id"], score=float(row["score"]), event_ids=(event_id,)
        )
        event = make_event(id=event_id, actor=actor, ctx=make_ctx(floor=floor))
        outcome = await link_service._bank_crossings(session, [crossing], [event])
        assert outcome.banked == 1

        stored = await stored_skill_xp(session_maker, run_id)
        state = skill_xp_track.load_for(stored, actor)
        assert state is not None
        report = await skill_xp_service.report(session, actor)
        assert report is not None
        assert report.earned == state["earned"]
        assert report.required == skill_xp_required(state["ordinal"], deepest, seed)
        if report.earned >= report.required:
            thresholds.append(floor)
            offer = _Offer(actor, run_id, f"offer:recorded:{run_id}:{len(thresholds)}", report.required)
            taken_total += await _resolve_offer(session, session_maker, offer)
    final = skill_xp_track.load_for(await stored_skill_xp(session_maker, run_id), actor)
    assert final is not None
    assert taken_total + final["earned"] <= sum(skill_xp_earned(row.floor) for row in await bank_rows(session, actor))
    return thresholds


@dataclass(frozen=True)
class _Offer:
    """One offer the script's run opens: whose, in which run, its id, and the ``required`` the report named."""

    actor: str
    run_id: str
    offer_id: str
    required: int


async def _resolve_offer(session: AsyncSession, session_maker: async_sessionmaker[AsyncSession], offer: _Offer) -> int:
    """Open and resolve one offer as the game and ``offer_service`` would; the XP it took."""
    actor, run_id, offer_id, required = offer.actor, offer.run_id, offer.offer_id, offer.required
    before = skill_xp_track.load_for(await stored_skill_xp(session_maker, run_id), actor)
    assert before is not None
    await skill_xp_service.open_offer(session, actor, offer_id)
    opened = skill_xp_track.load_for(await stored_skill_xp(session_maker, run_id), actor)
    assert opened is not None
    assert opened["offer"] == {"offer_id": offer_id, "required": required}

    consumed = await skill_xp_service.consume_offer(session, actor, offer_id)
    await session.commit()

    after = skill_xp_track.load_for(await stored_skill_xp(session_maker, run_id), actor)
    assert after is not None
    assert consumed is not None
    assert after["earned"] == before["earned"] - required
    assert after["ordinal"] == before["ordinal"] + 1
    assert "offer" not in after
    return consumed.taken


async def test_the_recorded_run_reaches_two_thresholds_and_reports_their_floors(
    session: AsyncSession,
    session_maker: async_sessionmaker[AsyncSession],
    actor_factory: Callable[[], str],
    record_property: Callable[[str, object], None],
) -> None:
    first = await _play(session, session_maker, actor_factory(), "run:recorded-a")
    replay = await _play(session, session_maker, actor_factory(), "run:recorded-b")

    record_property("skill_xp_first_threshold_floor", first[0] if first else None)
    record_property("skill_xp_second_threshold_floor", first[1] if len(first) > 1 else None)
    LOGGER.info("skill_xp_recorded_run_thresholds", extra={"floors": first})

    assert len(first) >= 2, first
    assert first[1] > first[0]
    assert replay == first
