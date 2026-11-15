"""A resolved offer consumes skill XP and advances the ordinal (RFC 0017 A4, #1140; proposal D-SKILLXP).

The offer is opened through the real ``request_offer``, so the ``{offer_id, required}`` stamp in the body's
``run.skill_xp`` is exercised end to end, and resolved through ``resolve_offer_choice``: a pick, a decline,
or an ``evolve_id`` or ``fuse_ids`` entry pick. A resolution consumes the ``required`` in force when the
offer opened, once. A replay, an abandoned offer, a refusal, a lost claim, an exhausted offer and a lost
entry consume nothing.

D-LLM: no test here reaches a model. Candidates come from a ``StubClient`` over seeded bank rows, as
``test_offer_service._offer_two`` builds them; the picked evolution and fusion are never run (their jobs
are parked). Fixtures are named from ``support/`` and the ``integration`` conftest, not from
``integration/link_service/conftest.py``, which a file directly under ``integration/`` cannot see.
"""

from __future__ import annotations

import logging
from collections.abc import Iterator
from typing import Any, cast
from uuid import UUID

import pytest
from sqlalchemy import select
from sqlalchemy.ext.asyncio import AsyncSession, async_sessionmaker
from sqlmodel import col

from isekai_oracle.core.config import settings
from isekai_oracle.domain import skill_xp_track
from isekai_oracle.domain.skill_xp import skill_xp_required
from isekai_oracle.floors.service import seed_for_world
from isekai_oracle.invention import service as invention_service
from isekai_oracle.invention.admission import Reservation
from isekai_oracle.invention.client import ModelClient
from isekai_oracle.models.invention_job import InventionJob, JobStatus
from isekai_oracle.models.run import Run
from isekai_oracle.models.skill import GrantedSkill
from isekai_oracle.services import link_service, offer_service, skill_xp_service
from isekai_oracle.tests.helpers.invention import StubClient, _serve, _settle, valid_response
from isekai_oracle.tests.helpers.logs import capture_logs, logged_named
from isekai_oracle.tests.integration.support.captures import pin_world_flavor
from isekai_oracle.tests.integration.support.crossing_bank import seed_bank_row
from isekai_oracle.tests.integration.support.invention import patch_accepting_balance
from isekai_oracle.tests.integration.support.offers import _offer_rows, _request, _resolve
from isekai_oracle.tests.integration.support.runs import seed_run, stored_skill_xp
from isekai_oracle.tests.integration.support.skills import GrantSkillFactory, seed_runnable_pair

RUN = "run:offer-xp"
DODGE = "dodge_then_strike"
PARRY = "parry_then_strike"
CROWD = "crowd_intimidate"
SNEAK = "sneak_observe"
DEEPEST = 3
PAIR = ("skill:elder", "skill:younger")


@pytest.fixture(autouse=True)
def pinned_world_flavor(monkeypatch: pytest.MonkeyPatch) -> None:
    pin_world_flavor(monkeypatch)


@pytest.fixture(autouse=True)
def accept_every_skill(monkeypatch: pytest.MonkeyPatch) -> None:
    patch_accepting_balance(monkeypatch)


@pytest.fixture
def xp_logs() -> Iterator[list[logging.LogRecord]]:
    with capture_logs(logging.getLogger(skill_xp_service.__name__), logging.INFO) as captured:
        yield captured


@pytest.fixture
def offer_logs() -> Iterator[list[logging.LogRecord]]:
    with capture_logs(offer_service.LOGGER, logging.INFO) as captured:
        yield captured


def _required(ordinal: int, deepest: int = DEEPEST) -> int:
    return skill_xp_required(ordinal, deepest, seed_for_world(settings.world_id))


def _in_transaction(session: AsyncSession) -> bool:
    """``AsyncSession.in_transaction``, which the project's narrow stub never declared."""
    return bool(cast(Any, session).in_transaction())


async def _seed(
    session: AsyncSession, actor: str, *, earned: int, ordinal: int = 1, motifs: tuple[str, ...] = (DODGE, PARRY)
) -> Run:
    """An open run holding ``actor`` with the given XP, and a banked row per motif for an offer to draw on."""
    run = await seed_run(
        session,
        RUN,
        [actor],
        deepest_floor=DEEPEST,
        skill_xp={actor: {"earned": earned, "ordinal": ordinal, "banked": {}}},
    )
    for rank, motif in enumerate(motifs):
        await seed_bank_row(session, actor, motif, score=9.0 - rank)
    return run


