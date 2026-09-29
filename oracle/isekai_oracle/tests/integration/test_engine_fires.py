"""``ingest_batch``'s fire sink: the seam A6 credits skill proficiency through.

``ingest_batch``'s return type is load-bearing across the motif-persistence
suites, so fire-level detail is exposed through an optional sink instead of by
widening it. The sink is synchronous and in-memory -- it makes no durability
claim of its own, and ``ingest_batch`` logs nothing on its behalf: the real
persistence event is ``skill_service.credit_fires``'s own
``skill_proficiency_credited`` log, logged from whichever transaction actually
credits a fire.
"""

from __future__ import annotations

import pytest
from sqlalchemy.ext.asyncio import AsyncSession

from isekai_oracle.contract.common import Verb
from isekai_oracle.contract.event import Event
from isekai_oracle.motifs.compiler import CompiledMotif, compile_motif
from isekai_oracle.motifs.engine import MotifEngine, SkillFire
from isekai_oracle.motifs.loader import load_shipped_motifs
from isekai_oracle.tests.helpers.events import make_ctx, make_event

MOTIF_ID = "low-hp-dodge"


def _motif() -> CompiledMotif:
    return compile_motif(
        {
            "id": MOTIF_ID,
            "kind": "context",
            "window_ticks": 1000,
            "threshold": 1.5,
            "decay_half_life_s": 60.0,
            "pattern": {"verb": "dodge", "where": {"field": "hp_pct", "op": "lt", "value": 25}},
        }
    )


def _matching(actor: str, t_ticks: int) -> Event:
    return make_event(actor=actor, t_ticks=t_ticks, ctx=make_ctx(hp_pct=10.0))


def _non_matching(actor: str, t_ticks: int) -> Event:
    return make_event(actor=actor, t_ticks=t_ticks, ctx=make_ctx(hp_pct=90.0))


class TestOnFireSink:
    @pytest.mark.asyncio
    async def test_it_collects_one_fire_per_hit_across_the_batch(self, session: AsyncSession) -> None:
        engine = MotifEngine([_motif()])
        collected: list[SkillFire] = []

        await engine.ingest_batch(
            session,
            [_matching("player:fire", 0), _matching("player:fire", 100), _non_matching("player:fire", 200)],
            on_fire=collected.append,
        )

        assert [fire.t_ticks for fire in collected] == [0, 100]
        assert {fire.motif_id for fire in collected} == {MOTIF_ID}

    @pytest.mark.asyncio
    async def test_a_batch_with_no_matches_calls_the_sink_never(self, session: AsyncSession) -> None:
        engine = MotifEngine([_motif()])
        collected: list[SkillFire] = []

        await engine.ingest_batch(session, [_non_matching("player:quiet", 0)], on_fire=collected.append)

        assert collected == []

    @pytest.mark.asyncio
    async def test_omitting_the_sink_returns_the_same_crossings(self, session: AsyncSession) -> None:
        """The sink is additive: a caller that does not pass one sees today's behaviour exactly."""
        events = [_matching("player:nosink", 0), _matching("player:nosink", 100)]

        with_sink = await MotifEngine([_motif()]).ingest_batch(session, events, on_fire=lambda _fire: None)
        without_sink = await MotifEngine([_motif()]).ingest_batch(session, events)

        assert [(c.actor, c.motif_id) for c in with_sink] == [(c.actor, c.motif_id) for c in without_sink]

    @pytest.mark.asyncio
    async def test_the_sink_sees_the_event_that_triggered_the_fire(self, session: AsyncSession) -> None:
        engine = MotifEngine([_motif()])
        triggering = _matching("player:carry", 50)
        collected: list[SkillFire] = []

        await engine.ingest_batch(session, [triggering], on_fire=collected.append)

        assert collected[0].event.id == triggering.id
        assert collected[0].event_ids == (triggering.id,)

    @pytest.mark.asyncio
    async def test_fires_are_delivered_in_batch_order(self, session: AsyncSession) -> None:
        """``ingest_batch`` sorts by ``(t_ticks, id)``; the sink follows that same order."""
        engine = MotifEngine([_motif()])
        collected: list[SkillFire] = []

        await engine.ingest_batch(
            session,
            [_matching("player:order", 300), _matching("player:order", 100), _matching("player:order", 200)],
            on_fire=collected.append,
        )

        assert [fire.t_ticks for fire in collected] == [100, 200, 300]


class TestShippedWindowTicks:
    """``window_ms`` became ``window_ticks`` at one tick per nominal millisecond; the shipped motifs still fire."""

    @staticmethod
    def _dodge_burst() -> CompiledMotif:
        return next(compiled for compiled in load_shipped_motifs() if compiled.motif.id == "dodge_burst")

    def test_dodge_burst_keeps_its_two_thousand_tick_window(self) -> None:
        assert self._dodge_burst().motif.window_ticks == 2000

    @pytest.mark.asyncio
    async def test_three_dodges_inside_the_window_fire_on_the_third(self, session: AsyncSession) -> None:
        engine = MotifEngine([self._dodge_burst()])
        collected: list[SkillFire] = []

        await engine.ingest_batch(
            session,
            [
                make_event(actor="player:burst", verb=Verb.DODGE, t_ticks=turn * 700, actor_turn=turn)
                for turn in range(3)
            ],
            on_fire=collected.append,
        )

        assert [(fire.motif_id, fire.t_ticks) for fire in collected] == [("dodge_burst", 1400)]

    @pytest.mark.asyncio
    async def test_three_dodges_spread_past_the_window_never_fire(self, session: AsyncSession) -> None:
        engine = MotifEngine([self._dodge_burst()])
        collected: list[SkillFire] = []

        await engine.ingest_batch(
            session,
            [
                make_event(actor="player:spread", verb=Verb.DODGE, t_ticks=turn * 1500, actor_turn=turn)
                for turn in range(3)
            ],
            on_fire=collected.append,
        )

        assert collected == []
