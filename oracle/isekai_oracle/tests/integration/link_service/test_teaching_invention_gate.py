"""Only a player body and the boss are taught a skill through the model (#869, R3).

A teaching's grantee is the body the event names as actor, and an enemy can
be one: it intimidates the nearest non-enemy peer on first aggro
(``game/actors/enemy_square.gd``), and breaking a persona that way is a
teaching event. ``maybe_enqueue_teaching`` refuses any grantee the allowlist
does not admit right after ``detect_taught_break``, before ``_claim_bested``,
so a refused teaching never consumes the once-per-body claim. The Chorus rite
is guarded by ``body_service.has_body`` before its own claim and is pinned
here unchanged.

Every job here is parked or the enqueue is a recorder, so no model runs (D-LLM).
Integration rather than unit because every step is a write:
``tests/unit/conftest`` refuses a database session.
"""

from __future__ import annotations

import logging
from uuid import UUID, uuid4

import pytest
from sqlalchemy.ext.asyncio import AsyncSession, async_sessionmaker

from isekai_oracle.contract.common import Outcome, SocialBreakState, Verb
from isekai_oracle.contract.event import Event
from isekai_oracle.contract.link_death import DeathPayload
from isekai_oracle.core.config import settings
from isekai_oracle.invention import service as invention_service
from isekai_oracle.invention.service import Teaching
from isekai_oracle.motifs.engine import MotifEngine
from isekai_oracle.services import invention_gate, link_service, rite_bank_service, teaching_service
from isekai_oracle.tests.helpers.events import make_ctx, make_event
from isekai_oracle.tests.helpers.invention_actors import (
    ADMITTED_ACTORS,
    ENEMY_ACTOR,
    OTHER_ENEMY_ACTOR,
    WIRE_REFUSED_ACTORS,
    WITHHELD_ACTOR_BY_KIND,
)
from isekai_oracle.tests.helpers.logs import capture_logs, logged_named, logged_text
from isekai_oracle.tests.integration.link_service.conftest import _bravest_break
from isekai_oracle.tests.integration.support.credit import _claims, committed_claim
from isekai_oracle.tests.integration.support.floors import (
    BRAVEST_ACTOR,
    BRAVEST_EVENT_ID,
    BRAVEST_FLOOR,
    floor_with_bravest,
)
from isekai_oracle.tests.integration.support.invention import _taught_jobs

pytestmark = pytest.mark.usefixtures("parked_invention_jobs")

PERSONA_TARGET = "npc:persona:3:0"
PERSONA_FLOOR = 3
REFUSED_IDS = [actor for _, actor in WIRE_REFUSED_ACTORS]

CHORUS_DIVERGENT_KILLER = "player:"
"""The one id the Chorus guard (``has_body``, a ``player:`` prefix test) admits and the allowlist refuses.

An empty peer part; the game never mints one (``floor_spawner.gd`` always
appends a peer id). Left out of the Chorus pin, which keeps the guard as it is.
"""


def _persona_break(actor: str, **overrides: object) -> Event:
    """A persona broken by ``actor``: a teaching event whose grantee is ``actor``."""
    fields: dict[str, object] = {
        "actor": actor,
        "verb": Verb.PERSUADE,
        "outcome": Outcome.SUCCESS,
        "target": PERSONA_TARGET,
        "ctx": make_ctx(floor=PERSONA_FLOOR, social_break=SocialBreakState.YIELD),
    }
    fields.update(overrides)
    return make_event(**fields)


def _bested_key(actor: str) -> str:
    """The once-per-body claim key of ``actor``'s body zero (a non-player reads ordinal 0 too)."""
    return teaching_service._bravest_bested_key(settings.world_id, actor, BRAVEST_EVENT_ID, 0)


def _gated(records: list[logging.LogRecord]) -> list[logging.LogRecord]:
    return logged_named(records, invention_gate.INVENTION_GATED)


@pytest.fixture
def taught(monkeypatch: pytest.MonkeyPatch) -> list[Teaching]:
    """Every ``Teaching`` handed to ``enqueue_taught``; no job is written."""
    recorded: list[Teaching] = []

    async def record_taught(_session: AsyncSession, teaching: Teaching) -> UUID:
        recorded.append(teaching)
        return uuid4()

    monkeypatch.setattr(invention_service, "enqueue_taught", record_taught)
    return recorded


class TestThePersonaPath:
    @pytest.mark.parametrize("actor", ADMITTED_ACTORS)
    async def test_a_player_or_the_boss_is_taught(
        self, session: AsyncSession, taught: list[Teaching], actor: str
    ) -> None:
        job_id = await teaching_service.maybe_enqueue_teaching(session, _persona_break(actor))

        assert job_id is not None
        assert [teaching.actor for teaching in taught] == [actor]

    @pytest.mark.parametrize(("kind", "actor"), WIRE_REFUSED_ACTORS)
    async def test_every_other_grantee_is_refused(
        self, session: AsyncSession, taught: list[Teaching], kind: str, actor: str
    ) -> None:
        with capture_logs(invention_gate.LOGGER, logging.INFO) as records:
            job_id = await teaching_service.maybe_enqueue_teaching(session, _persona_break(actor))

        assert job_id is None
        assert taught == []
        [gated] = _gated(records)
        assert logged_text(gated, "actor_kind") == kind


