"""The oracle's run, and the record folded into it.

RFC 0010 D-RUN and D-MEMORY (proposed; ARCHITECTURE.md entry pending #538).
Three halves. ``bind_run`` and ``close_run`` write the row on the host session
the link hands them, and commit before returning. The folds take no host
session at all: each runs in a short-lived session of its own (R9), so the last
class here holds the host's own pending work up against a fold that fails and
one that succeeds.
"""

from __future__ import annotations

import asyncio
import json
import logging
from collections.abc import Awaitable, Callable, Iterator, Sequence
from datetime import UTC, datetime, timedelta
from uuid import uuid4

import pytest
from sqlalchemy import func, select
from sqlalchemy.ext.asyncio import AsyncSession, async_sessionmaker
from sqlmodel import col

from isekai_oracle.contract.common import SocialBreakState, Verb
from isekai_oracle.contract.event import Event
from isekai_oracle.contract.link_message import DeathPayload, RunEndReason
from isekai_oracle.core.config import settings
from isekai_oracle.db import session as db_session
from isekai_oracle.domain import run_record
from isekai_oracle.domain.run_record import Fact, RunRecord
from isekai_oracle.floors.service import generate_floor, seed_for_world
from isekai_oracle.models.ingested_event import IngestedEvent
from isekai_oracle.models.run import Run, RunReason, RunTransition
from isekai_oracle.motifs.run_summary import render_record
from isekai_oracle.services import run_service
from isekai_oracle.tests.helpers.events import make_ctx, make_event
from isekai_oracle.tests.helpers.logs import capture_logs, logged_number, logged_text
from isekai_oracle.tests.integration.conftest import (
    BRAVEST_ACTOR,
    BRAVEST_EVENT_ID,
    BRAVEST_FLOOR,
    FLOOR,
    KILLER,
    RiteGranter,
    death,
    floor_with_bravest,
    run_ended_payload,
    run_row,
    seed_run,
)

LOGGER_NAME = "isekai_oracle.services.run_service"

RUN_A = "run:a"
RUN_B = "run:b"
RUN_C = "run:c"

T0 = datetime(2026, 10, 1, 12, 0, tzinfo=UTC)


@pytest.fixture
def records() -> Iterator[list[logging.LogRecord]]:
    with capture_logs(logging.getLogger(LOGGER_NAME), logging.INFO) as captured:
        yield captured


def _named(records: list[logging.LogRecord], event: str) -> list[logging.LogRecord]:
    return [record for record in records if record.getMessage() == event]


async def _row(session_maker: async_sessionmaker[AsyncSession], run_id: str) -> Run:
    row = await run_row(session_maker, run_id)
    assert row is not None, run_id
    return row


async def _record(session_maker: async_sessionmaker[AsyncSession], run_id: str) -> RunRecord:
    """``run_id``'s stored record, typed: the column is untyped JSONB."""
    return run_record.load((await _row(session_maker, run_id)).record)


async def _flush(session: AsyncSession) -> None:
    """Send the host's pending work to the database without committing it: a query autoflushes first."""
    await session.execute(select(func.count()).select_from(IngestedEvent))


def _strike(actor: str, floor: int = 1) -> Event:
    return make_event(actor=actor, verb=Verb.STRIKE, ctx=make_ctx(floor=floor))


