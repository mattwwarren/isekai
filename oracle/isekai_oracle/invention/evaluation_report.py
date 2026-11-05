"""The aggregate over evaluation rows, and the report a person reads (docs/evaluations/README.md, #659).

``aggregate`` turns any row file -- a sweep's rows, a re-judged capture, or a
play export -- into one plain JSON-serialisable dict, and ``render_markdown``
prints it. Every figure names its denominator, every rubric layer is reported
separately (schema-valid is not engine-valid, engine-valid is not balanced),
and a value a row does not carry is counted as ``not recorded``, never as 0.

No network, no database and no model client. The module is not import-free:
it reads a constant (``SKILL_MODEL_OPTIONS``) and, for the offer metrics, the
golden skill fixtures a row's ``existing_stems`` names (read-only file IO).

The offer window each batch is read against is the one its rows carry in
``batch_deadline_s``, stamped by the sweep. Rows without the stamp -- a play
export, or a sweep from before it -- are read against the aggregating
process's ``ORACLE_OFFER_DEADLINE_S``, so for those rows the aggregate depends
on the environment as well as the rows.

Which rows each figure is over:

- latency: ``transport_completed`` rows (a live endpoint answered), so a
  recorded or stubbed reply's near-zero time never enters it;
- finish reasons, token totals and tokens/s: ``transport_completed`` rows that
  carry the value; every other row is ``unrecorded``;
- each layer's ``evaluated``: rows whose reply was received and judged
  (generation schema), then those that parsed (engine), then those the engine
  accepted (simulation); ``of_all_calls`` is over every row;
- offer-level counts: rows with ``final_attempt`` true or absent.
"""

from __future__ import annotations

import json
import math
import statistics
from collections import Counter
from collections.abc import Callable, Iterable, Mapping, Sequence
from pathlib import Path
from typing import Any

from isekai_oracle.contract.common import EffectForm
from isekai_oracle.contract.validate import iter_fixtures, strip_underscore_keys
from isekai_oracle.core.config import settings
from isekai_oracle.invention.client import SKILL_MODEL_OPTIONS
from isekai_oracle.invention.evaluation import (
    EFFECT_FORMS,
    NOT_RECORDED,
    PLAY_EXPORT_SOURCE,
    SIMULATED_NOW,
    Scrubber,
)
from isekai_oracle.invention.evaluation_stats import Row
from isekai_oracle.invention.evaluation_stats import count as _count
from isekai_oracle.invention.evaluation_stats import engine_ok as _engine_ok
from isekai_oracle.invention.evaluation_stats import is_true as _is
from isekai_oracle.invention.evaluation_stats import judged as _judged
from isekai_oracle.invention.evaluation_stats import number as _number
from isekai_oracle.invention.evaluation_stats import parsed as _parsed
from isekai_oracle.invention.evaluation_stats import rate_block as _rate
from isekai_oracle.invention.evaluation_stats import received as _received
from isekai_oracle.invention.evaluation_traits import GRANTED_NA, UNMODELED_NA, traits_block
from isekai_oracle.invention.parse import strip_wrapper

BATCH_DEADLINE_S = "batch_deadline_s"

SCHEMA_VERSION = 1
DIAGNOSTIC_SAMPLE_N = 30
BALANCE_TIER_COUNT = 2
"""``service.balance_tiers`` names two tiers: where the skill was earned, and one deeper."""

