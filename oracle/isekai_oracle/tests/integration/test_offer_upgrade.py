"""The level-up offer built from the bank, upgrades included (RFC 0017 A4, proposals D-HELDCAP and D-OFFERGEN).

An upgrade-capable socket (``OfferAsk.reads_upgrades``) gets the held-cap mix: upgrade
candidates (an evolve of one held skill or a fusion of two, generated, validated and
balance-checked before the menu is shown) and new skills from the crossing bank, no bare
``evolve``/``fuse`` entries. A legacy socket gets the pre-A4 shape.

D-LLM: every model call here is a ``StubClient``; balance is accepted (``accept_every_skill``).
"""

from __future__ import annotations

import logging
from datetime import UTC, datetime

import pytest
from sqlalchemy import select
from sqlalchemy.ext.asyncio import AsyncSession
from sqlmodel import col

from isekai_oracle.contract.link_offer import OfferCandidate
from isekai_oracle.contract.skill import Skill
from isekai_oracle.domain.skill_progress import FUSE_PAIR_COUNT
from isekai_oracle.invention import service as invention_service
from isekai_oracle.models.activity_log import ActivityLog
from isekai_oracle.models.invention_job import InventionJob, JobStatus
from isekai_oracle.services import link_service, offer_service, offer_upgrade_service
from isekai_oracle.tests.helpers.invention import StubClient, _serve, valid_response
from isekai_oracle.tests.helpers.logs import capture_logs, logged_list, logged_named, logged_text
from isekai_oracle.tests.integration.support.captures import pin_world_flavor
from isekai_oracle.tests.integration.support.crossing_bank import seed_bank_row
from isekai_oracle.tests.integration.support.invention import patch_accepting_balance
from isekai_oracle.tests.integration.support.offers import (
    _delivered,
    _offer_rows,
    _request,
    _seed_candidate,
)
from isekai_oracle.tests.integration.support.runs import seed_run
from isekai_oracle.tests.integration.support.skills import (
    PAIR_EPOCH,
    GrantSkillFactory,
    _evolved_at,
    _held_ids,
    pair_counts,
    seed_pair_count,
)

pytestmark = pytest.mark.asyncio

DODGE_THEN_STRIKE = "dodge_then_strike"
PARRY_THEN_STRIKE = "parry_then_strike"
SNEAK_OBSERVE = "sneak_observe"
TRAINED = 30.0
"""Above ``EVOLVE_USAGE_GATE`` (25.0): the skill may be offered for evolution."""


@pytest.fixture(autouse=True)
def pinned_world_flavor(monkeypatch: pytest.MonkeyPatch) -> None:
    pin_world_flavor(monkeypatch)


@pytest.fixture(autouse=True)
def accept_every_skill(monkeypatch: pytest.MonkeyPatch) -> None:
    patch_accepting_balance(monkeypatch)


@pytest.fixture
def model(monkeypatch: pytest.MonkeyPatch) -> StubClient:
    """One stub every candidate job resolves; ``calls`` counts the model calls the offer cost."""
    return _serve(monkeypatch, StubClient(valid_response()))


def _upgrades(candidates: tuple[Skill, ...]) -> list[OfferCandidate]:
    return [c for c in candidates if isinstance(c, OfferCandidate) and c.upgrade is not None]


def _news(candidates: tuple[Skill, ...]) -> list[Skill]:
    return [c for c in candidates if not (isinstance(c, OfferCandidate) and c.upgrade is not None)]


async def _new_skill_jobs(session: AsyncSession, offer_id: str) -> list[InventionJob]:
    return [job for job in await _offer_rows(session, offer_id) if job.parent_skill_id is None]


async def _pair(
    grant_skill: GrantSkillFactory, session: AsyncSession, actor: str, count: int, proficiency: float = 0.0
) -> tuple[str, str]:
    """Two runnable skills (shipped triggers, elder first) and their pair count; untrained unless told."""
    await grant_skill(
        actor, id="skill:a-elder", motif_id=DODGE_THEN_STRIKE, granted_at=PAIR_EPOCH, proficiency=proficiency
    )
    await grant_skill(
        actor,
        id="skill:b-younger",
        motif_id=PARRY_THEN_STRIKE,
        granted_at=PAIR_EPOCH.replace(minute=1),
        proficiency=proficiency,
    )
    await seed_pair_count(session, actor, "skill:a-elder", "skill:b-younger", count)
    return "skill:a-elder", "skill:b-younger"


