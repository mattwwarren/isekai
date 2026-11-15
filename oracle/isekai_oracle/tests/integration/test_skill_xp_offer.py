"""A body's open offer and its consume, at the service (RFC 0017 A4, #1140; proposal D-SKILLXP).

``skill_xp_service.open_offer`` stamps ``{offer_id, required}`` on the body's state in its open run
when an offer's rows are first made, and ``consume_offer`` takes that ``required`` from ``earned`` and
advances the ordinal when the offer resolves. These pin the two functions on their own; the offer
path through ``resolve_offer_choice`` is ``test_offer_skill_xp.py``'s.

``open_offer`` is best-effort and commits through a seam of its own. ``consume_offer`` stages inside a
SAVEPOINT and never commits: the resolution's final commit persists it and releases the ``run`` row lock.

Fixtures are local on purpose: ``no_floor_generation`` and ``banked`` live in
``integration/link_service/conftest.py``, which files directly under ``integration/`` do not see.
"""

from __future__ import annotations

import asyncio
import logging
from collections.abc import Iterator
from datetime import UTC, datetime

import pytest
from sqlalchemy.ext.asyncio import AsyncSession, async_sessionmaker

from isekai_oracle.contract.event import Event
from isekai_oracle.core.config import settings
from isekai_oracle.domain import skill_xp_track
from isekai_oracle.domain.skill_xp import MAX_INPUT, skill_xp_required
from isekai_oracle.floors.service import seed_for_world
from isekai_oracle.models.run import RunReason
from isekai_oracle.motifs.tracker import MotifCrossing
from isekai_oracle.services import credit_service, link_service, run_service, skill_xp_service
from isekai_oracle.tests.helpers.events import make_ctx, make_event
from isekai_oracle.tests.helpers.invention import make_crossing
from isekai_oracle.tests.helpers.logs import capture_logs, logged_named
from isekai_oracle.tests.integration.support.runs import seed_run, stored_skill_xp

RUN = "run:xp-offer"
OFFER = "offer:xp:1"
OTHER_OFFER = "offer:xp:2"
STREAK = "dodge_then_strike"
BOSS = "enemy:boss"


@pytest.fixture(autouse=True)
def no_floor_generation(monkeypatch: pytest.MonkeyPatch) -> None:
    """Keep ``credit_service`` from generating floors for a batch on a deep floor (the link_service suites' twin)."""

    async def no_floor_entered(*_args: object, **_kwargs: object) -> None:
        return None

    monkeypatch.setattr(credit_service, "on_floor_entered", no_floor_entered)


@pytest.fixture
def service_logs() -> Iterator[list[logging.LogRecord]]:
    with capture_logs(logging.getLogger(skill_xp_service.__name__), logging.INFO) as captured:
        yield captured


async def _seed_closed_run(session: AsyncSession, actor: str) -> None:
    """The only run holding ``actor`` has ended, so no open run can be named (a still-open run would be routed to)."""
    await seed_run(session, RUN, [actor], reason=RunReason.DEATH, ended_at=datetime.now(UTC))


def _names(records: list[logging.LogRecord], actor: str) -> bool:
    """Whether any captured line carries the raw ``actor`` in its message or any field."""
    return any(actor in record.getMessage() or actor in repr(record.__dict__) for record in records)


def _required(ordinal: int, deepest: int) -> int:
    return skill_xp_required(ordinal, deepest, seed_for_world(settings.world_id))


def _state(earned: int = 0, ordinal: int = 1, **extra: object) -> dict[str, object]:
    return {"earned": earned, "ordinal": ordinal, "banked": {}, **extra}


async def _stored(session_maker: async_sessionmaker[AsyncSession], actor: str) -> skill_xp_track.SkillXpState:
    state = skill_xp_track.load_for(await stored_skill_xp(session_maker, RUN), actor)
    assert state is not None
    return state