DIAGNOSTIC_BANNER = (
    "**Diagnostic sample.** Fewer than 30 calls: every rate below is a diagnostic reading with a wide "
    "interval, not a representative benchmark and not a model ranking."
)
OFFER_LABEL = (
    "Offer mode is reproduced rather than driven: each batch is the offer path's candidate count of distinct "
    "motifs, chosen by a seeded hash ranking rather than the motif tracker, judged at the minimum balance tier "
    "and admitted through two offer-priority model slots. Tracker selection, the collection deadline's retire "
    "and demote rules and the link are not exercised; the deadline is only compared against."
)
OFFER_GATE_NOTE = (
    "enforce is the production default for ISEKAI_BALANCE_GATE (production refuses to start under record), so "
    "exhausted_enforce and deliverable_enforce describe play; record is a tuning mode, and exhausted_record and "
    "deliverable_record are what it would offer. distinct_deliverable, duplicate_pairs, name_collisions and "
    "near_duplicate_of_current are counted over the deliverable_record candidates."
)
MALFORMED_LABEL = (
    "malformed: either a truncated or refused partial from a ModelOutputError (a length cutoff or an in-client "
    "schema refusal) or a returned reply that did not parse; the model_call table stores both as malformed and "
    "cannot tell which, so these rows are labelled, not re-judged."
)
HEURISTIC_NOTE = (
    "Near-duplicate is a heuristic: two skills are near-duplicates when their effect signature (simple-effect "
    "targets and ops, chain and convert endpoints, aura, decay class) is equal or their casefolded names are "
    "equal. It makes no claim about whether players would perceive two skills as the same."
)
DEADLINE_NOTE = (
    "deadline_s is the window each batch's rows were stamped with (batch_deadline_s); rows without the stamp, "
    "such as a play export or a sweep from before it, are read against the aggregating process's "
    "ORACLE_OFFER_DEADLINE_S."
)
POWER_NOTE = (
    "engine_power_total is the post-scaling total, bounded by compute_budget(tier, lineage_depth) (engine_budget "
    "on each row): a reply that overspent was scaled down, so overshoot shows only in the share scaled below 1.0."
)
FLAVOR_CAP_NOTE = (
    "flavor_at_cap is len(flavor) >= SKILL_FLAVOR_MAX_LEN on a parsed reply, read before the validator truncates. "
    "The strict schema stops a longer flavor at the cap, so an at-cap length is not proof of a cut: an honest "
    "flavor of exactly that length counts too. A row without the key (an unparseable reply, a flavor that is not "
    "a string, or a row judged before #767) is not recorded, never zero."
)
SCHEMA_NOTE = (
    "LiveModelClient refuses a draft that violates the requested schema in-client (ModelOutputError), so a live "
    "schema violation is a no_usable_reply call outside this layer's evaluated count; of_all_calls is the rate "
    "over every call."
)
SIMULATOR_NOTE = (
    "Balance interprets only a simple effect on a stat the simulator models. Its when is evaluated per round "
    "when it reads only the modeled fields (hp_pct, mana_pct, exhaustion, target_will_pct, last_verbs) and some "
    "shipped bot holds it at the tier; any other when is unmodeled and applied always, and flags the verdict "
    "(RFC 0012 proposal D-NET, not yet in ARCHITECTURE.md). Duration is ignored, and chain, convert, aura and "
    "shape effects are never interpreted (a shape also flags the verdict unmodeled). The simulator reads "
    "damage_type only as the tag on a verb.strike.power effect against an enemy with a resist table, and the "
    "balance check's enemy resists nothing, so a typed effect scores as its untyped twin in the fight, but the "
    "budget prices it a rider surcharge and flags the verdict unmodeled with the name rider (RFC 0014 A1); typed "
    "effects are not implemented in the game until B4 #700, so implemented-or-reachable is not measured for "
    "types. A shape's damage_type is not read by the simulator and is not counted as a typed effect."
)
TYPED_EFFECTS_NOTE = (
    "A typed row carries at least one effect whose damage_type is a contract type (typed_effect_count above 0). "
    "Each layer's rate is over the rows that reached it with a recorded count; a row without one (a reply that did "
    "not parse, or a row judged before RFC 0012 A3) is not recorded, never zero. The generation layer judges "
    "against the offered schema only when the sweep ran with ISEKAI_TYPED_EFFECTS=true. A shape's damage_type is "
    "mandatory, so a shape is not a typed effect here: it counts toward neither typed_effect_count nor by_type, "
    "and its type is reported through its own facet, shape:<verb>:<damage_type>."
)
LATENCY_NOTE = "Nearest-rank percentiles over the seconds of transport_completed calls; p95 equals max when n < 20."
NOT_CLAIMED = (
    "Nothing here shows a skill is implemented, reachable in play, or useful in play: those layers are not measured.",
    "No dialogue quality and no injection safety claim: neither is checked mechanically here.",
    "A small sample is a diagnostic reading, not a ranking of models or prompts.",
    "Balance is the stat-level simulator's verdict at the tiers balance_tiers names for the crossing (the earned "
    "tier and one deeper, capped at the maximum difficulty tier, so a teaching skill at the cap is judged at a "
    "single tier 3). It evaluates a when only over the fields it models and only when some shipped bot holds it, "
    "applies every other when always, ignores duration, and never interprets chain, convert or aura effects.",
    "Production offer prompts carry the player's per-actor attribute profile and their existing skills; the sweep "
    "uses the untrained default profile plus --existing K golden fixture skills.",
    "A sweep makes one attempt per call with no retry, so no_usable_reply, exhaustion and deadline_hit are a "
    "lower bound on play, not a copy of it.",
    "Skill traits (typed, conditioned, drawback, unmodeled) are the simulator's reading of the generated document, a "
    "simulator-measurable result, not gameplay usefulness. The granted_in_play stratum is a proxy for "
    "implemented-or-reachable (granted to a player in play), not a measurement of it, and an offer menu pick exists "
    "only in play.",
)
COUNT_KEYS = (
    "requested",
    "completed",
    "schema_valid",
    "engine_accepted",
    "balance_accepted",
    "deliverable_record",
    "deliverable_enforce",
    "distinct_deliverable",
    "duplicate_pairs",
    "name_collisions",
)


def percentile(values: Sequence[float], pct: float) -> float | None:
    """Nearest-rank percentile, no interpolation; ``None`` for no values.

    With fewer than 20 values the 95th percentile's rank is the last one, so
    p95 equals the maximum there.
    """
    if not values:
        return None
    ordered = sorted(values)
    rank = max(1, math.ceil(pct / 100 * len(ordered)))
    return ordered[rank - 1]


def _effect_facet(effect: Mapping[str, Any]) -> str:
    form = str(effect.get("form", "simple"))
    if form == "simple":
        return f"simple:{effect.get('target')}:{effect.get('op')}"
    if form in {"chain", "convert"}:
        return f"{form}:{effect.get('from')}:{effect.get('to')}"
    if form == EffectForm.SHAPE.value:
        return f"{EffectForm.SHAPE.value}:{effect.get('verb')}:{effect.get('damage_type')}"
    return form


def skill_signature(document: Mapping[str, Any]) -> tuple[str, ...]:
    """What a skill does, not what it is called: its sorted effect facets and its decay class.

    Magnitudes, conditions, durations, name, flavor, id and provenance are left out.
    """
    effects = document.get("effects")
    facets = (
        {_effect_facet(effect) for effect in effects if isinstance(effect, Mapping)}
        if isinstance(effects, list)
        else set()
    )
    return (*sorted(facets), f"decay:{document.get('decay_class')}")


def _name(document: Mapping[str, Any]) -> str | None:
    name = document.get("name")
    return name.casefold() if isinstance(name, str) and name else None


def near_duplicate(first: Mapping[str, Any], second: Mapping[str, Any]) -> bool:
    """Equal signatures or equal casefolded names. A heuristic, with no score and no threshold."""
    name = _name(first)
    return skill_signature(first) == skill_signature(second) or (name is not None and name == _name(second))


def _no_usable_reply(row: Row) -> bool:
    return row.get("error_type") == "ModelOutputError" or (
        row.get("source") == PLAY_EXPORT_SOURCE and row.get("outcome") == "malformed"
    )


def _numbers(rows: Iterable[Row], key: str) -> list[float]:
    return [number for row in rows if (number := _number(row.get(key))) is not None]


def _spread(values: Sequence[float]) -> dict[str, Any]:
    if not values:
        return {"n": 0, "min": None, "median": None, "max": None}
    return {"n": len(values), "min": min(values), "median": statistics.median(values), "max": max(values)}