async def _bank_two(session: AsyncSession, actor: str) -> None:
    """Two banked motifs of distinct primary verbs that no seeded skill holds: two new-skill options."""
    await seed_bank_row(session, actor, SNEAK_OBSERVE, score=9.0)
    await seed_bank_row(session, actor, "dodge_burst", score=8.0)


async def _decline(session: AsyncSession, offer_id: str) -> None:
    await offer_service.resolve_offer_choice(session, offer_id=offer_id, skill_id=None, declined=True)


class TestUpgradeCandidates:
    async def test_a_ready_evolution_is_offered_as_an_upgrade_candidate(
        self, session: AsyncSession, actor: str, grant_skill: GrantSkillFactory, model: StubClient
    ) -> None:
        await grant_skill(actor, id="skill:ready", proficiency=TRAINED)

        ready = await _request(session, actor, "offer:up:1", reads_upgrades=True)

        (candidate,) = ready.candidates
        assert isinstance(candidate, OfferCandidate)
        assert candidate.upgrade is not None
        assert candidate.upgrade.model_dump() == {"kind": "evolve", "parents": ["skill:ready"]}
        assert candidate.lineage[-1:] == ["skill:ready"]
        assert (ready.exhausted, ready.evolve, ready.fuse) == (False, (), ())
        (row,) = await _offer_rows(session, "offer:up:1")
        assert (row.status, row.parent_skill_id, row.offer_id) == (JobStatus.OFFERED, "skill:ready", "offer:up:1")
        assert (row.response_json or {})["skill"]["id"] == candidate.id
        assert model.calls == 1

    async def test_an_untrained_or_already_evolved_skill_is_not_offered(
        self, session: AsyncSession, actor: str, grant_skill: GrantSkillFactory, model: StubClient
    ) -> None:
        await grant_skill(actor, id="skill:weak", proficiency=24.9)
        await grant_skill(actor, id="skill:spent", proficiency=TRAINED, evolved_at=datetime.now(UTC))

        ready = await _request(session, actor, "offer:up:2", reads_upgrades=True)

        assert _upgrades(ready.candidates) == []
        assert model.calls == 0

    async def test_a_ready_fusion_is_offered_elder_first(
        self, session: AsyncSession, actor: str, grant_skill: GrantSkillFactory, model: StubClient
    ) -> None:
        elder, younger = await _pair(grant_skill, session, actor, FUSE_PAIR_COUNT)

        ready = await _request(session, actor, "offer:up:3", reads_upgrades=True)

        (candidate,) = _upgrades(ready.candidates)
        assert candidate.upgrade is not None
        assert candidate.upgrade.model_dump() == {"kind": "fuse", "parents": [elder, younger]}
        assert candidate.lineage[-2:] == [elder, younger]

    async def test_a_pair_below_the_count_is_not_offered(
        self, session: AsyncSession, actor: str, grant_skill: GrantSkillFactory, model: StubClient
    ) -> None:
        await _pair(grant_skill, session, actor, FUSE_PAIR_COUNT - 1)

        ready = await _request(session, actor, "offer:up:4", reads_upgrades=True)

        assert _upgrades(ready.candidates) == []


