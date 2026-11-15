"""Granted-skill proficiency, dormancy, evolution, sacrifice and death (RFC 0001 A6, RFC 0007).

The math lives in :mod:`isekai_oracle.domain.skill_progress`; this module owns
only the row locks, the ordering, the writes, and what happens after the commit.

Two invariants run through all of it.

The first is that ``use_count`` and ``proficiency`` are one point on one curve,
never two independent numbers. Crediting moves ``use_count`` and reads the curve
forward; decay moves ``proficiency`` and reads the curve *backward*. Decaying
without the inverse would leave a stale ``use_count`` behind, and the next
credited fire would snap the proficiency straight back -- a whole floor's decay
debt undone by one motif match.

The second is that a player death touches several tables, so it takes them in
``db/LOCK_ORDER.md``'s order: ``vital_credit`` (rank 2), then ``skills``
(rank 6), then ``body`` (rank 9, via ``body_service``): a death that kept
nothing ends it (RFC 0011 A1) and a death that buys a slot raises it
by compare-and-set (A2, #546). ``body_service.current_body`` is read once
before the replay claim, only when the frame names skills, because its lazy
insert may commit. ``apply_player_death`` (RFC 0007 A2) is what holds them together now
that ``record_death``, ``apply_decay`` and ``reset_decay`` are retired -- none
of the three locks ``actor_progress`` any more, because a player death no
longer records or spends a pending debt row. ``vital_credit`` is spent first
for the same reason it always was, not because the body matters before the
tree: a death costs both, half as much to the flesh (D-DEATH, unchanged by this
ticket), and they settle in one commit. ``credit_fires`` and
``apply_panel_sacrifice`` touch ``skills`` alone and are exempt, the way any
single-table transaction is.

Evolution is enqueued *after* the commit, in a session of its own, mirroring
``credit_service._generate_floors_below``: a job that fails to queue must not
roll back proficiency the player has already earned.
"""

from __future__ import annotations

import logging
from collections import defaultdict
from collections.abc import Sequence
from dataclasses import dataclass
from datetime import UTC, datetime
from typing import Any

from sqlalchemy import func, select
from sqlalchemy.ext.asyncio import AsyncSession
from sqlmodel import col

from isekai_oracle.contract.decay import DecayDistribution
from isekai_oracle.contract.link_death import KEPT_SKILLS_FIELD, DeathPayload
from isekai_oracle.contract.skill import Skill
from isekai_oracle.core.logging import get_logging_context
from isekai_oracle.core.metrics import skill_proficiency_updates_total
from isekai_oracle.db import session as db_session
from isekai_oracle.domain import social
from isekai_oracle.domain.skill_keep import KeepDecision, decide_keep
from isekai_oracle.domain.skill_progress import (
    DORMANCY_FLOOR,
    EVOLUTION_THRESHOLD,
    EVOLVE_USAGE_GATE,
    decay_debt,
    fire_credit,
    skill_proficiency_from_use_count,
    use_count_from_proficiency,
)
from isekai_oracle.domain.vitals import vitals_decay_amount
from isekai_oracle.invention import service as invention_service
from isekai_oracle.models.activity_log import ActivityAction, ActivityLog
from isekai_oracle.models.skill import GrantedSkill
from isekai_oracle.motifs.engine import SkillFire
from isekai_oracle.services import (
    body_service,
    credit_service,
    ingested_event_service,
    invention_gate,
    placed_service,
    skill_pair_service,
    stream_service,
)
from isekai_oracle.services.body_service import BodyEnded, BodyState, SlotPurchase

LOGGER = logging.getLogger(__name__)

KEPT_NOTHING_DOOR = "kept_nothing"
"""``body_ended``'s ``door``: the frame names none (R1), and every keep-nothing door arrives as one empty list."""

SKILL_DELETION_RESOURCE_TYPE = "skill_deletion"
SKILL_DELETION_REASON_DEATH = "player_death"


@dataclass(frozen=True)
class SkillProficiencyDelta:
    """One credited fire's effect on one granted skill.

    ``use_count`` and ``proficiency`` are the row's values *after* the update --
    a snapshot, not an increment -- matching ``ProficiencyDelta``'s convention.
    ``proficiency_before`` is the row's figure just ahead of this one fire, so a
    skill credited twice in a batch has each fire's own step; the link's push
    rule compares the two (#784). ``credit`` is what this single fire
    contributed, and ``dormant`` is the row's state at the moment it was
    credited, which is what set the multiplier.
    """

    skill_id: str
    actor: str
    motif_id: str
    use_count: float
    proficiency: float
    credit: float
    dormant: bool
    proficiency_before: float


