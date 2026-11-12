"""Integration tests for the per-actor credit retention prune (#210) against Postgres.

Service tests pin ``now`` to ``NOW`` and seed every ``updated_at`` relative to
it. Tests that go through ``ingest`` or the CLI seed relative to the wall clock
instead, because the database stamps ``now()`` on whatever they write.
"""

from __future__ import annotations

import asyncio
import logging
from dataclasses import dataclass
from datetime import UTC, datetime, timedelta

import pytest
from sqlalchemy.ext.asyncio import AsyncEngine, AsyncSession

from isekai_oracle.contract.common import Verb
from isekai_oracle.core.config import settings
from isekai_oracle.floors import service as floor_service
from isekai_oracle.models.actor_progress import ActorProgress
from isekai_oracle.models.vital_credit import VitalKind
from isekai_oracle.services import retention_cli, retention_service
from isekai_oracle.services.credit_service import ingest
from isekai_oracle.services.retention_service import PruneOptions, PruneReport, StaleActor, prune_stale_actors
from isekai_oracle.tests.helpers import capture_logs, make_ctx, make_event
from isekai_oracle.tests.helpers.logs import logged_number, logged_text
from isekai_oracle.tests.integration.support.credit import (
    _progress,
    _seed_actor_progress,
    _seed_verb,
    _seed_vitals,
    _seed_window,
    _stamps,
)
from isekai_oracle.tests.integration.support.floors import _floor_records, _stored_document
from isekai_oracle.tests.integration.support.statements import ForUpdateCounter, _capture_statements

NOW = datetime(2026, 10, 5, 12, tzinfo=UTC)
STALE = NOW - timedelta(days=31)
FRESH = NOW - timedelta(days=29)
ANCIENT = NOW - timedelta(days=400)
OLDER_THAN = 30
CREDITED_KINDS = (VitalKind.VITALITY, VitalKind.RESOLVE, VitalKind.LUCK)
BULK_ACTORS = 205


@dataclass(frozen=True, slots=True)
class _Stamps:
    """The ``updated_at`` to seed in each liveness table; ``None`` means no row in that table."""

    vital: datetime | None = None
    progress: datetime | None = None
    verb: datetime | None = None
    window: datetime | None = None


def _everywhere(stamp: datetime) -> _Stamps:
    return _Stamps(vital=stamp, progress=stamp, verb=stamp, window=stamp)


def _targets(stamp: datetime) -> _Stamps:
    """Rows in the two tables the prune deletes from, and nowhere else."""
    return _Stamps(vital=stamp, progress=stamp)


async def _seed_actor(
    session: AsyncSession, actor: str, stamps: _Stamps, kinds: tuple[VitalKind, ...] = CREDITED_KINDS
) -> None:
    if stamps.vital is not None:
        await _seed_vitals(session, actor, 10.0, kinds=kinds, updated_at=stamps.vital)
    if stamps.progress is not None:
        await _seed_actor_progress(session, actor, updated_at=stamps.progress)
    if stamps.verb is not None:
        await _seed_verb(session, actor, Verb.PERSUADE, use_count=1.0, updated_at=stamps.verb)
    if stamps.window is not None:
        await _seed_window(session, actor, updated_at=stamps.window)


async def _row_counts(session: AsyncSession, actor: str) -> dict[str, int]:
    return {table: len(stamps) for table, stamps in (await _stamps(session, actor)).items()}


async def _target_rows(session: AsyncSession, actor: str) -> int:
    counts = await _row_counts(session, actor)
    return counts["vital_credit"] + counts["actor_progress"]


async def _prune(session: AsyncSession, *, dry_run: bool, options: PruneOptions | None = None) -> PruneReport:
    return await prune_stale_actors(
        session,
        older_than_days=OLDER_THAN,
        now=NOW,
        dry_run=dry_run,
        options=options if options is not None else PruneOptions(),
    )


async def _seed_bulk(session: AsyncSession, stamp: datetime) -> list[str]:
    actors = [f"enemy:bulk:{index:03d}" for index in range(BULK_ACTORS)]
    for actor in actors:
        session.add(ActorProgress(actor=actor, updated_at=stamp))
    await session.commit()
    return actors


def _pruned_records(records: list[logging.LogRecord]) -> list[logging.LogRecord]:
    return [record for record in records if record.getMessage().startswith("actor_credit_pruned_actor ")]


