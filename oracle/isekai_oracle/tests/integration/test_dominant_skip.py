"""A motif whose latest verdicts were all ``balance_dominant`` refusals is not asked about again (#862).

The history is the ``invention_job`` table, so these tests seed verdict rows and read what the
policy suppresses; the level-up offer, the one producer that consults it, is then checked against
the same seeded history. The key is ``(motif, tier)``, the tier read off each job's
``crossing_json`` (#931). A crossing on a suppressed motif is banked like any other since RFC 0017
A4: nothing the tracker latched is lost. No test here calls a model (D-LLM).
"""

from __future__ import annotations

import logging
from collections.abc import Callable, Collection
from datetime import UTC, datetime, timedelta

import pytest
from sqlalchemy import select
from sqlalchemy.ext.asyncio import AsyncSession
from sqlmodel import col

from isekai_oracle.balance.check import ACCEPTED, DOMINANT, HARMFUL
from isekai_oracle.contract.common import Verb
from isekai_oracle.core.config import settings
from isekai_oracle.invention import dominance
from isekai_oracle.invention.service import MIN_BALANCE_TIER
from isekai_oracle.models.activity_log import ActivityLog
from isekai_oracle.models.invention_job import InventionJob, JobStatus
from isekai_oracle.models.verb_proficiency import VerbProficiency
from isekai_oracle.services import invention_gate, link_service, offer_service
from isekai_oracle.services.crossing_bank_service import BankedMotif
from isekai_oracle.tests.helpers.events import make_ctx, make_event
from isekai_oracle.tests.helpers.invention import make_crossing
from isekai_oracle.tests.helpers.logs import capture_logs, logged_named, logged_text
from isekai_oracle.tests.integration.support.crossing_bank import bank_rows, seed_bank_row
from isekai_oracle.tests.integration.support.skills import GrantSkillFactory

pytestmark = pytest.mark.asyncio

STREAK = "mined:strike_streak"
SNEAK_OBSERVE = "sneak_observe"
RHYTHM = "mined:high_hp_rhythm"
DODGE_THEN_STRIKE = "dodge_then_strike"
DODGE_BURST = "dodge_burst"
SUPPRESSED = "crossing_suppressed_dominant"
"""A1's retired audit row type (#931): no new row of it is written since RFC 0017 A4."""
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
    **fields: object,
) -> None:
    """One committed job row with a verdict. ``fields`` set ``age_s`` (default 60), ``tier`` (default the lowest;
    ``None`` writes a crossing with no tier key, as a row from before the key) and the row's actor (default a
    seed player), parent or teacher."""
    age_s = fields.pop("age_s", 60.0)
    assert isinstance(age_s, int | float)
    tier = fields.pop("tier", MIN_BALANCE_TIER)
    session.add(
        InventionJob(
            **{"actor": "player:seed", **fields},
            motif_id=motif_id,
            status=status,
            balance_code=code,
            created_at=NOW - timedelta(seconds=age_s),
            crossing_json={} if tier is None else {"difficulty_tier": tier},
        )
    )
    await session.commit()


async def _refusals(
    session: AsyncSession, motif_id: str, count: int, *, first_age_s: float = 60.0, tier: int = MIN_BALANCE_TIER
) -> None:
    """``count`` dominant refusals at ``tier``, oldest first, the newest ``first_age_s`` old."""
    for index in range(count):
        await _verdict(session, motif_id, DOMINANT, age_s=first_age_s + (count - 1 - index) * 30, tier=tier)


async def _no_read(*_args: object, **_kwargs: object) -> object:
    msg = "the policy must not read the database here"
    raise AssertionError(msg)


