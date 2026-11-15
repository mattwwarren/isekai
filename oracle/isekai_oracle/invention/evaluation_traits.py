"""How often a generated skill is typed, traded off, conditioned or unmodeled, per rubric layer (RFC 0012 E1, #707).

``traits_block`` is the ``traits`` entry of ``evaluation_report.aggregate``:
the four traits at the rows that passed each layer, a separate
``granted_in_play`` proxy stratum read off a play export, balanced beside
balanced-and-non-inert, the share of ``balance_dominant`` verdicts carrying a
condition, and the drawback share of an offer menu (``offer_candidates``,
a sweep) and of what a player picked from it (``offer_choice``, play only).
``compare_rejudged`` reads one row file re-judged at two commits (the A5
pair), and ``python -m isekai_oracle.invention.evaluation_traits compare``
writes it.

Every figure is a simulator-measurable result, not gameplay usefulness. A row
without a trait's key is ``not_recorded``, never counted as zero. No network,
no database and no model client; the CLI reads two row files and writes one.
Nothing here imports ``evaluation_report``, which imports this module.
"""

from __future__ import annotations

import argparse
import dataclasses
import json
import sys
from collections import Counter
from collections.abc import Callable, Sequence
from pathlib import Path
from typing import Any

from isekai_oracle.invention.evaluation import NOT_RECORDED, Scrubber, read_rows
from isekai_oracle.invention.evaluation_stats import (
    BALANCE_UNMODELED_KEY,
    CONDITION_COUNT_KEY,
    DRAWBACK_EFFECT_COUNT_KEY,
    TYPED_EFFECT_COUNT_KEY,
    Row,
    count,
    engine_ok,
    is_true,
    judged,
    number,
    rate_block,
    share_block,
)
from isekai_oracle.invention.service import SUPERSEDED_ERROR
from isekai_oracle.models.invention_job import JobStatus

SCHEMA_VERSION = 1
GRANTED = JobStatus.GRANTED.value
OFFERED = JobStatus.OFFERED.value
DECLINED = JobStatus.DECLINED.value
OFFER_CLASSES = ("resolved", "unresolved", "all_declined", "multiple_granted", "no_candidate")
NOT_COMPARABLE_REASONS = ("not_judged", "parse_failed", "engine_rejected")

TRAITS_NOTE = (
    "Skill traits are a simulator-measurable result, not gameplay usefulness. A skill is typed when "
    "typed_effect_count is above 0, conditioned when condition_count is above 0, a drawback when "
    "drawback_effect_count is above 0 (an effect skills.budget.is_drawback calls a drawback), and unmodeled when "
    "balance_unmodeled is true. Each layer stratum is the rows that passed that layer, which differs from the "
    "typed_effects block, whose rate at each layer is over the rows that layer evaluated; the two typed rates "
    "answer different questions and are not interchangeable. A row without the key is not recorded, never zero. "
    "granted_in_play is a separate proxy for implemented-or-reachable and is never the balanced stratum."
)
UNMODELED_NA = "n/a (balance not run on this stratum)"
GRANTED_LABEL = (
    "Implemented-or-reachable (proxy): the rows whose job_status is granted, a proxy for implemented-or-reachable "
    "(granted to a player in play), never gameplay usefulness. skills.use_count, read-only and printed beside this "
    "block in the evaluation report, is the use signal. A lower-layer pass is not promoted into this layer "
    "(docs/evaluations/README.md): this is not the balanced stratum, and a granted skill may be dominant or "
    "harmful, or may no longer re-judge as engine-valid or balanced at HEAD."
)
GRANTED_NA = "n/a (no row carries job_status: not a play export, so no skill was granted to a player)"
OFFER_CANDIDATES_NOTE = (
    "The share of a sweep offer batch's deliverable candidates that carry a drawback (drawback_effect_count above "
    "0), a simulator-measurable result, not gameplay usefulness. enforce is the headline because production "
    "defaults to the enforce gate, so it is the menu a player would see; record is shown beside it. This is the "
    "menu's content, not a choice: chosen exists only in play, and a sweep has no player, so no pick rate is "
    "computed here (see offer_choice on a play export). A candidate without a recorded drawback_effect_count is "
    "not recorded, never zero."
)
OFFER_CHOICE_NOTE = (
    "How often the granted candidate of a resolved offer (an offer with exactly one granted candidate) was a "
    "drawback skill, read against pool_is_drawback, the share of drawback skills among those offers' candidates. "
    "Chosen exists only in play: a sweep has no player, so this block is not applicable to a sweep input. With a "
    "handful of resolved offers it is a diagnostic reading, not a ranking, and a pick says a player took a skill, "
    "not that it was useful: not gameplay usefulness. Candidates still offered are excluded; a candidate without a "
    "recorded drawback_effect_count is not recorded, never zero."
)
COMPARE_NOTE = (
    "One row file re-judged at two commits (the A5 pair) and joined by position. A share is over comparable rows "
    "only (both sides parse_ok and engine_accepted); every other row is counted under not_comparable by its first "
    "reason and never enters a share. A6 (#755) changed the reply contract after A5, so a post-A6 reply that uses "
    "a turn-based duration or chain window is refused or unparseable at the A5 commits and is not comparable. "
    "The only before-row verdict keys read are balance_code, balance_dominant and "
    "condition_count; unmodeled is read from the after row, because balance_unmodeled does not exist at the "
    "before commit. This is a simulator-measurable result, not gameplay usefulness."
)


