"""Only a player body and the boss bank a tracker crossing (#869, RFC 0017 A1).

Every other body still crosses: credit, the tracker's latch and the ledger are
the same as an admitted body's for the same hits. What it never does is reach
``crossing_bank_service.bank_crossings``. The gate sits in ``_partition_held_crossings``
beside the held-motif skip (RFC 0013 D-GRANT), ahead of it. Since RFC 0017 A1
(proposal, not yet in ARCHITECTURE.md) no crossing writes an ``invention_job``:
an admitted crossing on an ordinary floor writes one ``crossing_bank`` row.

Integration rather than unit because every step is a write:
``tests/unit/conftest`` refuses a database session.
"""

from __future__ import annotations

import logging
from collections.abc import Callable

import pytest
from sqlalchemy.ext.asyncio import AsyncSession

from isekai_oracle.contract.common import Verb
from isekai_oracle.motifs.engine import MotifEngine
from isekai_oracle.motifs.tracker import MotifCrossing
from isekai_oracle.services import invention_gate, link_service, skill_service
from isekai_oracle.services.link_service import LINK_CROSSING_SKIPPED_HELD
from isekai_oracle.tests.helpers.events import make_ctx, make_event
from isekai_oracle.tests.helpers.invention_actors import (
    ADMITTED_ACTORS,
    ENEMY_ACTOR,
    OTHER_ENEMY_ACTOR,
    WIRE_REFUSED_ACTORS,
    WITHHELD_ACTOR_BY_KIND,
)
from isekai_oracle.tests.helpers.logs import capture_logs, logged_named, logged_number, logged_text
from isekai_oracle.tests.integration.link_service.conftest import (
    CROWD,
    HITS_TO_CROSS,
    STEP_MS,
    _crossing_run,
    _in_transaction,
)
from isekai_oracle.tests.integration.support.crossing_bank import bank_rows
from isekai_oracle.tests.integration.support.invention import _job_count
from isekai_oracle.tests.integration.support.rows import claimed_count, proficiency_row, tracker_row
from isekai_oracle.tests.integration.support.skills import GrantSkillFactory

REFUSED_IDS = [actor for _, actor in WIRE_REFUSED_ACTORS]


def _pairs(crossings: list[MotifCrossing]) -> list[tuple[str, str]]:
    return [(crossing.actor, crossing.motif_id) for crossing in crossings]


def _gated(records: list[logging.LogRecord]) -> list[logging.LogRecord]:
    return logged_named(records, invention_gate.INVENTION_GATED)


class TestWhoseCrossingBanks:
    @pytest.mark.parametrize("actor", ADMITTED_ACTORS)
    async def test_a_player_or_the_boss_banks_its_crossing(
        self, session: AsyncSession, crowd_engine: MotifEngine, banked: list[MotifCrossing], actor: str
    ) -> None:
        assert crowd_engine is not None

        await link_service.ingest_events(session, _crossing_run(actor))

        assert _pairs(banked) == [(actor, CROWD)]

    async def test_a_minted_player_id_banks_too(
        self, session: AsyncSession, crowd_engine: MotifEngine, banked: list[MotifCrossing], actor: str
    ) -> None:
        assert crowd_engine is not None

        await link_service.ingest_events(session, _crossing_run(actor))

        assert _pairs(banked) == [(actor, CROWD)]

    @pytest.mark.parametrize(("kind", "actor"), WIRE_REFUSED_ACTORS)
    async def test_every_other_body_banks_nothing(
        self,
        session: AsyncSession,
        crowd_engine: MotifEngine,
        banked: list[MotifCrossing],
        kind: str,
        actor: str,
    ) -> None:
        assert crowd_engine is not None

        with capture_logs(invention_gate.LOGGER, logging.INFO) as records:
            await link_service.ingest_events(session, _crossing_run(actor))

        assert banked == []
        [gated] = _gated(records)
        assert logged_text(gated, "actor_kind") == kind