class TestTheBravestPath:
    @pytest.mark.parametrize("actor", ADMITTED_ACTORS)
    async def test_a_player_or_the_boss_takes_the_claim_and_is_taught(
        self, session: AsyncSession, session_maker: async_sessionmaker[AsyncSession], actor: str
    ) -> None:
        await floor_with_bravest(session, settings.world_id)

        job_id = await teaching_service.maybe_enqueue_teaching(session, _bravest_break(actor, SocialBreakState.YIELD))

        assert job_id is not None
        [job] = await _taught_jobs(session, actor)
        assert await committed_claim(session_maker, _bested_key(actor)) is True
        # RFC 0017 A5: a player's rite is banked for its next offer; the boss, which never asks for one, is not.
        if actor == "enemy:boss":
            assert job.offer_id is None
        else:
            assert job.offer_id is not None
            assert job.offer_id.startswith(rite_bank_service.BANK_PREFIX)

    @pytest.mark.parametrize("actor", REFUSED_IDS)
    async def test_a_refused_grantee_takes_no_claim_and_is_not_taught(
        self, session: AsyncSession, session_maker: async_sessionmaker[AsyncSession], actor: str
    ) -> None:
        await floor_with_bravest(session, settings.world_id)

        job_id = await teaching_service.maybe_enqueue_teaching(session, _bravest_break(actor, SocialBreakState.YIELD))

        assert job_id is None
        assert await _taught_jobs(session, actor) == []
        assert await committed_claim(session_maker, _bested_key(actor)) is False
        assert await _claims(session_maker) == 0

    async def test_a_refused_teaching_leaves_the_ledger_for_a_later_admitted_one(
        self, session: AsyncSession, session_maker: async_sessionmaker[AsyncSession]
    ) -> None:
        await floor_with_bravest(session, settings.world_id)

        refused = await teaching_service.maybe_enqueue_teaching(
            session, _bravest_break(ENEMY_ACTOR, SocialBreakState.YIELD)
        )
        assert refused is None
        assert await _claims(session_maker) == 0
        admitted = await teaching_service.maybe_enqueue_teaching(
            session, _bravest_break("player:1", SocialBreakState.YIELD)
        )

        assert admitted is not None
        assert len(await _taught_jobs(session, "player:1")) == 1
        assert await committed_claim(session_maker, _bested_key("player:1")) is True
        assert await _claims(session_maker) == 1


class TestTheTeachingGateLogsOncePerKind:
    async def test_two_enemies_log_one_record(self, session: AsyncSession, taught: list[Teaching]) -> None:
        with capture_logs(invention_gate.LOGGER, logging.INFO) as records:
            await teaching_service.maybe_enqueue_teaching(session, _persona_break(ENEMY_ACTOR))
            await teaching_service.maybe_enqueue_teaching(session, _persona_break(OTHER_ENEMY_ACTOR))

        assert taught == []
        [gated] = _gated(records)
        assert gated.levelno == logging.INFO
        assert logged_text(gated, "source") == invention_gate.SOURCE_TEACHING
        assert logged_text(gated, "actor") == ENEMY_ACTOR
        assert gated.__dict__["motif_id"] is None
        assert gated.__dict__["score"] is None
        assert logged_text(gated, "actor_kind") == "enemy"
        assert logged_text(gated, "reason") == invention_gate.REASON_ACTOR_KIND

    async def test_one_grantee_of_each_kind_logs_one_record_per_kind(
        self, session: AsyncSession, taught: list[Teaching]
    ) -> None:
        with capture_logs(invention_gate.LOGGER, logging.INFO) as records:
            for actor in [*WITHHELD_ACTOR_BY_KIND.values(), "actor:456"]:
                await teaching_service.maybe_enqueue_teaching(session, _persona_break(actor))

        assert taught == []
        assert sorted(logged_text(gated, "actor_kind") for gated in _gated(records)) == sorted(WITHHELD_ACTOR_BY_KIND)

    async def test_a_player_and_the_boss_log_nothing(self, session: AsyncSession, taught: list[Teaching]) -> None:
        with capture_logs(invention_gate.LOGGER, logging.INFO) as records:
            for actor in ADMITTED_ACTORS:
                await teaching_service.maybe_enqueue_teaching(session, _persona_break(actor))

        assert len(taught) == len(ADMITTED_ACTORS)
        assert _gated(records) == []

    async def test_a_reset_logs_the_kind_again(self, session: AsyncSession, taught: list[Teaching]) -> None:
        with capture_logs(invention_gate.LOGGER, logging.INFO) as records:
            await teaching_service.maybe_enqueue_teaching(session, _persona_break(ENEMY_ACTOR))
            link_service.reset()
            await teaching_service.maybe_enqueue_teaching(session, _persona_break(OTHER_ENEMY_ACTOR))

        assert taught == []
        assert [logged_text(gated, "actor") for gated in _gated(records)] == [ENEMY_ACTOR, OTHER_ENEMY_ACTOR]

    async def test_the_teaching_log_is_independent_of_the_crossing_log(
        self, session: AsyncSession, taught: list[Teaching]
    ) -> None:
        with capture_logs(invention_gate.LOGGER, logging.INFO) as records:
            invention_gate.log_withheld_once(
                invention_gate.SOURCE_CROSSING, "enemy", ENEMY_ACTOR, "crowd_intimidate", 7.0
            )
            await teaching_service.maybe_enqueue_teaching(session, _persona_break(ENEMY_ACTOR))

        assert taught == []
        assert [(logged_text(r, "source"), logged_text(r, "actor_kind")) for r in _gated(records)] == [
            (invention_gate.SOURCE_CROSSING, "enemy"),
            (invention_gate.SOURCE_TEACHING, "enemy"),
        ]