def _count_recorded(value: object) -> bool:
    return number(value) is not None


def _count_passes(value: object) -> bool:
    return (number(value) or 0.0) > 0


def _flag_recorded(value: object) -> bool:
    return isinstance(value, bool)


def _flag_passes(value: object) -> bool:
    return value is True


@dataclasses.dataclass(frozen=True)
class Trait:
    """One trait: the row key it is read from, when that key counts as recorded, and when it passes."""

    name: str
    key: str
    recorded: Callable[[object], bool]
    passes: Callable[[object], bool]

    def recorded_rows(self, rows: Sequence[Row]) -> list[Row]:
        return [row for row in rows if self.recorded(row.get(self.key))]

    def passing(self, rows: Sequence[Row]) -> int:
        return count(rows, lambda row: self.passes(row.get(self.key)))


TYPED = Trait("typed", TYPED_EFFECT_COUNT_KEY, _count_recorded, _count_passes)
CONDITIONED = Trait("conditioned", CONDITION_COUNT_KEY, _count_recorded, _count_passes)
DRAWBACK = Trait("drawback", DRAWBACK_EFFECT_COUNT_KEY, _count_recorded, _count_passes)
UNMODELED = Trait("unmodeled", BALANCE_UNMODELED_KEY, _flag_recorded, _flag_passes)
TRAITS = (TYPED, CONDITIONED, DRAWBACK, UNMODELED)


def _job_status(row: Row) -> str | None:
    """The row's job status when it carries one; the exporter's ``None`` never counts as carrying it."""
    value = row.get("job_status")
    return value if isinstance(value, str) else None


def _final(row: Row) -> bool:
    return row.get("final_attempt", True) is not False


def _trait_rate(rows: Sequence[Row], trait: Trait, calls: int) -> dict[str, Any]:
    recorded = trait.recorded_rows(rows)
    return {**rate_block(trait.passing(recorded), len(recorded), calls), "not_recorded": len(rows) - len(recorded)}


def _stratum(rows: Sequence[Row], calls: int, *, balance_run: bool) -> dict[str, Any]:
    block: dict[str, Any] = {"rows": len(rows)}
    for trait in TRAITS:
        block[trait.name] = _trait_rate(rows, trait, calls) if balance_run or trait is not UNMODELED else None
    return block


def _granted_rows(rows: Sequence[Row]) -> list[Row]:
    return [row for row in rows if _job_status(row) == GRANTED and _final(row)]


