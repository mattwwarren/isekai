"""A death and the placed layer (RFC 0017 A3; D-DEATH; operator resolutions R2 and R3).

Acceptance bullet 3 and R3: every player death takes the same proficiency
amount off all six placed attributes that it takes off a vital pool
(``vitals_decay_amount(decay_debt(floor))``), converted through the neutral
scale's slope, rounded half away from zero, clamped to the points held and
never refunded. R2: a death zeroes ``life_spent`` and ``life_ordinal`` on every
row, so unspent points die with the life while placed points carry over,
decayed. The decay runs under the death's replay claim.
"""

from __future__ import annotations

import asyncio
import contextlib
import logging
from collections.abc import Callable

import pytest
from sqlalchemy.ext.asyncio import AsyncSession, async_sessionmaker

from isekai_oracle.contract.common import ATTRIBUTES, Verb
from isekai_oracle.contract.link_death import KEPT_SKILLS_FIELD
from isekai_oracle.contract.link_placed import PLACED_CEILING, PlacementPayload
from isekai_oracle.core.config import settings
from isekai_oracle.domain.placed import POINTS_PER_LEVEL_UP, PlacementRefusal, decay_placed
from isekai_oracle.domain.skill_progress import decay_debt
from isekai_oracle.domain.vitals import attribute_on_neutral_scale, vitals_decay_amount
from isekai_oracle.models.placed_attribute import PlacedAttribute
from isekai_oracle.models.vital_credit import VitalKind
from isekai_oracle.services import body_service, credit_service, placed_service, skill_service
from isekai_oracle.services.placed_service import PlacementStatus
from isekai_oracle.tests.helpers.logs import capture_logs, logged_extra_fields, logged_mapping, logged_named
from isekai_oracle.tests.integration.support.bodies import body_rows
from isekai_oracle.tests.integration.support.credit import _seed_verb, _seed_vitals, _vital
from isekai_oracle.tests.integration.support.link_frames import ack_then_refresh, golden_frame
from isekai_oracle.tests.integration.support.link_socket import LinkSocket
from isekai_oracle.tests.integration.support.placed import (
    LayerSeed,
    decay_audit_rows,
    placed_rows,
    points_of,
    seed_layer,
)
from isekai_oracle.tests.integration.support.runs import FLOOR, death
from isekai_oracle.tests.integration.support.statements import ForUpdateCounter

WORLD = settings.world_id
BARRIER_TIMEOUT_SECONDS = 10.0
KEPT = ["skill:not-held"]
"""A kept-skills death: the frame names a skill, so the body does not end (``body_kept_skill_not_held``)."""

AUDIT_FIELDS = {
    "actor_ref",
    "attribute",
    "body_ordinal",
    "before",
    "after",
    "amount_taken",
    "proficiency_decay",
    "replay_key",
    "timestamp",
    "reason",
}

ActorFactory = Callable[[], str]


async def _die(
    session: AsyncSession, actor: str, floor: int = FLOOR, *, key: str = "death-1", kept: bool = True
) -> None:
    payload = death(actor, floor, KEPT if kept else None)
    await skill_service.apply_player_death(session, payload, replay_key=key)


async def _place(
    session: AsyncSession, actor: str, attribute: str, points: int, seq: int
) -> placed_service.PlacementOutcome:
    """A placement at level-up ordinal 1, the first of a life."""
    payload = PlacementPayload.model_validate(
        {"actor": actor, "attribute": attribute, "points": points, "level_up_ordinal": 1}
    )
    return await placed_service.apply_placement(session, WORLD, payload, seq=seq)