class TestBindRun:
    async def test_a_run_is_created_once(
        self, session: AsyncSession, session_maker: async_sessionmaker[AsyncSession], actor_factory: Callable[[], str]
    ) -> None:
        player = actor_factory()

        first = await run_service.bind_run(session, settings.world_id, RUN_A, [player])
        again = await run_service.bind_run(session, settings.world_id, RUN_A, [player])

        assert (first.created, first.closed, first.abandoned) == (True, False, ())
        assert (again.created, again.closed, again.joined, again.abandoned) == (False, False, 0, ())
        row = await _row(session_maker, RUN_A)
        assert (row.world, row.actors, row.ended_at, row.reason) == (settings.world_id, [player], None, None)
        assert row.deepest_floor == 0
        assert row.record == {}

    async def test_a_new_run_for_an_overlapping_body_abandons_the_old_one(
        self,
        session: AsyncSession,
        session_maker: async_sessionmaker[AsyncSession],
        actor_factory: Callable[[], str],
        records: list[logging.LogRecord],
    ) -> None:
        player, other = actor_factory(), actor_factory()
        await run_service.bind_run(session, settings.world_id, RUN_A, [player])

        outcome = await run_service.bind_run(session, settings.world_id, RUN_B, [other, player])

        assert outcome.abandoned == (RUN_A,)
        old = await _row(session_maker, RUN_A)
        assert old.ended_at is None
        assert old.reason is None
        assert (await _row(session_maker, RUN_B)).ended_at is None
        [abandoned] = _named(records, "link_run_abandoned")
        assert (logged_text(abandoned, "run"), logged_text(abandoned, "by_run")) == (RUN_A, RUN_B)

    async def test_three_hellos_union_the_bodies_and_then_abandon(
        self, session: AsyncSession, session_maker: async_sessionmaker[AsyncSession], actor_factory: Callable[[], str]
    ) -> None:
        """R8: a run first bound by a hello naming no bodies still learns them, and so can still be abandoned."""
        player = actor_factory()

        bare = await run_service.bind_run(session, settings.world_id, RUN_A, [])
        joined = await run_service.bind_run(session, settings.world_id, RUN_A, [player])
        assert (await _row(session_maker, RUN_A)).actors == [player]
        replaced = await run_service.bind_run(session, settings.world_id, RUN_B, [player])

        assert (bare.created, bare.abandoned) == (True, ())
        assert (joined.created, joined.joined) == (False, 1)
        assert replaced.abandoned == (RUN_A,)
        old = await _row(session_maker, RUN_A)
        assert (old.ended_at, old.reason) == (None, None)

    async def test_a_new_run_naming_no_bodies_abandons_nothing(
        self, session: AsyncSession, session_maker: async_sessionmaker[AsyncSession], actor_factory: Callable[[], str]
    ) -> None:
        await run_service.bind_run(session, settings.world_id, RUN_A, [actor_factory()])

        outcome = await run_service.bind_run(session, settings.world_id, RUN_B, [])

        assert (outcome.created, outcome.abandoned) == (True, ())
        assert (await _row(session_maker, RUN_A)).ended_at is None

    async def test_disjoint_bodies_leave_a_concurrent_run_open(
        self, session: AsyncSession, session_maker: async_sessionmaker[AsyncSession], actor_factory: Callable[[], str]
    ) -> None:
        await run_service.bind_run(session, settings.world_id, RUN_A, [actor_factory()])

        outcome = await run_service.bind_run(session, settings.world_id, RUN_B, [actor_factory()])

        assert outcome.abandoned == ()
        assert (await _row(session_maker, RUN_A)).ended_at is None

    async def test_a_hello_naming_a_closed_run_changes_nothing(
        self, session: AsyncSession, session_maker: async_sessionmaker[AsyncSession], actor_factory: Callable[[], str]
    ) -> None:
        player, other = actor_factory(), actor_factory()
        await seed_run(session, RUN_A, [player], ended_at=T0, reason=RunReason.DEATH)
        await seed_run(session, RUN_C, [other])

        outcome = await run_service.bind_run(session, settings.world_id, RUN_A, [player, other])

        assert (outcome.created, outcome.closed, outcome.joined, outcome.abandoned) == (False, True, 0, ())
        closed = await _row(session_maker, RUN_A)
        assert (closed.actors, closed.reason, closed.ended_at) == ([player], RunReason.DEATH, T0)
        assert (await _row(session_maker, RUN_C)).ended_at is None

    async def test_the_union_is_capped(
        self, session: AsyncSession, session_maker: async_sessionmaker[AsyncSession]
    ) -> None:
        for batch in range(6):
            bodies = [f"player:{batch}{index}" for index in range(8)]
            await run_service.bind_run(session, settings.world_id, RUN_A, bodies)

        actors = (await _row(session_maker, RUN_A)).actors
        assert len(actors) == run_record.MAX_RUN_ACTORS
        assert actors == sorted(actors)

    async def test_every_bind_is_logged_with_counts_rather_than_ids(
        self, session: AsyncSession, actor_factory: Callable[[], str], records: list[logging.LogRecord]
    ) -> None:
        player = actor_factory()
        await run_service.bind_run(session, settings.world_id, RUN_A, [player])

        [bound] = _named(records, "link_run_bound")
        assert logged_text(bound, "world") == settings.world_id
        assert logged_text(bound, "run") == RUN_A
        assert (bound.__dict__["run_created"], bound.__dict__["closed"]) == (True, False)
        assert logged_number(bound, "actors_joined") == 0
        assert logged_number(bound, "actor_count") == 1
        assert logged_number(bound, "abandoned") == 0
        assert player not in json.dumps({key: str(value) for key, value in bound.__dict__.items()})


