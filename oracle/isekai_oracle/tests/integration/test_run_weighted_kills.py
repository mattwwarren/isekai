"""A player's kill, folded into the run's record by overkill weight under a claim (RFC 0013 A3, D-KILLS).

A ``death`` frame already feeds the record a persona killed or a bravest
bested (``fold_death``), set-valued facts a resend rewrites identically. Its
weight is a counted fact, so ``fold_kill`` claims the frame's own
``"death_kill"`` replay key in ``ingested_event`` inside the fold's
transaction, after locking the run row: a resend loses the claim, rolls back
and adds nothing. Only a player's kills of non-player bodies weigh anything.
The pure fold, its caps and its builder are
``tests/unit/domain/test_run_record_weighted_kills.py``'s.
"""

from __future__ import annotations

import asyncio
import json
import logging
from collections.abc import AsyncIterator, Callable
from dataclasses import replace

import pytest
from pydantic import JsonValue
from sqlalchemy.ext.asyncio import AsyncSession, async_sessionmaker

from isekai_oracle.contract.common import Verb
from isekai_oracle.contract.link_death import DeathPayload
from isekai_oracle.core.config import settings
from isekai_oracle.domain import run_record
from isekai_oracle.domain.run_record import Fact, RunRecord, VerbUsed
from isekai_oracle.floors import turn
from isekai_oracle.motifs.run_summary import record_section
from isekai_oracle.services import backfill_service, run_service, taunt_service
from isekai_oracle.tests.helpers.contract_fixtures import link_message_fixture, payload_of
from isekai_oracle.tests.helpers.logs import logged_named, logged_text
from isekai_oracle.tests.helpers.run_records import fold_facts
from isekai_oracle.tests.integration.support.credit import committed_claim
from isekai_oracle.tests.integration.support.link_frames import hello_frame
from isekai_oracle.tests.integration.support.link_socket import LinkSocket, _acked, _send_all
from isekai_oracle.tests.integration.support.runs import run_ended_payload, run_row, seed_run, stored_record
from isekai_oracle.tests.integration.support.wheel import stair_section

WORLD = settings.world_id
PLAYER = "player:1"
"""The golden overkill frames' killer (``70``-``72``)."""

RUN_A = "run:a"
PERSONA_VICTIM = "npc:persona:3:0"
BRAVEST_VICTIM = "enemy:miniboss:event:5:0"

UNTYPED = "70_death_overkill_untyped.json"
TYPED = "71_death_overkill_typed.json"
EXACT = "72_death_overkill_exact.json"


@pytest.fixture(autouse=True)
async def drained_death_jobs() -> AsyncIterator[None]:
    """A persona's death schedules a backfill, and any death may schedule a taunt: finish them inside the test."""
    yield
    await taunt_service.drain_jobs()
    await backfill_service.drain_jobs()


def _frame(name: str, *, seq: int | None = None, **payload: JsonValue) -> dict[str, JsonValue]:
    """A golden overkill ``death`` frame, its ``seq`` and any payload key overridden."""
    frame = link_message_fixture("valid", name)
    body = payload_of(frame)
    body.update(payload)
    frame["payload"] = body
    if seq is not None:
        frame["seq"] = seq
    return frame


def _payload(frame: dict[str, JsonValue]) -> DeathPayload:
    return DeathPayload.model_validate(payload_of(frame))


def _kill_key(frame: dict[str, JsonValue]) -> str:
    """The kill's replay key the link builds for ``frame``, spelled out so a change to it is a visible test change."""
    payload = payload_of(frame)
    epoch = [payload["epoch"]] if "epoch" in payload else []
    return json.dumps(
        [
            "death_kill",
            WORLD,
            payload["actor"],
            payload["floor"],
            payload["killer"],
            payload["t_ms"],
            frame["seq"],
            *epoch,
        ]
    )


async def _unchanged(session_maker: async_sessionmaker[AsyncSession], frame: dict[str, JsonValue]) -> None:
    """``RUN_A`` holds no kill weight and the frame's kill key was never claimed."""
    assert "weighted_kills" not in await stored_record(session_maker, RUN_A)
    assert not await committed_claim(session_maker, _kill_key(frame))


