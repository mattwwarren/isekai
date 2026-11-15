"""The bravest's rite rides the next offer (RFC 0017 A5, #1065).

A player's rite is generated at bestow time and banked as an ``invention_job`` held at ``offered``
under a reserved, unguessable marker (``rite_bank_service``). The next offer carries it: a fresh
build adopts it (``adopt_for_offer``), and a re-ask of an offer persisted before the bestow tops it
up (``top_up``), replacing the lowest-ranked deliverable card. It is consumed only once delivered
and then picked or declined; a rite still generating at the deadline, or not yet delivered when a
pick arrives, is released back to the bank for the next offer.

D-LLM: every model call is a ``StubClient``; balance is accepted (``patch_accepting_balance``).
"""

from __future__ import annotations

import asyncio
import logging
from collections.abc import Awaitable, Callable, Iterator
from contextlib import contextmanager
from typing import NamedTuple
from uuid import UUID

import pytest
from sqlalchemy import select
from sqlalchemy.ext.asyncio import AsyncSession, async_sessionmaker
from sqlmodel import col

from isekai_oracle.contract.common import SocialBreakState
from isekai_oracle.contract.link_offer import OfferCandidate
from isekai_oracle.contract.skill import Skill
from isekai_oracle.core.config import settings
from isekai_oracle.domain.offer_mix import plan_mix
from isekai_oracle.domain.skill_progress import FUSE_PAIR_COUNT
from isekai_oracle.invention import service as invention_service
from isekai_oracle.invention.service import SUPERSEDED_ERROR
from isekai_oracle.models.invention_job import InventionJob, JobStatus
from isekai_oracle.models.skill import GrantedSkill
from isekai_oracle.services import (
    body_service,
    link_service,
    offer_service,
    rite_bank_service,
    skill_service,
    teaching_service,
)
from isekai_oracle.tests.helpers.invention import DODGE_THEN_STRIKE, StubClient, _serve, valid_response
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
    _land_after,
    _land_job,
    _offer_rows,
    _request,
    _seed_candidate,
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


async def _parked(*_args: object, **_kwargs: object) -> None:
    """A ``_collect`` that never reaches its first poll, so its flight stays registered until stopped."""
    await asyncio.Event().wait()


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


def _is_marker(offer_id: str | None) -> bool:
    return offer_id is not None and offer_id.startswith(rite_bank_service.BANK_PREFIX)


async def _superseded_motifs(session: AsyncSession, offer_id: str) -> list[str]:
    return [
        row.motif_id
        for row in await _offer_rows(session, offer_id)
        if row.status is JobStatus.DECLINED and row.error == SUPERSEDED_ERROR
    ]


async def _live_motifs(session: AsyncSession, offer_id: str) -> list[str]:
    return sorted(
        row.motif_id
        for row in await _offer_rows(session, offer_id)
        if not (row.status is JobStatus.DECLINED and row.error == SUPERSEDED_ERROR)
    )


async def _pick(session: AsyncSession, offer_id: str, skill_id: str | None, *, declined: bool = False) -> None:
    await offer_service.resolve_offer_choice(session, offer_id=offer_id, skill_id=skill_id, declined=declined)


async def _granted(session: AsyncSession, actor: str) -> list[GrantedSkill]:
    session.expire_all()
    result = await session.execute(select(GrantedSkill).where(col(GrantedSkill.actor) == actor))
    return list(result.scalars().all())


