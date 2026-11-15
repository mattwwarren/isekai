"""The bravest's rite rides the next offer (RFC 0017 A5, #1065).

A player's rite is generated at bestow time and banked as an ``invention_job`` held at ``offered``
under a reserved, unguessable marker (``rite_bank_service``). The bank row is its only owner and
never moves. Every offer frame shows the body's unconsumed rite as a card, leaving out the
lowest-ranked own card past three (the top-up), with nothing written. The rite is consumed only at
the resolution of an offer that showed it, by one guarded update that records who, when and why:
a pick grants it, any other resolution declines it, an abandoned offer consumes nothing.

D-LLM: every model call is a ``StubClient``; balance is accepted (``patch_accepting_balance``).
"""

from __future__ import annotations

import asyncio
import logging
from collections.abc import Callable, Iterator
from contextlib import contextmanager
from typing import NamedTuple
from uuid import UUID

import pytest
from sqlalchemy import func, select, update
from sqlalchemy.ext.asyncio import AsyncSession
from sqlmodel import col

from isekai_oracle.contract.common import SocialBreakState
from isekai_oracle.contract.link_offer import OfferCandidate
from isekai_oracle.contract.skill import Skill
from isekai_oracle.core.config import settings
from isekai_oracle.db import session as db_session
from isekai_oracle.domain.offer_mix import plan_mix
from isekai_oracle.domain.skill_progress import FUSE_PAIR_COUNT
from isekai_oracle.invention import service as invention_service
from isekai_oracle.models.invention_job import InventionJob, JobStatus
from isekai_oracle.models.skill import GrantedSkill
from isekai_oracle.services import (
    body_service,
    link_service,
    offer_service,
    rite_bank_service,
    skill_service,
    skill_xp_service,
    teaching_service,
)
from isekai_oracle.tests.helpers.invention import (
    DODGE_BURST,
    DODGE_THEN_STRIKE,
    PARRY_THEN_STRIKE,
    SNEAK_OBSERVE,
    StubClient,
    _serve,
    valid_response,
)
from isekai_oracle.tests.helpers.logs import capture_logs, logged_list, logged_named, logged_number, logged_text
from isekai_oracle.tests.integration.link_service.conftest import _bravest_break
from isekai_oracle.tests.integration.support.captures import pin_world_flavor
from isekai_oracle.tests.integration.support.crossing_bank import seed_bank_row, seed_bank_two
from isekai_oracle.tests.integration.support.floors import (
    BRAVEST_ACTOR,
    BRAVEST_EVENT_ID,
    BRAVEST_FLOOR,
    floor_with_bravest,
)
from isekai_oracle.tests.integration.support.invention import _taught_jobs, patch_accepting_balance
from isekai_oracle.tests.integration.support.offers import (
    _delivered,
    _land_job,
    _offer_rows,
    _request,
    _seed_rite,
    _seed_scored_candidate,
    _seed_upgrade_candidate,
)
from isekai_oracle.tests.integration.support.runs import death
from isekai_oracle.tests.integration.support.skills import GrantSkillFactory, seed_held_pair

pytestmark = pytest.mark.asyncio

TRAINED = 30.0
"""Above ``EVOLVE_USAGE_GATE`` (25.0): the skill may be offered for evolution."""

SERVICES_LOGGER = logging.getLogger("isekai_oracle.services")
"""``offer_service`` and ``rite_bank_service`` both log under it."""


@pytest.fixture(autouse=True)
def pinned_world_flavor(monkeypatch: pytest.MonkeyPatch) -> None:
    pin_world_flavor(monkeypatch)


@pytest.fixture(autouse=True)
def accept_every_skill(monkeypatch: pytest.MonkeyPatch) -> None:
    patch_accepting_balance(monkeypatch)


@pytest.fixture
def model(monkeypatch: pytest.MonkeyPatch) -> StubClient:
    """One stub every job resolves; ``calls`` counts the model calls an offer cost."""
    return _serve(monkeypatch, StubClient(valid_response()))


@contextmanager
def _logs() -> Iterator[list[logging.LogRecord]]:
    with capture_logs(SERVICES_LOGGER, logging.INFO) as records:
        yield records


async def _ask(
    session: AsyncSession, actor: str, offer_id: str, *, upgrades: bool = True, prefetch: bool = False
) -> None:
    """One ``offer_request``, not waited on: the collection runs in the background."""
    await offer_service.ask_offer(
        session,
        offer_service.OfferAsk(actor=actor, level=2, offer_id=offer_id, prefetch=prefetch, reads_upgrades=upgrades),
    )


async def _reload(session: AsyncSession, job_id: UUID) -> InventionJob:
    session.expire_all()
    job: InventionJob | None = await session.get(InventionJob, job_id)
    assert job is not None
    return job


class _Snap(NamedTuple):
    """A seeded row's columns, read while fresh: a later ``expire_all`` or rollback expires the ORM object."""

    id: UUID
    offer_id: str | None
    skill_id: str | None


def _snap(job: InventionJob) -> _Snap:
    return _Snap(id=job.id, offer_id=job.offer_id, skill_id=job.skill_id)


def _taught(candidates: tuple[Skill, ...]) -> list[Skill]:
    return [c for c in candidates if c.provenance.taught_by is not None]


def _upgrades(candidates: tuple[Skill, ...]) -> list[OfferCandidate]:
    return [c for c in candidates if isinstance(c, OfferCandidate) and c.upgrade is not None]


def _news(candidates: tuple[Skill, ...]) -> list[Skill]:
    return [c for c in candidates if c.provenance.taught_by is None and c not in _upgrades(candidates)]


def _ids(ready: link_service.OfferReady) -> list[str]:
    return [c.id for c in ready.candidates]


