"""The rotation grammar's stored moves reach a floor as it is generated (RFC 0010 A5, #533).

``generate_floor`` reads ``world_record.moves`` on a miss from rotation one,
rechecks them against the previous run's record (budget and lineage, failing
closed) and builds the floor with them; any error in applying them builds the
floor without them, and the serve never fails over it. Every move here is
stored directly with ``commit_world_record(moves=...)``, so the setting is left off: a
stored move applies whatever ``ISEKAI_ROTATION_MOVES`` says, because the
setting gates only the producer.
"""

from __future__ import annotations

import json
import logging
from collections.abc import Sequence
from dataclasses import dataclass
from types import ModuleType
from typing import NoReturn

import pytest
from pydantic import JsonValue
from sqlalchemy.ext.asyncio import AsyncSession, async_sessionmaker

from isekai_oracle.contract.common import ATTRIBUTES, ActorKind, DamageType
from isekai_oracle.contract.floor import Ambient, Floor, Spawn
from isekai_oracle.contract.rotation import Answer, StoredRotation
from isekai_oracle.core.config import settings
from isekai_oracle.domain.run_record import Fact, PersonaKilled
from isekai_oracle.floors import curves, encounters, personas, roster, turn
from isekai_oracle.floors import service as floor_service
from isekai_oracle.floors.document import build_floor_document, build_remembered_floor_document
from isekai_oracle.floors.rotation_moves import NO_MOVES, FloorMoves, StoredMoves, floor_moves
from isekai_oracle.floors.service import (
    default_persona_source,
    generate_floor,
    seed_for_rotation,
    seed_for_world,
)
from isekai_oracle.models.generation_job import GenerationJobKind
from isekai_oracle.tests.helpers.invention import generation_jobs_of_kind
from isekai_oracle.tests.helpers.logs import (
    capture_logs,
    logged_events,
    logged_extra_fields,
    logged_named,
    logged_number,
    logged_text,
)
from isekai_oracle.tests.helpers.persona_allotment import LEGACY_KIN_HEADROOM
from isekai_oracle.tests.helpers.run_records import shaped
from isekai_oracle.tests.integration.support.floors import floor_row
from isekai_oracle.tests.integration.support.runs import touched_record
from isekai_oracle.tests.integration.support.wheel import (
    commit_world_record,
    turn_and_commit,
    unique_world,
    world_record_row,
)

FLOOR = 3
MARA = "Mara"
SENTINEL = "SENTINEL-rotation-application"

ROSTER: dict[str, JsonValue] = {"op": "roster_mix", "floor": FLOOR, "shift": 0.2}
STANDING: dict[str, JsonValue] = {"op": "add_standing", "floor": FLOOR, "lineage": MARA}

LEAN: dict[str, JsonValue] = {
    "op": "lean",
    "floor": FLOOR,
    "ambient": {"damage_type": "heat", "intensity": 20},
    "resilience": 30,
}
SHAPED_FACTS: tuple[Fact, ...] = (*shaped(FLOOR, "heat", times=2), *shaped(FLOOR + 1, "chill"))
"""What a shaped world's previous run shaped: floor 3 by heat and floor 4 by chill (RFC 0012 proposal D-LEAN)."""

ANSWER: dict[str, JsonValue] = {
    "op": "answer",
    "verb": "strike",
    "attribute": "con",
    "strength": 3,
    "damage_type": "heat",
}
"""A stored answer (RFC 0013 A4) at full strength and typed: a con raise and a heat raise once A5 applies it."""
ANSWER_MOVE = Answer.model_validate(ANSWER)

ANSWER_FIELDS = {"answer_strength", "answer_attribute", "answer_damage_type"}
"""The world's answer on both moves logs (RFC 0013 A5): an int and two enum values, ``None`` where none applied."""
APPLIED_FIELDS = {
    "world",
    "floor",
    "rotation",
    "shift",
    "extra_personas",
    "kin_dropped",
    "ambient_type",
    "ambient_intensity",
    "resilience",
    *ANSWER_FIELDS,
}
UNAPPLIED_FIELDS = {"world", "floor", "rotation", "reason", "move_count", "error_type", *ANSWER_FIELDS}


def _stored(rotation: int, *moves: dict[str, JsonValue]) -> StoredMoves:
    return StoredMoves(rotation=rotation, moves=StoredRotation.model_validate({"moves": list(moves)}).moves)


async def _turned(session: AsyncSession, prefix: str, extra_facts: Sequence[Fact] = ()) -> str:
    """A world turned to rotation one by a death whose record shows Mara killed on floor 3, plus ``extra_facts``."""
    world = unique_world(prefix)
    assert await touched_record(session, FLOOR, world=world, killed=MARA, extra_facts=extra_facts) == 1
    return world


async def _built(
    session: AsyncSession, world: str, moves: FloorMoves, rotation: int = 1, *, stat_blocks: bool = False
) -> Floor:
    """The floor ``generate_floor`` builds with ``moves``, from the same builder, the same record and the same gate."""
    previous = await turn.previous_run(session, world, rotation)
    return build_remembered_floor_document(
        personas.MintContext(FLOOR, seed_for_rotation(seed_for_world(world), rotation), rotation, stat_blocks),
        world,
        default_persona_source(),
        previous,
        moves=moves,
    )


async def _plain(session: AsyncSession, world: str, rotation: int = 1, *, stat_blocks: bool = False) -> Floor:
    """The floor ``generate_floor`` builds with no moves at all, gate off unless ``stat_blocks``."""
    return await _built(session, world, NO_MOVES, rotation, stat_blocks=stat_blocks)


async def _answered(session: AsyncSession, world: str, answer: Answer, rotation: int = 1) -> Floor:
    """The floor ``generate_floor`` builds under ``answer`` alone, gate on (RFC 0013 A5).

    Module-local, like ``_plain``, rather than shared with ``test_run_answer.py``'s
    ``_expected_floor_zero``: this one builds ``FLOOR`` of a ``unique_world``
    turned by ``touched_record``, that one floor 0 of the suite's one world
    turned by a death close.
    """
    return await _built(session, world, FloorMoves(answer=answer), rotation, stat_blocks=True)