def _layer_rates(rows: Sequence[Row]) -> dict[str, dict[str, Any]]:
    """Every rubric layer's rate over one stratum of rows."""
    judged = [row for row in rows if _judged(row)]
    parsed = _parsed(rows)
    accepted = _engine_ok(rows)
    calls = len(rows)
    return {
        "generation_schema": _rate(
            _count(judged, lambda row: _is(row, "generation_schema_valid")), len(judged), calls
        ),
        "engine": _rate(len(accepted), len(parsed), calls),
        "simulation": _rate(_count(accepted, lambda row: _is(row, "balance_accepted")), len(accepted), calls),
        "dominant_rate": _rate(_count(accepted, lambda row: _is(row, "balance_dominant")), len(accepted), calls),
        "harmful_rate": _rate(_count(accepted, lambda row: _is(row, "balance_harmful")), len(accepted), calls),
    }


def _by_motif(rows: Sequence[Row]) -> dict[str, list[Row]]:
    grouped: dict[str, list[Row]] = {}
    for row in rows:
        grouped.setdefault(str(row.get("motif_id") or NOT_RECORDED), []).append(row)
    return dict(sorted(grouped.items()))


def _strata(rows: Sequence[Row]) -> dict[str, dict[str, Any]]:
    """Each layer as ``{"overall": rate, "per_motif": {motif: rate}}``."""
    overall = _layer_rates(rows)
    per_motif = {motif: _layer_rates(motif_rows) for motif, motif_rows in _by_motif(rows).items()}
    return {
        layer: {"overall": rate, "per_motif": {motif: rates[layer] for motif, rates in per_motif.items()}}
        for layer, rate in overall.items()
    }


def _input_block(rows: Sequence[Row], label: str | None) -> dict[str, Any]:
    """The conditions this sample was taken under, read off the rows (R30)."""
    caps: Counter[str] = Counter()
    for row in rows:
        options = row.get("request_options")
        cap = options.get("max_tokens") if isinstance(options, Mapping) else None
        caps[str(cap) if cap is not None else NOT_RECORDED] += 1
    phases = Counter(str(row.get("phase") or NOT_RECORDED) for row in rows)
    names: dict[str, list[str]] = {}
    for row in rows:
        if row.get("case"):
            names.setdefault(str(row["case"]), []).append(str(row.get("phase") or NOT_RECORDED))
    production = SKILL_MODEL_OPTIONS["max_tokens"]
    widened = _count(rows, lambda row: row.get("widening") is not None)
    recorded_caps = {cap for cap in caps if cap != NOT_RECORDED}
    return {
        "rows": len(rows),
        "motifs": sorted({str(row["motif_id"]) for row in rows if row.get("motif_id")}),
        "label": label,
        "request_max_tokens": dict(caps),
        "phases": dict(phases),
        "widened_rows": widened,
        "duplicate_case_names": {
            name: {"count": len(seen), "phases": seen} for name, seen in names.items() if len(seen) > 1
        },
        "production_max_tokens": production,
        "differs_from_production": bool(recorded_caps - {str(production)}) or widened > 0,
    }


def _evidence(rows: Sequence[Row]) -> dict[str, Any]:
    skipped = [row for row in rows if row.get("rejudge_skipped")]
    return {
        "calls": len(rows),
        "motifs": len(_by_motif(rows)) if rows else 0,
        "diagnostic_sample": len(rows) < DIAGNOSTIC_SAMPLE_N,
        "diagnostic_threshold": DIAGNOSTIC_SAMPLE_N,
        "sources": dict(Counter(str(row.get("source") or "harness") for row in rows)),
        "client_kinds": dict(Counter(str(row.get("client_kind") or NOT_RECORDED) for row in rows)),
        "models": dict(Counter(str(row.get("model") or NOT_RECORDED) for row in rows)),
        "temperatures": dict(Counter(str(row.get("temperature", NOT_RECORDED)) for row in rows)),
        "balance_sources": dict(Counter(str(row.get("balance_source") or NOT_RECORDED) for row in rows)),
        "not_judged": _count(rows, lambda row: _received(row) and bool(row.get("rejudge_skipped"))),
        "rejudge_skipped": dict(Counter(str(row["rejudge_skipped"]) for row in skipped)),
    }


def _transport(rows: Sequence[Row]) -> dict[str, Any]:
    completed = [row for row in rows if _is(row, "transport_completed")]
    with_reason = [row for row in completed if row.get("finish_reason") is not None]
    with_usage = [row for row in completed if isinstance(row.get("usage"), Mapping) and row.get("usage")]
    rates = [
        rate
        for row in completed
        if isinstance(row.get("completion_tokens"), int)
        and (rate := _number(row.get("tokens_per_second"))) is not None
    ]
    no_reply = [row for row in rows if not _received(row)]
    unusable = _count(no_reply, _no_usable_reply)
    return {
        "calls": len(rows),
        "transport_completed": len(completed),
        "reply_received": len(rows) - len(no_reply),
        "timed_out": _count(rows, lambda row: _is(row, "timed_out")),
        "no_reply": {
            "count": len(no_reply),
            "no_usable_reply": unusable,
            "transport_failure": len(no_reply) - unusable,
        },
        "finish_reasons": {
            "counts": dict(Counter(str(row["finish_reason"]) for row in with_reason)),
            "n": len(with_reason),
            "unrecorded": len(rows) - len(with_reason),
        },
        "tokens": {
            "n": len(with_usage),
            "prompt_tokens": sum(int(row["usage"].get("prompt_tokens") or 0) for row in with_usage),
            "completion_tokens": sum(int(row["usage"].get("completion_tokens") or 0) for row in with_usage),
            "unrecorded": len(rows) - len(with_usage),
        },
        "tokens_per_second": _spread(rates) | {"unrecorded": len(rows) - len(rates)},
    }


def _rejected_by_code(rows: Sequence[Row]) -> dict[str, int]:
    codes: Counter[str] = Counter()
    for row in _parsed(rows):
        errors = row.get("engine_errors")
        if row.get("engine_accepted") is False and isinstance(errors, Mapping):
            codes.update(str(code) for code in errors)
    return dict(codes)


