"""Granted-skill proficiency, dormancy, evolution and selective decay (RFC 0001 A6).

The math lives in :mod:`isekai_oracle.domain.skill_progress`; this module owns
only the row locks, the ordering, the writes, and what happens after the commit.

Two invariants run through all of it.

The first is that ``use_count`` and ``proficiency`` are one point on one curve,
never two independent numbers. Crediting moves ``use_count`` and reads the curve
forward; decay moves ``proficiency`` and reads the curve *backward*. Decaying
without the inverse would leave a stale ``use_count`` behind, and the next
credited fire would snap the proficiency straight back -- a whole floor's decay
debt undone by one motif match.

The second is that a decay transaction touches three tables, so it takes them
in ``db/LOCK_ORDER.md``'s order: ``actor_progress`` (rank 1), then
``vital_credit`` (rank 2), then ``skills`` (rank 6). This is the first caller
to hold ``skills`` alongside another table, which is what turns that rank from
documentation into a live guarantee. ``vital_credit`` is spent where it is for
the same reason and not because the body matters before the tree: a death costs
both, half as much to the flesh (D-DEATH), and they settle in one commit.
``credit_fires`` touches ``skills`` alone and is exempt, the way any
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

from sqlalchemy import select
from sqlalchemy.dialects.postgresql import insert as pg_insert
from sqlalchemy.ext.asyncio import AsyncSession
from sqlmodel import col

from isekai_oracle.contract.decay import DecayDebt, DecayDistribution, SkillProficiencySnapshot
from isekai_oracle.contract.skill import Skill
from isekai_oracle.core.logging import get_logging_context
from isekai_oracle.core.metrics import skill_proficiency_updates_total
from isekai_oracle.db import session as db_session
from isekai_oracle.domain.skill_progress import (
    DECAY_CAP,
    DORMANCY_FLOOR,
    EVOLUTION_THRESHOLD,
    decay_debt,
    fire_credit,
    skill_proficiency_from_use_count,
    use_count_from_proficiency,
)
from isekai_oracle.domain.vitals import vitals_decay_amount
from isekai_oracle.invention import service as invention_service
from isekai_oracle.models.actor_progress import ActorProgress
from isekai_oracle.models.ingested_event import IngestedEvent
from isekai_oracle.models.skill import GrantedSkill
from isekai_oracle.models.vital_credit import VitalKind
from isekai_oracle.motifs.engine import SkillFire
from isekai_oracle.services import credit_service, stream_service

LOGGER = logging.getLogger(__name__)

DISTRIBUTION_TOLERANCE = 1e-6
"""How far a distribution may miss the debt. Floats, not slack: the two sides
compute the same sum from the same numbers, so anything wider would be a real
disagreement waved through."""


@dataclass(frozen=True)
class SkillProficiencyDelta:
    """One credited fire's effect on one granted skill.

    ``use_count`` and ``proficiency`` are the row's values *after* the update --
    a snapshot, not an increment -- matching ``ProficiencyDelta``'s convention.
    ``credit`` is what this single fire contributed, and ``dormant`` is the row's
    state at the moment it was credited, which is what set the multiplier.
    """

    skill_id: str
    actor: str
    motif_id: str
    use_count: float
    proficiency: float
    credit: float
    dormant: bool


async def skills_for(session: AsyncSession, actor: str) -> list[Skill]:
    """Every skill granted to ``actor``, in id order, at its *current* proficiency.

    ``skill_json`` is the document the model produced and is never rewritten --
    its ``proficiency`` is the value the skill was granted at, frozen there. The
    live number is the column, which is what crediting and decay actually move
    (``record_death`` reads it directly for the same reason). Overlaying it here
    rather than at each caller is what stops a reader picking up a proficiency
    that stopped being true on the skill's first fire.
    """
    result = await session.execute(
        select(GrantedSkill).where(col(GrantedSkill.actor) == actor).order_by(col(GrantedSkill.id))
    )
    skills = [
        Skill.model_validate({**row.skill_json, "proficiency": row.proficiency}) for row in result.scalars().all()
    ]
    LOGGER.info("skills_for_listed", extra={**get_logging_context(), "actor": actor, "skills": len(skills)})
    return skills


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


async def lineage_tree(
    session: AsyncSession, actor: str, *, skills: list[Skill] | None = None
) -> dict[str, list[str]]:
    """The actor's skills as an adjacency map from each parent to its children.

    Keyed by *immediate* parent (``lineage[-1]``), not by root: the tree is
    walked one generation at a time, and a root-keyed map would flatten a
    three-generation line into one bucket. A skill with no parent is simply
    absent from every value list, which is what makes it a root -- there is no
    sentinel key for "no parent", because a sentinel would be a skill id that
    is not a skill.

    ``skills`` lets a caller that already called ``skills_for`` pass the same
    list in rather than have this function re-query and re-validate every row
    a second time; omit it to fetch fresh, as every caller but ``api/skills.py``
    does.
    """
    tree: dict[str, list[str]] = defaultdict(list)
    for skill in skills if skills is not None else await skills_for(session, actor):
        if skill.lineage:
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


async def _lock_actor_progress(session: AsyncSession, actor: str) -> ActorProgress:
    """Lock one actor's progress row, creating it first if a death beat any ingest to it."""
    await session.execute(
        pg_insert(ActorProgress).values([{"actor": actor}]).on_conflict_do_nothing(index_elements=["actor"])
    )
    result = await session.execute(
        select(ActorProgress)
        .where(col(ActorProgress.actor) == actor)
        .with_for_update()
        .execution_options(populate_existing=True)
    )
    row: ActorProgress = result.scalar_one()
    return row