class TestTheBuildPath:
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
        assert (await _reload(session, rite.id)).offer_id == "offer:build:1"
        assert model.calls == 2
        [log] = logged_named(records, "offer_rite_carried")
        assert (logged_text(log, "via"), logged_text(log, "job_id")) == ("build", str(rite.id))
        [requested] = logged_named(records, "offer_requested")
        assert logged_number(requested, "rite") == 1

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
        """R1: held == cap (3 at floor 0); the rite still shows, and a pick takes the body to cap + 1."""
        for index in range(3):
            await grant_skill(actor, id=f"skill:{index}", proficiency=TRAINED)
        await seed_bank_row(session, actor, "sneak_observe", score=9.0)
        rite = _snap(await _seed_rite(session, actor))

        ready = await _request(session, actor, "offer:cap:1", reads_upgrades=True)

        assert len(_taught(ready.candidates)) == 1
        assert len(_upgrades(ready.candidates)) == 2
        assert _news(ready.candidates) == []
        await _pick(session, "offer:cap:1", rite.skill_id)
        assert await skill_service.held_skill_count(session, actor) == 4

        later = await _request(session, actor, "offer:cap:2", reads_upgrades=True)

        assert _taught(later.candidates) == []
        assert _news(later.candidates) == []
        assert len(_upgrades(later.candidates)) == len(later.candidates) > 0
        assert model.calls > 0

    async def test_at_the_cap_with_no_upgrade_the_offer_is_the_rite_alone(
        self, session: AsyncSession, actor: str, grant_skill: GrantSkillFactory, model: StubClient
    ) -> None:
        for index in range(3):
            await grant_skill(actor, id=f"skill:{index}", proficiency=0.0)
        await seed_bank_row(session, actor, "sneak_observe", score=9.0)
        rite = _snap(await _seed_rite(session, actor))

        ready = await _request(session, actor, "offer:cap:alone", reads_upgrades=True)

        assert [c.id for c in ready.candidates] == [rite.skill_id]
        assert ready.exhausted is False
        assert model.calls == 0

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

    async def test_a_rite_alone_is_not_exhausted_and_runs_no_verb_fallback(
        self, session: AsyncSession, actor: str, model: StubClient, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        fallbacks: list[str] = []

        async def no_fallback(_session: AsyncSession, owner: str, _granted: object = None) -> list[object]:
            fallbacks.append(owner)
            return []

        monkeypatch.setattr(offer_service, "_fallback_candidates", no_fallback)
        rite = _snap(await _seed_rite(session, actor))

        upgraded = await _request(session, actor, "offer:alone:up", reads_upgrades=True)
        assert ([c.id for c in upgraded.candidates], upgraded.exhausted) == ([rite.skill_id], False)
        await _pick(session, "offer:alone:up", None, declined=True)

        legacy_rite = _snap(await _seed_rite(session, actor))
        legacy = await _request(session, actor, "offer:alone:legacy")

        assert [c.id for c in legacy.candidates] == [legacy_rite.skill_id]
        assert fallbacks == []
        assert model.calls == 0

    @pytest.mark.parametrize("upgrades", [True, False], ids=["upgrade", "legacy"])
    async def test_the_rites_motif_is_not_offered_again_from_the_bank(
        self, session: AsyncSession, actor: str, model: StubClient, upgrades: bool
    ) -> None:
        await seed_bank_row(session, actor, DODGE_THEN_STRIKE, score=9.9)
        await seed_bank_row(session, actor, "sneak_observe", score=9.0)
        await _seed_rite(session, actor)

        await _request(session, actor, "offer:motif", reads_upgrades=upgrades)

        assert await _live_motifs(session, "offer:motif") == [DODGE_THEN_STRIKE, "sneak_observe"]
        assert model.calls == 1

    async def test_a_rite_inside_another_live_collection_is_not_stolen(
        self, session: AsyncSession, actor: str, model: StubClient
    ) -> None:
        rite = _snap(await _seed_rite(session, actor, offer_id="offer:busy:x"))
        await _seed_candidate(session, actor, "offer:busy:x", "sneak_observe", JobStatus.RUNNING)
        await _ask(session, actor, "offer:busy:x")
        await seed_bank_row(session, actor, "dodge_burst", score=8.0)

        await _ask(session, actor, "offer:busy:y")
        offer_service._stop_collection("offer:busy:x", actor)
        await offer_service.drain_offers()

        (ready,) = _delivered(actor)
        assert ready.offer_id == "offer:busy:y"
        assert _taught(ready.candidates) == []
        assert (await _reload(session, rite.id)).offer_id == "offer:busy:x"
        assert model.calls == 1

    @pytest.mark.parametrize("status", [JobStatus.REJECTED, JobStatus.FAILED, JobStatus.DECLINED, JobStatus.GRANTED])
    async def test_a_terminal_rite_is_never_adopted(
        self, session: AsyncSession, actor: str, model: StubClient, status: JobStatus
    ) -> None:
        rite = _snap(await _seed_rite(session, actor, status=status))
        marker = rite.offer_id

        await _request(session, actor, f"offer:terminal:{status.value}")

        assert (await _reload(session, rite.id)).offer_id == marker
        assert model.calls == 0

    async def test_another_actors_rite_and_a_persona_taught_row_are_never_adopted(
        self, session: AsyncSession, actor: str, actor_factory: Callable[[], str], model: StubClient
    ) -> None:
        other = actor_factory()
        theirs = _snap(await _seed_rite(session, other))
        persona_row = await _seed_rite(session, actor, teacher="persona:3:0")
        persona_row.offer_id = None
        await session.commit()
        persona = _snap(persona_row)

        ready = await _request(session, actor, "offer:foreign")

        assert ready.candidates == ()
        assert (await _reload(session, theirs.id)).offer_id == theirs.offer_id
        assert (await _reload(session, persona.id)).offer_id is None
        assert model.calls == 0

    async def test_an_earlier_bodys_rite_is_dropped_and_the_new_bodys_is_adopted(
        self, session: AsyncSession, actor: str, model: StubClient
    ) -> None:
        old = _snap(await _seed_rite(session, actor))
        await body_service.end_current_body(session, actor)
        await session.commit()

        ready = await _request(session, actor, "offer:old-body")
        assert ready.candidates == ()
        assert _is_marker((await _reload(session, old.id)).offer_id)

        new = _snap(await _seed_rite(session, actor))
        later = await _request(session, actor, "offer:new-body")

        assert [c.id for c in later.candidates] == [new.skill_id]
        assert _is_marker((await _reload(session, old.id)).offer_id)
        assert model.calls == 0

    async def test_a_client_id_with_the_bank_prefix_is_an_ordinary_offer(
        self, session: AsyncSession, actor: str, actor_factory: Callable[[], str], model: StubClient
    ) -> None:
        """O4: nothing matches on the prefix, so a lookalike id touches no other actor's banked row."""
        other = actor_factory()
        theirs = _snap(await _seed_rite(session, other))
        lookalike = f"{rite_bank_service.BANK_PREFIX}{'0' * 32}"
        await seed_bank_row(session, actor, "sneak_observe", score=9.0)

        ready = await _request(session, actor, lookalike)
        await _pick(session, rite_bank_service.bank_offer_id(), theirs.skill_id)

        assert len(ready.candidates) == 1
        assert _taught(ready.candidates) == []
        reloaded = await _reload(session, theirs.id)
        assert (reloaded.offer_id, reloaded.status) == (theirs.offer_id, JobStatus.OFFERED)
        assert model.calls == 1


async def _three_news(session: AsyncSession, actor: str, offer_id: str, motifs: tuple[str, str, str]) -> None:
    for motif, score in zip(motifs, (9.0, 7.0, 5.0), strict=True):
        await _seed_scored_candidate(session, actor, offer_id, motif, score)


class TestTheReAskTopUp:
    async def test_a_prefetched_offer_takes_the_rite_banked_after_it(
        self, session: AsyncSession, actor: str, model: StubClient
    ) -> None:
        """R2's headline: prefetch, bestow, then the real ask of the same offer id carries the rite."""
        await floor_with_bravest(session, settings.world_id)
        for motif, score in (("sneak_observe", 9.0), ("dodge_burst", 7.0), ("parry_then_strike", 5.0)):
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
        assert len(second.candidates) == 3
        assert await _superseded_motifs(session, "offer:prefetch") == ["parry_then_strike"]
        assert model.calls == calls
        [log] = logged_named(records, "offer_rite_carried")
        assert logged_text(log, "via") == "top_up"
        assert len(logged_list(log, "replaced")) == 1
        [requested] = logged_named(records, "offer_requested")
        assert logged_number(requested, "rite") == 1

    async def test_a_second_and_third_re_ask_add_nothing(
        self, session: AsyncSession, actor: str, model: StubClient
    ) -> None:
        await _three_news(session, actor, "offer:again", ("alpha", "beta", "gamma"))
        await _seed_rite(session, actor)
        await _request(session, actor, "offer:again", reads_upgrades=True)
        rows = len(await _offer_rows(session, "offer:again"))

        with _logs() as records:
            await _request(session, actor, "offer:again", reads_upgrades=True)
            await _request(session, actor, "offer:again", reads_upgrades=True)

        assert len(await _offer_rows(session, "offer:again")) == rows == 4
        assert logged_named(records, "offer_rite_carried") == []
        assert [vars(log)["rite"] for log in logged_named(records, "offer_requested")] == [None, None]
        assert model.calls == 0

    async def test_the_lowest_score_is_replaced(self, session: AsyncSession, actor: str) -> None:
        await _three_news(session, actor, "offer:rank:score", ("alpha", "beta", "gamma"))
        await _seed_rite(session, actor)

        ready = await _request(session, actor, "offer:rank:score", reads_upgrades=True)

        assert await _superseded_motifs(session, "offer:rank:score") == ["gamma"]
        assert len(ready.candidates) == 3

    async def test_a_score_tie_replaces_the_greater_motif_id(self, session: AsyncSession, actor: str) -> None:
        await _seed_scored_candidate(session, actor, "offer:rank:tie", "alpha", 9.0)
        await _seed_scored_candidate(session, actor, "offer:rank:tie", "beta", 5.0)
        await _seed_scored_candidate(session, actor, "offer:rank:tie", "gamma", 5.0)
        await _seed_rite(session, actor)

        await _request(session, actor, "offer:rank:tie", reads_upgrades=True)

        assert await _superseded_motifs(session, "offer:rank:tie") == ["gamma"]

    async def test_a_new_skill_card_is_replaced_before_an_upgrade_of_the_rites_motif(
        self, session: AsyncSession, actor: str
    ) -> None:
        upgrade = _snap(
            await _seed_upgrade_candidate(session, actor, "offer:rank:mixed", JobStatus.OFFERED, parents=("skill:x",))
        )
        await _seed_scored_candidate(session, actor, "offer:rank:mixed", "alpha", 9.0)
        await _seed_scored_candidate(session, actor, "offer:rank:mixed", "beta", 7.0)
        await _seed_rite(session, actor)

        await _request(session, actor, "offer:rank:mixed", reads_upgrades=True)

        assert await _superseded_motifs(session, "offer:rank:mixed") == ["beta"]
        assert (await _reload(session, upgrade.id)).status is JobStatus.OFFERED

    async def test_with_every_card_an_upgrade_the_last_in_rotation_is_replaced(
        self, session: AsyncSession, actor: str, grant_skill: GrantSkillFactory
    ) -> None:
        elder, younger = await seed_held_pair(grant_skill, session, actor, FUSE_PAIR_COUNT, proficiency=TRAINED)
        offer_id = "offer:rank:upgrades"
        cards = {
            parents: _snap(await _seed_upgrade_candidate(session, actor, offer_id, JobStatus.OFFERED, parents=parents))
            for parents in ((elder,), (younger,), (elder, younger))
        }
        passed = await _seed_upgrade_candidate(
            session, actor, "offer:rank:earlier", JobStatus.OFFERED, parents=(elder,)
        )
        passed.status = JobStatus.DECLINED
        passed.skill_id = "skill:passed"
        await session.commit()
        await _seed_rite(session, actor)

        await _request(session, actor, offer_id, reads_upgrades=True)

        statuses = {parents: (await _reload(session, row.id)).status for parents, row in cards.items()}
        assert statuses == {
            (elder,): JobStatus.DECLINED,
            (younger,): JobStatus.OFFERED,
            (elder, younger): JobStatus.OFFERED,
        }

    async def test_an_offer_short_of_three_takes_the_rite_with_no_replacement(
        self, session: AsyncSession, actor: str
    ) -> None:
        await _seed_scored_candidate(session, actor, "offer:short", "alpha", 9.0)
        await _seed_scored_candidate(session, actor, "offer:short", "beta", 7.0)
        await _seed_rite(session, actor)

        ready = await _request(session, actor, "offer:short", reads_upgrades=True)

        assert await _superseded_motifs(session, "offer:short") == []
        assert len(ready.candidates) == 3

    async def test_a_rejected_row_is_not_counted_and_never_replaced(self, session: AsyncSession, actor: str) -> None:
        await _seed_scored_candidate(session, actor, "offer:rejected:2", "alpha", 9.0)
        await _seed_scored_candidate(session, actor, "offer:rejected:2", "beta", 7.0)
        rejected = _snap(await _seed_candidate(session, actor, "offer:rejected:2", "zeta", JobStatus.REJECTED))
        await _seed_rite(session, actor)

        await _request(session, actor, "offer:rejected:2", reads_upgrades=True)

        assert await _superseded_motifs(session, "offer:rejected:2") == []
        assert (await _reload(session, rejected.id)).status is JobStatus.REJECTED

    async def test_three_deliverable_cards_and_a_rejected_row_lose_one_deliverable(
        self, session: AsyncSession, actor: str, actor_factory: Callable[[], str]
    ) -> None:
        await _three_news(session, actor, "offer:rejected:3", ("alpha", "beta", "gamma"))
        rejected = _snap(await _seed_candidate(session, actor, "offer:rejected:3", "zeta", JobStatus.REJECTED))
        await _seed_rite(session, actor)

        await _request(session, actor, "offer:rejected:3", reads_upgrades=True)

        assert await _superseded_motifs(session, "offer:rejected:3") == ["gamma"]
        assert (await _reload(session, rejected.id)).status is JobStatus.REJECTED

    async def test_a_new_skill_card_of_the_rites_motif_is_replaced_first(
        self, session: AsyncSession, actor: str
    ) -> None:
        await _three_news(session, actor, "offer:same", ("alpha", DODGE_THEN_STRIKE, "gamma"))
        await _seed_rite(session, actor)

        ready = await _request(session, actor, "offer:same", reads_upgrades=True)

        assert await _superseded_motifs(session, "offer:same") == [DODGE_THEN_STRIKE]
        assert sorted(c.id for c in _news(ready.candidates)) == ["skill:offer:same:alpha", "skill:offer:same:gamma"]
        assert len(_taught(ready.candidates)) == 1

    async def test_a_still_collecting_offer_restarts_its_watch_over_the_rite(
        self, session: AsyncSession, actor: str
    ) -> None:
        offer_id = "offer:collecting"
        for motif in ("alpha", "beta", "gamma"):
            await _seed_candidate(session, actor, offer_id, motif, JobStatus.RUNNING)
        await _ask(session, actor, offer_id)
        rite = _snap(await _seed_rite(session, actor, status=JobStatus.RUNNING))

        await _ask(session, actor, offer_id)

        flight = offer_service._FLIGHTS[offer_id]
        assert rite.id in flight.job_ids
        assert await _superseded_motifs(session, offer_id) == ["gamma"]
        victim = next(row.id for row in await _offer_rows(session, offer_id) if row.motif_id == "gamma")
        assert victim not in flight.job_ids
        for motif in ("alpha", "beta"):
            await _land_after(offer_id, motif, after_s=0)
        await _land_job(session, rite.id)
        await offer_service.drain_offers()
        (ready,) = _delivered(actor)
        assert len(_taught(ready.candidates)) == 1
        assert len(ready.candidates) == 3

    async def test_an_already_delivered_offer_is_re_collected_with_the_rite(
        self, session: AsyncSession, actor: str
    ) -> None:
        await _seed_scored_candidate(session, actor, "offer:delivered", "alpha", 9.0)
        first = await _request(session, actor, "offer:delivered", reads_upgrades=True)
        assert _taught(first.candidates) == []
        await _seed_rite(session, actor)

        second = await _request(session, actor, "offer:delivered", reads_upgrades=True)

        assert len(_taught(second.candidates)) == 1
        assert len(second.candidates) == 2

    async def test_a_closed_offer_is_not_topped_up_and_the_next_offer_carries_the_rite(
        self, session: AsyncSession, actor: str
    ) -> None:
        card = _snap(await _seed_scored_candidate(session, actor, "offer:closed", "alpha", 9.0))
        await _request(session, actor, "offer:closed", reads_upgrades=True)
        await _pick(session, "offer:closed", card.skill_id)
        rite = _snap(await _seed_rite(session, actor))
        marker = rite.offer_id

        await _ask(session, actor, "offer:closed")
        assert (await _reload(session, rite.id)).offer_id == marker

        later = await _request(session, actor, "offer:after-closed", reads_upgrades=True)
        assert [c.id for c in later.candidates] == [rite.skill_id]

    async def test_another_actors_rows_under_the_id_get_no_top_up(
        self, session: AsyncSession, actor: str, actor_factory: Callable[[], str]
    ) -> None:
        owner = actor_factory()
        theirs = _snap(await _seed_scored_candidate(session, owner, "offer:reused", "alpha", 9.0))
        rite = _snap(await _seed_rite(session, actor))

        await _ask(session, actor, "offer:reused")
        await offer_service.drain_offers()

        assert (await _reload(session, rite.id)).offer_id == rite.offer_id
        assert (await _reload(session, theirs.id)).status is JobStatus.OFFERED
        assert len(await _offer_rows(session, "offer:reused")) == 1

    async def test_a_pick_that_closes_the_offer_before_the_lock_leaves_the_top_up_a_no_op(
        self,
        session: AsyncSession,
        session_maker: async_sessionmaker[AsyncSession],
        actor: str,
        monkeypatch: pytest.MonkeyPatch,
    ) -> None:
        card = _snap(await _seed_scored_candidate(session, actor, "offer:race", "alpha", 9.0))
        await _request(session, actor, "offer:race", reads_upgrades=True)
        rite = _snap(await _seed_rite(session, actor))
        real_lock = offer_service._lock_offer
        raced: list[bool] = []

        async def resolve_first(own: AsyncSession, offer_id: str) -> None:
            if not raced:
                raced.append(True)
                async with session_maker() as other:
                    await _pick(other, offer_id, card.skill_id)
            await real_lock(own, offer_id)

        monkeypatch.setattr(offer_service, "_lock_offer", resolve_first)

        await _ask(session, actor, "offer:race")
        await offer_service.drain_offers()

        assert raced == [True]
        assert (await _reload(session, rite.id)).offer_id == rite.offer_id
        assert (await _reload(session, card.id)).status is JobStatus.GRANTED


class TestTheLifecycle:
    async def test_a_stale_pick_cannot_consume_a_rite_rehomed_by_a_later_offer(
        self,
        session: AsyncSession,
        session_maker: async_sessionmaker[AsyncSession],
        actor: str,
        monkeypatch: pytest.MonkeyPatch,
    ) -> None:
        rite = _snap(await _seed_rite(session, actor, offer_id="offer:stale"))
        first = await _request(session, actor, "offer:stale", reads_upgrades=True)
        taught = _taught(first.candidates)
        assert len(taught) == 1

        entered = asyncio.Event()
        proceed = asyncio.Event()
        real_grant = invention_service.grant_offer_candidate

        async def pause_before_grant(own: AsyncSession, job: InventionJob) -> bool:
            entered.set()
            await proceed.wait()
            return await real_grant(own, job)

        monkeypatch.setattr(invention_service, "grant_offer_candidate", pause_before_grant)

        async def stale_pick() -> None:
            async with session_maker() as own:
                await _pick(own, "offer:stale", taught[0].id)

        pick = asyncio.create_task(stale_pick())
        await entered.wait()

        later = await _request(session, actor, "offer:later", reads_upgrades=True)
        assert len(_taught(later.candidates)) == 1
        assert (await _reload(session, rite.id)).offer_id == "offer:later"

        proceed.set()
        await pick

        assert await _granted(session, actor) == []
        assert (await _reload(session, rite.id)).status is JobStatus.OFFERED
        await _pick(session, "offer:later", _taught(later.candidates)[0].id)
        assert len(await _granted(session, actor)) == 1

    @pytest.mark.usefixtures("impatient")
    async def test_a_rite_still_running_at_the_deadline_is_released_not_retired(
        self, session: AsyncSession, actor: str
    ) -> None:
        await _seed_scored_candidate(session, actor, "offer:late", "alpha", 9.0)
        rite = _snap(await _seed_rite(session, actor, status=JobStatus.RUNNING, offer_id="offer:late"))

        ready = await _request(session, actor, "offer:late", reads_upgrades=True)

        assert _taught(ready.candidates) == []
        assert len(ready.candidates) == 1
        released = await _reload(session, rite.id)
        assert released.status is JobStatus.RUNNING
        assert _is_marker(released.offer_id)
        await _land_job(session, rite.id)
        later = await _request(session, actor, "offer:after-late", reads_upgrades=True)
        assert len(_taught(later.candidates)) == 1

    @pytest.mark.usefixtures("impatient")
    async def test_a_rite_alone_unfinished_at_the_deadline_is_released_and_rides_the_next_offer(
        self, session: AsyncSession, actor: str
    ) -> None:
        rite = _snap(await _seed_rite(session, actor, status=JobStatus.RUNNING, offer_id="offer:alone-late"))

        with _logs() as records:
            ready = await _request(session, actor, "offer:alone-late", reads_upgrades=True)

        assert (ready.candidates, ready.exhausted) == ((), True)
        [collected] = logged_named(records, "offer_collected")
        assert logged_number(collected, "rites_released") == 1
        assert logged_number(collected, "retired") == 0
        [released_log] = logged_named(records, "offer_rite_released")
        assert logged_text(released_log, "actor") == actor
        released = await _reload(session, rite.id)
        assert (released.status, _is_marker(released.offer_id)) == (JobStatus.RUNNING, True)
        await _land_job(session, rite.id)
        later = await _request(session, actor, "offer:after-alone", reads_upgrades=True)
        assert len(_taught(later.candidates)) == 1

    async def test_a_delivered_but_unanswered_rite_follows_the_next_offer(
        self, session: AsyncSession, actor: str
    ) -> None:
        await _seed_scored_candidate(session, actor, "offer:unanswered", "alpha", 9.0)
        rite = _snap(await _seed_rite(session, actor, offer_id="offer:unanswered"))
        first = await _request(session, actor, "offer:unanswered", reads_upgrades=True)
        assert len(_taught(first.candidates)) == 1

        later = await _request(session, actor, "offer:rehomed", reads_upgrades=True)
        assert [c.id for c in later.candidates] == [rite.skill_id]
        with _logs() as records:
            await _pick(session, "offer:unanswered", rite.skill_id)
        assert len(logged_named(records, "offer_choice_unknown_skill")) == 1

        await _pick(session, "offer:rehomed", rite.skill_id)
        assert (await _reload(session, rite.id)).status is JobStatus.GRANTED

    @pytest.mark.parametrize("declined", [False, True], ids=["passed-on", "declined"])
    async def test_a_delivered_rite_passed_on_or_declined_is_consumed(
        self, session: AsyncSession, actor: str, declined: bool
    ) -> None:
        card = _snap(await _seed_scored_candidate(session, actor, "offer:consumed", "alpha", 9.0))
        rite = _snap(await _seed_rite(session, actor, offer_id="offer:consumed"))
        await _request(session, actor, "offer:consumed", reads_upgrades=True)

        await _pick(session, "offer:consumed", None if declined else card.skill_id, declined=declined)

        assert (await _reload(session, rite.id)).status is JobStatus.DECLINED
        later = await _request(session, actor, "offer:after-consumed", reads_upgrades=True)
        assert _taught(later.candidates) == []

    @pytest.mark.parametrize("teacher", [BRAVEST_EVENT_ID, "chorus:mira-ashcroft"])
    async def test_a_picked_rite_is_granted_with_its_teacher_and_no_model_call(
        self, session: AsyncSession, actor: str, model: StubClient, teacher: str
    ) -> None:
        rite = _snap(await _seed_rite(session, actor, teacher=teacher))
        await _request(session, actor, "offer:picked", reads_upgrades=True)

        await _pick(session, "offer:picked", rite.skill_id)

        assert (await _reload(session, rite.id)).status is JobStatus.GRANTED
        [granted] = await _granted(session, actor)
        assert granted.skill_json["provenance"]["taught_by"] == teacher
        assert await skill_service.held_skill_count(session, actor) == 1
        assert model.calls == 0

    async def test_an_upgrade_ask_over_a_running_legacy_collection_keeps_the_rite_once(
        self, session: AsyncSession, actor: str, model: StubClient
    ) -> None:
        offer_id = "offer:r7"
        for motif in ("alpha", "beta"):
            await _seed_candidate(session, actor, offer_id, motif, JobStatus.RUNNING)
        rite = _snap(await _seed_rite(session, actor, status=JobStatus.RUNNING, offer_id=offer_id))
        await seed_bank_two(session, actor)
        await _ask(session, actor, offer_id, upgrades=False)

        await _ask(session, actor, offer_id)

        live = [
            row
            for row in await _offer_rows(session, offer_id)
            if not (row.status is JobStatus.DECLINED and row.error == SUPERSEDED_ERROR)
        ]
        assert [row.id for row in live if rite_bank_service.is_rite(row)] == [rite.id]
        assert len(live) <= 3
        await _land_job(session, rite.id)
        await offer_service.drain_offers()
        (ready,) = _delivered(actor)
        assert len(_taught(ready.candidates)) == 1


async def _prefetched_with_rite_in_flight(
    session: AsyncSession, actor: str, offer_id: str, park: Callable[[], Awaitable[None]] | None = None
) -> tuple[link_service.OfferReady, _Snap]:
    """Frame 1 delivered without the rite; then the rite banked RUNNING and topped in by the real ask, in flight."""
    await _ask(session, actor, offer_id, prefetch=True)
    await offer_service.drain_offers()
    (first,) = _delivered(actor)
    if park is not None:
        await park()
    rite = _snap(await _seed_rite(session, actor, status=JobStatus.RUNNING))
    await _ask(session, actor, offer_id)
    assert rite.id in offer_service._FLIGHTS[offer_id].job_ids
    assert (await _reload(session, rite.id)).offer_id == offer_id
    return first, rite


class TestAnUndeliveredRiteIsNeverConsumed:
    async def test_a_pick_from_the_first_frame_releases_the_running_rite(
        self, session: AsyncSession, actor: str, model: StubClient
    ) -> None:
        await seed_bank_two(session, actor)
        first, rite = await _prefetched_with_rite_in_flight(session, actor, "offer:headline")

        with _logs() as records:
            await _pick(session, "offer:headline", first.candidates[0].id)

        released = await _reload(session, rite.id)
        assert (released.status, _is_marker(released.offer_id)) == (JobStatus.RUNNING, True)
        assert len(logged_named(records, "offer_rite_held_back")) == 1
        assert logged_named(records, "offer_rite_released") == []
        assert await skill_service.held_skill_count(session, actor) == 1
        offer_service._stop_collection("offer:headline", actor)

        await _land_job(session, rite.id)
        later = await _request(session, actor, "offer:after-headline", reads_upgrades=True)
        [carried] = _taught(later.candidates)
        await _pick(session, "offer:after-headline", carried.id)
        assert await skill_service.held_skill_count(session, actor) == 2
        assert len(await _taught_jobs(session, actor)) == 1

    @pytest.mark.parametrize("in_flight", [True, False], ids=["in-flight", "delivered"])
    async def test_a_decline_spares_an_offered_rite_only_while_it_is_in_flight(
        self, session: AsyncSession, actor: str, model: StubClient, monkeypatch: pytest.MonkeyPatch, in_flight: bool
    ) -> None:
        """Landed ``offered`` but its restarted collection not yet marked ready: still undelivered."""
        await seed_bank_two(session, actor)

        async def park() -> None:
            monkeypatch.setattr(offer_service, "_collect", _parked)

        _first, rite = await _prefetched_with_rite_in_flight(session, actor, "offer:decline", park)
        await _land_job(session, rite.id)
        if not in_flight:
            offer_service._FLIGHTS.pop("offer:decline")

        await _pick(session, "offer:decline", None, declined=True)

        row = await _reload(session, rite.id)
        if in_flight:
            assert (row.status, _is_marker(row.offer_id)) == (JobStatus.OFFERED, True)
        else:
            assert row.status is JobStatus.DECLINED
        offer_service._stop_collection("offer:decline", actor)

    async def test_a_refused_pick_leaves_the_rite_and_its_collection_as_they_were(
        self, session: AsyncSession, actor: str, model: StubClient, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        for motif, score in (("sneak_observe", 9.0), ("dodge_burst", 7.0), ("parry_then_strike", 5.0)):
            await seed_bank_row(session, actor, motif, score=score)

        async def park() -> None:
            monkeypatch.setattr(offer_service, "_collect", _parked)

        first, rite = await _prefetched_with_rite_in_flight(session, actor, "offer:refused", park)
        victim = next(
            row for row in await _offer_rows(session, "offer:refused") if row.motif_id == "parry_then_strike"
        )
        assert victim.error == SUPERSEDED_ERROR
        assert victim.skill_id in {c.id for c in first.candidates}

        with _logs() as records:
            await _pick(session, "offer:refused", victim.skill_id)

        assert len(logged_named(records, "offer_choice_unknown_skill")) == 1
        assert logged_named(records, "offer_rite_released") == []
        kept = await _reload(session, rite.id)
        assert (kept.offer_id, kept.status) == ("offer:refused", JobStatus.RUNNING)
        assert rite.id in offer_service._FLIGHTS["offer:refused"].job_ids

        offer_service._stop_collection("offer:refused", actor)
        monkeypatch.setattr(offer_service, "_collect", _REAL_COLLECT)
        await _land_job(session, rite.id)
        second = await _request(session, actor, "offer:refused", reads_upgrades=True)
        assert len(_taught(second.candidates)) == 1

    @pytest.mark.usefixtures("parked_invention_jobs")
    async def test_an_evolve_pick_leaves_an_undelivered_rite_unretired(
        self,
        session: AsyncSession,
        actor: str,
        grant_skill: GrantSkillFactory,
        model: StubClient,
        monkeypatch: pytest.MonkeyPatch,
    ) -> None:
        await grant_skill(actor, id="skill:parent", proficiency=TRAINED)
        await _seed_scored_candidate(session, actor, "offer:evolve", "alpha", 9.0)
        first = await _request(session, actor, "offer:evolve")
        assert first.evolve == ("skill:parent",)

        monkeypatch.setattr(offer_service, "_collect", _parked)
        rite = _snap(await _seed_rite(session, actor, status=JobStatus.RUNNING))
        await _ask(session, actor, "offer:evolve", upgrades=False)
        assert rite.id in offer_service._FLIGHTS["offer:evolve"].job_ids

        await offer_service.resolve_offer_choice(
            session,
            offer_id="offer:evolve",
            skill_id=None,
            declined=False,
            entry=offer_service.EntryPick(hosted_actors=frozenset({actor}), evolve_id="skill:parent"),
        )

        assert [row.status for row in await _offer_rows(session, "offer:evolve")] == [JobStatus.DECLINED]
        released = await _reload(session, rite.id)
        assert (released.status, _is_marker(released.offer_id)) == (JobStatus.RUNNING, True)
        offer_service._stop_collection("offer:evolve", actor)


_REAL_COLLECT = offer_service._collect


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
        assert await _granted(session, actor) == []
        assert model.calls == 1


class TestFailureEdges:
    @pytest.mark.usefixtures("impatient")
    async def test_a_failed_deadline_release_quarantines_the_answer(
        self, session: AsyncSession, actor: str, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        await _seed_scored_candidate(session, actor, "offer:release-fails", "alpha", 9.0)
        rite = _snap(await _seed_rite(session, actor, status=JobStatus.RUNNING, offer_id="offer:release-fails"))

        async def explode(*_args: object, **_kwargs: object) -> int:
            message = "the release could not be written"
            raise RuntimeError(message)

        monkeypatch.setattr(rite_bank_service, "release", explode)
        with capture_logs(SERVICES_LOGGER, logging.ERROR) as records:
            await _ask(session, actor, "offer:release-fails", upgrades=True)
            await offer_service.drain_offers()

        assert _delivered(actor) == []
        assert len(logged_named(records, "offer_rite_release_failed")) == 1
        failed = await _reload(session, rite.id)
        assert failed.offer_id == "offer:release-fails"
        assert failed.crossing_json[rite_bank_service.RITE_RELEASE_PENDING] == "offer:release-fails"

    async def test_a_rite_gone_between_the_probe_and_the_lock_tops_up_nothing(
        self, session: AsyncSession, actor: str, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        await _seed_scored_candidate(session, actor, "offer:probe", "alpha", 9.0)

        async def stale_probe(*_args: object, **_kwargs: object) -> bool:
            return True

        monkeypatch.setattr(rite_bank_service, "has_adoptable", stale_probe)
        with _logs() as records:
            ready = await _request(session, actor, "offer:probe", reads_upgrades=True)

        assert len(ready.candidates) == 1
        assert logged_named(records, "offer_rite_carried") == []
        assert not session.in_transaction()

    async def test_a_failing_top_up_ends_the_locks_transaction(
        self, session: AsyncSession, actor: str, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        await _seed_scored_candidate(session, actor, "offer:top-up-fails", "alpha", 9.0)
        await _seed_rite(session, actor)

        async def explode(*_args: object, **_kwargs: object) -> None:
            message = "the top-up fell over"
            raise RuntimeError(message)

        monkeypatch.setattr(rite_bank_service, "top_up", explode)
        with pytest.raises(RuntimeError, match="the top-up fell over"):
            await _ask(session, actor, "offer:top-up-fails")

        assert not session.in_transaction()