class TestTheShare:
    async def test_at_the_cap_every_candidate_is_an_upgrade(
        self, session: AsyncSession, actor: str, grant_skill: GrantSkillFactory, model: StubClient
    ) -> None:
        for index in range(3):
            await grant_skill(actor, id=f"skill:{index}", proficiency=TRAINED)
        await seed_bank_row(session, actor, SNEAK_OBSERVE, score=9.0)

        ready = await _request(session, actor, "offer:share:cap", reads_upgrades=True)

        assert len(_upgrades(ready.candidates)) == 3
        assert _news(ready.candidates) == []
        assert await _new_skill_jobs(session, "offer:share:cap") == []

    @pytest.mark.parametrize("split", [(1, 1, 2), (2, 2, 1)], ids=["held-1", "held-2"])
    @pytest.mark.usefixtures("model")
    async def test_below_the_cap_the_share_splits_the_menu(
        self, session: AsyncSession, actor: str, grant_skill: GrantSkillFactory, split: tuple[int, int, int]
    ) -> None:
        held, upgrades, news = split
        for index in range(held):
            await grant_skill(actor, id=f"skill:{index}", proficiency=TRAINED)
        await seed_bank_row(session, actor, SNEAK_OBSERVE, score=9.0)
        await seed_bank_row(session, actor, PARRY_THEN_STRIKE, score=8.0)

        ready = await _request(session, actor, f"offer:share:{held}", reads_upgrades=True)

        assert (len(_upgrades(ready.candidates)), len(_news(ready.candidates))) == (upgrades, news)

    async def test_a_deeper_floor_raises_the_cap_and_lowers_the_share(
        self, session: AsyncSession, actor: str, grant_skill: GrantSkillFactory, model: StubClient
    ) -> None:
        """Floor 25 gives cap 5: held 2 of 5 is 1.2 cards, so one upgrade of three options and two new skills."""
        await seed_run(session, "run:deep", [actor], deepest_floor=25)
        await _pair(grant_skill, session, actor, FUSE_PAIR_COUNT, proficiency=TRAINED)
        await _bank_two(session, actor)

        ready = await _request(session, actor, "offer:share:deep", reads_upgrades=True)

        assert len(_upgrades(ready.candidates)) == 1
        assert len(_news(ready.candidates)) == 2

    async def test_over_the_cap_is_all_upgrades_and_does_not_crash(
        self, session: AsyncSession, actor: str, grant_skill: GrantSkillFactory, model: StubClient
    ) -> None:
        """Held 4 of cap 3 (a teaching grant or a legacy body): every card an upgrade, no new skill."""
        for index in range(4):
            await grant_skill(actor, id=f"skill:{index}", proficiency=TRAINED if index < 2 else 0.0)
        await seed_bank_row(session, actor, SNEAK_OBSERVE, score=9.0)

        ready = await _request(session, actor, "offer:share:over", reads_upgrades=True)

        assert len(_upgrades(ready.candidates)) == 2
        assert _news(ready.candidates) == []
        assert await _new_skill_jobs(session, "offer:share:over") == []

    async def test_fewer_upgrades_than_the_share_are_filled_from_the_bank(
        self, session: AsyncSession, actor: str, grant_skill: GrantSkillFactory, model: StubClient
    ) -> None:
        await grant_skill(actor, id="skill:trained", proficiency=TRAINED)
        await grant_skill(actor, id="skill:untrained", proficiency=0.0, motif_id=PARRY_THEN_STRIKE)
        await _bank_two(session, actor)

        ready = await _request(session, actor, "offer:share:fill", reads_upgrades=True)

        # The share asks for two upgrades; only one qualifies, so a second new skill takes its place.
        assert len(_upgrades(ready.candidates)) == 1
        assert len(_news(ready.candidates)) == 2

    async def test_at_the_cap_with_no_upgrade_the_offer_is_exhausted_at_once(
        self, session: AsyncSession, actor: str, grant_skill: GrantSkillFactory, model: StubClient
    ) -> None:
        for index in range(3):
            await grant_skill(actor, id=f"skill:{index}", proficiency=0.0)
        await seed_bank_row(session, actor, SNEAK_OBSERVE, score=9.0)

        ready = await _request(session, actor, "offer:share:empty", reads_upgrades=True)

        assert (ready.candidates, ready.exhausted) == ((), True)
        assert await _offer_rows(session, "offer:share:empty") == []
        assert model.calls == 0


class TestRotation:
    async def test_a_passed_upgrade_gives_way_until_every_option_was_passed(
        self, session: AsyncSession, actor: str, grant_skill: GrantSkillFactory, model: StubClient
    ) -> None:
        """Floor 25, held 2, one upgrade slot, three options: each decline hands the slot to the next."""
        await seed_run(session, "run:rotate", [actor], deepest_floor=25)
        elder, younger = await _pair(grant_skill, session, actor, FUSE_PAIR_COUNT, proficiency=TRAINED)
        await _bank_two(session, actor)

        shown: list[list[str]] = []
        for turn in range(4):
            offer_id = f"offer:rotate:{turn}"
            ready = await _request(session, actor, offer_id, reads_upgrades=True)
            (candidate,) = _upgrades(ready.candidates)
            assert candidate.upgrade is not None
            shown.append(list(candidate.upgrade.parents))
            await _decline(session, offer_id)

        assert shown == [[elder], [younger], [elder, younger], [elder]]

    async def test_a_single_option_is_offered_again_after_a_pass(
        self, session: AsyncSession, actor: str, grant_skill: GrantSkillFactory, model: StubClient
    ) -> None:
        await grant_skill(actor, id="skill:only", proficiency=TRAINED)

        first = await _request(session, actor, "offer:single:1", reads_upgrades=True)
        await _decline(session, "offer:single:1")
        second = await _request(session, actor, "offer:single:2", reads_upgrades=True)

        assert len(_upgrades(first.candidates)) == len(_upgrades(second.candidates)) == 1

    async def test_a_failed_stale_row_is_not_a_pass(self, session: AsyncSession, actor: str) -> None:
        session.add(
            InventionJob(
                actor=actor,
                motif_id=DODGE_THEN_STRIKE,
                status=JobStatus.FAILED,
                parent_skill_id="skill:x",
                skill_id="skill:child",
                offer_id="offer:old",
            )
        )
        await session.commit()

        assert await offer_upgrade_service.passed_on(session, actor, "offer:now") == {}