def _summary_records(records: list[logging.LogRecord], event: str) -> list[logging.LogRecord]:
    return [record for record in records if record.getMessage().startswith(f"{event} ")]


class TestPruneSelectsByPrefixAndIdleness:
    @pytest.mark.asyncio
    async def test_a_stale_hostile_and_a_stale_npc_are_pruned_from_both_tables(self, session: AsyncSession) -> None:
        await _seed_actor(session, "enemy:room:0:0", _targets(STALE))
        await _seed_actor(session, "npc:persona:1:0", _targets(STALE))

        report = await _prune(session, dry_run=False)

        assert report.actors == 2
        assert report.deleted_actor_progress == 2
        assert report.deleted_vital_credit == 6
        assert await _target_rows(session, "enemy:room:0:0") == 0
        assert await _target_rows(session, "npc:persona:1:0") == 0

    @pytest.mark.asyncio
    async def test_an_rfc_0010_rotation_npc_is_pruned(self, session: AsyncSession) -> None:
        await _seed_actor(session, "npc:persona:r1:3:0", _targets(STALE))

        report = await _prune(session, dry_run=False)

        assert report.actors == 1
        assert await _target_rows(session, "npc:persona:r1:3:0") == 0

    @pytest.mark.asyncio
    async def test_a_hostile_idle_under_the_window_is_untouched(self, session: AsyncSession) -> None:
        await _seed_actor(session, "enemy:room:0:0", _targets(FRESH))

        report = await _prune(session, dry_run=False)

        assert report.actors == 0
        assert await _target_rows(session, "enemy:room:0:0") == 4

    @pytest.mark.asyncio
    async def test_player_rows_are_never_pruned_and_are_reported(self, session: AsyncSession) -> None:
        await _seed_actor(session, "player:stale", _targets(ANCIENT))
        await _seed_actor(session, "player:calm-only", _Stamps(vital=ANCIENT), kinds=(VitalKind.CALM,))

        report = await _prune(session, dry_run=False)

        assert report.actors == 0
        assert report.skipped_by_prefix == {"player:": 2}
        assert await _target_rows(session, "player:stale") == 4
        assert await _target_rows(session, "player:calm-only") == 1

    @pytest.mark.asyncio
    @pytest.mark.parametrize("dry_run", [True, False])
    async def test_ids_of_an_unknown_shape_are_skipped(self, session: AsyncSession, dry_run: bool) -> None:
        """R11: a delete is by positive id-prefix membership, so a near miss on ``enemy:``/``npc:`` survives."""
        unknown = ("actor:4242", "persona:r1:3:0", "boss-1", "enemies:1", "npcx:1")
        for actor in unknown:
            await _seed_actor(session, actor, _targets(ANCIENT))

        report = await _prune(session, dry_run=dry_run)

        assert report.actors == 0
        assert report.skipped_by_prefix == {"actor:": 1, "persona:": 1, "(none)": 1, "enemies:": 1, "npcx:": 1}
        for actor in unknown:
            assert await _target_rows(session, actor) == 4

    @pytest.mark.asyncio
    async def test_a_stale_calm_row_is_covered(self, session: AsyncSession) -> None:
        await _seed_actor(session, "npc:room:0:0", _Stamps(vital=STALE), kinds=(VitalKind.CALM,))

        preview = await _prune(session, dry_run=True)
        applied = await _prune(session, dry_run=False)

        assert preview.vital_credit_by_prefix_kind[("npc:", VitalKind.CALM)] == 1
        assert applied.deleted_vital_credit == 1
        assert await _target_rows(session, "npc:room:0:0") == 0

    @pytest.mark.asyncio
    async def test_mixed_freshness_keeps_the_actor_whole(self, session: AsyncSession) -> None:
        await _seed_actor(session, "enemy:fresh-progress", _Stamps(vital=STALE, progress=FRESH))
        await _seed_actor(session, "enemy:fresh-vital", _Stamps(vital=FRESH, progress=STALE))
        await _seed_actor(session, "enemy:only-vital", _Stamps(vital=STALE))
        await _seed_actor(session, "enemy:only-progress", _Stamps(progress=STALE))

        report = await _prune(session, dry_run=False)

        assert report.actors == 2
        assert await _target_rows(session, "enemy:fresh-progress") == 4
        assert await _target_rows(session, "enemy:fresh-vital") == 4
        assert await _target_rows(session, "enemy:only-vital") == 0
        assert await _target_rows(session, "enemy:only-progress") == 0


