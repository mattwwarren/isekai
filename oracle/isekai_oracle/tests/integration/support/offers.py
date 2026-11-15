"""Level-up offer seams the offer suites share: the collapsed deadline, seeded candidate rows, the delivery read."""

import asyncio
import logging
from typing import Any
from uuid import UUID

import pytest
from sqlalchemy import select, update
from sqlalchemy.ext.asyncio import AsyncSession
from sqlmodel import col

from isekai_oracle.core.config import settings
from isekai_oracle.db import session as db_session
from isekai_oracle.invention import service as invention_service
from isekai_oracle.models.invention_job import InventionJob, JobStatus
from isekai_oracle.motifs.tracker import MotifCrossing
from isekai_oracle.services import body_service, link_service, offer_service, rite_bank_service
from isekai_oracle.tests.helpers.effects import make_skill
from isekai_oracle.tests.helpers.invention import DODGE_THEN_STRIKE, StubClient, _serve, make_crossing, valid_response
from isekai_oracle.tests.helpers.logs import logged_named
from isekai_oracle.tests.integration.support.floors import BRAVEST_EVENT_ID


@pytest.fixture
def impatient(monkeypatch: pytest.MonkeyPatch) -> None:
    """Collapse the collection deadline so a test does not wait the full cap.

    The setting is the one source for the slot-priority window too, so every
    ``PrioritySemaphore`` built after this fixture runs -- the lazily built
    ``invention_service.model_call_semaphore()`` included -- ages its waiters at
    0.5 s as well. Only one test here queues on the shared gate under it, with a
    single waiter, where rank decides nothing.
    """
    monkeypatch.setattr(settings, "oracle_offer_deadline_s", 0.5)
    monkeypatch.setattr(offer_service, "OFFER_POLL_INTERVAL_S", 0.01)


def _offered_fields(skill_id: str | None = None) -> dict[str, Any]:
    """The columns an ``offered`` candidate carries: its validated skill, that skill's id, and a prompt hash.

    The one builder for both the seeder and the row-flipper, so the two cannot
    drift. ``prompt_hash`` is what ``grant_offer_candidate`` requires of an
    ``offered`` row before it will grant it.
    """
    skill = make_skill(None) if skill_id is None else make_skill(None, id=skill_id)
    return {
        "response_json": {"skill": skill.model_dump(mode="json", by_alias=True)},
        "skill_id": skill.id,
        "prompt_hash": "sha256:0000000000000000",
    }


async def _land_after(offer_id: str, motif_id: str, *, after_s: float) -> None:
    """Flip one seeded ``running`` candidate to ``offered`` after ``after_s``, as a finishing job would.

    A compare-and-swap on ``running``, in a session of its own, so it lands
    only on a row nothing else has moved on.
    """
    await asyncio.sleep(after_s)
    async with db_session.async_session_maker() as session:
        await session.execute(
            update(InventionJob)
            .where(
                col(InventionJob.offer_id) == offer_id,
                col(InventionJob.motif_id) == motif_id,
                col(InventionJob.status) == JobStatus.RUNNING,
            )
            .values(status=JobStatus.OFFERED, **_offered_fields(f"skill:{offer_id}:{motif_id}"))
        )
        await session.commit()


async def _seed_candidate(
    session: AsyncSession, actor: str, offer_id: str, motif_id: str, status: JobStatus
) -> InventionJob:
    """A candidate row in a state the collection loop has to read, without running a job.

    The deadline cases are seeded rather than raced. A test that has to get a
    real model call to land inside a shortened deadline is a test whose verdict
    depends on how loaded the machine is; what these pin is what collection does
    with a candidate that has not finished, which is a property of the rows.

    An ``offered`` row also carries a real crossing, so a choice can grant it.
    """
    fields = _offered_row(actor, offer_id, motif_id) if status is JobStatus.OFFERED else {}
    row = InventionJob(
        actor=actor,
        motif_id=motif_id,
        offer_id=offer_id,
        status=status,
        **fields,
    )
    session.add(row)
    await session.commit()
    await session.refresh(row)
    return row


async def _seed_upgrade_candidate(
    session: AsyncSession, actor: str, offer_id: str, status: JobStatus, *, parents: tuple[str, ...]
) -> InventionJob:
    """Seed an upgrade-shaped candidate row without running an invention job."""
    row = await _seed_candidate(session, actor, offer_id, DODGE_THEN_STRIKE, status)
    row.parent_skill_id = parents[0]
    row.second_parent_skill_id = parents[1] if len(parents) > 1 else None
    await session.commit()
    await session.refresh(row)
    return row


async def _seed_rite(
    session: AsyncSession,
    actor: str,
    *,
    status: JobStatus = JobStatus.OFFERED,
    offer_id: str | None = None,
    teacher: str = BRAVEST_EVENT_ID,
) -> InventionJob:
    """A banked bravest's rite (RFC 0017 A5): a taught, parentless row under a bank marker, or under ``offer_id``.

    The open body is read (and lazily created) first, so its ``started_at`` precedes the row and the rite
    is the body's. Its motif is the shipped bravest's, ``dodge_then_strike``. ``status=RUNNING`` seeds a
    rite still generating (``_land_job`` finishes it); ``OFFERED`` carries a validated skill whose
    provenance names ``teacher``. Either way the row carries a crossing, as a real taught job does from
    its enqueue, so a pick can grant it.
    """
    await body_service.current_body(session, actor)
    marker = offer_id or rite_bank_service.bank_offer_id()
    motif_id = DODGE_THEN_STRIKE
    row = await _seed_candidate(session, actor, marker, motif_id, status)
    row.teacher_persona_id = teacher
    row.teacher_text = "The bravest yields."
    row.crossing_json = _offered_row(actor, marker, motif_id)["crossing_json"]
    if status is JobStatus.OFFERED:
        fields = _rite_fields(f"skill:rite:{row.id}", teacher)
        row.response_json = fields["response_json"]
        row.skill_id = fields["skill_id"]
    await session.commit()
    await session.refresh(row)
    return row