async def _generate(session: AsyncSession, world: str) -> Floor:
    return await generate_floor(session, world, FLOOR, seed_for_world(world))


def _hostile_total(document: Floor) -> int:
    return sum(spawn.count for spawn in document.spawns if spawn.actor_kind is ActorKind.HOSTILE)


def _round_half_up(value: float) -> int:
    return int(value + 0.5)


def _assert_unapplied(records: list[logging.LogRecord], reason: str, move_count: int) -> logging.LogRecord:
    [unapplied] = logged_named(records, "rotation_moves_unapplied")
    assert unapplied.levelno == logging.WARNING
    assert logged_extra_fields(unapplied) == UNAPPLIED_FIELDS
    assert logged_text(unapplied, "reason") == reason
    assert logged_number(unapplied, "move_count") == move_count
    assert logged_number(unapplied, "floor") == FLOOR
    assert logged_number(unapplied, "rotation") == 1
    assert logged_named(records, "rotation_moves_applied") == []
    return unapplied


class TestStoredMovesApply:
    async def test_a_roster_mix_and_an_add_standing_reach_the_floor(
        self, session: AsyncSession, session_maker: async_sessionmaker[AsyncSession]
    ) -> None:
        world = await _turned(session, "grown")
        await commit_world_record(session_maker, world, rotation=1, moves=_stored(1, ROSTER, STANDING))
        plain = await _plain(session, world)

        with capture_logs(floor_service.LOGGER, logging.INFO) as records:
            grown = await _generate(session, world)

        assert _hostile_total(grown) == _round_half_up(_hostile_total(plain) * 1.2)
        assert len(grown.personas) == len(plain.personas) + 1
        extra = grown.personas[-1]
        assert extra.lineage == MARA
        assert extra.id == f"persona:r1:{FLOOR}:{len(plain.personas)}"
        assert extra.name != MARA
        assert extra.name not in {persona.name for persona in plain.personas}
        assert grown.personas[: len(plain.personas)] == plain.personas
        [applied] = logged_named(records, "rotation_moves_applied")
        assert applied.levelno == logging.INFO
        assert logged_extra_fields(applied) == APPLIED_FIELDS
        assert logged_text(applied, "world") == world
        assert logged_number(applied, "floor") == FLOOR
        assert logged_number(applied, "rotation") == 1
        assert logged_number(applied, "shift") == pytest.approx(0.2)
        assert logged_number(applied, "extra_personas") == 1
        assert applied.__dict__["ambient_type"] is None
        assert applied.__dict__["ambient_intensity"] is None
        assert applied.__dict__["resilience"] is None
        assert "rotation_moves_unapplied" not in logged_events(records)

    async def test_the_stored_floor_carries_the_moves_and_a_second_read_serves_it(
        self, session: AsyncSession, session_maker: async_sessionmaker[AsyncSession]
    ) -> None:
        world = await _turned(session, "grown-stored")
        await commit_world_record(session_maker, world, rotation=1, moves=_stored(1, STANDING))

        first = await _generate(session, world)
        again = await _generate(session, world)

        assert again == first
        row = await floor_row(session, world, FLOOR, 1)
        assert row is not None
        assert Floor.model_validate(row.document) == first
        assert first.personas[-1].lineage == MARA

    async def test_with_the_setting_off_a_stored_move_applies_and_a_turn_enqueues_no_rotation_job(
        self,
        session: AsyncSession,
        session_maker: async_sessionmaker[AsyncSession],
        monkeypatch: pytest.MonkeyPatch,
    ) -> None:
        monkeypatch.setattr(settings, "oracle_model_mode", "live")
        assert settings.rotation_moves is False
        world = await _turned(session, "setting-off")
        await commit_world_record(session_maker, world, rotation=1, moves=_stored(1, STANDING))

        grown = await _generate(session, world)

        assert grown.personas[-1].lineage == MARA
        assert await generation_jobs_of_kind(session, world, GenerationJobKind.ROTATION) == []

    async def test_persona_jobs_enqueue_for_the_extra_persona_under_the_live_gate(
        self,
        session: AsyncSession,
        session_maker: async_sessionmaker[AsyncSession],
        monkeypatch: pytest.MonkeyPatch,
    ) -> None:
        monkeypatch.setattr(settings, "oracle_model_mode", "live")
        world = await _turned(session, "grown-jobs")
        await commit_world_record(session_maker, world, rotation=1, moves=_stored(1, STANDING))

        grown = await _generate(session, world)

        jobs = await generation_jobs_of_kind(session, world, GenerationJobKind.PERSONA)
        extra = grown.personas[-1]
        assert extra.lineage == MARA
        assert {job.subject for job in jobs} == {persona.id for persona in grown.personas}
        assert extra.id in {job.subject for job in jobs}


