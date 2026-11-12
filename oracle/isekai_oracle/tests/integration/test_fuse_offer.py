"""The ``fuse`` entry on the level-up offer (RFC 0015 A5, proposal D-FUSE).

The oracle lists up to three pairs of held skills whose pair count has reached
``FUSE_PAIR_COUNT`` beside the invented candidates and A4's ``evolve`` entries, and
records them in the issued-entries record a pick is bound to. The listing and the pick
share one definition of "qualifies" (``skill_pair_service.fusable_pairs`` and
``fusable_pair``), pinned here from the listing side.

D-LLM: no test here reaches a model; the offers are entry-only, and ``no_model`` pins it.
"""

from __future__ import annotations

import logging
from collections.abc import Callable
from datetime import UTC, datetime, timedelta

import pytest
from sqlalchemy import select, update
from sqlalchemy.ext.asyncio import AsyncSession
from sqlmodel import col

from isekai_oracle.api.link_capabilities import GameCapabilities
from isekai_oracle.core.config import settings
from isekai_oracle.domain.skill_progress import FUSE_PAIR_COUNT
from isekai_oracle.invention import service as invention_service
from isekai_oracle.models.invention_job import InventionJob, JobStatus
from isekai_oracle.models.mined_motif import MinedMotifStatus
from isekai_oracle.services import link_service, offer_service, skill_pair_service
from isekai_oracle.tests.helpers.invention import (
    DODGE_THEN_STRIKE,
    WORLD_FLAVOR,
    StubClient,
    make_crossing,
)
from isekai_oracle.tests.helpers.logs import capture_logs, logged_named, logged_text
from isekai_oracle.tests.integration.support.invention import patch_accepting_balance
from isekai_oracle.tests.integration.support.link_frames import LinkLogs, withheld
from isekai_oracle.tests.integration.support.offers import _request, _seed_candidate
from isekai_oracle.tests.integration.support.skills import (
    PAIR_EPOCH,
    GrantSkillFactory,
    MinedMotifRowFactory,
    seed_fusable_pair,
    seed_pair_count,
)


@pytest.fixture(autouse=True)
def pinned_world_flavor(monkeypatch: pytest.MonkeyPatch) -> None:
    monkeypatch.setattr(settings, "world_flavor", WORLD_FLAVOR)


@pytest.fixture(autouse=True)
def accept_every_skill(monkeypatch: pytest.MonkeyPatch) -> None:
    patch_accepting_balance(monkeypatch)


def _ids(actor: str, elder: str = "elder", younger: str = "younger") -> tuple[str, str]:
    """The pair's skill ids, carrying the actor's suffix: a skill id is a primary key across the whole table."""
    suffix = actor.removeprefix("player:")
    return f"skill:{elder}:{suffix}", f"skill:{younger}:{suffix}"


async def _pair(
    session: AsyncSession,
    actor: str,
    grant_skill: GrantSkillFactory,
    *,
    elder_motif: str = "motif:elder",
    **younger: object,
) -> tuple[str, str]:
    """A held pair at the gate; ``younger`` overrides the younger skill's grant (lineage, motif, flags)."""
    elder_id, younger_id = _ids(actor)
    await grant_skill(actor, id=elder_id, motif_id=elder_motif, granted_at=PAIR_EPOCH)
    await grant_skill(
        actor,
        id=younger_id,
        **{"motif_id": "motif:younger", "granted_at": PAIR_EPOCH + timedelta(minutes=1), **younger},
    )
    await seed_pair_count(session, actor, elder_id, younger_id, FUSE_PAIR_COUNT)
    return elder_id, younger_id


async def _unfinished_job(session: AsyncSession, actor: str, parent: str, second: str | None) -> None:
    crossing = make_crossing(actor=actor)
    session.add(
        InventionJob(
            actor=actor,
            motif_id=crossing.motif_id,
            crossing_json=invention_service.crossing_to_json(crossing),
            status=JobStatus.RUNNING,
            parent_skill_id=parent,
            second_parent_skill_id=second,
        )
    )
    await session.commit()


