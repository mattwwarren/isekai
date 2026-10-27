"""Four ways to stop spending model slots on ``balance_dominant`` calls, replayed over recorded rows (#862).

Each candidate policy is replayed, offline, over evaluation rows in recorded
order, and reported as two measures per arm: calls saved (the candidate's own
share of spend avoided) and grants lost. A grant is a row with
``engine_accepted`` and ``balance_accepted is True``, the set the ``enforce``
gate grants: a simulator-measurable result at the balanced layer, never a
player pick, never implemented or reachable. A call is not a grant.

- ``skip_motif``: skip a motif after ``n`` straight dominant verdicts among the
  calls made on it. State is per ``motif_id``: ``run`` (made, consecutive
  dominant verdicts) and ``eligible``. A call arriving while ``run >= n`` is
  skip-eligible: ``eligible`` increments and the call is skipped, unless
  ``probe_every=m`` is set and ``eligible % m == 0``, when it is made as a
  probe. A skipped call changes nothing else. A made call updates the state by
  its outcome: a dominant verdict extends ``run``; a grant is the only outcome
  that resets ``run`` and ``eligible``; every other outcome holds both. A
  skipped call's recorded outcome is what is counted as saved, so a skipped
  grant is a grant lost.
- ``fewer_candidates``: draw fewer than three candidates per offer, on
  three-candidate offer menus only: the exact mean over every k-subset, the
  first k in recorded order, and an adaptive rule.
- ``retry_cost``: one retry per verdict-rejected call. The cost is exact; the
  feedback's effect is not measurable offline.
- steering the prompt with an earlier verdict: not measurable offline (a new
  prompt has no recorded reply, and D-LLM forbids a live call), so only
  ceilings, labelled upper bounds, are given.

``apply_bar`` applies the report's own stated bar (``BAR``) and is a pure
function of the measured block and a bar argument; the bar is never read from
repo settings. The replay treats each recorded call as an independent draw, so
it does not model a policy's own effect on later draws.

Play-export rows are read too: ``recorded_at`` else ``created_at`` orders them,
only ``final_attempt`` rows count when the key is present, and a row whose
verdict was not judged is ``not_recorded``, never a grant and never zero. No
network, no database and no model client; the CLI reads row files and writes
one scrubbed JSON file.
"""

from __future__ import annotations

import argparse
import functools
import itertools
import json
import math
import statistics
import sys
from collections import Counter, deque
from collections.abc import Callable, Mapping, Sequence
from fractions import Fraction
from pathlib import Path
from typing import Any

from isekai_oracle.invention.evaluation import Scrubber, read_rows
from isekai_oracle.invention.evaluation_report import DIAGNOSTIC_SAMPLE_N
from isekai_oracle.invention.evaluation_stats import Row, count, is_true, judged, number, received, wilson_interval

SCHEMA_VERSION = 1

GRANT = "grant"
DOMINANT = "dominant"
HARMFUL = "harmful"
ENGINE_REJECTED = "engine_rejected"
NO_REPLY = "no_reply"
UNPARSED = "unparsed"
NOT_RECORDED = "not_recorded"
OUTCOMES = (GRANT, DOMINANT, HARMFUL, ENGINE_REJECTED, NO_REPLY, UNPARSED, NOT_RECORDED)
VERDICT_REJECTED = frozenset({DOMINANT, HARMFUL})
"""The outcomes a retry or a steer could turn: a balance verdict that refused the skill."""

NOT_EVALUABLE = "not_evaluable"
NOT_MEASURABLE = "not_measurable"
POOLED = "pooled"
MENU_SIZE = 3
"""An offer menu's size, ``MAX_OFFER_CANDIDATES`` in ``contract/link_offer.py``; restated, not imported."""
SATURATED_WIN_RATE = 0.9