class TestStoredMovesFailClosed:
    async def test_an_unknown_lineage_applies_none_of_the_list(
        self, session: AsyncSession, session_maker: async_sessionmaker[AsyncSession]
    ) -> None:
        world = await _turned(session, "stranger")
        stranger = {**STANDING, "lineage": "Oreni"}
        await commit_world_record(session_maker, world, rotation=1, moves=_stored(1, ROSTER, stranger))

        with capture_logs(floor_service.LOGGER, logging.INFO) as records:
            document = await _generate(session, world)

        assert document == await _plain(session, world)
        unapplied = _assert_unapplied(records, "unknown_lineage", 2)
        assert unapplied.__dict__["error_type"] is None

    async def test_a_stored_list_over_the_budget_applies_none(
        self, session: AsyncSession, session_maker: async_sessionmaker[AsyncSession]
    ) -> None:
        """R6a: the stored shape holds any number of moves; the recheck enforces the budget."""
        world = await _turned(session, "over-budget")
        await commit_world_record(session_maker, world, rotation=1, moves=_stored(1, ROSTER, ROSTER, STANDING))

        with capture_logs(floor_service.LOGGER, logging.INFO) as records:
            document = await _generate(session, world)

        assert document == await _plain(session, world)
        _assert_unapplied(records, "over_budget", 3)

    async def test_a_rotation_with_no_previous_run_applies_none(
        self, session: AsyncSession, session_maker: async_sessionmaker[AsyncSession]
    ) -> None:
        """R6b: a command turn names no run, so there is no record to recheck against."""
        world = unique_world("no-previous")
        await turn_and_commit(session_maker, world)
        await commit_world_record(session_maker, world, rotation=1, moves=_stored(1, ROSTER))

        with capture_logs(floor_service.LOGGER, logging.INFO) as records:
            document = await _generate(session, world)

        assert document == await _plain(session, world)
        _assert_unapplied(records, "no_previous_run", 1)

    @pytest.mark.parametrize("stored", ["the stair grew", json.dumps({"rotation": 1, "moves": None})])
    async def test_unreadable_moves_apply_nothing(
        self, session: AsyncSession, session_maker: async_sessionmaker[AsyncSession], stored: str
    ) -> None:
        world = await _turned(session, "unreadable")
        await commit_world_record(session_maker, world, rotation=1, moves=stored)

        with capture_logs(floor_service.LOGGER, logging.INFO) as records:
            document = await _generate(session, world)

        assert document == await _plain(session, world)
        assert records == []

    async def test_moves_tagged_with_another_rotation_apply_nothing(
        self, session: AsyncSession, session_maker: async_sessionmaker[AsyncSession]
    ) -> None:
        world = await _turned(session, "stale")
        await commit_world_record(session_maker, world, rotation=1, moves=_stored(0, ROSTER, STANDING))

        with capture_logs(floor_service.LOGGER, logging.INFO) as records:
            document = await _generate(session, world)

        assert document == await _plain(session, world)
        assert records == []

    async def test_a_move_naming_an_already_stored_floor_leaves_it_untouched(
        self, session: AsyncSession, session_maker: async_sessionmaker[AsyncSession]
    ) -> None:
        world = await _turned(session, "already-stored")
        before = await _generate(session, world)
        await commit_world_record(session_maker, world, rotation=1, moves=_stored(1, ROSTER, STANDING))

        with capture_logs(floor_service.LOGGER, logging.INFO) as records:
            after = await _generate(session, world)

        assert after == before
        assert records == []

    async def test_rotation_zero_never_reads_moves(
        self, session: AsyncSession, session_maker: async_sessionmaker[AsyncSession]
    ) -> None:
        world = unique_world("rotation-zero")
        await commit_world_record(session_maker, world, rotation=0, moves=_stored(0, ROSTER))

        with capture_logs(floor_service.LOGGER, logging.INFO) as records:
            document = await _generate(session, world)

        seed = seed_for_world(world)
        assert document == build_floor_document(world, FLOOR, seed, default_persona_source(), 0)
        assert records == []


class TestAStoredLeanApplies:
    """D-LEAN (ARCHITECTURE.md): a lean reaches a floor only as it is generated."""

    async def test_a_lean_sets_the_floors_ambient_and_resilience(
        self, session: AsyncSession, session_maker: async_sessionmaker[AsyncSession]
    ) -> None:
        world = await _turned(session, "leaned", SHAPED_FACTS)
        await commit_world_record(session_maker, world, rotation=1, moves=_stored(1, LEAN))
        plain = await _plain(session, world)

        with capture_logs(floor_service.LOGGER, logging.INFO) as records:
            leaned = await _generate(session, world)

        assert leaned.ambient == Ambient(damage_type=DamageType.HEAT, intensity=20)
        assert leaned.resilience == 30
        assert leaned.model_copy(update={"ambient": None, "resilience": None}) == plain
        [applied] = logged_named(records, "rotation_moves_applied")
        assert logged_extra_fields(applied) == APPLIED_FIELDS
        assert logged_text(applied, "ambient_type") == "heat"
        assert logged_number(applied, "ambient_intensity") == 20
        assert logged_number(applied, "resilience") == 30
        assert logged_number(applied, "shift") == 0
        assert logged_number(applied, "extra_personas") == 0
        row = await floor_row(session, world, FLOOR, 1)
        assert row is not None
        assert row.document["ambient"] == {"damage_type": "heat", "intensity": 20}
        assert row.document["resilience"] == 30

    async def test_a_resilience_of_zero_is_stored_and_served(
        self, session: AsyncSession, session_maker: async_sessionmaker[AsyncSession]
    ) -> None:
        world = await _turned(session, "leaned-zero", SHAPED_FACTS)
        await commit_world_record(
            session_maker, world, rotation=1, moves=_stored(1, {"op": "lean", "floor": FLOOR, "resilience": 0})
        )

        leaned = await _generate(session, world)
        again = await _generate(session, world)

        assert leaned.resilience == 0
        assert leaned.ambient is None
        assert again == leaned
        row = await floor_row(session, world, FLOOR, 1)
        assert row is not None
        assert row.document["resilience"] == 0
        assert "ambient" not in row.document

    async def test_a_lean_on_an_already_stored_floor_leaves_it_and_a_later_floor_takes_it(
        self, session: AsyncSession, session_maker: async_sessionmaker[AsyncSession]
    ) -> None:
        world = await _turned(session, "leaned-late", SHAPED_FACTS)
        before = await _generate(session, world)
        stored_before = await floor_row(session, world, FLOOR, 1)
        assert stored_before is not None
        document_before = json.dumps(stored_before.document, sort_keys=True)
        later = {**LEAN, "floor": FLOOR + 1}
        await commit_world_record(session_maker, world, rotation=1, moves=_stored(1, LEAN, later))

        after = await _generate(session, world)
        deeper = await generate_floor(session, world, FLOOR + 1, seed_for_world(world))

        assert after == before
        assert "ambient" not in after.model_dump(mode="json")
        stored_after = await floor_row(session, world, FLOOR, 1)
        assert stored_after is not None
        assert json.dumps(stored_after.document, sort_keys=True) == document_before
        assert deeper.ambient == Ambient(damage_type=DamageType.HEAT, intensity=20)
        assert deeper.resilience == 30

    async def test_with_the_setting_off_a_stored_lean_applies(
        self,
        session: AsyncSession,
        session_maker: async_sessionmaker[AsyncSession],
        monkeypatch: pytest.MonkeyPatch,
    ) -> None:
        monkeypatch.setattr(settings, "oracle_model_mode", "live")
        assert settings.rotation_moves is False
        world = await _turned(session, "leaned-setting-off", SHAPED_FACTS)
        await commit_world_record(session_maker, world, rotation=1, moves=_stored(1, LEAN))

        leaned = await _generate(session, world)

        assert leaned.resilience == 30
        assert await generation_jobs_of_kind(session, world, GenerationJobKind.ROTATION) == []

    async def test_rotation_zero_never_reads_a_lean(
        self, session: AsyncSession, session_maker: async_sessionmaker[AsyncSession]
    ) -> None:
        world = unique_world("leaned-rotation-zero")
        await commit_world_record(session_maker, world, rotation=0, moves=_stored(0, LEAN))

        document = await _generate(session, world)

        assert document == build_floor_document(world, FLOOR, seed_for_world(world), default_persona_source(), 0)
        assert "ambient" not in document.model_dump(mode="json")