async def _offer_statuses(session: AsyncSession, offer_id: str) -> list[JobStatus]:
    session.expire_all()
    result = await session.execute(select(col(InventionJob.status)).where(col(InventionJob.offer_id) == offer_id))
    return list(result.scalars().all())


@pytest.mark.usefixtures("no_model")
class TestListing:
    async def test_a_pair_at_the_count_is_listed_in_fuse_and_at_four_is_not(
        self, session: AsyncSession, actor_factory: Callable[[], str], grant_skill: GrantSkillFactory
    ) -> None:
        at_gate, below = actor_factory(), actor_factory()
        listed = _ids(at_gate)
        await seed_fusable_pair(session, at_gate, grant_skill, ids=listed)
        await seed_fusable_pair(session, below, grant_skill, ids=_ids(below), count=FUSE_PAIR_COUNT - 1)

        ready_at_gate = await _request(session, at_gate, "offer:fuse:list:1")
        ready_below = await _request(session, below, "offer:fuse:list:2")

        assert ready_at_gate.fuse == (listed,)
        assert ready_below.fuse == ()

    async def test_a_fuse_only_offer_is_not_exhausted_and_asks_no_model(
        self, session: AsyncSession, actor: str, grant_skill: GrantSkillFactory, no_model: StubClient
    ) -> None:
        await seed_fusable_pair(session, actor, grant_skill, ids=_ids(actor))

        with capture_logs(offer_service.LOGGER, logging.INFO) as records:
            ready = await _request(session, actor, "offer:fuse:alive:1")

        assert ready.candidates == ()
        assert ready.exhausted is False
        assert no_model.calls == 0
        assert logged_named(records, "offer_exhausted") == []

    async def test_fuse_is_capped_at_three_ordered_by_count_then_elder_then_younger(
        self, session: AsyncSession, actor: str, grant_skill: GrantSkillFactory
    ) -> None:
        counts = {"1": 7, "2": 9, "3": 7, "4": FUSE_PAIR_COUNT}
        for name, count in counts.items():
            await seed_fusable_pair(session, actor, grant_skill, ids=_ids(actor, f"a{name}", f"b{name}"), count=count)

        ready = await _request(session, actor, "offer:fuse:cap:1")

        assert ready.fuse == (_ids(actor, "a2", "b2"), _ids(actor, "a1", "b1"), _ids(actor, "a3", "b3"))

    async def test_a_count_row_whose_skill_is_gone_is_not_listed(
        self, session: AsyncSession, actor: str, grant_skill: GrantSkillFactory
    ) -> None:
        """The tolerated orphan: the counting step takes no ``skills`` lock, so a row can outlive its skill."""
        elder, younger = _ids(actor)
        await seed_pair_count(session, actor, elder, younger, FUSE_PAIR_COUNT + 4)
        await grant_skill(actor, id=elder, motif_id="motif:elder")

        ready = await _request(session, actor, "offer:fuse:orphan:1")

        assert ready.fuse == ()
        assert ready.exhausted is True