async def skills_for(session: AsyncSession, actor: str) -> list[Skill]:
    """Every skill granted to ``actor``, in id order, at its *current* proficiency.

    ``skill_json`` is the document the model produced and is never rewritten --
    its ``proficiency`` is the value the skill was granted at, frozen there. The
    live number is the column, which is what crediting and decay actually move.
    Overlaying it here rather than at each caller is what stops a reader picking
    up a proficiency that stopped being true on the skill's first fire.
    """
    result = await session.execute(
        select(GrantedSkill).where(col(GrantedSkill.actor) == actor).order_by(col(GrantedSkill.id))
    )
    skills = [
        Skill.model_validate({**row.skill_json, "proficiency": row.proficiency}) for row in result.scalars().all()
    ]
    LOGGER.info("skills_for_listed", extra={**get_logging_context(), "actor": actor, "skills": len(skills)})
    return skills


async def proficiencies_for(session: AsyncSession, actor: str) -> list[tuple[str, float]]:
    """Every skill granted to ``actor`` as ``(id, proficiency)``, in id order (#784).

    The lean read behind the link's ``refresh.skills`` push: the live column
    and nothing else, so unlike ``skills_for`` it validates no ``skill_json``.
    """
    result = await session.execute(
        select(col(GrantedSkill.id), col(GrantedSkill.proficiency))
        .where(col(GrantedSkill.actor) == actor)
        .order_by(col(GrantedSkill.id))
    )
    return [(skill_id, proficiency) for skill_id, proficiency in result.all()]


async def dormant_skill_ids(session: AsyncSession, actor: str) -> list[str]:
    """Which of ``actor``'s skills have fallen below the dormancy floor, in id order.

    Dormancy is a row flag rather than something derivable from the proficiency
    a reader can see: a skill wakes at the floor but is *set* dormant by decay,
    so recomputing the comparison here could disagree with the row that
    crediting is actually reading (``credit_fires``).
    """
    result = await session.execute(
        select(col(GrantedSkill.id))
        .where(col(GrantedSkill.actor) == actor, col(GrantedSkill.dormant).is_(True))
        .order_by(col(GrantedSkill.id))
    )
    return list(result.scalars().all())


async def evolvable_skill_ids(session: AsyncSession, actor: str, *, limit: int | None = None) -> list[str]:
    """The skills ``actor`` holds that a level-up may offer for evolution, strongest first (RFC 0015 A4).

    A skill qualifies at or above ``EVOLVE_USAGE_GATE`` with ``evolved_at`` unset: an
    evolved skill has had its successor and is not offered again. Dormancy needs no
    filter, because a skill goes dormant below ``DORMANCY_FLOOR`` and the gate is
    above it. Ordered by proficiency descending, then id, and cut at ``limit`` when
    given. The one definition of "qualifies": the offer lists the top of it and the
    pick is vetted against all of it.
    """
    statement = (
        select(col(GrantedSkill.id))
        .where(
            col(GrantedSkill.actor) == actor,
            col(GrantedSkill.proficiency) >= EVOLVE_USAGE_GATE,
            col(GrantedSkill.evolved_at).is_(None),
        )
        .order_by(col(GrantedSkill.proficiency).desc(), col(GrantedSkill.id))
    )
    if limit is not None:
        statement = statement.limit(limit)
    result = await session.execute(statement)
    return list(result.scalars().all())


async def held_skill_count(session: AsyncSession, actor: str) -> int:
    """How many skills ``actor`` holds, for the held cap (RFC 0017 A4, proposal D-HELDCAP).

    Every row counts: dormant, unarmed, evolved children and taught skills alike. Armed
    state is the game's, and D-ARMED caps only what fires, not what is held.
    """
    result = await session.execute(
        select(func.count()).select_from(GrantedSkill).where(col(GrantedSkill.actor) == actor)
    )
    return int(result.scalar_one())


async def held_motif_ids(session: AsyncSession, actor: str) -> set[str]:
    """The motifs the actor currently holds a skill from.

    An offer never re-offers one (#773) and a crossing never re-grants one (RFC 0013 D-GRANT).
    Every row counts, a dormant skill, an evolved child and a taught skill included, because each
    records its source motif in ``motif_id``. A job still in flight is deliberately not counted:
    held is a row, not an intention.
    """
    result = await session.execute(select(GrantedSkill.motif_id).where(col(GrantedSkill.actor) == actor))
    return set(result.scalars().all())


