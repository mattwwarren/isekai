"""convert stored fractional and negative hp_pct thresholds to percents

D-PCT (RFC 0013 S3, #795). ``hp_pct`` is a percent from 0 to 100, and a
threshold on it is valid only if it is exactly 0 or at least 1. The model wrote
``hp_pct ge 0.5`` as if the field were a fraction, which is always true; the
contract now refuses such a leaf on the write path and on every read, so every
stored threshold the strict reader would refuse is converted once, here:

- A value strictly between 0 and 1 becomes ``round(value * 100)``, an integer
  (``ge 0.5`` becomes ``ge 50``, what the model meant). A fraction below 0.005
  rounds to 0, which is a valid threshold.
- A negative value is clamped to the integer 0. ``hp_pct`` is never below 0
  (``event.json``'s ``ctx.hp_pct`` is 0..100), so a negative threshold could
  never fire as written. Clamping keeps ``ge`` (always true), ``gt`` and
  ``lt`` (always false) as they were except at exactly 0 HP, where these
  edges differ from the stored threshold:

  - ``gt`` against a negative was always true; ``gt 0`` is false at 0 HP.
  - ``le`` against a negative was always false; ``le 0`` is true at 0 HP.
  - ``eq -5`` was always false; ``eq 0`` is true at 0 HP.
  - ``ne -5`` was always true; ``ne 0`` is false at 0 HP.
  - an ``in`` list with a negative item gains 0, so it matches at 0 HP.

The rule reads each value, scalar or ``in`` item, at any depth under ``all``,
``any`` and ``not``; it does not consult the op, and it does not dedupe an
``in`` list that ends with repeated 0s. Only ``hp_pct`` leaves are touched.

Three stores hold a condition: ``skills.skill_json`` (each effect's ``when``,
on simple and aura effects; chain, convert and shape effects carry none), the
``skill`` key of an ``offered`` ``invention_job.response_json`` (its ``raw``
and ``document`` keys are provenance and stay byte identical; other job
statuses are history and are not read again), and ``mined_motif.document``
(a context motif's ``pattern.where``, every status, as ``b3f1e6d20a47`` and
``c7a5d92e1f38`` did). Audit and quarantine before-images, and the event
windows (whose ``hp_pct`` is the event value, not a threshold), are left alone.

Out of scope: a threshold that is not a number at all (a string, a bool, null)
already failed ``condition_value_type`` before this revision; it is neither
touched nor counted.

One transaction (``alembic/env.py``), under ACCESS EXCLUSIVE locks on
``invention_job``, ``skills`` and ``mined_motif`` in that order, bounded by
``lock_timeout``. Idempotent by shape: a converted value is an integer of at
least 0, never a fraction and never negative, so a second pass writes nothing.
Batches, a run id and a dry run follow ``a6d3f9c1b724``: ``-x
run_id|batch_size|dry_run`` or ``HP_PCT_MIGRATION_RUN_ID``,
``HP_PCT_MIGRATION_BATCH_SIZE``, ``HP_PCT_MIGRATION_DRY_RUN``. Each batch logs
the ids of the rows it rewrote. ``leaves_rewritten`` and ``leaves_clamped``
count leaf nodes (a leaf counts once in each if any of its values was a
fraction, or a negative); ``leaves_left_invalid`` counts values, a post-rewrite
verification of every numeric ``hp_pct`` value that is still neither 0 nor at
least 1. The summary is logged first; then a nonzero ``leaves_left_invalid``
raises before the revision is stamped (in a dry run too), so the strict reader
is never switched on over a row it would refuse. A dry run counts and logs,
writes nothing, and raises at the end, so no revision is stamped. ``-x
dry_run=true`` is read by every pending data migration that reads the name, so
run a dry run when only this revision is pending.

The downgrade is a no-op: the fractions and negatives are not recorded, so
nothing can be restored; the percents and zeros written here are valid to every
older validator, which accepted any number; and the old reading of ``0.5`` as
"half" was the defect.

Revision ID: d8a2f4c6b150
Revises: a6d3f9c1b724
Create Date: 2026-10-24 12:00:00.000000

"""

