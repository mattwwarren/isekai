"""A motif whose latest verdicts were all ``balance_dominant`` refusals is not asked about again (#862).

The history is the ``invention_job`` table, so these tests seed verdict rows and read what the
policy suppresses; the two producers (a link crossing at bank time, RFC 0017 A1, and a level-up
offer) are then checked against the same seeded history. A suppressed crossing banks nothing and
writes one ``crossing_suppressed_dominant`` audit row (#931's trace). No test here calls a model
(D-LLM).
"""

from __future__ import annotations

import logging
from collections.abc import Callable, Collection
from datetime import UTC, datetime, timedelta

import pytest
from sqlalchemy.ext.asyncio import AsyncSession

from isekai_oracle.balance.check import ACCEPTED, DOMINANT, HARMFUL
from isekai_oracle.contract.common import Verb
from isekai_oracle.core.config import settings
from isekai_oracle.invention import dominance
from isekai_oracle.models.invention_job import InventionJob, JobStatus
from isekai_oracle.models.verb_proficiency import VerbProficiency
from isekai_oracle.services import invention_gate, link_service, offer_service
from isekai_oracle.tests.helpers.events import make_ctx, make_event
from isekai_oracle.tests.helpers.invention import make_crossing
from isekai_oracle.tests.helpers.logs import capture_logs, logged_named, logged_text
from isekai_oracle.tests.integration.support.crossing_bank import bank_rows, suppression_rows
from isekai_oracle.tests.integration.support.invention import track_motif
from isekai_oracle.tests.integration.support.skills import GrantSkillFactory

pytestmark = pytest.mark.asyncio

STREAK = "mined:strike_streak"
SNEAK_OBSERVE = "sneak_observe"
RHYTHM = "mined:high_hp_rhythm"
DODGE_THEN_STRIKE = "dodge_then_strike"
DODGE_BURST = "dodge_burst"
NOW = datetime.now(UTC)
"""Real time at import: the producers read the clock themselves, so the seeded ages must be relative to it."""


@pytest.fixture(autouse=True)
def _policy_on(monkeypatch: pytest.MonkeyPatch) -> None:
    """Pin the shipped defaults, so a developer's .env cannot move the arithmetic."""
    monkeypatch.setattr(settings, "oracle_dominant_skip_after", 3)
    monkeypatch.setattr(settings, "oracle_dominant_skip_cooldown_s", 21600.0)
    monkeypatch.setattr(settings, "balance_gate", "enforce")


async def _verdict(
    session: AsyncSession,
    motif_id: str,
    code: str | None,
    *,
    status: JobStatus = JobStatus.REJECTED,
    age_s: float = 60.0,
    **fields: str,
) -> None:
    """One committed job row with a verdict; ``fields`` name its actor (default a seed player), parent or teacher."""
    session.add(
        InventionJob(
            **{"actor": "player:seed", **fields},
            motif_id=motif_id,
            status=status,
            balance_code=code,
            created_at=NOW - timedelta(seconds=age_s),
        )
    )
    await session.commit()


async def _refusals(session: AsyncSession, motif_id: str, count: int, *, first_age_s: float = 60.0) -> None:
    """``count`` dominant refusals, oldest first, the newest ``first_age_s`` old."""
    for index in range(count):
        await _verdict(session, motif_id, DOMINANT, age_s=first_age_s + (count - 1 - index) * 30)


async def _no_read(*_args: object, **_kwargs: object) -> object:
    msg = "the policy must not read the database here"
    raise AssertionError(msg)


async def _suppressed(session: AsyncSession, *motif_ids: str) -> set[str]:
    return await dominance.suppressed_motifs(session, motif_ids, now=NOW)


