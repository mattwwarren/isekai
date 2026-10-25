"""The world's answer, derived at a wipe and stored with the turn (RFC 0013 A4, #802).

Proposal D-ANSWER and D-KILLS, not yet in ARCHITECTURE.md. The first
``death`` close of a run turns the wheel (``floors.turn.turn_world``), and the
unconditional answer settlement derives the answer from the dead run's
``weighted_kills`` (``floors.answer``) and stores it in ``world_record.moves``
tagged with the new rotation, inside the close's own transaction, behind one
savepoint with the catch outside it. A ``returned`` close, a replay and a
command turn store nothing. No model is ever asked (D-LLM): the answer is
derived independently of ``ISEKAI_ROTATION_MOVES`` and the live-mode gate.

Real Postgres. Single wipes close through ``die`` in this test's world;
multi-wipe chains turn a ``unique_world`` through ``touched_record``, which
calls the same ``turn_world`` with a run.
"""

from __future__ import annotations

import json
import logging
from collections.abc import Awaitable, Callable

import pytest
import sqlalchemy as sa
from sqlalchemy import func, select
from sqlalchemy.exc import DBAPIError
from sqlalchemy.ext.asyncio import AsyncSession, async_sessionmaker

from isekai_oracle.contract.common import ActorKind, DamageType, Verb
from isekai_oracle.contract.floor import ATTRIBUTE_SCALE_MAX, Floor
from isekai_oracle.contract.link_report import RunEndReason
from isekai_oracle.contract.rotation import Answer, Rotation
from isekai_oracle.core.config import settings
from isekai_oracle.core.logging import get_logging_context
from isekai_oracle.domain.run_record import Fact, RunRecord, VerbUsed
from isekai_oracle.floors import answer as answer_module
from isekai_oracle.floors import service as floor_service
from isekai_oracle.floors import stat_block, turn
from isekai_oracle.floors.document import build_remembered_floor_document
from isekai_oracle.floors.personas import MintContext
from isekai_oracle.floors.rotation_moves import NO_MOVES, FloorMoves, StoredMoves, dump_moves, load_moves
from isekai_oracle.models.activity_log import ActivityLog
from isekai_oracle.models.generation_job import GenerationJobKind
from isekai_oracle.models.model_call import ModelCall
from isekai_oracle.services import generation_job_service, run_service
from isekai_oracle.tests.helpers.invention import StubClient, generation_jobs_of_kind
from isekai_oracle.tests.helpers.logs import (
    capture_logs,
    logged_events,
    logged_extra_fields,
    logged_named,
    logged_number,
    logged_text,
)
from isekai_oracle.tests.helpers.run_records import fold_facts, weighted_kill
from isekai_oracle.tests.integration.support.floors import floor_row
from isekai_oracle.tests.integration.support.runs import (
    KILLER,
    die,
    run_ended_payload,
    run_row,
    seed_run,
    touched_record,
)
from isekai_oracle.tests.integration.support.wheel import commit_world_record, unique_world, world_record_row

WORLD = settings.world_id
RUN = "run:wiped"

STORED_FIELDS = {"verb", "attribute", "strength", "damage_type", "carried", "rotation", "world", "run"}
FAILED_FIELDS = {"world", "rotation", "run", "error_type"}
UNREADABLE_FIELDS = {"world", "rotation", "run", "error_count"}


def _answer(verb: str = "strike", strength: int = 3, damage_type: str | None = None) -> Answer:
    document: dict[str, object] = {"op": "answer", "verb": verb, "attribute": "con", "strength": strength}
    if damage_type is not None:
        document["damage_type"] = damage_type
    return Answer.model_validate(document)


def _record(*facts: list[Fact]) -> RunRecord:
    return fold_facts(fact for group in facts for fact in group)


CORE_FACTS: list[Fact] = [
    *weighted_kill(1, Verb.STRIKE, "shock", overkill=2.5),
    *weighted_kill(1, Verb.BLOCK, overkill=1.5),
]
CORE = fold_facts(CORE_FACTS)
"""Strike 2.5 of 4.0 (share 0.625, strength 2), typed shock 2.5 of 4.0 (0.625, typed): ``strike / con / 2 / shock``."""

CORE_ANSWER = _answer(strength=2, damage_type="shock")