BAR: dict[str, Any] = {
    "calls_saved_min": 0.10,
    "grants_lost_upper_95_max": 0.10,
    "threshold_arm": "baseline",
    "not_worse_arms": ["typed", "shape"],
}
BAR_LABEL = "the bar this report used"
BAR_NOTE = (
    "These thresholds belong to this report, not to the repo, and the operator may apply another: every calls-saved "
    "and grants-lost figure is printed with its numerator and denominator. Calls saved and the upper Wilson 95% bound "
    "on grants lost are both read on the threshold arm; not worse means the grants-lost point estimate on each "
    "not-worse arm is no higher than the threshold arm's. Calls saved is the candidate's own share of spend avoided: "
    "for skip_motif, skipped calls over the arm's calls; for fewer_candidates, candidates dropped over candidates "
    "drawn; for retry, minus the retries added over the arm's calls. A candidate qualifies when any of its variants "
    "clears every clause, and the bar names a candidate only when exactly one qualifies, because it ranks nothing."
)
NOT_MEASURABLE_NOTE = (
    "Not measurable offline. Steering the invention prompt with an earlier verdict, and the feedback carried by a "
    "retry, change the prompt and so its prompt_hash; no recorded reply exists for a prompt that was never sent, and "
    "no test may call a model (D-LLM). Only the retry's cost and two ceilings, upper bounds and not estimates, are "
    "given; measuring the effect needs a live sweep arm run by an operator."
)
CEILING_LABEL = "upper bound, not an estimate"
CEILING_NOTE = (
    "Ceilings are upper bounds, not estimates. Ceiling A turns every verdict-rejected call (balance_dominant or "
    "balance_harmful) into a grant; ceiling B turns only those on a motif that produced at least one grant in the "
    "same stream. Neither is a measured effect."
)
SKIP_NOTE = (
    "skip_motif skips a motif after n straight balance_dominant verdicts among the calls made on it, keyed on "
    "motif_id alone. Only a grant resets the run; a harmful, engine-rejected, unparsed, not-recorded or no-reply call "
    "holds it, and a skipped call changes neither. With probe_every=m every m-th skip-eligible call is made as a "
    "probe. A skipped call's recorded verdict is counted as saved, so a skipped grant is a grant lost. The replay "
    "treats each recorded call as an independent draw and does not model the rule's effect on later draws."
)
OFFER_NOTE = (
    "fewer_candidates is replayed on three-candidate offer menus only. static_k is the exact mean over every "
    "k-candidate subset of each menu, so its numerators can be fractional and carry no Wilson interval; first_k keeps "
    "the first k candidates in recorded order (sweep batch order is not the production rank order); adaptive draws k "
    "candidates once the last L drawn candidates were all non-deliverable. A deliverable candidate is a grant under "
    "the enforce gate."
)
SCOPE_NOTE = (
    "A grant is a row with engine_accepted and balance_accepted true, the set the enforce gate grants: a "
    "simulator-measurable result at the balanced layer, never implemented or reachable and never gameplay "
    "usefulness. A call is not a grant. Every figure replays recorded rows; schema-valid is not engine-valid, "
    "engine-valid is not balanced, and balanced is not implemented or reachable."
)
POOLED_LABEL = (
    "every arm's rows in recorded_at order with state carried across arms, not independent; the bar is not applied"
)
BLIND_LABEL = (
    "a reference, not the candidate: the same prompt retried, paired with the next unconsumed recorded call on the "
    "same motif; on an independent stream it leaves calls per grant unchanged"
)
SUBSET_BASIS = "mean over C(3,k) subsets"
NO_MENU_REASON = "no 3-candidate offer menu on this arm; fewer candidates per offer is measurable on offer rows only"

SKIP_GRID = (("n2", 2, None), ("n3", 3, None), ("n5", 5, None), ("n3_probe5", 3, 5))
FEWER_VARIANTS = ("static_k1", "static_k2", "first_k1", "first_k2", "adaptive_l3_k1")
ADAPTIVE_LAST, ADAPTIVE_K = 3, 1

Number = int | float | Fraction
Cell = dict[str, Any]


