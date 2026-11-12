"""Export play-time model calls to the evaluation row shape, so a playtest can be scored (#659).

``python -m isekai_oracle.invention.export_calls [--out FILE] [--since ISO] [--actor A]
[--job UUID ...] [--offer-id ID ...] [--include-non-live] [--force] [--no-rejudge]``

A sibling of ``invention.record``: it reads ``model_call`` rows of the four
invention-family kinds, joined to their ``invention_job`` (and an evolution's
parent skill), and writes one JSONL row per attempt in the shape the sweep
writes, so ``evaluation_report.aggregate`` scores a playtest's real calls
without a second live run. It only SELECTs, and it never loads the stored
prompt text: ``length(prompt)`` is computed in SQL as ``prompt_chars``.

Live rows only by default, mirroring ``record``'s refusal: a stub's scripted
reply is not a capture. Each ``ok`` reply is re-judged under the current code
(``balance_source="simulated_now"``) beside the verdict the job recorded at
play time (``job_recorded_balance_*``); ``malformed`` rows are labelled, not
re-judged, because the table stores a truncated partial and a returned
reply that did not parse the same way. The table has no finish reason,
usage or request options, so those are ``None`` and named in ``unrecorded``.

The re-judge is the slow part. Each judged ``ok`` reply is balance-checked at
2 tiers x 2 sims x ``fight.DEFAULT_TRIALS`` (1000) fights of up to
``MAX_ROUNDS`` (120) rounds, about 0.4-1.1 s of CPU per judged row (269 rows
took ~115 s on 2026-10-24). Before the first simulation ``main`` prints the
count and that estimate to stderr, then a progress line every 25 judged rows
or 5 s, and a closing line; stdout carries only the final ``wrote`` line.
``--no-rejudge`` skips it and costs about the SELECT: a row that would have
been judged gets ``rejudge_skipped="rejudge disabled by --no-rejudge"`` and
null judge fields, and ``balance_source="recorded"`` only on a job's final
attempt with a recorded verdict, which stays in ``job_recorded_balance_*``.

The job-level fields (``job_status``, ``job_error``, ``job_recorded_balance_*``)
ride only on the job's final attempt: its latest row by
``(created_at, attempt, id)``, computed over all of its rows before any
filter. ``attempt`` restarts at 1 when a redrive builds a new recorder, so
the greatest attempt number is not the last row. A job whose final row a
filter dropped keeps its other rows, with those fields ``None``, and ``main``
counts such jobs on stderr.

No identity leaves: the output carries no actor, teacher text, teacher
persona, event ids, offer id or prompt; an offer is an export-local ordinal
``offer_key``; and every string passes through the shared ``Scrubber``, which
replaces player, NPC, persona and offer ids and the model host in free text.
``--actor``, ``--job`` and ``--offer-id`` are filters only. Exports are not
committed: the default output is the git-ignored ``oracle/exports/``, and a
path elsewhere inside the checkout is refused without ``--force``.
"""

from __future__ import annotations

import argparse
import asyncio
import dataclasses
import sys
import time
from collections.abc import Callable, Mapping, Sequence
from datetime import UTC, datetime
from pathlib import Path
from typing import Any, TextIO
from uuid import UUID

from sqlalchemy import Select, Subquery, func, select
from sqlalchemy.ext.asyncio import AsyncSession
from sqlalchemy.orm import aliased
from sqlmodel import col

from isekai_oracle.db import session as db_session
from isekai_oracle.invention.evaluation import (
    DIFFICULTY_TIER,
    HOST_PLACEHOLDER,
    JUDGE_KEYS,
    PLAY_EXPORT_SOURCE,
    SCHEMA_NAME,
    SIMULATED_NOW,
    JudgeContext,
    Scrubber,
    judge_reply,
    write_rows,
)
from isekai_oracle.models.invention_job import InventionJob
from isekai_oracle.models.model_call import ModelCall, ModelCallClientKind, ModelCallKind, ModelCallOutcome
from isekai_oracle.models.skill import GrantedSkill
from isekai_oracle.skills.budget import fusion_basis

