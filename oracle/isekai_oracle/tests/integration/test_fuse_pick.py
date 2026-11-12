"""The ``fuse_ids`` pick, and what it does to a pair of held skills (RFC 0015 A5, proposal D-FUSE).

A pick is held to what the oracle listed on that offer (``link_service.claim_issued_entry``), its
eligibility is recomputed at pick time through the listing's own definition, and an accepted one
queues a two-parent invention job. The fused skill is granted when the job lands and both parents are
deleted in that same grant; until then, and if the job fails, both stay held.

D-LLM: no test here reaches a model. The pick's fusion is answered from a capture the test writes,
keyed by the real prompt, through ``RecordedModelClient``.
"""

from __future__ import annotations

import asyncio
import json
import logging
from collections.abc import Callable
from datetime import datetime
from pathlib import Path
from unittest.mock import create_autospec
from uuid import UUID

import pytest
from fastapi import WebSocket
from sqlalchemy import select, update
from sqlalchemy.ext.asyncio import AsyncSession, async_sessionmaker
from sqlmodel import col

from isekai_oracle.api.link_connection import LinkConnection
from isekai_oracle.contract.skill import Skill
from isekai_oracle.core.config import settings
from isekai_oracle.domain.skill_progress import FUSE_PAIR_COUNT
from isekai_oracle.invention import service as invention_service
from isekai_oracle.invention.client import RecordedModelClient
from isekai_oracle.invention.prompt import build_prompt
from isekai_oracle.models.invention_job import InventionJob, JobStatus
from isekai_oracle.models.mined_motif import MinedMotifStatus
from isekai_oracle.models.model_call import ModelCallKind
from isekai_oracle.models.skill import GrantedSkill
from isekai_oracle.models.skill_pair import SkillPairCount
from isekai_oracle.services import link_service, offer_service, stream_service
from isekai_oracle.skills import budget
from isekai_oracle.tests.helpers.effects import OVER_BUDGET_EFFECTS, make_skill_doc
from isekai_oracle.tests.helpers.invention import (
    DODGE_THEN_STRIKE,
    WORLD_FLAVOR,
    make_crossing,
    make_fusion_prompt_input,
    model_calls_for,
    write_recorded_response,
)
from isekai_oracle.tests.helpers.logs import capture_logs, logged_named, logged_text
from isekai_oracle.tests.integration.support.credit import _fire
from isekai_oracle.tests.integration.support.invention import patch_accepting_balance
from isekai_oracle.tests.integration.support.link_frames import LinkLogs, granted_ids, hello_frame, of_type, reply_to
from isekai_oracle.tests.integration.support.link_socket import LinkSocket
from isekai_oracle.tests.integration.support.offers import (
    _jobs,
    _refusals,
    _request,
    _resolve,
    _seed_candidate,
)
from isekai_oracle.tests.integration.support.skills import (
    GrantSkillFactory,
    MinedMotifRowFactory,
    pair_counts,
    seed_runnable_pair,
)

PARRY_THEN_STRIKE = "parry_then_strike"
SNEAK_OBSERVE = "sneak_observe"
ELDER, YOUNGER = "skill:elder", "skill:younger"
PAIR = (ELDER, YOUNGER)


@pytest.fixture(autouse=True)
def pinned_world_flavor(monkeypatch: pytest.MonkeyPatch) -> None:
    monkeypatch.setattr(settings, "world_flavor", WORLD_FLAVOR)


@pytest.fixture(autouse=True)
def accept_every_skill(monkeypatch: pytest.MonkeyPatch) -> None:
    patch_accepting_balance(monkeypatch)


@pytest.fixture
def capture_dir(tmp_path: Path, monkeypatch: pytest.MonkeyPatch) -> Path:
    """The model client every fusion job resolves reads captures the test writes into ``tmp_path``."""
    monkeypatch.setattr(
        invention_service, "default_model_client", lambda *_a, **_kw: RecordedModelClient(directory=tmp_path)
    )
    return tmp_path