def _granted_stratum(rows: Sequence[Row]) -> dict[str, Any]:
    """R3: the final-attempt rows granted to a player in play; not applicable when no row carries a job status."""
    if not any(_job_status(row) is not None for row in rows):
        return {
            "applicable": False,
            "rows": 0,
            "engine_ok": 0,
            **dict.fromkeys(trait.name for trait in TRAITS),
            "label": GRANTED_LABEL,
        }
    granted = _granted_rows(rows)
    return {
        "applicable": True,
        "rows": len(granted),
        "engine_ok": len(engine_ok(granted)),
        **{trait.name: _trait_rate(granted, trait, len(rows)) for trait in TRAITS},
        "label": GRANTED_LABEL,
    }


def _balanced(rows: Sequence[Row]) -> list[Row]:
    return [row for row in engine_ok(rows) if is_true(row, "balance_accepted")]


def _non_inert(row: Row) -> bool:
    return row.get("balance_inert_pass") is False


def _strata(rows: Sequence[Row]) -> dict[str, dict[str, Any]]:
    calls = len(rows)
    schema_valid = [row for row in rows if judged(row) and is_true(row, "generation_schema_valid")]
    balanced = _balanced(rows)
    return {
        "schema_valid": _stratum(schema_valid, calls, balance_run=False),
        "engine_valid": _stratum(engine_ok(rows), calls, balance_run=True),
        "balanced": _stratum(balanced, calls, balance_run=True),
        "balanced_non_inert": _stratum([row for row in balanced if _non_inert(row)], calls, balance_run=True),
        "granted_in_play": _granted_stratum(rows),
    }


def _balance_split(rows: Sequence[Row]) -> dict[str, Any]:
    """Over engine-valid rows, the denominator of ``simulation.overall``."""
    accepted, calls = engine_ok(rows), len(rows)
    balanced = _balanced(rows)
    return {
        "balanced": rate_block(len(balanced), len(accepted), calls),
        "balanced_non_inert": rate_block(count(balanced, _non_inert), len(accepted), calls),
        "inert_pass": rate_block(
            count(accepted, lambda row: is_true(row, "balance_inert_pass")), len(accepted), calls
        ),
    }


def _dominant_with_condition(rows: Sequence[Row]) -> dict[str, Any]:
    dominant = [row for row in engine_ok(rows) if is_true(row, "balance_dominant")]
    return {"dominant_rows": len(dominant), **_trait_rate(dominant, CONDITIONED, len(rows))}


def _drawback_share(candidates: Sequence[Row]) -> dict[str, Any]:
    recorded = DRAWBACK.recorded_rows(candidates)
    return {
        "candidates": len(candidates),
        "not_recorded": len(candidates) - len(recorded),
        **share_block(DRAWBACK.passing(recorded), len(recorded)),
    }


def _final_offer_rows(rows: Sequence[Row]) -> list[Row]:
    return [row for row in rows if row.get("offer_key") and _final(row) and row.get("job_error") != SUPERSEDED_ERROR]


def offer_candidates(rows: Sequence[Row]) -> dict[str, Any]:
    """The drawback share of a sweep offer menu's deliverable candidates, under both gates."""
    final = _final_offer_rows(rows)
    record = [row for row in final if judged(row) and is_true(row, "engine_accepted")]
    enforce = [row for row in record if is_true(row, "balance_accepted")]
    offers = len({str(row["offer_key"]) for row in final})
    return {
        "applicable": offers > 0,
        "offers": offers,
        "headline": "enforce",
        "record": _drawback_share(record),
        "enforce": _drawback_share(enforce),
        "note": OFFER_CANDIDATES_NOTE,
    }


def _classify(statuses: Counter[str | None]) -> str:
    granted = statuses[GRANTED]
    if granted == 1:
        return "resolved"
    if granted > 1:
        return "multiple_granted"
    if statuses[OFFERED]:
        return "unresolved"
    if statuses[DECLINED]:
        return "all_declined"
    return "no_candidate"