async def _offer(
    session: AsyncSession, actor: str, offer_id: str, monkeypatch: pytest.MonkeyPatch
) -> list[InventionJob]:
    """Open ``offer_id`` through the real ask with one stubbed candidate per banked motif, all ``offered``."""
    _serve(monkeypatch, StubClient(valid_response(id=f"skill:{offer_id}:a"), valid_response(id=f"skill:{offer_id}:b")))
    await offer_service.request_offer(session, actor=actor, level=4, offer_id=offer_id, prefetch=False)
    await _settle()
    rows = await _offer_rows(session, offer_id)
    assert rows
    assert all(job.status is JobStatus.OFFERED for job in rows)
    return rows


async def _state(session_maker: async_sessionmaker[AsyncSession], actor: str) -> skill_xp_track.SkillXpState:
    state = skill_xp_track.load_for(await stored_skill_xp(session_maker, RUN), actor)
    assert state is not None
    return state


async def _pick(session: AsyncSession, offer_id: str, skill_id: str | None) -> None:
    await offer_service.resolve_offer_choice(session, offer_id=offer_id, skill_id=skill_id, declined=False)
    assert not _in_transaction(session), "a resolution ends with its transaction closed, the run row lock released"


async def _decline(session: AsyncSession, offer_id: str) -> None:
    await offer_service.resolve_offer_choice(session, offer_id=offer_id, skill_id=None, declined=True)
    assert not _in_transaction(session), "a resolution ends with its transaction closed, the run row lock released"


async def _entry(session: AsyncSession, offer_id: str, entry: offer_service.EntryPick) -> None:
    await _resolve(session, offer_id, entry)
    assert not _in_transaction(session), "a resolution ends with its transaction closed, the run row lock released"


async def _held(session: AsyncSession, actor: str) -> list[str]:
    result = await session.execute(select(col(GrantedSkill.id)).where(col(GrantedSkill.actor) == actor))
    return sorted(result.scalars().all())


def _park_scheduling(monkeypatch: pytest.MonkeyPatch) -> None:
    """Leave later invention jobs ``queued`` (``parked_invention_jobs``, applied after the candidates have run)."""

    def _park(_job_id: UUID, _client: ModelClient | None = None, reservation: Reservation | None = None) -> None:
        if reservation is not None:
            reservation.release()

    monkeypatch.setattr(invention_service, "_schedule", _park)


class TestAPickOrADeclineConsumes:
    async def test_a_pick_takes_the_required_in_force_and_advances_the_ordinal(
        self,
        session: AsyncSession,
        session_maker: async_sessionmaker[AsyncSession],
        actor: str,
        monkeypatch: pytest.MonkeyPatch,
        xp_logs: list[logging.LogRecord],
    ) -> None:
        await _seed(session, actor, earned=_required(1) + 2)
        rows = await _offer(session, actor, "offer:xp:pick", monkeypatch)
        link_service.take_actor_growth()

        await _pick(session, "offer:xp:pick", rows[0].skill_id)

        state = await _state(session_maker, actor)
        assert (state["earned"], state["ordinal"]) == (2, 2)
        assert "offer" not in state
        assert await _held(session, actor) == [rows[0].skill_id]
        report = await skill_xp_service.report(session, actor)
        assert report is not None
        assert (report.earned, report.required) == (2, _required(2))
        assert link_service.actor_growth_due() == [actor]
        (consumed,) = logged_named(xp_logs, skill_xp_service.SKILL_XP_CONSUMED)
        assert consumed.__dict__["taken"] == _required(1)

    async def test_a_decline_takes_the_same(
        self,
        session: AsyncSession,
        session_maker: async_sessionmaker[AsyncSession],
        actor: str,
        monkeypatch: pytest.MonkeyPatch,
    ) -> None:
        await _seed(session, actor, earned=_required(1) + 2)
        await _offer(session, actor, "offer:xp:decline", monkeypatch)
        link_service.take_actor_growth()

        await _decline(session, "offer:xp:decline")

        state = await _state(session_maker, actor)
        assert (state["earned"], state["ordinal"]) == (2, 2)
        assert await _held(session, actor) == []
        assert link_service.actor_growth_due() == [actor]

    async def test_the_required_in_force_when_it_opened_is_what_is_taken(
        self,
        session: AsyncSession,
        session_maker: async_sessionmaker[AsyncSession],
        actor: str,
        monkeypatch: pytest.MonkeyPatch,
    ) -> None:
        run = await _seed(session, actor, earned=_required(1) + 2)
        await _offer(session, actor, "offer:xp:moved", monkeypatch)
        run.deepest_floor = 12
        await session.commit()
        assert _required(1, 12) != _required(1)

        await _decline(session, "offer:xp:moved")

        state = await _state(session_maker, actor)
        assert state["earned"] == 2
        report = await skill_xp_service.report(session, actor)
        assert report is not None
        assert report.required == _required(2, 12), "the next offer is priced at the deepest floor of then"

    async def test_earned_short_of_required_clamps_at_zero_and_still_advances(
        self,
        session: AsyncSession,
        session_maker: async_sessionmaker[AsyncSession],
        actor: str,
        monkeypatch: pytest.MonkeyPatch,
    ) -> None:
        await _seed(session, actor, earned=0)
        await _offer(session, actor, "offer:xp:short", monkeypatch)

        await _decline(session, "offer:xp:short")

        state = await _state(session_maker, actor)
        assert (state["earned"], state["ordinal"]) == (0, 2)


