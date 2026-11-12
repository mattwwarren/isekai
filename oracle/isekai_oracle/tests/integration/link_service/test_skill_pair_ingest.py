"""Skill pairs are counted at ingest, from the credited events only (RFC 0015 A5, proposal D-FUSE).

Integration rather than unit because every step is a write:
``tests/unit/conftest`` refuses a database session. The pure derivation is pinned in
``tests/unit/domain/test_skill_pairs.py``; what is pinned here is the persistence around
it: the replay ledger, the table's key, the order of the step, and its failure modes.
"""

from __future__ import annotations

import logging
from collections.abc import Callable
from datetime import timedelta

import pytest
import sqlalchemy as sa
from sqlalchemy.ext.asyncio import AsyncEngine, AsyncSession

from isekai_oracle.contract.common import DamageType, Verb
from isekai_oracle.contract.event import Event
from isekai_oracle.domain.skill_progress import FUSE_PAIR_COUNT
from isekai_oracle.invention import service as invention_service
from isekai_oracle.models.skill import GrantedSkill
from isekai_oracle.services import link_service, skill_pair_service, skill_service
from isekai_oracle.tests.helpers.effects import make_chain, make_simple
from isekai_oracle.tests.helpers.events import make_ctx, make_turn_event
from isekai_oracle.tests.helpers.logs import capture_logs, logged_named
from isekai_oracle.tests.integration.link_service.conftest import CROWD, _no_enqueue
from isekai_oracle.tests.integration.support.runs import death
from isekai_oracle.tests.integration.support.skills import (
    PAIR_EPOCH,
    GrantSkillFactory,
    pair_counts,
    seed_pair_count,
)
from isekai_oracle.tests.integration.support.statements import _capture_statements


@pytest.fixture(autouse=True)
def _no_invention(monkeypatch: pytest.MonkeyPatch) -> None:
    monkeypatch.setattr(invention_service, "enqueue", _no_enqueue)


async def _grant_two(actor: str, grant_skill: GrantSkillFactory, **younger: object) -> tuple[str, str]:
    """Two held skills with distinct motifs (a shared motif is never paired), the elder granted first.

    Ids carry the actor's suffix: a skill id is a primary key across the whole table.
    """
    suffix = actor.removeprefix("player:")
    elder_id, younger_id = f"skill:elder:{suffix}", f"skill:younger:{suffix}"
    await grant_skill(actor, id=elder_id, motif_id=CROWD)
    await grant_skill(actor, id=younger_id, motif_id="motif:younger", **younger)
    return elder_id, younger_id


def _cofires(actor: str, count: int, pair: tuple[str, str]) -> list[Event]:
    return [make_turn_event(turn, actor=actor, skills_fired=list(pair)) for turn in range(count)]