class TestSameRateAsUseDerived:
    @pytest.mark.parametrize("pair", [(VitalKind.VITALITY, "con"), (VitalKind.LUCK, "lck")], ids=["con", "lck"])
    async def test_a_placed_point_drops_as_far_as_the_use_derived_attribute(
        self,
        session: AsyncSession,
        session_maker: async_sessionmaker[AsyncSession],
        actor_factory: ActorFactory,
        pair: tuple[VitalKind, str],
    ) -> None:
        kind, attribute = pair
        actor = actor_factory()
        await _seed_vitals(session, actor, 40.0, kinds=[kind])
        await seed_layer(session, actor, LayerSeed(points={attribute: PLACED_CEILING}))
        amount = vitals_decay_amount(decay_debt(FLOOR))

        await _die(session, actor)

        row = await _vital(session, actor, kind)
        assert row is not None
        use_drop = attribute_on_neutral_scale(40.0) - attribute_on_neutral_scale(row.proficiency)
        placed_drop = PLACED_CEILING - points_of(await placed_rows(session_maker, actor))[attribute]
        assert placed_drop == decay_placed(PLACED_CEILING, amount)
        assert abs(placed_drop - use_drop) <= 0.5


class TestAllSixDecay:
    @pytest.mark.parametrize(("floor", "taken"), [(0, 3), (5, 10), (8, 15)])
    async def test_every_placed_attribute_decays_by_the_pinned_amount(
        self,
        session: AsyncSession,
        session_maker: async_sessionmaker[AsyncSession],
        actor_factory: ActorFactory,
        floor: int,
        taken: int,
    ) -> None:
        actor = actor_factory()
        for verb in (Verb.STRIKE, Verb.DODGE, Verb.PERSUADE, Verb.OBSERVE):
            await _seed_verb(session, actor, verb, use_count=10.0)
        await _seed_vitals(session, actor, 60.0, kinds=[VitalKind.VITALITY, VitalKind.LUCK])
        await seed_layer(session, actor, LayerSeed(points=dict.fromkeys(ATTRIBUTES, PLACED_CEILING)))
        before = await credit_service.get_attribute_profile(session, actor)
        vitality_before = attribute_on_neutral_scale(60.0)

        await _die(session, actor, floor)

        assert points_of(await placed_rows(session_maker, actor)) == dict.fromkeys(ATTRIBUTES, PLACED_CEILING - taken)
        audits = await decay_audit_rows(session_maker, actor)
        assert sorted(row.details["attribute"] for row in audits) == sorted(ATTRIBUTES)
        after = await credit_service.get_attribute_profile(session, actor)
        for attribute in ("str", "dex", "wis", "cha"):
            assert before[attribute] - after[attribute] == pytest.approx(taken), attribute
        for kind, attribute in ((VitalKind.VITALITY, "con"), (VitalKind.LUCK, "lck")):
            row = await _vital(session, actor, kind)
            assert row is not None
            use_drop = vitality_before - attribute_on_neutral_scale(row.proficiency)
            assert before[attribute] - after[attribute] == pytest.approx(taken + use_drop), attribute


class TestClampAndNoRefund:
    async def test_a_layer_holding_less_than_the_decay_goes_to_zero(
        self, session: AsyncSession, session_maker: async_sessionmaker[AsyncSession], actor_factory: ActorFactory
    ) -> None:
        actor = actor_factory()
        await seed_layer(session, actor, LayerSeed(points={"dex": 2}))

        await _die(session, actor, 5)

        assert points_of(await placed_rows(session_maker, actor))["dex"] == 0
        [audit] = await decay_audit_rows(session_maker, actor)
        assert audit.details["amount_taken"] == 2
        assert audit.details["after"] == {"points": 0, "life_spent": 0, "life_ordinal": 0}

    async def test_decayed_points_are_never_refunded_to_the_unspent_balance(
        self, session: AsyncSession, session_maker: async_sessionmaker[AsyncSession], actor_factory: ActorFactory
    ) -> None:
        actor = actor_factory()
        await seed_layer(
            session,
            actor,
            LayerSeed(points={"dex": PLACED_CEILING}, life_spent={"dex": PLACED_CEILING}, life_ordinal=7),
        )

        await _die(session, actor, 8)

        assert points_of(await placed_rows(session_maker, actor))["dex"] == PLACED_CEILING - 15
        assert (await _place(session, actor, "str", POINTS_PER_LEVEL_UP, 1)).status is PlacementStatus.APPLIED
        assert (await _place(session, actor, "str", 1, 2)).refusal is PlacementRefusal.PAST_UNSPENT