class TestWhichMotifsAreSuppressed:
    async def test_three_dominant_refusals_in_a_row_suppress_the_motif(self, session: AsyncSession) -> None:
        await _refusals(session, STREAK, 3)

        assert await _suppressed(session, STREAK) == {STREAK}

    async def test_two_are_not_enough(self, session: AsyncSession) -> None:
        await _refusals(session, STREAK, 2)

        assert await _suppressed(session, STREAK) == set()

    async def test_a_pass_among_the_latest_three_breaks_the_run(self, session: AsyncSession) -> None:
        await _verdict(session, STREAK, DOMINANT, age_s=300)
        await _verdict(session, STREAK, ACCEPTED, age_s=200)
        await _verdict(session, STREAK, DOMINANT, age_s=100)
        await _verdict(session, STREAK, DOMINANT, age_s=60)

        assert await _suppressed(session, STREAK) == set()

    async def test_an_old_pass_behind_three_refusals_does_not_save_the_motif(self, session: AsyncSession) -> None:
        await _verdict(session, STREAK, ACCEPTED, status=JobStatus.OFFERED, age_s=900)
        await _refusals(session, STREAK, 3)

        assert await _suppressed(session, STREAK) == {STREAK}

    async def test_a_harmful_verdict_is_not_a_dominant_one(self, session: AsyncSession) -> None:
        await _refusals(session, STREAK, 2)
        await _verdict(session, STREAK, HARMFUL, age_s=10)

        assert await _suppressed(session, STREAK) == set()

    async def test_the_cooldown_lets_a_probe_through(self, session: AsyncSession) -> None:
        await _refusals(session, STREAK, 3, first_age_s=21601)

        assert await _suppressed(session, STREAK) == set()

    async def test_the_cooldown_boundary_holds_on_both_sides(self, session: AsyncSession) -> None:
        """The same three rows: suppressed 100 s before the cooldown lapses, free once it has."""
        await _refusals(session, STREAK, 3, first_age_s=21700)

        before_lapse = NOW - timedelta(seconds=200)
        assert await dominance.suppressed_motifs(session, [STREAK], now=before_lapse) == {STREAK}
        assert await dominance.suppressed_motifs(session, [STREAK], now=NOW) == set()

    async def test_a_probe_that_is_dominant_restarts_the_cooldown(self, session: AsyncSession) -> None:
        await _refusals(session, STREAK, 3, first_age_s=21601)

        await _verdict(session, STREAK, DOMINANT, age_s=5)

        assert await _suppressed(session, STREAK) == {STREAK}

    async def test_a_dominant_verdict_that_was_granted_under_record_does_not_count(
        self, session: AsyncSession
    ) -> None:
        for age_s in (200, 100, 60):
            await _verdict(session, STREAK, DOMINANT, status=JobStatus.GRANTED, age_s=age_s)

        assert await _suppressed(session, STREAK) == set()

    async def test_a_job_with_no_verdict_is_not_a_row_of_the_run(self, session: AsyncSession) -> None:
        await _refusals(session, STREAK, 3)
        await _verdict(session, STREAK, None, status=JobStatus.FAILED, age_s=5)

        assert await _suppressed(session, STREAK) == {STREAK}

    async def test_evolution_and_taught_jobs_are_neither_counted_nor_suppressed(self, session: AsyncSession) -> None:
        for index in range(3):
            await _verdict(session, STREAK, DOMINANT, age_s=60 + index, parent_skill_id="skill:parent")
            await _verdict(session, RHYTHM, DOMINANT, age_s=60 + index, teacher_persona_id="persona:r0:1:0")

        assert await _suppressed(session, STREAK, RHYTHM) == set()

    async def test_motifs_are_judged_apart_and_across_actors(self, session: AsyncSession) -> None:
        """Dominance follows the motif: three different players' refusals suppress it for a fourth."""
        for index, actor in enumerate(("player:a", "player:b", "player:c")):
            await _verdict(session, STREAK, DOMINANT, actor=actor, age_s=60 + index)
        await _refusals(session, RHYTHM, 2)

        assert await _suppressed(session, STREAK, RHYTHM, DODGE_THEN_STRIKE) == {STREAK}

    async def test_the_run_length_is_the_setting(self, session: AsyncSession, monkeypatch: pytest.MonkeyPatch) -> None:
        await _refusals(session, STREAK, 3)
        monkeypatch.setattr(settings, "oracle_dominant_skip_after", 4)

        assert await _suppressed(session, STREAK) == set()

    async def test_zero_turns_the_policy_off_without_a_read(
        self, session: AsyncSession, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        await _refusals(session, STREAK, 5)
        monkeypatch.setattr(settings, "oracle_dominant_skip_after", 0)
        monkeypatch.setattr(session, "execute", _no_read)

        assert await _suppressed(session, STREAK) == set()

    async def test_no_motifs_is_no_read(self, session: AsyncSession, monkeypatch: pytest.MonkeyPatch) -> None:
        monkeypatch.setattr(session, "execute", _no_read)

        assert await _suppressed(session) == set()

    async def test_a_gate_on_record_does_not_refuse_so_nothing_is_suppressed(
        self, session: AsyncSession, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        await _refusals(session, STREAK, 5)
        monkeypatch.setattr(settings, "balance_gate", "record")
        monkeypatch.setattr(session, "execute", _no_read)

        assert await _suppressed(session, STREAK) == set()


class TestTheCrossingProducer:
    async def test_a_crossing_on_a_suppressed_motif_banks_nothing_and_says_so(self, session: AsyncSession) -> None:
        await _refusals(session, STREAK, 3, first_age_s=1)
        suppressed = make_crossing(actor="player:fourth", motif_id=STREAK)
        passing = make_crossing(actor="player:fourth", motif_id=RHYTHM)

        with capture_logs(dominance.LOGGER, logging.INFO) as records:
            to_bank, skipped = await link_service._partition_held_crossings(session, [suppressed, passing])

        assert [c.motif_id for c in to_bank] == [RHYTHM]
        assert [c.motif_id for c in skipped] == [STREAK]
        skip = next(r for r in records if r.getMessage() == dominance.MOTIF_SKIPPED_DOMINANT)
        assert (logged_text(skip, "source"), logged_text(skip, "motif_id")) == (
            invention_gate.SOURCE_CROSSING,
            STREAK,
        )

    async def test_a_held_motif_is_logged_as_held_never_as_suppressed(
        self, session: AsyncSession, grant_skill: GrantSkillFactory
    ) -> None:
        await grant_skill("player:holder", motif_id=STREAK)
        await _refusals(session, STREAK, 3, first_age_s=1)
        crossing = make_crossing(actor="player:holder", motif_id=STREAK)

        with (
            capture_logs(dominance.LOGGER, logging.INFO) as dominance_records,
            capture_logs(link_service.LOGGER, logging.INFO) as link_records,
        ):
            to_bank, skipped = await link_service._partition_held_crossings(session, [crossing])

        assert to_bank == []
        assert len(skipped) == 1
        assert len(logged_named(link_records, link_service.LINK_CROSSING_SKIPPED_HELD)) == 1
        assert logged_named(dominance_records, dominance.MOTIF_SKIPPED_DOMINANT) == []

    async def test_a_held_crossing_costs_no_suppression_read(
        self, session: AsyncSession, grant_skill: GrantSkillFactory, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        await grant_skill("player:holder", motif_id=STREAK)
        real = dominance.suppressed_motifs
        asked: list[set[str]] = []

        async def spy(db: AsyncSession, motif_ids: Collection[str], *, now: datetime | None = None) -> set[str]:
            asked.append(set(motif_ids))
            return await real(db, motif_ids, now=now)

        monkeypatch.setattr(dominance, "suppressed_motifs", spy)

        await link_service._partition_held_crossings(session, [make_crossing(actor="player:holder", motif_id=STREAK)])

        assert asked == [set()]

    async def test_a_suppressed_crossing_writes_one_audit_row(self, session: AsyncSession) -> None:
        await _refusals(session, STREAK, 3, first_age_s=1)
        suppressed = make_crossing(actor="player:fourth", motif_id=STREAK, score=9.5, difficulty_tier=2)

        await link_service._partition_held_crossings(session, [suppressed])

        [row] = await suppression_rows(session, "player:fourth")
        assert row.resource_type == dominance.CROSSING_SUPPRESSED_RESOURCE_TYPE
        assert row.details == {
            "actor": "player:fourth",
            "motif_id": STREAK,
            "score": 9.5,
            "difficulty_tier": 2,
            "reason": "dominant_motif",
            "run_length": 3,
            "cooldown_s": 21600.0,
        }

    async def test_a_held_or_a_passing_crossing_writes_no_audit_row(
        self, session: AsyncSession, grant_skill: GrantSkillFactory
    ) -> None:
        await grant_skill("player:holder", motif_id=STREAK)
        await _refusals(session, STREAK, 3, first_age_s=1)

        await link_service._partition_held_crossings(
            session,
            [
                make_crossing(actor="player:holder", motif_id=STREAK),
                make_crossing(actor="player:passer", motif_id=RHYTHM),
            ],
        )

        assert await suppression_rows(session, "player:holder") == []
        assert await suppression_rows(session, "player:passer") == []

    async def test_at_bank_time_the_suppressed_crossing_banks_nothing_and_the_passing_one_banks(
        self, session: AsyncSession
    ) -> None:
        await _refusals(session, STREAK, 3, first_age_s=1)
        suppressed = make_crossing(actor="player:fourth", motif_id=STREAK, event_ids=("e-suppressed",))
        passing = make_crossing(actor="player:fourth", motif_id=RHYTHM, event_ids=("e-passing",))
        events = [
            make_event(id=crossing.event_ids[-1], actor="player:fourth", ctx=make_ctx(floor=1))
            for crossing in (suppressed, passing)
        ]

        outcome = await link_service._bank_crossings(session, [suppressed, passing], events)

        assert (outcome.skipped, outcome.test_floor, outcome.banked) == (1, 0, 1)
        assert [row.motif_id for row in await bank_rows(session, "player:fourth")] == [RHYTHM]
        assert len(await suppression_rows(session, "player:fourth")) == 1

    async def test_a_suppressed_crossing_on_a_test_floor_writes_no_audit_row(self, session: AsyncSession) -> None:
        await _refusals(session, STREAK, 3, first_age_s=1)
        suppressed = make_crossing(actor="player:fourth", motif_id=STREAK, event_ids=("e-floor-five",))
        events = [make_event(id="e-floor-five", actor="player:fourth", ctx=make_ctx(floor=5))]

        outcome = await link_service._bank_crossings(session, [suppressed], events)

        assert (outcome.skipped, outcome.test_floor, outcome.banked) == (0, 1, 0)
        assert await suppression_rows(session, "player:fourth") == []
        assert await bank_rows(session, "player:fourth") == []


class TestTheOfferProducer:
    async def test_a_suppressed_motif_gives_its_slot_to_the_next_ranked_one_and_is_logged(
        self, session: AsyncSession, actor_factory: Callable[[], str]
    ) -> None:
        actor = actor_factory()
        await track_motif(session, actor, DODGE_THEN_STRIKE, 30.0)
        await track_motif(session, actor, SNEAK_OBSERVE, 5.0)
        assert [m for m, _ in await offer_service._select_candidates(session, actor)] == [
            DODGE_THEN_STRIKE,
            SNEAK_OBSERVE,
        ]
        await _refusals(session, DODGE_THEN_STRIKE, 3, first_age_s=1)

        with capture_logs(dominance.LOGGER, logging.INFO) as records:
            picked = await offer_service._select_candidates(session, actor)

        assert [motif_id for motif_id, _ in picked] == [SNEAK_OBSERVE]
        skips = logged_named(records, dominance.MOTIF_SKIPPED_DOMINANT)
        assert [(logged_text(r, "source"), logged_text(r, "motif_id")) for r in skips] == [
            (invention_gate.SOURCE_OFFER, DODGE_THEN_STRIKE)
        ]

    async def test_a_held_suppressed_motif_is_not_logged_as_skipped(
        self, session: AsyncSession, actor_factory: Callable[[], str], grant_skill: GrantSkillFactory
    ) -> None:
        actor = actor_factory()
        await grant_skill(actor, motif_id=DODGE_THEN_STRIKE)
        await track_motif(session, actor, DODGE_THEN_STRIKE, 30.0)
        await track_motif(session, actor, SNEAK_OBSERVE, 5.0)
        await _refusals(session, DODGE_THEN_STRIKE, 3, first_age_s=1)

        with capture_logs(dominance.LOGGER, logging.INFO) as records:
            picked = await offer_service._select_candidates(session, actor)

        assert [motif_id for motif_id, _ in picked] == [SNEAK_OBSERVE]
        assert logged_named(records, dominance.MOTIF_SKIPPED_DOMINANT) == []

    async def test_a_motif_past_its_cooldown_is_offered_again_as_the_probe(
        self, session: AsyncSession, actor_factory: Callable[[], str]
    ) -> None:
        actor = actor_factory()
        await track_motif(session, actor, DODGE_THEN_STRIKE, 30.0)
        await _refusals(session, DODGE_THEN_STRIKE, 3, first_age_s=21700)
        before_lapse = NOW - timedelta(seconds=200)
        assert await dominance.suppressed_motifs(session, [DODGE_THEN_STRIKE], now=before_lapse) == {DODGE_THEN_STRIKE}

        picked = await offer_service._select_candidates(session, actor)

        assert [motif_id for motif_id, _ in picked] == [DODGE_THEN_STRIKE]

    async def test_an_offer_whose_only_motif_is_suppressed_has_no_candidates(
        self, session: AsyncSession, actor_factory: Callable[[], str]
    ) -> None:
        """No candidate means the offer answers exhausted at once, and the game falls back to canned upgrades."""
        actor = actor_factory()
        await track_motif(session, actor, DODGE_THEN_STRIKE, 30.0)
        await _refusals(session, DODGE_THEN_STRIKE, 3, first_age_s=1)

        assert await offer_service._select_candidates(session, actor) == []

    async def test_the_verb_fallback_leaves_out_a_suppressed_motif_and_says_so(
        self, session: AsyncSession, actor_factory: Callable[[], str]
    ) -> None:
        actor = actor_factory()
        session.add(VerbProficiency(actor=actor, verb=Verb.DODGE, use_count=12.0))
        await session.commit()
        assert await offer_service._select_candidates(session, actor) == [(DODGE_BURST, 0.0)]
        await _refusals(session, DODGE_BURST, 3, first_age_s=1)

        with capture_logs(dominance.LOGGER, logging.INFO) as records:
            picked = await offer_service._select_candidates(session, actor)

        assert picked == []
        skips = logged_named(records, dominance.MOTIF_SKIPPED_DOMINANT)
        assert [(logged_text(r, "source"), logged_text(r, "motif_id")) for r in skips] == [
            (invention_gate.SOURCE_OFFER, DODGE_BURST)
        ]

    async def test_a_tracker_pick_costs_no_fallback_read(
        self, session: AsyncSession, actor_factory: Callable[[], str], monkeypatch: pytest.MonkeyPatch
    ) -> None:
        actor = actor_factory()
        await track_motif(session, actor, SNEAK_OBSERVE, 5.0)
        real = dominance.suppressed_motifs
        asked: list[set[str]] = []

        async def spy(db: AsyncSession, motif_ids: Collection[str], *, now: datetime | None = None) -> set[str]:
            asked.append(set(motif_ids))
            return await real(db, motif_ids, now=now)

        monkeypatch.setattr(dominance, "suppressed_motifs", spy)

        await offer_service._select_candidates(session, actor)

        assert asked == [{SNEAK_OBSERVE}]