import json
import logging
import os
from collections.abc import Iterator, Mapping, Sequence
from dataclasses import dataclass
from typing import Any
from uuid import uuid4

import sqlalchemy as sa
from alembic import context, op

# revision identifiers, used by Alembic.
revision = "d8a2f4c6b150"
down_revision = "a6d3f9c1b724"
branch_labels: str | Sequence[str] | None = None
depends_on: str | Sequence[str] | None = None

# Named rather than __name__: Alembic loads a version file under a module id
# derived from its filename, which is no name a caller could subscribe to.
LOGGER = logging.getLogger("isekai_oracle.migrations.hp_pct_percent_thresholds")

HP_PCT_FIELD = "hp_pct"
PCT_SCALE = 100
PERCENT_THRESHOLD_MIN = 1
OFFERED_STATUS = "offered"
RUN_ID_ENV = "HP_PCT_MIGRATION_RUN_ID"
BATCH_SIZE_ENV = "HP_PCT_MIGRATION_BATCH_SIZE"
DRY_RUN_ENV = "HP_PCT_MIGRATION_DRY_RUN"
LOCK_TIMEOUT = "5s"


@dataclass
class _Tally:
    """One document's (or one pass's) leaf counts; see the module docstring for the units."""

    leaves_rewritten: int = 0
    leaves_clamped: int = 0
    leaves_left_invalid: int = 0

    def add(self, other: "_Tally") -> None:
        self.leaves_rewritten += other.leaves_rewritten
        self.leaves_clamped += other.leaves_clamped
        self.leaves_left_invalid += other.leaves_left_invalid

    @property
    def changed(self) -> bool:
        return bool(self.leaves_rewritten or self.leaves_clamped)


@dataclass
class _Counts:
    tally: _Tally
    skills_rewritten: int = 0
    offers_rewritten: int = 0
    motifs_rewritten: int = 0


def _is_number(value: object) -> bool:
    """A JSON number: ``bool`` is an ``int`` to Python and never a number to the contract."""
    return isinstance(value, int | float) and not isinstance(value, bool)


def _is_fraction(value: object) -> bool:
    return isinstance(value, int | float) and not isinstance(value, bool) and 0 < value < 1


def _is_negative(value: object) -> bool:
    """Strictly below 0, so ``-0.0`` (equal to 0) is not negative."""
    return isinstance(value, int | float) and not isinstance(value, bool) and value < 0


def _to_percent(value: float) -> int:
    return round(value * PCT_SCALE)


def _convert_value(value: object) -> tuple[object, bool, bool]:
    """``(the value after, whether it was a fraction, whether it was a negative)`` for one threshold."""
    if _is_fraction(value):
        assert isinstance(value, int | float)
        return _to_percent(value), True, False
    if _is_negative(value):
        return 0, False, True
    return value, False, False


def _rewrite_leaf(node: dict[str, Any]) -> tuple[dict[str, Any], int, int]:
    value = node["value"]
    items = value if isinstance(value, list) else [value]
    converted = [_convert_value(item) for item in items]
    fraction = any(was_fraction for _, was_fraction, _ in converted)
    negative = any(was_negative for _, _, was_negative in converted)
    if not (fraction or negative):
        return node, 0, 0
    after = [item for item, _, _ in converted]
    return {**node, "value": after if isinstance(value, list) else after[0]}, int(fraction), int(negative)