class TestCloseRun:
    async def test_a_run_ended_closes_the_run_with_the_frames_facts(
        self, session: AsyncSession, session_maker: async_sessionmaker[AsyncSession], actor_factory: Callable[[], str]
    ) -> None:
        player, other = actor_factory(), actor_factory()
        await run_service.bind_run(session, settings.world_id, RUN_A, [player])

        outcome = await run_service.close_run(
            session, settings.world_id, run_ended_payload(RUN_A, deepest_floor=4, actors=[other, player, other])
        )

        assert (outcome.closed, outcome.inserted, outcome.prior_reason) == (True, False, None)
        row = await _row(session_maker, RUN_A)
        assert row.ended_at is not None
        assert (row.reason, row.deepest_floor, row.actors) == (RunReason.DEATH, 4, sorted([player, other]))

    async def test_a_second_run_ended_changes_nothing(
        self,
        session: AsyncSession,
        session_maker: async_sessionmaker[AsyncSession],
        actor_factory: Callable[[], str],
        records: list[logging.LogRecord],
    ) -> None:
        player = actor_factory()
        await run_service.bind_run(session, settings.world_id, RUN_A, [player])
        await run_service.close_run(session, settings.world_id, run_ended_payload(RUN_A, actors=[player]))
        closed = await _row(session_maker, RUN_A)

        again = await run_service.close_run(
            session, settings.world_id, run_ended_payload(RUN_A, reason="returned", deepest_floor=9)
        )

        assert (again.closed, again.prior_reason) == (False, RunReason.DEATH)
        after = await _row(session_maker, RUN_A)
        assert (after.ended_at, after.reason, after.deepest_floor, after.actors) == (
            closed.ended_at,
            RunReason.DEATH,
            closed.deepest_floor,
            [player],
        )
        assert len(_named(records, "link_run_ended")) == 1
        [ignored] = _named(records, "link_run_ended_ignored")
        assert (logged_text(ignored, "reason"), logged_text(ignored, "prior_reason")) == ("returned", "death")

    async def test_two_racing_closers_close_once(
        self, session: AsyncSession, session_maker: async_sessionmaker[AsyncSession], actor_factory: Callable[[], str]
    ) -> None:
        await run_service.bind_run(session, settings.world_id, RUN_A, [actor_factory()])

        async def close(reason: RunEndReason) -> bool:
            async with session_maker() as own:
                outcome = await run_service.close_run(own, settings.world_id, run_ended_payload(RUN_A, reason=reason))
                return outcome.closed

        assert sorted(await asyncio.gather(close("death"), close("returned"))) == [False, True]

    async def test_a_run_ended_for_an_unknown_run_inserts_it_closed(
        self, session: AsyncSession, session_maker: async_sessionmaker[AsyncSession], actor_factory: Callable[[], str]
    ) -> None:
        player = actor_factory()

        outcome = await run_service.close_run(
            session, settings.world_id, run_ended_payload(RUN_A, reason="returned", actors=[player])
        )
        late_hello = await run_service.bind_run(session, settings.world_id, RUN_A, [player])

        assert (outcome.closed, outcome.inserted) == (True, True)
        assert (late_hello.created, late_hello.closed) == (False, True)
        row = await _row(session_maker, RUN_A)
        assert row.ended_at is not None
        assert (row.reason, row.actors) == (RunReason.RETURNED, [player])

    async def test_a_late_run_ended_closes_a_provisional_abandonment_candidate(
        self,
        session: AsyncSession,
        session_maker: async_sessionmaker[AsyncSession],
        actor_factory: Callable[[], str],
        records: list[logging.LogRecord],
    ) -> None:
        player = actor_factory()
        await run_service.bind_run(session, settings.world_id, RUN_A, [player])
        await run_service.bind_run(session, settings.world_id, RUN_B, [player])

        outcome = await run_service.close_run(session, settings.world_id, run_ended_payload(RUN_A, actors=[player]))

        assert (outcome.closed, outcome.prior_reason) == (True, None)
        assert (await _row(session_maker, RUN_A)).reason is RunReason.DEATH
        assert _named(records, "link_run_ended_ignored") == []
        assert len(_named(records, "link_run_ended")) == 1
        transitions = (
            await session.execute(
                select(RunTransition)
                .where(RunTransition.run_id == RUN_A)
                .order_by(RunTransition.occurred_at, RunTransition.new_reason)
            )
        ).scalars()
        assert [(row.prior_reason, row.new_reason, row.actor_match_basis) for row in transitions] == [
            (None, "abandoned", "actor_intersection"),
            (None, "death", None),
        ]

    async def test_a_trusted_close_does_not_reopen_an_abandoned_row(
        self,
        session: AsyncSession,
        session_maker: async_sessionmaker[AsyncSession],
        records: list[logging.LogRecord],
    ) -> None:
        await seed_run(session, RUN_A, ended_at=T0, reason=RunReason.ABANDONED)

        outcome = await run_service.close_run(session, settings.world_id, run_ended_payload(RUN_A))

        assert (outcome.closed, outcome.prior_reason) == (False, RunReason.ABANDONED)
        row = await _row(session_maker, RUN_A)
        assert (row.ended_at, row.reason) == (T0, RunReason.ABANDONED)
        [ignored] = _named(records, "link_run_ended_ignored")
        assert logged_text(ignored, "prior_reason") == "abandoned"

    async def test_the_closing_is_logged(self, session: AsyncSession, records: list[logging.LogRecord]) -> None:
        await run_service.close_run(session, settings.world_id, run_ended_payload(RUN_A, deepest_floor=6))

        [ended] = _named(records, "link_run_ended")
        assert (logged_text(ended, "run"), logged_text(ended, "reason")) == (RUN_A, "death")
        assert logged_number(ended, "deepest_floor") == 6
        assert ended.__dict__["inserted_closed"] is True