def _verdict(row: Row) -> str:
    """The balance verdict of a parsed, engine-accepted row; ``not_recorded`` when none was judged."""
    if is_true(row, "balance_accepted"):
        return GRANT
    if is_true(row, "balance_dominant"):
        return DOMINANT
    if is_true(row, "balance_harmful"):
        return HARMFUL
    return NOT_RECORDED


def outcome(row: Row) -> str:
    """One call's outcome, one of ``OUTCOMES``; a verdict that was not judged is ``not_recorded``."""
    if not received(row):
        return NO_REPLY
    if not judged(row):
        return NOT_RECORDED
    parse_ok, engine = row.get("parse_ok"), row.get("engine_accepted")
    if parse_ok is False:
        return UNPARSED
    if engine is False:
        return ENGINE_REJECTED
    return _verdict(row) if parse_ok is True and engine is True else NOT_RECORDED


def ratio_block(numerator: Number, denominator: int, *, exact_basis: str | None = None) -> dict[str, Any]:
    """``numerator`` over ``denominator``; a Wilson interval only for a count (whole, 0..denominator, no basis)."""
    exact = Fraction(numerator)
    whole = exact.denominator == 1
    interval = None
    if whole and exact_basis is None and denominator > 0 and 0 <= exact <= denominator:
        interval = wilson_interval(int(exact), denominator)
    return {
        "numerator": int(exact) if whole else float(exact),
        "denominator": denominator,
        "rate": float(exact / denominator) if denominator else None,
        "wilson_95": interval,
        "exact_basis": exact_basis,
        "diagnostic": denominator < DIAGNOSTIC_SAMPLE_N,
    }


def _status(status: str, reason: str) -> dict[str, str]:
    return {"status": status, "reason": reason}


def render_block(measure: Mapping[str, Any]) -> str:
    """A measure as the report prints it: ``n/d``, then ``[lo, hi]`` and ``(diagnostic)`` where they apply."""
    if "status" in measure:
        return f"n/a ({str(measure['status']).replace('_', ' ')})"
    numerator = measure["numerator"]
    text = f"{numerator}" if isinstance(numerator, int) else f"{numerator:.2f}"
    text = f"{text}/{measure['denominator']}"
    interval = measure.get("wilson_95")
    if interval is not None:
        text += f" [{interval[0]:.3f}, {interval[1]:.3f}]"
    if measure.get("diagnostic"):
        text += " (diagnostic)"
    return text


def _per(calls: int, grants: int) -> float | None:
    return calls / grants if grants else None


def _grants(rows: Sequence[Row]) -> int:
    return count(rows, lambda row: outcome(row) == GRANT)


def _motif(row: Row) -> str:
    return str(row.get("motif_id"))


def skip_motif(rows: Sequence[Row], n: int, probe_every: int | None = None) -> Cell:
    """Replay "skip a motif after ``n`` straight dominant verdicts" over ``rows`` in call order."""
    if n < 1:
        msg = f"skip_motif: n must be at least 1, got {n}"
        raise ValueError(msg)
    if probe_every is not None and probe_every < 1:
        msg = f"skip_motif: probe_every must be at least 1, got {probe_every}"
        raise ValueError(msg)
    run: Counter[str] = Counter()
    eligible: Counter[str] = Counter()
    saved: Counter[str] = Counter()
    probes = 0
    for row in rows:
        motif, result = _motif(row), outcome(row)
        if run[motif] >= n:
            eligible[motif] += 1
            if probe_every is None or eligible[motif] % probe_every:
                saved[result] += 1
                continue
            probes += 1
        if result == GRANT:
            run[motif], eligible[motif] = 0, 0
        elif result == DOMINANT:
            run[motif] += 1
    skipped, grants, lost = sum(saved.values()), _grants(rows), saved[GRANT]
    return {
        "calls_saved": ratio_block(skipped, len(rows)),
        "grants_lost": ratio_block(lost, grants),
        "detail": {
            "n": n,
            "probe_every": probe_every,
            "probes": probes,
            "saved_dominant": saved[DOMINANT],
            "saved_other": skipped - saved[DOMINANT],
            "saved_by_outcome": {name: saved[name] for name in OUTCOMES},
            "grants_total": grants,
            "calls_per_grant_before": _per(len(rows), grants),
            "calls_per_grant_after": _per(len(rows) - skipped, grants - lost),
        },
    }