class TestReplay:
    async def test_a_replayed_death_frame_decays_once(
        self, session: AsyncSession, session_maker: async_sessionmaker[AsyncSession], actor_factory: ActorFactory
    ) -> None:
        actor = actor_factory()
        await seed_layer(session, actor, LayerSeed(points={"dex": PLACED_CEILING}))

        await _die(session, actor, 0, key="same")
        await _die(session, actor, 0, key="same")

        assert points_of(await placed_rows(session_maker, actor))["dex"] == PLACED_CEILING - 3
        assert len(await decay_audit_rows(session_maker, actor)) == 1

    async def test_two_distinct_deaths_decay_twice(
        self, session: AsyncSession, session_maker: async_sessionmaker[AsyncSession], actor_factory: ActorFactory
    ) -> None:
        actor = actor_factory()
        await seed_layer(session, actor, LayerSeed(points={"dex": PLACED_CEILING}))

        await _die(session, actor, 0, key="first")
        await _die(session, actor, 0, key="second")

        assert points_of(await placed_rows(session_maker, actor))["dex"] == PLACED_CEILING - 6


class TestRowsAndCounters:
    async def test_rows_decayed_to_zero_stay_and_report_six_zeros(
        self, session: AsyncSession, session_maker: async_sessionmaker[AsyncSession], actor_factory: ActorFactory
    ) -> None:
        actor = actor_factory()
        await seed_layer(session, actor, LayerSeed(points={"dex": 1}))

        await _die(session, actor, 0)

        assert len(await placed_rows(session_maker, actor)) == len(ATTRIBUTES)
        placed = await credit_service.get_placed(session, actor)
        assert placed is not None
        assert placed.model_dump() == dict.fromkeys(ATTRIBUTES, 0)

    async def test_a_kept_skills_death_resets_the_life_counters_on_every_row(
        self, session: AsyncSession, session_maker: async_sessionmaker[AsyncSession], actor_factory: ActorFactory
    ) -> None:
        actor = actor_factory()
        assert (await _place(session, actor, "str", POINTS_PER_LEVEL_UP, 1)).status is PlacementStatus.APPLIED
        assert (await _place(session, actor, "dex", 1, 2)).refusal is PlacementRefusal.PAST_UNSPENT

        await _die(session, actor)

        rows = await placed_rows(session_maker, actor)
        assert {(row.life_spent, row.life_ordinal) for row in rows} == {(0, 0)}
        [audit] = await decay_audit_rows(session_maker, actor)
        assert audit.details["before"] == {
            "points": POINTS_PER_LEVEL_UP,
            "life_spent": POINTS_PER_LEVEL_UP,
            "life_ordinal": 1,
        }
        assert audit.details["after"] == {"points": 0, "life_spent": 0, "life_ordinal": 0}
        assert (await _place(session, actor, "dex", 1, 3)).status is PlacementStatus.APPLIED

    async def test_a_keep_nothing_death_decays_the_dying_body_and_leaves_the_next_bare(
        self, session: AsyncSession, session_maker: async_sessionmaker[AsyncSession], actor_factory: ActorFactory
    ) -> None:
        actor = actor_factory()
        await seed_layer(session, actor, LayerSeed(points={"dex": PLACED_CEILING}))

        await _die(session, actor, 0, kept=False)

        rows = await placed_rows(session_maker, actor)
        assert {row.body_ordinal for row in rows} == {0}
        assert points_of(rows, 0)["dex"] == PLACED_CEILING - 3
        assert await credit_service.get_placed(session, actor) is None
        [audit] = await decay_audit_rows(session_maker, actor)
        assert audit.details["body_ordinal"] == 0

    async def test_the_post_death_refresh_of_a_reborn_body_carries_no_placed(
        self, open_link: Callable[..., LinkSocket], session: AsyncSession, actor_factory: ActorFactory
    ) -> None:
        actor = actor_factory()
        await seed_layer(session, actor, LayerSeed(points={"dex": PLACED_CEILING}))

        async with open_link() as socket:
            assert await socket.accepted()
            payload = await ack_then_refresh(socket, golden_frame("38_death_keeps_nothing.json", actor=actor))

        assert "placed" not in payload

    async def test_a_non_player_death_never_touches_the_layer(
        self, session: AsyncSession, session_maker: async_sessionmaker[AsyncSession]
    ) -> None:
        npc = "npc:persona:x:0"
        await seed_layer(session, npc, LayerSeed(points={"dex": 5}))

        await _die(session, npc, 8)

        assert points_of(await placed_rows(session_maker, npc))["dex"] == 5
        assert await decay_audit_rows(session_maker, npc) == []