STAIR: list[Fact] = [VerbUsed(floor=floor, verb=Verb.PERSUADE, break_state=None) for floor in (1, 2)]
"""Floors the run entered, so the rotation job has a stair to grow from and a floor of rotation one reads a record."""


async def _stored(session_maker: async_sessionmaker[AsyncSession], world: str = WORLD) -> StoredMoves | None:
    row = await world_record_row(session_maker, world)
    if row is None or row.moves is None:
        return None
    return load_moves(row.moves)


async def _close(session: AsyncSession, run: str, reason: RunEndReason = "death") -> run_service.CloseOutcome:
    """``run``'s ``run_ended`` in this test's world: what ``die`` sends, for a close ``die`` cannot make."""
    return await run_service.close_run(session, WORLD, run_ended_payload(run, reason=reason))


def _forbid_model_clients(monkeypatch: pytest.MonkeyPatch) -> list[str]:
    """Replace both default model clients with ones that record and refuse being built: no answer asks a model."""
    asked: list[str] = []

    def refused(name: str) -> Callable[[], StubClient]:
        def build() -> StubClient:
            asked.append(name)
            message = f"{name} must not be built while deriving an answer"
            raise AssertionError(message)

        return build

    monkeypatch.setattr(generation_job_service, "default_model_client", refused("default_model_client"))
    monkeypatch.setattr(
        generation_job_service, "default_rotation_model_client", refused("default_rotation_model_client")
    )
    return asked


async def _count(session: AsyncSession, model: type[ModelCall]) -> int:
    return int((await session.execute(select(func.count()).select_from(model))).scalar_one())


def _assert_context_spread(record: logging.LogRecord) -> None:
    assert set(get_logging_context()) <= set(record.__dict__)


class TestTheDeathCloseStoresTheAnswer:
    async def test_kills_store_exactly_one_answer_tagged_with_the_new_rotation(
        self, session: AsyncSession, session_maker: async_sessionmaker[AsyncSession]
    ) -> None:
        await die(session, RUN, record=CORE)

        assert await _stored(session_maker) == StoredMoves(rotation=1, moves=[CORE_ANSWER])
        assert await turn.stored_moves(session, WORLD, 1) == (CORE_ANSWER,)

    async def test_a_three_quarter_share_is_strength_three(
        self, session: AsyncSession, session_maker: async_sessionmaker[AsyncSession]
    ) -> None:
        record = _record(weighted_kill(1, Verb.STRIKE, overkill=3.0), weighted_kill(1, Verb.OBSERVE, overkill=1.0))

        await die(session, RUN, record=record)

        assert await turn.stored_moves(session, WORLD, 1) == (_answer(strength=3),)

    async def test_the_stored_value_is_the_contracts_json(
        self, session: AsyncSession, session_maker: async_sessionmaker[AsyncSession]
    ) -> None:
        await die(session, RUN, record=CORE)

        row = await world_record_row(session_maker, WORLD)
        assert row is not None
        assert row.moves is not None
        assert json.loads(row.moves) == {
            "rotation": 1,
            "moves": [{"op": "answer", "verb": "strike", "attribute": "con", "strength": 2, "damage_type": "shock"}],
        }


class TestClosesThatStoreNothing:
    async def test_a_returned_close_stores_nothing(
        self, session: AsyncSession, session_maker: async_sessionmaker[AsyncSession]
    ) -> None:
        await seed_run(session, RUN, [KILLER], record=CORE)

        await _close(session, RUN, reason="returned")

        assert await _stored(session_maker) is None

    async def test_a_replayed_close_stores_nothing_new_and_does_not_turn_again(
        self, session: AsyncSession, session_maker: async_sessionmaker[AsyncSession]
    ) -> None:
        await die(session, RUN, record=CORE)
        before = await world_record_row(session_maker, WORLD)
        assert before is not None

        replay = await _close(session, RUN)

        assert replay.closed is False
        after = await world_record_row(session_maker, WORLD)
        assert after is not None
        assert (after.rotation, after.moves) == (1, before.moves)

    async def test_a_death_with_no_kills_stores_nothing(
        self, session: AsyncSession, session_maker: async_sessionmaker[AsyncSession]
    ) -> None:
        await die(session, RUN, record=fold_facts(STAIR))

        row = await world_record_row(session_maker, WORLD)
        assert row is not None
        assert (row.rotation, row.moves) == (1, None)