def _ceilings(rows: Sequence[Row]) -> dict[str, Any]:
    granting = {_motif(row) for row in rows if outcome(row) == GRANT}
    rejected = [row for row in rows if outcome(row) in VERDICT_REJECTED]
    grants = _grants(rows)

    def ceiling(gained: int) -> dict[str, Any]:
        return {"grants_gained": gained, "grants_total": grants + gained, "calls": len(rows), "label": CEILING_LABEL}

    return {
        "ceiling_a": ceiling(len(rejected)),
        "ceiling_b": ceiling(count(rejected, lambda row: _motif(row) in granting)),
    }


def _blind_pairs(rows: Sequence[Row]) -> dict[str, Any]:
    """Pair each verdict-rejected first attempt with the next unconsumed call on its motif, rows used once each."""
    outcomes = [outcome(row) for row in rows]
    pending: dict[str, deque[int]] = {}
    for index, row in enumerate(rows):
        pending.setdefault(_motif(row), deque()).append(index)
    consumed = [False] * len(rows)
    jobs = retries = unpaired = grants = 0
    for index, row in enumerate(rows):
        if consumed[index]:
            continue
        consumed[index] = True
        jobs += 1
        queue = pending[_motif(row)]
        while queue and consumed[queue[0]]:
            queue.popleft()
        if outcomes[index] == GRANT:
            grants += 1
        elif outcomes[index] in VERDICT_REJECTED:
            if not queue:
                unpaired += 1
                continue
            retry = queue.popleft()
            consumed[retry] = True
            retries += 1
            if outcomes[retry] == GRANT:
                grants += 1
    return {
        "jobs": jobs,
        "retries": retries,
        "unpaired_rejections": unpaired,
        "grants": grants,
        "grants_per_job": ratio_block(grants, jobs),
        "grants_per_call": ratio_block(grants, len(rows)),
        "calls_per_grant": _per(len(rows), grants),
        "label": BLIND_LABEL,
    }


def retry_cost(rows: Sequence[Row]) -> Cell:
    """One retry per verdict-rejected call: its exact cost, a blind-retry reference and the two ceilings."""
    added = count(rows, lambda row: outcome(row) in VERDICT_REJECTED)
    return {
        "calls_saved": ratio_block(-added, len(rows)),
        "grants_lost": ratio_block(0, _grants(rows)),
        "detail": {
            "calls_added": added,
            "blind_pairs": _blind_pairs(rows),
            **_ceilings(rows),
            "feedback_effect": _status(NOT_MEASURABLE, NOT_MEASURABLE_NOTE),
        },
    }


def _steer(rows: Sequence[Row]) -> Cell:
    not_measurable = _status(NOT_MEASURABLE, NOT_MEASURABLE_NOTE)
    return {"calls_saved": not_measurable, "grants_lost": dict(not_measurable), "detail": _ceilings(rows)}


class MalformedMenuError(ValueError):
    """The rows do not hold well-formed three-candidate offer menus (a recorded-data fault, not a code fault)."""


def _menu_key(row: Row) -> str | None:
    batch = row.get("batch")
    if batch is not None and not isinstance(batch, bool):
        return f"batch:{batch}"
    key = row.get("offer_key")
    return f"offer_key:{key}" if key else None


def _menus(rows: Sequence[Row]) -> list[list[bool]]:
    """Each menu's candidates as deliverable flags, menus in first-seen order, candidates in row order."""
    grouped: dict[str, list[bool]] = {}
    for row in rows:
        key = _menu_key(row)
        if key is not None:
            grouped.setdefault(key, []).append(outcome(row) == GRANT)
    if not grouped:
        msg = "fewer_candidates: no offer menu in these rows (no row carries a batch or an offer_key)"
        raise MalformedMenuError(msg)
    for key, flags in grouped.items():
        if len(flags) != MENU_SIZE:
            msg = f"fewer_candidates: menu {key} has {len(flags)} candidates; every menu needs exactly 3 candidates"
            raise MalformedMenuError(msg)
    return list(grouped.values())