def record_fusion_of(elder: GrantedSkill, younger: GrantedSkill, directory: Path) -> None:
    """Write the capture that answers the pair's fusion, keyed by the prompt the service will build.

    The same input ``_prompt_input_for`` rebuilds for an actor holding only the pair, listed by id. A
    mismatch means no capture is found and the job is rejected, which is the sensor. The reply
    over-spends every budget, so the validator's scaling is exercised.
    """
    prompt = build_prompt(
        make_fusion_prompt_input(
            elder=Skill.model_validate(elder.skill_json),
            younger=Skill.model_validate(younger.skill_json),
            world_flavor=WORLD_FLAVOR,
        )
    )
    write_recorded_response(directory, prompt, json.dumps(make_skill_doc(OVER_BUDGET_EFFECTS, id="skill:fused")))


def _fuse_pick(
    actor: str, pair: tuple[str, str], *, hosted: frozenset[str] | None = None, declared: bool = True
) -> offer_service.EntryPick:
    return offer_service.EntryPick(
        hosted_actors=frozenset({actor}) if hosted is None else hosted, fuse_ids=pair, reads_offer_entries=declared
    )


async def _set_crossing_tier(session: AsyncSession, skill_id: str, tier: int) -> None:
    row = await session.get(GrantedSkill, skill_id, populate_existing=True)
    assert row is not None
    row.crossing_json = {**row.crossing_json, "difficulty_tier": tier}
    await session.commit()


async def _set_lineage(session: AsyncSession, skill_id: str, lineage: list[str]) -> None:
    row = await session.get(GrantedSkill, skill_id, populate_existing=True)
    assert row is not None
    row.skill_json = {**row.skill_json, "lineage": lineage}
    await session.commit()


async def _held_ids(session: AsyncSession, actor: str) -> list[str]:
    result = await session.execute(
        select(col(GrantedSkill.id)).where(col(GrantedSkill.actor) == actor).order_by(col(GrantedSkill.id))
    )
    return list(result.scalars().all())


async def _evolved_at(session: AsyncSession, skill_id: str) -> datetime | None:
    result = await session.execute(select(col(GrantedSkill.evolved_at)).where(col(GrantedSkill.id) == skill_id))
    stamped: datetime | None = result.scalar_one()
    return stamped


async def _fused_child(session: AsyncSession, actor: str, grant_skill: GrantSkillFactory) -> str:
    """A fused skill as the pipeline leaves it: the child row, and the granted job naming both parents."""
    await grant_skill(actor, id="skill:child", motif_id=DODGE_THEN_STRIKE, lineage=list(PAIR))
    crossing = make_crossing(actor=actor)
    session.add(
        InventionJob(
            actor=actor,
            motif_id=crossing.motif_id,
            crossing_json=invention_service.crossing_to_json(crossing),
            status=JobStatus.GRANTED,
            parent_skill_id=ELDER,
            second_parent_skill_id=YOUNGER,
            skill_id="skill:child",
        )
    )
    await session.commit()
    return "skill:child"


@pytest.mark.usefixtures("no_model", "parked_invention_jobs")
class TestTheJob:
    async def test_a_fuse_pick_queues_one_two_parent_job(
        self, session: AsyncSession, actor: str, grant_skill: GrantSkillFactory
    ) -> None:
        await seed_runnable_pair(session, actor, grant_skill)
        await _set_crossing_tier(session, YOUNGER, 3)
        ready = await _request(session, actor, "offer:fuse:job:1")
        assert ready.fuse == (PAIR,)

        await _resolve(session, ready.offer_id, _fuse_pick(actor, ready.fuse[0]))

        (job,) = await _jobs(session, actor)
        assert (job.parent_skill_id, job.second_parent_skill_id) == PAIR
        assert job.offer_id is None
        assert job.status is JobStatus.QUEUED
        assert job.motif_id == DODGE_THEN_STRIKE
        crossing = invention_service.crossing_from_json(job.crossing_json)
        assert crossing.difficulty_tier == budget.fusion_basis([(1, 0), (3, 0)])[0] == 3
        assert crossing.event_ids == ("offer:offer:fuse:job:1",)
        assert await _held_ids(session, actor) == [ELDER, YOUNGER]
        assert await _evolved_at(session, ELDER) is None

    async def test_enqueue_fusion_builds_its_crossing_from_the_elder_row_as_locked(
        self,
        session: AsyncSession,
        session_maker: async_sessionmaker[AsyncSession],
        actor: str,
        grant_skill: GrantSkillFactory,
    ) -> None:
        """Both rows sit in the link's session (the vet loaded them); the lock must refresh, not reuse, them."""
        elder, younger = await seed_runnable_pair(session, actor, grant_skill)
        async with session_maker() as other:
            await _set_crossing_tier(other, elder.id, 4)

        job_id = await invention_service.enqueue_fusion(session, elder, younger, offer_id="offer:fuse:locked")

        assert job_id is not None
        (job,) = await _jobs(session, actor)
        assert invention_service.crossing_from_json(job.crossing_json).difficulty_tier == 4