class TestTheChain:
    async def test_an_unreinforced_answer_decays_one_step_per_wipe_and_drops_at_zero(
        self, session: AsyncSession, session_maker: async_sessionmaker[AsyncSession]
    ) -> None:
        world = unique_world("answer-decay")

        assert await touched_record(session, world=world, extra_facts=weighted_kill(1, Verb.STRIKE, "shock", 2.0)) == 1
        assert await _stored(session_maker, world) == StoredMoves(
            rotation=1, moves=[_answer(strength=3, damage_type="shock")]
        )

        assert await touched_record(session, world=world) == 2
        assert await _stored(session_maker, world) == StoredMoves(
            rotation=2, moves=[_answer(strength=2, damage_type="shock")]
        )

        assert await touched_record(session, world=world) == 3
        assert await _stored(session_maker, world) == StoredMoves(
            rotation=3, moves=[_answer(strength=1, damage_type="shock")]
        )

        assert await touched_record(session, world=world) == 4
        assert await turn.stored_moves(session, world, 4) is None

    @pytest.mark.parametrize(
        ("kills", "expected"),
        [
            pytest.param(
                [*weighted_kill(1, Verb.STRIKE, overkill=3.0), *weighted_kill(1, Verb.PERSUADE, overkill=2.0)],
                _answer(strength=2),
                id="same-verb-takes-its-fresh-strength",
            ),
            pytest.param(
                weighted_kill(1, Verb.STRIKE, overkill=2.0),
                _answer(strength=3),
                id="no-dominant-type-drops-the-carried-one",
            ),
            pytest.param(
                weighted_kill(1, Verb.BLOCK, "heat", overkill=2.0),
                _answer("block", 3, "heat"),
                id="another-verb-and-type-replace-it-whole",
            ),
        ],
    )
    async def test_a_fresh_derivation_replaces_the_carried_answer_whole(
        self,
        session: AsyncSession,
        session_maker: async_sessionmaker[AsyncSession],
        kills: list[Fact],
        expected: Answer,
    ) -> None:
        world = unique_world("answer-rederive")
        await touched_record(session, world=world, extra_facts=weighted_kill(1, Verb.STRIKE, "shock", 2.0))

        assert await touched_record(session, world=world, extra_facts=kills) == 2

        assert await _stored(session_maker, world) == StoredMoves(rotation=2, moves=[expected])


class TestNoModelIsAsked:
    async def test_the_answer_is_stored_with_both_gates_off_and_nothing_queued_or_called(
        self, session: AsyncSession, session_maker: async_sessionmaker[AsyncSession], monkeypatch: pytest.MonkeyPatch
    ) -> None:
        monkeypatch.setattr(settings, "rotation_moves", False)
        monkeypatch.setattr(settings, "oracle_model_mode", "recorded")
        asked = _forbid_model_clients(monkeypatch)

        await die(session, RUN, record=CORE)

        assert await turn.stored_moves(session, WORLD, 1) == (CORE_ANSWER,)
        assert await generation_jobs_of_kind(session, WORLD, GenerationJobKind.ROTATION) == []
        assert await generation_jobs_of_kind(session, WORLD, GenerationJobKind.ACCOUNT) == []
        assert await _count(session, ModelCall) == 0
        assert asked == []

    @pytest.mark.parametrize("rotation_moves", [False, True], ids=["moves-off", "moves-on"])
    @pytest.mark.parametrize("mode", ["recorded", "live"])
    async def test_the_answer_is_the_same_whatever_the_gates_say(
        self, session: AsyncSession, monkeypatch: pytest.MonkeyPatch, rotation_moves: bool, mode: str
    ) -> None:
        """The live and flag-on cells enqueue jobs that stay ``queued``: nothing here starts one."""
        monkeypatch.setattr(settings, "rotation_moves", rotation_moves)
        monkeypatch.setattr(settings, "oracle_model_mode", mode)
        asked = _forbid_model_clients(monkeypatch)

        await die(session, RUN, record=CORE)

        assert await turn.stored_moves(session, WORLD, 1) == (CORE_ANSWER,)
        assert asked == []


