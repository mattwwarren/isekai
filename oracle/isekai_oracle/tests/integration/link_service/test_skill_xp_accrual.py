"""Skill XP fills from new patterns, after the crossing bank's commit (RFC 0017 A2, proposal D-SKILLXP).

A banked crossing earns ``skill_xp_earned(floor)`` for a player's body in its
open run only when its motif is new to the body in that run or its score is
strictly greater than the best the body banked for it; a repeat earns nothing.
A crossing that does not bank earns nothing. The accrual runs only after the
bank has committed, best-effort in a SAVEPOINT and a commit of its own, so no
failure of it costs the bank row, and skill XP never exceeds the bank.

Integration rather than unit because every step is a write:
``tests/unit/conftest`` refuses a database session. A scripted row
``(floor, motif_id, score)`` becomes one crossing and one credited event, and
goes through ``link_service._bank_crossings`` as ``test_dominant_skip.py`` does.
"""

from __future__ import annotations

import itertools
import logging
from collections.abc import Callable, Sequence
from datetime import UTC, datetime, timedelta

import pytest
from sqlalchemy.ext.asyncio import AsyncEngine, AsyncSession, async_sessionmaker

from isekai_oracle.balance.check import DOMINANT
from isekai_oracle.contract.event import Event
from isekai_oracle.core.config import settings
from isekai_oracle.domain import skill_xp_track
from isekai_oracle.domain.skill_xp import MAX_INPUT, skill_xp_earned, skill_xp_required
from isekai_oracle.models.invention_job import InventionJob, JobStatus
from isekai_oracle.models.run import Run
from isekai_oracle.motifs.tracker import MotifCrossing
from isekai_oracle.services import crossing_bank_service, link_service, run_service, skill_xp_service
from isekai_oracle.services.crossing_bank_service import FlooredCrossing
from isekai_oracle.tests.helpers.events import make_ctx, make_event
from isekai_oracle.tests.helpers.invention import make_crossing
from isekai_oracle.tests.helpers.logs import capture_logs, logged_list, logged_named, logged_number, logged_text
from isekai_oracle.tests.integration.link_service.conftest import CROWD, _crossing_run
from isekai_oracle.tests.integration.support.crossing_bank import bank_rows
from isekai_oracle.tests.integration.support.runs import run_ended_payload, seed_run, stored_skill_xp
from isekai_oracle.tests.integration.support.skills import GrantSkillFactory
from isekai_oracle.tests.integration.support.statements import _capture_statements

pytestmark = pytest.mark.usefixtures("no_floor_generation")

RUN = "run:skill-xp"
OTHER_RUN = "run:skill-xp-other"
BOSS = "enemy:boss"
STREAK = "dodge_then_strike"
BURST = "dodge_burst"
PARRY = "parry_then_strike"
SERVICE_LOGGER = logging.getLogger(skill_xp_service.__name__)

Row = tuple[int, str, float]
"""One scripted crossing: the floor it completed on, its motif and its score."""

_EVENT_IDS = itertools.count()


async def _bank(session: AsyncSession, *batches: tuple[str, Sequence[Row]]) -> link_service._BankOutcome:
    """Push one batch of every actor's scripted rows through the real bank path, in order."""
    crossings: list[MotifCrossing] = []
    events: list[Event] = []
    for actor, rows in batches:
        for floor, motif_id, score in rows:
            event_id = f"e-xp-{next(_EVENT_IDS)}"
            crossings.append(make_crossing(actor=actor, motif_id=motif_id, score=score, event_ids=(event_id,)))
            events.append(make_event(id=event_id, actor=actor, ctx=make_ctx(floor=floor)))
    return await link_service._bank_crossings(session, crossings, events)


async def _state(
    session_maker: async_sessionmaker[AsyncSession], run_id: str, actor: str
) -> skill_xp_track.SkillXpState:
    state = skill_xp_track.load_for(await stored_skill_xp(session_maker, run_id), actor)
    assert state is not None
    return state


async def _earned(session_maker: async_sessionmaker[AsyncSession], run_id: str, actor: str) -> int:
    return (await _state(session_maker, run_id, actor))["earned"]


async def _assert_never_exceeds_the_bank(
    session: AsyncSession, session_maker: async_sessionmaker[AsyncSession], run_id: str, actor: str
) -> None:
    """The invariant: a body's skill XP is never more than its banked rows could have earned."""
    earned = await _earned(session_maker, run_id, actor)
    assert earned <= sum(skill_xp_earned(row.floor) for row in await bank_rows(session, actor))