def _engine(rows: Sequence[Row], strata: Mapping[str, Any]) -> dict[str, Any]:
    accepted = _engine_ok(rows)
    scaled = _numbers(accepted, "engine_scaled_by")
    below = sum(1 for value in scaled if value < 1.0)
    recorded = [row for row in _parsed(rows) if isinstance(row.get("flavor_at_cap"), bool)]
    return {
        **strata["engine"],
        "parse_failed": _count(rows, lambda row: _judged(row) and row.get("parse_ok") is False),
        "flavor_at_cap": _rate(_count(recorded, lambda row: _is(row, "flavor_at_cap")), len(recorded), len(rows)),
        "power_total": _spread(_numbers(accepted, "engine_power_total")),
        "power_total_per_motif": {
            motif: _spread(_numbers(_engine_ok(motif_rows), "engine_power_total"))
            for motif, motif_rows in _by_motif(rows).items()
        },
        "scaled_by": {
            "n": len(scaled),
            "below_one": below,
            "share_below_one": below / len(scaled) if scaled else None,
            "min": min(scaled) if scaled else None,
            "median": statistics.median(scaled) if scaled else None,
        },
        "rejected_by_code": _rejected_by_code(rows),
        "budget_note": POWER_NOTE,
    }


def _tier_codes(rows: Sequence[Row]) -> dict[str, dict[str, int]]:
    earned: Counter[str] = Counter()
    deeper: Counter[str] = Counter()
    for row in _engine_ok(rows):
        codes = row.get("balance_tier_codes")
        if isinstance(codes, list) and len(codes) == BALANCE_TIER_COUNT:
            earned[str(codes[0])] += 1
            deeper[str(codes[1])] += 1
    return {"earned_tier": dict(earned), "deeper_tier": dict(deeper)}


def _simulation(rows: Sequence[Row], strata: Mapping[str, Any]) -> dict[str, Any]:
    accepted = _engine_ok(rows)
    return {
        **strata["simulation"],
        "dominant_rate": strata["dominant_rate"],
        "harmful_rate": strata["harmful_rate"],
        "inert_passes": _count(accepted, lambda row: _is(row, "balance_inert_pass")),
        "tier_codes": _tier_codes(rows),
        "delta": _spread(_numbers(accepted, "balance_delta")),
        "basis": sorted({str(row.get("balance_source") or NOT_RECORDED) for row in accepted}),
    }


def _effect_forms(rows: Sequence[Row]) -> dict[str, Any]:
    parsed = _parsed(rows)
    by_form: Counter[str] = Counter()
    with_form: Counter[str] = Counter()
    for row in parsed:
        counts = row.get("form_counts")
        if isinstance(counts, Mapping):
            by_form.update({str(form): int(count) for form, count in counts.items()})
            with_form.update(str(form) for form, count in counts.items() if count)
    accepted = _engine_ok(rows)
    seen = sum(int(row.get("effect_count") or 0) for row in accepted)
    interpreted = sum(int(row.get("balance_effects_interpreted") or 0) for row in accepted)
    form_ignored = sum(int(row.get("balance_effects_form_ignored") or 0) for row in accepted)
    return {
        "effects_by_form": {form: by_form[form] for form in EFFECT_FORMS if by_form[form]},
        "rows_with_form": {form: with_form[form] for form in EFFECT_FORMS if with_form[form]},
        "balance_effects_seen": seen,
        "balance_interpreted": interpreted,
        # Legacy key: interpreted effects carrying a when, kept with its pre-A5 meaning.
        "balance_condition_ignored": sum(int(row.get("balance_effects_condition_ignored") or 0) for row in accepted),
        "balance_condition_unmodeled": sum(
            int(row.get("balance_effects_condition_unmodeled") or 0) for row in accepted
        ),
        "balance_form_ignored": form_ignored,
        "balance_not_interpreted": seen - interpreted - form_ignored,
        "simulator": SIMULATOR_NOTE,
    }


def _typed_recorded(row: Row) -> bool:
    return _number(row.get("typed_effect_count")) is not None


def _typed(row: Row) -> bool:
    return (_number(row.get("typed_effect_count")) or 0.0) > 0


def _typed_layer_rates(rows: Sequence[Row]) -> dict[str, dict[str, Any]]:
    """Per layer, the share of the rows it evaluated (with a recorded count) that carry a typed effect."""
    calls = len(rows)
    evaluated = {
        "generation_schema": [row for row in rows if _judged(row) and _typed_recorded(row)],
        "engine": [row for row in _parsed(rows) if _typed_recorded(row)],
        "simulation": [row for row in _engine_ok(rows) if _typed_recorded(row)],
    }
    return {
        layer: _rate(_count(layer_rows, _typed), len(layer_rows), calls) for layer, layer_rows in evaluated.items()
    }


def _typed_effects(rows: Sequence[Row]) -> dict[str, Any]:
    """RFC 0012 A3: the typed-effect rate at each rubric layer, overall and per motif, and the count by type."""
    overall = _typed_layer_rates(rows)
    per_motif = {motif: _typed_layer_rates(motif_rows) for motif, motif_rows in _by_motif(rows).items()}
    by_type: Counter[str] = Counter()
    for row in _parsed(rows):
        types = row.get("typed_effect_types")
        if isinstance(types, Mapping):
            by_type.update({str(kind): int(count) for kind, count in types.items()})
    return {
        **{
            layer: {"overall": rate, "per_motif": {motif: rates[layer] for motif, rates in per_motif.items()}}
            for layer, rate in overall.items()
        },
        "not_recorded": _count(rows, lambda row: _judged(row) and not _typed_recorded(row)),
        "by_type": dict(by_type),
        "note": TYPED_EFFECTS_NOTE,
    }


def _latency_block(rows: Sequence[Row]) -> dict[str, Any]:
    values = _numbers((row for row in rows if _is(row, "transport_completed")), "seconds")
    return {
        "n": len(values),
        "p50": percentile(values, 50),
        "p90": percentile(values, 90),
        "p95": percentile(values, 95),
        "max": max(values) if values else None,
    }


def _latency(rows: Sequence[Row]) -> dict[str, Any]:
    return {
        "overall": _latency_block(rows),
        "per_motif": {motif: _latency_block(motif_rows) for motif, motif_rows in _by_motif(rows).items()},
        "note": LATENCY_NOTE,
    }


def _document(response: object) -> dict[str, Any] | None:
    """The skill document a stored reply carries, read the way the judge reads it, or ``None``."""
    if not isinstance(response, str):
        return None
    try:
        parsed = json.loads(strip_wrapper(response))
    except ValueError:
        return None
    return parsed if isinstance(parsed, dict) else None


