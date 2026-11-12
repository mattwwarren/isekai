"""Usage-credit rows: skill fires, seeded liveness rows and the ingest ledger's committed readers."""

from collections.abc import Iterable
from datetime import datetime

from sqlalchemy import func, select
from sqlalchemy.ext.asyncio import AsyncSession, async_sessionmaker
from sqlmodel import col

from isekai_oracle.contract.common import Verb
from isekai_oracle.domain.credit import use_count_from_proficiency
from isekai_oracle.models.actor_event_window import ActorEventWindow
from isekai_oracle.models.actor_progress import ActorProgress
from isekai_oracle.models.ingested_event import IngestedEvent
from isekai_oracle.models.verb_proficiency import VerbProficiency
from isekai_oracle.models.vital_credit import VitalCredit, VitalKind
from isekai_oracle.motifs.engine import SkillFire
from isekai_oracle.tests.helpers.events import make_event
from isekai_oracle.tests.helpers.invention import DODGE_THEN_STRIKE


def _fire(actor: str, motif_id: str = DODGE_THEN_STRIKE, **event_overrides: object) -> SkillFire:
    """Build a ``SkillFire`` for ``actor``, with the triggering event's field pinned by override."""
    ev = make_event(actor=actor, **event_overrides)
    return SkillFire(actor=actor, motif_id=motif_id, event_ids=(ev.id,), t_ticks=ev.t_ticks, event=ev)


async def _vital(session: AsyncSession, actor: str, kind: VitalKind) -> VitalCredit | None:
    result = await session.execute(
        select(VitalCredit).where(col(VitalCredit.actor) == actor, col(VitalCredit.kind) == kind)
    )
    row: VitalCredit | None = result.scalar_one_or_none()
    if row is not None:
        await session.refresh(row)
    return row


async def _seed_vitals(
    session: AsyncSession,
    actor: str,
    proficiency: float,
    kinds: Iterable[VitalKind] = tuple(VitalKind),
    updated_at: datetime | None = None,
) -> None:
    """Every kind in ``kinds`` at one proficiency, so a per-kind drop is readable as a per-kind drop.

    Defaults to all of them, which is what a test asserting the decay reaches
    the whole body wants; a caller naming one kind is isolating that kind.
    ``updated_at`` backdates the rows for a retention test (#210); left
    ``None``, the column is omitted and the server default stamps it.
    """
    stamp: dict[str, datetime] = {} if updated_at is None else {"updated_at": updated_at}
    for kind in kinds:
        session.add(
            VitalCredit(
                actor=actor,
                kind=kind,
                use_count=use_count_from_proficiency(proficiency),
                proficiency=proficiency,
                **stamp,
            )
        )
    await session.commit()


async def _seed_actor_progress(  # noqa: PLR0913 - test helper pins all progress fields callers need
    session: AsyncSession,
    actor: str,
    updated_at: datetime,
    *,
    last_hp_pct: float | None = None,
    last_target_will_pct: float | None = None,
    last_mana_pct: float | None = None,
    last_seen_floor: int = 0,
) -> None:
    """One ``actor_progress`` row with a pinned ``updated_at``, the idle signal the retention command reads."""
    session.add(
        ActorProgress(
            actor=actor,
            last_hp_pct=last_hp_pct,
            last_target_will_pct=last_target_will_pct,
            last_mana_pct=last_mana_pct,
            last_seen_floor=last_seen_floor,
            updated_at=updated_at,
        )
    )
    await session.commit()


async def _seed_verb(
    session: AsyncSession, actor: str, verb: Verb, use_count: float = 0.0, updated_at: datetime | None = None
) -> None:
    """One ``verb_proficiency`` row; ``updated_at`` follows ``_seed_vitals``'s rule (``None`` omits it)."""
    stamp: dict[str, datetime] = {} if updated_at is None else {"updated_at": updated_at}
    session.add(VerbProficiency(actor=actor, verb=verb, use_count=use_count, **stamp))
    await session.commit()


async def _seed_window(session: AsyncSession, actor: str, updated_at: datetime) -> None:
    """One empty ``actor_event_window`` row with a pinned ``updated_at``, read as liveness only."""
    session.add(ActorEventWindow(actor=actor, events=[], updated_at=updated_at))
    await session.commit()


async def _stamps(session: AsyncSession, actor: str) -> dict[str, list[datetime]]:
    """Every ``updated_at`` the four liveness tables hold for ``actor``, keyed by table name.

    Column selects, not entity loads, so the identity map cannot hand back a
    stamp the write under test already moved in the database.
    """
    columns = (
        ("actor_progress", col(ActorProgress.updated_at), col(ActorProgress.actor)),
        ("vital_credit", col(VitalCredit.updated_at), col(VitalCredit.actor)),
        ("verb_proficiency", col(VerbProficiency.updated_at), col(VerbProficiency.actor)),
        ("actor_event_window", col(ActorEventWindow.updated_at), col(ActorEventWindow.actor)),
    )
    stamps: dict[str, list[datetime]] = {}
    for table, stamp, owner in columns:
        result = await session.execute(select(stamp).where(owner == actor))
        stamps[table] = list(result.scalars().all())
    return stamps


async def _progress(session: AsyncSession, actor: str) -> ActorProgress | None:
    result = await session.execute(select(ActorProgress).where(col(ActorProgress.actor) == actor))
    row: ActorProgress | None = result.scalar_one_or_none()
    return row


async def committed_claim(session_maker: async_sessionmaker[AsyncSession], key: str) -> bool:
    """Whether ``key`` is in the committed ledger, read through a fresh session."""
    async with session_maker() as observer:
        count = (
            await observer.execute(
                select(func.count()).select_from(IngestedEvent).where(col(IngestedEvent.event_id) == key)
            )
        ).scalar_one()
    return int(count) == 1


async def _claims(session_maker: async_sessionmaker[AsyncSession]) -> int:
    """Every committed ``ingested_event`` row: nothing but this test's folds writes one here."""
    async with session_maker() as observer:
        count = (await observer.execute(select(func.count()).select_from(IngestedEvent))).scalar_one()
    return int(count)