class TestRouting:
    async def test_a_matching_body_beats_a_newer_run(
        self, session: AsyncSession, session_maker: async_sessionmaker[AsyncSession], actor_factory: Callable[[], str]
    ) -> None:
        player, other = actor_factory(), actor_factory()
        await seed_run(session, RUN_A, [player], started_at=T0)
        await seed_run(session, RUN_B, [other], started_at=T0 + timedelta(hours=1))

        await run_service.fold_events(settings.world_id, [_strike(player)])

        floors = (await _record(session_maker, RUN_A))["floors"]
        assert list(floors) == ["1"]
        assert (floors["1"]["verbs"], floors["1"]["breaks"], floors["1"]["killed"]) == ({"strike": 1}, {}, {})
        assert (await _row(session_maker, RUN_B)).record == {}

    async def test_no_match_falls_back_to_the_newest_open_run(
        self, session: AsyncSession, session_maker: async_sessionmaker[AsyncSession], actor_factory: Callable[[], str]
    ) -> None:
        await seed_run(session, RUN_A, [actor_factory()], started_at=T0)
        await seed_run(session, RUN_B, [actor_factory()], started_at=T0 + timedelta(hours=1))
        await seed_run(session, RUN_C, [], started_at=T0 + timedelta(hours=2), ended_at=T0, reason=RunReason.DEATH)

        await run_service.fold_events(settings.world_id, [_strike(actor_factory())])

        assert (await _row(session_maker, RUN_B)).record != {}
        assert (await _row(session_maker, RUN_A)).record == {}
        assert (await _row(session_maker, RUN_C)).record == {}

    async def test_a_tie_on_start_goes_to_the_smaller_id_whatever_the_insert_order(
        self, session: AsyncSession, session_maker: async_sessionmaker[AsyncSession], actor_factory: Callable[[], str]
    ) -> None:
        """R10: routing, and so the rendered record, never depends on row order."""
        renders: list[str] = []
        for world, order in (("world:forward", ("a", "b")), ("world:backward", ("b", "a"))):
            for suffix in order:
                await seed_run(session, f"run:{suffix}:{world}", [actor_factory()], world=world, started_at=T0)

            await run_service.fold_events(world, [_strike(actor_factory()), _strike(actor_factory(), floor=2)])

            smaller = await _row(session_maker, f"run:a:{world}")
            assert (await _row(session_maker, f"run:b:{world}")).record == {}
            renders.append(render_record(smaller.record, deepest_floor=smaller.deepest_floor))

        assert renders[0] == renders[1]
        assert "strike: 2" in renders[0]

    async def test_with_no_open_run_a_fold_is_skipped(self, records: list[logging.LogRecord]) -> None:
        await run_service.fold_events(settings.world_id, [_strike("player:nobody")])

        [skipped] = _named(records, "run_fold_skipped")
        assert logged_text(skipped, "why") == "no_open_run"
        assert logged_number(skipped, "facts") == 1

    async def test_a_run_closed_between_routing_and_locking_is_skipped(
        self,
        session: AsyncSession,
        session_maker: async_sessionmaker[AsyncSession],
        actor_factory: Callable[[], str],
        records: list[logging.LogRecord],
        monkeypatch: pytest.MonkeyPatch,
    ) -> None:
        player = actor_factory()
        await seed_run(session, RUN_A, [player])
        real_route = run_service._route

        async def route_then_close(own: AsyncSession, world: str, bodies: set[str]) -> str | None:
            target = await real_route(own, world, bodies)
            assert target is not None
            async with session_maker() as other:
                await run_service.close_run(other, world, run_ended_payload(target))
            return target

        monkeypatch.setattr(run_service, "_route", route_then_close)

        await run_service.fold_events(settings.world_id, [_strike(player)])

        [skipped] = _named(records, "run_fold_skipped")
        assert logged_text(skipped, "why") == "run_closed"
        assert (await _row(session_maker, RUN_A)).record == {}

    async def test_an_empty_fold_opens_no_session(self, monkeypatch: pytest.MonkeyPatch) -> None:
        def refuse() -> None:
            msg = "no facts, no session"
            raise AssertionError(msg)

        monkeypatch.setattr(db_session, "async_session_maker", refuse)

        await run_service.fold_events(settings.world_id, [make_event(actor="enemy:husk:1")])