def _current_signatures(stems: Iterable[str]) -> set[tuple[str, ...]]:
    wanted = set(stems)
    signatures: set[tuple[str, ...]] = set()
    for path in iter_fixtures("skill", "valid"):
        if path.stem in wanted:
            document = strip_underscore_keys(json.loads(path.read_text(encoding="utf-8")))
            if isinstance(document, dict):
                signatures.add(skill_signature(document))
    return signatures


def _pairs(
    documents: Sequence[Mapping[str, Any]], same: Callable[[Mapping[str, Any], Mapping[str, Any]], bool]
) -> int:
    return sum(1 for i, first in enumerate(documents) for second in documents[i + 1 :] if same(first, second))


def _distinct(documents: Sequence[Mapping[str, Any]]) -> int:
    kept: list[Mapping[str, Any]] = []
    for document in documents:
        if not any(near_duplicate(document, other) for other in kept):
            kept.append(document)
    return len(kept)


def _same_name(first: Mapping[str, Any], second: Mapping[str, Any]) -> bool:
    name = _name(first)
    return name is not None and name == _name(second)


def _near_current(rows: Sequence[Row], documents: Sequence[Mapping[str, Any]]) -> int | str:
    stems = next((row["existing_stems"] for row in rows if isinstance(row.get("existing_stems"), list)), None)
    if stems is None:
        return NOT_RECORDED
    current = _current_signatures(str(stem) for stem in stems)
    return sum(1 for document in documents if skill_signature(document) in current)


def _batch_timing(rows: Sequence[Row]) -> dict[str, Any]:
    wall = next((value for row in rows if (value := _number(row.get("batch_wall_s"))) is not None), None)
    stamped = next((value for row in rows if (value := _number(row.get(BATCH_DEADLINE_S))) is not None), None)
    deadline = stamped if stamped is not None else settings.oracle_offer_deadline_s
    resumed = any(_is(row, "batch_resumed") for row in rows)
    return {
        "batch_wall_s": wall,
        "batch_resumed": resumed,
        "deadline_s": deadline,
        "deadline_stamped": stamped is not None,
        "deadline_hit": wall > deadline if wall is not None and not resumed else None,
    }


def _window(windows: Sequence[float]) -> float | list[float]:
    """One window as a float, several as their sorted list; none falls back to this process's setting."""
    if not windows:
        return settings.oracle_offer_deadline_s
    return windows[0] if len(windows) == 1 else list(windows)


def _batch_metrics(offer_key: str, rows: Sequence[Row]) -> dict[str, Any]:
    """One offer's candidates. Only final attempts count (R36); deliverable means a parseable accepted reply."""
    final = [row for row in rows if row.get("final_attempt", True) is not False]
    engine_ok = [row for row in final if _judged(row) and _is(row, "engine_accepted")]
    documents = [doc for row in engine_ok if (doc := _document(row.get("response"))) is not None]
    enforce = [row for row in engine_ok if _is(row, "balance_accepted") and _document(row.get("response")) is not None]
    return {
        "offer_key": offer_key,
        "batch": rows[0].get("batch"),
        "requested": len(final),
        "completed": _count(final, _received),
        "schema_valid": _count(final, lambda row: _judged(row) and _is(row, "generation_schema_valid")),
        "engine_accepted": len(engine_ok),
        "balance_accepted": _count(engine_ok, lambda row: _is(row, "balance_accepted")),
        "deliverable_record": len(documents),
        "deliverable_enforce": len(enforce),
        "distinct_deliverable": _distinct(documents),
        "duplicate_pairs": _pairs(documents, near_duplicate),
        "name_collisions": _pairs(documents, _same_name),
        "near_duplicate_of_current": _near_current(rows, documents),
        "exhausted_record": not documents,
        "exhausted_enforce": not enforce,
        **_batch_timing(rows),
    }


def offer_metrics(rows: Sequence[Row]) -> dict[str, Any]:
    """Offer-level outcomes per batch, then summed and averaged; read off rows only, never ``Skill`` objects.

    A batch is the rows sharing an ``offer_key``. A candidate's signature comes
    from re-parsing its stored ``response``; the current skills are the golden
    fixtures its rows' ``existing_stems`` name (``not recorded`` when absent,
    as in a play export, never 0).
    """
    grouped: dict[str, list[Row]] = {}
    for row in rows:
        if row.get("offer_key"):
            grouped.setdefault(str(row["offer_key"]), []).append(row)
    metrics: dict[str, Any] = {"label": OFFER_LABEL, "gate_note": OFFER_GATE_NOTE, "heuristic": HEURISTIC_NOTE}
    per_batch = [_batch_metrics(key, batch_rows) for key, batch_rows in grouped.items()]
    metrics["batches"] = len(per_batch)
    if not per_batch:
        return metrics
    totals = {key: sum(int(batch[key]) for batch in per_batch) for key in COUNT_KEYS}
    near = [batch["near_duplicate_of_current"] for batch in per_batch]
    timed = [batch for batch in per_batch if batch["deadline_hit"] is not None]
    # Every window a batch ran under (stamped) or was read against (timed, on the fallback), so a
    # rows file mixing windows is never reported against one it did not run under.
    windows = sorted(
        {
            float(batch["deadline_s"])
            for batch in per_batch
            if batch["deadline_stamped"] or batch["deadline_hit"] is not None
        }
    )
    metrics.update(
        {
            "totals": totals,
            "per_batch_mean": {key: totals[key] / len(per_batch) for key in COUNT_KEYS},
            "exhausted_record": sum(1 for batch in per_batch if batch["exhausted_record"]),
            "exhausted_enforce": sum(1 for batch in per_batch if batch["exhausted_enforce"]),
            "near_duplicate_of_current": (NOT_RECORDED if NOT_RECORDED in near else sum(int(value) for value in near)),
            "deadline_s": _window(windows),
            "deadline_unstamped": sum(1 for batch in per_batch if not batch["deadline_stamped"]),
            "batch_wall_s": _spread([float(batch["batch_wall_s"]) for batch in timed]),
            "deadline_hit": sum(1 for batch in timed if batch["deadline_hit"]) if timed else NOT_RECORDED,
            "resumed_batches": sum(1 for batch in per_batch if batch["batch_resumed"]),
            "per_batch": per_batch,
        }
    )
    return metrics


