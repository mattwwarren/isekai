"""Upgrade candidates on a level-up offer: list, rank, enqueue and deliver them (RFC 0017 A4).

Proposal D-OFFERGEN and D-HELDCAP, not yet in ARCHITECTURE.md. An upgrade is an
evolution of one held skill or a fusion of two, offered as an ordinary candidate
the model has already generated, validated and balance-checked, so a pick needs
no further model call. It is an ordinary offer job
(``invention_service.enqueue_upgrade_candidate``) with its parents on the row;
the pick retires them in the grant's own transaction, and an unpicked one leaves
them untouched.

- ``list_upgrades``: what may be offered, from the two existing definitions of
  "qualifies" (``skill_service.evolvable_skill_ids`` and
  ``skill_pair_service.fusable_pairs``), evolve before fuse, each in its own
  strength order. A parent busy with another job is not filtered here: the
  enqueue refuses it.
- ``passed_on`` and ``rank``: the rotation. An option the player was shown and
  passed on (a DECLINED, validated upgrade row of another offer) gives way to
  one never passed, then to the least recently passed.
- ``enqueue_upgrades``: enqueue in rank order until the wanted count is met,
  skipping a refusal.
- ``candidate_from_job`` and ``still_deliverable``: turn an OFFERED row into the
  frame's ``OfferCandidate``, dropping (and logging ``offer_upgrade_withdrawn``)
  an upgrade whose parents no longer qualify.

Imports ``skill_service``, ``skill_pair_service`` and ``invention.service``;
``offer_service`` imports this module, so there is no cycle.
"""

from __future__ import annotations

import logging
from collections.abc import Mapping, Sequence
from datetime import datetime
from typing import NamedTuple
from uuid import UUID

from sqlalchemy import func, select
from sqlalchemy.ext.asyncio import AsyncSession
from sqlmodel import col

from isekai_oracle.contract.link_offer import EvolveUpgrade, FuseUpgrade, OfferCandidate, UpgradeKind
from isekai_oracle.core.logging import get_logging_context
from isekai_oracle.invention import service as invention_service
from isekai_oracle.invention.client import ModelClient
from isekai_oracle.models.invention_job import InventionJob, JobStatus
from isekai_oracle.models.skill import GrantedSkill
from isekai_oracle.services import skill_pair_service, skill_service

LOGGER = logging.getLogger(__name__)

UpgradeKey = tuple[str, str | None]
"""An upgrade's identity across offers: ``(parent, second parent or None)``."""


class UpgradeOption(NamedTuple):
    """One upgrade an offer may carry: ``parents`` is one id for an evolve, the pair elder first for a fuse."""

    kind: UpgradeKind
    parents: tuple[str, ...]

    @property
    def key(self) -> UpgradeKey:
        return (self.parents[0], self.parents[1] if len(self.parents) > 1 else None)


class UpgradeSlots(NamedTuple):
    """What ``enqueue_upgrades`` fills: whose offer, which one, the ranked options and how many to take."""

    actor: str
    offer_id: str
    options: Sequence[UpgradeOption]
    want: int


async def list_upgrades(session: AsyncSession, actor: str) -> list[UpgradeOption]:
    """Every upgrade ``actor`` qualifies for now, evolve first then fuse, each strongest first."""
    evolves = await skill_service.evolvable_skill_ids(session, actor)
    fuses = await skill_pair_service.fusable_pairs(session, actor)
    return [
        *(UpgradeOption("evolve", (skill_id,)) for skill_id in evolves),
        *(UpgradeOption("fuse", pair) for pair in fuses),
    ]


async def passed_on(session: AsyncSession, actor: str, offer_id: str) -> dict[UpgradeKey, datetime]:
    """When ``actor`` last passed on each upgrade: the latest DECLINED, validated upgrade row of another offer.

    A row with a ``skill_id`` was generated and validated, so it could have been shown. A straggler
    the player never saw can count too, which is harmless. A FAILED stale-pick row is not a pass.
    """
    result = await session.execute(
        select(
            col(InventionJob.parent_skill_id),
            col(InventionJob.second_parent_skill_id),
            func.max(col(InventionJob.created_at)),
        )
        .where(
            col(InventionJob.actor) == actor,
            col(InventionJob.status) == JobStatus.DECLINED,
            col(InventionJob.parent_skill_id).is_not(None),
            col(InventionJob.skill_id).is_not(None),
            col(InventionJob.offer_id).is_not(None),
            col(InventionJob.offer_id) != offer_id,
        )
        .group_by(col(InventionJob.parent_skill_id), col(InventionJob.second_parent_skill_id))
    )
    return {(str(parent), second): at for parent, second, at in result.all()}