class TestFacts:
    async def test_a_persona_death_is_named_with_its_killers_label(
        self, session: AsyncSession, session_maker: async_sessionmaker[AsyncSession]
    ) -> None:
        document = await generate_floor(session, settings.world_id, FLOOR, seed_for_world(settings.world_id))
        persona = document.personas[0]
        await seed_run(session, RUN_A, [KILLER])

        await run_service.fold_death(settings.world_id, death(f"npc:{persona.id}"))

        killed = (await _record(session_maker, RUN_A))["floors"][str(FLOOR)]["killed"]
        assert killed == {persona.id: {"name": persona.name, "killers": ["player"]}}

    async def test_a_bravest_talked_down_and_then_killed_keeps_both_paths(
        self, session: AsyncSession, session_maker: async_sessionmaker[AsyncSession], actor_factory: Callable[[], str]
    ) -> None:
        player = actor_factory()
        await floor_with_bravest(session, settings.world_id)
        await seed_run(session, RUN_A, [player])
        talked_down = make_event(
            actor=player,
            verb=Verb.PERSUADE,
            target=BRAVEST_ACTOR,
            ctx=make_ctx(floor=BRAVEST_FLOOR, social_break=SocialBreakState.YIELD),
        )

        await run_service.fold_events(settings.world_id, [talked_down])
        await run_service.fold_death(
            settings.world_id, DeathPayload(actor=BRAVEST_ACTOR, floor=BRAVEST_FLOOR, killer=player, t_ms=1)
        )

        assert (await _record(session_maker, RUN_A))["bravest"] == {
            BRAVEST_EVENT_ID: {"floor": BRAVEST_FLOOR, "name": "Hesk", "paths": ["death", "yield"]}
        }
        assert (await _row(session_maker, RUN_A)).deepest_floor == BRAVEST_FLOOR

    async def test_a_player_death_folds_nothing(
        self, session: AsyncSession, session_maker: async_sessionmaker[AsyncSession], actor_factory: Callable[[], str]
    ) -> None:
        player = actor_factory()
        await seed_run(session, RUN_A, [player])

        await run_service.fold_death(settings.world_id, death(player))

        assert (await _row(session_maker, RUN_A)).record == {}

    async def test_a_rite_is_folded_with_its_name_and_motif_and_no_build(
        self,
        session: AsyncSession,
        session_maker: async_sessionmaker[AsyncSession],
        actor_factory: Callable[[], str],
        rite_granter: RiteGranter,
    ) -> None:
        player = actor_factory()
        await seed_run(session, RUN_A, [player])

        skill_id = await rite_granter(player, name="Answering Step")

        record = await _record(session_maker, RUN_A)
        assert record["rites"] == {skill_id: {"name": "Answering Step", "motif": "dodge_then_strike"}}
        assert "skill_json" not in json.dumps(record)
        assert "effects" not in json.dumps(record)

    async def test_a_rite_granted_after_the_run_closed_is_not_folded(
        self,
        session: AsyncSession,
        session_maker: async_sessionmaker[AsyncSession],
        actor_factory: Callable[[], str],
        rite_granter: RiteGranter,
    ) -> None:
        player = actor_factory()
        await seed_run(session, RUN_A, [player], ended_at=T0, reason=RunReason.DEATH)

        await rite_granter(player)

        assert (await _row(session_maker, RUN_A)).record == {}

    async def test_a_rite_granted_to_anybody_but_a_player_is_not_folded(
        self, session: AsyncSession, session_maker: async_sessionmaker[AsyncSession], rite_granter: RiteGranter
    ) -> None:
        await seed_run(session, RUN_A, [KILLER])

        await rite_granter("npc:persona:2:0")

        assert (await _row(session_maker, RUN_A)).record == {}

    async def test_folds_in_either_order_store_the_same_record(
        self, session: AsyncSession, session_maker: async_sessionmaker[AsyncSession], actor_factory: Callable[[], str]
    ) -> None:
        player = actor_factory()
        events = [
            _strike(player),
            make_event(actor=player, verb=Verb.SOOTHE, ctx=make_ctx(floor=2, social_break=SocialBreakState.FOLLOW)),
        ]
        the_death = DeathPayload(actor="npc:persona:2:0", floor=2, killer=player, t_ms=1)
        folds: Sequence[Callable[[str], Awaitable[None]]] = (
            lambda world: run_service.fold_events(world, events[:1]),
            lambda world: run_service.fold_events(world, events[1:]),
            lambda world: run_service.fold_death(world, the_death),
        )

        stored: list[RunRecord] = []
        for world, order in (("world:one", folds), ("world:two", tuple(reversed(folds)))):
            await seed_run(session, f"run:{world}", [player], world=world)
            for fold in order:
                await fold(world)
            stored.append(run_record.load((await _row(session_maker, f"run:{world}")).record))

        assert stored[0] == stored[1]
        assert stored[0]["floors"]["2"]["killed"] == {"persona:2:0": {"name": None, "killers": ["player"]}}