@pytest.mark.usefixtures("no_model")
class TestTheFusionRuns:
    async def test_chosen_fuse_yields_one_skill_with_both_parents_lineage_elder_trigger_budget_and_no_parent_left(
        self, session: AsyncSession, actor: str, grant_skill: GrantSkillFactory, capture_dir: Path
    ) -> None:
        elder, younger = await seed_runnable_pair(session, actor, grant_skill)
        await _set_lineage(session, ELDER, ["skill:root"])
        await _set_crossing_tier(session, YOUNGER, 3)
        await session.refresh(elder)
        await session.refresh(younger)
        record_fusion_of(elder, younger, capture_dir)
        ready = await _request(session, actor, "offer:fuse:run:1")

        await _resolve(session, ready.offer_id, _fuse_pick(actor, ready.fuse[0]))
        await invention_service.drain_jobs()

        (job,) = await _jobs(session, actor)
        assert job.status is JobStatus.GRANTED
        job_id = job.id
        session.expire_all()
        held = (await session.execute(select(GrantedSkill).where(col(GrantedSkill.actor) == actor))).scalars().all()
        (child,) = held
        assert child.id not in PAIR
        skill = Skill.model_validate(child.skill_json)
        assert skill.lineage == ["skill:root", ELDER, YOUNGER]
        assert skill.trigger == child.motif_id == DODGE_THEN_STRIKE
        # (3, 0) is the larger budget (2.5 against the elder's 1.75): the child may spend no more.
        assert budget.power_total(skill.effects, tier=3) <= max(
            budget.compute_budget(1, 1), budget.compute_budget(3, 0)
        )
        assert await pair_counts(session, actor) == {}
        (call,) = await model_calls_for(session, job_id)
        assert call.kind is ModelCallKind.EVOLUTION

    async def test_the_fused_grant_carries_retires_elder_then_younger(
        self, session: AsyncSession, actor: str, grant_skill: GrantSkillFactory
    ) -> None:
        child = await _fused_child(session, actor, grant_skill)
        await grant_skill(actor, id="skill:plain", motif_id=SNEAK_OBSERVE)

        owed = await link_service.undispatched_grants(session, [actor])

        assert {grant.skill.id: grant.retires for grant in owed} == {child: PAIR, "skill:plain": ()}

    async def test_hello_resend_of_the_fused_grant_carries_retires_every_time(
        self, session: AsyncSession, actor: str, grant_skill: GrantSkillFactory
    ) -> None:
        child = await _fused_child(session, actor, grant_skill)

        first = await link_service.undelivered_grants(session, [actor])
        second = await link_service.undelivered_grants(session, [actor])

        assert [(grant.skill.id, grant.retires) for grant in first] == [(child, PAIR)]
        assert [(grant.skill.id, grant.retires) for grant in second] == [(child, PAIR)]

    async def test_a_game_without_offer_entries_is_never_sent_the_retires_grant_it_stays_owed(
        self,
        open_link: Callable[..., LinkSocket],
        session: AsyncSession,
        actor: str,
        grant_skill: GrantSkillFactory,
        link_logs: LinkLogs,
    ) -> None:
        """Withheld, never stripped: the parents are deleted, so a child sent without ``retires`` makes three."""
        child = await _fused_child(session, actor, grant_skill)

        async with open_link() as socket:
            assert await socket.accepted()
            frames = await reply_to(socket, hello_frame(1, actors=[actor]), 2)

        assert granted_ids(frames) == []
        composite = [line for line in _withheld_offer_entries(link_logs) if "+" in line[2]]
        assert composite == [("offer_entries", actor, f"{ELDER}+{YOUNGER}")]
        assert [grant.skill.id for grant in await link_service.undelivered_grants(session, [actor])] == [child]

    async def test_a_declared_game_is_sent_the_grant_with_retires(
        self,
        open_link: Callable[..., LinkSocket],
        session: AsyncSession,
        actor: str,
        grant_skill: GrantSkillFactory,
    ) -> None:
        child = await _fused_child(session, actor, grant_skill)

        async with open_link() as socket:
            assert await socket.accepted()
            frames = await reply_to(socket, hello_frame(1, actors=[actor], capabilities=["offer_entries"]), 2)

        assert granted_ids(frames) == [child]
        (grant,) = of_type(frames, "grant")
        assert grant["payload"]["retires"] == list(PAIR)

    async def test_the_fused_grant_is_not_rebroadcast_as_a_grant_but_evolution(
        self,
        open_link: Callable[..., LinkSocket],
        session: AsyncSession,
        actor: str,
        grant_skill: GrantSkillFactory,
        monkeypatch: pytest.MonkeyPatch,
    ) -> None:
        """``link_connection``'s ``if not skill.lineage`` already excludes it: a fused child's lineage is non-empty."""
        await _fused_child(session, actor, grant_skill)
        broadcasts: list[str] = []
        monkeypatch.setattr(stream_service, "broadcast", lambda _actor, event, _payload: broadcasts.append(event))

        async with open_link() as socket:
            assert await socket.accepted()
            await reply_to(socket, hello_frame(1, actors=[actor], capabilities=["offer_entries"]), 2)

        assert "grant" not in broadcasts