class TestFourTableLiveness:
    @pytest.mark.asyncio
    async def test_a_fresh_event_window_alone_keeps_the_actor(self, session: AsyncSession) -> None:
        old = NOW - timedelta(days=60)
        await _seed_actor(session, "enemy:room:0:0", _Stamps(vital=old, progress=old, verb=old, window=NOW))

        report = await _prune(session, dry_run=False)

        assert report.actors == 0
        assert report.stale_actors == ()
        assert await _row_counts(session, "enemy:room:0:0") == {
            "actor_progress": 1,
            "vital_credit": 3,
            "verb_proficiency": 1,
            "actor_event_window": 1,
        }

    @pytest.mark.asyncio
    async def test_a_fresh_verb_row_alone_keeps_the_actor(self, session: AsyncSession) -> None:
        old = NOW - timedelta(days=60)
        await _seed_actor(
            session, "npc:room:0:0", _Stamps(vital=old, progress=old, verb=NOW - timedelta(days=1), window=old)
        )

        report = await _prune(session, dry_run=False)

        assert report.actors == 0
        assert await _target_rows(session, "npc:room:0:0") == 4

    @pytest.mark.asyncio
    async def test_a_persona_npc_at_steady_hp_is_not_idle(self, session: AsyncSession) -> None:
        """A social verb at steady HP and will moves neither target table, but the verb row still moves (R16)."""
        actor = "npc:persona:1:0"
        seeded = datetime.now(UTC) - timedelta(days=60)
        await _seed_vitals(session, actor, 10.0, kinds=(VitalKind.VITALITY,), updated_at=seeded)
        await _seed_actor_progress(
            session, actor, updated_at=seeded, last_hp_pct=80.0, last_target_will_pct=100.0, last_mana_pct=70.0
        )
        await _seed_verb(session, actor, Verb.PERSUADE, updated_at=seeded)
        await _seed_window(session, actor, updated_at=seeded)

        await ingest(
            session,
            [make_event(actor=actor, verb=Verb.PERSUADE, ctx=make_ctx(hp_pct=80.0, target_will_pct=100.0, floor=0))],
        )

        stamps = await _stamps(session, actor)
        assert stamps["actor_progress"] == [seeded]
        assert stamps["vital_credit"] == [seeded]
        [verb_stamp] = stamps["verb_proficiency"]
        assert verb_stamp > seeded

        report = await prune_stale_actors(
            session, older_than_days=OLDER_THAN, now=datetime.now(UTC), dry_run=False, options=PruneOptions()
        )

        assert report.actors == 0
        assert await _row_counts(session, actor) == {
            "actor_progress": 1,
            "vital_credit": 1,
            "verb_proficiency": 1,
            "actor_event_window": 1,
        }

    @pytest.mark.asyncio
    async def test_a_stale_actors_liveness_only_rows_are_not_deleted(self, session: AsyncSession) -> None:
        await _seed_actor(session, "enemy:room:0:0", _everywhere(NOW - timedelta(days=60)))

        report = await _prune(session, dry_run=False)

        assert report.actors == 1
        assert await _row_counts(session, "enemy:room:0:0") == {
            "actor_progress": 0,
            "vital_credit": 0,
            "verb_proficiency": 1,
            "actor_event_window": 1,
        }

    @pytest.mark.asyncio
    async def test_an_actor_with_nothing_to_delete_is_not_counted(self, session: AsyncSession) -> None:
        await _seed_actor(session, "enemy:room:0:0", _Stamps(verb=ANCIENT, window=ANCIENT))
        await _seed_actor(session, "player:ghost", _Stamps(verb=ANCIENT, window=ANCIENT))

        report = await _prune(session, dry_run=False)

        assert report.actors == 0
        assert report.stale_actors == ()
        assert report.skipped_by_prefix == {}
        assert await _row_counts(session, "enemy:room:0:0") == {
            "actor_progress": 0,
            "vital_credit": 0,
            "verb_proficiency": 1,
            "actor_event_window": 1,
        }


