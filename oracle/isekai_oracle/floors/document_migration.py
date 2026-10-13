"""Persist the fill-on-read rewrite of stored floors, explicitly and under an audit (RFC 0009 B3).

The operator path behind ``python -m isekai_oracle.floors.migrate``.
``floors.fill.read_floor`` serves the same fill in memory and never writes it;
this module is the only one that writes it back, one floor at a time, with
the complete before and after documents in an ``activity_log`` row committed
with the update, so ``rollback_floor_migration`` can restore any migrated floor
whose document has not changed since.
"""

from __future__ import annotations

import logging
from copy import deepcopy
from dataclasses import dataclass
from datetime import UTC, datetime
from typing import Any
from uuid import UUID, uuid4

from sqlalchemy import select
from sqlalchemy.ext.asyncio import AsyncSession
from sqlmodel import col

from isekai_oracle.core.logging import get_logging_context
from isekai_oracle.floors.fill import fill_missing_fields
from isekai_oracle.floors.store import read_record, read_record_for_update
from isekai_oracle.models.activity_log import ActivityAction, ActivityLog
from isekai_oracle.models.floor import FloorRecord

LOGGER = logging.getLogger(__name__)

FLOOR_MIGRATION_RESOURCE = "floor_record_migration"
DEFAULT_MIGRATION_REASON = "RFC 0009 B3 floor document migration"


@dataclass(frozen=True, slots=True)
class MigrationOptions:
    """How ``migrate_floor_document`` runs and what its audit row says.

    ``dry_run`` computes the exact rewrite without taking a lock or writing.
    ``initiator`` and ``reason`` are recorded in the audit row's ``details``.
    """

    dry_run: bool = False
    initiator: str = "operator"
    reason: str = DEFAULT_MIGRATION_REASON


_DEFAULT_OPTIONS = MigrationOptions()


async def migrate_all_floor_documents(
    session: AsyncSession,
    world: str,
    *,
    options: MigrationOptions | None = None,
) -> list[dict[str, Any]]:
    """Migrate every stored floor in one explicitly selected world.

    The command intentionally snapshots the row keys first: each individual
    migration retains the audited transaction and lock semantics of
    ``migrate_floor_document`` while a concurrent floor insert is left for a
    later invocation.
    """
    result = await session.execute(
        select(FloorRecord.world, FloorRecord.rotation, FloorRecord.floor)
        .where(col(FloorRecord.world) == world)
        .order_by(FloorRecord.world, FloorRecord.rotation, FloorRecord.floor)
    )
    rows = result.all()
    migrated: list[dict[str, Any]] = []
    for row_world, rotation, floor in rows:
        entry = await migrate_floor_document(
            session,
            str(row_world),
            int(floor),
            rotation=int(rotation),
            options=options,
        )
        if entry is not None:
            migrated.append(entry)
    return migrated


async def migrate_floor_document(
    session: AsyncSession,
    world: str,
    floor: int,
    *,
    rotation: int = 0,
    options: MigrationOptions | None = None,
) -> dict[str, Any] | None:
    """Migrate one stored floor of one rotation explicitly, with a durable before/after audit.

    A dry run computes the exact rewrite without taking a lock or writing. A
    real run records the complete original and rewritten documents in the same
    transaction as the update, so the audit row is the rollback source.
    """
    chosen = options or _DEFAULT_OPTIONS
    record = (
        await read_record(session, world, floor, rotation)
        if chosen.dry_run
        else await read_record_for_update(session, world, floor, rotation)
    )
    if record is None:
        return None

    before = deepcopy(record.document)
    after, changed, delta = fill_missing_fields(before, record.seed, floor)
    result: dict[str, Any] = {
        "world": world,
        "floor": floor,
        "rotation": rotation,
        "changed": changed,
        "before": before,
        "after": after,
        "delta": delta,
    }
    if chosen.dry_run or not changed:
        return result

    # The id is minted here rather than read back from the server default, so
    # the migration id survives the commit without a flush or a refresh.
    migration_id = uuid4()
    audit = ActivityLog(
        id=migration_id,
        action=ActivityAction.UPDATE,
        resource_type=FLOOR_MIGRATION_RESOURCE,
        resource_id=record.id,
        details={
            "world": world,
            "floor": floor,
            "rotation": rotation,
            "before": before,
            "after": after,
            "timestamp": datetime.now(UTC).isoformat(),
            "initiator": chosen.initiator,
            "reason": chosen.reason,
            "delta": delta,
        },
    )
    record.document = after
    session.add(record)
    session.add(audit)
    await session.commit()
    result["migration_id"] = migration_id
    LOGGER.warning(
        "floor_document_migrated",
        extra={
            **get_logging_context(),
            "world": world,
            "floor": floor,
            "rotation": rotation,
            "seed": record.seed,
            "migration_id": str(migration_id),
            **delta,
        },
    )
    return result


async def rollback_floor_migration(
    session: AsyncSession,
    migration_id: UUID,
    *,
    initiator: str = "operator",
    reason: str = "rollback of RFC 0009 B3 floor document migration",
) -> dict[str, Any]:
    """Restore a migrated floor from its durable audit snapshot.

    Rollback refuses to overwrite a subsequent change: the stored document
    must still equal the audited ``after`` value. It returns the restored
    document as stored, not a ``Floor``: the snapshot is the pre-migration
    shape, which the strict contract read rejects until it is migrated again.
    An audit row written before the wheel carries no ``rotation`` and is
    rotation 0, which is the only rotation that existed then.
    """
    result = await session.execute(
        select(ActivityLog).where(
            ActivityLog.id == migration_id,
            ActivityLog.resource_type == FLOOR_MIGRATION_RESOURCE,
        )
    )
    audit: ActivityLog | None = result.scalar_one_or_none()
    if audit is None:
        message = f"floor migration {migration_id} was not found"
        raise LookupError(message)

    details = audit.details
    record = await read_record_for_update(
        session, str(details["world"]), int(details["floor"]), int(details.get("rotation", 0))
    )
    if record is None:
        message = f"floor {details['floor']} in world {details['world']} was not found"
        raise LookupError(message)
    if record.document != details["after"]:
        message = "floor document changed after migration; refusing unsafe rollback"
        raise RuntimeError(message)

    before = deepcopy(record.document)
    after: dict[str, Any] = deepcopy(details["before"])
    rollback_audit = ActivityLog(
        action=ActivityAction.UPDATE,
        resource_type=FLOOR_MIGRATION_RESOURCE,
        resource_id=record.id,
        details={
            "world": record.world,
            "floor": record.floor,
            "rotation": record.rotation,
            "before": before,
            "after": after,
            "timestamp": datetime.now(UTC).isoformat(),
            "initiator": initiator,
            "reason": reason,
            "rollback_of": str(migration_id),
        },
    )
    record.document = after
    session.add(record)
    session.add(rollback_audit)
    await session.commit()
    return after