def _rewrite_condition(node: object) -> tuple[object, int, int]:
    """``(the tree after, leaves rewritten, leaves clamped)`` for one stored condition tree.

    Walks ``all``/``any`` lists and ``not``; a dict naming ``hp_pct`` with a
    ``value`` is a leaf, rewritten without reading its op. Anything else is
    returned as it was, so a malformed tree never raises here.
    """
    if not isinstance(node, dict):
        return node, 0, 0
    for key in ("all", "any"):
        branches = node.get(key)
        if isinstance(branches, list):
            rewritten = [_rewrite_condition(branch) for branch in branches]
            leaves = sum(count for _, count, _ in rewritten)
            clamped = sum(count for _, _, count in rewritten)
            if not (leaves or clamped):
                return node, 0, 0
            return {**node, key: [branch for branch, _, _ in rewritten]}, leaves, clamped
    if "not" in node:
        inner, leaves, clamped = _rewrite_condition(node["not"])
        if not (leaves or clamped):
            return node, 0, 0
        return {**node, "not": inner}, leaves, clamped
    if node.get("field") == HP_PCT_FIELD and "value" in node:
        return _rewrite_leaf(node)
    return node, 0, 0


def _invalid_threshold_values(node: object) -> int:
    """Every numeric ``hp_pct`` value, scalar or ``in`` item, that is neither 0 nor at least 1.

    The post-rewrite verifier the stamp guard reads. It walks the tree on its
    own, never through ``_rewrite_condition``, so a value the rewrite failed to
    repair is still counted. A value that is not a number is not counted.
    """
    if not isinstance(node, dict):
        return 0
    for key in ("all", "any"):
        branches = node.get(key)
        if isinstance(branches, list):
            return sum(_invalid_threshold_values(branch) for branch in branches)
    if "not" in node:
        return _invalid_threshold_values(node["not"])
    if node.get("field") != HP_PCT_FIELD or "value" not in node:
        return 0
    value = node["value"]
    items = value if isinstance(value, list) else [value]
    return sum(
        1
        for item in items
        if isinstance(item, int | float)
        and not isinstance(item, bool)
        and not (item == 0 or item >= PERCENT_THRESHOLD_MIN)
    )


def _rewrite_effects(effects: list[Any]) -> tuple[list[Any], _Tally]:
    """Each dict effect with a non-null ``when`` rewritten: simple and aura effects; nothing else has one."""
    tally = _Tally()
    after: list[Any] = []
    for effect in effects:
        if not isinstance(effect, dict) or effect.get("when") is None:
            after.append(effect)
            continue
        when, leaves, clamped = _rewrite_condition(effect["when"])
        tally.leaves_rewritten += leaves
        tally.leaves_clamped += clamped
        tally.leaves_left_invalid += _invalid_threshold_values(when)
        after.append({**effect, "when": when} if leaves or clamped else effect)
    return after, tally


def _rewrite_skill(document: object) -> tuple[object, _Tally]:
    """A stored skill (or an offered candidate's ``skill``) with its effects' thresholds converted."""
    effects = document.get("effects") if isinstance(document, dict) else None
    if not isinstance(document, dict) or not isinstance(effects, list):
        return document, _Tally()
    after, tally = _rewrite_effects(effects)
    return ({**document, "effects": after} if tally.changed else document), tally


def _rewrite_motif(document: object) -> tuple[object, _Tally]:
    """A mined motif with its ``pattern.where`` converted; only a context motif carries one."""
    pattern = document.get("pattern") if isinstance(document, dict) else None
    if not isinstance(document, dict) or not isinstance(pattern, dict) or "where" not in pattern:
        return document, _Tally()
    where, leaves, clamped = _rewrite_condition(pattern["where"])
    tally = _Tally(
        leaves_rewritten=leaves, leaves_clamped=clamped, leaves_left_invalid=_invalid_threshold_values(where)
    )
    if not tally.changed:
        return document, tally
    return {**document, "pattern": {**pattern, "where": where}}, tally