def _offer_cell(menus: Sequence[list[bool]], dropped: int, kept: Number, after: Number, basis: str | None) -> Cell:
    deliverable = sum(sum(menu) for menu in menus)
    return {
        "calls_saved": ratio_block(dropped, MENU_SIZE * len(menus)),
        "grants_lost": ratio_block(Fraction(deliverable) - Fraction(kept), deliverable, exact_basis=basis),
        "detail": {
            "menus": len(menus),
            "deliverable_candidates": deliverable,
            "menus_with_deliverable_before": ratio_block(sum(any(menu) for menu in menus), len(menus)),
            "menus_with_deliverable_after": ratio_block(after, len(menus), exact_basis=basis),
        },
    }


def _truncated(menus: Sequence[list[bool]], drawn: Sequence[int]) -> Cell:
    kept = [menu[:size] for menu, size in zip(menus, drawn, strict=True)]
    dropped = MENU_SIZE * len(menus) - sum(drawn)
    return _offer_cell(menus, dropped, sum(sum(menu) for menu in kept), sum(any(menu) for menu in kept), None)


def _static(menus: Sequence[list[bool]], k: int) -> Cell:
    subsets = math.comb(MENU_SIZE, k)
    kept = sum((Fraction(sum(sum(s) for s in itertools.combinations(m, k)), subsets) for m in menus), Fraction(0))
    after = sum(
        (Fraction(sum(any(s) for s in itertools.combinations(m, k)), subsets) for m in menus),
        Fraction(0),
    )
    return _offer_cell(menus, (MENU_SIZE - k) * len(menus), kept, after, SUBSET_BASIS)


def _adaptive(menus: Sequence[list[bool]], k: int, last: int) -> Cell:
    history: deque[bool] = deque(maxlen=last)
    drawn: list[int] = []
    for menu in menus:
        size = k if len(history) == last and not any(history) else len(menu)
        drawn.append(size)
        history.extend(menu[:size])
    return _truncated(menus, drawn)


def fewer_candidates(rows: Sequence[Row], k: int, *, adaptive_last: int | None = None) -> dict[str, Cell]:
    """Draw ``k`` of each offer menu's three candidates: ``static_k``/``first_k``, or ``adaptive`` given ``L``."""
    if not 1 <= k < MENU_SIZE:
        msg = f"fewer_candidates: k must be 1 to {MENU_SIZE - 1}, got {k}"
        raise ValueError(msg)
    if adaptive_last is not None and adaptive_last < 1:
        msg = f"fewer_candidates: adaptive_last must be at least 1, got {adaptive_last}"
        raise ValueError(msg)
    menus = _menus(rows)
    if adaptive_last is not None:
        return {f"adaptive_l{adaptive_last}_k{k}": _adaptive(menus, k, adaptive_last)}
    return {f"static_k{k}": _static(menus, k), f"first_k{k}": _truncated(menus, [k] * len(menus))}


def _harsher_skill_win_rate(row: Row) -> float | None:
    """The skill win rate at the tier with the lowest baseline win rate; ``None`` when no tier records both."""
    tiers = row.get("balance_tiers")
    if not isinstance(tiers, list):
        return None
    pairs: list[tuple[float, float]] = []
    for tier in tiers:
        if isinstance(tier, Mapping):
            baseline, skill = number(tier.get("baseline_win_rate")), number(tier.get("skill_win_rate"))
            if baseline is not None and skill is not None:
                pairs.append((baseline, skill))
    return min(pairs)[1] if pairs else None


def _power_share(row: Row) -> float | None:
    total, budget = number(row.get("engine_power_total")), number(row.get("engine_budget"))
    if total is None or budget is None or budget <= 0:
        return None
    return total / budget