class TestAuditListing:
    @pytest.mark.asyncio
    async def test_it_lists_each_actors_newest_stamp_and_the_table_it_came_from(self, session: AsyncSession) -> None:
        await _seed_actor(
            session,
            "enemy:room:0:0",
            _Stamps(
                progress=NOW - timedelta(days=40),
                vital=NOW - timedelta(days=50),
                window=NOW - timedelta(days=45),
                verb=NOW - timedelta(days=32),
            ),
        )
        tie = NOW - timedelta(days=35)
        await _seed_actor(session, "enemy:room:0:1", _Stamps(progress=tie, verb=tie))

        report = await _prune(session, dry_run=True)

        assert report.stale_actors == (
            StaleActor("enemy:room:0:0", NOW - timedelta(days=32), retention_service.LivenessSource.VERB_PROFICIENCY),
            StaleActor("enemy:room:0:1", tie, retention_service.LivenessSource.ACTOR_PROGRESS),
        )

    @pytest.mark.asyncio
    async def test_the_listing_is_ordered_by_id_and_holds_only_deletable_actors(self, session: AsyncSession) -> None:
        for actor in ("npc:b", "player:a", "enemy:z", "actor:1", "enemy:a"):
            await _seed_actor(session, actor, _targets(STALE))

        report = await _prune(session, dry_run=True)

        assert [stale.actor for stale in report.stale_actors] == ["enemy:a", "enemy:z", "npc:b"]

    @pytest.mark.asyncio
    async def test_the_listing_is_bounded_to_two_hundred(self, session: AsyncSession) -> None:
        actors = await _seed_bulk(session, STALE)

        bounded = await _prune(session, dry_run=True)
        unbounded = await _prune(session, dry_run=True, options=PruneOptions(list_limit=None))

        assert bounded.actors == BULK_ACTORS
        assert len(bounded.stale_actors) == retention_service.DEFAULT_LIST_LIMIT
        assert bounded.stale_actors[0].actor == actors[0]
        assert bounded.stale_actors[-1].actor == actors[retention_service.DEFAULT_LIST_LIMIT - 1]
        assert len(unbounded.stale_actors) == BULK_ACTORS

    @pytest.mark.asyncio
    async def test_a_list_limit_below_one_is_rejected(self, session: AsyncSession) -> None:
        with pytest.raises(ValueError, match="list_limit"):
            await _prune(session, dry_run=True, options=PruneOptions(list_limit=0))

    @pytest.mark.asyncio
    async def test_before_delete_runs_once_on_apply_before_any_lock_or_delete(
        self, session: AsyncSession, engine: AsyncEngine
    ) -> None:
        await _seed_actor(session, "enemy:room:0:0", _targets(STALE))
        seen: list[PruneReport] = []
        writes_before_hook: list[list[str]] = []

        with _capture_statements(engine) as log:

            def _hook(report: PruneReport) -> None:
                seen.append(report)
                writes_before_hook.append([s for s in log.statements if s.startswith("DELETE") or "FOR UPDATE" in s])

            await _prune(session, dry_run=True, options=PruneOptions(before_delete=_hook))
            assert seen == []

            report = await _prune(session, dry_run=False, options=PruneOptions(before_delete=_hook))

        assert len(seen) == 1
        assert seen[0].dry_run is False
        assert seen[0].deleted_actor_progress is None
        assert seen[0].deleted_vital_credit is None
        assert seen[0].stale_actors == report.stale_actors
        assert writes_before_hook == [[]]