class TestAReplayConsumesNothing:
    async def test_a_second_resolution_of_the_same_offer_changes_nothing(
        self,
        session: AsyncSession,
        session_maker: async_sessionmaker[AsyncSession],
        actor: str,
        monkeypatch: pytest.MonkeyPatch,
        offer_logs: list[logging.LogRecord],
    ) -> None:
        await _seed(session, actor, earned=_required(1) + 2)
        await _offer(session, actor, "offer:xp:replay", monkeypatch)
        await _decline(session, "offer:xp:replay")
        before = await stored_skill_xp(session_maker, RUN)

        await _decline(session, "offer:xp:replay")

        assert await stored_skill_xp(session_maker, RUN) == before
        assert logged_named(offer_logs, "offer_choice_already_resolved")

    async def test_a_replay_after_a_later_offer_advanced_the_ordinal_changes_nothing(
        self,
        session: AsyncSession,
        session_maker: async_sessionmaker[AsyncSession],
        actor: str,
        monkeypatch: pytest.MonkeyPatch,
    ) -> None:
        await _seed(session, actor, earned=_required(1) + _required(2) + 3)
        await _offer(session, actor, "offer:xp:first", monkeypatch)
        await _decline(session, "offer:xp:first")
        await _offer(session, actor, "offer:xp:second", monkeypatch)
        await _decline(session, "offer:xp:second")
        before = await stored_skill_xp(session_maker, RUN)
        assert (await _state(session_maker, actor))["ordinal"] == 3

        await _decline(session, "offer:xp:first")
        await _decline(session, "offer:xp:second")

        assert await stored_skill_xp(session_maker, RUN) == before