class TestCounting:
    async def test_a_typed_kill_bound_by_a_hello_weighs_its_verb_and_type_and_is_claimed(
        self, open_link: Callable[..., LinkSocket], session_maker: async_sessionmaker[AsyncSession]
    ) -> None:
        frame = _frame(TYPED)

        async with open_link() as socket:
            assert await socket.accepted()
            await socket.send(hello_frame(1, actors=[PLAYER], run=RUN_A))
            assert (await socket.receive_json())["type"] == "hello"
            ack = await _acked(socket, frame)

        assert ack["payload"]["seq"] == frame["seq"]
        assert (await stored_record(session_maker, RUN_A))["weighted_kills"] == {
            "3": {"verbs": {"strike": 2.5}, "types": {"heat": 2.5}}
        }
        assert await committed_claim(session_maker, _kill_key(frame))

    @pytest.mark.parametrize(
        ("frame", "expected"),
        [
            (_frame(EXACT), {"3": {"verbs": {"strike": 1.0}, "types": {}}}),
            (_frame(UNTYPED), {"3": {"verbs": {"strike": 4.2}, "types": {}}}),
            (_frame(EXACT, overkill=9.0), {"3": {"verbs": {"strike": 5.0}, "types": {}}}),
        ],
    )
    async def test_every_counted_kill_adds_its_capped_overkill(
        self,
        open_link: Callable[..., LinkSocket],
        session: AsyncSession,
        session_maker: async_sessionmaker[AsyncSession],
        frame: dict[str, JsonValue],
        expected: dict[str, JsonValue],
    ) -> None:
        await seed_run(session, RUN_A, [PLAYER])

        await _send_all(open_link, [frame])

        assert (await stored_record(session_maker, RUN_A))["weighted_kills"] == expected
        assert await committed_claim(session_maker, _kill_key(frame))

    async def test_another_seq_or_moment_is_another_kill(
        self,
        open_link: Callable[..., LinkSocket],
        session: AsyncSession,
        session_maker: async_sessionmaker[AsyncSession],
    ) -> None:
        await seed_run(session, RUN_A, [PLAYER])
        frames = [_frame(EXACT, seq=12), _frame(EXACT, seq=13), _frame(EXACT, seq=14, t_ms=400_000)]

        await _send_all(open_link, frames)

        assert (await stored_record(session_maker, RUN_A))["weighted_kills"] == {
            "3": {"verbs": {"strike": 3.0}, "types": {}}
        }
        for frame in frames:
            assert await committed_claim(session_maker, _kill_key(frame))


class TestReplay:
    async def test_a_resend_adds_nothing_on_the_same_socket_or_after_a_reconnect(
        self,
        open_link: Callable[..., LinkSocket],
        session: AsyncSession,
        session_maker: async_sessionmaker[AsyncSession],
        run_logs: list[logging.LogRecord],
    ) -> None:
        await seed_run(session, RUN_A, [PLAYER])
        frame = _frame(TYPED)

        await _send_all(open_link, [frame, frame])
        await _send_all(open_link, [frame])

        assert (await stored_record(session_maker, RUN_A))["weighted_kills"] == {
            "3": {"verbs": {"strike": 2.5}, "types": {"heat": 2.5}}
        }
        replayed = logged_named(run_logs, "run_kill_replayed")
        assert [logged_text(record, "replay_key") for record in replayed] == [_kill_key(frame)] * 2

    async def test_a_replay_logs_the_killer_as_its_actor_and_names_the_victim(
        self, session: AsyncSession, run_logs: list[logging.LogRecord]
    ) -> None:
        await seed_run(session, RUN_A, [PLAYER])
        frame = _frame(TYPED)

        await run_service.fold_kill(WORLD, _payload(frame), _kill_key(frame))
        assert logged_named(run_logs, "run_kill_replayed") == []
        await run_service.fold_kill(WORLD, _payload(frame), _kill_key(frame))

        [replayed] = logged_named(run_logs, "run_kill_replayed")
        assert replayed.levelno == logging.INFO
        assert logged_text(replayed, "world") == WORLD
        assert logged_text(replayed, "actor") == PLAYER
        assert logged_text(replayed, "victim") == PERSONA_VICTIM
        assert logged_text(replayed, "replay_key") == _kill_key(frame)

    async def test_two_racing_folds_of_one_frame_count_once(
        self, session: AsyncSession, session_maker: async_sessionmaker[AsyncSession]
    ) -> None:
        await seed_run(session, RUN_A, [PLAYER])
        frame = _frame(EXACT, overkill=2.0)

        await asyncio.gather(
            run_service.fold_kill(WORLD, _payload(frame), _kill_key(frame)),
            run_service.fold_kill(WORLD, _payload(frame), _kill_key(frame)),
        )

        assert (await stored_record(session_maker, RUN_A))["weighted_kills"] == {
            "3": {"verbs": {"strike": 2.0}, "types": {}}
        }
        assert await committed_claim(session_maker, _kill_key(frame))

    async def test_a_failed_fold_is_acked_logged_and_leaves_no_claim_so_a_resend_retries(
        self,
        open_link: Callable[..., LinkSocket],
        session: AsyncSession,
        session_maker: async_sessionmaker[AsyncSession],
        run_logs: list[logging.LogRecord],
        monkeypatch: pytest.MonkeyPatch,
    ) -> None:
        """An enemy victim, so ``fold_death`` builds no fact of its own and the one failure is the kill's."""
        await seed_run(session, RUN_A, [PLAYER])
        frame = _frame(EXACT)

        def explode(_record: RunRecord, _fact: Fact) -> None:
            msg = "the fold fell over"
            raise RuntimeError(msg)

        with monkeypatch.context() as patched:
            patched.setattr(run_record, "apply", explode)
            async with open_link() as socket:
                assert await socket.accepted()
                ack = await _acked(socket, frame)

        assert ack["payload"]["seq"] == frame["seq"]
        [failed] = logged_named(run_logs, "run_fold_failed")
        assert logged_text(failed, "run") == RUN_A
        await _unchanged(session_maker, frame)

        await _send_all(open_link, [frame])

        assert (await stored_record(session_maker, RUN_A))["weighted_kills"] == {
            "3": {"verbs": {"strike": 1.0}, "types": {}}
        }
        assert await committed_claim(session_maker, _kill_key(frame))