@pytest.mark.usefixtures("no_model")
class TestExclusions:
    async def test_pair_where_one_skill_is_in_the_others_lineage_is_excluded(
        self, session: AsyncSession, actor: str, grant_skill: GrantSkillFactory
    ) -> None:
        await _pair(session, actor, grant_skill, lineage=[_ids(actor)[0]])

        assert (await _request(session, actor, "offer:fuse:excl:1")).fuse == ()

    async def test_pair_sharing_a_motif_id_is_excluded(
        self, session: AsyncSession, actor: str, grant_skill: GrantSkillFactory
    ) -> None:
        await _pair(session, actor, grant_skill, motif_id="motif:elder")

        assert (await _request(session, actor, "offer:fuse:excl:2")).fuse == ()

    @pytest.mark.parametrize("which", [0, 1])
    async def test_parent_with_an_inflight_evolve_job_is_excluded(
        self, session: AsyncSession, actor: str, grant_skill: GrantSkillFactory, which: int
    ) -> None:
        pair = await _pair(session, actor, grant_skill)
        await _unfinished_job(session, actor, pair[which], None)

        assert (await _request(session, actor, f"offer:fuse:excl:3:{which}")).fuse == ()

    @pytest.mark.parametrize("which", [0, 1])
    async def test_parent_with_an_inflight_fusion_job_is_excluded(
        self, session: AsyncSession, actor: str, grant_skill: GrantSkillFactory, which: int
    ) -> None:
        pair = await _pair(session, actor, grant_skill)
        await _unfinished_job(session, actor, f"skill:other-elder:{which}", pair[which])

        assert (await _request(session, actor, f"offer:fuse:excl:4:{which}")).fuse == ()

    async def test_evolved_parent_is_allowed(
        self, session: AsyncSession, actor: str, grant_skill: GrantSkillFactory
    ) -> None:
        pair = await _pair(session, actor, grant_skill, evolved_at=datetime.now(UTC))

        assert (await _request(session, actor, "offer:fuse:allow:1")).fuse == (pair,)

    async def test_dormant_parent_is_allowed(
        self, session: AsyncSession, actor: str, grant_skill: GrantSkillFactory
    ) -> None:
        pair = await _pair(session, actor, grant_skill, dormant=True)

        assert (await _request(session, actor, "offer:fuse:allow:2")).fuse == (pair,)

    async def test_a_finished_job_does_not_exclude(
        self, session: AsyncSession, actor: str, grant_skill: GrantSkillFactory
    ) -> None:
        pair = await _pair(session, actor, grant_skill)
        await _unfinished_job(session, actor, pair[0], pair[1])
        await session.execute(
            update(InventionJob).where(col(InventionJob.actor) == actor).values(status=JobStatus.FAILED)
        )
        await session.commit()

        assert (await _request(session, actor, "offer:fuse:allow:3")).fuse == (pair,)


@pytest.mark.usefixtures("no_model")
class TestTheElderTrigger:
    """A fused skill inherits its elder's trigger, so a retired mined trigger is never handed on (no fresh id)."""

    async def test_pair_whose_elder_trigger_motif_was_dropped_is_excluded(
        self,
        session: AsyncSession,
        actor: str,
        grant_skill: GrantSkillFactory,
        mined_motif_row: MinedMotifRowFactory,
    ) -> None:
        await mined_motif_row(actor, {"id": "mined:retired"}, MinedMotifStatus.DROPPED)
        await _pair(session, actor, grant_skill, elder_motif="mined:retired")

        assert (await _request(session, actor, "offer:fuse:trigger:1")).fuse == ()

    async def test_an_active_mined_trigger_keeps_the_pair(
        self,
        session: AsyncSession,
        actor: str,
        grant_skill: GrantSkillFactory,
        mined_motif_row: MinedMotifRowFactory,
    ) -> None:
        await mined_motif_row(actor, {"id": "mined:live"}, MinedMotifStatus.DROPPED)
        await mined_motif_row(actor, {"id": "mined:live"}, MinedMotifStatus.ACTIVE)
        pair = await _pair(session, actor, grant_skill, elder_motif="mined:live")

        assert (await _request(session, actor, "offer:fuse:trigger:2")).fuse == (pair,)

    async def test_shipped_trigger_always_qualifies(
        self, session: AsyncSession, actor: str, grant_skill: GrantSkillFactory
    ) -> None:
        pair = await _pair(session, actor, grant_skill, elder_motif=DODGE_THEN_STRIKE)

        assert (await _request(session, actor, "offer:fuse:trigger:3")).fuse == (pair,)