def _quartiles(values: Sequence[float]) -> dict[str, float | None]:
    if not values:
        return {"q1": None, "median": None, "q3": None}
    if len(values) == 1:
        return {"q1": values[0], "median": values[0], "q3": values[0]}
    q1, median, q3 = statistics.quantiles(values, n=4, method="inclusive")
    return {"q1": q1, "median": median, "q3": q3}


def _recorded(values: Sequence[float | None]) -> list[float]:
    return [value for value in values if value is not None]


def dominance_profile(rows: Sequence[Row]) -> dict[str, Any]:
    """Why the dominant rows are dominant: budget scaling, power against budget, delta and saturated win rates."""
    tally = Counter(outcome(row) for row in rows)
    dominant = [row for row in rows if outcome(row) == DOMINANT]
    scaled = _recorded([number(row.get("engine_scaled_by")) for row in dominant])
    shares = _recorded([_power_share(row) for row in dominant])
    deltas = _recorded([number(row.get("balance_delta")) for row in dominant])
    harsher = _recorded([_harsher_skill_win_rate(row) for row in dominant])
    by_motif: dict[str, dict[str, int]] = {}
    for row in sorted(rows, key=_motif):
        entry = by_motif.setdefault(_motif(row), {"calls": 0, DOMINANT: 0, GRANT: 0})
        entry["calls"] += 1
        result = outcome(row)
        if result in entry:
            entry[result] += 1
    return {
        "rows": len(rows),
        "outcomes": {name: tally[name] for name in OUTCOMES},
        "dominant": len(dominant),
        "unscaled": {
            **ratio_block(sum(value == 1.0 for value in scaled), len(scaled)),
            "not_recorded": len(dominant) - len(scaled),
        },
        "power_share_of_budget": {
            "median": statistics.median(shares) if shares else None,
            "rows": len(shares),
            "not_recorded": len(dominant) - len(shares),
        },
        "balance_delta": {**_quartiles(deltas), "rows": len(deltas), "not_recorded": len(dominant) - len(deltas)},
        "saturated": {
            **ratio_block(sum(value >= SATURATED_WIN_RATE for value in harsher), len(harsher)),
            "skill_win_rate_min": SATURATED_WIN_RATE,
            "not_recorded": len(dominant) - len(harsher),
        },
        "by_motif": by_motif,
    }


def _block(cell: Mapping[str, Any] | None, key: str) -> Mapping[str, Any] | None:
    """A cell's measure when it is a block with a rate; ``None`` for a status object or an absent cell."""
    if cell is None:
        return None
    value = cell.get(key)
    if not isinstance(value, Mapping) or "status" in value or value.get("rate") is None:
        return None
    return value


def _judge(cells: Mapping[str, Mapping[str, Any]], bar: Mapping[str, Any]) -> dict[str, Any]:
    arm = str(bar["threshold_arm"])
    clauses: dict[str, Any] = {}
    missing: list[str] = []
    saved = _block(cells.get(arm), "calls_saved")
    if saved is None:
        missing.append(f"calls_saved on {arm}")
    else:
        minimum = bar["calls_saved_min"]
        clauses["calls_saved"] = {
            "arm": arm,
            "numerator": saved["numerator"],
            "denominator": saved["denominator"],
            "rate": saved["rate"],
            "min": minimum,
            "holds": saved["rate"] >= minimum,
        }
    lost = _block(cells.get(arm), "grants_lost")
    if lost is None or lost.get("wilson_95") is None:
        missing.append(f"grants_lost on {arm}")
        lost = None
    else:
        maximum = bar["grants_lost_upper_95_max"]
        clauses["grants_lost"] = {
            "arm": arm,
            "numerator": lost["numerator"],
            "denominator": lost["denominator"],
            "upper_95": lost["wilson_95"][1],
            "max": maximum,
            "holds": lost["wilson_95"][1] <= maximum,
        }
    rates: dict[str, float] = {}
    for other in bar["not_worse_arms"]:
        other_lost = _block(cells.get(other), "grants_lost")
        if other_lost is None:
            missing.append(f"grants_lost on {other}")
        else:
            rates[str(other)] = other_lost["rate"]
    if lost is not None and len(rates) == len(bar["not_worse_arms"]):
        clauses["not_worse"] = {
            "threshold_rate": lost["rate"],
            "rates": rates,
            "holds": all(rate <= lost["rate"] for rate in rates.values()),
        }
    if missing:
        return {"clears": NOT_EVALUABLE, "clauses": clauses, "missing": missing}
    return {"clears": all(clause["holds"] for clause in clauses.values()), "clauses": clauses, "missing": []}