ROSTER_REPLY = json.dumps(
    {"moves": [{"op": "roster_mix", "floor": 1, "shift": 0.1}, {"op": "roster_mix", "floor": 2, "shift": -0.1}]}
)
"""Two offered moves that need no lineage: the whole move budget, beside the answer."""


class TestTheAnswerAndTheModelsMoves:
    async def test_the_models_two_moves_land_beside_the_answer_and_a_floor_applies_them(
        self, session: AsyncSession, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        monkeypatch.setattr(settings, "oracle_model_mode", "live")
        monkeypatch.setattr(settings, "rotation_moves", True)
        await die(session, RUN, record=_record(STAIR, CORE_FACTS))
        [job] = await generation_jobs_of_kind(session, WORLD, GenerationJobKind.ROTATION)
        client = StubClient(ROSTER_REPLY)

        await generation_job_service.run_generation_job(job.id, client)

        offered = Rotation.model_validate_json(ROSTER_REPLY).moves
        stored = await turn.stored_moves(session, WORLD, 1)
        assert stored == (*offered, CORE_ANSWER)
        assert client.calls == 1
        with capture_logs(floor_service.LOGGER, logging.INFO) as records:
            await floor_service.generate_floor(session, WORLD, 1, floor_service.seed_for_world(WORLD))
        assert "rotation_moves_unapplied" not in logged_events(records)
        assert "rotation_moves_applied" in logged_events(records)

    async def test_a_floor_under_an_answer_only_rotation_serves_with_no_unapplied_warning(
        self, session: AsyncSession
    ) -> None:
        """Floor 1, generated after the close; ``TestTheAnswerReachesFloorZero`` covers floor 0."""
        await die(session, RUN, record=_record(STAIR, CORE_FACTS))
        assert await turn.stored_moves(session, WORLD, 1) == (CORE_ANSWER,)

        with capture_logs(floor_service.LOGGER, logging.INFO) as records:
            document = await floor_service.generate_floor(session, WORLD, 1, floor_service.seed_for_world(WORLD))

        assert document.floor == 1
        assert "rotation_moves_unapplied" not in logged_events(records)


async def _expected_floor_zero(session: AsyncSession, moves: FloorMoves, *, stat_blocks: bool = True) -> Floor:
    """Floor 0 of rotation one as the close builds it, from the same builder, record and gate, with ``moves``.

    Module-local, like ``test_rotation_generation.py``'s ``_answered``: this
    one builds floor 0 of the suite's one world turned by ``die``, that one a
    deeper floor of a ``unique_world`` turned by ``touched_record``.
    """
    previous = await turn.previous_run(session, WORLD, 1)
    return build_remembered_floor_document(
        MintContext(0, floor_service.seed_for_rotation(floor_service.seed_for_world(WORLD), 1), 1, stat_blocks),
        WORLD,
        floor_service.default_persona_source(),
        previous,
        moves=moves,
    )


class TestTheAnswerReachesFloorZero:
    """RFC 0013 A5 (#803): the close stores the answer before it builds the next rotation's floor 0, which takes it.

    Under the producer gate only (R1): with ``ISEKAI_SPAWN_ATTRIBUTES`` off the
    floor is the one built with no moves at all.
    """

    @pytest.mark.usefixtures("spawn_attributes_on")
    async def test_floor_zero_carries_the_raised_attribute_and_resistance(
        self, session: AsyncSession, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        asked = _forbid_model_clients(monkeypatch)

        await die(session, RUN, record=_record(STAIR, CORE_FACTS))

        row = await floor_row(session, WORLD, 0, 1)
        assert row is not None
        floor_zero = Floor.model_validate(row.document)
        assert floor_zero == await _expected_floor_zero(session, FloorMoves(answer=CORE_ANSWER))
        assert floor_zero != await _expected_floor_zero(session, NO_MOVES)
        seed = floor_service.seed_for_rotation(floor_service.seed_for_world(WORLD), 1)
        hostiles = [spawn for spawn in floor_zero.spawns if spawn.actor_kind is ActorKind.HOSTILE]
        assert hostiles
        for spawn in hostiles:
            plain = stat_block.hostile_fields(seed, 0, spawn.room, spawn.archetype)
            assert spawn.attributes is not None
            assert spawn.resist is not None
            assert spawn.attributes.con == min(
                ATTRIBUTE_SCALE_MAX, plain["attributes"].con + stat_block.ANSWER_ATTRIBUTE_STEP * CORE_ANSWER.strength
            )
            assert (
                spawn.resist[DamageType.SHOCK]
                == plain.get("resist", {}).get(DamageType.SHOCK, 0.0)
                + stat_block.ANSWER_RESIST_STEP * CORE_ANSWER.strength
            )
        assert asked == []

    @pytest.mark.usefixtures("spawn_attributes_off")
    async def test_with_the_gate_off_floor_zero_is_the_floor_with_no_moves(
        self, session: AsyncSession, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        asked = _forbid_model_clients(monkeypatch)

        await die(session, RUN, record=_record(STAIR, CORE_FACTS))

        assert await turn.stored_moves(session, WORLD, 1) == (CORE_ANSWER,)
        row = await floor_row(session, WORLD, 0, 1)
        assert row is not None
        expected = await _expected_floor_zero(session, NO_MOVES, stat_blocks=False)
        assert row.document == expected.model_dump(mode="json")
        assert asked == []


async def _assert_close_committed(session: AsyncSession, session_maker: async_sessionmaker[AsyncSession]) -> None:
    """The wipe, the rotation raise and the audit row all committed, and nothing was stored."""
    row = await world_record_row(session_maker, WORLD)
    assert row is not None
    assert (row.rotation, row.turning, row.moves) == (1, False, None)
    run = await run_row(session_maker, RUN)
    assert run is not None
    assert run.ended_at is not None
    previous = await turn.previous_run(session, WORLD, 1)
    assert previous is not None
    assert previous.run_id == RUN


def _assert_failed_once(records: list[logging.LogRecord]) -> logging.LogRecord:
    assert logged_named(records, "world_answer_stored") == []
    [failed] = logged_named(records, "world_answer_failed")
    assert failed.levelno == logging.ERROR
    assert failed.exc_info is not None
    assert logged_extra_fields(failed) == FAILED_FIELDS
    assert logged_text(failed, "world") == WORLD
    assert logged_number(failed, "rotation") == 1
    assert logged_text(failed, "run") == RUN
    _assert_context_spread(failed)
    return failed


def _raising(*_args: object) -> object:
    message = "the answer step failed"
    raise RuntimeError(message)


async def _raising_store(*_args: object) -> bool:
    message = "the answer write failed"
    raise RuntimeError(message)


AsyncStep = Callable[..., Awaitable[object]]


def _poisoned(original: AsyncStep) -> AsyncStep:
    """``original`` after a real Postgres error on its session, which aborts a transaction no savepoint guards.

    Local to this suite: ``test_world_turn.py``'s ``_poisoning_insert`` does the same over the hook's view.
    """

    async def poisoned(session: AsyncSession, *args: object) -> object:
        await session.execute(sa.text("SELECT 1/0"))
        return await original(session, *args)

    return poisoned


class TestAFailedStepNeverCostsTheClose:
    async def test_a_derive_time_error_is_logged_and_the_close_commits(
        self, session: AsyncSession, session_maker: async_sessionmaker[AsyncSession], monkeypatch: pytest.MonkeyPatch
    ) -> None:
        monkeypatch.setattr(answer_module, "next_answer", _raising)

        with capture_logs(turn.LOGGER, logging.INFO) as records:
            await die(session, RUN, record=CORE)

        await _assert_close_committed(session, session_maker)
        failed = _assert_failed_once(records)
        assert logged_text(failed, "error_type") == "RuntimeError"

    async def test_a_write_time_error_is_logged_and_the_close_commits(
        self, session: AsyncSession, session_maker: async_sessionmaker[AsyncSession], monkeypatch: pytest.MonkeyPatch
    ) -> None:
        monkeypatch.setattr(turn, "_store_moves", _raising_store)

        with capture_logs(turn.LOGGER, logging.INFO) as records:
            await die(session, RUN, record=CORE)

        await _assert_close_committed(session, session_maker)
        assert logged_text(_assert_failed_once(records), "error_type") == "RuntimeError"

    @pytest.mark.parametrize("statement", ["_read_run_record", "stored_moves", "_store_moves"])
    async def test_a_failed_statement_in_any_read_or_the_write_rolls_back_alone(
        self,
        session: AsyncSession,
        session_maker: async_sessionmaker[AsyncSession],
        monkeypatch: pytest.MonkeyPatch,
        statement: str,
    ) -> None:
        """Every statement of the step sits in one savepoint: a SQL error in a read aborts nothing but the step."""
        original: AsyncStep = getattr(turn, statement)
        monkeypatch.setattr(turn, statement, _poisoned(original))

        with capture_logs(turn.LOGGER, logging.INFO) as records:
            await die(session, RUN, record=CORE)

        await _assert_close_committed(session, session_maker)
        failed = _assert_failed_once(records)
        assert failed.exc_info is not None
        assert isinstance(failed.exc_info[1], DBAPIError)
        assert logged_text(failed, "error_type") == type(failed.exc_info[1]).__name__


class TestAWriteThatDoesNotLand:
    async def test_a_compare_and_set_that_finds_no_row_stores_and_logs_nothing(
        self, session: AsyncSession, session_maker: async_sessionmaker[AsyncSession], monkeypatch: pytest.MonkeyPatch
    ) -> None:
        """Unreachable under the row lock ``turn_world``'s raise holds, and read as nothing stored if it ever were."""

        async def not_landed(*_args: object) -> bool:
            return False

        monkeypatch.setattr(turn, "_store_moves", not_landed)

        with capture_logs(turn.LOGGER, logging.INFO) as records:
            await die(session, RUN, record=CORE)

        await _assert_close_committed(session, session_maker)
        assert not {"world_answer_stored", "world_answer_failed"} & logged_events(records)


UNREADABLE_RECORD = {"v": 1, "floors": "SENTINEL-not-a-mapping", "rites": {}, "bravest": {}}
"""A stored record ``run_record.load`` refuses; its text must never reach a log line."""


class TestAnUnreadableRecord:
    async def test_it_preserves_the_previous_answer_without_writing_a_new_rotation(
        self, session: AsyncSession, session_maker: async_sessionmaker[AsyncSession]
    ) -> None:
        await die(session, "run:first", record=_record(weighted_kill(1, Verb.STRIKE, "shock", 2.0)))

        with capture_logs(turn.LOGGER, logging.INFO) as records:
            await seed_run(session, RUN, [KILLER], record=UNREADABLE_RECORD)
            await _close(session, RUN)

        assert await _stored(session_maker) == StoredMoves(
            rotation=1, moves=[_answer(strength=3, damage_type="shock")]
        )
        [unreadable] = logged_named(records, "world_answer_record_unreadable")
        assert unreadable.levelno == logging.WARNING
        assert logged_extra_fields(unreadable) == UNREADABLE_FIELDS
        assert logged_text(unreadable, "world") == WORLD
        assert logged_number(unreadable, "rotation") == 2
        assert logged_text(unreadable, "run") == RUN
        assert logged_number(unreadable, "error_count") >= 1
        _assert_context_spread(unreadable)
        assert all("SENTINEL-not-a-mapping" not in str(record.__dict__) for record in records)
        [failed] = logged_named(records, "world_answer_failed")
        assert failed.__dict__["error_type"] == "UnreadableRunRecordError"
        audits = (
            (
                await session.execute(
                    select(ActivityLog).where(ActivityLog.resource_type == turn.ANSWER_SETTLEMENT_RESOURCE_TYPE)
                )
            )
            .scalars()
            .all()
        )
        assert len(audits) == 2
        assert audits[-1].details["reason"] == "unreadable_record"
        assert audits[-1].details["before"] == _answer(strength=3, damage_type="shock").model_dump(mode="json")
        assert audits[-1].details["after"] is None


class TestTheLogs:
    async def test_a_stored_answer_is_logged_after_the_commit_with_enums_ints_and_a_bool(
        self, session: AsyncSession
    ) -> None:
        with capture_logs(turn.LOGGER, logging.INFO) as records:
            await die(session, RUN, record=CORE)

        [stored] = logged_named(records, "world_answer_stored")
        assert stored.levelno == logging.INFO
        assert logged_extra_fields(stored) == STORED_FIELDS
        _assert_context_spread(stored)
        assert (logged_text(stored, "verb"), logged_text(stored, "attribute")) == ("strike", "con")
        assert logged_number(stored, "strength") == 2
        assert logged_text(stored, "damage_type") == "shock"
        assert stored.__dict__["carried"] is False
        assert logged_number(stored, "rotation") == 1
        assert (logged_text(stored, "world"), logged_text(stored, "run")) == (WORLD, RUN)
        audits = (
            (
                await session.execute(
                    select(ActivityLog).where(ActivityLog.resource_type == turn.ANSWER_SETTLEMENT_RESOURCE_TYPE)
                )
            )
            .scalars()
            .all()
        )
        assert len(audits) == 1
        assert audits[0].details == {
            "operation": turn.OPERATION_ANSWER_SETTLEMENT,
            "world": WORLD,
            "rotation": 1,
            "run": RUN,
            "carried": False,
            "reason": "derived",
            "before": None,
            "after": CORE_ANSWER.model_dump(mode="json"),
            "timestamp": audits[0].details["timestamp"],
        }
        messages = [record.getMessage() for record in records]
        assert messages.index("world_turned") < messages.index("world_answer_stored")

    async def test_an_untyped_answer_logs_its_damage_type_as_none(self, session: AsyncSession) -> None:
        with capture_logs(turn.LOGGER, logging.INFO) as records:
            await die(session, RUN, record=_record(weighted_kill(1, Verb.STRIKE, overkill=2.0)))

        [stored] = logged_named(records, "world_answer_stored")
        assert stored.__dict__["damage_type"] is None

    async def test_answer_retirement_audits_an_explicit_null_after_state(self, session: AsyncSession) -> None:
        await die(session, "run:first", record=CORE)
        await die(session, "run:second", record=fold_facts(STAIR))

        await die(session, "run:third", record=fold_facts(STAIR))

        audits = (
            (
                await session.execute(
                    select(ActivityLog).where(ActivityLog.resource_type == turn.ANSWER_SETTLEMENT_RESOURCE_TYPE)
                )
            )
            .scalars()
            .all()
        )
        assert audits[-1].details["reason"] == "strength_exhaustion"
        assert audits[-1].details["before"] == _answer(strength=1, damage_type="shock").model_dump(mode="json")
        assert audits[-1].details["after"] is None

    async def test_a_turn_that_stores_nothing_logs_no_answer(self, session: AsyncSession) -> None:
        with capture_logs(turn.LOGGER, logging.INFO) as records:
            await die(session, RUN, record=fold_facts(STAIR))

        assert not {"world_answer_stored", "world_answer_failed", "world_answer_record_unreadable"} & logged_events(
            records
        )


class TestTurnsWithoutARun:
    async def test_a_command_turn_neither_derives_nor_carries(
        self, session: AsyncSession, session_maker: async_sessionmaker[AsyncSession]
    ) -> None:
        await commit_world_record(session_maker, WORLD, rotation=1, moves=StoredMoves(rotation=1, moves=[CORE_ANSWER]))

        await turn.turn_world(session, WORLD)
        await session.commit()

        row = await world_record_row(session_maker, WORLD)
        assert row is not None
        assert (row.rotation, row.moves) == (2, dump_moves(1, [CORE_ANSWER]))
        assert await turn.stored_moves(session, WORLD, 2) is None

    async def test_a_run_with_no_row_reads_as_no_record_quietly(
        self, session: AsyncSession, session_maker: async_sessionmaker[AsyncSession]
    ) -> None:
        with capture_logs(turn.LOGGER, logging.DEBUG) as records:
            outcome = await turn.turn_world(session, WORLD, source=turn.SOURCE_RUN_ENDED, run="run:missing")
            await session.commit()

        assert outcome.answer is None
        assert await _stored(session_maker) is None
        assert records == []


class TestReset:
    async def test_reset_clears_the_answer_and_the_next_death_starts_a_fresh_chain(
        self, session: AsyncSession, session_maker: async_sessionmaker[AsyncSession]
    ) -> None:
        await die(session, "run:first", record=CORE)
        await turn.reset_world(session, WORLD)
        await session.commit()
        assert await _stored(session_maker) is None

        await die(session, "run:second", record=fold_facts(STAIR))

        row = await world_record_row(session_maker, WORLD)
        assert row is not None
        assert (row.rotation, row.moves) == (1, None)

        await die(session, "run:third", record=_record(weighted_kill(1, Verb.SPRINT, overkill=1.0)))

        assert await _stored(session_maker) == StoredMoves(rotation=2, moves=[_answer("sprint", 3)])