class TestWhatEarns:
    async def test_a_repeat_at_an_equal_or_lower_score_in_one_batch_earns_nothing(
        self, session: AsyncSession, session_maker: async_sessionmaker[AsyncSession], actor: str
    ) -> None:
        await seed_run(session, RUN, [actor])

        outcome = await _bank(session, (actor, [(1, STREAK, 2.0), (1, STREAK, 2.0), (1, STREAK, 1.0)]))

        assert outcome.banked == 3
        state = await _state(session_maker, RUN, actor)
        assert state == {"earned": 1, "ordinal": 1, "banked": {STREAK: 2.0}}
        await _assert_never_exceeds_the_bank(session, session_maker, RUN, actor)

    async def test_a_repeat_at_an_equal_or_lower_score_in_a_later_batch_earns_nothing(
        self,
        session: AsyncSession,
        session_maker: async_sessionmaker[AsyncSession],
        engine: AsyncEngine,
        actor: str,
    ) -> None:
        await seed_run(session, RUN, [actor])
        await _bank(session, (actor, [(1, STREAK, 2.0)]))
        link_service.take_actor_growth()

        with _capture_statements(engine) as log:
            await _bank(session, (actor, [(2, STREAK, 2.0)]))
            await _bank(session, (actor, [(3, STREAK, 0.5)]))

        assert log.matching("UPDATE run ") == [], "a batch that gained nothing writes nothing"
        assert await _earned(session_maker, RUN, actor) == 1
        assert len(await bank_rows(session, actor)) == 3
        assert link_service.actor_growth_due() == []

    async def test_a_stronger_crossing_earns_and_raises_the_best(
        self, session: AsyncSession, session_maker: async_sessionmaker[AsyncSession], actor: str
    ) -> None:
        await seed_run(session, RUN, [actor])
        await _bank(session, (actor, [(1, STREAK, 1.0)]))

        await _bank(session, (actor, [(2, STREAK, 1.5)]))

        state = await _state(session_maker, RUN, actor)
        assert state["earned"] == 2
        assert state["banked"] == {STREAK: 1.5}
        await _assert_never_exceeds_the_bank(session, session_maker, RUN, actor)

    @pytest.mark.parametrize(("floor", "earned"), [(1, 1), (16, 2)])
    async def test_a_first_crossing_earns_the_floors_xp(
        self,
        session: AsyncSession,
        session_maker: async_sessionmaker[AsyncSession],
        actor: str,
        floor: int,
        earned: int,
    ) -> None:
        await seed_run(session, RUN, [actor])

        await _bank(session, (actor, [(floor, STREAK, 1.0)]))

        assert await _earned(session_maker, RUN, actor) == earned == skill_xp_earned(floor)

    async def test_two_new_motifs_in_one_batch_each_earn(
        self, session: AsyncSession, session_maker: async_sessionmaker[AsyncSession], actor: str
    ) -> None:
        await seed_run(session, RUN, [actor])

        await _bank(session, (actor, [(1, STREAK, 1.0), (1, BURST, 1.0)]))

        assert await _earned(session_maker, RUN, actor) == 2

    async def test_moving_xp_marks_the_body_owed_a_growth_frame_and_a_repeat_does_not(
        self, session: AsyncSession, actor: str
    ) -> None:
        await seed_run(session, RUN, [actor])

        await _bank(session, (actor, [(1, STREAK, 1.0)]))
        assert link_service.take_actor_growth() == [actor]

        await _bank(session, (actor, [(1, STREAK, 1.0)]))
        assert link_service.actor_growth_due() == []

    async def test_the_accrued_line_is_logged_after_the_commit_with_a_pseudonym(
        self, session: AsyncSession, actor: str
    ) -> None:
        await seed_run(session, RUN, [actor])

        with capture_logs(SERVICE_LOGGER, logging.INFO) as records:
            await _bank(session, (actor, [(1, STREAK, 1.0)]))

        [line] = logged_named(records, skill_xp_service.SKILL_XP_ACCRUED)
        assert logged_text(line, "run") == RUN
        assert logged_number(line, "gained") == 1
        assert logged_number(line, "earned") == 1
        assert logged_number(line, "ordinal") == 1
        assert logged_number(line, "required") >= 1
        assert actor not in str(line.__dict__.values())