def apply_bar(measured: Mapping[str, Mapping[str, Mapping[str, Any]]], bar: Mapping[str, Any] = BAR) -> dict[str, Any]:
    """Each variant's clauses under ``bar``, and the one candidate that qualifies, or ``"none"``."""
    variants: dict[str, dict[str, Any]] = {}
    qualifying: list[str] = []
    for candidate, grid in measured.items():
        variants[candidate] = {variant: _judge(cells, bar) for variant, cells in grid.items()}
        if any(result["clears"] is True for result in variants[candidate].values()):
            qualifying.append(candidate)
    if len(qualifying) == 1:
        chosen = qualifying[0]
        reason = (
            f"{chosen} is the only candidate with a variant that clears every clause of {BAR_LABEL}; "
            "which variant to build is not chosen here"
        )
    elif qualifying:
        chosen = "none"
        reason = (
            f"{len(qualifying)} candidates qualify ({', '.join(qualifying)}); the bar ranks nothing, so it names none"
        )
    else:
        chosen = "none"
        reason = f"no candidate has a variant that clears every clause of {BAR_LABEL}"
    return {"candidate": chosen, "reason": reason, "qualifying": qualifying, "variants": variants}


def _stamp(row: Row) -> str:
    value = row.get("recorded_at") or row.get("created_at")
    return "" if value is None else str(value)


def _prepare(rows: Sequence[Row]) -> tuple[list[Row], dict[str, Any]]:
    """Final attempts only (when the key is present), in ``recorded_at`` else ``created_at`` order."""
    final = [row for row in rows if row.get("final_attempt", True) is not False]
    stamps = [_stamp(row) for row in final]
    in_order = all(first <= second for first, second in itertools.pairwise(stamps))
    ordered = final if in_order else sorted(final, key=_stamp)
    info = {
        "rows": len(ordered),
        "ordering": "as_recorded" if in_order else "sorted",
        "non_final_dropped": len(rows) - len(final),
    }
    return ordered, info


def _per_arm(
    prepared: Mapping[str, Sequence[Row]], pooled: Sequence[Row], replay: Callable[..., Cell]
) -> dict[str, Cell]:
    cells = {label: replay(rows) for label, rows in prepared.items()}
    pooled_cell = replay(pooled)
    pooled_cell["detail"]["stream"] = POOLED_LABEL
    return {**cells, POOLED: pooled_cell}


def _fewer_grid(prepared: Mapping[str, Sequence[Row]]) -> dict[str, dict[str, Cell]]:
    per_arm: dict[str, dict[str, Cell]] = {}
    for label, rows in prepared.items():
        reason = NO_MENU_REASON
        if any(_menu_key(row) is not None for row in rows):
            try:
                per_arm[label] = {
                    **fewer_candidates(rows, 1),
                    **fewer_candidates(rows, 2),
                    **fewer_candidates(rows, ADAPTIVE_K, adaptive_last=ADAPTIVE_LAST),
                }
                continue
            except MalformedMenuError as exc:
                reason = str(exc)
        status = _status(NOT_EVALUABLE, reason)
        per_arm[label] = {
            variant: {"calls_saved": status, "grants_lost": dict(status), "detail": {}} for variant in FEWER_VARIANTS
        }
    return {variant: {label: per_arm[label][variant] for label in prepared} for variant in FEWER_VARIANTS}