async def lineage_tree(
    session: AsyncSession, actor: str, *, skills: list[Skill] | None = None
) -> dict[str, list[str]]:
    """The actor's skills as an adjacency map from each parent to its children.

    Keyed by *immediate* parent (``lineage[-1]``), not by root: the tree is
    walked one generation at a time, and a root-keyed map would flatten a
    three-generation line into one bucket. A fused skill (RFC 0015 A5) has two
    parents and is placed under both: its lineage alone cannot tell it from a
    grandchild, and both parents are gone from the ledger by then, so the granted
    job row names them (``skill_pair_service.fusion_parents``). A skill with no parent is simply
    absent from every value list, which is what makes it a root -- there is no
    sentinel key for "no parent", because a sentinel would be a skill id that
    is not a skill.

    ``skills`` lets a caller that already called ``skills_for`` pass the same
    list in rather than have this function re-query and re-validate every row
    a second time; omit it to fetch fresh, as every caller but ``api/skills.py``
    does.
    """
    held = skills if skills is not None else await skills_for(session, actor)
    fused = await skill_pair_service.fusion_parents(session, [skill.id for skill in held])
    tree: dict[str, list[str]] = defaultdict(list)
    for skill in held:
        parents = fused.get(skill.id)
        if parents is not None:
            for parent_id in parents:
                tree[parent_id].append(skill.id)
        elif skill.lineage:
            tree[skill.lineage[-1]].append(skill.id)
    result = dict(tree)
    LOGGER.info(
        "lineage_tree_built",
        extra={**get_logging_context(), "actor": actor, "parents": len(result)},
    )
    return result


async def _lock_skills(session: AsyncSession, actors: set[str]) -> list[GrantedSkill]:
    """Lock every granted skill belonging to ``actors``, sorted by id.

    Sorted inside the function, mirroring ``credit_service._lock_rows``: a
    guarantee a caller has to remember is a guarantee that will be forgotten.
    The ``ORDER BY`` beneath ``FOR UPDATE`` is the order Postgres takes the
    locks in, which is what stops two concurrent batches forming a cycle.
    """
    result = await session.execute(
        select(GrantedSkill)
        .where(col(GrantedSkill.actor).in_(sorted(actors)))
        .order_by(col(GrantedSkill.id))
        .with_for_update()
        .execution_options(populate_existing=True)
    )
    return list(result.scalars().all())


def _apply_proficiency_loss(row: GrantedSkill, amount: float) -> None:
    """Lower ``row``'s proficiency by ``amount``, clamped at zero, keeping ``use_count`` on the same curve point.

    The per-skill update ``apply_panel_sacrifice`` applies: the inverse curve,
    never a matching subtraction from ``use_count`` -- the two fields are one
    point, and only this keeps them one point (this module's own invariant, see
    the module docstring) -- and a drop into dormancy below ``DORMANCY_FLOOR``.
    """
    row.proficiency = max(row.proficiency - amount, 0.0)
    row.use_count = use_count_from_proficiency(row.proficiency)
    if row.proficiency < DORMANCY_FLOOR:
        row.dormant = True


async def credit_fires(session: AsyncSession, fires: Sequence[SkillFire]) -> list[SkillProficiencyDelta]:
    """Credit a batch of motif fires to the granted skills those motifs trigger.

    A fire credits every skill the actor owns whose ``motif_id`` matches -- a
    skill's trigger is the motif that earned it, so the pattern that invented
    the skill is the pattern that trains it.

    Dormancy is read from the running row rather than the row as it was loaded,
    so a skill that wakes partway through a batch stops earning the dormant
    multiplier for the rest of it. That matters: the multiplier exists to bring
    a buried skill back, not to keep paying out once it has come back.
    """
    if not fires:
        return []

    rows = await _lock_skills(session, {fire.actor for fire in fires})
    by_trigger: dict[tuple[str, str], list[GrantedSkill]] = defaultdict(list)
    for row in rows:
        by_trigger[(row.actor, row.motif_id)].append(row)

    deltas: list[SkillProficiencyDelta] = []
    credited: list[tuple[SkillFire, GrantedSkill]] = []
    for fire in fires:
        for row in by_trigger[(fire.actor, fire.motif_id)]:
            was_dormant = row.dormant
            proficiency_before = row.proficiency
            credit = fire_credit(fire.event, dormant=was_dormant)
            row.use_count += credit
            row.proficiency = skill_proficiency_from_use_count(row.use_count)
            if was_dormant and row.proficiency >= DORMANCY_FLOOR:
                row.dormant = False
            deltas.append(
                SkillProficiencyDelta(
                    skill_id=row.id,
                    actor=row.actor,
                    motif_id=row.motif_id,
                    use_count=row.use_count,
                    proficiency=row.proficiency,
                    credit=credit,
                    dormant=was_dormant,
                    proficiency_before=proficiency_before,
                )
            )
            credited.append((fire, row))

    # Read before the commit expires the instances, and keyed by id rather than
    # by row: the fan-out below opens its own session, and an ORM object bound
    # to this one has no business crossing into it. The ``SkillFire`` itself is
    # safe to carry -- it is a frozen dataclass over a contract document, with
    # nothing of this session in it. A skill credited twice in one batch is
    # queued once, on the first fire that took it over the line.
    ready_to_evolve: dict[str, SkillFire] = {}
    for fire, row in credited:
        if row.proficiency >= EVOLUTION_THRESHOLD and row.evolved_at is None:
            ready_to_evolve.setdefault(row.id, fire)

    await session.commit()

    # Metrics after the commit succeeds, per core/metrics.py's usage guidelines:
    # a counter incremented for a write that then rolls back is a lie.
    for delta in deltas:
        skill_proficiency_updates_total.labels(motif_id=delta.motif_id, dormant=str(delta.dormant).lower()).inc()

    LOGGER.info(
        "skill_proficiency_credited",
        extra={
            **get_logging_context(),
            "actor": sorted({fire.actor for fire in fires}),
            "fires": len(fires),
            "updated_rows": len(deltas),
        },
    )

    await _enqueue_evolutions(ready_to_evolve)
    return deltas