class TestWhatDoesNotEarn:
    @pytest.mark.parametrize("floor", [5, 10])
    async def test_a_crossing_on_a_test_floor_banks_and_earns_nothing(
        self, session: AsyncSession, session_maker: async_sessionmaker[AsyncSession], actor: str, floor: int
    ) -> None:
        await seed_run(session, RUN, [actor])

        outcome = await _bank(session, (actor, [(floor, STREAK, 1.0)]))

        assert outcome.banked == 0
        assert await stored_skill_xp(session_maker, RUN) == {}

    async def test_a_held_motif_earns_nothing(
        self,
        session: AsyncSession,
        session_maker: async_sessionmaker[AsyncSession],
        actor: str,
        grant_skill: GrantSkillFactory,
    ) -> None:
        await seed_run(session, RUN, [actor])
        await grant_skill(actor, motif_id=STREAK)

        await _bank(session, (actor, [(1, STREAK, 1.0)]))

        assert await stored_skill_xp(session_maker, RUN) == {}

    async def test_a_dominant_suppressed_motif_still_banks_and_earns(
        self,
        session: AsyncSession,
        session_maker: async_sessionmaker[AsyncSession],
        actor: str,
        monkeypatch: pytest.MonkeyPatch,
    ) -> None:
        monkeypatch.setattr(settings, "oracle_dominant_skip_after", 3)
        monkeypatch.setattr(settings, "oracle_dominant_skip_cooldown_s", 21600.0)
        monkeypatch.setattr(settings, "balance_gate", "enforce")
        now = datetime.now(UTC)
        for age_s in (120, 90, 60):
            session.add(
                InventionJob(
                    actor="player:seed",
                    motif_id=STREAK,
                    status=JobStatus.REJECTED,
                    balance_code=DOMINANT,
                    created_at=now - timedelta(seconds=age_s),
                )
            )
        await session.commit()
        await seed_run(session, RUN, [actor])

        outcome = await _bank(session, (actor, [(1, STREAK, 1.0), (1, BURST, 1.0)]))

        # RFC 0017 A4 (#931): bank-time dominant suppression is gone. The suppressed crossing
        # banks like any other, so its XP accrues too; the offer, not the bank, applies the cooldown.
        assert (outcome.skipped, outcome.banked) == (0, 2)
        assert (await _state(session_maker, RUN, actor))["banked"] == {BURST: 1.0, STREAK: 1.0}

    async def test_a_refused_actor_banks_and_earns_nothing(
        self, session: AsyncSession, session_maker: async_sessionmaker[AsyncSession]
    ) -> None:
        await seed_run(session, RUN, ["npc:x"])

        outcome = await _bank(session, ("npc:x", [(1, STREAK, 1.0)]))

        assert outcome.banked == 0
        assert await stored_skill_xp(session_maker, RUN) == {}

    async def test_the_boss_banks_but_earns_nothing_and_logs_nothing(
        self, session: AsyncSession, session_maker: async_sessionmaker[AsyncSession]
    ) -> None:
        await seed_run(session, RUN, [BOSS])

        with capture_logs(SERVICE_LOGGER, logging.INFO) as records:
            outcome = await _bank(session, (BOSS, [(1, STREAK, 1.0)]))

        assert outcome.banked == 1
        assert [row.motif_id for row in await bank_rows(session, BOSS)] == [STREAK]
        assert await stored_skill_xp(session_maker, RUN) == {}
        assert records == []
        assert link_service.actor_growth_due() == []

    async def test_no_open_run_banks_the_row_earns_nothing_and_logs_once_per_actor(
        self, session: AsyncSession, actor_factory: Callable[[], str]
    ) -> None:
        first, second = actor_factory(), actor_factory()

        with capture_logs(SERVICE_LOGGER, logging.INFO) as records:
            outcome = await _bank(session, (first, [(1, STREAK, 1.0), (1, BURST, 1.0)]), (second, [(1, STREAK, 1.0)]))

        assert outcome.banked == 3
        lines = logged_named(records, skill_xp_service.SKILL_XP_SKIPPED_NO_OPEN_RUN)
        assert sorted(logged_number(line, "crossings") for line in lines) == [1, 2]
        assert logged_named(records, skill_xp_service.SKILL_XP_ACCRUED) == []
        assert link_service.actor_growth_due() == []

    async def test_a_run_closed_under_the_lock_is_the_no_open_run_line(
        self,
        session: AsyncSession,
        session_maker: async_sessionmaker[AsyncSession],
        actor: str,
        monkeypatch: pytest.MonkeyPatch,
    ) -> None:
        await seed_run(session, RUN, [actor])

        async def closed(_session: AsyncSession, _world: str, _run_id: str) -> Run | None:
            return None

        monkeypatch.setattr(run_service, "lock_open_run", closed)
        with capture_logs(SERVICE_LOGGER, logging.INFO) as records:
            await _bank(session, (actor, [(1, STREAK, 1.0)]))

        assert len(logged_named(records, skill_xp_service.SKILL_XP_SKIPPED_NO_OPEN_RUN)) == 1
        assert await stored_skill_xp(session_maker, RUN) == {}

    async def test_the_banked_stub_finds_no_open_run_and_logs_it(
        self, session: AsyncSession, actor: str, crowd_engine: object, banked: list[object]
    ) -> None:
        with capture_logs(SERVICE_LOGGER, logging.INFO) as records:
            await link_service.ingest_events(session, _crossing_run(actor, floor=1))

        assert len(banked) == 1
        assert len(logged_named(records, skill_xp_service.SKILL_XP_SKIPPED_NO_OPEN_RUN)) == 1