class TestAnAbandonedOffer:
    @pytest.mark.usefixtures("no_model", "parked_invention_jobs", "impatient")
    async def test_one_that_runs_out_its_deadline_consumes_nothing_and_keeps_its_record(
        self, session: AsyncSession, session_maker: async_sessionmaker[AsyncSession], actor: str
    ) -> None:
        await _seed(session, actor, earned=_required(1) + 2)

        await offer_service.request_offer(session, actor=actor, level=4, offer_id="offer:xp:late", prefetch=False)
        await offer_service.drain_offers()
        link_service.take_ready_offers([actor])

        state = await _state(session_maker, actor)
        assert (state["earned"], state["ordinal"]) == (_required(1) + 2, 1)
        assert state["offer"] == {"offer_id": "offer:xp:late", "required": _required(1)}

    async def test_a_first_offer_resolved_after_a_second_opened_grants_but_consumes_nothing(
        self,
        session: AsyncSession,
        session_maker: async_sessionmaker[AsyncSession],
        actor: str,
        monkeypatch: pytest.MonkeyPatch,
        xp_logs: list[logging.LogRecord],
    ) -> None:
        await _seed(session, actor, earned=_required(1) + 2)
        picked = (await _offer(session, actor, "offer:xp:one", monkeypatch))[0].skill_id
        await _offer(session, actor, "offer:xp:two", monkeypatch)

        await _pick(session, "offer:xp:one", picked)

        state = await _state(session_maker, actor)
        assert (state["earned"], state["ordinal"]) == (_required(1) + 2, 1)
        assert state["offer"]["offer_id"] == "offer:xp:two"
        assert await _held(session, actor) == [picked]
        (skipped,) = logged_named(xp_logs, skill_xp_service.SKILL_XP_CONSUME_SKIPPED)
        assert skipped.__dict__["reason"] == skill_xp_service.REASON_NO_OPEN_OFFER
        assert not logged_named(xp_logs, skill_xp_service.SKILL_XP_CONSUMED)

    async def test_the_next_offer_overwrites_a_record_the_crash_window_left_and_the_closed_offer_stays_inert(
        self,
        session: AsyncSession,
        session_maker: async_sessionmaker[AsyncSession],
        actor: str,
        monkeypatch: pytest.MonkeyPatch,
    ) -> None:
        """A resolution that committed its grant and died before its consume leaves its record behind."""
        await _seed(session, actor, earned=_required(1) + 2)
        first = await _offer(session, actor, "offer:xp:crash", monkeypatch)
        picked, loser = first[0].skill_id, first[1].id
        assert await invention_service.grant_offer_candidate(session, first[0])
        await invention_service.decline_offer_candidates(session, [loser])
        assert (await _state(session_maker, actor))["offer"]["offer_id"] == "offer:xp:crash"

        await _offer(session, actor, "offer:xp:next", monkeypatch)
        await _pick(session, "offer:xp:crash", picked)

        state = await _state(session_maker, actor)
        assert state["offer"]["offer_id"] == "offer:xp:next"
        assert (state["earned"], state["ordinal"]) == (_required(1) + 2, 1)


class TestNothingTookAnythingSoNothingConsumes:
    @pytest.mark.usefixtures("no_model")
    async def test_an_exhausted_offer_stamps_nothing_and_its_resolutions_change_nothing(
        self, session: AsyncSession, session_maker: async_sessionmaker[AsyncSession], actor: str
    ) -> None:
        await _seed(session, actor, earned=_required(1) + 2, motifs=())
        ready = await _request(session, actor, "offer:xp:empty")
        assert ready.exhausted is True
        before = await stored_skill_xp(session_maker, RUN)
        assert "offer" not in (await _state(session_maker, actor))

        await _decline(session, "offer:xp:empty")
        await _decline(session, "offer:xp:never-asked")

        assert await stored_skill_xp(session_maker, RUN) == before

    async def test_an_unknown_skill_id_is_refused_and_consumes_nothing(
        self,
        session: AsyncSession,
        session_maker: async_sessionmaker[AsyncSession],
        actor: str,
        monkeypatch: pytest.MonkeyPatch,
    ) -> None:
        await _seed(session, actor, earned=_required(1) + 2)
        await _offer(session, actor, "offer:xp:unknown", monkeypatch)
        before = await stored_skill_xp(session_maker, RUN)

        await _pick(session, "offer:xp:unknown", "skill:not-on-the-menu")

        assert await stored_skill_xp(session_maker, RUN) == before
        assert [row.status for row in await _offer_rows(session, "offer:xp:unknown")] == [JobStatus.OFFERED] * 2

    async def test_a_lost_claim_declines_the_menu_and_consumes_nothing(
        self,
        session: AsyncSession,
        session_maker: async_sessionmaker[AsyncSession],
        actor: str,
        monkeypatch: pytest.MonkeyPatch,
    ) -> None:
        await _seed(session, actor, earned=_required(1) + 2)
        rows = await _offer(session, actor, "offer:xp:claim", monkeypatch)
        before = await stored_skill_xp(session_maker, RUN)

        async def lost(*_args: object, **_kwargs: object) -> bool:
            return False

        monkeypatch.setattr(invention_service, "grant_offer_candidate", lost)

        await _pick(session, "offer:xp:claim", rows[0].skill_id)

        assert await stored_skill_xp(session_maker, RUN) == before
        assert [row.status for row in await _offer_rows(session, "offer:xp:claim")] == [JobStatus.DECLINED] * 2
        assert await _held(session, actor) == []

    async def test_an_unusable_candidate_consumes_nothing(
        self,
        session: AsyncSession,
        session_maker: async_sessionmaker[AsyncSession],
        actor: str,
        monkeypatch: pytest.MonkeyPatch,
    ) -> None:
        await _seed(session, actor, earned=_required(1) + 2)
        rows = await _offer(session, actor, "offer:xp:stale", monkeypatch)
        before = await stored_skill_xp(session_maker, RUN)

        async def gone(_session: AsyncSession, _job: InventionJob) -> bool:
            raise invention_service.FusionParentGoneError(("skill:parent",))

        monkeypatch.setattr(invention_service, "grant_offer_candidate", gone)

        await _pick(session, "offer:xp:stale", rows[0].skill_id)

        assert await stored_skill_xp(session_maker, RUN) == before


