"""Shared insert-then-lock discipline for per-key row locking (issue #44).

``motif_tracker_service`` and ``actor_window_service`` each need one row per
key, created on first touch and then locked under ``SELECT ... FOR UPDATE``
for a read-modify-write. Both used to hand-roll the same insert-then-select
pair; this module is the single copy. It locks one key at a time, sorted, so
the ``FOR UPDATE`` count both services' integration tests assert on
(``ForUpdateCounter``) stays one statement per distinct key -- the shape
``db/LOCK_ORDER.md`` requires for the cross-table ordering guarantee.

``credit_service`` predates this module and keeps its own copy: it already
batches its lock into one statement per call rather than one per key, a
different shape this helper does not replicate.
"""

from __future__ import annotations

from collections.abc import Sequence
from typing import Any

from sqlalchemy import select, tuple_
from sqlalchemy.dialects.postgresql import insert as pg_insert
from sqlalchemy.ext.asyncio import AsyncSession
from sqlmodel import SQLModel


async def lock_or_create_rows[ModelT: SQLModel](
    session: AsyncSession,
    model: type[ModelT],
    key_fields: Sequence[str],
    rows: list[dict[str, Any]],
) -> dict[tuple[Any, ...], ModelT]:
    """Insert-then-lock each row in ``rows``, one key at a time, sorted by key.

    Each entry in ``rows`` carries the full insert values, key fields
    included, so the insert settles the first-write race before its matching
    select locks it. ``key_fields`` names those same columns, both for
    pulling the key back out of each row dict and as the conflict target --
    both call sites' key is exactly their row's unique index. The matching
    model columns are derived from ``key_fields`` here rather than passed in
    separately, so there is exactly one source of truth for key order.
    Sorting here rather than at the call site means any caller, present or
    future, gets the deadlock-safety guarantee regardless of the order it
    discovered its keys in.
    """
    key_columns = [getattr(model, field) for field in key_fields]
    ordered = sorted(rows, key=lambda row: tuple(row[field] for field in key_fields))
    locked: dict[tuple[Any, ...], ModelT] = {}
    for row in ordered:
        key = tuple(row[field] for field in key_fields)
        await session.execute(pg_insert(model).values(**row).on_conflict_do_nothing(index_elements=list(key_fields)))
        condition = key_columns[0] == key[0] if len(key_columns) == 1 else tuple_(*key_columns) == key
        result = await session.execute(
            select(model).where(condition).with_for_update().execution_options(populate_existing=True)
        )
        locked[key] = result.scalar_one()
    return locked