RECORDED = "recorded"
"""``balance_source`` when the verdict is the one the job row kept, because the reply could not be re-judged."""
NO_REJUDGE = "rejudge disabled by --no-rejudge"
"""``rejudge_skipped`` on a row ``--no-rejudge`` kept from the re-judge; a natural reason takes precedence."""
PROGRESS_EVERY_ROWS = 25
PROGRESS_EVERY_SECONDS = 5.0
SECONDS_PER_ROW_LOW = 0.4
SECONDS_PER_ROW_HIGH = 1.1
"""The CPU one judged reply costs (2 tiers x 2 sims x ``fight.DEFAULT_TRIALS`` fights), for the stderr estimate."""
KINDS = (ModelCallKind.INVENTION, ModelCallKind.TEACHING, ModelCallKind.EVOLUTION, ModelCallKind.OFFER)
ORACLE_ROOT = Path(__file__).resolve().parents[2]
REPO_ROOT = ORACLE_ROOT.parent
DEFAULT_OUT = ORACLE_ROOT / "exports" / "play-calls.jsonl"
"""Git-ignored (``oracle/.gitignore``), resolved from this file so it does not depend on the working directory."""

EXPORT_KEYS = (
    "source",
    "created_at",
    "client_kind",
    "kind",
    "outcome",
    "attempt",
    "final_attempt",
    "model",
    "base_url",
    "prompt_hash",
    "prompt_chars",
    "schema_name",
    "response",
    "seconds",
    "finish_reason",
    "usage",
    "request_options",
    "prompt_tokens",
    "completion_tokens",
    "tokens_per_second",
    "truncated",
    "transport_completed",
    "reply_received",
    "unrecorded",
    "motif_id",
    "difficulty_tier",
    "lineage_depth",
    "offer_key",
    "rejudge_skipped",
    "balance_source",
    "job_status",
    "job_error",
    "job_recorded_balance_code",
    "job_recorded_balance_delta",
)
ROW_KEYS: frozenset[str] = frozenset(EXPORT_KEYS) | JUDGE_KEYS
"""Exactly the keys of every exported row; an absent value is ``None``, never a missing key."""
TABLE_UNRECORDED = ("finish_reason", "usage", "request_options")
"""What ``model_call`` does not store; those reach only the ``model_completion_usage`` log record."""


@dataclasses.dataclass(frozen=True)
class ExportFilters:
    since: datetime | None = None
    actor: str | None = None
    job_ids: tuple[UUID, ...] = ()
    offer_ids: tuple[str, ...] = ()
    include_non_live: bool = False


@dataclasses.dataclass(frozen=True)
class CallJoin:
    """One ``model_call`` row's selected columns, its job's (``None`` on a join miss) and its parent's document.

    A fusion (RFC 0015 A5) also carries its younger parent's document, and both
    parents' stored crossings, since a parent's tier lives there and not in its
    skill document. The three trailing fields are ``None`` for every other job.
    """

    call: Mapping[str, Any]
    job: Mapping[str, Any] | None
    parent: Mapping[str, Any] | None
    prompt_chars: int
    final_attempt: bool
    second_parent: Mapping[str, Any] | None = None
    parent_crossing: Mapping[str, Any] | None = None
    second_parent_crossing: Mapping[str, Any] | None = None


def _ranked_attempts() -> Subquery:
    """Every job's calls numbered newest first: ``position == 1`` is the job's final attempt (R35, R36).

    Over all of a job's rows, before ``--since`` or ``--include-non-live``.
    """
    order = (col(ModelCall.created_at).desc(), col(ModelCall.attempt).desc(), col(ModelCall.id).desc())
    return (
        select(
            col(ModelCall.id).label("call_id"),
            func.row_number().over(partition_by=col(ModelCall.job_id), order_by=order).label("position"),
        )
        .where(col(ModelCall.job_id).is_not(None), col(ModelCall.kind).in_(KINDS))
        .subquery()
    )