class TestOpenOffer:
    async def test_it_stamps_the_required_at_the_stored_ordinal_and_deepest_floor(
        self,
        session: AsyncSession,
        session_maker: async_sessionmaker[AsyncSession],
        actor: str,
        service_logs: list[logging.LogRecord],
    ) -> None:
        await seed_run(session, RUN, [actor], deepest_floor=6, skill_xp={actor: _state(earned=3, ordinal=2)})

        await skill_xp_service.open_offer(session, actor, OFFER)

        state = await _stored(session_maker, actor)
        assert state["offer"] == {"offer_id": OFFER, "required": _required(2, 6)}
        assert (state["earned"], state["ordinal"]) == (3, 2)
        (opened,) = logged_named(service_logs, skill_xp_service.SKILL_XP_OFFER_OPENED)
        assert opened.__dict__["offer_id"] == OFFER
        assert opened.__dict__["required"] == _required(2, 6)
        assert opened.__dict__["actor_ref"] != actor
        assert not _names(service_logs, actor)

    async def test_a_player_with_nothing_stored_yet_gets_the_empty_state_with_the_record(
        self, session: AsyncSession, session_maker: async_sessionmaker[AsyncSession], actor: str
    ) -> None:
        await seed_run(session, RUN, [actor], deepest_floor=1)

        await skill_xp_service.open_offer(session, actor, OFFER)

        state = await _stored(session_maker, actor)
        assert state == {
            "earned": 0,
            "ordinal": 1,
            "banked": {},
            "offer": {"offer_id": OFFER, "required": _required(1, 1)},
        }

    async def test_a_re_ask_does_not_restamp_the_required(
        self,
        session: AsyncSession,
        session_maker: async_sessionmaker[AsyncSession],
        actor: str,
        service_logs: list[logging.LogRecord],
    ) -> None:
        run = await seed_run(session, RUN, [actor], deepest_floor=2)
        await skill_xp_service.open_offer(session, actor, OFFER)
        stamped = _required(1, 2)
        run.deepest_floor = 12
        await session.commit()

        await skill_xp_service.open_offer(session, actor, OFFER)

        assert (await _stored(session_maker, actor))["offer"] == {"offer_id": OFFER, "required": stamped}
        assert len(logged_named(service_logs, skill_xp_service.SKILL_XP_OFFER_OPENED)) == 1

    async def test_a_different_offer_replaces_the_record(
        self, session: AsyncSession, session_maker: async_sessionmaker[AsyncSession], actor: str
    ) -> None:
        run = await seed_run(session, RUN, [actor], deepest_floor=2)
        await skill_xp_service.open_offer(session, actor, OFFER)
        run.deepest_floor = 12
        await session.commit()

        await skill_xp_service.open_offer(session, actor, OTHER_OFFER)

        assert (await _stored(session_maker, actor))["offer"] == {
            "offer_id": OTHER_OFFER,
            "required": _required(1, 12),
        }

    async def test_a_threshold_above_max_input_is_opened_reloaded_and_consumed(
        self, session: AsyncSession, session_maker: async_sessionmaker[AsyncSession], actor: str
    ) -> None:
        await seed_run(session, RUN, [actor], deepest_floor=MAX_INPUT, skill_xp={actor: _state(earned=MAX_INPUT)})
        required = _required(1, MAX_INPUT)
        assert required > MAX_INPUT

        await skill_xp_service.open_offer(session, actor, OFFER)
        assert (await _stored(session_maker, actor))["offer"] == {"offer_id": OFFER, "required": required}

        consumed = await skill_xp_service.consume_offer(session, actor, OFFER)
        assert consumed is not None
        assert consumed.required == required
        await session.commit()

        state = await _stored(session_maker, actor)
        assert state["earned"] == 0
        assert state["ordinal"] == 2
        assert "offer" not in state

    async def test_a_non_player_changes_nothing(
        self, session: AsyncSession, session_maker: async_sessionmaker[AsyncSession], actor: str
    ) -> None:
        await seed_run(session, RUN, [actor, BOSS])

        await skill_xp_service.open_offer(session, BOSS, OFFER)

        assert await stored_skill_xp(session_maker, RUN) == {}

    async def test_a_body_with_no_open_run_changes_nothing(
        self, session: AsyncSession, session_maker: async_sessionmaker[AsyncSession], actor: str
    ) -> None:
        await _seed_closed_run(session, actor)
        other = await stored_skill_xp(session_maker, RUN)

        await skill_xp_service.open_offer(session, actor, OFFER)

        assert await stored_skill_xp(session_maker, RUN) == other

    async def test_an_unreadable_state_is_never_overwritten(
        self,
        session: AsyncSession,
        session_maker: async_sessionmaker[AsyncSession],
        actor: str,
        service_logs: list[logging.LogRecord],
    ) -> None:
        poisoned = {actor: {"earned": "lots", "ordinal": 1, "banked": {}}}
        await seed_run(session, RUN, [actor], skill_xp=poisoned)

        await skill_xp_service.open_offer(session, actor, OFFER)

        assert await stored_skill_xp(session_maker, RUN) == poisoned
        assert not logged_named(service_logs, skill_xp_service.SKILL_XP_OFFER_OPENED)
        assert not logged_named(service_logs, skill_xp_service.SKILL_XP_CONSUME_FAILED), "refused, not raised"
        (refused,) = logged_named(service_logs, skill_xp_service.SKILL_XP_ACCRUAL_FAILED)
        assert refused.__dict__["reason"] == skill_xp_service.REASON_MALFORMED_STATE

    async def test_a_failed_open_is_logged_and_never_raises(
        self,
        session: AsyncSession,
        session_maker: async_sessionmaker[AsyncSession],
        actor: str,
        monkeypatch: pytest.MonkeyPatch,
        service_logs: list[logging.LogRecord],
    ) -> None:
        await seed_run(session, RUN, [actor])

        def broken(*_args: object) -> bool:
            message = "boom"
            raise RuntimeError(message)

        monkeypatch.setattr(skill_xp_track, "open_offer", broken)

        await skill_xp_service.open_offer(session, actor, OFFER)

        assert await stored_skill_xp(session_maker, RUN) == {}
        (failed,) = logged_named(service_logs, skill_xp_service.SKILL_XP_CONSUME_FAILED)
        assert failed.levelno == logging.ERROR
        assert failed.__dict__["error_type"] == "RuntimeError"
        assert failed.__dict__["stage"] == "open"

    async def test_accrual_keeps_the_open_offer_and_the_ordinal(
        self, session: AsyncSession, session_maker: async_sessionmaker[AsyncSession], actor: str
    ) -> None:
        await seed_run(session, RUN, [actor], deepest_floor=3, skill_xp={actor: _state(earned=1, ordinal=3)})
        await skill_xp_service.open_offer(session, actor, OFFER)
        stamped = (await _stored(session_maker, actor))["offer"]
        crossing: MotifCrossing = make_crossing(actor=actor, motif_id=STREAK, score=2.0, event_ids=("e-xp-offer",))
        events: list[Event] = [make_event(id="e-xp-offer", actor=actor, ctx=make_ctx(floor=3))]

        await link_service._bank_crossings(session, [crossing], events)

        state = await _stored(session_maker, actor)
        assert state["offer"] == stamped
        assert state["ordinal"] == 3
        assert state["earned"] > 1
        assert STREAK in state["banked"]