def _play_export(rows: Sequence[Row]) -> dict[str, Any] | None:
    exported = [row for row in rows if row.get("source") == PLAY_EXPORT_SOURCE]
    if not exported:
        return None
    return {
        "rows": len(exported),
        "final_attempt_rows": _count(exported, lambda row: _is(row, "final_attempt")),
        "kinds": dict(Counter(str(row.get("kind") or NOT_RECORDED) for row in exported)),
        "outcomes": dict(Counter(str(row.get("outcome") or NOT_RECORDED) for row in exported)),
        "balance_sources": dict(Counter(str(row.get("balance_source") or NOT_RECORDED) for row in exported)),
        "malformed": {
            "count": _count(exported, lambda row: row.get("outcome") == "malformed"),
            "label": MALFORMED_LABEL,
        },
    }


def aggregate(rows: Sequence[Row], *, input_label: str | None = None) -> dict[str, Any]:
    """Every rubric layer over ``rows``, overall and per motif, as one JSON-serialisable dict."""
    strata = _strata(rows)
    return {
        "schema_version": SCHEMA_VERSION,
        "input": _input_block(rows, input_label),
        "evidence": _evidence(rows),
        "transport": _transport(rows),
        "generation_schema": {
            **strata["generation_schema"],
            "no_usable_reply": _count(rows, _no_usable_reply),
            "note": SCHEMA_NOTE,
        },
        "engine": _engine(rows, strata),
        "simulation": _simulation(rows, strata),
        "effect_forms": _effect_forms(rows),
        "typed_effects": _typed_effects(rows),
        "traits": traits_block(rows),
        "latency": _latency(rows),
        "offer": offer_metrics(rows),
        "play_export": _play_export(rows),
        "not_claimed": list(NOT_CLAIMED),
    }


def _fmt(value: object) -> str:
    if value is None:
        return NOT_RECORDED
    if isinstance(value, float):
        return f"{value:.4g}"
    return str(value)


def _rate_line(label: str, rate: Mapping[str, Any]) -> str:
    interval = rate.get("wilson_95")
    bounds = f" (95% CI {_fmt(interval[0])}-{_fmt(interval[1])})" if interval else ""
    every = rate["of_all_calls"]
    return (
        f"- {label}: {rate['passed']}/{rate['evaluated']} evaluated, rate {_fmt(rate['rate'])}{bounds}; "
        f"{every['passed']}/{every['calls']} of all calls"
    )


def _layer_lines(block: Mapping[str, Any]) -> list[str]:
    lines = [_rate_line("overall", block["overall"])]
    lines.extend(_rate_line(motif, rate) for motif, rate in block["per_motif"].items())
    return lines


def _counts_line(label: str, counts: Mapping[str, Any]) -> str:
    if not counts:
        return f"- {label}: none"
    return f"- {label}: " + ", ".join(f"{key} {_fmt(value)}" for key, value in counts.items())


def _spread_line(label: str, spread: Mapping[str, Any]) -> str:
    return (
        f"- {label}: n {spread['n']}, min {_fmt(spread['min'])}, median {_fmt(spread['median'])}, "
        f"max {_fmt(spread['max'])}"
    )


def _headline(agg: Mapping[str, Any]) -> list[str]:
    evidence, block = agg["evidence"], agg["input"]
    sources = set(evidence["sources"])
    if PLAY_EXPORT_SOURCE in sources:
        basis = "scored from a play export"
    elif SIMULATED_NOW in evidence["balance_sources"]:
        basis = "re-judged from a recorded capture"
    else:
        basis = "judged as run"
    size = "diagnostic sample" if evidence["diagnostic_sample"] else "sample"
    lines = [
        "# Invention sweep report",
        "",
        f"{basis}; {evidence['motifs']} motifs, {evidence['calls']} calls, {size}.",
    ]
    if evidence["diagnostic_sample"]:
        lines += ["", DIAGNOSTIC_BANNER]
    if block["differs_from_production"]:
        label = block["label"] or "recorded harness"
        lines += [
            "",
            f"This sample reflects the {label} conditions, not the production prompt or cap "
            f"({block['production_max_tokens']}).",
        ]
    return lines


def _input_lines(agg: Mapping[str, Any]) -> list[str]:
    block, evidence = agg["input"], agg["evidence"]
    return [
        "## Input",
        "",
        f"- rows: {block['rows']}; motifs: {', '.join(block['motifs']) or 'none'}",
        f"- label: {_fmt(block['label'])}",
        _counts_line("request max_tokens", block["request_max_tokens"]),
        f"- production max_tokens: {block['production_max_tokens']}",
        _counts_line("phases", block["phases"]),
        f"- rows carrying a harness-only widening: {block['widened_rows']}",
        _counts_line(
            "duplicate case names",
            {
                name: f"x{seen['count']} ({', '.join(seen['phases'])})"
                for name, seen in block["duplicate_case_names"].items()
            },
        ),
        "",
        "## Evidence",
        "",
        _counts_line("sources", evidence["sources"]),
        _counts_line("client kinds", evidence["client_kinds"]),
        _counts_line("models (exact id)", evidence["models"]),
        _counts_line("temperatures", evidence["temperatures"]),
        _counts_line("balance verdict source", evidence["balance_sources"]),
        f"- received but not judged: {evidence['not_judged']}",
        _counts_line("re-judge skipped", evidence["rejudge_skipped"]),
        "- sampling variance is the model's, unseeded; temperature is recorded per row",
    ]


def _checklist_lines() -> list[str]:
    return [
        "## Capture checklist",
        "",
        "Each row in the rows file carries: prompt hash, exact model id, endpoint (`<lm-studio-host>`), request "
        "options, schema (`skill_draft`; its version is the prompt hash, D-SCHEMA), response or error, finish reason, "
        "usage, wall-clock duration and the per-layer verdicts. The prompt text is not recorded; a value a row lacks "
        "is printed `not recorded`.",
    ]