class TestAudit:
    async def test_one_audit_row_per_attribute_moved_with_its_exact_details(
        self,
        session: AsyncSession,
        session_maker: async_sessionmaker[AsyncSession],
        actor_factory: ActorFactory,
        count_placed_attribute_locks: ForUpdateCounter,
    ) -> None:
        actor = actor_factory()
        await seed_layer(session, actor, LayerSeed(points={"dex": PLACED_CEILING, "wis": 1}))
        amount = vitals_decay_amount(decay_debt(0))

        await _die(session, actor, 0, key="audited")

        assert count_placed_attribute_locks.count == 1
        audits = {row.details["attribute"]: row for row in await decay_audit_rows(session_maker, actor)}
        assert set(audits) == {"dex", "wis"}
        dex = audits["dex"].details
        assert set(dex) == AUDIT_FIELDS
        assert dex["actor_ref"] == body_service.actor_ref(actor)
        assert dex["body_ordinal"] == 0
        assert dex["before"] == {"points": PLACED_CEILING, "life_spent": 0, "life_ordinal": 0}
        assert dex["after"] == {"points": PLACED_CEILING - 3, "life_spent": 0, "life_ordinal": 0}
        assert dex["amount_taken"] == 3
        assert dex["proficiency_decay"] == amount
        assert dex["replay_key"] == "audited"
        assert dex["reason"] == placed_service.PLACED_DECAY_REASON_DEATH
        assert audits["wis"].details["amount_taken"] == 1
        assert "actor" not in dex


class TestDeathLog:
    @staticmethod
    def _expected_fields() -> set[str]:
        return {
            "actor",
            KEPT_SKILLS_FIELD,
            "dropped",
            "dropped_skills",
            "placed_decay_points",
            *{f"{kind.value}_decay_amount" for kind in VitalKind},
        }

    async def test_the_death_log_gains_one_counts_key(
        self, session: AsyncSession, actor_factory: ActorFactory
    ) -> None:
        actor = actor_factory()
        await seed_layer(session, actor, LayerSeed(points={"dex": PLACED_CEILING, "con": 2}))

        with capture_logs(skill_service.LOGGER, level=logging.INFO) as records:
            await _die(session, actor, 0)

        [dropped] = logged_named(records, "player_death_skills_dropped")
        assert logged_extra_fields(dropped) == self._expected_fields()
        assert logged_mapping(dropped, "placed_decay_points") == {"dex": 3, "con": 2}
        assert dropped.__dict__["actor"] == actor

    async def test_no_layer_logs_an_empty_dict(self, session: AsyncSession, actor_factory: ActorFactory) -> None:
        actor = actor_factory()

        with capture_logs(skill_service.LOGGER, level=logging.INFO) as records:
            await _die(session, actor, 0)

        [dropped] = logged_named(records, "player_death_skills_dropped")
        assert logged_extra_fields(dropped) == self._expected_fields()
        assert logged_mapping(dropped, "placed_decay_points") == {}