@dataclass(frozen=True, slots=True)
class _RefusedLean:
    """A stored list holding a lean the recheck refuses, the record it is checked against, and the reason logged."""

    extra_facts: tuple[Fact, ...]
    moves: tuple[dict[str, JsonValue], ...]
    reason: str


DARK_LEAN: dict[str, JsonValue] = {"op": "lean", "floor": FLOOR, "ambient": {"damage_type": "dark", "intensity": 5}}
SECOND_LEAN: dict[str, JsonValue] = {"op": "lean", "floor": FLOOR, "resilience": 5}


class TestAStoredLeanFailsClosed:
    """The stored path's recheck refuses what ``validate_reply`` would, and the floor is built without the moves."""

    @pytest.mark.parametrize(
        "refused",
        [
            _RefusedLean((), (LEAN,), "lean_floor_not_shaped"),
            _RefusedLean(tuple(shaped(1)), (LEAN,), "lean_floor_not_shaped"),
            _RefusedLean(SHAPED_FACTS, (DARK_LEAN,), "ambient_outside_vocabulary"),
            _RefusedLean(SHAPED_FACTS, (LEAN, SECOND_LEAN), "duplicate_lean"),
        ],
        ids=["unshaped-record", "unshaped-floor", "reserved-type", "duplicate"],
    )
    async def test_a_refused_lean_applies_none_of_the_list(
        self, session: AsyncSession, session_maker: async_sessionmaker[AsyncSession], refused: _RefusedLean
    ) -> None:
        world = await _turned(session, "lean-refused", refused.extra_facts)
        await commit_world_record(session_maker, world, rotation=1, moves=_stored(1, *refused.moves))

        with capture_logs(floor_service.LOGGER, logging.INFO) as records:
            document = await _generate(session, world)

        assert document == await _plain(session, world)
        assert "ambient" not in document.model_dump(mode="json")
        assert "resilience" not in document.model_dump(mode="json")
        unapplied = _assert_unapplied(records, refused.reason, len(refused.moves))
        assert unapplied.__dict__["error_type"] is None


def _raise(*_args: object, **_kwargs: object) -> NoReturn:
    raise ValueError(SENTINEL)


@dataclass(frozen=True, slots=True)
class _Breakage:
    """A stored move and the function its application reaches, replaced by one that raises."""

    move: dict[str, JsonValue]
    module: ModuleType
    function: str


class TestAnApplicationErrorNeverFailsTheServe:
    """R5: any error in applying stored moves builds the floor without them, logged with its class only."""

    @pytest.mark.parametrize(
        "breakage",
        [
            _Breakage(ROSTER, roster, "apply_roster_shift"),
            # Reached only for an extra persona on floor 3: no miniboss there names a bravest.
            _Breakage(STANDING, personas, "unused_persona_name"),
        ],
        ids=["roster-shift", "extra-persona"],
    )
    async def test_the_floor_is_served_without_the_moves(
        self,
        session: AsyncSession,
        session_maker: async_sessionmaker[AsyncSession],
        monkeypatch: pytest.MonkeyPatch,
        breakage: _Breakage,
    ) -> None:
        world = await _turned(session, "application-error")
        await commit_world_record(session_maker, world, rotation=1, moves=_stored(1, breakage.move))
        plain = await _plain(session, world)
        monkeypatch.setattr(breakage.module, breakage.function, _raise)

        with (
            capture_logs(floor_service.LOGGER, logging.INFO) as records,
            capture_logs(turn.LOGGER, logging.INFO) as turn_records,
        ):
            document = await _generate(session, world)

        assert document.model_dump(mode="json") == plain.model_dump(mode="json")
        unapplied = _assert_unapplied(records, "application_error", 1)
        assert logged_text(unapplied, "error_type") == "ValueError"
        assert unapplied.exc_info is None
        for record in records + turn_records:
            assert SENTINEL not in record.getMessage()
            assert SENTINEL not in repr(record.__dict__)
        row = await floor_row(session, world, FLOOR, 1)
        assert row is not None
        assert SENTINEL not in json.dumps(row.document)
        world_row = await world_record_row(session_maker, world)
        assert world_row is not None
        assert SENTINEL not in (world_row.moves or "")


def _assert_answer_logged(record: logging.LogRecord) -> None:
    """The answer's three log fields: an int and two enum values, never model text."""
    strength = record.__dict__["answer_strength"]
    attribute = record.__dict__["answer_attribute"]
    damage_type = record.__dict__["answer_damage_type"]
    assert type(strength) is int
    assert strength == ANSWER_MOVE.strength
    assert type(attribute) is str
    assert attribute == "con"
    assert attribute in ATTRIBUTES
    assert type(damage_type) is str
    assert damage_type == DamageType.HEAT.value
    assert SENTINEL not in repr(record.__dict__)