def _transport_lines(agg: Mapping[str, Any]) -> list[str]:
    transport = agg["transport"]
    reasons, tokens = transport["finish_reasons"], transport["tokens"]
    no_reply = transport["no_reply"]
    return [
        "## Transport",
        "",
        f"- calls: {transport['calls']}; transport completed: {transport['transport_completed']}; "
        f"reply received: {transport['reply_received']}; timed out: {transport['timed_out']}",
        f"- no reply: {no_reply['count']} (no usable reply {no_reply['no_usable_reply']}, "
        f"transport failure {no_reply['transport_failure']})",
        _counts_line(f"finish reasons (n {reasons['n']}, unrecorded {reasons['unrecorded']})", reasons["counts"]),
        f"- tokens over {tokens['n']} calls (unrecorded {tokens['unrecorded']}): prompt {tokens['prompt_tokens']}, "
        f"completion {tokens['completion_tokens']}",
        _spread_line(
            f"tokens/s (unrecorded {transport['tokens_per_second']['unrecorded']})", transport["tokens_per_second"]
        ),
    ]


def _layer_sections(agg: Mapping[str, Any]) -> list[str]:
    schema, engine = agg["generation_schema"], agg["engine"]
    return [
        "## Generation schema",
        "",
        *_layer_lines(schema),
        f"- no usable reply (outside evaluated): {schema['no_usable_reply']}",
        f"- {SCHEMA_NOTE}",
        "",
        "## Engine contract",
        "",
        *_layer_lines(engine),
        f"- parse failed: {engine['parse_failed']}",
        _rate_line("flavor at the cap (a possible cut-off)", engine["flavor_at_cap"]),
        f"- {FLAVOR_CAP_NOTE}",
        _spread_line("engine power total over accepted rows", engine["power_total"]),
        f"- {POWER_NOTE}",
        f"- scaled below 1.0: {engine['scaled_by']['below_one']} of {engine['scaled_by']['n']} accepted "
        f"(share {_fmt(engine['scaled_by']['share_below_one'])}, min {_fmt(engine['scaled_by']['min'])})",
        _counts_line("rejected by code", engine["rejected_by_code"]),
    ]


def _simulation_lines(agg: Mapping[str, Any]) -> list[str]:
    simulation = agg["simulation"]
    tiers = simulation["tier_codes"]
    return [
        "## Simulation (balance)",
        "",
        *_layer_lines(simulation),
        _rate_line("balance_dominant (harsher-tier verdict)", simulation["dominant_rate"]["overall"]),
        _rate_line("balance_harmful (harsher-tier verdict)", simulation["harmful_rate"]["overall"]),
        f"- accepted with a delta of exactly 0.0 at every tier (inert): {simulation['inert_passes']}",
        _spread_line("balance delta (harsher tier)", simulation["delta"]),
        _counts_line("earned tier codes", tiers["earned_tier"]),
        _counts_line("deeper tier codes", tiers["deeper_tier"]),
        f"- verdict basis: {', '.join(simulation['basis']) or NOT_RECORDED}",
    ]


def _form_lines(agg: Mapping[str, Any]) -> list[str]:
    forms = agg["effect_forms"]
    return [
        "## Effect forms",
        "",
        _counts_line("effects by form", forms["effects_by_form"]),
        _counts_line("rows using each form", forms["rows_with_form"]),
        f"- effects on balance-evaluated rows: {forms['balance_effects_seen']}; interpreted "
        f"{forms['balance_interpreted']} (condition carried on {forms['balance_condition_ignored']}, unmodeled and "
        f"applied always on {forms['balance_condition_unmodeled']}), form ignored "
        f"{forms['balance_form_ignored']}, not interpreted {forms['balance_not_interpreted']}",
        f"- {SIMULATOR_NOTE}",
    ]


def _typed_lines(agg: Mapping[str, Any]) -> list[str]:
    typed = agg["typed_effects"]
    lines = ["## Typed effects", ""]
    for layer, label in (
        ("generation_schema", "generation schema"),
        ("engine", "engine"),
        ("simulation", "simulation"),
    ):
        lines.append(_rate_line(f"{label}, typed share", typed[layer]["overall"]))
        lines.extend(_rate_line(f"{label}, {motif}", rate) for motif, rate in typed[layer]["per_motif"].items())
    return [
        *lines,
        f"- not recorded: {typed['not_recorded']}",
        _counts_line("effects by type", typed["by_type"]),
        f"- {typed['note']}",
    ]


TRAIT_NAMES = ("typed", "conditioned", "drawback", "unmodeled")
STRATUM_LABELS = (
    ("schema_valid", "schema-valid"),
    ("engine_valid", "engine-valid"),
    ("balanced", "balanced"),
    ("balanced_non_inert", "balanced and non-inert"),
)


def _share_line(label: str, share: Mapping[str, Any]) -> str:
    interval = share.get("wilson_95")
    bounds = f" (95% CI {_fmt(interval[0])}-{_fmt(interval[1])})" if interval else ""
    return f"- {label}: {share['passed']}/{share['evaluated']} evaluated, rate {_fmt(share['rate'])}{bounds}"


def _trait_line(label: str, trait: Mapping[str, Any] | None) -> str:
    if trait is None:
        return f"- {label}: {UNMODELED_NA}"
    return f"{_rate_line(label, trait)}; not recorded {trait['not_recorded']}"


def _strata_lines(strata: Mapping[str, Any]) -> list[str]:
    lines: list[str] = []
    for key, label in STRATUM_LABELS:
        stratum = strata[key]
        lines.append(f"- {label} stratum: {stratum['rows']} rows")
        lines.extend(_trait_line(f"{label}, {name}", stratum[name]) for name in TRAIT_NAMES)
    return lines


def _split_lines(traits: Mapping[str, Any]) -> list[str]:
    split, dominant = traits["balance_split"], traits["dominant_with_condition"]
    return [
        _rate_line("balanced, over engine-valid rows", split["balanced"]),
        _rate_line("balanced and non-inert, over engine-valid rows", split["balanced_non_inert"]),
        _rate_line("inert pass, over engine-valid rows", split["inert_pass"]),
        _trait_line(
            f"balance_dominant rows carrying a condition ({dominant['dominant_rows']} dominant rows)", dominant
        ),
    ]