@pytest.mark.usefixtures("parked_invention_jobs")
class TestARefusedBodyStillCrosses:
    """Credit, motif progress and the ledger are kept; only the bank row is withheld."""

    @pytest.mark.parametrize("refused", REFUSED_IDS)
    async def test_its_rows_match_an_admitted_body_that_played_the_same_hits(
        self,
        session: AsyncSession,
        crowd_engine: MotifEngine,
        actor_factory: Callable[[], str],
        refused: str,
    ) -> None:
        assert crowd_engine is not None
        control = actor_factory()
        refused_run, control_run = _crossing_run(refused), _crossing_run(control)

        await link_service.ingest_events(session, refused_run)
        await link_service.ingest_events(session, control_run)

        refused_tracker = await tracker_row(session, refused, CROWD)
        control_tracker = await tracker_row(session, control, CROWD)
        assert refused_tracker is not None
        assert control_tracker is not None
        assert refused_tracker.crossed is True
        assert refused_tracker.score > 0
        assert (refused_tracker.score, refused_tracker.last_hit_t, refused_tracker.crossed) == (
            control_tracker.score,
            control_tracker.last_hit_t,
            control_tracker.crossed,
        )
        refused_verb = await proficiency_row(session, refused, Verb.INTIMIDATE)
        control_verb = await proficiency_row(session, control, Verb.INTIMIDATE)
        assert refused_verb is not None
        assert control_verb is not None
        assert (refused_verb.use_count, refused_verb.proficiency) == (control_verb.use_count, control_verb.proficiency)
        assert await claimed_count(session, [event.id for event in refused_run]) == HITS_TO_CROSS
        assert await claimed_count(session, [event.id for event in control_run]) == HITS_TO_CROSS
        assert await _job_count(session, refused) == 0
        assert await _job_count(session, control) == 0
        assert await bank_rows(session, refused) == []
        assert [row.motif_id for row in await bank_rows(session, control)] == [CROWD]


class TestTheGateLogsOncePerKind:
    async def test_two_enemies_log_one_record(
        self, session: AsyncSession, crowd_engine: MotifEngine, banked: list[MotifCrossing]
    ) -> None:
        assert crowd_engine is not None

        with capture_logs(invention_gate.LOGGER, logging.INFO) as records:
            await link_service.ingest_events(session, _crossing_run(ENEMY_ACTOR))
            await link_service.ingest_events(session, _crossing_run(OTHER_ENEMY_ACTOR))

        assert banked == []
        [gated] = _gated(records)
        assert gated.levelno == logging.INFO
        assert logged_text(gated, "source") == invention_gate.SOURCE_CROSSING
        assert logged_text(gated, "actor") == ENEMY_ACTOR
        assert logged_text(gated, "motif_id") == CROWD
        assert logged_number(gated, "score") > 0
        assert logged_text(gated, "actor_kind") == "enemy"
        assert logged_text(gated, "reason") == invention_gate.REASON_ACTOR_KIND

    async def test_two_unidentified_bodies_log_one_record_of_their_own_kind(
        self, session: AsyncSession, crowd_engine: MotifEngine, banked: list[MotifCrossing]
    ) -> None:
        assert crowd_engine is not None

        with capture_logs(invention_gate.LOGGER, logging.INFO) as records:
            await link_service.ingest_events(session, _crossing_run("actor:123"))
            await link_service.ingest_events(session, _crossing_run("actor:456"))

        assert banked == []
        [gated] = _gated(records)
        assert logged_text(gated, "actor_kind") == "unidentified"

    async def test_one_body_of_each_kind_logs_one_record_per_kind(
        self, session: AsyncSession, crowd_engine: MotifEngine, banked: list[MotifCrossing]
    ) -> None:
        assert crowd_engine is not None
        batch = [event for actor in WITHHELD_ACTOR_BY_KIND.values() for event in _crossing_run(actor)]

        with capture_logs(invention_gate.LOGGER, logging.INFO) as records:
            await link_service.ingest_events(session, batch)

        assert banked == []
        assert sorted(logged_text(gated, "actor_kind") for gated in _gated(records)) == sorted(WITHHELD_ACTOR_BY_KIND)

    async def test_a_player_and_the_boss_log_nothing(
        self, session: AsyncSession, crowd_engine: MotifEngine, banked: list[MotifCrossing]
    ) -> None:
        assert crowd_engine is not None

        with capture_logs(invention_gate.LOGGER, logging.INFO) as records:
            for actor in ADMITTED_ACTORS:
                await link_service.ingest_events(session, _crossing_run(actor))

        assert len(banked) == len(ADMITTED_ACTORS)
        assert _gated(records) == []

    async def test_a_reset_logs_the_kind_again(
        self, session: AsyncSession, crowd_engine: MotifEngine, banked: list[MotifCrossing]
    ) -> None:
        assert crowd_engine is not None

        with capture_logs(invention_gate.LOGGER, logging.INFO) as records:
            await link_service.ingest_events(session, _crossing_run(ENEMY_ACTOR))
            link_service.reset()
            await link_service.ingest_events(session, _crossing_run(OTHER_ENEMY_ACTOR))

        assert banked == []
        assert [logged_text(gated, "actor") for gated in _gated(records)] == [ENEMY_ACTOR, OTHER_ENEMY_ACTOR]

    async def test_a_refused_body_holding_the_motif_is_never_read_or_logged_as_held(
        self,
        session: AsyncSession,
        crowd_engine: MotifEngine,
        banked: list[MotifCrossing],
        grant_skill: GrantSkillFactory,
        monkeypatch: pytest.MonkeyPatch,
    ) -> None:
        assert crowd_engine is not None
        await grant_skill(ENEMY_ACTOR, motif_id=CROWD)
        read_for: list[str] = []
        real_held = skill_service.held_motif_ids

        async def spy(db: AsyncSession, who: str) -> set[str]:
            read_for.append(who)
            return await real_held(db, who)

        monkeypatch.setattr(skill_service, "held_motif_ids", spy)

        with (
            capture_logs(link_service.LOGGER, logging.INFO) as link_records,
            capture_logs(invention_gate.LOGGER, logging.INFO) as gate_records,
        ):
            await link_service.ingest_events(session, _crossing_run(ENEMY_ACTOR))

        assert banked == []
        assert read_for == []
        assert logged_named(link_records, LINK_CROSSING_SKIPPED_HELD) == []
        assert len(_gated(gate_records)) == 1