async def _claim_replay(session: AsyncSession, replay_key: str) -> bool:
    """Claim ``replay_key`` in the shared ingest ledger, or report someone already has.

    The same ``INSERT ... ON CONFLICT DO NOTHING RETURNING`` shape
    ``credit_service._claim_events`` uses to claim an ``Event.id`` -- reused here
    for a link frame's own ``seq``, the closest thing a report frame has to an id
    of its own, under a ``"panel_resolved:"`` key prefix the caller supplies so
    the two domains' keys cannot collide in the shared table.
    """
    result = await session.execute(
        pg_insert(IngestedEvent)
        .values(event_id=replay_key)
        .on_conflict_do_nothing(index_elements=["event_id"])
        .returning(col(IngestedEvent.event_id))
    )
    return result.scalar_one_or_none() is not None


def _apply_proficiency_loss(row: GrantedSkill, amount: float) -> None:
    """Lower ``row``'s proficiency by ``amount``, clamped at zero, keeping ``use_count`` on the same curve point.

    The one per-skill update both ``apply_decay``'s loop and ``apply_panel_sacrifice``
    apply: the inverse curve, never a matching subtraction from ``use_count`` -- the
    two fields are one point, and only this keeps them one point (this module's own
    invariant, see the module docstring) -- and a drop into dormancy below
    ``DORMANCY_FLOOR``.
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
    """
    if not candidates:
        return

    async with db_session.async_session_maker() as fanout_session:
        for skill_id, fire in sorted(candidates.items()):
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


async def record_death(session: AsyncSession, actor: str, floor: int) -> DecayDebt:
    """Record what a death on ``floor`` costs, and report what it may be taken from.

    Stores the debt rather than applying it: which skills fade is the player's
    call (D-DEATH), and until they answer, the debt sits on ``actor_progress``
    where a reconnect can find it.
    """
    progress = await _lock_actor_progress(session, actor)
    rows = await _lock_skills(session, {actor})

    owed = decay_debt(floor)
    prior_pending = progress.pending_decay
    progress.pending_decay = min(DECAY_CAP, prior_pending + owed)
    snapshots = [
        SkillProficiencySnapshot(
            skill_id=row.id,
            name=Skill.model_validate(row.skill_json).name,
            proficiency=row.proficiency,
        )
        for row in rows
    ]
    await session.commit()

    LOGGER.info(
        "skill_decay_recorded",
        extra={
            **get_logging_context(),
            "actor": actor,
            "floor": floor,
            "pending_decay": progress.pending_decay,
            **({"prior_pending_decay": prior_pending} if prior_pending else {}),
        },
    )
    return DecayDebt(actor=actor, floor=floor, pending_decay=progress.pending_decay, skills=snapshots)


async def apply_decay(session: AsyncSession, distribution: DecayDistribution) -> None:
    """Spend the actor's pending debt exactly as ``distribution`` says.

    A distribution that does not sum to the debt is refused rather than scaled
    to fit: a mismatch means the two sides disagree about what was owed, and
    silently normalising it would settle a debt neither side agreed to.
    ``reset=True`` routes to :func:`reset_decay`, which is the document's other
    branch and not a distribution at all.
    """
    if distribution.reset:
        await reset_decay(session, distribution.actor)
        return

    progress = await _lock_actor_progress(session, distribution.actor)
    owed = progress.pending_decay
    # Before the skills lock, not after settling them: vital_credit is rank 2
    # and skills rank 6 in db/LOCK_ORDER.md, and a transaction that took them
    # the other way round would be the disagreement a deadlock needs. A
    # validation failure below still rolls this back with everything else.
    vitals_taken = await credit_service.decay_vitals_by(session, distribution.actor, vitals_decay_amount(owed))
    rows = await _lock_skills(session, {distribution.actor})

    offered = sum(distribution.distribution.values())
    if abs(offered - owed) > DISTRIBUTION_TOLERANCE:
        await session.rollback()
        msg = f"distribution sums to {offered}, but pending_decay is {owed}"
        raise ValueError(msg)

    by_id = {row.id: row for row in rows}
    for skill_id, amount in distribution.distribution.items():
        row = by_id.get(skill_id)
        if row is None:
            await session.rollback()
            msg = f"{skill_id!r} is not a skill granted to {distribution.actor!r}"
            raise ValueError(msg)
        if amount > row.proficiency + DISTRIBUTION_TOLERANCE:
            msg = f"{skill_id!r} cannot absorb {amount}, only {row.proficiency} proficiency remains"
            await session.rollback()
            raise ValueError(msg)

    for skill_id, amount in distribution.distribution.items():
        _apply_proficiency_loss(by_id[skill_id], amount)

    progress.pending_decay = 0.0
    await session.commit()

    # The distribution itself, not a redraw signal: it names every skill that
    # moved and by how much, which is all a viewer needs to patch its own nodes
    # without refetching the tree. After the commit, so nothing is drawn that
    # a rollback could still have taken back.
    stream_service.broadcast(distribution.actor, "decay", distribution.model_dump(mode="json"))

    LOGGER.info(
        "skill_decay_applied",
        extra={
            **get_logging_context(),
            "actor": distribution.actor,
            "pending_decay": owed,
            "skills_affected": len(distribution.distribution),
            "vitality_decay_amount": vitals_taken[VitalKind.VITALITY],
            "resolve_decay_amount": vitals_taken[VitalKind.RESOLVE],
        },
    )