async def _enqueue_evolutions(candidates: dict[str, SkillFire]) -> None:
    """Queue an evolution per skill that crossed the threshold, in a session of our own.

    Opened after ``credit_fires``'s commit and never reusing its session, the
    way ``credit_service._generate_floors_below`` is: a job that cannot be
    queued must not undo proficiency the player has already earned.

    ``enqueue_evolution`` returning ``None`` is not an error here -- it means
    another path stamped ``evolved_at`` first, which is precisely the race that
    gate exists to lose safely.

    Only a player body and exactly the boss evolve through the model (#869,
    ``social.invention_withheld_kind``). Any other holder is skipped here,
    before ``enqueue_evolution`` claims ``evolved_at``, so its skill stays
    unclaimed rather than marked evolved by a call that never ran; it keeps the
    skill and the proficiency, and each later fire is refused again for a
    string test and a once-per-kind log (``invention_gate``).
    """
    if not candidates:
        return

    async with db_session.async_session_maker() as fanout_session:
        for skill_id, fire in sorted(candidates.items()):
            kind = social.invention_withheld_kind(fire.actor)
            if kind is not None:
                invention_gate.log_withheld_once(invention_gate.SOURCE_EVOLUTION, kind, fire.actor, fire.motif_id)
                continue
            parent = await fanout_session.get(GrantedSkill, skill_id)
            if parent is None or await invention_service.enqueue_evolution(fanout_session, parent, fire) is None:
                continue
            LOGGER.info(
                "skill_evolution_enqueued",
                extra={
                    **get_logging_context(),
                    "actor": parent.actor,
                    "parent_skill_id": parent.id,
                    "motif_id": fire.motif_id,
                },
            )