class TestInterleavingTwoResidual:
    async def test_a_first_placement_racing_a_kept_skills_death_lands_whole_in_the_new_life(
        self,
        session_maker: async_sessionmaker[AsyncSession],
        actor_factory: ActorFactory,
        monkeypatch: pytest.MonkeyPatch,
    ) -> None:
        """The accepted, documented residual (``db/LOCK_ORDER.md``, ``oracle/CLAUDE.md``), run concurrently.

        The placement is held at ``_lock_layer``'s entry, after it read its body
        and took its replay claim but before it inserted or locked a row. A
        kept-skills death then runs and commits on its own session: the layer
        has no rows yet, so ``decay_layer`` locks and decays nothing. Released,
        the placement commits at full value into the life after the death,
        with fresh counters. A change that starts decaying or dropping it must
        change this test on purpose.
        """
        actor = actor_factory()
        reached = asyncio.Event()
        release = asyncio.Event()
        real_lock_layer = placed_service._lock_layer

        async def held_lock_layer(
            own: AsyncSession, who: str, body_ordinal: int
        ) -> dict[tuple[object, ...], PlacedAttribute]:
            reached.set()
            await asyncio.wait_for(release.wait(), timeout=BARRIER_TIMEOUT_SECONDS)
            return await real_lock_layer(own, who, body_ordinal)

        monkeypatch.setattr(placed_service, "_lock_layer", held_lock_layer)

        async with session_maker() as placing, session_maker() as dying:
            task = asyncio.create_task(_place(placing, actor, "dex", POINTS_PER_LEVEL_UP, 1))
            try:
                await asyncio.wait_for(reached.wait(), timeout=BARRIER_TIMEOUT_SECONDS)
                await _die(dying, actor)
                await dying.commit()
                release.set()
                outcome = await asyncio.wait_for(task, timeout=BARRIER_TIMEOUT_SECONDS)
            finally:
                if not task.done():
                    task.cancel()
                    with contextlib.suppress(BaseException):
                        await task

        assert outcome.status is PlacementStatus.APPLIED
        rows = {row.attribute: row for row in await placed_rows(session_maker, actor)}
        assert {row.body_ordinal for row in rows.values()} == {0}
        assert rows["dex"].points == POINTS_PER_LEVEL_UP
        assert (rows["dex"].life_spent, rows["dex"].life_ordinal) == (POINTS_PER_LEVEL_UP, 1)
        assert [(row.ordinal, row.ended_at) for row in await body_rows(session_maker, actor)] == [(0, None)]
        assert await decay_audit_rows(session_maker, actor) == []


class TestSuccessorBody:
    async def test_a_death_decays_only_the_open_bodys_layer(
        self, session: AsyncSession, session_maker: async_sessionmaker[AsyncSession], actor_factory: ActorFactory
    ) -> None:
        """Body 0 ended with a layer of its own, body 1 open with another: only body 1 decays."""
        actor = actor_factory()
        await seed_layer(session, actor, LayerSeed(points={"dex": PLACED_CEILING}))
        await body_service.end_current_body(session, actor)
        await session.commit()
        await seed_layer(session, actor, LayerSeed(points={"wis": PLACED_CEILING}, body_ordinal=1))

        await _die(session, actor, 0)

        rows = await placed_rows(session_maker, actor)
        assert points_of(rows, body_ordinal=0) == {**dict.fromkeys(ATTRIBUTES, 0), "dex": PLACED_CEILING}
        assert points_of(rows, body_ordinal=1)["wis"] == PLACED_CEILING - 3
        audits = await decay_audit_rows(session_maker, actor)
        assert [row.details["body_ordinal"] for row in audits] == [1]
        placed = await credit_service.get_placed(session, actor)
        assert placed is not None
        assert placed.wis == PLACED_CEILING - 3
        assert placed.dex == 0