def _assert_no_answer_logged(record: logging.LogRecord) -> None:
    assert {field: record.__dict__[field] for field in ANSWER_FIELDS} == dict.fromkeys(ANSWER_FIELDS)


def _bodies(document: dict[str, object]) -> list[dict[str, object]]:
    """Every spawn, persona and the boss of a stored document: where a block would sit."""
    spawns = document["spawns"]
    people = document["personas"]
    assert isinstance(spawns, list)
    assert isinstance(people, list)
    boss = document.get("boss")
    return [*spawns, *people, *([boss] if isinstance(boss, dict) else [])]


@pytest.mark.usefixtures("spawn_attributes_on")
class TestStoredAnswerApplies:
    """RFC 0013 A5 (#803): a stored answer reaches a floor as it is generated, independent of the recheck."""

    async def test_an_answer_only_store_builds_the_answered_floor(
        self, session: AsyncSession, session_maker: async_sessionmaker[AsyncSession]
    ) -> None:
        world = await _turned(session, "answered")
        await commit_world_record(session_maker, world, rotation=1, moves=_stored(1, ANSWER))

        with capture_logs(floor_service.LOGGER, logging.INFO) as records:
            answered = await _generate(session, world)
        again = await _generate(session, world)

        assert answered == await _answered(session, world, ANSWER_MOVE)
        assert answered != await _plain(session, world, stat_blocks=True)
        assert all(
            spawn.resist is not None and DamageType.HEAT in spawn.resist
            for spawn in answered.spawns
            if spawn.actor_kind is ActorKind.HOSTILE
        )
        row = await floor_row(session, world, FLOOR, 1)
        assert row is not None
        assert Floor.model_validate(row.document) == answered
        assert again == answered
        [applied] = logged_named(records, "rotation_moves_applied")
        assert logged_extra_fields(applied) == APPLIED_FIELDS
        assert logged_number(applied, "shift") == 0.0
        assert logged_number(applied, "extra_personas") == 0
        _assert_answer_logged(applied)
        assert "rotation_moves_unapplied" not in logged_events(records)

    async def test_an_answer_beside_a_roster_mix_and_an_add_standing_applies_all_three(
        self, session: AsyncSession, session_maker: async_sessionmaker[AsyncSession]
    ) -> None:
        world = await _turned(session, "answered-grown")
        stored = _stored(1, ROSTER, STANDING, ANSWER)
        await commit_world_record(session_maker, world, rotation=1, moves=stored)

        with capture_logs(floor_service.LOGGER, logging.INFO) as records:
            grown = await _generate(session, world)

        assert grown == await _built(
            session, world, floor_moves(stored.moves, FLOOR, kin_headroom=LEGACY_KIN_HEADROOM), stat_blocks=True
        )
        assert grown.personas[-1].lineage == MARA
        answered = await _answered(session, world, ANSWER_MOVE)
        assert _hostile_total(grown) == _round_half_up(_hostile_total(answered) * 1.2)
        [applied] = logged_named(records, "rotation_moves_applied")
        assert logged_number(applied, "shift") == pytest.approx(0.2)
        assert logged_number(applied, "extra_personas") == 1
        _assert_answer_logged(applied)

    async def test_a_refused_list_keeps_the_answer(
        self, session: AsyncSession, session_maker: async_sessionmaker[AsyncSession]
    ) -> None:
        world = await _turned(session, "answered-stranger")
        stranger = {**STANDING, "lineage": "Oreni"}
        await commit_world_record(session_maker, world, rotation=1, moves=_stored(1, ROSTER, stranger, ANSWER))

        with capture_logs(floor_service.LOGGER, logging.INFO) as records:
            document = await _generate(session, world)

        assert document == await _answered(session, world, ANSWER_MOVE)
        assert document != await _plain(session, world, stat_blocks=True)
        unapplied = _assert_unapplied(records, "unknown_lineage", 3)
        assert unapplied.__dict__["error_type"] is None
        _assert_answer_logged(unapplied)

    async def test_a_list_over_the_budget_keeps_the_answer(
        self, session: AsyncSession, session_maker: async_sessionmaker[AsyncSession]
    ) -> None:
        world = await _turned(session, "answered-over-budget")
        await commit_world_record(session_maker, world, rotation=1, moves=_stored(1, ROSTER, ROSTER, STANDING, ANSWER))

        with capture_logs(floor_service.LOGGER, logging.INFO) as records:
            document = await _generate(session, world)

        assert document == await _answered(session, world, ANSWER_MOVE)
        _assert_answer_logged(_assert_unapplied(records, "over_budget", 4))

    async def test_a_rotation_with_no_previous_run_keeps_the_answer(
        self, session: AsyncSession, session_maker: async_sessionmaker[AsyncSession]
    ) -> None:
        world = unique_world("answered-no-previous")
        await turn_and_commit(session_maker, world)
        await commit_world_record(session_maker, world, rotation=1, moves=_stored(1, ROSTER, ANSWER))

        with capture_logs(floor_service.LOGGER, logging.INFO) as records:
            document = await _generate(session, world)

        assert document == await _answered(session, world, ANSWER_MOVE)
        _assert_answer_logged(_assert_unapplied(records, "no_previous_run", 2))

    async def test_an_answer_never_edits_an_already_stored_floor(
        self, session: AsyncSession, session_maker: async_sessionmaker[AsyncSession]
    ) -> None:
        """D-FLOOR: the answer acts at generation time only."""
        world = await _turned(session, "answered-already-stored")
        before = await _generate(session, world)
        stored_before = await floor_row(session, world, FLOOR, 1)
        assert stored_before is not None
        document_before = json.dumps(stored_before.document, sort_keys=True)
        await commit_world_record(session_maker, world, rotation=1, moves=_stored(1, ROSTER, STANDING, ANSWER))

        with capture_logs(floor_service.LOGGER, logging.INFO) as records:
            after = await _generate(session, world)

        assert after == before
        assert records == []
        stored_after = await floor_row(session, world, FLOOR, 1)
        assert stored_after is not None
        assert json.dumps(stored_after.document, sort_keys=True) == document_before

    async def test_rotation_zero_never_reads_an_answer(
        self, session: AsyncSession, session_maker: async_sessionmaker[AsyncSession]
    ) -> None:
        world = unique_world("answered-rotation-zero")
        await commit_world_record(session_maker, world, rotation=0, moves=_stored(0, ROSTER, ANSWER))

        with capture_logs(floor_service.LOGGER, logging.INFO) as records:
            document = await _generate(session, world)

        seed = seed_for_world(world)
        assert document == build_floor_document(world, FLOOR, seed, default_persona_source(), 0, stat_blocks=True)
        assert records == []

    async def test_an_application_error_drops_the_answer_with_the_moves(
        self,
        session: AsyncSession,
        session_maker: async_sessionmaker[AsyncSession],
        monkeypatch: pytest.MonkeyPatch,
    ) -> None:
        """R5: the rebuild has no moves at all, so the answer goes with them and is logged as none."""
        world = await _turned(session, "answered-application-error")
        await commit_world_record(session_maker, world, rotation=1, moves=_stored(1, ROSTER, ANSWER))
        plain = await _plain(session, world, stat_blocks=True)
        monkeypatch.setattr(roster, "apply_roster_shift", _raise)

        with capture_logs(floor_service.LOGGER, logging.INFO) as records:
            document = await _generate(session, world)

        assert document.model_dump(mode="json") == plain.model_dump(mode="json")
        unapplied = _assert_unapplied(records, "application_error", 2)
        assert logged_text(unapplied, "error_type") == "ValueError"
        _assert_no_answer_logged(unapplied)