async def apply_player_death(session: AsyncSession, death: DeathPayload, *, replay_key: str) -> None:
    """Drop every skill a dying player held except the ones it chose to keep, up to its slots (D-DEATH).

    Any NPC's death -- persona-backed or anonymous -- is the path
    ``backfill_service.schedule_backfill`` already owns (persona-backed) or
    owes nothing to (anonymous: no persona to replace), so this does nothing
    for either. ``social.persona_id_from_actor`` alone is not that test: it
    answers "is this actor persona-backed", and an anonymous NPC is neither
    persona-backed nor a player, so its ``None`` result cannot stand in for
    "is a player" (codex review #319 round 2). This checks the actor's id
    space instead, and names the player's positively: ``PLAYER_ACTOR_PREFIX``,
    ``game/floors/floor_spawner.gd``'s ``player:<peer_id>``. A negative check
    on ``NPC_ACTOR_PREFIX`` alone was not enough -- floor five's bravest dies as
    ``enemy:miniboss:<event_id>``, outside ``npc:`` and no player either, and
    its death is ``teaching_service.maybe_enqueue_chorus_reward``'s to answer
    (RFC 0008 A3), not D-DEATH's. There is no decay debt to record and
    nothing to distribute for a real player death (RFC 0007 A2) -- everything
    the oracle does not keep is simply gone, which a delete is: not a
    zero-and-mark-dormant reset, because a dropped skill does not exist for
    this actor any more, dormant or otherwise.

    ``kept_skills`` may name up to the body's slots (RFC 0011 A2):
    the oracle keeps the first ids named, up to the slots the body holds, that
    it finds held. When ``bought_slot`` is true and the list is one longer than
    the slots, it buys the slot (``body_service.buy_slot``) only if
    ``domain.skill_keep.decide_keep`` accepts: unlocked, below ``SLOT_MAX``,
    every id held, and the skills not kept cover ``slot_price``; any other
    outcome refuses the whole purchase, logs ``player_death_slot_refused`` with
    its code, and keeps the first ids up to the slots already held. An id the
    actor does not hold is a claim the oracle cannot honour -- the same
    disagreement ``apply_panel_sacrifice`` drops rather than raises -- and is
    dropped with no fall-through: a later held id never takes its place.

    The body is read once with ``body_service.current_body`` BEFORE the replay
    claim, and only when the frame names skills: its lazy ordinal-0 insert may
    commit, and nothing is pending yet at that point. The purchase is one
    compare-and-set after the ``skills`` lock, pinned on the slots that read
    saw; a miss (another death moved the body first) is a ``slot_mismatch``
    refusal that keeps the first ids up to those slots, never a re-read.

    A frame that kept nothing also ends the player's body (RFC 0011
    A1): ``body_service.end_current_body`` closes it and opens the next in this
    same transaction, after the ``skills`` lock (``body`` is rank 9), so the
    replay claim guards it like everything else here. The test is the frame's
    empty ``kept_skills``, never what was honoured: a frame naming a skill the
    player does not hold kept something, so the body stays and the mismatch is
    logged (``body_kept_skill_not_held``). If the end cannot find an open body
    within its bounded retry it raises, and this whole death rolls back with it.

    A death costs each vital pool half what it costs the skill tree
    (``vitals_decay_amount``), computed straight off the floor
    (``decay_debt(death.floor)``) rather than off the ``pending_decay`` column
    A2 retired and #340 dropped. The same proficiency amount decays the open
    body's placed layer on all six attributes (RFC 0017 A3, operator
    resolution R3, ``placed_service.decay_layer``), which also zeroes that
    life's unspent accounting (R2); its counts ride the final log line as
    ``placed_decay_points``. Both are locked before ``skills`` because
    ``vital_credit`` is rank 2, ``placed_attribute`` 2a and ``skills`` rank 6
    in ``db/LOCK_ORDER.md``, and taking them the other way round is the
    disagreement a deadlock needs.

    A death frame is buffered and resent exactly like an event on reconnect
    (``game/net/oracle_link.gd``'s ``_on_death_submitted``, through the same
    ``LinkBuffer`` an unacked event uses), so this whole function is guarded
    by ``replay_key`` the way ``apply_panel_sacrifice`` guards
    ``panel_resolved``: claimed via ``ingested_event_service.claim_events`` before
    any mutation, including the vitals decay. Not because the skill-dropping
    half needs it on its own -- dropping an already-dropped row, or
    re-selecting the same kept row, changes nothing on a second pass -- but
    because ``credit_service.decay_vitals_by`` is a drain, not an idempotent
    delete, and a resent frame must not take a second bite of
    ``vital_credit``. A second delivery of the same key applies nothing at
    all: no second vitals decay, no second skill-drop pass, no second slot
    purchase, no second broadcast -- logged as ``player_death_replayed``, the way a replayed
    sacrifice logs ``panel_sacrifice_replayed``. ``replay_key`` is built by
    the caller from the frame's own content (``api/link.py``'s
    ``DeathMessage`` branch has the exact shape) rather than accepted bare,
    the same division ``apply_panel_sacrifice`` draws with its own caller.
    """
    # Checked before the claim: a non-player death (an NPC, persona-backed or
    # anonymous, or the bravest) mutates nothing this function owns, so it
    # needs no ledger row of its own. The player's own id space, not
    # persona_id_from_actor -- an anonymous NPC has no persona either, and
    # "no persona" is not "player".
    if not _death_should_be_applied(death):
        return

    # Before the claim, and only for a frame that names skills: the lazy
    # ordinal-0 insert commits, and here nothing of this death is pending yet.
    body = await body_service.current_body(session, death.actor) if death.kept_skills else None

    claimed = await ingested_event_service.claim_events(session, {replay_key})
    if not claimed[replay_key]:
        await session.rollback()
        LOGGER.info(
            "player_death_replayed",
            extra={**get_logging_context(), "actor": death.actor, "replay_key": replay_key},
        )
        return

    amount = vitals_decay_amount(decay_debt(death.floor))
    vitals_taken = await credit_service.decay_vitals_by(session, death.actor, amount, death_replay_key=replay_key)
    # The placed layer (rank 2a) decays by the same proficiency amount (R3), before ``skills`` (6).
    placed_taken = await placed_service.decay_layer(session, death.actor, amount, death_replay_key=replay_key)

    rows = await _lock_skills(session, {death.actor})
    decision = None if body is None else await _settle_keep(session, death, body, rows)
    by_id = {row.id: row for row in rows}
    kept_rows = [] if decision is None else [by_id[skill_id] for skill_id in decision.kept]
    kept_ids = {row.id for row in kept_rows}

    dropped_snapshots = _skill_deletion_snapshots(rows, kept_ids)
    dropped_rows: list[dict[str, str | float]] = [
        {"skill_id": snapshot["id"], "proficiency": snapshot["proficiency"]} for snapshot in dropped_snapshots
    ]

    _record_skill_deletion_audit(session, death, replay_key, dropped_snapshots)
    for row in rows:
        if row.id in kept_ids:
            continue
        await session.delete(row)
    # The dropped skills' pair counts go with them, in this transaction (RFC 0015 A5); ``skills`` is
    # already locked (rank 6), and the pair rows follow it (6a).
    await skill_pair_service.delete_pairs_for(session, [row.id for row in rows if row.id not in kept_ids])
    ended = await _end_body_if_kept_nothing(session, death)
    if ended is not None:
        _record_body_transition(session, death, ended)
    await session.commit()

    _broadcast_death(death, kept_rows)

    if ended is not None:
        _log_body_ended(death, ended, skills_dropped=len(dropped_rows))
    elif not kept_rows:
        # No body ended, so the frame named something; the oracle honoured none of it.
        _log_unhonoured_keep(death, skills_held=len(rows))
    if body is not None and decision is not None:
        _log_keep_decision(death, body, decision)

    LOGGER.info(
        "player_death_skills_dropped",
        extra={
            **get_logging_context(),
            "actor": death.actor,
            KEPT_SKILLS_FIELD: [row.id for row in kept_rows],
            "dropped": len(dropped_rows),
            "dropped_skills": dropped_rows,
            # Every VitalKind decay_vitals_by reports on, not a fixed subset,
            # so a future VitalKind member needs no edit here.
            **{f"{kind.value}_decay_amount": taken for kind, taken in vitals_taken.items()},
            "placed_decay_points": placed_taken,
        },
    )