def _is_marker(offer_id: str | None) -> bool:
    return offer_id is not None and offer_id.startswith(rite_bank_service.BANK_PREFIX)


async def _pick(
    session: AsyncSession,
    offer_id: str,
    skill_id: str | None,
    *,
    declined: bool = False,
    entry: offer_service.EntryPick | None = None,
) -> None:
    await offer_service.resolve_offer_choice(
        session, offer_id=offer_id, skill_id=skill_id, declined=declined, entry=entry
    )


async def _granted(session: AsyncSession, actor: str) -> list[GrantedSkill]:
    session.expire_all()
    result = await session.execute(select(GrantedSkill).where(col(GrantedSkill.actor) == actor))
    return list(result.scalars().all())


async def _assert_unconsumed(session: AsyncSession, rite: _Snap) -> None:
    row = await _reload(session, rite.id)
    assert (row.consumed_at, row.consumed_by_offer, row.consumed_reason) == (None, None, None)
    assert row.offer_id == rite.offer_id
    assert _is_marker(row.offer_id)


async def _assert_consumed(session: AsyncSession, rite: _Snap, offer_id: str, reason: str, status: JobStatus) -> None:
    row = await _reload(session, rite.id)
    assert (row.consumed_by_offer, row.consumed_reason, row.status) == (offer_id, reason, status)
    assert row.consumed_at is not None
    assert row.offer_id == rite.offer_id