@pytest.mark.usefixtures("no_model")
class TestDeliveryAndTheIssuedRecord:
    async def test_an_undeclared_game_gets_no_fuse_and_the_withheld_log_names_elder_plus_younger(
        self, session: AsyncSession, actor: str, grant_skill: GrantSkillFactory, link_logs: LinkLogs
    ) -> None:
        elder, younger = await _pair(session, actor, grant_skill)
        ready = await _request(session, actor, "offer:fuse:dark:1")
        capabilities = GameCapabilities(settings.world_id)

        undeclared = capabilities.filter_candidates(actor, ready.candidates, evolve=ready.evolve, fuse=ready.fuse)
        capabilities.declare(["offer_entries"])
        declared = capabilities.filter_candidates(actor, ready.candidates, evolve=ready.evolve, fuse=ready.fuse)

        assert (list(undeclared.fuse), undeclared.exhausted) == ([], True)
        assert (list(declared.fuse), declared.exhausted) == ([(elder, younger)], False)
        assert withheld(link_logs.gate) == [("offer_entries", actor, f"{elder}+{younger}")]

    async def test_fuse_is_recorded_in_the_issued_entries_record(
        self, session: AsyncSession, actor: str, grant_skill: GrantSkillFactory
    ) -> None:
        elder, younger = await _pair(session, actor, grant_skill)
        ready = await _request(session, actor, "offer:fuse:issued:1")
        claim = link_service.EntryKind.FUSE

        assert link_service.issued_entry_actor(ready.offer_id) == actor
        assert not link_service.claim_issued_entry(ready.offer_id, actor=actor, kind=claim, entry=(younger, elder))
        assert link_service.claim_issued_entry(ready.offer_id, actor=actor, kind=claim, entry=(elder, younger))
        assert link_service.issued_entry_actor(ready.offer_id) is None

    @pytest.mark.usefixtures("impatient")
    async def test_fuse_entry_counts_as_delivered_for_the_late_candidate_rule(
        self, session: AsyncSession, actor: str, grant_skill: GrantSkillFactory
    ) -> None:
        """A fuse entry is delivered, so the late candidate is demoted, not declined.

        Otherwise the retired row would be ``declined``, a resolved marker, and the player's
        fuse pick would be refused as already resolved.
        """
        pair = await _pair(session, actor, grant_skill)
        await _seed_candidate(session, actor, "offer:fuse:late:1", DODGE_THEN_STRIKE, JobStatus.RUNNING)

        ready = await _request(session, actor, "offer:fuse:late:1")

        assert (ready.candidates, ready.exhausted, ready.fuse) == ((), False, (pair,))
        assert await _offer_statuses(session, "offer:fuse:late:1") == [JobStatus.RUNNING]

    async def test_offer_collected_carries_the_fuse_count(
        self, session: AsyncSession, actor: str, grant_skill: GrantSkillFactory
    ) -> None:
        await _pair(session, actor, grant_skill)

        with capture_logs(offer_service.LOGGER, logging.INFO) as records:
            await _request(session, actor, "offer:fuse:log:1")

        (collected,) = logged_named(records, "offer_collected")
        assert vars(collected)["fuse"] == 1

    async def test_a_failed_fuse_read_lists_nothing_and_logs_offer_fuse_failed(
        self, session: AsyncSession, actor: str, grant_skill: GrantSkillFactory, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        """A raise in ``_collect`` would leave the game with no answer, so it is the offer as it was."""

        async def boom(*_args: object, **_kwargs: object) -> list[tuple[str, str]]:
            msg = "read failed"
            raise RuntimeError(msg)

        await _pair(session, actor, grant_skill)
        monkeypatch.setattr(skill_pair_service, "fusable_pairs", boom)

        with capture_logs(offer_service.LOGGER, logging.INFO) as records:
            ready = await _request(session, actor, "offer:fuse:failed:1")

        assert (ready.candidates, ready.fuse, ready.exhausted) == ((), (), True)
        (failed,) = logged_named(records, "offer_fuse_failed")
        assert failed.levelno == logging.ERROR
        assert logged_text(failed, "actor") == actor
        assert logged_text(failed, "offer_id") == "offer:fuse:failed:1"
        assert vars(logged_named(records, "offer_collected")[0])["fuse"] == 0