async def apply_panel_sacrifice(
    session: AsyncSession, *, actor: str, skill_id: str, amount: float, replay_key: str
) -> None:
    """Apply one downed panel option's skill sacrifice (D-SACRIFICE, RFC 0007 A1).

    Mirrors ``apply_decay``'s per-skill update via ``_apply_proficiency_loss``:
    proficiency drops by ``amount``, clamped at zero, and ``use_count`` is
    recomputed from the inverse curve so the pair stays one point on the curve.
    Single-table (``skills`` only), the same exemption from ``db/LOCK_ORDER.md``
    ``credit_fires`` already takes.

    The link is at-least-once (``game/net/oracle_link.gd``'s reconnect resend),
    so the same ``panel_resolved`` frame can reach the oracle twice for one real
    payment. ``replay_key`` -- the frame's own ``seq``, scoped to its world by
    the caller, per ``contract/link_message.py``'s guarantee that a ``seq``
    never repeats or restarts within its stream, reconnect included -- is
    claimed in the ingest ledger (``_claim_replay``) before any row is touched;
    a second claim of the same key is dropped as a replay rather than applied
    twice. A body paying for the same option more than once in one downing
    still drains every time, because each real payment carries its own ``seq``
    and so its own key.

    A ``skill_id`` the actor does not hold is a claim the oracle cannot honour
    -- logged and dropped rather than raised, the same way
    ``offer_service.resolve_offer_choice`` drops an unknown offer ``skill_id``:
    the frame already passed contract validation, so this is a disagreement
    about world state, not a malformed frame, and ``link.py``'s own rule is
    that dropping a frame costs the connection nothing while closing it would.
    """
    if not await _claim_replay(session, replay_key):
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

    _apply_proficiency_loss(row, amount)
    await session.commit()

    stream_service.broadcast(
        actor, "decay", DecayDistribution(actor=actor, distribution={skill_id: amount}).model_dump(mode="json")
    )

    LOGGER.info(
        "skill_sacrifice_applied",
        extra={
            **get_logging_context(),
            "actor": actor,
            "skill_id": skill_id,
            "amount": amount,
            "proficiency": row.proficiency,
        },
    )


async def reset_decay(session: AsyncSession, actor: str) -> None:
    """Zero every skill the actor holds, clearing the debt outright.

    The other branch of a death: a player who would rather begin the tree again
    than choose what to lose. Both fields go to zero together -- ``use_count``
    directly rather than through the inverse curve, because zero fires is the
    honest x-axis for a skill being started over, and the curve's own value at
    zero is what a fresh grant already reads.
    """
    progress = await _lock_actor_progress(session, actor)
    # Read before the debt is zeroed, and spent before the skills lock for the
    # reason apply_decay spends it there. A reset zeroes the tree, not the body:
    # the pools still owe only their half of the same debt.
    vitals_taken = await credit_service.decay_vitals_by(session, actor, vitals_decay_amount(progress.pending_decay))
    rows = await _lock_skills(session, {actor})

    for row in rows:
        row.proficiency = 0.0
        row.use_count = 0.0
        row.dormant = True
    progress.pending_decay = 0.0
    await session.commit()

    # The reset flag rather than an enumerated distribution: this branch zeroes
    # whatever the actor holds, which the viewer already knows, and listing it
    # back would be a second source of truth for the same set.
    stream_service.broadcast(
        actor, "decay", DecayDistribution(actor=actor, distribution={}, reset=True).model_dump(mode="json")
    )

    LOGGER.info(
        "skill_decay_reset",
        extra={
            **get_logging_context(),
            "actor": actor,
            "skills_reset": len(rows),
            "vitality_decay_amount": vitals_taken[VitalKind.VITALITY],
            "resolve_decay_amount": vitals_taken[VitalKind.RESOLVE],
        },
    )