def measure(arms: Mapping[str, Sequence[Row]]) -> dict[str, Any]:
    """Every candidate on every arm, the dominance profile, the notes and the bar's outcome."""
    if not arms:
        msg = "measure: no arm given"
        raise ValueError(msg)
    prepared: dict[str, list[Row]] = {}
    arm_info: dict[str, dict[str, Any]] = {}
    for label, rows in arms.items():
        if label == POOLED:
            msg = f"measure: the arm label {POOLED!r} is reserved for the pooled stream"
            raise ValueError(msg)
        prepared[label], arm_info[label] = _prepare(rows)
        if not prepared[label]:
            msg = f"measure: arm {label} has no rows"
            raise ValueError(msg)
    pooled = sorted((row for rows in prepared.values() for row in rows), key=_stamp)
    measured = {
        "skip_motif": {
            name: _per_arm(prepared, pooled, functools.partial(skip_motif, n=n, probe_every=probe))
            for name, n, probe in SKIP_GRID
        },
        "fewer_candidates": _fewer_grid(prepared),
        "retry": {"blind_retry": _per_arm(prepared, pooled, retry_cost)},
        "steer": {"ceilings": {label: _steer(rows) for label, rows in prepared.items()}},
    }
    return {
        "schema_version": SCHEMA_VERSION,
        "bar": {"label": BAR_LABEL, **BAR, "note": BAR_NOTE},
        "arms": arm_info,
        "measured": measured,
        "profile": {label: dominance_profile(rows) for label, rows in prepared.items()},
        "notes": {
            "not_measurable": NOT_MEASURABLE_NOTE,
            "ceiling": CEILING_NOTE,
            "skip": SKIP_NOTE,
            "offer": OFFER_NOTE,
            "scope": SCOPE_NOTE,
        },
        "recommendation": apply_bar(measured),
    }


def _arm_paths(specs: Sequence[str]) -> dict[str, Path]:
    paths: dict[str, Path] = {}
    for spec in specs:
        label, sep, path = spec.partition("=")
        if not sep or not label or not path:
            msg = f"--rows takes LABEL=PATH, got {spec!r}"
            raise ValueError(msg)
        if label in paths:
            msg = f"--rows: the label {label!r} is given more than once"
            raise ValueError(msg)
        paths[label] = Path(path)
    return paths


def _load(paths: Mapping[str, Path]) -> dict[str, list[dict[str, Any]]]:
    loaded: dict[str, list[dict[str, Any]]] = {}
    for label, path in paths.items():
        if not path.exists():
            msg = f"spend: {path} does not exist"
            raise ValueError(msg)
        loaded[label] = read_rows(path)
        if not loaded[label]:
            msg = f"spend: {path} has no rows"
            raise ValueError(msg)
    return loaded


def _parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(
        prog="python -m isekai_oracle.invention.evaluation_spend",
        description="Replay four ways to stop spending model slots on balance_dominant calls (#862).",
    )
    parser.add_argument(
        "--rows",
        action="append",
        required=True,
        metavar="LABEL=PATH",
        help="a row file (sweep rows or a play export) under an arm label; repeat for each arm",
    )
    parser.add_argument("--out", type=Path, required=True, help="the one JSON file to write; its parent is created")
    return parser


def main(argv: Sequence[str] | None = None) -> int:
    """Write the measured results; 2 with a message on stderr, and no file written, when an input is unusable."""
    args = _parser().parse_args(argv)
    try:
        result = measure(_load(_arm_paths(args.rows)))
    except ValueError as exc:
        print(str(exc), file=sys.stderr)
        return 2
    out: Path = args.out
    out.parent.mkdir(parents=True, exist_ok=True)
    out.write_text(json.dumps(Scrubber().row(result), indent=2, ensure_ascii=False) + "\n", encoding="utf-8")
    rows = sum(info["rows"] for info in result["arms"].values())
    print(f"spend: {len(result['arms'])} arms, {rows} rows, recommendation {result['recommendation']['candidate']}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