class TestConsumeOffer:
    async def test_it_stages_without_committing_so_a_rollback_undoes_it(
        self, session: AsyncSession, session_maker: async_sessionmaker[AsyncSession], actor: str
    ) -> None:
        await seed_run(session, RUN, [actor], deepest_floor=3, skill_xp={actor: _state(earned=9)})
        await skill_xp_service.open_offer(session, actor, OFFER)
        required = _required(1, 3)

        consumed = await skill_xp_service.consume_offer(session, actor, OFFER)

        assert consumed is not None
        assert (consumed.taken, consumed.required) == (required, required)
        assert (consumed.earned, consumed.ordinal) == (9 - required, 2)
        assert (await _stored(session_maker, actor))["earned"] == 9, "nothing is committed yet"
        await session.rollback()
        state = await _stored(session_maker, actor)
        assert (state["earned"], state["ordinal"]) == (9, 1)
        assert state["offer"] == {"offer_id": OFFER, "required": required}

    async def test_the_caller_commit_persists_it_and_clears_the_record(
        self, session: AsyncSession, session_maker: async_sessionmaker[AsyncSession], actor: str
    ) -> None:
        await seed_run(session, RUN, [actor], deepest_floor=3, skill_xp={actor: _state(earned=9)})
        await skill_xp_service.open_offer(session, actor, OFFER)

        consumed = await skill_xp_service.consume_offer(session, actor, OFFER)
        await session.commit()
        assert consumed is not None
        skill_xp_service.log_consumed(consumed)

        state = await _stored(session_maker, actor)
        assert state == {"earned": 9 - _required(1, 3), "ordinal": 2, "banked": {}}

    async def test_a_second_consume_of_the_same_offer_takes_nothing(
        self,
        session: AsyncSession,
        session_maker: async_sessionmaker[AsyncSession],
        actor: str,
        service_logs: list[logging.LogRecord],
    ) -> None:
        await seed_run(session, RUN, [actor], deepest_floor=3, skill_xp={actor: _state(earned=9)})
        await skill_xp_service.open_offer(session, actor, OFFER)
        await skill_xp_service.consume_offer(session, actor, OFFER)
        await session.commit()
        after = await _stored(session_maker, actor)

        assert await skill_xp_service.consume_offer(session, actor, OFFER) is None
        await session.commit()

        assert await _stored(session_maker, actor) == after
        skipped = logged_named(service_logs, skill_xp_service.SKILL_XP_CONSUME_SKIPPED)
        assert [record.__dict__["reason"] for record in skipped] == [skill_xp_service.REASON_NO_OPEN_OFFER]

    async def test_an_offer_that_was_overwritten_consumes_nothing(
        self, session: AsyncSession, session_maker: async_sessionmaker[AsyncSession], actor: str
    ) -> None:
        await seed_run(session, RUN, [actor], deepest_floor=3, skill_xp={actor: _state(earned=9)})
        await skill_xp_service.open_offer(session, actor, OFFER)
        await skill_xp_service.open_offer(session, actor, OTHER_OFFER)

        assert await skill_xp_service.consume_offer(session, actor, OFFER) is None
        await session.commit()

        state = await _stored(session_maker, actor)
        assert (state["earned"], state["ordinal"]) == (9, 1)
        assert state["offer"]["offer_id"] == OTHER_OFFER

    async def test_the_next_open_overwrites_a_record_the_crash_window_left(
        self, session: AsyncSession, session_maker: async_sessionmaker[AsyncSession], actor: str
    ) -> None:
        """A resolution that died before its consume leaves a record; the next offer replaces it."""
        await seed_run(session, RUN, [actor], deepest_floor=3, skill_xp={actor: _state(earned=9)})
        await skill_xp_service.open_offer(session, actor, OFFER)

        await skill_xp_service.open_offer(session, actor, OTHER_OFFER)
        assert await skill_xp_service.consume_offer(session, actor, OFFER) is None
        await session.commit()

        state = await _stored(session_maker, actor)
        assert state["earned"] == 9
        assert state["offer"]["offer_id"] == OTHER_OFFER

    @pytest.mark.parametrize("who", ["non_player", "no_run", "unreadable"])
    async def test_what_cannot_consume_changes_nothing(
        self,
        session: AsyncSession,
        session_maker: async_sessionmaker[AsyncSession],
        actor: str,
        who: str,
        service_logs: list[logging.LogRecord],
    ) -> None:
        poisoned = {actor: {"earned": "lots", "ordinal": 1, "banked": {}}}
        if who == "unreadable":
            await seed_run(session, RUN, [actor], skill_xp=poisoned)
        else:
            await _seed_closed_run(session, actor)
        before = await stored_skill_xp(session_maker, RUN)

        asked = BOSS if who == "non_player" else actor
        assert await skill_xp_service.consume_offer(session, asked, OFFER) is None
        await session.commit()

        assert await stored_skill_xp(session_maker, RUN) == before
        reasons = [r.__dict__["reason"] for r in logged_named(service_logs, skill_xp_service.SKILL_XP_CONSUME_SKIPPED)]
        assert (
            reasons
            == {
                "non_player": [],
                "no_run": [skill_xp_service.REASON_NO_OPEN_RUN],
                "unreadable": [skill_xp_service.REASON_MALFORMED_STATE],
            }[who]
        )

    async def test_it_does_not_leak_the_run_row_lock_once_the_resolution_commits(
        self, session: AsyncSession, session_maker: async_sessionmaker[AsyncSession], actor: str
    ) -> None:
        await seed_run(session, RUN, [actor], deepest_floor=3, skill_xp={actor: _state(earned=9)})
        await skill_xp_service.open_offer(session, actor, OFFER)
        await skill_xp_service.consume_offer(session, actor, OFFER)
        await session.commit()

        async with session_maker() as other:
            row = await asyncio.wait_for(run_service.lock_open_run(other, settings.world_id, RUN), timeout=5.0)
            await other.rollback()

        assert row is not None

    async def test_a_raising_fold_is_logged_and_unwound_by_the_savepoint(
        self,
        session: AsyncSession,
        session_maker: async_sessionmaker[AsyncSession],
        actor: str,
        monkeypatch: pytest.MonkeyPatch,
        service_logs: list[logging.LogRecord],
    ) -> None:
        await seed_run(session, RUN, [actor], deepest_floor=3, skill_xp={actor: _state(earned=9)})
        await skill_xp_service.open_offer(session, actor, OFFER)
        stamped = (await _stored(session_maker, actor))["offer"]

        def broken(*_args: object) -> None:
            message = "boom"
            raise RuntimeError(message)

        monkeypatch.setattr(skill_xp_track, "consume", broken)

        assert await skill_xp_service.consume_offer(session, actor, OFFER) is None
        await session.commit()

        state = await _stored(session_maker, actor)
        assert (state["earned"], state["ordinal"], state["offer"]) == (9, 1, stamped)
        (failed,) = logged_named(service_logs, skill_xp_service.SKILL_XP_CONSUME_FAILED)
        assert failed.levelno == logging.ERROR
        assert failed.__dict__["error_type"] == "RuntimeError"
        assert failed.__dict__["stage"] == "consume"
        assert not _names(service_logs, actor)

    async def test_a_consumed_log_names_the_body_by_pseudonym(
        self, session: AsyncSession, actor: str, service_logs: list[logging.LogRecord]
    ) -> None:
        await seed_run(session, RUN, [actor], deepest_floor=3, skill_xp={actor: _state(earned=9)})
        await skill_xp_service.open_offer(session, actor, OFFER)

        consumed = await skill_xp_service.consume_offer(session, actor, OFFER)
        await session.commit()
        assert consumed is not None
        skill_xp_service.log_consumed(consumed)

        (line,) = logged_named(service_logs, skill_xp_service.SKILL_XP_CONSUMED)
        fields = line.__dict__
        assert fields["offer_id"] == OFFER
        assert fields["run"] == RUN
        assert fields["taken"] == fields["required"] == _required(1, 3)
        assert (fields["earned"], fields["ordinal"]) == (9 - _required(1, 3), 2)
        assert not _names(service_logs, actor)