async def _suppressed(
    session: AsyncSession, *motif_ids: str, tier: int = MIN_BALANCE_TIER, now: datetime = NOW
) -> set[str]:
    """The motifs suppressed at ``tier``, through ``suppressed_keys``."""
    keys = await dominance.suppressed_keys(session, {(motif_id, tier) for motif_id in motif_ids}, now=now)
    assert all(key_tier == tier for _, key_tier in keys)
    return {motif_id for motif_id, _ in keys}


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
        assert await _suppressed(session, STREAK, now=before_lapse) == {STREAK}
        assert await _suppressed(session, STREAK) == set()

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

    async def test_refusals_at_one_tier_do_not_suppress_another(self, session: AsyncSession) -> None:
        """#931: three dominant verdicts at tier 1 leave the motif open at tier 3, and the reverse."""
        await _refusals(session, STREAK, 3, tier=1)
        await _refusals(session, RHYTHM, 3, tier=3)

        assert await _suppressed(session, STREAK, tier=1) == {STREAK}
        assert await _suppressed(session, STREAK, tier=3) == set()
        assert await _suppressed(session, RHYTHM, tier=3) == {RHYTHM}
        assert await _suppressed(session, RHYTHM, tier=1) == set()

    async def test_a_run_is_counted_per_tier(self, session: AsyncSession) -> None:
        """A tier-3 refusal between tier-1 ones neither breaks nor joins the tier-1 run."""
        await _verdict(session, STREAK, DOMINANT, age_s=300, tier=1)
        await _verdict(session, STREAK, ACCEPTED, age_s=200, tier=3)
        await _verdict(session, STREAK, DOMINANT, age_s=100, tier=1)
        await _verdict(session, STREAK, DOMINANT, age_s=60, tier=1)

        assert await _suppressed(session, STREAK, tier=1) == {STREAK}

    async def test_one_request_reads_each_distinct_motif_and_tier(self, session: AsyncSession) -> None:
        await _refusals(session, STREAK, 3, first_age_s=300, tier=1)
        await _refusals(session, STREAK, 4, tier=3)
        await _refusals(session, RHYTHM, 3, tier=3)

        requested = [(STREAK, 1), (STREAK, 1), (STREAK, 2), (STREAK, 3), (RHYTHM, 1)]
        assert await dominance.suppressed_keys(session, requested, now=NOW) == {(STREAK, 1), (STREAK, 3)}

    async def test_a_row_with_no_tier_reads_as_the_lowest_tier(self, session: AsyncSession) -> None:
        for index in range(3):
            await _verdict(session, STREAK, DOMINANT, age_s=60 + index, tier=None)

        assert await _suppressed(session, STREAK, tier=MIN_BALANCE_TIER) == {STREAK}
        assert await _suppressed(session, STREAK, tier=MIN_BALANCE_TIER + 1) == set()

    async def test_a_gate_on_record_does_not_refuse_so_nothing_is_suppressed(
        self, session: AsyncSession, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        await _refusals(session, STREAK, 5)
        monkeypatch.setattr(settings, "balance_gate", "record")
        monkeypatch.setattr(session, "execute", _no_read)

        assert await _suppressed(session, STREAK) == set()


class TestTheCrossingProducer:
    """#931 (RFC 0017 A4): the crossing producer no longer consults the policy; a suppressed crossing banks."""

    async def test_a_crossing_on_a_suppressed_motif_banks_and_writes_no_audit_row(self, session: AsyncSession) -> None:
        await _refusals(session, STREAK, 3, first_age_s=1)
        suppressed = make_crossing(actor="player:fourth", motif_id=STREAK, event_ids=("e-suppressed",))
        passing = make_crossing(actor="player:fourth", motif_id=RHYTHM, event_ids=("e-passing",))
        events = [
            make_event(id=crossing.event_ids[-1], actor="player:fourth", ctx=make_ctx(floor=1))
            for crossing in (suppressed, passing)
        ]

        with capture_logs(dominance.LOGGER, logging.INFO) as records:
            outcome = await link_service._bank_crossings(session, [suppressed, passing], events)

        assert (outcome.skipped, outcome.test_floor, outcome.banked) == (0, 0, 2)
        assert sorted(row.motif_id for row in await bank_rows(session, "player:fourth")) == sorted([RHYTHM, STREAK])
        assert logged_named(records, dominance.MOTIF_SKIPPED_DOMINANT) == []
        rows = (await session.execute(select(ActivityLog).where(col(ActivityLog.resource_type) == SUPPRESSED))).all()
        assert rows == []

    async def test_a_held_motif_is_still_skipped_as_held(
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

    async def test_the_partition_makes_no_dominance_read(
        self, session: AsyncSession, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        await _refusals(session, STREAK, 3, first_age_s=1)
        monkeypatch.setattr(dominance, "suppressed_keys", _no_read)

        to_bank, skipped = await link_service._partition_held_crossings(
            session, [make_crossing(actor="player:fourth", motif_id=STREAK)]
        )

        assert [c.motif_id for c in to_bank] == [STREAK]
        assert skipped == []


class TestTheOfferProducer:
    async def test_a_suppressed_motif_gives_its_slot_to_the_next_ranked_one_and_is_logged(
        self, session: AsyncSession, actor_factory: Callable[[], str]
    ) -> None:
        actor = actor_factory()
        await seed_bank_row(session, actor, DODGE_THEN_STRIKE, score=30.0)
        await seed_bank_row(session, actor, SNEAK_OBSERVE, score=5.0)
        assert [row.motif_id for row in await offer_service._select_candidates(session, actor)] == [
            DODGE_THEN_STRIKE,
            SNEAK_OBSERVE,
        ]
        await _refusals(session, DODGE_THEN_STRIKE, 3, first_age_s=1)

        with capture_logs(dominance.LOGGER, logging.INFO) as records:
            picked = await offer_service._select_candidates(session, actor)

        assert [row.motif_id for row in picked] == [SNEAK_OBSERVE]
        skips = logged_named(records, dominance.MOTIF_SKIPPED_DOMINANT)
        assert [(logged_text(r, "source"), logged_text(r, "motif_id")) for r in skips] == [
            (invention_gate.SOURCE_OFFER, DODGE_THEN_STRIKE)
        ]

    async def test_a_motif_is_skipped_by_its_banked_tier(
        self, session: AsyncSession, actor_factory: Callable[[], str]
    ) -> None:
        """#931: refusals at tier 1 do not cost a motif banked at tier 3 its slot; refusals at tier 3 do."""
        actor = actor_factory()
        await seed_bank_row(session, actor, DODGE_THEN_STRIKE, score=30.0, difficulty_tier=3)
        await seed_bank_row(session, actor, SNEAK_OBSERVE, score=5.0)
        await _refusals(session, DODGE_THEN_STRIKE, 3, first_age_s=1, tier=1)

        assert [row.motif_id for row in await offer_service._select_candidates(session, actor)] == [
            DODGE_THEN_STRIKE,
            SNEAK_OBSERVE,
        ]

        await _refusals(session, DODGE_THEN_STRIKE, 3, first_age_s=1, tier=3)

        assert [row.motif_id for row in await offer_service._select_candidates(session, actor)] == [SNEAK_OBSERVE]

    async def test_a_held_suppressed_motif_is_not_logged_as_skipped(
        self, session: AsyncSession, actor_factory: Callable[[], str], grant_skill: GrantSkillFactory
    ) -> None:
        actor = actor_factory()
        await grant_skill(actor, motif_id=DODGE_THEN_STRIKE)
        await seed_bank_row(session, actor, DODGE_THEN_STRIKE, score=30.0)
        await seed_bank_row(session, actor, SNEAK_OBSERVE, score=5.0)
        await _refusals(session, DODGE_THEN_STRIKE, 3, first_age_s=1)

        with capture_logs(dominance.LOGGER, logging.INFO) as records:
            picked = await offer_service._select_candidates(session, actor)

        assert [row.motif_id for row in picked] == [SNEAK_OBSERVE]
        assert logged_named(records, dominance.MOTIF_SKIPPED_DOMINANT) == []

    async def test_a_motif_past_its_cooldown_is_offered_again_as_the_probe(
        self, session: AsyncSession, actor_factory: Callable[[], str]
    ) -> None:
        actor = actor_factory()
        await seed_bank_row(session, actor, DODGE_THEN_STRIKE, score=30.0)
        await _refusals(session, DODGE_THEN_STRIKE, 3, first_age_s=21700)
        before_lapse = NOW - timedelta(seconds=200)
        assert await _suppressed(session, DODGE_THEN_STRIKE, now=before_lapse) == {DODGE_THEN_STRIKE}

        picked = await offer_service._select_candidates(session, actor)

        assert [row.motif_id for row in picked] == [DODGE_THEN_STRIKE]

    async def test_an_offer_whose_only_motif_is_suppressed_has_no_candidates(
        self, session: AsyncSession, actor_factory: Callable[[], str]
    ) -> None:
        """No candidate means the offer answers exhausted at once, and the game falls back to canned upgrades."""
        actor = actor_factory()
        await seed_bank_row(session, actor, DODGE_THEN_STRIKE, score=30.0)
        await _refusals(session, DODGE_THEN_STRIKE, 3, first_age_s=1)

        assert await offer_service._select_candidates(session, actor) == []

    async def test_the_verb_fallback_leaves_out_a_suppressed_motif_and_says_so(
        self, session: AsyncSession, actor_factory: Callable[[], str]
    ) -> None:
        actor = actor_factory()
        session.add(VerbProficiency(actor=actor, verb=Verb.DODGE, use_count=12.0))
        await session.commit()
        assert await offer_service._select_candidates(session, actor) == [
            BankedMotif(motif_id=DODGE_BURST, score=0.0, difficulty_tier=MIN_BALANCE_TIER, event_ids=())
        ]
        await _refusals(session, DODGE_BURST, 3, first_age_s=1)

        with capture_logs(dominance.LOGGER, logging.INFO) as records:
            picked = await offer_service._select_candidates(session, actor)

        assert picked == []
        skips = logged_named(records, dominance.MOTIF_SKIPPED_DOMINANT)
        assert [(logged_text(r, "source"), logged_text(r, "motif_id")) for r in skips] == [
            (invention_gate.SOURCE_OFFER, DODGE_BURST)
        ]

    async def test_a_bank_pick_costs_no_fallback_read(
        self, session: AsyncSession, actor_factory: Callable[[], str], monkeypatch: pytest.MonkeyPatch
    ) -> None:
        actor = actor_factory()
        await seed_bank_row(session, actor, SNEAK_OBSERVE, score=5.0, difficulty_tier=2)
        real = dominance.suppressed_keys
        asked: list[set[tuple[str, int]]] = []

        async def spy(
            db: AsyncSession, keys: Collection[tuple[str, int]], *, now: datetime | None = None
        ) -> set[tuple[str, int]]:
            asked.append(set(keys))
            return await real(db, keys, now=now)

        monkeypatch.setattr(dominance, "suppressed_keys", spy)

        await offer_service._select_candidates(session, actor)

        assert asked == [{(SNEAK_OBSERVE, 2)}]