class TestWhatIsNotCounted:
    async def test_a_death_without_its_figures_adds_nothing_and_claims_nothing(
        self,
        open_link: Callable[..., LinkSocket],
        session: AsyncSession,
        session_maker: async_sessionmaker[AsyncSession],
    ) -> None:
        """A game from before RFC 0013 sends neither figure: a counted base with both removed."""
        await seed_run(session, RUN_A, [PLAYER])
        frame = _frame(EXACT)
        body = payload_of(frame)
        del body["overkill"], body["verb"]
        frame["payload"] = body

        await _send_all(open_link, [frame])

        await _unchanged(session_maker, frame)

    @pytest.mark.parametrize(
        ("killer", "victim"),
        [
            # A player's death after a downing (fixture 30's shape): the run's close, not a kill.
            ("npc:persona:3:0", PLAYER),
            ("player:2", PLAYER),
            ("enemy:husk:1", "enemy:hollow-3"),
            ("npc:persona:3:0", "enemy:hollow-3"),
            ("hazard:heat", "enemy:hollow-3"),
        ],
    )
    async def test_nobody_but_a_player_killing_a_non_player_weighs_the_record(
        self,
        open_link: Callable[..., LinkSocket],
        session: AsyncSession,
        session_maker: async_sessionmaker[AsyncSession],
        killer: str,
        victim: str,
    ) -> None:
        await seed_run(session, RUN_A, [PLAYER, "player:2"])
        frame = _frame(EXACT, killer=killer, actor=victim)

        await _send_all(open_link, [frame])

        await _unchanged(session_maker, frame)

    async def test_with_no_open_run_nothing_is_folded_or_claimed(
        self,
        open_link: Callable[..., LinkSocket],
        session_maker: async_sessionmaker[AsyncSession],
        run_logs: list[logging.LogRecord],
    ) -> None:
        frame = _frame(EXACT)

        await _send_all(open_link, [frame])

        [skipped] = logged_named(run_logs, "run_fold_skipped")
        assert logged_text(skipped, "why") == run_service.SKIPPED_NO_OPEN_RUN
        assert not await committed_claim(session_maker, _kill_key(frame))
        assert await run_row(session_maker, RUN_A) is None


class TestTheBravest:
    async def test_a_bravest_killed_by_a_player_is_bested_and_weighed_and_a_replay_changes_neither(
        self,
        open_link: Callable[..., LinkSocket],
        session: AsyncSession,
        session_maker: async_sessionmaker[AsyncSession],
    ) -> None:
        await seed_run(session, RUN_A, [PLAYER])
        frame = _frame(TYPED, actor=BRAVEST_VICTIM, floor=5)

        await _send_all(open_link, [frame])
        first = await stored_record(session_maker, RUN_A)
        await _send_all(open_link, [frame])

        assert first["bravest"] == {"event:5:0": {"floor": 5, "name": None, "paths": [run_record.PATH_KILL]}}
        assert first["weighted_kills"] == {"5": {"verbs": {"strike": 2.5}, "types": {"heat": 2.5}}}
        assert await stored_record(session_maker, RUN_A) == first


class TestTheNextRotation:
    async def test_the_stair_section_after_a_death_close_is_the_one_without_the_kills(
        self, session: AsyncSession, session_maker: async_sessionmaker[AsyncSession]
    ) -> None:
        """D-MEMORY: the record keeps the weights for A4, and the prompt a turn job carries never sees them."""
        facts: list[Fact] = [VerbUsed(floor=3, verb=Verb.STRIKE, break_state=None)]
        await seed_run(session, RUN_A, [PLAYER], record=fold_facts(facts))
        frame = _frame(TYPED)
        await run_service.fold_kill(WORLD, _payload(frame), _kill_key(frame))

        close = await run_service.close_run(session, WORLD, run_ended_payload(RUN_A, actors=[PLAYER]))
        previous = await turn.previous_run(session, WORLD, 1)

        assert close.rotation == 1
        assert previous is not None
        assert run_record.weighted_kills(previous.record) == {3: {"verbs": {"strike": 2.5}, "types": {"heat": 2.5}}}
        without_kills = run_record.load(
            {key: value for key, value in previous.record.items() if key != "weighted_kills"}
        )
        assert await stair_section(session, WORLD, 1) == record_section(replace(previous, record=without_kills))
        assert previous.has_facts is True