def _offers_by_key(rows: Sequence[Row]) -> dict[str, list[Row]]:
    grouped: dict[str, list[Row]] = {}
    for row in _final_offer_rows(rows):
        if _job_status(row) is not None:
            grouped.setdefault(str(row["offer_key"]), []).append(row)
    return grouped


def _picked(candidates: Sequence[Row]) -> dict[str, Any]:
    return share_block(count(candidates, lambda row: _job_status(row) == GRANTED), len(candidates))


def offer_choice(rows: Sequence[Row]) -> dict[str, Any]:
    """In play only: how often a resolved offer's granted candidate was a drawback skill."""
    grouped = _offers_by_key(rows)
    if not grouped:
        offers = len({str(row["offer_key"]) for row in _final_offer_rows(rows)})
        return {"applicable": False, "offers": offers, "note": OFFER_CHOICE_NOTE}
    classes = {key: _classify(Counter(_job_status(row) for row in members)) for key, members in grouped.items()}
    resolved = [row for key, members in grouped.items() if classes[key] == "resolved" for row in members]
    candidates = [row for row in resolved if _job_status(row) in {GRANTED, DECLINED}]
    recorded = DRAWBACK.recorded_rows(candidates)
    drawback = [row for row in recorded if DRAWBACK.passes(row.get(DRAWBACK.key))]
    plain = [row for row in recorded if not DRAWBACK.passes(row.get(DRAWBACK.key))]
    tally = Counter(classes.values())
    return {
        "applicable": True,
        "offers": len(grouped),
        **{name: tally[name] for name in OFFER_CLASSES},
        "candidates": len(candidates),
        "pending_siblings": count(resolved, lambda row: _job_status(row) == OFFERED),
        "not_recorded": len(candidates) - len(recorded),
        "pick_rate": {"drawback": _picked(drawback), "non_drawback": _picked(plain)},
        "pool_is_drawback": share_block(len(drawback), len(recorded)),
        "note": OFFER_CHOICE_NOTE,
    }


def traits_block(rows: Sequence[Row]) -> dict[str, Any]:
    """The ``traits`` entry of the aggregate: every E1 measure over ``rows``."""
    return {
        "note": TRAITS_NOTE,
        "strata": _strata(rows),
        "balance_split": _balance_split(rows),
        "dominant_with_condition": _dominant_with_condition(rows),
        "offer_candidates": offer_candidates(rows),
        "offer_choice": offer_choice(rows),
    }


def _check_pairing(before: Sequence[Row], after: Sequence[Row]) -> None:
    if len(before) != len(after):
        msg = (
            f"compare_rejudged: before has {len(before)} rows, after has {len(after)}; they join by position and "
            "must be one row file re-judged at each commit"
        )
        raise ValueError(msg)
    for index, (first, second) in enumerate(zip(before, after, strict=True)):
        if first.get("motif_id") != second.get("motif_id") or first.get("response") != second.get("response"):
            msg = (
                f"compare_rejudged: row {index} differs in motif_id or response between before and after; they are "
                "not the same input"
            )
            raise ValueError(msg)


def _not_comparable(first: Row, second: Row) -> str | None:
    """The first reason, in ``NOT_COMPARABLE_REASONS`` order, a pair cannot be compared; ``None`` when it can."""
    pair = (first, second)
    if not all(judged(row) for row in pair):
        return "not_judged"
    if not all(is_true(row, "parse_ok") for row in pair):
        return "parse_failed"
    if not all(is_true(row, "engine_accepted") for row in pair):
        return "engine_rejected"
    return None


def _code(row: Row) -> str:
    value = row.get("balance_code")
    return NOT_RECORDED if value is None else str(value)


def _side_dominant(rows: Sequence[Row]) -> dict[str, Any]:
    dominant = [row for row in rows if is_true(row, "balance_dominant")]
    recorded = CONDITIONED.recorded_rows(dominant)
    return {"dominant_rows": len(dominant), **share_block(CONDITIONED.passing(recorded), len(recorded))}