class TestWhatCannotBeConsumedFrom:
    async def test_with_no_open_run_the_grant_completes_and_no_state_is_written(
        self,
        session: AsyncSession,
        session_maker: async_sessionmaker[AsyncSession],
        actor: str,
        monkeypatch: pytest.MonkeyPatch,
        xp_logs: list[logging.LogRecord],
    ) -> None:
        await seed_bank_row(session, actor, DODGE, score=9.0)
        await seed_bank_row(session, actor, PARRY, score=8.0)
        rows = await _offer(session, actor, "offer:xp:norun", monkeypatch)

        await _pick(session, "offer:xp:norun", rows[0].skill_id)

        assert await _held(session, actor) == [rows[0].skill_id]
        (skipped,) = logged_named(xp_logs, skill_xp_service.SKILL_XP_CONSUME_SKIPPED)
        assert skipped.__dict__["reason"] == skill_xp_service.REASON_NO_OPEN_RUN

    async def test_an_unreadable_state_is_never_overwritten_and_the_resolution_completes(
        self,
        session: AsyncSession,
        session_maker: async_sessionmaker[AsyncSession],
        actor: str,
        monkeypatch: pytest.MonkeyPatch,
    ) -> None:
        poisoned = {actor: {"earned": "lots", "ordinal": 1, "banked": {}}}
        await seed_run(session, RUN, [actor], deepest_floor=DEEPEST, skill_xp=poisoned)
        await seed_bank_row(session, actor, DODGE, score=9.0)
        await seed_bank_row(session, actor, PARRY, score=8.0)
        rows = await _offer(session, actor, "offer:xp:poison", monkeypatch)

        await _pick(session, "offer:xp:poison", rows[0].skill_id)

        assert await stored_skill_xp(session_maker, RUN) == poisoned
        assert await _held(session, actor) == [rows[0].skill_id]

    async def test_a_failing_consume_still_commits_the_grant(
        self,
        session: AsyncSession,
        session_maker: async_sessionmaker[AsyncSession],
        actor: str,
        monkeypatch: pytest.MonkeyPatch,
        xp_logs: list[logging.LogRecord],
    ) -> None:
        await _seed(session, actor, earned=_required(1) + 2)
        rows = await _offer(session, actor, "offer:xp:boom", monkeypatch)

        def broken(*_args: object) -> None:
            message = "boom"
            raise RuntimeError(message)

        monkeypatch.setattr(skill_xp_track, "consume", broken)

        await _pick(session, "offer:xp:boom", rows[0].skill_id)

        assert await _held(session, actor) == [rows[0].skill_id]
        assert next(row.status for row in await _offer_rows(session, "offer:xp:boom")) is JobStatus.GRANTED
        state = await _state(session_maker, actor)
        assert (state["earned"], state["ordinal"]) == (_required(1) + 2, 1)
        (failed,) = logged_named(xp_logs, skill_xp_service.SKILL_XP_CONSUME_FAILED)
        assert failed.levelno == logging.ERROR