class TestMixedAndRepeatedBatches:
    async def test_the_ingest_log_counts_a_refused_crossing_as_skipped(
        self, session: AsyncSession, crowd_engine: MotifEngine, banked: list[MotifCrossing], actor: str
    ) -> None:
        assert crowd_engine is not None

        with capture_logs(link_service.LOGGER, logging.INFO) as records:
            await link_service.ingest_events(session, [*_crossing_run(ENEMY_ACTOR), *_crossing_run(actor)])

        assert _pairs(banked) == [(actor, CROWD)]
        [ingested] = logged_named(records, "link_events_ingested")
        assert logged_number(ingested, "crossings") == 2
        assert logged_number(ingested, "crossings_skipped") == 1
        assert logged_number(ingested, "crossings_banked") == 1

    async def test_an_all_refused_batch_leaves_no_open_transaction(
        self, session: AsyncSession, crowd_engine: MotifEngine, banked: list[MotifCrossing]
    ) -> None:
        assert crowd_engine is not None

        await link_service.ingest_events(session, [*_crossing_run(ENEMY_ACTOR), *_crossing_run("actor:123")])

        assert banked == []
        assert _in_transaction(session) is False

    async def test_a_refused_crossing_does_not_re_fire_on_the_next_hits(
        self, session: AsyncSession, crowd_engine: MotifEngine, banked: list[MotifCrossing]
    ) -> None:
        assert crowd_engine is not None
        later = [
            make_event(
                actor=ENEMY_ACTOR,
                verb=Verb.INTIMIDATE,
                t_ticks=(HITS_TO_CROSS + index) * STEP_MS,
                ctx=make_ctx(enemies_in_range=3),
            )
            for index in range(3)
        ]

        with capture_logs(invention_gate.LOGGER, logging.INFO) as records:
            await link_service.ingest_events(session, _crossing_run(ENEMY_ACTOR))
            await link_service.ingest_events(session, later)

        assert banked == []
        assert len(_gated(records)) == 1