def _withheld_offer_entries(link_logs: LinkLogs) -> list[tuple[str, str, str]]:
    return [
        (logged_text(record, "surface"), logged_text(record, "actor"), logged_text(record, "skill_id"))
        for record in logged_named(link_logs.gate, "link_capability_withheld")
        if logged_text(record, "surface") == "offer_entries"
    ]


@pytest.mark.usefixtures("no_model", "parked_invention_jobs")
class TestIssuanceBinding:
    """R12: a fuse pick is held to what the oracle listed on that offer, and the record dies with the process."""

    async def _assert_refused(
        self,
        session: AsyncSession,
        records: list[logging.LogRecord],
        *,
        fuse_ids: tuple[str, str],
        reason: str,
        owner: str | None,
    ) -> None:
        (refusal,) = _refusals(records)
        assert vars(refusal)["skill_id"] is None
        assert vars(refusal)["evolve_id"] is None
        assert vars(refusal)["fuse_ids"] == fuse_ids
        assert logged_text(refusal, "reason") == reason
        assert vars(refusal)["actor"] == owner
        assert logged_named(records, "offer_resolved") == []
        assert await _jobs(session, owner or "") == []

    async def test_a_fuse_pick_for_an_offer_never_issued_is_refused(
        self, session: AsyncSession, actor: str, grant_skill: GrantSkillFactory
    ) -> None:
        await seed_runnable_pair(session, actor, grant_skill)

        with capture_logs(offer_service.LOGGER, logging.INFO) as records:
            await _resolve(session, "offer:never-issued", _fuse_pick(actor, PAIR))

        await self._assert_refused(session, records, fuse_ids=PAIR, reason="not_issued", owner=actor)

    async def test_a_fuse_pick_after_the_offer_was_consumed_is_refused(
        self, session: AsyncSession, actor: str, grant_skill: GrantSkillFactory
    ) -> None:
        await seed_runnable_pair(session, actor, grant_skill)
        ready = await _request(session, actor, "offer:fuse:bind:2")
        await _resolve(session, ready.offer_id, _fuse_pick(actor, PAIR))

        with capture_logs(offer_service.LOGGER, logging.INFO) as records:
            await _resolve(session, ready.offer_id, _fuse_pick(actor, PAIR))

        # The vet runs before the claim, and the first pick's job is in flight: the pair no longer qualifies.
        assert logged_text(_refusals(records)[0], "reason") == "not_qualifying"
        assert len(await _jobs(session, actor)) == 1

    async def test_a_fuse_pick_for_a_pair_not_issued_on_that_offer_is_refused(
        self, session: AsyncSession, actor: str, grant_skill: GrantSkillFactory
    ) -> None:
        """Four pairs qualify but an offer lists three; the fourth is refused and the offer stays usable."""
        for number, count in ((1, 9), (2, 8), (3, 7), (4, FUSE_PAIR_COUNT)):
            ids = (f"skill:a{number}", f"skill:b{number}")
            await seed_runnable_pair(session, actor, grant_skill, ids=ids, count=count)
        ready = await _request(session, actor, "offer:fuse:bind:3")
        assert len(ready.fuse) == 3

        with capture_logs(offer_service.LOGGER, logging.INFO) as records:
            await _resolve(session, ready.offer_id, _fuse_pick(actor, ("skill:a4", "skill:b4")))
        await self._assert_refused(
            session, records, fuse_ids=("skill:a4", "skill:b4"), reason="not_issued", owner=actor
        )

        await _resolve(session, ready.offer_id, _fuse_pick(actor, ready.fuse[0]))
        assert [job.parent_skill_id for job in await _jobs(session, actor)] == [ready.fuse[0][0]]

    async def test_issued_record_lost_to_a_restart_takes_the_canned_fallback(
        self, session: AsyncSession, actor: str, grant_skill: GrantSkillFactory
    ) -> None:
        await seed_runnable_pair(session, actor, grant_skill)
        ready = await _request(session, actor, "offer:fuse:bind:4")

        link_service.reset()
        with capture_logs(offer_service.LOGGER, logging.INFO) as records:
            await _resolve(session, ready.offer_id, _fuse_pick(actor, PAIR))

        await self._assert_refused(session, records, fuse_ids=PAIR, reason="not_issued", owner=actor)

    async def test_a_declined_offer_discards_the_fuse_record(
        self, session: AsyncSession, actor: str, grant_skill: GrantSkillFactory
    ) -> None:
        await seed_runnable_pair(session, actor, grant_skill)
        ready = await _request(session, actor, "offer:fuse:bind:5")
        await offer_service.resolve_offer_choice(session, offer_id=ready.offer_id, skill_id=None, declined=True)

        with capture_logs(offer_service.LOGGER, logging.INFO) as records:
            await _resolve(session, ready.offer_id, _fuse_pick(actor, PAIR))

        await self._assert_refused(session, records, fuse_ids=PAIR, reason="not_issued", owner=actor)


