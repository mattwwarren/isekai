"""A crossing on a motif its actor already holds a skill from enqueues nothing (#783, RFC 0013 D-GRANT).

Integration rather than unit because every step is a write:
``tests/unit/conftest`` refuses a database session.
"""

from __future__ import annotations

import logging
from uuid import uuid4

import pytest
from sqlalchemy.ext.asyncio import AsyncSession

from isekai_oracle.contract.common import Verb
from isekai_oracle.contract.event import Event
from isekai_oracle.domain import social
from isekai_oracle.motifs.engine import MotifEngine
from isekai_oracle.motifs.tracker import MotifCrossing
from isekai_oracle.services import credit_service, link_service, skill_service
from isekai_oracle.services.link_service import LINK_CROSSING_SKIP_REASON_HELD_MOTIF, LINK_CROSSING_SKIPPED_HELD
from isekai_oracle.tests.helpers.events import LONG_GAP_MS, make_ctx, make_event
from isekai_oracle.tests.helpers.logs import capture_logs, logged_named, logged_number, logged_text
from isekai_oracle.tests.helpers.mining import expected_crossings, mining_events
from isekai_oracle.tests.integration.link_service.conftest import (
    CROWD,
    FREQUENCY_MOTIF,
    HITS_TO_CROSS,
    STEP_MS,
    _crossing_run,
    _in_transaction,
)
from isekai_oracle.tests.integration.support.skills import GrantSkillFactory

PLAYER = "player:replay"
"""The recorded stream's own actor is the bare ``player``, which the invention gate refuses (#869).

The fixture files stay as recorded (their other readers pin the literal), so
this suite plays the stream as a real player id instead.
"""
RECORDED_ACTOR = "player"


def _replay_events() -> list[Event]:
    """The recorded stream, played by ``PLAYER``; observers (``npc:boss-1``) stay as recorded."""
    return [event.model_copy(update={"actor": PLAYER}) for event in mining_events()]


def _expected_crossing_pairs() -> list[tuple[str, str]]:
    """The replayed stream's crossings as ``(actor, motif_id)``, in replay order."""
    return [
        (PLAYER if doc["actor"] == RECORDED_ACTOR else str(doc["actor"]), str(doc["motif_id"]))
        for doc in expected_crossings()
    ]


def _invented_pairs() -> list[tuple[str, str]]:
    """``_expected_crossing_pairs`` less the crossings whose actor may not invent (``npc:boss-1``'s, #869)."""
    return [pair for pair in _expected_crossing_pairs() if social.invention_withheld_kind(pair[0]) is None]