def _statement(filters: ExportFilters) -> Select[Any]:
    ranked = _ranked_attempts()
    second_parent = aliased(GrantedSkill)
    statement = (
        select(
            col(ModelCall.id).label("id"),
            col(ModelCall.created_at).label("created_at"),
            col(ModelCall.client_kind).label("client_kind"),
            col(ModelCall.kind).label("kind"),
            col(ModelCall.outcome).label("outcome"),
            col(ModelCall.attempt).label("attempt"),
            col(ModelCall.model).label("model"),
            col(ModelCall.base_url).label("base_url"),
            col(ModelCall.prompt_hash).label("prompt_hash"),
            col(ModelCall.response).label("response"),
            col(ModelCall.latency_ms).label("latency_ms"),
            col(ModelCall.motif_id).label("motif_id"),
            col(ModelCall.job_id).label("job_id"),
            func.length(col(ModelCall.prompt)).label("prompt_chars"),
            (ranked.c.position == 1).label("final_attempt"),
            col(InventionJob.id).label("job_row_id"),
            col(InventionJob.motif_id).label("job_motif_id"),
            col(InventionJob.status).label("job_status"),
            col(InventionJob.error).label("job_error"),
            col(InventionJob.balance_code).label("job_balance_code"),
            col(InventionJob.balance_delta).label("job_balance_delta"),
            col(InventionJob.crossing_json).label("job_crossing"),
            col(InventionJob.offer_id).label("job_offer_id"),
            col(InventionJob.parent_skill_id).label("job_parent_skill_id"),
            col(InventionJob.second_parent_skill_id).label("job_second_parent_skill_id"),
            col(GrantedSkill.skill_json).label("parent_skill_json"),
            col(GrantedSkill.crossing_json).label("parent_crossing_json"),
            col(second_parent.skill_json).label("second_parent_skill_json"),
            col(second_parent.crossing_json).label("second_parent_crossing_json"),
        )
        .join(ranked, ranked.c.call_id == col(ModelCall.id))
        .outerjoin(InventionJob, col(InventionJob.id) == col(ModelCall.job_id))
        .outerjoin(GrantedSkill, col(GrantedSkill.id) == col(InventionJob.parent_skill_id))
        .outerjoin(second_parent, col(second_parent.id) == col(InventionJob.second_parent_skill_id))
        .where(col(ModelCall.kind).in_(KINDS))
        .order_by(col(ModelCall.created_at), col(ModelCall.attempt), col(ModelCall.id))
    )
    return _filtered(statement, filters)


def _filtered(statement: Select[Any], filters: ExportFilters) -> Select[Any]:
    if not filters.include_non_live:
        statement = statement.where(col(ModelCall.client_kind) == ModelCallClientKind.LIVE)
    if filters.since is not None:
        statement = statement.where(col(ModelCall.created_at) >= filters.since)
    if filters.actor is not None:
        statement = statement.where(col(InventionJob.actor) == filters.actor)
    if filters.job_ids:
        statement = statement.where(col(ModelCall.job_id).in_(filters.job_ids))
    if filters.offer_ids:
        statement = statement.where(col(InventionJob.offer_id).in_(filters.offer_ids))
    return statement


def _join(mapping: Mapping[str, Any]) -> CallJoin:
    job = None
    if mapping["job_row_id"] is not None:
        job = {
            "motif_id": mapping["job_motif_id"],
            "status": mapping["job_status"],
            "error": mapping["job_error"],
            "balance_code": mapping["job_balance_code"],
            "balance_delta": mapping["job_balance_delta"],
            "crossing": mapping["job_crossing"] or {},
            "offer_id": mapping["job_offer_id"],
            "parent_skill_id": mapping["job_parent_skill_id"],
            "second_parent_skill_id": mapping["job_second_parent_skill_id"],
        }
    return CallJoin(
        call=dict(mapping),
        job=job,
        parent=mapping["parent_skill_json"],
        second_parent=mapping["second_parent_skill_json"],
        parent_crossing=mapping["parent_crossing_json"],
        second_parent_crossing=mapping["second_parent_crossing_json"],
        prompt_chars=int(mapping["prompt_chars"] or 0),
        final_attempt=bool(mapping["final_attempt"]),
    )


async def _query(session: AsyncSession, filters: ExportFilters) -> tuple[list[CallJoin], int]:
    """The joined rows, and how many exported jobs lost their final row to the filters (R36)."""
    result = await session.execute(_statement(filters))
    joins = [_join(mapping) for mapping in result.mappings().all()]
    jobs = {join.call["job_id"] for join in joins}
    finished = {join.call["job_id"] for join in joins if join.final_attempt}
    return joins, len(jobs - finished)


def _value(member: object) -> object:
    return getattr(member, "value", member)


def _offer_keys(joins: Sequence[CallJoin]) -> dict[str, str]:
    """An export-local ordinal per offer, by its earliest call: the game's offer id embeds the player."""
    keys: dict[str, str] = {}
    for join in joins:
        offer_id = None if join.job is None else join.job["offer_id"]
        if offer_id is not None and offer_id not in keys:
            keys[offer_id] = f"offer-{len(keys) + 1:03d}"
    return keys