def _moves(comparable: Sequence[tuple[int, Row, Row]]) -> tuple[dict[str, dict[str, int]], list[dict[str, Any]]]:
    matrix: dict[str, dict[str, int]] = {}
    moved: list[dict[str, Any]] = []
    for index, first, second in comparable:
        before_code, after_code = _code(first), _code(second)
        cell = matrix.setdefault(before_code, {})
        cell[after_code] = cell.get(after_code, 0) + 1
        if before_code != after_code:
            moved.append(
                {
                    "index": index,
                    "motif_id": second.get("motif_id"),
                    "before_code": before_code,
                    "after_code": after_code,
                    "condition_count": second.get(CONDITION_COUNT_KEY),
                    "unmodeled": second.get(BALANCE_UNMODELED_KEY),
                }
            )
    return matrix, moved


def compare_rejudged(before: Sequence[Row], after: Sequence[Row]) -> dict[str, Any]:
    """Which comparable rows the before and after re-judges score differently, and the dominant share on each side."""
    _check_pairing(before, after)
    reasons: Counter[str] = Counter()
    comparable: list[tuple[int, Row, Row]] = []
    for index, (first, second) in enumerate(zip(before, after, strict=True)):
        reason = _not_comparable(first, second)
        if reason is None:
            comparable.append((index, first, second))
        else:
            reasons[reason] += 1
    matrix, moved = _moves(comparable)
    total = sum(reasons.values())
    return {
        "schema_version": SCHEMA_VERSION,
        "rows": len(before),
        "comparable": len(comparable),
        "unmoved": len(comparable) - len(moved),
        "moved_count": len(moved),
        "not_comparable": {
            "total": total,
            "by_reason": {reason: reasons[reason] for reason in NOT_COMPARABLE_REASONS},
        },
        "code_matrix": matrix,
        "moved": moved,
        "dominant_with_condition": {
            "population": "comparable rows",
            "comparable": len(comparable),
            "not_comparable": total,
            "before": _side_dominant([first for _, first, _ in comparable]),
            "after": _side_dominant([second for _, _, second in comparable]),
        },
        "note": COMPARE_NOTE,
    }


def _compare_files(before: Path, after: Path) -> dict[str, Any]:
    for path in (before, after):
        if not path.exists():
            msg = f"compare: {path} does not exist"
            raise ValueError(msg)
    first, second = read_rows(before), read_rows(after)
    if not first or not second:
        msg = "compare: an input row file is empty; both must hold the same rows re-judged at each commit"
        raise ValueError(msg)
    return compare_rejudged(first, second)


def _parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(
        prog="python -m isekai_oracle.invention.evaluation_traits",
        description="E1 skill-trait tools over evaluation row files (RFC 0012 E1).",
    )
    commands = parser.add_subparsers(dest="command", required=True)
    compare = commands.add_parser("compare", help="compare one row file re-judged at two commits, joined by position")
    compare.add_argument("before", type=Path, help="rows re-judged at the before commit")
    compare.add_argument("after", type=Path, help="the same rows re-judged at the after commit")
    compare.add_argument("--out", type=Path, required=True, help="the one JSON file to write; its parent is created")
    return parser


def main(argv: Sequence[str] | None = None) -> int:
    """Run ``compare``; 2 with a message on stderr, and no file written, when the inputs cannot be compared."""
    args = _parser().parse_args(argv)
    try:
        result = _compare_files(args.before, args.after)
    except ValueError as exc:
        print(str(exc), file=sys.stderr)
        return 2
    out: Path = args.out
    out.parent.mkdir(parents=True, exist_ok=True)
    out.write_text(json.dumps(Scrubber().row(result), indent=2, ensure_ascii=False) + "\n", encoding="utf-8")
    print(
        f"compare: {result['rows']} rows, {result['comparable']} comparable, {result['moved_count']} moved, "
        f"{result['not_comparable']['total']} not comparable"
    )
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