async def _settle_keep(
    session: AsyncSession, death: DeathPayload, body: BodyState, rows: list[GrantedSkill]
) -> KeepDecision:
    """Decide the keep off the locked rows and the pre-claim body, and buy the slot if it was accepted.

    One compare-and-set (``body_service.buy_slot``) after the ``skills`` lock,
    pinned on the slots ``body`` read before the claim. A miss is a refusal --
    ``KeepDecision.downgraded``, which keeps the first ids up to those slots --
    and is never retried against a fresh read: failing closed under-keeps, it
    never over-keeps.
    """
    decision = decide_keep(
        death.kept_skills,
        death.bought_slot,
        body.slots,
        body.bested_bravest,
        {row.id: row.proficiency for row in rows},
    )
    if decision.bought and decision.price is not None and decision.discarded is not None:
        purchase = SlotPurchase(
            ordinal=body.ordinal, slots=body.slots, price=decision.price, discarded_proficiency=decision.discarded
        )
        if not await body_service.buy_slot(session, death.actor, purchase):
            return decision.downgraded()
    return decision


def _skill_deletion_snapshots(rows: list[GrantedSkill], kept_ids: set[str]) -> list[dict[str, Any]]:
    """Capture every persistent field of each skill row the death is about to delete."""
    return [row.model_dump(mode="json") for row in rows if row.id not in kept_ids]


def _record_skill_deletion_audit(
    session: AsyncSession, death: DeathPayload, replay_key: str, snapshots: list[dict[str, Any]]
) -> None:
    """Record complete pre-delete skill snapshots in the death transaction."""
    if not snapshots:
        return
    session.add(
        ActivityLog(
            action=ActivityAction.DELETE,
            resource_type=SKILL_DELETION_RESOURCE_TYPE,
            details={
                "actor_ref": body_service.actor_ref(death.actor),
                "replay_key": replay_key,
                "floor": death.floor,
                "timestamp": datetime.now(UTC).isoformat(),
                "reason": SKILL_DELETION_REASON_DEATH,
                "skills": snapshots,
            },
        )
    )