def rank(options: Sequence[UpgradeOption], passed: Mapping[UpgradeKey, datetime]) -> list[UpgradeOption]:
    """``options`` in rotation order: never passed first, then least recently passed; ties keep the base order."""
    return sorted(options, key=lambda option: (option.key in passed, passed.get(option.key, datetime.min)))


async def enqueue_upgrades(
    session: AsyncSession, slots: UpgradeSlots, client: ModelClient | None = None
) -> list[UUID]:
    """Enqueue up to ``slots.want`` upgrade candidates in rank order, skipping any the enqueue refuses.

    Each refusal is logged once by ``enqueue_upgrade_candidate`` itself (``offer_upgrade_skipped``)
    and ends its own transaction there, so no option's row locks are held while the next is locked.
    """
    job_ids: list[UUID] = []
    for option in slots.options:
        if len(job_ids) >= slots.want:
            break
        job_id = await invention_service.enqueue_upgrade_candidate(
            session, slots.actor, option.parents, offer_id=slots.offer_id, model_client=client
        )
        if job_id is not None:
            job_ids.append(job_id)
    return job_ids


def job_parents(job: InventionJob) -> tuple[str, ...]:
    """The parents an offer row names, elder first: ``()`` for a plain new-skill candidate."""
    return tuple(parent for parent in (job.parent_skill_id, job.second_parent_skill_id) if parent is not None)


def candidate_from_job(job: InventionJob) -> OfferCandidate:
    """The frame candidate an OFFERED row holds, with ``upgrade`` set when the row names parents."""
    document = (job.response_json or {})["skill"]
    parents = list(job_parents(job))
    if len(parents) == 1:
        return OfferCandidate.model_validate(
            {**document, "upgrade": EvolveUpgrade(kind="evolve", parents=parents).model_dump()}
        )
    if parents:
        return OfferCandidate.model_validate(
            {**document, "upgrade": FuseUpgrade(kind="fuse", parents=parents).model_dump()}
        )
    return OfferCandidate.model_validate(document)


async def still_deliverable(session: AsyncSession, jobs: Sequence[InventionJob]) -> list[InventionJob]:
    """``jobs`` less any upgrade whose parents no longer qualify, each drop logged ``offer_upgrade_withdrawn``.

    An upgrade qualifies while every parent is held by the row's actor and, for one parent,
    ``evolved_at`` is unset. A dropped row is not touched: it stays OFFERED, and a later pick of it
    takes the stale-pick path. Plain candidates pass through. One column select for every parent.
    """
    named = sorted({parent for job in jobs for parent in job_parents(job)})
    if not named:
        return list(jobs)
    result = await session.execute(
        select(col(GrantedSkill.id), col(GrantedSkill.actor), col(GrantedSkill.evolved_at)).where(
            col(GrantedSkill.id).in_(named)
        )
    )
    held = {skill_id: (actor, evolved) for skill_id, actor, evolved in result.all()}
    kept: list[InventionJob] = []
    for job in jobs:
        parents = job_parents(job)
        if all(_qualifies(held.get(parent), job.actor, single=len(parents) == 1) for parent in parents):
            kept.append(job)
            continue
        LOGGER.info(
            "offer_upgrade_withdrawn",
            extra={
                **get_logging_context(),
                "actor": job.actor,
                "offer_id": job.offer_id,
                "job_id": str(job.id),
                "parent_ids": list(parents),
            },
        )
    return kept


def _qualifies(row: tuple[str, datetime | None] | None, actor: str, *, single: bool) -> bool:
    if row is None or row[0] != actor:
        return False
    return not (single and row[1] is not None)