class TestIndependence:
    async def test_two_bodies_in_one_run_accrue_independently(
        self, session: AsyncSession, session_maker: async_sessionmaker[AsyncSession], actor_factory: Callable[[], str]
    ) -> None:
        first, second = actor_factory(), actor_factory()
        await seed_run(session, RUN, [first, second])

        await _bank(session, (first, [(1, STREAK, 1.0), (1, BURST, 1.0)]), (second, [(1, STREAK, 1.0)]))

        assert await _earned(session_maker, RUN, first) == 2
        assert await _earned(session_maker, RUN, second) == 1

    async def test_two_runs_in_one_batch_are_independent_and_locked_in_run_id_order(
        self, session: AsyncSession, session_maker: async_sessionmaker[AsyncSession], engine: AsyncEngine
    ) -> None:
        # The actors sort opposite to their runs, so a lock taken in actor order would be caught.
        await seed_run(session, "run:z", ["player:aa"])
        await seed_run(session, "run:a", ["player:bb"])

        with _capture_statements(engine) as log:
            await _bank(session, ("player:aa", [(1, STREAK, 1.0)]), ("player:bb", [(1, STREAK, 1.0), (1, BURST, 1.0)]))

        locks = [
            str(parameters)
            for statement, parameters in zip(log.statements, log.parameters, strict=True)
            if "FROM run" in statement and "FOR UPDATE" in statement
        ]
        assert len(locks) == 2
        assert "run:a" in locks[0]
        assert "run:z" in locks[1]
        assert await _earned(session_maker, "run:z", "player:aa") == 1
        assert await _earned(session_maker, "run:a", "player:bb") == 2


class TestTheRunOwnsIt:
    async def test_a_closed_run_keeps_its_state_and_a_new_run_starts_empty(
        self, session: AsyncSession, session_maker: async_sessionmaker[AsyncSession], actor: str
    ) -> None:
        await seed_run(session, RUN, [actor])
        await _bank(session, (actor, [(1, STREAK, 1.0)]))

        await run_service.close_run(session, settings.world_id, run_ended_payload(RUN, actors=[actor]))
        await run_service.bind_run(session, settings.world_id, OTHER_RUN, [actor])

        assert await stored_skill_xp(session_maker, OTHER_RUN) == {}
        assert await _earned(session_maker, RUN, actor) == 1

        await _bank(session, (actor, [(1, STREAK, 1.0)]))

        assert await _earned(session_maker, OTHER_RUN, actor) == 1
        assert await _earned(session_maker, RUN, actor) == 1

    async def test_a_replayed_batch_does_not_count_twice(
        self,
        session: AsyncSession,
        session_maker: async_sessionmaker[AsyncSession],
        actor: str,
        crowd_engine: object,
    ) -> None:
        await seed_run(session, RUN, [actor])
        events = _crossing_run(actor, floor=1)

        await link_service.ingest_events(session, events)
        await link_service.ingest_events(session, events)

        assert [row.motif_id for row in await bank_rows(session, actor)] == [CROWD]
        assert await _earned(session_maker, RUN, actor) == 1
        await _assert_never_exceeds_the_bank(session, session_maker, RUN, actor)