class TestReports:
    @pytest.mark.asyncio
    async def test_a_dry_run_is_the_default_and_deletes_nothing(self, session: AsyncSession) -> None:
        await _seed_actor(session, "enemy:room:0:0", _targets(STALE))
        await _seed_actor(session, "enemy:room:0:1", _Stamps(progress=STALE))
        await _seed_actor(session, "npc:room:0:0", _Stamps(vital=STALE), kinds=(VitalKind.CALM,))

        report = await prune_stale_actors(session, older_than_days=OLDER_THAN, now=NOW)

        assert report.dry_run is True
        assert report.deleted_actor_progress is None
        assert report.deleted_vital_credit is None
        assert report.older_than_days == OLDER_THAN
        assert report.cutoff == NOW - timedelta(days=OLDER_THAN)
        assert report.actors == 3
        assert report.actor_progress_by_prefix == {"enemy:": 2, "npc:": 0}
        assert report.vital_credit_by_prefix_kind == {
            ("enemy:", VitalKind.VITALITY): 1,
            ("enemy:", VitalKind.RESOLVE): 1,
            ("enemy:", VitalKind.LUCK): 1,
            ("enemy:", VitalKind.CALM): 0,
            ("npc:", VitalKind.VITALITY): 0,
            ("npc:", VitalKind.RESOLVE): 0,
            ("npc:", VitalKind.LUCK): 0,
            ("npc:", VitalKind.CALM): 1,
            ("enemy:", VitalKind.BODY): 0,
            ("enemy:", VitalKind.MANA): 0,
            ("npc:", VitalKind.BODY): 0,
            ("npc:", VitalKind.MANA): 0,
        }
        assert await _target_rows(session, "enemy:room:0:0") == 4
        assert await _target_rows(session, "enemy:room:0:1") == 1
        assert await _target_rows(session, "npc:room:0:0") == 1

    @pytest.mark.asyncio
    async def test_an_apply_reports_deleted_counts_equal_to_the_matched_counts(self, session: AsyncSession) -> None:
        await _seed_actor(session, "enemy:room:0:0", _targets(STALE))
        await _seed_actor(session, "npc:room:0:0", _Stamps(vital=STALE))

        report = await _prune(session, dry_run=False)

        assert report.dry_run is False
        assert report.deleted_actor_progress == sum(report.actor_progress_by_prefix.values()) == 1
        assert report.deleted_vital_credit == sum(report.vital_credit_by_prefix_kind.values()) == 6

    @pytest.mark.asyncio
    async def test_the_cutoff_is_strict(self, session: AsyncSession) -> None:
        boundary = NOW - timedelta(days=OLDER_THAN)
        await _seed_actor(session, "enemy:on-the-line", _targets(boundary))
        await _seed_actor(session, "enemy:just-past", _targets(boundary - timedelta(seconds=1)))

        report = await _prune(session, dry_run=False)

        assert report.actors == 1
        assert await _target_rows(session, "enemy:on-the-line") == 4
        assert await _target_rows(session, "enemy:just-past") == 0

    @pytest.mark.asyncio
    @pytest.mark.parametrize("older_than_days", [0, 36501])
    async def test_a_window_out_of_range_is_rejected(self, session: AsyncSession, older_than_days: int) -> None:
        with pytest.raises(ValueError, match="older_than_days"):
            await prune_stale_actors(session, older_than_days=older_than_days, now=NOW)

    @pytest.mark.asyncio
    async def test_a_second_apply_finds_nothing(self, session: AsyncSession) -> None:
        await _seed_actor(session, "enemy:room:0:0", _targets(STALE))
        await _prune(session, dry_run=False)

        again = await _prune(session, dry_run=False)

        assert again.actors == 0
        assert again.deleted_actor_progress == 0
        assert again.deleted_vital_credit == 0


class TestLocking:
    @pytest.mark.asyncio
    async def test_an_apply_locks_actor_progress_then_vital_credit_once_each(
        self,
        session: AsyncSession,
        engine: AsyncEngine,
        count_for_update_statements: ForUpdateCounter,
    ) -> None:
        for actor in ("enemy:room:0:0", "enemy:room:0:1", "npc:room:0:0"):
            await _seed_actor(session, actor, _targets(STALE))

        with _capture_statements(engine) as log:
            await _prune(session, dry_run=False)

        assert count_for_update_statements.count == 2
        locks = [statement for statement in log.statements if "FOR UPDATE" in statement]
        assert locks[0].startswith("SELECT actor_progress.")
        assert locks[1].startswith("SELECT vital_credit.")

    @pytest.mark.asyncio
    async def test_a_dry_run_takes_no_lock(
        self, session: AsyncSession, count_for_update_statements: ForUpdateCounter
    ) -> None:
        await _seed_actor(session, "enemy:room:0:0", _targets(STALE))

        await _prune(session, dry_run=True)

        assert count_for_update_statements.count == 0