class TestAnUnpickedFusionLeavesBothParents:
    async def _offer_a_fusion(
        self, session: AsyncSession, actor: str, grant_skill: GrantSkillFactory, offer_id: str
    ) -> link_service.OfferReady:
        await _pair(grant_skill, session, actor, FUSE_PAIR_COUNT)
        await seed_bank_row(session, actor, SNEAK_OBSERVE, score=9.0)
        ready = await _request(session, actor, offer_id, reads_upgrades=True)
        assert len(_upgrades(ready.candidates)) == 1
        return ready

    async def _assert_untouched(self, session: AsyncSession, actor: str) -> None:
        assert {"skill:a-elder", "skill:b-younger"} <= set(await _held_ids(session, actor))
        assert await _evolved_at(session, "skill:a-elder") is None
        assert await _evolved_at(session, "skill:b-younger") is None
        assert await pair_counts(session, actor) == {("skill:a-elder", "skill:b-younger"): FUSE_PAIR_COUNT}
        audits = await session.execute(
            select(ActivityLog).where(
                col(ActivityLog.resource_type) == invention_service.FUSION_RETIREMENT_RESOURCE_TYPE
            )
        )
        assert audits.scalars().all() == []

    @pytest.mark.usefixtures("model")
    async def test_picking_another_candidate(
        self, session: AsyncSession, actor: str, grant_skill: GrantSkillFactory
    ) -> None:
        ready = await self._offer_a_fusion(session, actor, grant_skill, "offer:unpicked:1")
        (other,) = _news(ready.candidates)

        await offer_service.resolve_offer_choice(
            session, offer_id="offer:unpicked:1", skill_id=other.id, declined=False
        )

        await self._assert_untouched(session, actor)

    @pytest.mark.usefixtures("model")
    async def test_declining(self, session: AsyncSession, actor: str, grant_skill: GrantSkillFactory) -> None:
        await self._offer_a_fusion(session, actor, grant_skill, "offer:unpicked:2")

        await _decline(session, "offer:unpicked:2")

        await self._assert_untouched(session, actor)


class TestPrefetch:
    async def test_a_prefetch_then_the_real_ask_costs_one_set_of_calls(
        self, session: AsyncSession, actor: str, grant_skill: GrantSkillFactory, model: StubClient
    ) -> None:
        await grant_skill(actor, id="skill:ready", proficiency=TRAINED)
        await seed_bank_row(session, actor, SNEAK_OBSERVE, score=9.0)

        async def ask(prefetch: bool) -> link_service.OfferReady:
            await offer_service.ask_offer(
                session,
                offer_service.OfferAsk(
                    actor=actor, level=2, offer_id="offer:prefetch", prefetch=prefetch, reads_upgrades=True
                ),
            )
            await offer_service.drain_offers()
            (ready,) = _delivered(actor)
            return ready

        prefetched = await ask(True)
        calls = model.calls
        rows = [job.id for job in await _offer_rows(session, "offer:prefetch")]
        real = await ask(False)

        assert model.calls == calls
        assert [job.id for job in await _offer_rows(session, "offer:prefetch")] == rows
        assert {c.id for c in real.candidates} == {c.id for c in prefetched.candidates}
        assert len(_upgrades(real.candidates)) == 1
        assert await _held_ids(session, actor) == ["skill:ready"]