@pytest.mark.usefixtures("spawn_attributes_off")
class TestAnAnswerNeedsTheGate:
    """R1: with ``ISEKAI_SPAWN_ATTRIBUTES`` off no part of a stored answer applies, and the floor is byte-identical.

    ``spawn_attributes_off`` is requested explicitly, so this pin survives a
    later removal of the autouse one.
    """

    async def test_an_answer_only_store_builds_the_plain_floor_and_logs_nothing(
        self, session: AsyncSession, session_maker: async_sessionmaker[AsyncSession]
    ) -> None:
        world = await _turned(session, "answer-gate-off")
        await commit_world_record(session_maker, world, rotation=1, moves=_stored(1, ANSWER))

        with capture_logs(floor_service.LOGGER, logging.INFO) as records:
            document = await _generate(session, world)

        plain = await _plain(session, world)
        assert document.model_dump(mode="json") == plain.model_dump(mode="json")
        assert records == []
        row = await floor_row(session, world, FLOOR, 1)
        assert row is not None
        assert all("attributes" not in body and "resist" not in body for body in _bodies(row.document))

    async def test_an_answer_beside_a_roster_mix_applies_only_the_mix(
        self, session: AsyncSession, session_maker: async_sessionmaker[AsyncSession]
    ) -> None:
        world = await _turned(session, "answer-gate-off-grown")
        await commit_world_record(session_maker, world, rotation=1, moves=_stored(1, ROSTER, ANSWER))

        with capture_logs(floor_service.LOGGER, logging.INFO) as records:
            document = await _generate(session, world)

        expected = await _built(
            session, world, floor_moves(_stored(1, ROSTER).moves, FLOOR, kin_headroom=LEGACY_KIN_HEADROOM)
        )
        assert document.model_dump(mode="json") == expected.model_dump(mode="json")
        [applied] = logged_named(records, "rotation_moves_applied")
        assert logged_extra_fields(applied) == APPLIED_FIELDS
        assert logged_number(applied, "shift") == pytest.approx(0.2)
        _assert_no_answer_logged(applied)
        row = await floor_row(session, world, FLOOR, 1)
        assert row is not None
        assert all("attributes" not in body and "resist" not in body for body in _bodies(row.document))


KIN_FLOOR = 7
WREN = "Wren"
WREN_KILLED: tuple[Fact, ...] = (
    PersonaKilled(floor=KIN_FLOOR, persona_id=f"persona:{KIN_FLOOR}:0", name=WREN, killer="Old Tam"),
)
"""A second death in the admitting run's record: Wren killed on floor 7, so an ``add_standing`` there is valid."""
WREN_STANDING: dict[str, JsonValue] = {"op": "add_standing", "floor": KIN_FLOOR, "lineage": WREN}
DECADE_ZERO = range(curves.DECADE_FLOORS)


def _world_with_base(count: int) -> str:
    """A world whose rotation one draws exactly ``count`` base personas in decade 0 (pure arithmetic over names).

    Tables are truncated per test, so a fixed name is safe to reuse.
    """
    for index in range(1_000):
        name = f"kin-{count}-{index}"
        if len(curves.persona_floors(seed_for_world(name, 1), 1, 0)) == count:
            return name
    pytest.fail(f"no world name drew {count} base personas in rotation one's decade 0")


async def _admitted(session: AsyncSession, count: int, extra_facts: Sequence[Fact] = ()) -> str:
    """A ``count``-base world turned by a run that reached floor 11 and shows Mara killed on floor 3."""
    world = _world_with_base(count)
    assert await touched_record(session, FLOOR, 11, world=world, killed=MARA, extra_facts=extra_facts) == 1
    return world


async def _generate_floor(session: AsyncSession, world: str, floor: int) -> Floor:
    return await generate_floor(session, world, floor, seed_for_world(world))


def _kin(document: Floor) -> list[str]:
    return [persona.lineage for persona in document.personas if persona.lineage is not None]


def _kin_dropped(records: list[logging.LogRecord]) -> int:
    return sum(int(logged_number(record, "kin_dropped")) for record in logged_named(records, "rotation_moves_applied"))