def _broadcast_death(death: DeathPayload, kept_rows: list[GrantedSkill]) -> None:
    """The reset, then one grant per kept skill in the order the player named them.

    After the commit, so nothing is drawn that a rollback could still take
    back. The reset zeroes every node a viewer holds, the kept ones included;
    the grants that follow are what restore them, so the order is load-bearing.
    The rows are read after the commit, which the session's
    ``expire_on_commit=False`` allows.
    """
    stream_service.broadcast(
        death.actor, "decay", DecayDistribution(actor=death.actor, reset=True).model_dump(mode="json")
    )
    for row in kept_rows:
        document = Skill.model_validate({**row.skill_json, "proficiency": row.proficiency}).model_dump(
            mode="json", by_alias=True
        )
        stream_service.broadcast(death.actor, "grant", {"actor": death.actor, "skill": document})


def _death_should_be_applied(death: DeathPayload) -> bool:
    """Only player deaths reach body mutation."""
    return social.is_player_actor(death.actor)


async def _end_body_if_kept_nothing(session: AsyncSession, death: DeathPayload) -> BodyEnded | None:
    """End the body when the frame keeps nothing, in this transaction.

    Omitted ``kept_skills`` and an explicit empty list are the same
    keep-nothing decision in the wire contract (#544: ``DeathPayload.kept_skills``
    is ``default_factory=list`` and the game omits the key when nothing is
    kept). Keyed on the field's value, never on what the oracle honoured: a
    frame naming a skill the player does not hold still chose to keep
    something, so its body stays. Taken after ``skills`` (rank 6): ``body`` is
    rank 9.
    """
    if death.kept_skills:
        return None
    return await body_service.end_current_body(session, death.actor)


def _record_body_transition(session: AsyncSession, death: DeathPayload, ended: BodyEnded) -> None:
    """Append the keep-nothing transition audit in the death transaction."""
    timestamp = datetime.now(UTC)
    session.add(
        ActivityLog(
            action=ActivityAction.UPDATE,
            resource_type="body_transition",
            details={
                "actor_ref": body_service.actor_ref(death.actor),
                "body_ordinal": ended.ended_ordinal,
                "before": {
                    "ordinal": ended.ended_ordinal,
                    "slots": ended.slots_lost,
                    "bested_bravest": ended.bested_bravest,
                },
                "after": {
                    "ordinal": ended.next_ordinal,
                    "slots": body_service.DEFAULT_SLOTS,
                    "bested_bravest": False,
                },
                "timestamp": timestamp.isoformat(),
                "reason": KEPT_NOTHING_DOOR,
            },
        )
    )


def _log_body_ended(death: DeathPayload, ended: BodyEnded, *, skills_dropped: int) -> None:
    """Enumerated fields only: never the raw ``player:<peer_id>``, the replay key or the killer."""
    LOGGER.info(
        "body_ended",
        extra={
            **get_logging_context(),
            "actor_ref": body_service.actor_ref(death.actor),
            "floor": death.floor,
            "ended_ordinal": ended.ended_ordinal,
            "next_ordinal": ended.next_ordinal,
            "slots_lost": ended.slots_lost,
            "door": KEPT_NOTHING_DOOR,
            "skills_dropped": skills_dropped,
        },
    )


def _log_unhonoured_keep(death: DeathPayload, *, skills_held: int) -> None:
    """The frame kept something the oracle could not honour, so the body stays (R3).

    ``kept_named`` is from the frame, ``skills_held`` from the locked
    ``skills`` rows; info, matching ``panel_sacrifice_unknown_skill``.
    """
    LOGGER.info(
        "body_kept_skill_not_held",
        extra={
            **get_logging_context(),
            "actor_ref": body_service.actor_ref(death.actor),
            "floor": death.floor,
            "kept_named": len(death.kept_skills),
            "skills_held": skills_held,
        },
    )


def _log_keep_decision(death: DeathPayload, body: BodyState, decision: KeepDecision) -> None:
    """Log a refused or a bought slot, after the commit, so a rollback never logs a purchase."""
    if decision.refusal is not None:
        _log_slot_refused(death, body, decision)
    if decision.bought:
        _log_slot_bought(death, body, decision)