def _lineage(join: CallJoin) -> tuple[str, ...] | None:
    """The lineage ``service._work`` builds for the job, or ``None`` when a parent is gone.

    ``[*parent.lineage, parent.id]`` for an evolution, and for a fusion (RFC 0015 A5) the
    elder's lineage, the elder, then the younger. A successful fusion deletes both parents,
    so its row reads ``None`` here; only a failed or rejected one still has them.
    """
    if join.job is None or join.job["parent_skill_id"] is None:
        return ()
    if join.parent is None:
        return None
    elder = (*(str(ancestor) for ancestor in join.parent.get("lineage") or ()), str(join.job["parent_skill_id"]))
    younger_id = join.job.get("second_parent_skill_id")
    if younger_id is None:
        return elder
    if join.second_parent is None:
        return None
    return (*elder, str(younger_id))


def _crossing_tier(crossing: Mapping[str, Any] | None) -> int:
    tier = None if crossing is None else crossing.get("difficulty_tier")
    return tier if isinstance(tier, int) else DIFFICULTY_TIER


def _budget_depth(join: CallJoin) -> int | None:
    """The depth the job's budget was computed at: the lineage's length, or a fusion's ``fusion_basis`` depth.

    ``None`` when a parent is gone. A fusion's own lineage is two longer than the elder's, so
    the plain length would not be the budget the job was held to (R3).
    """
    lineage = _lineage(join)
    if lineage is None or join.job is None or join.job.get("second_parent_skill_id") is None:
        return None if lineage is None else len(lineage)
    elder, younger = join.parent or {}, join.second_parent or {}
    _, depth = fusion_basis(
        [
            (_crossing_tier(join.parent_crossing), len(elder.get("lineage") or ())),
            (_crossing_tier(join.second_parent_crossing), len(younger.get("lineage") or ())),
        ]
    )
    return depth


def _fusion_budget_depth(join: CallJoin) -> int | None:
    """The judge's ``budget_depth`` override: set only for a fusion, so every other row judges as before."""
    if join.job is None or join.job.get("second_parent_skill_id") is None:
        return None
    return _budget_depth(join)


def _tier(join: CallJoin) -> int | None:
    if join.job is None:
        return None
    tier = join.job["crossing"].get("difficulty_tier")
    return tier if isinstance(tier, int) else DIFFICULTY_TIER


def _call_fields(join: CallJoin) -> dict[str, Any]:
    call = join.call
    outcome = call["outcome"]
    live = call["client_kind"] is ModelCallClientKind.LIVE
    response = call["response"]
    return {
        "source": PLAY_EXPORT_SOURCE,
        "created_at": call["created_at"].isoformat(),
        "client_kind": _value(call["client_kind"]),
        "kind": _value(call["kind"]),
        "outcome": _value(outcome),
        "attempt": call["attempt"],
        "final_attempt": join.final_attempt,
        "model": call["model"],
        "base_url": HOST_PLACEHOLDER if call["base_url"] else None,
        "prompt_hash": call["prompt_hash"],
        "prompt_chars": join.prompt_chars,
        "schema_name": SCHEMA_NAME,
        "response": response,
        "seconds": float(call["latency_ms"]) / 1000,
        "transport_completed": live and outcome in {ModelCallOutcome.OK, ModelCallOutcome.MALFORMED},
        "reply_received": outcome is ModelCallOutcome.OK and isinstance(response, str),
        "unrecorded": [*TABLE_UNRECORDED, *(["job"] if join.job is None else [])],
        "motif_id": call["motif_id"] or (None if join.job is None else join.job["motif_id"]),
    }


def _job_fields(join: CallJoin, offer_keys: Mapping[str, str]) -> dict[str, Any]:
    job = join.job
    fields: dict[str, Any] = {
        "difficulty_tier": _tier(join),
        "lineage_depth": _budget_depth(join),
        "offer_key": None if job is None or job["offer_id"] is None else offer_keys[job["offer_id"]],
    }
    if job is not None and join.final_attempt:
        fields.update(
            job_status=_value(job["status"]),
            job_error=job["error"],
            job_recorded_balance_code=job["balance_code"],
            job_recorded_balance_delta=job["balance_delta"],
        )
    return fields