@pytest.mark.usefixtures("no_model", "parked_invention_jobs")
class TestRefusals:
    """Every refusal is the logged no-op the game answers with its canned fallback, and writes nothing."""

    async def _refuse(
        self, session: AsyncSession, actor: str, pick: offer_service.EntryPick
    ) -> list[logging.LogRecord]:
        ready = await _request(session, actor, "offer:fuse:refuse")
        with capture_logs(offer_service.LOGGER, logging.INFO) as records:
            await _resolve(session, ready.offer_id, pick)
        return records

    async def test_pick_with_unknown_skill_not_hosted_or_different_actors_is_refused(
        self, session: AsyncSession, actor_factory: Callable[[], str], grant_skill: GrantSkillFactory
    ) -> None:
        mine, theirs = actor_factory(), actor_factory()
        await seed_runnable_pair(session, mine, grant_skill, ids=("skill:m-elder", "skill:m-younger"))
        await seed_runnable_pair(session, theirs, grant_skill, ids=("skill:t-elder", "skill:t-younger"))
        cases = {
            "no_such_skill": _fuse_pick(mine, ("skill:m-elder", "skill:nonexistent")),
            "not_hosted": _fuse_pick(mine, ("skill:t-elder", "skill:t-younger")),
        }
        reasons: dict[str, str] = {}
        for name, pick in cases.items():
            records = await self._refuse(session, mine, pick)
            reasons[name] = logged_text(_refusals(records)[0], "reason")
        crossed = await self._refuse(session, mine, _fuse_pick(mine, ("skill:m-elder", "skill:t-younger")))

        assert reasons == {"no_such_skill": "no_such_skill", "not_hosted": "not_hosted"}
        assert logged_text(_refusals(crossed)[0], "reason") == "not_hosted"
        assert await _jobs(session, mine) == []
        assert await _jobs(session, theirs) == []

    async def test_a_refusal_with_a_missing_row_logs_a_none_owner(
        self, session: AsyncSession, actor: str, grant_skill: GrantSkillFactory
    ) -> None:
        await seed_runnable_pair(session, actor, grant_skill)

        records = await self._refuse(session, actor, _fuse_pick(actor, (ELDER, "skill:nonexistent")))

        (refusal,) = _refusals(records)
        assert vars(refusal)["actor"] is None
        assert logged_text(refusal, "reason") == "no_such_skill"

    async def test_pick_whose_count_fell_below_the_gate_is_refused(
        self, session: AsyncSession, actor: str, grant_skill: GrantSkillFactory
    ) -> None:
        await seed_runnable_pair(session, actor, grant_skill)
        ready = await _request(session, actor, "offer:fuse:fell")
        await session.execute(
            update(SkillPairCount).where(col(SkillPairCount.actor) == actor).values(count=FUSE_PAIR_COUNT - 1)
        )
        await session.commit()

        with capture_logs(offer_service.LOGGER, logging.INFO) as records:
            await _resolve(session, ready.offer_id, _fuse_pick(actor, PAIR))

        assert logged_text(_refusals(records)[0], "reason") == "not_qualifying"
        assert await _jobs(session, actor) == []

    async def test_pick_whose_elder_trigger_was_dropped_is_refused(
        self,
        session: AsyncSession,
        actor: str,
        grant_skill: GrantSkillFactory,
        mined_motif_row: MinedMotifRowFactory,
    ) -> None:
        elder, _ = await seed_runnable_pair(session, actor, grant_skill)
        ready = await _request(session, actor, "offer:fuse:dropped")
        await mined_motif_row(actor, {"id": "mined:retired"}, MinedMotifStatus.DROPPED)
        await session.execute(
            update(GrantedSkill).where(col(GrantedSkill.id) == elder.id).values(motif_id="mined:retired")
        )
        await session.commit()

        with capture_logs(offer_service.LOGGER, logging.INFO) as records:
            await _resolve(session, ready.offer_id, _fuse_pick(actor, PAIR))

        assert logged_text(_refusals(records)[0], "reason") == "not_qualifying"
        assert await _jobs(session, actor) == []

    async def test_pick_from_a_game_that_did_not_declare_offer_entries_is_refused(
        self, session: AsyncSession, actor: str, grant_skill: GrantSkillFactory
    ) -> None:
        await seed_runnable_pair(session, actor, grant_skill)

        records = await self._refuse(session, actor, _fuse_pick(actor, PAIR, declared=False))

        (refusal,) = _refusals(records)
        assert logged_text(refusal, "reason") == "not_declared"
        assert vars(refusal)["actor"] == actor
        assert await _jobs(session, actor) == []

    async def test_pick_in_reverse_pair_order_is_canonicalized_and_accepted(
        self, session: AsyncSession, actor: str, grant_skill: GrantSkillFactory
    ) -> None:
        await seed_runnable_pair(session, actor, grant_skill)
        ready = await _request(session, actor, "offer:fuse:reverse")

        await _resolve(session, ready.offer_id, _fuse_pick(actor, (YOUNGER, ELDER)))

        (job,) = await _jobs(session, actor)
        assert (job.parent_skill_id, job.second_parent_skill_id) == PAIR