def _log_slot_refused(death: DeathPayload, body: BodyState, decision: KeepDecision) -> None:
    """The keep was cut back (RFC 0011 A2): a refused purchase, a missed one, or an over-long list.

    Info, not warning, matching ``body_kept_skill_not_held``: the frame
    disagrees with the world the oracle holds, and the oracle drops the
    difference rather than raising. Enumerated fields only: never the raw
    ``player:<peer_id>``, the replay key or the killer.
    """
    LOGGER.info(
        "player_death_slot_refused",
        extra={
            **get_logging_context(),
            "actor_ref": body_service.actor_ref(death.actor),
            "floor": death.floor,
            "code": str(decision.refusal),
            "bought_slot": death.bought_slot,
            "slots_held": body.slots,
            "kept_named": len(death.kept_skills),
            "kept": list(decision.kept),
        },
    )


def _log_slot_bought(death: DeathPayload, body: BodyState, decision: KeepDecision) -> None:
    """One slot bought (RFC 0011 A2), logged once its commit has landed. Enumerated fields only."""
    LOGGER.info(
        "body_slot_bought",
        extra={
            **get_logging_context(),
            "actor_ref": body_service.actor_ref(death.actor),
            "floor": death.floor,
            "body_ordinal": body.ordinal,
            "slots_before": body.slots,
            "slots_after": body.slots + 1,
            "price": decision.price,
            "discarded_proficiency": decision.discarded,
            "kept": list(decision.kept),
        },
    )


async def apply_panel_sacrifice(
    session: AsyncSession, *, actor: str, skill_id: str, amount: float, replay_key: str
) -> None:
    """Apply one downed panel option's skill sacrifice (D-SACRIFICE, RFC 0007 A1).

    The same per-skill update ``_apply_proficiency_loss`` performs elsewhere:
    proficiency drops by ``amount``, clamped at zero, and ``use_count`` is
    recomputed from the inverse curve so the pair stays one point on the curve.
    Single-table (``skills`` only), the same exemption from ``db/LOCK_ORDER.md``
    ``credit_fires`` already takes.

    The link is at-least-once (``game/net/oracle_link.gd``'s reconnect resend),
    so the same ``panel_resolved`` frame can reach the oracle twice for one real
    payment. ``replay_key`` -- built by the caller from the frame's own content
    (world, actor, floor, option, ``t_ms``, ``seq`` and any game-process
    ``epoch``; ``link.py`` has the exact shape) rather than ``seq`` alone,
    because a game process restart resets its in-memory ``seq`` counter to 1
    (``game/net/link_buffer.gd``), so ``seq`` by itself can collide with an
    earlier, unrelated payment (#335) -- is
    claimed via ``ingested_event_service.claim_events``, the same
    ``INSERT ... ON CONFLICT DO NOTHING RETURNING`` ledger claim
    ``credit_fires``'s own ingest path uses, before any row is touched; a
    second claim of the same key is dropped as a replay rather than applied
    twice. A body paying for the same option more than once in one downing
    still drains every time, because each real payment carries its own
    ``t_ms``/``seq`` pair and so its own key.

    A ``skill_id`` the actor does not hold is a claim the oracle cannot honour
    -- logged and dropped rather than raised, the same way
    ``offer_service.resolve_offer_choice`` drops an unknown offer ``skill_id``:
    the frame already passed contract validation, so this is a disagreement
    about world state, not a malformed frame, and ``link.py``'s own rule is
    that dropping a frame costs the connection nothing while closing it would.

    A skill pays what it has left, not what was asked (RFC 0007 review #3): the
    broadcast and log both report the proficiency actually removed after
    ``_apply_proficiency_loss``'s clamp, which is only less than ``amount``
    when the skill did not have enough left to pay the full cost.
    """
    claimed = await ingested_event_service.claim_events(session, {replay_key})
    if not claimed[replay_key]:
        await session.rollback()
        LOGGER.info(
            "panel_sacrifice_replayed",
            extra={**get_logging_context(), "actor": actor, "skill_id": skill_id, "replay_key": replay_key},
        )
        return

    rows = await _lock_skills(session, {actor})
    row = next((candidate for candidate in rows if candidate.id == skill_id), None)
    if row is None:
        await session.rollback()
        LOGGER.info(
            "panel_sacrifice_unknown_skill",
            extra={**get_logging_context(), "actor": actor, "skill_id": skill_id},
        )
        return

    proficiency_before = row.proficiency
    _apply_proficiency_loss(row, amount)
    actual_loss = proficiency_before - row.proficiency
    await session.commit()

    stream_service.broadcast(
        actor,
        "decay",
        DecayDistribution(actor=actor, distribution={skill_id: actual_loss}).model_dump(mode="json"),
    )

    LOGGER.info(
        "skill_sacrifice_applied",
        extra={
            **get_logging_context(),
            "actor": actor,
            "skill_id": skill_id,
            "amount": actual_loss,
            "proficiency": row.proficiency,
        },
    )