class TestOnlyARealTeachingBreakIsGated:
    @pytest.mark.parametrize(
        "event",
        [
            pytest.param(_persona_break(ENEMY_ACTOR, ctx=make_ctx(floor=PERSONA_FLOOR)), id="no_social_break"),
            pytest.param(
                _persona_break(ENEMY_ACTOR, verb=Verb.INTIMIDATE, target="player:1"), id="intimidating_the_player"
            ),
            pytest.param(_persona_break(ENEMY_ACTOR, outcome=Outcome.FAIL), id="a_failed_verb"),
        ],
    )
    async def test_an_enemy_event_that_teaches_nothing_is_not_logged(
        self, session: AsyncSession, taught: list[Teaching], event: Event
    ) -> None:
        with capture_logs(invention_gate.LOGGER, logging.INFO) as records:
            job_id = await teaching_service.maybe_enqueue_teaching(session, event)

        assert job_id is None
        assert taught == []
        assert _gated(records) == []


class TestTheChorusGuardIsUnchanged:
    """The Chorus path's own ``has_body`` guard runs before its claim; it needs no gate of its own."""

    @pytest.mark.parametrize(
        "killer", [actor for actor in REFUSED_IDS if actor != CHORUS_DIVERGENT_KILLER] + ["enemy:boss"]
    )
    async def test_a_killer_that_is_no_player_body_is_taught_nothing_and_takes_no_claim(
        self, session: AsyncSession, session_maker: async_sessionmaker[AsyncSession], killer: str
    ) -> None:
        await floor_with_bravest(session, settings.world_id)
        death = DeathPayload(actor=BRAVEST_ACTOR, floor=BRAVEST_FLOOR, killer=killer, t_ms=1)

        with capture_logs(invention_gate.LOGGER, logging.INFO) as records:
            job_id = await teaching_service.maybe_enqueue_chorus_reward(session, settings.world_id, death)

        assert job_id is None
        assert await _taught_jobs(session, killer) == []
        assert await _claims(session_maker) == 0
        assert _gated(records) == []

    async def test_a_player_killer_is_taught_the_rite(self, session: AsyncSession) -> None:
        await floor_with_bravest(session, settings.world_id)
        death = DeathPayload(actor=BRAVEST_ACTOR, floor=BRAVEST_FLOOR, killer="player:1", t_ms=1)

        job_id = await teaching_service.maybe_enqueue_chorus_reward(session, settings.world_id, death)

        assert job_id is not None
        [job] = await _taught_jobs(session, "player:1")
        assert job.offer_id is not None
        assert job.offer_id.startswith(rite_bank_service.BANK_PREFIX)

    async def test_a_killer_with_an_empty_peer_is_taught_on_the_spot_not_banked(self, session: AsyncSession) -> None:
        """``player:`` passes ``has_body`` but not the offer gate, so a banked rite could never be asked for."""
        await floor_with_bravest(session, settings.world_id)
        death = DeathPayload(actor=BRAVEST_ACTOR, floor=BRAVEST_FLOOR, killer=CHORUS_DIVERGENT_KILLER, t_ms=1)

        job_id = await teaching_service.maybe_enqueue_chorus_reward(session, settings.world_id, death)

        assert job_id is not None
        [job] = await _taught_jobs(session, CHORUS_DIVERGENT_KILLER)
        assert job.offer_id is None


class TestEndToEnd:
    async def test_only_the_players_break_in_a_mixed_batch_is_taught(
        self, session: AsyncSession, crowd_engine: MotifEngine, taught: list[Teaching]
    ) -> None:
        assert crowd_engine is not None

        with capture_logs(invention_gate.LOGGER, logging.INFO) as records:
            await link_service.ingest_events(session, [_persona_break(ENEMY_ACTOR), _persona_break("player:1")])

        assert [teaching.actor for teaching in taught] == ["player:1"]
        [gated] = _gated(records)
        assert logged_text(gated, "source") == invention_gate.SOURCE_TEACHING
        assert logged_text(gated, "actor") == ENEMY_ACTOR