class TestTheLegacySocket:
    async def test_a_legacy_socket_gets_bank_candidates_and_bare_entries(
        self, session: AsyncSession, actor: str, grant_skill: GrantSkillFactory, model: StubClient
    ) -> None:
        await grant_skill(actor, id="skill:held", proficiency=TRAINED)
        await seed_bank_row(session, actor, SNEAK_OBSERVE, score=9.0)

        ready = await _request(session, actor, "offer:legacy")

        assert _upgrades(ready.candidates) == []
        assert len(ready.candidates) == 1
        assert ready.evolve == ("skill:held",)
        assert all(job.parent_skill_id is None for job in await _offer_rows(session, "offer:legacy"))


class TestTheLog:
    async def test_offer_collected_counts_upgrades_and_no_bare_entries(
        self, session: AsyncSession, actor: str, grant_skill: GrantSkillFactory, model: StubClient
    ) -> None:
        await grant_skill(actor, id="skill:ready", proficiency=TRAINED)

        with capture_logs(offer_service.LOGGER, logging.INFO) as records:
            await _request(session, actor, "offer:log", reads_upgrades=True)

        (collected,) = logged_named(records, "offer_collected")
        assert (vars(collected)["upgrades"], vars(collected)["evolve"], vars(collected)["fuse"]) == (1, 0, 0)
        (requested,) = logged_named(records, "offer_requested")
        fields = vars(requested)
        assert (fields["upgrades"], fields["new"], fields["held"], fields["held_cap"]) == (1, 0, 1, 3)
        assert fields["upgrade_share"] == pytest.approx(1 / 3)


class TestWithdrawnDelivery:
    async def test_an_upgrade_whose_parent_is_gone_is_not_delivered(
        self, session: AsyncSession, actor: str, grant_skill: GrantSkillFactory, model: StubClient
    ) -> None:
        row = await _seed_candidate(
            session, actor, "offer:gone", "dodge_then_strike", JobStatus.OFFERED, parents=("skill:gone",)
        )

        with capture_logs(offer_upgrade_service.LOGGER, logging.INFO) as records:
            ready = await _request(session, actor, "offer:gone", reads_upgrades=True)

        assert (ready.candidates, ready.exhausted) == ((), True)
        (withdrawn,) = logged_named(records, "offer_upgrade_withdrawn")
        assert (logged_text(withdrawn, "actor"), logged_text(withdrawn, "offer_id")) == (actor, "offer:gone")
        assert logged_text(withdrawn, "job_id") == str(row.id)
        assert logged_list(withdrawn, "parent_ids") == ["skill:gone"]
        (stored,) = await _offer_rows(session, "offer:gone")
        assert stored.status is JobStatus.OFFERED
        assert model.calls == 0

    async def test_an_evolved_parent_is_withdrawn_and_a_sibling_still_delivered(
        self, session: AsyncSession, actor: str, grant_skill: GrantSkillFactory, model: StubClient
    ) -> None:
        await grant_skill(actor, id="skill:stamped", proficiency=TRAINED, evolved_at=datetime.now(UTC))
        await _seed_candidate(
            session, actor, "offer:stamped", "dodge_then_strike", JobStatus.OFFERED, parents=("skill:stamped",)
        )
        await _seed_candidate(session, actor, "offer:stamped", SNEAK_OBSERVE, JobStatus.OFFERED)

        with capture_logs(offer_upgrade_service.LOGGER, logging.INFO) as records:
            ready = await _request(session, actor, "offer:stamped", reads_upgrades=True)

        assert len(ready.candidates) == 1
        assert _upgrades(ready.candidates) == []
        assert len(logged_named(records, "offer_upgrade_withdrawn")) == 1

    async def test_an_upgrade_with_its_parents_intact_logs_nothing(
        self, session: AsyncSession, actor: str, grant_skill: GrantSkillFactory, model: StubClient
    ) -> None:
        await grant_skill(actor, id="skill:intact", proficiency=TRAINED)
        await _seed_candidate(
            session, actor, "offer:intact", "dodge_then_strike", JobStatus.OFFERED, parents=("skill:intact",)
        )

        with capture_logs(offer_upgrade_service.LOGGER, logging.INFO) as records:
            ready = await _request(session, actor, "offer:intact", reads_upgrades=True)

        assert len(_upgrades(ready.candidates)) == 1
        assert logged_named(records, "offer_upgrade_withdrawn") == []