class Progress:
    """The re-judge's stderr reporter: a count notice, a line every so often, and a closing line.

    Nothing is printed, and the clock is never read, when no row will be
    judged. The clock and the stream are injected so a test drives the cadence
    without sleeping.
    """

    def __init__(self, stream: TextIO, clock: Callable[[], float] = time.monotonic) -> None:
        self._stream = stream
        self._clock = clock
        self._total = 0
        self._done = 0
        self._start = 0.0
        self._last = 0.0

    def _print(self, line: str) -> None:
        print(f"export_calls: {line}", file=self._stream, flush=True)

    def begin(self, total: int, rows: int) -> None:
        """Announce ``total`` rows to re-judge, of ``rows`` exported, before the first simulation."""
        self._total = total
        if total == 0:
            return
        self._start = self._last = self._clock()
        low, high = round(total * SECONDS_PER_ROW_LOW), round(total * SECONDS_PER_ROW_HIGH)
        self._print(
            f"re-judging {total} of {rows} row(s), about {SECONDS_PER_ROW_LOW:g}-{SECONDS_PER_ROW_HIGH:g} s of CPU"
            f" each (~{low}-{high} s); pass --no-rejudge to skip"
        )

    def advance(self) -> None:
        """One row judged; a line every ``PROGRESS_EVERY_ROWS`` rows or ``PROGRESS_EVERY_SECONDS``."""
        self._done += 1
        now = self._clock()
        if self._done % PROGRESS_EVERY_ROWS == 0 or now - self._last >= PROGRESS_EVERY_SECONDS:
            self._last = now
            self._print(f"re-judged {self._done}/{self._total}")

    def finish(self) -> None:
        if self._total == 0:
            return
        elapsed = self._clock() - self._start
        self._print(f"re-judged {self._done} row(s) in {elapsed:.1f} s")

    def skipped(self, count: int) -> None:
        """The ``--no-rejudge`` line: ``count`` rows the default path would have simulated."""
        if count == 0:
            return
        self._print(
            f"--no-rejudge: {count} row(s) not re-judged; judge fields are null"
            " (a job's recorded verdict is in job_recorded_balance_* on its final attempt)"
        )


def _skip_reason(join: CallJoin, row: Mapping[str, Any]) -> str | None:
    if join.job is None:
        return "job not recorded"
    if _lineage(join) is None:
        return "lineage not recorded"
    if not row["motif_id"]:
        return "motif not recorded"
    if not row["prompt_hash"]:
        return "no prompt hash"
    return None


def _has_recorded_verdict(join: CallJoin) -> bool:
    """The job's recorded verdict rides this row: it is the final attempt and the job kept a code."""
    return join.final_attempt and join.job is not None and join.job["balance_code"] is not None


def _will_judge(join: CallJoin, row: Mapping[str, Any]) -> bool:
    """Whether the default path hands this row to ``judge_reply``."""
    return bool(row["reply_received"]) and _skip_reason(join, row) is None


def _judge_fields(join: CallJoin, row: Mapping[str, Any], *, rejudge: bool = True) -> dict[str, Any]:
    """The current code's verdict on an ``ok`` reply, judged on the stored text before it is scrubbed.

    ``rejudge=False`` (``--no-rejudge``) labels a row that would have been
    judged with ``NO_REJUDGE`` instead; a natural skip reason keeps precedence.
    """
    if not row["reply_received"]:
        return {}
    reason = _skip_reason(join, row)
    if reason is None and not rejudge:
        reason = NO_REJUDGE
    if reason is not None:
        return {"rejudge_skipped": reason, "balance_source": RECORDED if _has_recorded_verdict(join) else None}
    context = JudgeContext(
        motif_id=str(row["motif_id"]),
        prompt_hash=str(row["prompt_hash"]),
        name="play-export",
        lineage=_lineage(join) or (),
        difficulty_tier=_tier(join) or DIFFICULTY_TIER,
        budget_depth=_fusion_budget_depth(join),
    )
    return {**judge_reply(str(row["response"]), context), "balance_source": SIMULATED_NOW}