class TestLogging:
    @pytest.mark.asyncio
    async def test_an_apply_logs_its_counts_in_the_message_and_the_extras(self, session: AsyncSession) -> None:
        await _seed_actor(session, "enemy:room:0:0", _targets(STALE))
        await _seed_actor(session, "player:stale", _targets(ANCIENT))

        with capture_logs(retention_service.LOGGER, logging.INFO) as records:
            report = await _prune(session, dry_run=False)

        [summary] = _summary_records(records, "actor_credit_pruned")
        message = summary.getMessage()
        assert f"deleted_actor_progress={report.deleted_actor_progress}" in message
        assert f"deleted_vital_credit={report.deleted_vital_credit}" in message
        assert 'skipped_by_prefix={"player:": 1}' in message
        assert logged_number(summary, "deleted_actor_progress") == report.deleted_actor_progress
        assert logged_number(summary, "deleted_vital_credit") == report.deleted_vital_credit
        assert logged_number(summary, "actors") == 1
        assert logged_number(summary, "older_than_days") == OLDER_THAN
        assert logged_text(summary, "cutoff") == report.cutoff.isoformat()
        assert summary.__dict__["skipped_by_prefix"] == {"player:": 1}
        assert _summary_records(records, "actor_credit_prune_previewed") == []

    @pytest.mark.asyncio
    async def test_a_dry_run_logs_a_preview_with_no_deleted_counts(self, session: AsyncSession) -> None:
        await _seed_actor(session, "enemy:room:0:0", _targets(STALE))

        with capture_logs(retention_service.LOGGER, logging.INFO) as records:
            await _prune(session, dry_run=True)

        [preview] = _summary_records(records, "actor_credit_prune_previewed")
        assert "actors=1" in preview.getMessage()
        assert logged_number(preview, "actors") == 1
        assert "deleted_actor_progress" not in preview.__dict__
        assert "deleted_vital_credit" not in preview.__dict__
        assert _summary_records(records, "actor_credit_pruned") == []
        assert _pruned_records(records) == []

    @pytest.mark.asyncio
    async def test_an_apply_logs_every_deleted_actor_before_the_summary(self, session: AsyncSession) -> None:
        for actor in ("enemy:room:0:0", "enemy:room:0:1", "npc:room:0:0"):
            await _seed_actor(session, actor, _targets(STALE))

        with capture_logs(retention_service.LOGGER, logging.INFO) as records:
            report = await _prune(session, dry_run=False)

        pruned = _pruned_records(records)
        assert [
            (logged_text(r, "actor"), logged_text(r, "last_touched"), logged_text(r, "source")) for r in pruned
        ] == [(stale.actor, stale.last_touched.isoformat(), stale.source) for stale in report.stale_actors]
        assert all(
            record.getMessage().startswith(f"actor_credit_pruned_actor actor={record.__dict__['actor']} ")
            for record in pruned
        )
        [summary] = _summary_records(records, "actor_credit_pruned")
        assert records.index(summary) > max(records.index(record) for record in pruned)

    @pytest.mark.asyncio
    async def test_every_deleted_actor_is_logged_even_past_the_listing_bound(self, session: AsyncSession) -> None:
        await _seed_bulk(session, STALE)

        with capture_logs(retention_service.LOGGER, logging.INFO) as records:
            report = await _prune(session, dry_run=False)

        assert len(report.stale_actors) == retention_service.DEFAULT_LIST_LIMIT
        assert len(_pruned_records(records)) == BULK_ACTORS


class TestFloorReentryAfterPrune:
    @pytest.mark.asyncio
    async def test_re_entering_a_floor_after_a_pruned_progress_row_changes_nothing(
        self, session: AsyncSession
    ) -> None:
        """R12: a pruned ``actor_progress`` row restarts depth at 0; re-entry finds the stored floor and stops."""
        actor = "enemy:room:0:0"
        await ingest(
            session,
            [
                make_event(actor=actor, t_ticks=1000, ctx=make_ctx(hp_pct=100.0, floor=2)),
                make_event(actor=actor, t_ticks=2000, ctx=make_ctx(hp_pct=60.0, floor=2)),
            ],
        )
        assert await _floor_records(session, 3) == 1
        before = await _stored_document(session, settings.world_id, 3)

        await prune_stale_actors(
            session, older_than_days=OLDER_THAN, now=datetime.now(UTC) + timedelta(days=31), dry_run=False
        )
        assert await _progress(session, actor) is None

        with capture_logs(floor_service.LOGGER) as records:
            await ingest(session, [make_event(actor=actor, t_ticks=3000, ctx=make_ctx(hp_pct=60.0, floor=2))])

        assert await _floor_records(session, 3) == 1
        assert await _stored_document(session, settings.world_id, 3) == before
        session.expire_all()
        progress = await _progress(session, actor)
        assert progress is not None
        assert progress.last_seen_floor == 2
        assert not any(record.getMessage() == "floor_generation_failed" for record in records)