class TestTheFoldNeverTouchesTheHost:
    """R9: a fold runs in a session of its own, so the host's pending work is neither lost nor joined."""

    @staticmethod
    async def _claims(session_maker: async_sessionmaker[AsyncSession], event_id: str) -> int:
        async with session_maker() as fresh:
            result = await fresh.execute(
                select(func.count()).select_from(IngestedEvent).where(col(IngestedEvent.event_id) == event_id)
            )
            return int(result.scalar_one())

    async def test_a_failing_fold_leaves_the_hosts_pending_claim_intact(
        self,
        session: AsyncSession,
        session_maker: async_sessionmaker[AsyncSession],
        actor_factory: Callable[[], str],
        records: list[logging.LogRecord],
        monkeypatch: pytest.MonkeyPatch,
    ) -> None:
        player = actor_factory()
        await seed_run(session, RUN_A, [player])
        claim = IngestedEvent(event_id=f"event:{uuid4()}")
        session.add(claim)
        await _flush(session)

        def explode(_record: RunRecord, _fact: Fact) -> None:
            msg = "the fold fell over"
            raise RuntimeError(msg)

        monkeypatch.setattr(run_record, "apply", explode)

        await run_service.fold_events(settings.world_id, [_strike(player)])

        [failed] = _named(records, "run_fold_failed")
        assert logged_text(failed, "run") == RUN_A
        assert logged_number(failed, "facts") == 1
        # Readable without a refresh: an expired instance would have to lazy-load, and fail.
        assert claim.event_id.startswith("event:")
        await session.commit()
        assert await self._claims(session_maker, claim.event_id) == 1
        assert (await _row(session_maker, RUN_A)).record == {}

    async def test_a_fold_commits_on_its_own_and_survives_a_host_rollback(
        self, session: AsyncSession, session_maker: async_sessionmaker[AsyncSession], actor_factory: Callable[[], str]
    ) -> None:
        player = actor_factory()
        await seed_run(session, RUN_A, [player])
        claim = IngestedEvent(event_id=f"event:{uuid4()}")
        session.add(claim)
        await _flush(session)

        await run_service.fold_events(settings.world_id, [_strike(player)])

        folded = (await _row(session_maker, RUN_A)).record
        assert folded != {}
        await session.rollback()
        assert (await _row(session_maker, RUN_A)).record == folded
        assert await self._claims(session_maker, claim.event_id) == 0


