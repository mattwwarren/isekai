"""The invention pipeline end to end against real Postgres and real recorded captures.

Nothing here is monkeypatched: the fixtures are read by prompt hash the way a
live capture would be (D-LLM), the validator and the Monte Carlo balance check
both run for real, and the grant lands as a row. What that buys over
``tests/unit/invention`` is the two facts a stub cannot show -- that a job
interrupted mid-flight is re-driven to a terminal status after a restart, and
that the skill row and the job's ``granted`` status land in one transaction.
"""

from __future__ import annotations

import logging
from typing import Any
from uuid import UUID

import pytest
from sqlalchemy import func, select
from sqlalchemy.ext.asyncio import AsyncSession
from sqlmodel import col

from isekai_oracle.balance.check import ACCEPTED
from isekai_oracle.invention import service
from isekai_oracle.models.invention_job import InventionJob, JobStatus
from isekai_oracle.models.skill import GrantedSkill
from isekai_oracle.tests.helpers.invention import make_crossing
from isekai_oracle.tests.helpers.logs import capture_logs, logged_events

GRANTABLE_MOTIF = "dodge_then_strike"
MALFORMED_MOTIF = "parry_then_strike"


async def _reload(session: AsyncSession, job_id: UUID) -> InventionJob:
    session.expire_all()
    job = await session.get(InventionJob, job_id)
    assert job is not None
    return job


async def _skill_count(session: AsyncSession, actor: str) -> int:
    result = await session.execute(
        select(func.count()).select_from(GrantedSkill).where(col(GrantedSkill.actor) == actor)
    )
    return int(result.scalar_one())


class TestFixtureFlowToGrant:
    @pytest.mark.asyncio
    async def test_a_recorded_response_becomes_a_granted_skill_row(self, session: AsyncSession) -> None:
        crossing = make_crossing(actor="player:grant", motif_id=GRANTABLE_MOTIF, difficulty_tier=1)

        job_id = await service.enqueue(session, crossing)
        await service.drain_jobs()
        job = await _reload(session, job_id)

        assert job.status == JobStatus.GRANTED
        assert job.balance_code == ACCEPTED
        assert job.skill_id is not None
        assert job.error is None

        granted = await session.get(GrantedSkill, job.skill_id)
        assert granted is not None
        assert granted.actor == "player:grant"
        assert granted.motif_id == GRANTABLE_MOTIF
        assert granted.prompt_hash == job.prompt_hash
        assert granted.crossing_json["event_ids"] == list(crossing.event_ids)
        assert granted.granted_at is not None
        assert granted.proficiency == 0.0
        assert granted.dormant is False

    @pytest.mark.asyncio
    async def test_the_stored_document_is_the_validated_skill_not_the_raw_response(
        self, session: AsyncSession
    ) -> None:
        crossing = make_crossing(actor="player:doc", motif_id=GRANTABLE_MOTIF, difficulty_tier=1)

        job_id = await service.enqueue(session, crossing)
        await service.drain_jobs()
        job = await _reload(session, job_id)
        granted = await session.get(GrantedSkill, job.skill_id or "")

        assert granted is not None
        document: dict[str, Any] = granted.skill_json
        assert document["id"] == granted.id
        assert document["trigger"] == GRANTABLE_MOTIF
        assert document["lineage"] == []
        assert document["provenance"]["motif_id"] == GRANTABLE_MOTIF
        assert document["provenance"]["event_ids"] == list(crossing.event_ids)
        assert document["provenance"]["prompt_hash"] == job.prompt_hash
        assert document["proficiency"] == 0.0


class TestMalformedFixtureIsRejected:
    @pytest.mark.asyncio
    async def test_an_out_of_clamp_effect_is_rejected_and_logged(self, session: AsyncSession) -> None:
        crossing = make_crossing(actor="player:reject", motif_id=MALFORMED_MOTIF, difficulty_tier=1)

        with capture_logs(service.LOGGER, level=logging.INFO) as records:
            job_id = await service.enqueue(session, crossing)
            await service.drain_jobs()

        job = await _reload(session, job_id)

        assert job.status == JobStatus.REJECTED
        assert job.skill_id is None
        assert "clamp" in (job.error or "")
        assert job.response_json is not None
        assert "invention_job_rejected" in logged_events(records)
        assert await _skill_count(session, "player:reject") == 0

    @pytest.mark.asyncio
    async def test_the_raw_response_is_kept_on_the_job_row(self, session: AsyncSession) -> None:
        crossing = make_crossing(actor="player:raw", motif_id=MALFORMED_MOTIF, difficulty_tier=1)

        job_id = await service.enqueue(session, crossing)
        await service.drain_jobs()
        job = await _reload(session, job_id)

        assert job.response_json is not None
        assert "```" in str(job.response_json["raw"])


class TestRedriveAfterRestart:
    @pytest.mark.asyncio
    async def test_a_job_left_running_by_a_dead_process_reaches_a_terminal_status(
        self, session: AsyncSession
    ) -> None:
        crossing = make_crossing(actor="player:redrive", motif_id=GRANTABLE_MOTIF, difficulty_tier=1)
        orphan = InventionJob(
            actor=crossing.actor,
            motif_id=crossing.motif_id,
            crossing_json=service.crossing_to_json(crossing),
            status=JobStatus.RUNNING,
        )
        session.add(orphan)
        await session.commit()

        redriven = await service.redrive_unfinished(session)
        await service.drain_jobs()

        assert redriven == 1
        job = await _reload(session, orphan.id)
        assert job.status == JobStatus.GRANTED
        assert await _skill_count(session, "player:redrive") == 1

    @pytest.mark.asyncio
    async def test_a_terminal_job_is_left_alone(self, session: AsyncSession) -> None:
        crossing = make_crossing(actor="player:done", motif_id=GRANTABLE_MOTIF, difficulty_tier=1)
        finished = InventionJob(
            actor=crossing.actor,
            motif_id=crossing.motif_id,
            crossing_json=service.crossing_to_json(crossing),
            status=JobStatus.REJECTED,
        )
        session.add(finished)
        await session.commit()

        assert await service.redrive_unfinished(session) == 0
        await service.drain_jobs()
        assert await _skill_count(session, "player:done") == 0

    @pytest.mark.asyncio
    async def test_a_queued_job_is_redriven_too(self, session: AsyncSession) -> None:
        crossing = make_crossing(actor="player:queued", motif_id=MALFORMED_MOTIF, difficulty_tier=1)
        waiting = InventionJob(
            actor=crossing.actor,
            motif_id=crossing.motif_id,
            crossing_json=service.crossing_to_json(crossing),
            status=JobStatus.QUEUED,
        )
        session.add(waiting)
        await session.commit()

        assert await service.redrive_unfinished(session) == 1
        await service.drain_jobs()

        assert (await _reload(session, waiting.id)).status == JobStatus.REJECTED