def _rollout_options() -> tuple[str, int, bool]:
    x_args = context.get_x_argument(as_dictionary=True)
    run_id = x_args.get("run_id") or os.getenv(RUN_ID_ENV) or str(uuid4())
    batch_text = x_args.get("batch_size") or os.getenv(BATCH_SIZE_ENV, "100")
    batch_size = int(batch_text)
    if batch_size < 1:
        raise ValueError("hp_pct threshold migration batch_size must be positive")
    dry_run_text = x_args.get("dry_run") or os.getenv(DRY_RUN_ENV, "false")
    dry_run = str(dry_run_text).lower() in {"1", "true", "yes"}
    return run_id, batch_size, dry_run


def _batches(
    connection: sa.Connection,
    select: str,
    batch_size: int,
    parameters: Mapping[str, Any] | None = None,
    *,
    lock: bool = False,
) -> Iterator[Sequence[sa.Row[Any]]]:
    """Keyset pages of ``select`` (which ends in a ``WHERE`` clause) ordered by ``id``."""
    last_id: Any = None
    suffix = " FOR UPDATE" if lock else ""
    while True:
        params: dict[str, Any] = {**(parameters or {}), "batch_size": batch_size}
        clause = ""
        if last_id is not None:
            clause = " AND id > :after"
            params["after"] = last_id
        rows = connection.execute(sa.text(f"{select}{clause} ORDER BY id LIMIT :batch_size{suffix}"), params).all()
        if not rows:
            return
        yield rows
        last_id = rows[-1].id


def _log_batch(
    event: str, run_id: str, batch_number: int, rows: Sequence[sa.Row[Any]], rewritten: list[str], dry_run: bool
) -> None:
    """One batch's progress and the ids of the rows it rewrote (or would rewrite, in a dry run)."""
    LOGGER.info(
        event,
        extra={
            "migration_run_id": run_id,
            "batch_number": batch_number,
            "batch_size": len(rows),
            "rewritten_ids": rewritten,
            "dry_run": dry_run,
        },
    )


def _convert_skills(connection: sa.Connection, run_id: str, batch_size: int, dry_run: bool, counts: _Counts) -> None:
    select = "SELECT id, skill_json FROM skills WHERE TRUE"
    for batch_number, rows in enumerate(_batches(connection, select, batch_size), start=1):
        rewritten: list[str] = []
        for row in rows:
            after, tally = _rewrite_skill(row.skill_json)
            counts.tally.add(tally)
            if not tally.changed:
                continue
            counts.skills_rewritten += 1
            rewritten.append(str(row.id))
            if not dry_run:
                connection.execute(
                    sa.text("UPDATE skills SET skill_json = CAST(:doc AS JSONB) WHERE id = :id"),
                    {"doc": json.dumps(after), "id": row.id},
                )
        _log_batch("hp_pct_skills_batch", run_id, batch_number, rows, rewritten, dry_run)


def _convert_offers(connection: sa.Connection, run_id: str, batch_size: int, dry_run: bool, counts: _Counts) -> None:
    select = "SELECT id, response_json FROM invention_job WHERE status = :offered_status"
    for batch_number, rows in enumerate(
        _batches(connection, select, batch_size, {"offered_status": OFFERED_STATUS}), start=1
    ):
        rewritten: list[str] = []
        for row in rows:
            skill = row.response_json.get("skill") if isinstance(row.response_json, dict) else None
            after, tally = _rewrite_skill(skill)
            counts.tally.add(tally)
            if not tally.changed:
                continue
            counts.offers_rewritten += 1
            rewritten.append(str(row.id))
            if not dry_run:
                connection.execute(
                    sa.text(
                        "UPDATE invention_job SET response_json = jsonb_set(response_json, '{skill}',"
                        " CAST(:skill AS JSONB)), updated_at = now() WHERE id = :id"
                    ),
                    {"skill": json.dumps(after), "id": row.id},
                )
        _log_batch("hp_pct_offers_batch", run_id, batch_number, rows, rewritten, dry_run)