class TestBuildAndDelivery:
    async def test_an_upgrade_capable_offer_carries_the_rite_beside_an_upgrade(
        self, session: AsyncSession, actor: str, grant_skill: GrantSkillFactory, model: StubClient
    ) -> None:
        await grant_skill(actor, id="skill:ready", proficiency=TRAINED)
        await seed_bank_two(session, actor)
        rite = _snap(await _seed_rite(session, actor))

        with _logs() as records:
            ready = await _request(session, actor, "offer:build:1", reads_upgrades=True)

        [carried] = _taught(ready.candidates)
        assert carried.provenance.taught_by == BRAVEST_EVENT_ID
        assert carried.id == rite.skill_id
        assert len(ready.candidates) == 3
        assert len(_upgrades(ready.candidates)) >= 1
        await _assert_unconsumed(session, rite)
        assert all(not rite_bank_service.is_rite(row) for row in await _offer_rows(session, "offer:build:1"))
        assert model.calls == 2
        [shown] = logged_named(records, "offer_rite_shown")
        assert logged_text(shown, "job_id") == str(rite.id)
        [requested] = logged_named(records, "offer_requested")
        assert logged_number(requested, "rite") == 1
        [collected] = logged_named(records, "offer_collected")
        assert vars(collected)["rite"] is True

    async def test_a_legacy_socket_carries_the_rite_with_its_bare_entries(
        self, session: AsyncSession, actor: str, grant_skill: GrantSkillFactory, model: StubClient
    ) -> None:
        await grant_skill(actor, id="skill:ready", proficiency=TRAINED)
        await seed_bank_two(session, actor)
        await _seed_rite(session, actor)

        ready = await _request(session, actor, "offer:build:legacy")

        assert len(_taught(ready.candidates)) == 1
        assert len(ready.candidates) == 3
        assert ready.evolve == ("skill:ready",)
        assert model.calls == 2

    async def test_at_the_cap_the_rite_takes_a_slot_and_upgrades_fill_the_rest(
        self, session: AsyncSession, actor: str, grant_skill: GrantSkillFactory, model: StubClient
    ) -> None:
        """R1: held == cap (3 at floor 0); the rite still shows beside two upgrades."""
        for index in range(3):
            await grant_skill(actor, id=f"skill:{index}", proficiency=TRAINED)
        await seed_bank_row(session, actor, SNEAK_OBSERVE, score=9.0)
        await _seed_rite(session, actor)

        ready = await _request(session, actor, "offer:cap:1", reads_upgrades=True)

        assert len(_taught(ready.candidates)) == 1
        assert len(_upgrades(ready.candidates)) == 2
        assert _news(ready.candidates) == []

    async def test_over_the_cap_a_picked_rite_makes_every_later_card_an_upgrade(
        self, session: AsyncSession, actor: str, grant_skill: GrantSkillFactory, model: StubClient
    ) -> None:
        for index in range(3):
            await grant_skill(actor, id=f"skill:{index}", proficiency=TRAINED)
        await seed_bank_row(session, actor, SNEAK_OBSERVE, score=9.0)
        rite = _snap(await _seed_rite(session, actor))
        await _request(session, actor, "offer:over:1", reads_upgrades=True)

        await _pick(session, "offer:over:1", rite.skill_id)
        assert await skill_service.held_skill_count(session, actor) == 4

        later = await _request(session, actor, "offer:over:2", reads_upgrades=True)

        assert _taught(later.candidates) == []
        assert _news(later.candidates) == []
        assert len(_upgrades(later.candidates)) == len(later.candidates) > 0

    @pytest.mark.parametrize("declined", [False, True], ids=["picked", "declined"])
    async def test_at_the_cap_with_no_upgrade_the_offer_is_the_rite_alone(
        self, session: AsyncSession, actor: str, grant_skill: GrantSkillFactory, model: StubClient, declined: bool
    ) -> None:
        for index in range(3):
            await grant_skill(actor, id=f"skill:{index}", proficiency=0.0)
        await seed_bank_row(session, actor, SNEAK_OBSERVE, score=9.0)
        rite = _snap(await _seed_rite(session, actor))

        ready = await _request(session, actor, "offer:cap:alone", reads_upgrades=True)

        assert _ids(ready) == [rite.skill_id]
        assert ready.exhausted is False
        assert await _offer_rows(session, "offer:cap:alone") == []
        assert model.calls == 0

        await _pick(session, "offer:cap:alone", None if declined else rite.skill_id, declined=declined)

        if declined:
            await _assert_consumed(session, rite, "offer:cap:alone", "declined", JobStatus.DECLINED)
            assert await skill_service.held_skill_count(session, actor) == 3
        else:
            await _assert_consumed(session, rite, "offer:cap:alone", "picked", JobStatus.GRANTED)
            assert await skill_service.held_skill_count(session, actor) == 4

    @pytest.mark.parametrize("held", [1, 2])
    async def test_below_the_cap_the_share_splits_the_remaining_room(
        self, session: AsyncSession, actor: str, grant_skill: GrantSkillFactory, model: StubClient, held: int
    ) -> None:
        for index in range(held):
            await grant_skill(actor, id=f"skill:{index}", proficiency=TRAINED)
        await seed_bank_two(session, actor)
        await _seed_rite(session, actor)
        expected = plan_mix(held, 3, limit=2, upgrades_available=held, news_available=2)

        ready = await _request(session, actor, f"offer:share:{held}", reads_upgrades=True)

        assert len(_taught(ready.candidates)) == 1
        assert (len(_upgrades(ready.candidates)), len(_news(ready.candidates))) == (expected.upgrades, expected.news)
        assert model.calls == expected.upgrades + expected.news

    async def test_a_rite_alone_runs_no_verb_fallback(
        self, session: AsyncSession, actor: str, model: StubClient, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        fallbacks: list[str] = []

        async def no_fallback(_session: AsyncSession, owner: str, _granted: object = None) -> list[object]:
            fallbacks.append(owner)
            return []

        monkeypatch.setattr(offer_service, "_fallback_candidates", no_fallback)
        rite = _snap(await _seed_rite(session, actor))

        upgraded = await _request(session, actor, "offer:alone:up", reads_upgrades=True)
        assert (_ids(upgraded), upgraded.exhausted) == ([rite.skill_id], False)
        await _pick(session, "offer:alone:up", None, declined=True)

        legacy_rite = _snap(await _seed_rite(session, actor))
        legacy = await _request(session, actor, "offer:alone:legacy")

        assert _ids(legacy) == [legacy_rite.skill_id]
        assert fallbacks == []
        assert model.calls == 0

    @pytest.mark.parametrize("upgrades", [True, False], ids=["upgrade", "legacy"])
    async def test_the_rites_motif_is_not_offered_twice(
        self, session: AsyncSession, actor: str, model: StubClient, upgrades: bool
    ) -> None:
        await seed_bank_row(session, actor, DODGE_THEN_STRIKE, score=9.9)
        await seed_bank_row(session, actor, SNEAK_OBSERVE, score=9.0)
        await _seed_rite(session, actor)

        await _request(session, actor, "offer:motif", reads_upgrades=upgrades)

        assert [row.motif_id for row in await _offer_rows(session, "offer:motif")] == [SNEAK_OBSERVE]
        assert model.calls == 1

    async def test_an_offer_waits_for_a_rite_still_generating(
        self, session: AsyncSession, actor: str, model: StubClient
    ) -> None:
        await seed_bank_row(session, actor, SNEAK_OBSERVE, score=9.0)
        rite = _snap(await _seed_rite(session, actor, status=JobStatus.RUNNING))

        async def land() -> None:
            await asyncio.sleep(0.3)
            async with db_session.async_session_maker() as landing:
                await _land_job(landing, rite.id)

        await _ask(session, actor, "offer:waits")
        landed = asyncio.create_task(land())
        await offer_service.drain_offers()
        await landed

        (ready,) = _delivered(actor)
        assert f"skill:landed:{rite.id}" in _ids(ready)
        assert len(ready.candidates) == 2

    @pytest.mark.usefixtures("impatient")
    async def test_a_rite_unfinished_at_the_deadline_is_not_shown_and_not_consumed(
        self, session: AsyncSession, actor: str, model: StubClient
    ) -> None:
        await seed_bank_row(session, actor, SNEAK_OBSERVE, score=9.0)
        rite = _snap(await _seed_rite(session, actor, status=JobStatus.RUNNING))

        ready = await _request(session, actor, "offer:deadline", reads_upgrades=True)

        assert _taught(ready.candidates) == []
        assert len(ready.candidates) == 1
        await _assert_unconsumed(session, rite)
        assert (await _reload(session, rite.id)).status is JobStatus.RUNNING

        await _land_job(session, rite.id)
        later = await _request(session, actor, "offer:deadline:next", reads_upgrades=True)
        assert len(_taught(later.candidates)) == 1

    async def test_a_rite_is_never_shown_for_another_actor_or_a_persona_taught_row(
        self, session: AsyncSession, actor: str, actor_factory: Callable[[], str], model: StubClient
    ) -> None:
        other = actor_factory()
        await _seed_rite(session, other)
        persona_row = await _seed_rite(session, actor, teacher="persona:3:0")
        persona_row.offer_id = None
        await session.commit()

        ready = await _request(session, actor, "offer:foreign")

        assert ready.candidates == ()
        assert model.calls == 0

    @pytest.mark.parametrize("status", [JobStatus.REJECTED, JobStatus.FAILED, JobStatus.DECLINED, JobStatus.GRANTED])
    async def test_a_terminal_rite_is_never_shown(
        self, session: AsyncSession, actor: str, model: StubClient, status: JobStatus
    ) -> None:
        await _seed_rite(session, actor, status=status)

        ready = await _request(session, actor, f"offer:terminal:{status.value}")

        assert ready.candidates == ()

    async def test_a_consumed_rite_is_never_shown_again(
        self, session: AsyncSession, actor: str, model: StubClient
    ) -> None:
        rite = _snap(await _seed_rite(session, actor))
        await session.execute(
            update(InventionJob).where(col(InventionJob.id) == rite.id).values(consumed_at=func.now())
        )
        await session.commit()

        ready = await _request(session, actor, "offer:consumed:never")

        assert ready.candidates == ()

    async def test_an_earlier_bodys_rite_is_not_shown_and_the_new_bodys_is(
        self, session: AsyncSession, actor: str, model: StubClient
    ) -> None:
        old = _snap(await _seed_rite(session, actor))
        await body_service.end_current_body(session, actor)
        await session.commit()

        ready = await _request(session, actor, "offer:old-body")
        assert ready.candidates == ()

        new = _snap(await _seed_rite(session, actor))
        later = await _request(session, actor, "offer:new-body")

        assert _ids(later) == [new.skill_id]
        await _assert_unconsumed(session, old)

    async def test_a_client_id_with_the_bank_prefix_is_an_ordinary_offer(
        self, session: AsyncSession, actor: str, actor_factory: Callable[[], str], model: StubClient
    ) -> None:
        """Nothing matches on the prefix, so a lookalike id touches no other actor's banked row."""
        other = actor_factory()
        theirs = _snap(await _seed_rite(session, other))
        lookalike = f"{rite_bank_service.BANK_PREFIX}{'0' * 32}"
        await seed_bank_row(session, actor, SNEAK_OBSERVE, score=9.0)

        ready = await _request(session, actor, lookalike)
        await _pick(session, rite_bank_service.bank_offer_id(), theirs.skill_id)

        assert len(ready.candidates) == 1
        assert _taught(ready.candidates) == []
        await _assert_unconsumed(session, theirs)
        assert (await _reload(session, theirs.id)).status is JobStatus.OFFERED
        assert model.calls == 1


async def _three_news(
    session: AsyncSession,
    actor: str,
    offer_id: str,
    motifs: tuple[str, str, str],
    scores: tuple[float, ...] = (9, 7, 5),
) -> list[_Snap]:
    return [
        _snap(await _seed_scored_candidate(session, actor, offer_id, motif, score))
        for motif, score in zip(motifs, scores, strict=True)
    ]


class TestThePrefetchedOfferIsToppedUp:
    async def test_a_prefetched_offer_is_topped_up_after_the_bestow(
        self, session: AsyncSession, actor: str, model: StubClient
    ) -> None:
        """R2's headline: prefetch, bestow, then the real ask of the same offer id shows the rite."""
        await floor_with_bravest(session, settings.world_id)
        for motif, score in ((SNEAK_OBSERVE, 9.0), (DODGE_BURST, 7.0), (PARRY_THEN_STRIKE, 5.0)):
            await seed_bank_row(session, actor, motif, score=score)
        await _ask(session, actor, "offer:prefetch", prefetch=True)
        await offer_service.drain_offers()
        (first,) = _delivered(actor)
        assert len(first.candidates) == 3
        assert _taught(first.candidates) == []

        await teaching_service.maybe_enqueue_teaching(session, _bravest_break(actor, SocialBreakState.YIELD))
        await invention_service.drain_jobs()
        calls = model.calls
        with _logs() as records:
            second = await _request(session, actor, "offer:prefetch", reads_upgrades=True)

        [carried] = _taught(second.candidates)
        assert carried.provenance.taught_by == BRAVEST_EVENT_ID
        assert _ids(second)[0] == carried.id
        assert len(second.candidates) == 3
        rows = {row.motif_id: row for row in await _offer_rows(session, "offer:prefetch")}
        assert set(rows) == {SNEAK_OBSERVE, DODGE_BURST, PARRY_THEN_STRIKE}
        assert all(row.status is JobStatus.OFFERED for row in rows.values())
        assert rows[PARRY_THEN_STRIKE].skill_id not in _ids(second)
        assert model.calls == calls
        [shown] = logged_named(records, "offer_rite_shown")
        assert logged_list(shown, "dropped") == [str(rows[PARRY_THEN_STRIKE].id)]

    async def test_a_second_and_third_re_ask_add_nothing(
        self, session: AsyncSession, actor: str, model: StubClient
    ) -> None:
        await _three_news(session, actor, "offer:again", ("alpha", "beta", "gamma"))
        rite = await _seed_rite(session, actor)
        rite_id = rite.id
        before = (rite.status, rite.offer_id, rite.updated_at, rite.consumed_at)
        first = await _request(session, actor, "offer:again", reads_upgrades=True)

        second = await _request(session, actor, "offer:again", reads_upgrades=True)
        third = await _request(session, actor, "offer:again", reads_upgrades=True)

        assert _ids(first) == _ids(second) == _ids(third)
        assert len(await _offer_rows(session, "offer:again")) == 3
        after = await _reload(session, rite_id)
        assert (after.status, after.offer_id, after.updated_at, after.consumed_at) == before
        assert model.calls == 0

    async def test_the_lowest_score_is_left_out(self, session: AsyncSession, actor: str) -> None:
        cards = await _three_news(session, actor, "offer:rank:score", ("alpha", "beta", "gamma"))
        await _seed_rite(session, actor)

        ready = await _request(session, actor, "offer:rank:score", reads_upgrades=True)

        assert cards[2].skill_id not in _ids(ready)
        assert {cards[0].skill_id, cards[1].skill_id} <= set(_ids(ready))
        assert (await _reload(session, cards[2].id)).status is JobStatus.OFFERED

    async def test_a_score_tie_leaves_out_the_greater_motif_id(self, session: AsyncSession, actor: str) -> None:
        cards = await _three_news(session, actor, "offer:rank:tie", ("alpha", "beta", "gamma"), (9, 5, 5))
        await _seed_rite(session, actor)

        ready = await _request(session, actor, "offer:rank:tie", reads_upgrades=True)

        assert cards[2].skill_id not in _ids(ready)
        assert cards[1].skill_id in _ids(ready)

    async def test_a_mixed_offer_leaves_out_the_new_skill_card_and_keeps_the_upgrade(
        self, session: AsyncSession, actor: str, grant_skill: GrantSkillFactory
    ) -> None:
        await grant_skill(actor, id="skill:x", proficiency=TRAINED)
        upgrade = _snap(
            await _seed_upgrade_candidate(session, actor, "offer:rank:mixed", JobStatus.OFFERED, parents=("skill:x",))
        )
        await _seed_scored_candidate(session, actor, "offer:rank:mixed", "alpha", 9.0)
        beta = _snap(await _seed_scored_candidate(session, actor, "offer:rank:mixed", "beta", 7.0))
        await _seed_rite(session, actor)

        with _logs() as records:
            ready = await _request(session, actor, "offer:rank:mixed", reads_upgrades=True)

        [shown] = logged_named(records, "offer_rite_shown")
        assert logged_list(shown, "dropped") == [str(beta.id)]
        assert len(_upgrades(ready.candidates)) == 1
        assert (await _reload(session, upgrade.id)).status is JobStatus.OFFERED

    async def test_an_all_upgrade_offer_leaves_out_the_last_in_rotation(
        self, session: AsyncSession, actor: str, grant_skill: GrantSkillFactory
    ) -> None:
        elder, younger = await seed_held_pair(grant_skill, session, actor, FUSE_PAIR_COUNT, proficiency=TRAINED)
        offer_id = "offer:rank:upgrades"
        cards = {
            parents: await _seed_upgrade_candidate(session, actor, offer_id, JobStatus.OFFERED, parents=parents)
            for parents in ((elder,), (younger,), (elder, younger))
        }
        passed = await _seed_upgrade_candidate(
            session, actor, "offer:rank:earlier", JobStatus.OFFERED, parents=(elder,)
        )
        passed.status = JobStatus.DECLINED
        passed.skill_id = "skill:passed"
        await session.commit()
        snaps = {parents: _snap(row) for parents, row in cards.items()}
        await _seed_rite(session, actor)

        with _logs() as records:
            ready = await _request(session, actor, offer_id, reads_upgrades=True)

        [shown] = logged_named(records, "offer_rite_shown")
        assert logged_list(shown, "dropped") == [str(snaps[(elder,)].id)]
        assert len(_upgrades(ready.candidates)) == 2
        assert (await _reload(session, snaps[(elder,)].id)).status is JobStatus.OFFERED

    async def test_fewer_than_three_cards_leave_nothing_out(self, session: AsyncSession, actor: str) -> None:
        await _seed_scored_candidate(session, actor, "offer:short", "alpha", 9.0)
        await _seed_scored_candidate(session, actor, "offer:short", "beta", 7.0)
        await _seed_rite(session, actor)

        ready = await _request(session, actor, "offer:short", reads_upgrades=True)

        assert len(ready.candidates) == 3

    async def test_a_same_motif_card_is_left_out_first(self, session: AsyncSession, actor: str) -> None:
        dupe = _snap(await _seed_scored_candidate(session, actor, "offer:dupe", DODGE_THEN_STRIKE, 9.9))
        await _seed_scored_candidate(session, actor, "offer:dupe", "beta", 1.0)
        rite = _snap(await _seed_rite(session, actor))

        ready = await _request(session, actor, "offer:dupe", reads_upgrades=True)

        assert dupe.skill_id not in _ids(ready)
        assert rite.skill_id in _ids(ready)
        assert len(ready.candidates) == 2


class TestConsumption:
    async def test_a_stale_rite_only_offer_stays_exhausted_across_a_new_body(
        self, session: AsyncSession, actor: str, model: StubClient
    ) -> None:
        old_rite = _snap(await _seed_rite(session, actor))
        stale_offer = "offer:stale:old-body"
        consumer_offer = "offer:stale:consumer"

        first = await _request(session, actor, stale_offer, reads_upgrades=True)
        second = await _request(session, actor, consumer_offer, reads_upgrades=True)
        assert _ids(first) == _ids(second) == [old_rite.skill_id]
        await _pick(session, consumer_offer, old_rite.skill_id)

        await body_service.end_current_body(session, actor)
        new_rite = _snap(await _seed_rite(session, actor))

        stale = await _request(session, actor, stale_offer, reads_upgrades=True)
        repeated = await _request(session, actor, stale_offer, reads_upgrades=True)

        assert stale.candidates == repeated.candidates == ()
        assert stale.exhausted is repeated.exhausted is True
        await _assert_unconsumed(session, new_rite)

    async def test_a_rite_only_offer_reasks_as_exhausted_after_another_offer_consumes_the_rite(
        self, session: AsyncSession, actor: str, grant_skill: GrantSkillFactory, model: StubClient
    ) -> None:
        for index in range(3):
            await grant_skill(actor, id=f"skill:anchorless:{index}", proficiency=0.0)
        rite = _snap(await _seed_rite(session, actor))

        first = await _request(session, actor, "offer:anchorless:first", reads_upgrades=True)
        second = await _request(session, actor, "offer:anchorless:second", reads_upgrades=True)
        assert _ids(first) == _ids(second) == [rite.skill_id]

        await _pick(session, "offer:anchorless:first", rite.skill_id)
        exhausted = await _request(session, actor, "offer:anchorless:second", reads_upgrades=True)

        assert exhausted.candidates == ()
        assert exhausted.exhausted is True

    async def test_two_offers_showing_the_same_rite_only_one_consumes_it(
        self, session: AsyncSession, actor: str, model: StubClient
    ) -> None:
        await _seed_scored_candidate(session, actor, "offer:x", "alpha", 9.0)
        await _seed_scored_candidate(session, actor, "offer:y", "beta", 9.0)
        rite = _snap(await _seed_rite(session, actor))
        first = await _request(session, actor, "offer:x", reads_upgrades=True)
        second = await _request(session, actor, "offer:y", reads_upgrades=True)
        assert rite.skill_id in _ids(first)
        assert rite.skill_id in _ids(second)

        await _pick(session, "offer:x", rite.skill_id)
        with _logs() as records:
            await _pick(session, "offer:y", rite.skill_id)

        await _assert_consumed(session, rite, "offer:x", "picked", JobStatus.GRANTED)
        [lost] = logged_named(records, "offer_rite_not_granted")
        assert (logged_text(lost, "reason"), logged_text(lost, "offer_id")) == ("already_consumed", "offer:y")
        assert await skill_service.held_skill_count(session, actor) == 1

    async def test_a_decline_consumes_the_rite(self, session: AsyncSession, actor: str, model: StubClient) -> None:
        await _seed_scored_candidate(session, actor, "offer:decline", "alpha", 9.0)
        rite = _snap(await _seed_rite(session, actor))
        await _request(session, actor, "offer:decline", reads_upgrades=True)

        await _pick(session, "offer:decline", None, declined=True)

        await _assert_consumed(session, rite, "offer:decline", "declined", JobStatus.DECLINED)
        later = await _request(session, actor, "offer:after-decline", reads_upgrades=True)
        assert _taught(later.candidates) == []

    async def test_picking_another_card_consumes_the_rite_as_declined(
        self, session: AsyncSession, actor: str, model: StubClient
    ) -> None:
        card = _snap(await _seed_scored_candidate(session, actor, "offer:other", "alpha", 9.0))
        rite = _snap(await _seed_rite(session, actor))
        await _request(session, actor, "offer:other", reads_upgrades=True)

        await _pick(session, "offer:other", card.skill_id)

        await _assert_consumed(session, rite, "offer:other", "declined", JobStatus.DECLINED)
        assert await skill_service.held_skill_count(session, actor) == 1

    async def test_an_abandoned_offer_consumes_nothing(
        self, session: AsyncSession, actor: str, model: StubClient
    ) -> None:
        await _seed_scored_candidate(session, actor, "offer:abandoned", "alpha", 9.0)
        rite = _snap(await _seed_rite(session, actor))
        first = await _request(session, actor, "offer:abandoned", reads_upgrades=True)
        assert rite.skill_id in _ids(first)

        await _assert_unconsumed(session, rite)
        later = await _request(session, actor, "offer:after-abandon", reads_upgrades=True)
        assert _ids(later) == [rite.skill_id]

    async def test_a_pick_after_the_body_ended_grants_nothing_and_records_body_ended(
        self, session: AsyncSession, actor: str, model: StubClient
    ) -> None:
        rite = _snap(await _seed_rite(session, actor))
        await _request(session, actor, "offer:ended", reads_upgrades=True)
        await body_service.end_current_body(session, actor)
        await session.commit()

        with _logs() as records:
            await _pick(session, "offer:ended", rite.skill_id)

        await _assert_consumed(session, rite, "offer:ended", "body_ended", JobStatus.DECLINED)
        assert await _granted(session, actor) == []
        [lost] = logged_named(records, "offer_rite_not_granted")
        assert logged_text(lost, "reason") == "body_ended"

    async def test_a_decline_after_the_body_ended_records_body_ended(
        self, session: AsyncSession, actor: str, model: StubClient
    ) -> None:
        rite = _snap(await _seed_rite(session, actor))
        await _request(session, actor, "offer:ended:decline", reads_upgrades=True)
        await body_service.end_current_body(session, actor)
        await session.commit()

        await _pick(session, "offer:ended:decline", None, declined=True)

        await _assert_consumed(session, rite, "offer:ended:decline", "body_ended", JobStatus.DECLINED)

    @pytest.mark.parametrize("teacher", [BRAVEST_EVENT_ID, "chorus:mira-ashcroft"])
    async def test_a_picked_rite_is_granted_with_its_teacher_and_no_model_call(
        self, session: AsyncSession, actor: str, model: StubClient, teacher: str
    ) -> None:
        rite = _snap(await _seed_rite(session, actor, teacher=teacher))
        await _request(session, actor, "offer:picked", reads_upgrades=True)

        with _logs() as records:
            await _pick(session, "offer:picked", rite.skill_id)

        await _assert_consumed(session, rite, "offer:picked", "picked", JobStatus.GRANTED)
        [granted] = await _granted(session, actor)
        assert granted.skill_json["provenance"]["taught_by"] == teacher
        assert await skill_service.held_skill_count(session, actor) == 1
        assert model.calls == 0
        [consumed] = logged_named(records, "offer_rite_consumed")
        assert logged_text(consumed, "reason") == "picked"
        [resolved] = logged_named(records, "offer_resolved")
        assert logged_text(resolved, "skill_id") == rite.skill_id

    async def test_a_rite_that_landed_after_the_frame_is_not_consumed_by_a_pass_on(
        self, session: AsyncSession, actor: str, model: StubClient
    ) -> None:
        card = _snap(await _seed_scored_candidate(session, actor, "offer:late", "alpha", 9.0))
        await body_service.current_body(session, actor)
        await session.commit()
        first = await _request(session, actor, "offer:late", reads_upgrades=True)
        assert _taught(first.candidates) == []
        rite = _snap(await _seed_rite(session, actor))

        await _pick(session, "offer:late", card.skill_id)

        await _assert_unconsumed(session, rite)
        later = await _request(session, actor, "offer:after-late", reads_upgrades=True)
        assert _ids(later) == [rite.skill_id]

    async def test_a_pick_naming_the_rite_with_no_issued_record_is_refused(
        self, session: AsyncSession, actor: str, model: StubClient
    ) -> None:
        await _seed_scored_candidate(session, actor, "offer:restart", "alpha", 9.0)
        rite = _snap(await _seed_rite(session, actor))
        await _request(session, actor, "offer:restart", reads_upgrades=True)
        link_service.reset()

        with _logs() as records:
            await _pick(session, "offer:restart", rite.skill_id)

        assert len(logged_named(records, "offer_choice_unknown_skill")) == 1
        await _assert_unconsumed(session, rite)
        assert (await _reload(session, rite.id)).status is JobStatus.OFFERED

    @pytest.mark.parametrize("declined", [False, True], ids=["pick", "decline"])
    async def test_a_socket_that_does_not_host_the_actor_cannot_pick_or_pass_on_its_rite(
        self, session: AsyncSession, actor: str, model: StubClient, declined: bool
    ) -> None:
        await _seed_scored_candidate(session, actor, "offer:foreign:socket", "alpha", 9.0)
        rite = _snap(await _seed_rite(session, actor))
        await _request(session, actor, "offer:foreign:socket", reads_upgrades=True)
        stranger = offer_service.EntryPick(hosted_actors=frozenset({"player:stranger"}))

        with _logs() as records:
            await _pick(
                session, "offer:foreign:socket", None if declined else rite.skill_id, declined=declined, entry=stranger
            )

        await _assert_unconsumed(session, rite)
        assert (await _reload(session, rite.id)).status is JobStatus.OFFERED
        if not declined:
            [refused] = logged_named(records, "offer_choice_unknown_skill")
            assert logged_text(refused, "reason") == "not_hosted"
            assert [row.status for row in await _offer_rows(session, "offer:foreign:socket")] == [JobStatus.OFFERED]

    @pytest.mark.usefixtures("parked_invention_jobs")
    async def test_an_evolve_pick_leaves_the_rite_unconsumed(
        self, session: AsyncSession, actor: str, grant_skill: GrantSkillFactory, model: StubClient
    ) -> None:
        """D5: the deprecated bare entry arms consume nothing, so the rite rides the next offer."""
        await grant_skill(actor, id="skill:parent", proficiency=TRAINED)
        rite = _snap(await _seed_rite(session, actor))
        first = await _request(session, actor, "offer:evolve")
        assert first.evolve == ("skill:parent",)
        assert rite.skill_id in _ids(first)

        await _pick(
            session,
            "offer:evolve",
            None,
            entry=offer_service.EntryPick(hosted_actors=frozenset({actor}), evolve_id="skill:parent"),
        )

        await _assert_unconsumed(session, rite)

    async def test_a_grant_that_fails_leaves_the_rite_unconsumed(
        self, session: AsyncSession, actor: str, model: StubClient, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        rite = _snap(await _seed_rite(session, actor))
        await _request(session, actor, "offer:ungrantable", reads_upgrades=True)

        async def refuse(_session: AsyncSession, _job: InventionJob) -> bool:
            return False

        monkeypatch.setattr(invention_service, "grant_offer_candidate", refuse)
        with _logs() as records:
            await _pick(session, "offer:ungrantable", rite.skill_id)

        await _assert_unconsumed(session, rite)
        assert (await _reload(session, rite.id)).status is JobStatus.OFFERED
        [lost] = logged_named(records, "offer_rite_not_granted")
        assert logged_text(lost, "reason") == "ungrantable"

    async def test_the_guarded_consume_moves_one_row(self, session: AsyncSession, actor: str) -> None:
        rite = _snap(await _seed_rite(session, actor))

        async def consume(offer_id: str) -> bool:
            async with db_session.async_session_maker() as racer:
                moved = await rite_bank_service.consume(racer, rite.id, offer_id, rite_bank_service.Consumed.DECLINED)
                await racer.commit()
                return moved

        results = await asyncio.gather(consume("offer:race:a"), consume("offer:race:b"))

        assert sorted(results) == [False, True]
        row = await _reload(session, rite.id)
        assert row.consumed_by_offer == ("offer:race:a" if results[0] else "offer:race:b")

    async def test_a_stale_rite_cannot_replace_another_actors_pending_frame(
        self,
        session: AsyncSession,
        actor: str,
        actor_factory: Callable[[], str],
        model: StubClient,
        monkeypatch: pytest.MonkeyPatch,
    ) -> None:
        other = actor_factory()
        rite = _snap(await _seed_rite(session, actor))
        offer_id = "offer:pending:owner"

        await _ask(session, actor, offer_id, upgrades=True)
        await offer_service.drain_offers()
        issued = link_service.issued_rite(offer_id)
        assert issued is not None
        assert issued.actor == actor
        assert link_service.pending_offer_actor(offer_id) == actor

        assert await rite_bank_service.consume(session, rite.id, "offer:other:pick", rite_bank_service.Consumed.PICKED)
        await session.commit()

        async def enqueue(*_args: object, **_kwargs: object) -> tuple[list[UUID], dict[str, object]]:
            raise AssertionError

        monkeypatch.setattr(offer_service, "_enqueue_offer_jobs", enqueue)
        await _ask(session, other, offer_id, upgrades=True)

        assert link_service.pending_offer_actor(offer_id) == actor
        assert link_service.issued_rite(offer_id) == issued
        assert model.calls == 0

    async def test_another_actor_can_reuse_an_issued_rite_offer_id(
        self, session: AsyncSession, actor_factory: Callable[[], str]
    ) -> None:
        first, second = actor_factory(), actor_factory()
        offer_id = "offer:issued:reuse"
        first_rite = _snap(await _seed_rite(session, first))
        second_rite = _snap(await _seed_rite(session, second))

        ready = await _request(session, first, offer_id, reads_upgrades=True)
        assert _ids(ready) == [first_rite.skill_id]
        issued = link_service.issued_rite(offer_id)
        assert issued is not None
        assert issued.actor == first

        ready = await _request(session, second, offer_id, reads_upgrades=True)
        assert _ids(ready) == [second_rite.skill_id]
        issued = link_service.issued_rite(offer_id)
        assert issued is not None
        assert issued.actor == second

    async def test_another_actors_consume_under_the_same_offer_id_does_not_close_this_actors_offer(
        self,
        session: AsyncSession,
        actor_factory: Callable[[], str],
        grant_skill: GrantSkillFactory,
        model: StubClient,
    ) -> None:
        first, second = actor_factory(), actor_factory()
        offer_id = "offer:shared:id"
        for owner in (first, second):
            for index in range(3):
                await grant_skill(owner, id=f"skill:{owner}:{index}", proficiency=0.0)
        first_rite = _snap(await _seed_rite(session, first))
        ready = await _request(session, first, offer_id, reads_upgrades=True)
        assert _ids(ready) == [first_rite.skill_id]
        await _pick(session, offer_id, first_rite.skill_id)
        await _assert_consumed(session, first_rite, offer_id, "picked", JobStatus.GRANTED)

        second_rite = _snap(await _seed_rite(session, second))
        ready = await _request(session, second, offer_id, reads_upgrades=True)

        assert _ids(ready) == [second_rite.skill_id]
        assert model.calls == 0


class TestSkillXp:
    async def test_a_rite_only_offer_is_idempotent_before_and_after_resolution(
        self,
        session: AsyncSession,
        actor: str,
        grant_skill: GrantSkillFactory,
        model: StubClient,
        monkeypatch: pytest.MonkeyPatch,
    ) -> None:
        opened: list[str] = []
        consumed: list[str] = []

        async def open_offer(_session: AsyncSession, _actor: str, offer_id: str) -> None:
            opened.append(offer_id)

        async def consume_offer(_session: AsyncSession, _actor: str, offer_id: str) -> None:
            consumed.append(offer_id)

        monkeypatch.setattr(skill_xp_service, "open_offer", open_offer)
        monkeypatch.setattr(skill_xp_service, "consume_offer", consume_offer)
        for index in range(3):
            await grant_skill(actor, id=f"skill:idempotent:{index}", proficiency=0.0)
        rite = _snap(await _seed_rite(session, actor))
        offer_id = "offer:xp:idempotent"

        ready = await _request(session, actor, offer_id, reads_upgrades=True)
        assert [candidate.id for candidate in ready.candidates] == [rite.skill_id]
        assert model.calls == 0
        assert opened == [offer_id]

        await _ask(session, actor, offer_id)
        await offer_service.drain_offers()
        assert _delivered(actor) == []
        assert model.calls == 0
        assert opened == [offer_id]

        await _pick(session, offer_id, rite.skill_id)
        assert consumed == [offer_id]
        await _ask(session, actor, offer_id)
        await offer_service.drain_offers()

        # A re-ask of a resolved rite offer is answered, not silent (06b1db2f): one exhausted
        # frame for the same offer, no candidates, no model call, no second open or consume.
        delivered = _delivered(actor)
        assert [(ready.offer_id, ready.candidates, ready.exhausted) for ready in delivered] == [(offer_id, (), True)]
        assert model.calls == 0
        assert opened == [offer_id]
        assert consumed == [offer_id]

    async def test_a_rite_alone_offer_opens_its_skill_xp_and_only_a_granted_rite_pick_consumes_it(
        self,
        session: AsyncSession,
        actor: str,
        grant_skill: GrantSkillFactory,
        model: StubClient,
        monkeypatch: pytest.MonkeyPatch,
    ) -> None:
        """Main's #1140 meets A5: an offer that is the rite alone has no rows but is not exhausted."""
        opened: list[str] = []
        consumed: list[str] = []

        async def open_offer(_session: AsyncSession, _actor: str, offer_id: str) -> None:
            opened.append(offer_id)

        async def consume_offer(_session: AsyncSession, _actor: str, offer_id: str) -> None:
            consumed.append(offer_id)

        monkeypatch.setattr(skill_xp_service, "open_offer", open_offer)
        monkeypatch.setattr(skill_xp_service, "consume_offer", consume_offer)
        for index in range(3):
            await grant_skill(actor, id=f"skill:{index}", proficiency=0.0)
        rite = _snap(await _seed_rite(session, actor))
        await _request(session, actor, "offer:xp:alone", reads_upgrades=True)
        await _request(session, actor, "offer:xp:twin", reads_upgrades=True)

        await _pick(session, "offer:xp:alone", rite.skill_id)
        await _pick(session, "offer:xp:twin", rite.skill_id)

        assert opened == ["offer:xp:alone", "offer:xp:twin"]
        assert consumed == ["offer:xp:alone"]


class TestThePipeline:
    async def test_a_chorus_kill_banks_the_rite_and_grants_nothing(
        self, session: AsyncSession, actor: str, model: StubClient
    ) -> None:
        await floor_with_bravest(session, settings.world_id)
        killed = death(BRAVEST_ACTOR, BRAVEST_FLOOR).model_copy(update={"killer": actor, "t_ms": 5})

        job_id = await teaching_service.maybe_enqueue_chorus_reward(session, settings.world_id, killed)
        await invention_service.drain_jobs()

        assert job_id is not None
        job = await _reload(session, job_id)
        assert job.status is JobStatus.OFFERED
        assert _is_marker(job.offer_id)
        assert job.consumed_at is None
        assert await _granted(session, actor) == []
        assert len(await _taught_jobs(session, actor)) == 1
        assert model.calls == 1
