"""Level-up offer seams the offer suites share: the collapsed deadline, seeded candidate rows, the delivery read."""

import asyncio
import logging
from typing import Any

import pytest
from sqlalchemy import select, update
from sqlalchemy.ext.asyncio import AsyncSession
from sqlmodel import col

from isekai_oracle.core.config import settings
from isekai_oracle.db import session as db_session
from isekai_oracle.invention import service as invention_service
from isekai_oracle.models.invention_job import InventionJob, JobStatus
from isekai_oracle.motifs.tracker import MotifCrossing
from isekai_oracle.services import link_service, offer_service
from isekai_oracle.tests.helpers.effects import make_skill
from isekai_oracle.tests.helpers.invention import StubClient, _serve, valid_response
from isekai_oracle.tests.helpers.logs import logged_named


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


async def _seed_candidate(session: AsyncSession, actor: str, offer_id: str, motif_id: str, status: JobStatus) -> None:
    """A candidate row in a state the collection loop has to read, without running a job.

    The deadline cases are seeded rather than raced. A test that has to get a
    real model call to land inside a shortened deadline is a test whose verdict
    depends on how loaded the machine is; what these pin is what collection does
    with a candidate that has not finished, which is a property of the rows.

    An ``offered`` row also carries a real crossing, so a choice can grant it.
    """
    fields: dict[str, Any] = {}
    if status is JobStatus.OFFERED:
        crossing = MotifCrossing(
            actor=actor,
            motif_id=motif_id,
            score=9.0,
            difficulty_tier=1,
            event_ids=("event:seed",),
            offer_id=offer_id,
        )
        fields = _offered_fields() | {"crossing_json": invention_service.crossing_to_json(crossing)}
    session.add(InventionJob(actor=actor, motif_id=motif_id, offer_id=offer_id, status=status, **fields))
    await session.commit()


def _delivered(actor: str) -> list[link_service.OfferReady]:
    """What the link would hand ``actor``'s socket: an offer is claimed only by its requester (#613)."""
    return link_service.take_ready_offers([actor])


@pytest.fixture
def no_model(monkeypatch: pytest.MonkeyPatch) -> StubClient:
    """The client every ``request_offer`` here resolves; its ``calls`` pin that an entry-only offer asks no model."""
    return _serve(monkeypatch, StubClient(valid_response()))


async def _request(session: AsyncSession, actor: str, offer_id: str) -> link_service.OfferReady:
    """Ask for an offer, wait for its collection, and take the one answer the link would carry."""
    await offer_service.request_offer(session, actor=actor, level=2, offer_id=offer_id, prefetch=False)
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