def _convert_motifs(connection: sa.Connection, run_id: str, batch_size: int, dry_run: bool, counts: _Counts) -> None:
    select = "SELECT id, motif_id, document FROM mined_motif WHERE TRUE"
    for batch_number, rows in enumerate(_batches(connection, select, batch_size, lock=True), start=1):
        rewritten: list[str] = []
        for row in rows:
            after, tally = _rewrite_motif(row.document)
            counts.tally.add(tally)
            if not tally.changed:
                continue
            counts.motifs_rewritten += 1
            rewritten.append(str(row.motif_id))
            if not dry_run:
                connection.execute(
                    sa.text("UPDATE mined_motif SET document = CAST(:doc AS JSONB) WHERE id = :id"),
                    {"doc": json.dumps(after), "id": row.id},
                )
        _log_batch("hp_pct_motifs_batch", run_id, batch_number, rows, rewritten, dry_run)


def _acquire_maintenance_lock(connection: sa.Connection) -> None:
    """Drain writers to all three stores before converting any of them, waiting at most ``LOCK_TIMEOUT``.

    ``a6d3f9c1b724``'s order (``invention_job`` before ``skills``, the live
    grant path's own order) waits out an in-flight grant; ``mined_motif`` is
    appended so a concurrent mining write cannot slip a refusing row in. The
    timeout bounds the wait, not the scan, so a stuck writer fails the deploy
    loudly instead of queueing every write behind it (``e5c9a2d71f48``).
    """
    connection.execute(sa.text(f"SET LOCAL lock_timeout = '{LOCK_TIMEOUT}'"))
    connection.execute(sa.text("LOCK TABLE invention_job IN ACCESS EXCLUSIVE MODE"))
    connection.execute(sa.text("LOCK TABLE skills IN ACCESS EXCLUSIVE MODE"))
    connection.execute(sa.text("LOCK TABLE mined_motif IN ACCESS EXCLUSIVE MODE"))


def _require_none_left_invalid(leaves_left_invalid: int) -> None:
    """The stamp guard: abort the transaction while any numeric threshold the strict reader refuses remains."""
    if leaves_left_invalid:
        raise RuntimeError(
            f"{revision} left {leaves_left_invalid} hp_pct threshold(s) the strict reader still refuses;"
            " transaction aborted, no Alembic revision was stamped"
        )


def upgrade() -> None:
    connection = op.get_bind()
    _acquire_maintenance_lock(connection)
    run_id, batch_size, dry_run = _rollout_options()
    counts = _Counts(tally=_Tally())
    _convert_skills(connection, run_id, batch_size, dry_run, counts)
    _convert_offers(connection, run_id, batch_size, dry_run, counts)
    _convert_motifs(connection, run_id, batch_size, dry_run, counts)
    LOGGER.info(
        "hp_pct_migration_summary",
        extra={
            "migration_run_id": run_id,
            "dry_run": dry_run,
            "leaves_rewritten": counts.tally.leaves_rewritten,
            "leaves_clamped": counts.tally.leaves_clamped,
            "skills_rewritten": counts.skills_rewritten,
            "offers_rewritten": counts.offers_rewritten,
            "motifs_rewritten": counts.motifs_rewritten,
            "leaves_left_invalid": counts.tally.leaves_left_invalid,
        },
    )
    _require_none_left_invalid(counts.tally.leaves_left_invalid)
    if dry_run:
        raise RuntimeError(
            f"{revision} dry run complete; no Alembic revision was stamped. Rerun with dry_run=false to finalize."
        )


def downgrade() -> None:
    """A no-op: nothing recorded can be restored, and nothing written here is invalid to an older validator.

    The fractions and negatives were not kept. The percents and zeros this
    revision wrote are numbers every older validator accepted, the old reading
    of ``0.5`` as "half" was the defect, and a negative threshold could never
    fire. Unlike ``a6d3f9c1b724``'s refusing downgrade, nothing is stranded.
    """