class TestAnEntryPickConsumes:
    async def test_an_evolve_pick_consumes_once(
        self,
        session: AsyncSession,
        session_maker: async_sessionmaker[AsyncSession],
        actor: str,
        grant_skill: GrantSkillFactory,
        monkeypatch: pytest.MonkeyPatch,
    ) -> None:
        await grant_skill(actor, id="skill:parent", proficiency=30.0, motif_id=SNEAK)
        await _seed(session, actor, earned=_required(1) + 2)
        _serve(monkeypatch, StubClient(valid_response(id="skill:e:a"), valid_response(id="skill:e:b")))
        ready = await _request(session, actor, "offer:xp:evolve")
        assert (len(ready.candidates), ready.evolve) == (2, ("skill:parent",))
        _park_scheduling(monkeypatch)
        link_service.take_actor_growth()
        entry = offer_service.EntryPick(hosted_actors=frozenset({actor}), evolve_id="skill:parent")

        await _entry(session, "offer:xp:evolve", entry)
        await _entry(session, "offer:xp:evolve", entry)

        state = await _state(session_maker, actor)
        assert (state["earned"], state["ordinal"]) == (2, 2)
        assert link_service.actor_growth_due() == [actor]

    async def test_a_lost_evolve_consumes_nothing(
        self,
        session: AsyncSession,
        session_maker: async_sessionmaker[AsyncSession],
        actor: str,
        grant_skill: GrantSkillFactory,
        monkeypatch: pytest.MonkeyPatch,
    ) -> None:
        await grant_skill(actor, id="skill:parent", proficiency=30.0, motif_id=SNEAK)
        await _seed(session, actor, earned=_required(1) + 2)
        _serve(monkeypatch, StubClient(valid_response(id="skill:l:a"), valid_response(id="skill:l:b")))
        await _request(session, actor, "offer:xp:evolve-lost")
        before = await stored_skill_xp(session_maker, RUN)

        async def lost(*_args: object, **_kwargs: object) -> None:
            return None

        monkeypatch.setattr(invention_service, "enqueue_picked_evolution", lost)
        entry = offer_service.EntryPick(hosted_actors=frozenset({actor}), evolve_id="skill:parent")

        await _entry(session, "offer:xp:evolve-lost", entry)

        assert await stored_skill_xp(session_maker, RUN) == before

    async def test_a_fuse_pick_consumes_once(
        self,
        session: AsyncSession,
        session_maker: async_sessionmaker[AsyncSession],
        actor: str,
        grant_skill: GrantSkillFactory,
        monkeypatch: pytest.MonkeyPatch,
    ) -> None:
        await seed_runnable_pair(session, actor, grant_skill)
        await _seed(session, actor, earned=_required(1) + 2, motifs=(CROWD, SNEAK))
        _serve(monkeypatch, StubClient(valid_response(id="skill:f:a"), valid_response(id="skill:f:b")))
        ready = await _request(session, actor, "offer:xp:fuse")
        assert ready.fuse == (PAIR,)
        _park_scheduling(monkeypatch)
        entry = offer_service.EntryPick(hosted_actors=frozenset({actor}), fuse_ids=PAIR, reads_offer_entries=True)

        await _entry(session, "offer:xp:fuse", entry)

        state = await _state(session_maker, actor)
        assert (state["earned"], state["ordinal"]) == (2, 2)

    async def test_a_lost_fusion_consumes_nothing(
        self,
        session: AsyncSession,
        session_maker: async_sessionmaker[AsyncSession],
        actor: str,
        grant_skill: GrantSkillFactory,
        monkeypatch: pytest.MonkeyPatch,
    ) -> None:
        await seed_runnable_pair(session, actor, grant_skill)
        await _seed(session, actor, earned=_required(1) + 2, motifs=(CROWD, SNEAK))
        _serve(monkeypatch, StubClient(valid_response(id="skill:g:a"), valid_response(id="skill:g:b")))
        await _request(session, actor, "offer:xp:fuse-lost")
        before = await stored_skill_xp(session_maker, RUN)

        async def lost(*_args: object, **_kwargs: object) -> None:
            return None

        monkeypatch.setattr(invention_service, "enqueue_fusion", lost)
        entry = offer_service.EntryPick(hosted_actors=frozenset({actor}), fuse_ids=PAIR, reads_offer_entries=True)

        await _entry(session, "offer:xp:fuse-lost", entry)

        assert await stored_skill_xp(session_maker, RUN) == before