def _offer_trait_lines(traits: Mapping[str, Any]) -> list[str]:
    candidates, choice = traits["offer_candidates"], traits["offer_choice"]
    lines: list[str] = []
    if candidates["applicable"]:
        lines.append(f"- offer menu: {candidates['offers']} offers")
        for gate in ("enforce", "record"):
            share = candidates[gate]
            label = f"{gate}{' (headline)' if gate == candidates['headline'] else ''}"
            lines.append(
                _share_line(
                    f"{label} candidates carrying a drawback ({share['candidates']} candidates, not recorded "
                    f"{share['not_recorded']})",
                    share,
                )
            )
    else:
        lines.append("- offer menu: no offer rows in this input")
    lines.append(f"- {candidates['note']}")
    if not choice["applicable"]:
        return [
            *lines,
            f"- offer choice: not applicable to this input (no offer row carries job_status; {choice['offers']} "
            "offers)",
        ]
    return [
        *lines,
        f"- offer choice: {choice['offers']} offers; resolved {choice['resolved']}, unresolved "
        f"{choice['unresolved']}, all declined {choice['all_declined']}, multiple granted "
        f"{choice['multiple_granted']}, no candidate {choice['no_candidate']}",
        f"- resolved offers: {choice['candidates']} candidates, {choice['pending_siblings']} still offered "
        f"(excluded), not recorded {choice['not_recorded']}",
        _share_line("drawback candidates picked", choice["pick_rate"]["drawback"]),
        _share_line("non-drawback candidates picked", choice["pick_rate"]["non_drawback"]),
        _share_line("drawback share of the candidate pool", choice["pool_is_drawback"]),
        f"- {choice['note']}",
    ]


def _granted_lines(granted: Mapping[str, Any]) -> list[str]:
    lines = ["### Implemented-or-reachable (proxy)", "", granted["label"], ""]
    if not granted["applicable"]:
        return [*lines, f"- {GRANTED_NA}"]
    return [
        *lines,
        f"- rows: {granted['rows']}; engine_ok: {granted['engine_ok']}",
        *(_trait_line(f"granted in play, {name}", granted[name]) for name in TRAIT_NAMES),
    ]


def _traits_lines(agg: Mapping[str, Any]) -> list[str]:
    traits = agg["traits"]
    return [
        "## Skill traits",
        "",
        *_strata_lines(traits["strata"]),
        *_split_lines(traits),
        *_offer_trait_lines(traits),
        f"- {traits['note']}",
        "",
        *_granted_lines(traits["strata"]["granted_in_play"]),
    ]


def _latency_lines(agg: Mapping[str, Any]) -> list[str]:
    latency = agg["latency"]

    def line(label: str, block: Mapping[str, Any]) -> str:
        return (
            f"- {label}: n {block['n']}, p50 {_fmt(block['p50'])}, p90 {_fmt(block['p90'])}, "
            f"p95 {_fmt(block['p95'])}, max {_fmt(block['max'])} s"
        )

    return [
        "## Latency",
        "",
        line("overall", latency["overall"]),
        *(line(motif, block) for motif, block in latency["per_motif"].items()),
        f"- {LATENCY_NOTE}",
    ]


def _window_text(window: float | Sequence[float]) -> str:
    return str(window) if isinstance(window, float) else ", ".join(str(value) for value in window)


def _offer_lines(agg: Mapping[str, Any]) -> list[str]:
    offer = agg["offer"]
    lines = ["## Offer batches", "", OFFER_LABEL, ""]
    if not offer["batches"]:
        return [*lines, "- no offer rows in this input"]
    return [
        *lines,
        f"- batches: {offer['batches']}",
        _counts_line("totals (requested first)", offer["totals"]),
        _counts_line("per batch mean", offer["per_batch_mean"]),
        f"- exhausted under enforce: {offer['exhausted_enforce']}; under record: {offer['exhausted_record']}",
        f"- near-duplicate of current skills: {_fmt(offer['near_duplicate_of_current'])}",
        _spread_line(f"batch wall s (deadline {_window_text(offer['deadline_s'])})", offer["batch_wall_s"]),
        f"- deadline hit: {_fmt(offer['deadline_hit'])}; resumed batches (left out of timing): "
        f"{offer['resumed_batches']}",
        f"- batches without a stamped window: {offer['deadline_unstamped']}",
        f"- {DEADLINE_NOTE}",
        f"- {OFFER_GATE_NOTE}",
        f"- {HEURISTIC_NOTE}",
    ]


def _play_export_lines(agg: Mapping[str, Any]) -> list[str]:
    export = agg["play_export"]
    if export is None:
        return ["## Play export", "", "- no play export in this input"]
    return [
        "## Play export",
        "",
        f"- rows: {export['rows']}; final attempts: {export['final_attempt_rows']}",
        _counts_line("kinds", export["kinds"]),
        _counts_line("outcomes", export["outcomes"]),
        _counts_line("balance verdict source", export["balance_sources"]),
        f"- {export['malformed']['label']}",
        f"- malformed rows: {export['malformed']['count']}",
    ]


def render_markdown(agg: Mapping[str, Any]) -> str:
    """The human form of ``aggregate``'s output, one section per rubric layer."""
    sections: list[list[str]] = [
        _headline(agg),
        _input_lines(agg),
        _checklist_lines(),
        _transport_lines(agg),
        _layer_sections(agg),
        _simulation_lines(agg),
        _form_lines(agg),
        _typed_lines(agg),
        _traits_lines(agg),
        _latency_lines(agg),
        _offer_lines(agg),
        _play_export_lines(agg),
        ["## What this does not claim", "", *(f"- {sentence}" for sentence in agg["not_claimed"])],
    ]
    return "\n\n".join("\n".join(section) for section in sections) + "\n"


def write_report(agg: Mapping[str, Any], *, aggregate_path: Path, report_path: Path, scrub: Scrubber) -> None:
    """Write exactly the two named files, both scrubbed. Invents no filename and takes no directory."""
    clean = scrub.row(agg)
    aggregate_path.write_text(json.dumps(clean, indent=2, ensure_ascii=False) + "\n", encoding="utf-8")
    report_path.write_text(scrub.text(render_markdown(clean)), encoding="utf-8")