async def _stale_cli_rows(session: AsyncSession) -> None:
    stale = datetime.now(UTC) - timedelta(days=60)
    await _seed_actor(session, "enemy:room:0:0", _targets(stale))
    await _seed_actor(session, "npc:room:0:0", _targets(stale))
    await _seed_actor(session, "player:stale", _targets(stale))


class TestCli:
    @pytest.mark.asyncio
    async def test_an_explicit_window_is_a_dry_run_that_says_so(
        self, session: AsyncSession, capsys: pytest.CaptureFixture[str]
    ) -> None:
        await _stale_cli_rows(session)

        exit_code = await asyncio.to_thread(retention_cli.main, ["prune", "--older-than", "30"])

        out = capsys.readouterr().out
        assert exit_code == 0
        assert "DRY RUN" in out
        assert "older than:  30 days (explicit)" in out
        assert await _target_rows(session, "enemy:room:0:0") == 4

    @pytest.mark.asyncio
    async def test_prune_alone_uses_the_default_window(
        self, session: AsyncSession, capsys: pytest.CaptureFixture[str]
    ) -> None:
        await _stale_cli_rows(session)

        with capture_logs(retention_cli.LOGGER, logging.INFO) as records:
            exit_code = await asyncio.to_thread(retention_cli.main, ["prune"])

        assert exit_code == 0
        assert "older than:  30 days (default)" in capsys.readouterr().out
        [requested] = _summary_records(records, "retention_prune_requested")
        message = requested.getMessage()
        assert "older_than_source=default" in message
        assert "mode=dry-run" in message
        assert "list_all=False" in message
        assert logged_number(requested, "older_than_days") == OLDER_THAN
        assert logged_text(requested, "older_than_source") == "default"
        assert logged_text(requested, "mode") == "dry-run"
        assert requested.__dict__["list_all"] is False

    @pytest.mark.asyncio
    async def test_an_explicit_dry_run_leaves_the_rows(
        self, session: AsyncSession, capsys: pytest.CaptureFixture[str]
    ) -> None:
        await _stale_cli_rows(session)

        exit_code = await asyncio.to_thread(retention_cli.main, ["prune", "--dry-run"])

        assert exit_code == 0
        assert "DRY RUN" in capsys.readouterr().out
        assert await _target_rows(session, "enemy:room:0:0") == 4
        assert await _target_rows(session, "npc:room:0:0") == 4

    @pytest.mark.asyncio
    async def test_apply_deletes_only_hostile_and_npc_rows_and_lists_them_first(
        self, session: AsyncSession, capsys: pytest.CaptureFixture[str]
    ) -> None:
        await _stale_cli_rows(session)

        with capture_logs(retention_cli.LOGGER, logging.INFO) as records:
            exit_code = await asyncio.to_thread(retention_cli.main, ["prune", "--apply", "--older-than", "45"])

        out = capsys.readouterr().out
        assert exit_code == 0
        assert await _target_rows(session, "enemy:room:0:0") == 0
        assert await _target_rows(session, "npc:room:0:0") == 0
        assert await _target_rows(session, "player:stale") == 4
        assert "retention prune: APPLY, deleting the rows below" in out
        assert "deleted actor_progress rows: 2" in out
        assert "deleted vital_credit rows:   6" in out
        assert out.index("    enemy:room:0:0  ") < out.index("retention prune: APPLIED")
        [requested] = _summary_records(records, "retention_prune_requested")
        assert "older_than_source=explicit" in requested.getMessage()
        assert "mode=apply" in requested.getMessage()
        assert logged_text(requested, "older_than_source") == "explicit"
        assert logged_number(requested, "older_than_days") == 45

    @pytest.mark.asyncio
    async def test_the_listing_is_bounded_unless_list_all(
        self, session: AsyncSession, capsys: pytest.CaptureFixture[str]
    ) -> None:
        await _seed_bulk(session, datetime.now(UTC) - timedelta(days=60))

        await asyncio.to_thread(retention_cli.main, ["prune"])
        bounded = capsys.readouterr().out
        await asyncio.to_thread(retention_cli.main, ["prune", "--list-all"])
        unbounded = capsys.readouterr().out

        assert sum(line.startswith("    enemy:bulk:") for line in bounded.splitlines()) == 200
        assert "  showing 200 of 205 stale actors; add --list-all to see the rest" in bounded
        assert sum(line.startswith("    enemy:bulk:") for line in unbounded.splitlines()) == BULK_ACTORS
        assert "showing" not in unbounded