class TestOpenRunForActor:
    """The run a frame that names none belongs to (#283).

    RFC 0010 D-RUN (proposed; ARCHITECTURE.md entry pending #538).

    Found by world and actor through ``_route``, with one refusal: a newer open
    run that names no bodies makes the answer ambiguous (R4), because ``_route``
    alone would hand back a stale run the new descent has already left.
    """

    async def test_the_actors_open_run_is_found(self, session: AsyncSession, actor_factory: Callable[[], str]) -> None:
        player = actor_factory()
        await seed_run(session, RUN_A, [player], started_at=T0)

        assert await run_service.open_run_for_actor(session, settings.world_id, player) == RUN_A

    async def test_a_newer_run_naming_the_body_beats_a_stale_one(
        self, session: AsyncSession, actor_factory: Callable[[], str]
    ) -> None:
        player = actor_factory()
        await seed_run(session, RUN_A, [player], started_at=T0)
        await seed_run(session, RUN_B, [player], started_at=T0 + timedelta(hours=1))

        assert await run_service.open_run_for_actor(session, settings.world_id, player) == RUN_B

    async def test_an_older_run_holding_the_body_beats_a_newer_run_holding_others(
        self, session: AsyncSession, actor_factory: Callable[[], str]
    ) -> None:
        player, other = actor_factory(), actor_factory()
        await seed_run(session, RUN_A, [player], started_at=T0)
        await seed_run(session, RUN_B, [other], started_at=T0 + timedelta(hours=1))

        assert await run_service.open_run_for_actor(session, settings.world_id, player) == RUN_A

    async def test_a_newer_run_naming_no_bodies_makes_the_actors_run_ambiguous(
        self, session: AsyncSession, actor_factory: Callable[[], str]
    ) -> None:
        """R4: the stale run holds the body, but the newer descent may be the actor's, so name neither."""
        player = actor_factory()
        await seed_run(session, RUN_A, [player], started_at=T0)
        await seed_run(session, RUN_B, [], started_at=T0 + timedelta(hours=1))

        assert await run_service.open_run_for_actor(session, settings.world_id, player) is None

    async def test_an_older_run_naming_no_bodies_is_ignored(
        self, session: AsyncSession, actor_factory: Callable[[], str]
    ) -> None:
        player = actor_factory()
        await seed_run(session, RUN_A, [], started_at=T0)
        await seed_run(session, RUN_B, [player], started_at=T0 + timedelta(hours=1))

        assert await run_service.open_run_for_actor(session, settings.world_id, player) == RUN_B

    async def test_a_body_in_no_run_takes_the_newest_open_run(
        self, session: AsyncSession, actor_factory: Callable[[], str]
    ) -> None:
        """R5: an actor id that changed across a reconnect lands where ``_route`` lands any fold."""
        await seed_run(session, RUN_A, [actor_factory()], started_at=T0)
        await seed_run(session, RUN_B, [actor_factory()], started_at=T0 + timedelta(hours=1))

        assert await run_service.open_run_for_actor(session, settings.world_id, actor_factory()) == RUN_B

    async def test_a_closed_run_is_never_found(self, session: AsyncSession, actor_factory: Callable[[], str]) -> None:
        player = actor_factory()
        await seed_run(session, RUN_A, [player], started_at=T0, ended_at=T0, reason=RunReason.DEATH)

        assert await run_service.open_run_for_actor(session, settings.world_id, player) is None

    async def test_a_closed_bodyless_run_does_not_make_an_older_open_one_ambiguous(
        self, session: AsyncSession, actor_factory: Callable[[], str]
    ) -> None:
        player = actor_factory()
        await seed_run(session, RUN_A, [player], started_at=T0)
        await seed_run(session, RUN_B, [], started_at=T0 + timedelta(hours=1), ended_at=T0, reason=RunReason.DEATH)

        assert await run_service.open_run_for_actor(session, settings.world_id, player) == RUN_A

    async def test_another_worlds_run_is_never_found(
        self, session: AsyncSession, actor_factory: Callable[[], str]
    ) -> None:
        player = actor_factory()
        await seed_run(session, RUN_A, [player], world="world:other", started_at=T0)

        assert await run_service.open_run_for_actor(session, settings.world_id, player) is None

    async def test_with_no_open_run_it_is_none(self, session: AsyncSession, actor_factory: Callable[[], str]) -> None:
        assert await run_service.open_run_for_actor(session, settings.world_id, actor_factory()) is None

    async def test_a_run_closed_between_the_two_reads_is_none(
        self, session: AsyncSession, actor_factory: Callable[[], str], monkeypatch: pytest.MonkeyPatch
    ) -> None:
        """``_route`` named RUN_B, but by the walk it is no longer open: say nothing rather than name a ghost."""
        player = actor_factory()
        await seed_run(session, RUN_A, [player], started_at=T0)

        async def routed_to_a_run_that_has_since_closed(_own: AsyncSession, _world: str, _bodies: set[str]) -> str:
            return RUN_B

        monkeypatch.setattr(run_service, "_route", routed_to_a_run_that_has_since_closed)

        assert await run_service.open_run_for_actor(session, settings.world_id, player) is None


async def test_get_run_reads_one_row(session: AsyncSession, actor_factory: Callable[[], str]) -> None:
    player = actor_factory()
    await seed_run(session, RUN_A, [player])

    row = await run_service.get_run(session, settings.world_id, RUN_A)

    assert row is not None
    assert row.actors == [player]
    assert await run_service.get_run(session, settings.world_id, RUN_B) is None