@pytest.mark.usefixtures("real_persona_allotment")
class TestKinSpendFromTheDecadeBudget:
    """RFC 0019 A1 at the service: ``_build_with_moves`` spends kin from the decade's headroom under the unlock.

    The autouse legacy patches bypass the gate, so only these cases, on the real
    allotment, catch a regression in how generation wires the headroom.
    """

    async def test_a_full_decade_drops_the_kin_move_and_logs_kin_dropped(
        self, session: AsyncSession, session_maker: async_sessionmaker[AsyncSession]
    ) -> None:
        world = await _admitted(session, 2)
        await commit_world_record(session_maker, world, rotation=1, moves=_stored(1, STANDING))
        plain = await _plain(session, world)

        with capture_logs(floor_service.LOGGER, logging.INFO) as records:
            document = await _generate(session, world)

        assert _kin(document) == []
        assert document == plain
        [applied] = logged_named(records, "rotation_moves_applied")
        assert logged_extra_fields(applied) == APPLIED_FIELDS
        assert logged_number(applied, "extra_personas") == 0
        assert logged_number(applied, "kin_dropped") == 1

    async def test_an_admitting_rotation_with_room_keeps_the_kin(
        self, session: AsyncSession, session_maker: async_sessionmaker[AsyncSession]
    ) -> None:
        world = await _admitted(session, 0)
        await commit_world_record(session_maker, world, rotation=1, moves=_stored(1, STANDING))

        with capture_logs(floor_service.LOGGER, logging.INFO) as records:
            document = await _generate(session, world)

        assert _kin(document) == [MARA]
        [applied] = logged_named(records, "rotation_moves_applied")
        assert logged_number(applied, "extra_personas") == 1
        assert logged_number(applied, "kin_dropped") == 0

    async def test_a_rotation_that_admits_no_one_drops_every_kin_move(
        self, session: AsyncSession, session_maker: async_sessionmaker[AsyncSession]
    ) -> None:
        world = await _turned(session, "kin-shut")
        await commit_world_record(session_maker, world, rotation=1, moves=_stored(1, STANDING))

        with capture_logs(floor_service.LOGGER, logging.INFO) as records:
            decade = [await _generate_floor(session, world, floor) for floor in DECADE_ZERO]

        assert sum(len(document.personas) for document in decade) == 0
        assert _kin_dropped(records) == 1

    @pytest.mark.parametrize("base", [0, 1, 2])
    async def test_an_admitting_decade_never_exceeds_two_whatever_the_base_draw(
        self, session: AsyncSession, session_maker: async_sessionmaker[AsyncSession], base: int
    ) -> None:
        world = await _admitted(session, base, WREN_KILLED)
        await commit_world_record(session_maker, world, rotation=1, moves=_stored(1, STANDING, WREN_STANDING))

        with capture_logs(floor_service.LOGGER, logging.INFO) as records:
            decade = [await _generate_floor(session, world, floor) for floor in reversed(DECADE_ZERO)]

        assert sum(len(document.personas) for document in decade) == curves.PERSONAS_PER_DECADE_MAX
        kept = [lineage for document in reversed(decade) for lineage in _kin(document)]
        assert kept == [MARA, WREN][: curves.PERSONAS_PER_DECADE_MAX - base]
        assert _kin_dropped(records) == base

    async def test_two_kin_on_one_floor_with_one_left_keep_the_first(
        self, session: AsyncSession, session_maker: async_sessionmaker[AsyncSession]
    ) -> None:
        wren_here = (PersonaKilled(floor=FLOOR, persona_id=f"persona:{FLOOR}:1", name=WREN, killer="Old Tam"),)
        world = await _admitted(session, 1, wren_here)
        await commit_world_record(
            session_maker, world, rotation=1, moves=_stored(1, STANDING, {**STANDING, "lineage": WREN})
        )

        with capture_logs(floor_service.LOGGER, logging.INFO) as records:
            document = await _generate(session, world)

        assert _kin(document) == [MARA]
        [applied] = logged_named(records, "rotation_moves_applied")
        assert logged_number(applied, "kin_dropped") == 1


DEEP_FLOOR = 61
"""A floor whose 24 rooms hold 168 points: above its own pool of 142, below that pool raised by a quarter (178)."""


def _mix(floor: int, shift: float) -> dict[str, JsonValue]:
    return {"op": "roster_mix", "floor": floor, "shift": shift}