class TestEmissions:
    @pytest.mark.usefixtures("no_model", "parked_invention_jobs")
    async def test_the_fuse_logs_carry_actor_fuse_ids_elder_younger_and_job_id(
        self, session: AsyncSession, actor: str, grant_skill: GrantSkillFactory
    ) -> None:
        await seed_runnable_pair(session, actor, grant_skill)
        ready = await _request(session, actor, "offer:fuse:logs:1")

        with capture_logs(offer_service.LOGGER, logging.INFO) as records:
            await _resolve(session, ready.offer_id, _fuse_pick(actor, (YOUNGER, ELDER)))

        (job,) = await _jobs(session, actor)
        (enqueued,) = logged_named(records, "offer_fuse_enqueued")
        assert vars(enqueued)["fuse_ids"] == PAIR
        assert (logged_text(enqueued, "elder_id"), logged_text(enqueued, "younger_id")) == PAIR
        assert logged_text(enqueued, "actor") == actor
        assert logged_text(enqueued, "job_id") == str(job.id)
        (resolved,) = logged_named(records, "offer_resolved")
        assert vars(resolved)["skill_id"] is None
        assert vars(resolved)["declined"] is False
        assert vars(resolved)["evolve_id"] is None
        assert vars(resolved)["fuse_ids"] == (YOUNGER, ELDER)
        assert (logged_text(resolved, "elder_id"), logged_text(resolved, "younger_id")) == PAIR
        assert logged_text(resolved, "actor") == actor

    @pytest.mark.usefixtures("no_model", "parked_invention_jobs")
    async def test_an_enqueue_fusion_that_loses_is_logged_offer_fuse_lost_and_still_resolves_the_offer(
        self, session: AsyncSession, actor: str, grant_skill: GrantSkillFactory, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        async def lost(*_a: object, **_kw: object) -> None:
            return None

        await seed_runnable_pair(session, actor, grant_skill)
        await _seed_candidate(session, actor, "offer:fuse:lost:1", SNEAK_OBSERVE, JobStatus.OFFERED)
        ready = await _request(session, actor, "offer:fuse:lost:1")
        monkeypatch.setattr(invention_service, "enqueue_fusion", lost)

        with capture_logs(offer_service.LOGGER, logging.INFO) as records:
            await _resolve(session, ready.offer_id, _fuse_pick(actor, PAIR))

        (warning,) = logged_named(records, "offer_fuse_lost")
        assert warning.levelno == logging.WARNING
        assert logged_named(records, "offer_fuse_enqueued") == []
        assert len(logged_named(records, "offer_resolved")) == 1
        session.expire_all()
        rows = (
            await session.execute(select(InventionJob.status).where(col(InventionJob.offer_id) == "offer:fuse:lost:1"))
        ).scalars()
        assert list(rows) == [JobStatus.DECLINED]

    @pytest.mark.usefixtures("no_model")
    async def test_a_fuse_pick_from_an_undeclared_game_logs_one_withheld_line_with_the_issued_actor(
        self,
        open_link: Callable[..., LinkSocket],
        session: AsyncSession,
        actor: str,
        grant_skill: GrantSkillFactory,
        link_logs: LinkLogs,
    ) -> None:
        """The pick-time capability read, through the real socket: one line, from the issued record's actor."""
        await seed_runnable_pair(session, actor, grant_skill)
        ready = await _request(session, actor, "offer:fuse:wire:1")
        pick = {"type": "offer_choice", "seq": 2, "payload": {"offer_id": ready.offer_id, "fuse_ids": list(PAIR)}}

        with capture_logs(offer_service.LOGGER, logging.INFO) as records:
            async with open_link() as socket:
                assert await socket.accepted()
                await socket.send(hello_frame(1, actors=[actor]))
                await socket.receive_json()
                await reply_to(socket, pick, 3)

        composite = [line for line in _withheld_offer_entries(link_logs) if "+" in line[2]]
        assert composite == [("offer_entries", actor, f"{ELDER}+{YOUNGER}")]
        assert logged_text(_refusals(records)[0], "reason") == "not_declared"
        assert await _jobs(session, actor) == []

    async def test_the_pick_time_read_is_made_only_for_a_fuse_pick_with_an_issued_record(
        self, session: AsyncSession, actor: str, grant_skill: GrantSkillFactory, link_logs: LinkLogs
    ) -> None:
        """A plain or evolve pick, and a fuse pick nothing was issued for, make no capability read and log nothing."""
        await seed_runnable_pair(session, actor, grant_skill)
        connection = LinkConnection(create_autospec(WebSocket, instance=True), settings.world_id)
        link_service.mark_offer_ready(
            "offer:fuse:read:1", [], actor=actor, exhausted=False, entries=link_service.OfferEntries(fuse=(PAIR,))
        )

        assert connection.declared_offer_entries("offer:fuse:read:1", None) is True
        assert connection.declared_offer_entries("offer:fuse:never-issued", list(PAIR)) is True
        assert _withheld_offer_entries(link_logs) == []
        assert connection.declared_offer_entries("offer:fuse:read:1", list(PAIR)) is False
        assert connection.declared_offer_entries("offer:fuse:read:1", list(PAIR)) is False
        assert _withheld_offer_entries(link_logs) == [("offer_entries", actor, f"{ELDER}+{YOUNGER}")]

    @pytest.mark.usefixtures("no_model", "parked_invention_jobs")
    async def test_a_fuse_pick_with_no_issued_record_makes_no_capability_read_and_is_refused_not_issued(
        self,
        open_link: Callable[..., LinkSocket],
        session: AsyncSession,
        actor: str,
        grant_skill: GrantSkillFactory,
        link_logs: LinkLogs,
    ) -> None:
        await seed_runnable_pair(session, actor, grant_skill)
        pick = {"type": "offer_choice", "seq": 2, "payload": {"offer_id": "offer:fuse:wire:2", "fuse_ids": list(PAIR)}}

        with capture_logs(offer_service.LOGGER, logging.INFO) as records:
            async with open_link() as socket:
                assert await socket.accepted()
                await socket.send(hello_frame(1, actors=[actor]))
                await socket.receive_json()
                await reply_to(socket, pick, 3)

        assert [line for line in _withheld_offer_entries(link_logs) if "+" in line[2]] == []
        assert logged_text(_refusals(records)[0], "reason") == "not_issued"
        assert await _jobs(session, actor) == []


async def _fuse_in_own_session(
    session_maker: async_sessionmaker[AsyncSession], pair: tuple[str, str], offer_id: str
) -> UUID | None:
    async with session_maker() as own:
        elder = await own.get(GrantedSkill, pair[0])
        younger = await own.get(GrantedSkill, pair[1])
        assert elder is not None
        assert younger is not None
        return await invention_service.enqueue_fusion(own, elder, younger, offer_id=offer_id)


@pytest.mark.usefixtures("no_model", "parked_invention_jobs")
class TestConcurrency:
    """R8: the claim is the two ``skills`` row locks, taken sorted by id, then a check for an unfinished job."""

    async def test_a_replay_while_a_job_is_in_flight_queues_no_second_job(
        self,
        session: AsyncSession,
        session_maker: async_sessionmaker[AsyncSession],
        actor: str,
        grant_skill: GrantSkillFactory,
    ) -> None:
        await seed_runnable_pair(session, actor, grant_skill)

        first = await _fuse_in_own_session(session_maker, PAIR, "offer:fuse:replay:1")
        second = await _fuse_in_own_session(session_maker, PAIR, "offer:fuse:replay:2")

        assert first is not None
        assert second is None
        assert len(await _jobs(session, actor)) == 1

    async def test_two_concurrent_picks_on_overlapping_pairs_queue_exactly_one_job(
        self,
        session: AsyncSession,
        session_maker: async_sessionmaker[AsyncSession],
        actor: str,
        grant_skill: GrantSkillFactory,
    ) -> None:
        await seed_runnable_pair(session, actor, grant_skill)
        await grant_skill(actor, id="skill:third", motif_id=SNEAK_OBSERVE)

        results = await asyncio.wait_for(
            asyncio.gather(
                _fuse_in_own_session(session_maker, PAIR, "offer:fuse:race:1"),
                _fuse_in_own_session(session_maker, (ELDER, "skill:third"), "offer:fuse:race:2"),
            ),
            timeout=30,
        )

        assert sorted(result is not None for result in results) == [False, True]
        assert len(await _jobs(session, actor)) == 1

    async def test_picks_in_opposite_pair_order_do_not_deadlock(
        self,
        session: AsyncSession,
        session_maker: async_sessionmaker[AsyncSession],
        actor: str,
        grant_skill: GrantSkillFactory,
    ) -> None:
        await seed_runnable_pair(session, actor, grant_skill)

        results = await asyncio.wait_for(
            asyncio.gather(
                _fuse_in_own_session(session_maker, (ELDER, YOUNGER), "offer:fuse:order:1"),
                _fuse_in_own_session(session_maker, (YOUNGER, ELDER), "offer:fuse:order:2"),
            ),
            timeout=30,
        )

        assert sorted(result is not None for result in results) == [False, True]
        assert len(await _jobs(session, actor)) == 1

    async def test_a_passive_evolve_of_a_parent_mid_fusion_is_refused_without_stamping_evolved_at(
        self, session: AsyncSession, actor: str, grant_skill: GrantSkillFactory
    ) -> None:
        elder, younger = await seed_runnable_pair(session, actor, grant_skill)
        assert (
            await invention_service.enqueue_fusion(session, elder, younger, offer_id="offer:fuse:evolve") is not None
        )

        queued = await invention_service.enqueue_evolution(session, elder, _fire(actor))

        assert queued is None
        assert await _evolved_at(session, elder.id) is None
        assert len(await _jobs(session, actor)) == 1