class TestFailureIsolation:
    async def test_a_staging_failure_keeps_the_bank_row_and_costs_only_the_xp(
        self,
        session: AsyncSession,
        session_maker: async_sessionmaker[AsyncSession],
        actor: str,
        crowd_engine: object,
        monkeypatch: pytest.MonkeyPatch,
    ) -> None:
        await seed_run(session, RUN, [actor])

        async def broken(*_args: object, **_kwargs: object) -> list[skill_xp_service.Accrued]:
            msg = "staging broke"
            raise RuntimeError(msg)

        monkeypatch.setattr(skill_xp_service, "_stage", broken)
        with capture_logs(SERVICE_LOGGER, logging.INFO) as records:
            await link_service.ingest_events(session, _crossing_run(actor, floor=1))

        assert [row.motif_id for row in await bank_rows(session, actor)] == [CROWD]
        assert await stored_skill_xp(session_maker, RUN) == {}
        [failed] = logged_named(records, skill_xp_service.SKILL_XP_ACCRUAL_FAILED)
        assert logged_text(failed, "reason") == skill_xp_service.REASON_EXCEPTION
        assert logged_text(failed, "error_type") == "RuntimeError"
        assert failed.levelno == logging.ERROR
        assert failed.exc_info is not None
        assert logged_named(records, skill_xp_service.SKILL_XP_ACCRUED) == []
        assert link_service.actor_growth_due() == []

    async def test_a_failed_commit_keeps_the_bank_row_and_rolls_the_xp_back(
        self,
        session: AsyncSession,
        session_maker: async_sessionmaker[AsyncSession],
        actor: str,
        monkeypatch: pytest.MonkeyPatch,
    ) -> None:
        await seed_run(session, RUN, [actor])

        async def refuse(_session: AsyncSession) -> None:
            msg = "commit refused"
            raise RuntimeError(msg)

        original = skill_xp_service._commit_accrual
        monkeypatch.setattr(skill_xp_service, "_commit_accrual", refuse)
        with capture_logs(SERVICE_LOGGER, logging.INFO) as records:
            outcome = await _bank(session, (actor, [(1, STREAK, 1.0)]))

        assert outcome.banked == 1
        assert [row.motif_id for row in await bank_rows(session, actor)] == [STREAK]
        assert await stored_skill_xp(session_maker, RUN) == {}
        [failed] = logged_named(records, skill_xp_service.SKILL_XP_ACCRUAL_FAILED)
        assert logged_text(failed, "reason") == skill_xp_service.REASON_COMMIT_FAILED
        assert link_service.actor_growth_due() == []

        # The rollback discards the staged XP: the next batch's commits must not carry it.
        monkeypatch.setattr(skill_xp_service, "_commit_accrual", original)
        await _bank(session, (actor, [(1, BURST, 1.0)]))

        assert (await _state(session_maker, RUN, actor))["banked"] == {BURST: 1.0}

    async def test_a_poisoned_state_is_frozen_and_another_body_still_accrues(
        self, session: AsyncSession, session_maker: async_sessionmaker[AsyncSession], actor_factory: Callable[[], str]
    ) -> None:
        poisoned, healthy = actor_factory(), actor_factory()
        await seed_run(session, RUN, [poisoned, healthy], skill_xp={poisoned: {"earned": "x"}})

        with capture_logs(SERVICE_LOGGER, logging.INFO) as records:
            outcome = await _bank(session, (poisoned, [(1, STREAK, 1.0)]), (healthy, [(1, STREAK, 1.0)]))

        assert outcome.banked == 2
        stored = await stored_skill_xp(session_maker, RUN)
        assert isinstance(stored, dict)
        assert stored[poisoned] == {"earned": "x"}
        assert await _earned(session_maker, RUN, healthy) == 1
        [failed] = logged_named(records, skill_xp_service.SKILL_XP_ACCRUAL_FAILED)
        assert logged_text(failed, "reason") == skill_xp_service.REASON_MALFORMED_STATE
        assert failed.levelno == logging.WARNING
        assert logged_text(failed, "run") == RUN
        assert len(logged_list(failed, "actor_refs")) == 1
        assert link_service.actor_growth_due() == [healthy]

    async def test_a_run_value_that_is_not_an_object_writes_nothing(
        self, session: AsyncSession, session_maker: async_sessionmaker[AsyncSession], actor: str
    ) -> None:
        await seed_run(session, RUN, [actor], skill_xp=["not", "an", "object"])

        with capture_logs(SERVICE_LOGGER, logging.INFO) as records:
            outcome = await _bank(session, (actor, [(1, STREAK, 1.0)]))

        assert outcome.banked == 1
        assert await stored_skill_xp(session_maker, RUN) == ["not", "an", "object"]
        [failed] = logged_named(records, skill_xp_service.SKILL_XP_ACCRUAL_FAILED)
        assert logged_text(failed, "reason") == skill_xp_service.REASON_MALFORMED_STATE

    async def test_at_the_bound_a_new_motif_banks_but_earns_nothing(
        self,
        session: AsyncSession,
        session_maker: async_sessionmaker[AsyncSession],
        actor: str,
        monkeypatch: pytest.MonkeyPatch,
    ) -> None:
        monkeypatch.setattr(skill_xp_track, "MAX_BANKED_MOTIFS", 2)
        await seed_run(session, RUN, [actor])

        with capture_logs(SERVICE_LOGGER, logging.INFO) as records:
            outcome = await _bank(session, (actor, [(1, STREAK, 1.0), (1, BURST, 1.0), (1, PARRY, 1.0)]))
            await _bank(session, (actor, [(1, STREAK, 2.0)]))

        assert outcome.banked == 3
        state = await _state(session_maker, RUN, actor)
        assert state["earned"] == 3
        assert set(state["banked"]) == {STREAK, BURST}
        [failed] = logged_named(records, skill_xp_service.SKILL_XP_ACCRUAL_FAILED)
        assert logged_text(failed, "reason") == skill_xp_track.Skip.BANKED_BOUND.value
        assert logged_number(failed, "crossings") == 1
        await _assert_never_exceeds_the_bank(session, session_maker, RUN, actor)

    async def test_a_bank_failure_propagates_and_the_accrual_never_runs(
        self,
        session: AsyncSession,
        session_maker: async_sessionmaker[AsyncSession],
        actor: str,
        monkeypatch: pytest.MonkeyPatch,
    ) -> None:
        await seed_run(session, RUN, [actor])

        async def broken_bank(_db: AsyncSession, _entries: Sequence[FlooredCrossing], *, rotation: int) -> int:
            msg = f"bank broke at rotation {rotation}"
            raise RuntimeError(msg)

        monkeypatch.setattr(crossing_bank_service, "bank_crossings", broken_bank)
        with pytest.raises(RuntimeError, match="bank broke"):
            await _bank(session, (actor, [(1, STREAK, 1.0)]))
        await session.rollback()

        assert await stored_skill_xp(session_maker, RUN) == {}
        assert link_service.actor_growth_due() == []