def _rite_fields(skill_id: str, teacher: str) -> dict[str, Any]:
    """``_offered_fields`` whose skill names its teacher (``provenance.taught_by``), as a rite's does."""
    fields = _offered_fields(skill_id)
    skill = fields["response_json"]["skill"]
    skill["provenance"] = {**skill["provenance"], "taught_by": teacher}
    return fields


async def _seed_scored_candidate(
    session: AsyncSession, actor: str, offer_id: str, motif_id: str, score: float
) -> InventionJob:
    """An ``offered`` new-skill candidate whose stored crossing carries ``score``, for the ranking cases.

    Its skill id is its own (``skill:<offer>:<motif>``), so a pick can name it.
    """
    row = await _seed_candidate(session, actor, offer_id, motif_id, JobStatus.OFFERED)
    fields = _offered_fields(f"skill:{offer_id}:{motif_id}")
    row.response_json = fields["response_json"]
    row.skill_id = fields["skill_id"]
    row.crossing_json = {**(row.crossing_json or {}), "score": score}
    await session.commit()
    await session.refresh(row)
    return row


async def _land_job(session: AsyncSession, job_id: UUID, *, teacher: str = BRAVEST_EVENT_ID) -> None:
    """Flip one ``running`` rite to ``offered`` by id, as its finishing job would.

    By id, not by offer and motif like ``_land_after``: a released rite no longer shares its offer's id.
    A compare-and-swap on ``running``, committed at once.
    """
    await session.execute(
        update(InventionJob)
        .where(col(InventionJob.id) == job_id, col(InventionJob.status) == JobStatus.RUNNING)
        .values(status=JobStatus.OFFERED, **_rite_fields(f"skill:landed:{job_id}", teacher))
    )
    await session.commit()


def _offered_row(actor: str, offer_id: str, motif_id: str, skill_id: str | None = None) -> dict[str, Any]:
    """``_offered_fields`` plus a real crossing for the offer, so a choice can grant the row."""
    crossing = MotifCrossing(
        actor=actor,
        motif_id=motif_id,
        score=9.0,
        difficulty_tier=1,
        event_ids=("event:seed",),
        offer_id=offer_id,
    )
    return _offered_fields(skill_id) | {"crossing_json": invention_service.crossing_to_json(crossing)}


def _delivered(actor: str) -> list[link_service.OfferReady]:
    """What the link would hand ``actor``'s socket: an offer is claimed only by its requester (#613)."""
    return link_service.take_ready_offers([actor])


@pytest.fixture
def no_model(monkeypatch: pytest.MonkeyPatch) -> StubClient:
    """The client every ``request_offer`` here resolves; its ``calls`` pin that an entry-only offer asks no model."""
    return _serve(monkeypatch, StubClient(valid_response()))


async def _request(
    session: AsyncSession, actor: str, offer_id: str, *, reads_upgrades: bool = False
) -> link_service.OfferReady:
    """Ask for an offer, wait for its collection, and take the one answer the link would carry.

    ``reads_upgrades`` is the asking socket's capability (RFC 0017 A4): ``False``, the default, is
    the pre-A4 shape a legacy socket gets.
    """
    await offer_service.ask_offer(
        session,
        offer_service.OfferAsk(actor=actor, level=2, offer_id=offer_id, prefetch=False, reads_upgrades=reads_upgrades),
    )
    await offer_service.drain_offers()
    (ready,) = _delivered(actor)
    return ready


async def _resolve(session: AsyncSession, offer_id: str, entry: offer_service.EntryPick) -> None:
    await offer_service.resolve_offer_choice(session, offer_id=offer_id, skill_id=None, declined=False, entry=entry)


async def _jobs(session: AsyncSession, actor: str) -> list[InventionJob]:
    session.expire_all()
    result = await session.execute(select(InventionJob).where(col(InventionJob.actor) == actor))
    return list(result.scalars().all())


def _refusals(records: list[logging.LogRecord]) -> list[logging.LogRecord]:
    return logged_named(records, "offer_choice_unknown_skill")


async def _offer_rows(session: AsyncSession, offer_id: str) -> list[InventionJob]:
    """Every candidate row of ``offer_id``, ordered by motif, read past the identity map."""
    session.expire_all()
    result = await session.execute(
        select(InventionJob).where(col(InventionJob.offer_id) == offer_id).order_by(col(InventionJob.motif_id))
    )
    return list(result.scalars().all())


async def _offer_statuses(session: AsyncSession, offer_id: str) -> list[JobStatus]:
    session.expire_all()
    result = await session.execute(select(col(InventionJob.status)).where(col(InventionJob.offer_id) == offer_id))
    return list(result.scalars().all())


async def _unfinished_job(
    session: AsyncSession, actor: str, parent: str, second: str | None, offer_id: str | None = None
) -> None:
    """A RUNNING job naming ``parent`` (and ``second``): a busy parent, from ``offer_id`` or from no offer."""
    crossing = make_crossing(actor=actor)
    session.add(
        InventionJob(
            actor=actor,
            motif_id=crossing.motif_id,
            crossing_json=invention_service.crossing_to_json(crossing),
            status=JobStatus.RUNNING,
            parent_skill_id=parent,
            second_parent_skill_id=second,
            offer_id=offer_id,
        )
    )
    await session.commit()