class TestCrossingSkipsHeldMotif:
    """A crossing on a motif its actor already holds a skill from enqueues nothing (#783, RFC 0013 D-GRANT)."""

    @pytest.fixture(autouse=True)
    def no_floor_generation(self, monkeypatch: pytest.MonkeyPatch) -> None:
        """The replay events carry floor 2; ``credit_service.ingest`` would generate floors below it."""

        async def no_floor_entered(*_args: object, **_kwargs: object) -> None:
            return None

        monkeypatch.setattr(credit_service, "on_floor_entered", no_floor_entered)

    async def test_a_recorded_sequence_enqueues_every_crossing_when_nothing_is_held(
        self, session: AsyncSession, configured_engine: MotifEngine, enqueued: list[MotifCrossing]
    ) -> None:
        assert configured_engine is not None

        await link_service.ingest_events(session, _replay_events())

        assert [(crossing.actor, crossing.motif_id) for crossing in enqueued] == _invented_pairs()

    async def test_a_recorded_sequence_skips_the_crossing_on_a_held_motif(
        self,
        session: AsyncSession,
        configured_engine: MotifEngine,
        enqueued: list[MotifCrossing],
        grant_skill: GrantSkillFactory,
    ) -> None:
        assert configured_engine is not None
        await grant_skill(PLAYER, motif_id=CROWD)

        await link_service.ingest_events(session, _replay_events())

        # npc:boss-1's crossing on the same motif enqueues nothing either, but not because it is
        # held: npc:boss-1 holds nothing, and the invention gate refuses it first (#869).
        assert [(crossing.actor, crossing.motif_id) for crossing in enqueued] == [(PLAYER, "parry_then_strike")]

    async def test_holding_a_different_motif_skips_nothing(
        self,
        session: AsyncSession,
        configured_engine: MotifEngine,
        enqueued: list[MotifCrossing],
        grant_skill: GrantSkillFactory,
    ) -> None:
        assert configured_engine is not None
        await grant_skill(PLAYER, motif_id=FREQUENCY_MOTIF)

        await link_service.ingest_events(session, _replay_events())

        assert [(crossing.actor, crossing.motif_id) for crossing in enqueued] == _invented_pairs()

    async def test_a_skipped_crossing_is_logged_with_actor_and_motif(
        self,
        session: AsyncSession,
        configured_engine: MotifEngine,
        enqueued: list[MotifCrossing],
        grant_skill: GrantSkillFactory,
    ) -> None:
        assert configured_engine is not None
        await grant_skill(PLAYER, motif_id=CROWD)

        with capture_logs(link_service.LOGGER, logging.INFO) as records:
            await link_service.ingest_events(session, _replay_events())

        [skipped] = logged_named(records, LINK_CROSSING_SKIPPED_HELD)
        assert skipped.levelno == logging.INFO
        assert logged_text(skipped, "actor") == PLAYER
        assert logged_text(skipped, "motif_id") == CROWD
        assert logged_number(skipped, "score") > 0
        assert logged_text(skipped, "reason") == LINK_CROSSING_SKIP_REASON_HELD_MOTIF
        [ingested] = logged_named(records, "link_events_ingested")
        assert logged_number(ingested, "crossings") == len(_expected_crossing_pairs())
        # Two skipped: the held crossing, and npc:boss-1's, which the invention gate refused (#869).
        assert logged_number(ingested, "crossings_skipped") == 2
        assert len(enqueued) == len(_invented_pairs()) - 1

    async def test_a_skipped_crossing_does_not_re_fire_on_the_next_hits(
        self,
        session: AsyncSession,
        crowd_engine: MotifEngine,
        enqueued: list[MotifCrossing],
        actor: str,
        grant_skill: GrantSkillFactory,
    ) -> None:
        assert crowd_engine is not None
        await grant_skill(actor, motif_id=CROWD)
        later = [
            make_event(
                actor=actor,
                verb=Verb.INTIMIDATE,
                t_ticks=(HITS_TO_CROSS + index) * STEP_MS,
                ctx=make_ctx(enemies_in_range=3),
            )
            for index in range(3)
        ]

        with capture_logs(link_service.LOGGER, logging.INFO) as records:
            await link_service.ingest_events(session, _crossing_run(actor))
            await link_service.ingest_events(session, later)

        assert enqueued == []
        assert len(logged_named(records, LINK_CROSSING_SKIPPED_HELD)) == 1

    async def test_a_skipped_crossing_enqueues_again_after_the_skill_is_gone(
        self,
        session: AsyncSession,
        crowd_engine: MotifEngine,
        enqueued: list[MotifCrossing],
        actor: str,
        grant_skill: GrantSkillFactory,
    ) -> None:
        assert crowd_engine is not None
        row = await grant_skill(actor, motif_id=CROWD)
        await link_service.ingest_events(session, _crossing_run(actor))
        assert enqueued == []
        await session.delete(row)
        await session.commit()
        again = [
            event.model_copy(update={"id": uuid4().hex, "t_ticks": event.t_ticks + LONG_GAP_MS})
            for event in _crossing_run(actor)
        ]

        await link_service.ingest_events(session, again)

        assert [(crossing.actor, crossing.motif_id) for crossing in enqueued] == [(actor, CROWD)]

    async def test_an_all_skipped_batch_leaves_no_open_transaction(
        self,
        session: AsyncSession,
        crowd_engine: MotifEngine,
        enqueued: list[MotifCrossing],
        actor: str,
        grant_skill: GrantSkillFactory,
    ) -> None:
        assert crowd_engine is not None
        await grant_skill(actor, motif_id=CROWD)

        await link_service.ingest_events(session, _crossing_run(actor))

        assert enqueued == []
        assert _in_transaction(session) is False

    async def test_no_held_lookup_without_crossings(
        self,
        session: AsyncSession,
        crowd_engine: MotifEngine,
        enqueued: list[MotifCrossing],
        actor: str,
        monkeypatch: pytest.MonkeyPatch,
    ) -> None:
        assert crowd_engine is not None

        async def no_lookup(_session: AsyncSession, _actor: str) -> set[str]:
            msg = "held_motif_ids read with no crossing to filter"
            raise AssertionError(msg)

        monkeypatch.setattr(skill_service, "held_motif_ids", no_lookup)

        await link_service.ingest_events(session, _crossing_run(actor)[:2])

        assert enqueued == []

    async def test_it_reads_held_motifs_once_per_distinct_crossing_actor(
        self,
        session: AsyncSession,
        configured_engine: MotifEngine,
        enqueued: list[MotifCrossing],
        monkeypatch: pytest.MonkeyPatch,
    ) -> None:
        assert configured_engine is not None
        read_for: list[str] = []
        real_held = skill_service.held_motif_ids

        async def spy(db: AsyncSession, who: str) -> set[str]:
            read_for.append(who)
            return await real_held(db, who)

        monkeypatch.setattr(skill_service, "held_motif_ids", spy)

        await link_service.ingest_events(session, _replay_events())

        # npc:boss-1 crossed too, but the invention gate refuses it before any held read (#869).
        assert sorted(read_for) == [PLAYER]
        assert len(enqueued) == len(_invented_pairs())