class TestAccrueBanked:
    async def test_no_players_crossing_reads_nothing(
        self, session: AsyncSession, engine: AsyncEngine, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        entries = [FlooredCrossing(make_crossing(actor=BOSS, motif_id=STREAK), 1)]
        staged: list[object] = []

        async def spy(*args: object) -> list[skill_xp_service.Accrued]:
            staged.append(args)
            return []

        monkeypatch.setattr(skill_xp_service, "_stage", spy)
        with _capture_statements(engine) as log:
            accrued = await skill_xp_service.accrue_banked(session, entries)

        assert accrued == []
        assert log.statements == []
        assert staged == [], "with no player's crossing there is no savepoint and no staging"

    async def test_it_returns_each_body_that_gained_with_where_it_stands(
        self, session: AsyncSession, actor_factory: Callable[[], str]
    ) -> None:
        gainer, repeater = actor_factory(), actor_factory()
        await seed_run(
            session, RUN, [gainer, repeater], skill_xp={repeater: {"earned": 1, "ordinal": 1, "banked": {STREAK: 5.0}}}
        )
        entries = [
            FlooredCrossing(make_crossing(actor=gainer, motif_id=STREAK, score=1.0), 16),
            FlooredCrossing(make_crossing(actor=repeater, motif_id=STREAK, score=5.0), 1),
        ]

        accrued = await skill_xp_service.accrue_banked(session, entries)

        assert [(each.actor, each.run, each.gained, each.earned, each.ordinal) for each in accrued] == [
            (gainer, RUN, 2, 2, 1)
        ]
        assert accrued[0].required >= 1


def test_the_deepest_floor_is_clamped_to_the_curves_ceiling() -> None:
    """``Run.deepest_floor`` is a Postgres integer, but the clamp keeps the curve from raising regardless."""
    assert skill_xp_service._required(1, MAX_INPUT + 1, 0) == skill_xp_required(1, MAX_INPUT, 0)