@pytest.mark.usefixtures("floor_points_on")
class TestFloorPoints:
    """RFC 0021 A2: under the point pool a ``roster_mix`` scales the pool, and the logs speak of the scaled one."""

    @pytest.mark.parametrize(("shift", "total"), [(0.2, 31), (-0.2, 21), (0.25, 33), (-0.25, 20)])
    async def test_a_roster_mix_scales_the_pool(
        self, session: AsyncSession, session_maker: async_sessionmaker[AsyncSession], shift: float, total: int
    ) -> None:
        world = await _turned(session, "points-shift")
        await commit_world_record(session_maker, world, rotation=1, moves=_stored(1, _mix(FLOOR, shift)))

        with capture_logs(floor_service.LOGGER, logging.INFO) as records:
            document = await _generate(session, world)
            again = await _generate(session, world)

        assert document.point_total == total
        assert again == document
        row = await floor_row(session, world, FLOOR, 1)
        assert row is not None
        assert Floor.model_validate(row.document) == document
        [applied] = records
        assert applied.getMessage() == "rotation_moves_applied"
        assert logged_extra_fields(applied) == APPLIED_FIELDS
        assert logged_number(applied, "shift") == pytest.approx(shift)

    async def test_what_a_raised_pool_could_not_place_is_logged_against_it(
        self, session: AsyncSession, session_maker: async_sessionmaker[AsyncSession]
    ) -> None:
        world = await _turned(session, "points-raised-deep")
        await commit_world_record(session_maker, world, rotation=1, moves=_stored(1, _mix(DEEP_FLOOR, 0.25)))

        with capture_logs(floor_service.LOGGER, logging.INFO) as records:
            await _generate_floor(session, world, DEEP_FLOOR)
            await _generate_floor(session, world, DEEP_FLOOR)

        [unplaced] = logged_named(records, "floor_points_unplaced")
        assert [logged_number(unplaced, field) for field in ("pool", "placed", "unplaced")] == [178, 168, 10]

    async def test_a_lowered_pool_placed_whole_logs_nothing_unplaced(
        self, session: AsyncSession, session_maker: async_sessionmaker[AsyncSession]
    ) -> None:
        """The 107 placed are the whole lowered pool, though fewer than the floor's own 142."""
        world = await _turned(session, "points-lowered-deep")
        await commit_world_record(session_maker, world, rotation=1, moves=_stored(1, _mix(DEEP_FLOOR, -0.25)))

        with capture_logs(floor_service.LOGGER, logging.INFO) as records:
            document = await _generate_floor(session, world, DEEP_FLOOR)

        assert document.point_total == 107
        assert logged_events(records) == {"rotation_moves_applied"}

    async def test_the_rebuild_after_an_application_error_spends_the_unshifted_pool(
        self,
        session: AsyncSession,
        session_maker: async_sessionmaker[AsyncSession],
        monkeypatch: pytest.MonkeyPatch,
    ) -> None:
        world = await _turned(session, "points-application-error")
        await commit_world_record(session_maker, world, rotation=1, moves=_stored(1, _mix(DEEP_FLOOR, 0.25)))
        generate_encounters = encounters.generate_encounters

        def _refuse_a_shift(
            floor: int, seed: int, rooms: Sequence[str], *, stat_blocks: bool = False, moves: FloorMoves = NO_MOVES
        ) -> list[Spawn]:
            if moves.shift:
                raise ValueError(SENTINEL)
            return generate_encounters(floor, seed, rooms, stat_blocks=stat_blocks, moves=moves)

        monkeypatch.setattr(encounters, "generate_encounters", _refuse_a_shift)

        with capture_logs(floor_service.LOGGER, logging.INFO) as records:
            document = await _generate_floor(session, world, DEEP_FLOOR)

        assert document.point_total == 142
        [unapplied] = records
        assert unapplied.getMessage() == "rotation_moves_unapplied"
        assert logged_text(unapplied, "reason") == "application_error"
        assert logged_text(unapplied, "error_type") == "ValueError"

    async def test_a_refused_list_spends_the_unshifted_pool(
        self, session: AsyncSession, session_maker: async_sessionmaker[AsyncSession]
    ) -> None:
        world = await _turned(session, "points-refused")
        stranger = {**STANDING, "lineage": "Oreni"}
        await commit_world_record(
            session_maker, world, rotation=1, moves=_stored(1, _mix(DEEP_FLOOR, -0.25), stranger)
        )

        with capture_logs(floor_service.LOGGER, logging.INFO) as records:
            document = await _generate_floor(session, world, DEEP_FLOOR)

        assert document.point_total == 142
        [unapplied] = records
        assert unapplied.getMessage() == "rotation_moves_unapplied"
        assert logged_text(unapplied, "reason") == "unknown_lineage"

    @pytest.mark.usefixtures("spawn_attributes_on")
    async def test_an_answer_beside_a_roster_mix_applies_both(
        self, session: AsyncSession, session_maker: async_sessionmaker[AsyncSession]
    ) -> None:
        world = await _turned(session, "points-answered")
        await commit_world_record(session_maker, world, rotation=1, moves=_stored(1, _mix(FLOOR, 0.25), ANSWER))

        with capture_logs(floor_service.LOGGER, logging.INFO) as records:
            document = await _generate(session, world)

        assert document.point_total == 33
        hostiles = [spawn for spawn in document.spawns if spawn.actor_kind is ActorKind.HOSTILE]
        assert all(spawn.resist is not None and DamageType.HEAT in spawn.resist for spawn in hostiles)
        [applied] = records
        assert logged_number(applied, "shift") == pytest.approx(0.25)
        _assert_answer_logged(applied)

    @pytest.mark.usefixtures("spawn_attributes_off")
    async def test_without_stat_blocks_the_mix_applies_and_the_answer_beside_it_does_not(
        self, session: AsyncSession, session_maker: async_sessionmaker[AsyncSession]
    ) -> None:
        world = await _turned(session, "points-answer-gate-off")
        await commit_world_record(session_maker, world, rotation=1, moves=_stored(1, _mix(FLOOR, 0.25), ANSWER))

        with capture_logs(floor_service.LOGGER, logging.INFO) as records:
            document = await _generate(session, world)

        seed = seed_for_rotation(seed_for_world(world), 1)
        mix_only = build_remembered_floor_document(
            personas.MintContext(FLOOR, seed, 1, floor_points=True),
            world,
            default_persona_source(),
            await turn.previous_run(session, world, 1),
            moves=FloorMoves(shift=0.25),
        )
        assert document == mix_only
        assert document.point_total == 33
        [applied] = records
        _assert_no_answer_logged(applied)

    async def test_a_move_without_a_shift_leaves_the_pool_alone(
        self, session: AsyncSession, session_maker: async_sessionmaker[AsyncSession]
    ) -> None:
        world = await _turned(session, "points-standing")
        await commit_world_record(session_maker, world, rotation=1, moves=_stored(1, STANDING))

        document = await _generate(session, world)

        assert document.personas[-1].lineage == MARA
        assert document.point_total == encounters.floor_pool(FLOOR)


async def test_with_the_pool_off_a_roster_mix_scales_the_packs(
    session: AsyncSession, session_maker: async_sessionmaker[AsyncSession]
) -> None:
    world = await _turned(session, "points-off-shift")
    await commit_world_record(session_maker, world, rotation=1, moves=_stored(1, ROSTER))
    plain = await _plain(session, world)

    with capture_logs(floor_service.LOGGER, logging.INFO) as records:
        document = await _generate(session, world)

    assert _hostile_total(document) == _round_half_up(_hostile_total(plain) * 1.2)
    assert logged_events(records) == {"rotation_moves_applied"}