@pytest.mark.usefixtures("crowd_engine")
class TestCounting:
    async def test_five_recorded_cofires_put_the_pair_in_fusable_pairs_and_four_do_not(
        self, session: AsyncSession, actor: str, grant_skill: GrantSkillFactory
    ) -> None:
        pair = await _grant_two(actor, grant_skill)
        events = _cofires(actor, FUSE_PAIR_COUNT, pair)

        await link_service.ingest_events(session, events[:-1])
        short = await skill_pair_service.fusable_pairs(session, actor)
        await link_service.ingest_events(session, events[-1:])
        reached = await skill_pair_service.fusable_pairs(session, actor)

        assert short == []
        assert reached == [pair]
        assert await pair_counts(session, actor) == {pair: FUSE_PAIR_COUNT}

    async def test_replaying_the_same_event_ids_does_not_double_count(
        self, session: AsyncSession, actor: str, grant_skill: GrantSkillFactory
    ) -> None:
        pair = await _grant_two(actor, grant_skill)
        events = _cofires(actor, 3, pair)

        await link_service.ingest_events(session, events)
        await link_service.ingest_events(session, events)
        await link_service.ingest_events(session, [*events, *events])

        assert await pair_counts(session, actor) == {pair: 3}

    async def test_reordered_replay_counts_the_same(
        self, session: AsyncSession, actor_factory: Callable[[], str], grant_skill: GrantSkillFactory
    ) -> None:
        in_order, reordered = actor_factory(), actor_factory()
        pair_in_order = await _grant_two(in_order, grant_skill)
        pair_reordered = await _grant_two(reordered, grant_skill)
        first = _cofires(in_order, 6, pair_in_order)
        second = _cofires(reordered, 6, pair_reordered)

        await link_service.ingest_events(session, first[:3])
        await link_service.ingest_events(session, first[3:])
        await link_service.ingest_events(session, second[3:])
        await link_service.ingest_events(session, second[:3])

        assert await pair_counts(session, in_order) == {pair_in_order: 6}
        assert await pair_counts(session, reordered) == {pair_reordered: 6}

    async def test_unordered_pair_is_one_row_whichever_skill_is_listed_first(
        self, session: AsyncSession, actor: str, grant_skill: GrantSkillFactory
    ) -> None:
        elder, younger = await _grant_two(actor, grant_skill)
        events = [
            make_turn_event(0, actor=actor, skills_fired=[elder, younger]),
            make_turn_event(1, actor=actor, skills_fired=[younger, elder]),
        ]

        await link_service.ingest_events(session, events)

        assert await pair_counts(session, actor) == {(elder, younger): 2}

    @pytest.mark.parametrize(
        ("minutes", "expected"),
        [((0, 5), ("z", "a")), ((5, 0), ("a", "z")), ((3, 3), ("a", "z"))],
        ids=["z-granted-first", "a-granted-first", "tie-breaks-by-id"],
    )
    async def test_elder_is_earlier_granted_at_and_ties_break_by_skill_id(
        self,
        session: AsyncSession,
        actor: str,
        grant_skill: GrantSkillFactory,
        minutes: tuple[int, int],
        expected: tuple[str, str],
    ) -> None:
        """The stored key is the pair in elder-first order, whichever id sorts first."""
        suffix = actor.removeprefix("player:")
        z_id, a_id = f"skill:z:{suffix}", f"skill:a:{suffix}"
        await grant_skill(actor, id=z_id, motif_id=CROWD, granted_at=PAIR_EPOCH + timedelta(minutes=minutes[0]))
        await grant_skill(actor, id=a_id, motif_id="motif:a", granted_at=PAIR_EPOCH + timedelta(minutes=minutes[1]))
        ids = {"z": z_id, "a": a_id}

        await link_service.ingest_events(session, [make_turn_event(0, actor=actor, skills_fired=[z_id, a_id])])

        assert await pair_counts(session, actor) == {(ids[expected[0]], ids[expected[1]]): 1}

    async def test_infused_type_ingest_counts_via_ctx_infused_type(
        self, session: AsyncSession, actor: str, grant_skill: GrantSkillFactory
    ) -> None:
        elder, younger = await _grant_two(actor, grant_skill, effects=[make_simple(damage_type="heat")])
        events = [
            make_turn_event(turn, actor=actor, skills_fired=[elder], ctx=make_ctx(infused_type=DamageType.HEAT))
            for turn in range(2)
        ]

        await link_service.ingest_events(session, events)

        assert await pair_counts(session, actor) == {(elder, younger): 2}

    async def test_chain_link_counts_from_the_persisted_actor_event_window(
        self, session: AsyncSession, actor: str, grant_skill: GrantSkillFactory
    ) -> None:
        """The ``from`` event arrived in an earlier batch; only the persisted window still holds it."""
        suffix = actor.removeprefix("player:")
        chain_id, follower_id = f"skill:chain:{suffix}", f"skill:follow:{suffix}"
        await grant_skill(
            actor, id=chain_id, motif_id=CROWD, effects=[make_chain(**{"from": "dodge", "to": "strike"})]
        )
        await grant_skill(actor, id=follower_id, motif_id="motif:follow")
        opening = make_turn_event(1, actor=actor, verb=Verb.DODGE, skills_fired=[chain_id])
        closing = make_turn_event(2, actor=actor, verb=Verb.STRIKE, skills_fired=[follower_id])

        await link_service.ingest_events(session, [opening])
        assert await pair_counts(session, actor) == {}
        await link_service.ingest_events(session, [closing])

        assert await pair_counts(session, actor) == {(chain_id, follower_id): 1}

    async def test_unknown_foreign_and_non_player_actor_ids_are_not_counted(
        self, session: AsyncSession, actor_factory: Callable[[], str], grant_skill: GrantSkillFactory
    ) -> None:
        mine, theirs, hostile = actor_factory(), actor_factory(), "enemy:grunt:1"
        elder, _ = await _grant_two(mine, grant_skill)
        foreign, _ = await _grant_two(theirs, grant_skill)
        hostile_pair = await _grant_two(hostile, grant_skill)
        events = [
            make_turn_event(0, actor=mine, skills_fired=[elder, "skill:never-granted"]),
            make_turn_event(1, actor=mine, skills_fired=[elder, foreign]),
            *_cofires(hostile, 2, hostile_pair),
        ]

        await link_service.ingest_events(session, events)

        assert await pair_counts(session, mine) == {}
        assert await pair_counts(session, theirs) == {}
        assert await pair_counts(session, hostile) == {}


