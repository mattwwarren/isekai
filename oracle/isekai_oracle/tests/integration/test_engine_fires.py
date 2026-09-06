"""``ingest_batch``'s fire sink: the seam A6 credits skill proficiency through.

``ingest_batch``'s return type is load-bearing across the motif-persistence
suites, so fire-level detail is exposed through an optional sink instead of by
widening it. The sink is synchronous and in-memory -- it makes no durability
claim of its own, which is why the log line it feeds is emitted after the
batch's own commit, alongside the two ``log_persisted`` calls.
"""

from __future__ import annotations

import logging

import pytest
from sqlalchemy.ext.asyncio import AsyncSession

from isekai_oracle.contract.common import Verb
from isekai_oracle.contract.event import Event
from isekai_oracle.motifs import engine as engine_module
from isekai_oracle.motifs.compiler import CompiledMotif, compile_motif
from isekai_oracle.motifs.engine import MotifEngine, SkillFire
from isekai_oracle.tests.helpers.events import make_ctx, make_event
from isekai_oracle.tests.helpers.logs import capture_logs, logged_events, logged_number

MOTIF_ID = "low-hp-dodge"
FIRES_LOG = "skill_fires_ingested"


def _motif() -> CompiledMotif:
    return compile_motif(
        {
            "id": MOTIF_ID,
            "kind": "context",
            "window_ms": 1000,
            "threshold": 1.5,
            "decay_half_life_s": 60.0,
            "pattern": {"verb": "dodge", "where": {"field": "hp_pct", "op": "lt", "value": 25}},
        }
    )


def _matching(actor: str, t_ms: int) -> Event:
    return make_event(actor=actor, t_ms=t_ms, ctx=make_ctx(hp_pct=10.0))


def _non_matching(actor: str, t_ms: int) -> Event:
    return make_event(actor=actor, t_ms=t_ms, ctx=make_ctx(hp_pct=90.0))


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

        assert [fire.t_ms for fire in collected] == [0, 100]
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
        """``ingest_batch`` sorts by ``(t_ms, id)``; the sink follows that same order."""
        engine = MotifEngine([_motif()])
        collected: list[SkillFire] = []

        await engine.ingest_batch(
            session,
            [_matching("player:order", 300), _matching("player:order", 100), _matching("player:order", 200)],
            on_fire=collected.append,
        )

        assert [fire.t_ms for fire in collected] == [100, 200, 300]


class TestFireLogging:
    @pytest.mark.asyncio
    async def test_a_batch_with_fires_logs_once(self, session: AsyncSession) -> None:
        engine = MotifEngine([_motif()])

        with capture_logs(engine_module.LOGGER, level=logging.INFO) as records:
            await engine.ingest_batch(session, [_matching("player:log", 0), _matching("player:log", 100)])

        logged = [record for record in records if record.getMessage() == FIRES_LOG]
        assert len(logged) == 1
        assert logged_number(logged[0], "fires") == 2

    @pytest.mark.asyncio
    async def test_a_batch_with_no_fires_logs_nothing(self, session: AsyncSession) -> None:
        engine = MotifEngine([_motif()])

        with capture_logs(engine_module.LOGGER, level=logging.INFO) as records:
            await engine.ingest_batch(session, [_non_matching("player:silent", 0)])

        assert FIRES_LOG not in logged_events(records)

    @pytest.mark.asyncio
    async def test_an_empty_batch_logs_nothing(self, session: AsyncSession) -> None:
        engine = MotifEngine([_motif()])

        with capture_logs(engine_module.LOGGER, level=logging.INFO) as records:
            await engine.ingest_batch(session, [])

        assert FIRES_LOG not in logged_events(records)

    @pytest.mark.asyncio
    async def test_the_log_line_names_the_actors_and_motifs(self, session: AsyncSession) -> None:
        engine = MotifEngine([_motif()])

        with capture_logs(engine_module.LOGGER, level=logging.INFO) as records:
            await engine.ingest_batch(
                session,
                [_matching("player:a", 0), _matching("player:b", 100), make_event(actor="player:a", verb=Verb.STRIKE)],
            )

        logged = next(record for record in records if record.getMessage() == FIRES_LOG)
        assert logged.__dict__["actor"] == ["player:a", "player:b"]
        assert logged.__dict__["motifs"] == [MOTIF_ID]