def rows_from(
    joins: Sequence[CallJoin], *, rejudge: bool = True, progress: Progress | None = None
) -> list[dict[str, Any]]:
    """The exported rows, each with exactly ``ROW_KEYS``; pure, so it is tested without a database.

    The call and job fields are built first, so the rows to re-judge are
    counted before the first simulation and ``progress`` can announce them.
    """
    offer_keys = _offer_keys(joins)
    rows: list[dict[str, Any]] = []
    for join in joins:
        row: dict[str, Any] = dict.fromkeys(ROW_KEYS)
        row.update(_call_fields(join))
        row.update(_job_fields(join, offer_keys))
        rows.append(row)
    judged = [_will_judge(join, row) for join, row in zip(joins, rows, strict=True)]
    if progress is not None:
        if rejudge:
            progress.begin(sum(judged), len(joins))
        else:
            progress.skipped(sum(judged))
    for join, row, will_judge in zip(joins, rows, judged, strict=True):
        row.update(_judge_fields(join, row, rejudge=rejudge))
        if progress is not None and rejudge and will_judge:
            progress.advance()
    if progress is not None:
        progress.finish()
    return rows


async def _export(filters: ExportFilters) -> tuple[list[CallJoin], int]:
    async with db_session.async_session_maker() as session:
        return await _query(session, filters)


def _parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(description="Export play-time invention model calls as evaluation rows.")
    parser.add_argument("--out", type=Path, default=DEFAULT_OUT, help="JSONL file to write (default: oracle/exports/)")
    parser.add_argument("--since", type=datetime.fromisoformat, help="only calls created at or after this ISO time")
    parser.add_argument("--actor", help="only calls of this actor's jobs (a filter; never written)")
    parser.add_argument("--job", type=UUID, action="append", default=[], help="only this job's calls (repeatable)")
    parser.add_argument("--offer-id", action="append", default=[], help="only this offer's calls (repeatable)")
    parser.add_argument("--include-non-live", action="store_true", help="also export recorded and stub calls")
    parser.add_argument("--force", action="store_true", help="overwrite --out, or write it inside the checkout")
    parser.add_argument(
        "--no-rejudge",
        action="store_true",
        help=(
            f"skip the balance re-simulation (about {SECONDS_PER_ROW_LOW:g}-{SECONDS_PER_ROW_HIGH:g} s per judged"
            f" reply); emit rejudge_skipped='{NO_REJUDGE}' and keep the job's recorded verdict in"
            " job_recorded_balance_*"
        ),
    )
    return parser


def _filters(args: argparse.Namespace) -> ExportFilters:
    since: datetime | None = args.since
    if since is not None and since.tzinfo is None:
        since = since.replace(tzinfo=UTC)
    return ExportFilters(
        since=since,
        actor=args.actor,
        job_ids=tuple(args.job),
        offer_ids=tuple(args.offer_id),
        include_non_live=args.include_non_live,
    )


def _refusal(out: Path) -> str | None:
    """Why ``out`` may not be written without ``--force``: it exists, or it could be committed.

    Inside this checkout, only the ignored ``oracle/exports/`` is safe: an
    export carries play-time model output and is never committed. Outside a
    checkout (an image copies ``oracle/`` without ``.git``) nothing is refused
    on that ground.
    """
    if out.exists():
        return f"{out} exists; pass --force to replace it"
    resolved = out.resolve()
    inside = (REPO_ROOT / ".git").exists() and resolved.is_relative_to(REPO_ROOT)
    if inside and not resolved.is_relative_to(DEFAULT_OUT.parent.resolve()):
        return f"{out} is inside the checkout, outside the ignored {DEFAULT_OUT.parent.name}/; pass --force"
    return None


def main(argv: list[str] | None = None) -> int:
    args = _parser().parse_args(argv)
    out: Path = args.out
    refusal = None if args.force else _refusal(out)
    if refusal is not None:
        print(f"export_calls: {refusal}", file=sys.stderr)
        return 1
    joins, without_final = asyncio.run(_export(_filters(args)))
    scrub = Scrubber(*{str(join.call["base_url"]) for join in joins if join.call["base_url"]})
    out.parent.mkdir(parents=True, exist_ok=True)
    progress = Progress(sys.stderr)
    write_rows(out, rows_from(joins, rejudge=not args.no_rejudge, progress=progress), scrub)
    if without_final:
        print(
            f"{without_final} job(s) exported without job-level fields: final attempt excluded by the filters",
            file=sys.stderr,
        )
    print(f"export_calls: wrote {len(joins)} row(s) to {out}")
    return 0


if __name__ == "__main__":  # pragma: no cover
    raise SystemExit(main())