@pytest.mark.usefixtures("crowd_engine")
class TestStepOrderAndCost:
    async def test_pair_step_runs_after_credit_fires_and_a_skills_fired_free_batch_does_no_query(
        self, session: AsyncSession, engine: AsyncEngine, actor: str, grant_skill: GrantSkillFactory
    ) -> None:
        pair = await _grant_two(actor, grant_skill)

        with _capture_statements(engine) as fired:
            await link_service.ingest_events(session, _cofires(actor, 1, pair))
        with _capture_statements(engine) as idle:
            await link_service.ingest_events(session, [make_turn_event(5, actor=actor)])

        credited = next(i for i, text in enumerate(fired.statements) if text.startswith("UPDATE skills"))
        counted = next(i for i, text in enumerate(fired.statements) if "INSERT INTO skill_pair_count" in text)
        assert credited < counted
        assert idle.matching("skill_pair_count") == []

    async def test_killing_a_skill_deletes_its_pair_rows(
        self, session: AsyncSession, actor: str, grant_skill: GrantSkillFactory
    ) -> None:
        elder, younger = await _grant_two(actor, grant_skill)
        await seed_pair_count(session, actor, elder, younger, FUSE_PAIR_COUNT)

        await skill_service.apply_player_death(session, death(actor, kept_skills=[]), replay_key=f"replay:{actor}:1")

        assert await pair_counts(session, actor) == {}

    async def test_delete_pairs_locks_in_key_order_then_deletes(
        self, session: AsyncSession, engine: AsyncEngine, actor: str, grant_skill: GrantSkillFactory
    ) -> None:
        elder, younger = await _grant_two(actor, grant_skill)
        await seed_pair_count(session, actor, elder, younger, FUSE_PAIR_COUNT)

        with _capture_statements(engine) as log:
            await skill_pair_service.delete_pairs_for(session, [younger])
            await session.commit()

        locks = [
            i for i, text in enumerate(log.statements) if "FROM skill_pair_count" in text and "FOR UPDATE" in text
        ]
        deletes = [i for i, text in enumerate(log.statements) if text.startswith("DELETE FROM skill_pair_count")]
        assert len(locks) == len(deletes) == 1
        assert locks[0] < deletes[0]
        assert (
            "ORDER BY skill_pair_count.actor, skill_pair_count.elder_id, skill_pair_count.younger_id"
            in (log.statements[locks[0]])
        )
        assert await pair_counts(session, actor) == {}


@pytest.mark.usefixtures("crowd_engine")
class TestABrokenCounterNeverCostsTheBatch:
    """The counter is derived data on a batch that also carries credit and grants, so it is best-effort."""

    async def _assert_batch_survived(
        self,
        session: AsyncSession,
        actor: str,
        owed: list[link_service.OwedGrant],
        records: list[logging.LogRecord],
        pair: tuple[str, str],
    ) -> None:
        assert sorted(grant.skill.id for grant in owed) == sorted(pair)
        assert actor in link_service._STATE.delivery
        assert await pair_counts(session, actor) == {}
        (failed,) = logged_named(records, "skill_pair_record_failed")
        assert vars(failed)["actors"] == [actor]
        assert vars(failed)["events"] == 2

    async def test_a_failing_pair_step_is_logged_and_skipped_and_the_batch_still_grants(
        self,
        session: AsyncSession,
        actor: str,
        grant_skill: GrantSkillFactory,
        monkeypatch: pytest.MonkeyPatch,
    ) -> None:
        pair = await _grant_two(actor, grant_skill)
        loaded = await session.get(GrantedSkill, pair[0])
        assert loaded is not None

        async def boom(*_args: object, **_kwargs: object) -> dict[tuple[object, ...], object]:
            msg = "lock failed"
            raise RuntimeError(msg)

        monkeypatch.setattr(skill_pair_service, "lock_or_create_rows", boom)

        with capture_logs(skill_pair_service.LOGGER, logging.ERROR) as records:
            owed = await link_service.ingest_events(session, _cofires(actor, 2, pair))

        await self._assert_batch_survived(session, actor, owed, records, pair)
        await session.refresh(loaded)
        assert loaded.use_count > 0.0
        # A failure inside the savepoint is unwound by the savepoint alone: no full rollback ran, so
        # the link session's connection-lived instances were not expired.
        assert not sa.inspect(loaded).expired_attributes

    async def test_a_failing_pair_commit_is_logged_rolled_back_and_the_batch_still_grants(
        self,
        session: AsyncSession,
        actor: str,
        grant_skill: GrantSkillFactory,
        monkeypatch: pytest.MonkeyPatch,
    ) -> None:
        pair = await _grant_two(actor, grant_skill)

        async def boom(_session: AsyncSession) -> None:
            msg = "commit failed"
            raise RuntimeError(msg)

        monkeypatch.setattr(skill_pair_service, "_commit_pairs", boom)

        with capture_logs(skill_pair_service.LOGGER, logging.ERROR) as records:
            owed = await link_service.ingest_events(session, _cofires(actor, 2, pair))

        # The rollback discarded the released savepoint's writes, which is the only path that rolls back.
        await self._assert_batch_survived(session, actor, owed, records, pair)
