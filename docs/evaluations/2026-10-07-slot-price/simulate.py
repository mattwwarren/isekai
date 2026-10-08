"""Slot-price evaluation for RFC 0011 E1 (#549): fires per slot on a synthetic stream.

An offline harness, outside pytest and every oracle gate. It reaches no model
and no service: it calls the oracle's pure domain functions (``fire_credit``,
``skill_proficiency_from_use_count``, ``decide_keep``, ``slot_price``) on a
seeded, synthetic, balance-model-level fire stream built from
``generate_roster`` rosters and ``make_event`` events. Run it from the
repository root:

    PYTHONPATH=oracle oracle/.venv/bin/python \\
        docs/evaluations/2026-10-07-slot-price/simulate.py --verify

Modes:

- ``--verify``  assert the harness invariants (prices, fresh state, kills per
                cycle, farm weight, credit integrity, first crossings against a
                brute-force rescan, the closed form, structural cells,
                termination, byte-stability); exits non-zero on failure.
- ``--run``     write ``results.jsonl`` (deterministic; overwrites).
- ``--decide``  evaluate the pre-registered rule on ``results.jsonl`` and print
                the verdict as JSON.
- ``--summary`` print the report's markdown tables from ``results.jsonl``.

``--out PATH`` replaces ``results.jsonl`` as the file ``--run`` writes and
``--decide`` / ``--summary`` read.

Row field meanings:

- ``affordable``: ``afford_index`` is the 1-based index of the first fire at
  which ``decide_keep`` buys; ``raw_fires`` and ``fires_scanned`` equal it;
  ``weighted_fires`` is the sum of ``fire_credit(event, dormant=False)`` over
  those fires (every skill's, not only the discarded ones).
- ``unreached``: ``afford_index``, ``raw_fires`` and ``weighted_fires`` are
  null. A farm row stopped by the horizon has ``fires_scanned`` equal to
  ``MAX_TOTAL_FIRES`` and ``unreached_reason`` ``"horizon"``. A descent row
  still unbought after floor 9 has ``fires_scanned`` equal to the descent's
  total fires and ``unreached_reason`` ``"descent_exhausted"``: no fire past
  floor 9 is invented.
- ``structurally_unaffordable``: no scan runs, so ``afford_index``,
  ``raw_fires``, ``weighted_fires`` and ``fires_scanned`` are null. The four
  slot-5 rows (``outside_acceptance: true``) also have null ``scenario``,
  ``seed`` and ``k``.

Event ids are passed to ``make_event`` explicitly and never written to a row,
so ``results.jsonl`` is byte-stable across runs.
"""

from __future__ import annotations

import argparse
import dataclasses
import itertools
import json
import math
import random
import re
import sys
from collections.abc import Callable, Iterator, Mapping, Sequence
from pathlib import Path

from isekai_oracle.contract.common import RoomKind
from isekai_oracle.contract.event import Event
from isekai_oracle.contract.floor import Spawn
from isekai_oracle.domain.skill_keep import KeepDecision, SlotRefusal, decide_keep
from isekai_oracle.domain.skill_progress import (
    PCT_SCALE,
    SLOT_MAX,
    SLOT_PRICE_BASE,
    SLOT_PRICE_GROWTH,
    fire_credit,
    skill_proficiency_from_use_count,
    slot_price,
    use_count_from_proficiency,
)
from isekai_oracle.floors import curves
from isekai_oracle.floors.keyed_rng import keyed_random
from isekai_oracle.floors.layout import generate_layout
from isekai_oracle.floors.roster import generate_roster
from isekai_oracle.models.skill import GrantedSkill
from isekai_oracle.tests.helpers.events import BASE_INTERVAL_TICKS, make_ctx, make_event

ROOT = Path(__file__).resolve().parent
RESULTS = ROOT / "results.jsonl"

SEEDS: tuple[int, ...] = tuple(range(101, 109))
FIRES_PER_KILL = 3
K_VALUES: tuple[int, ...] = (1, FIRES_PER_KILL, 6)
MAX_TOTAL_FIRES = 10_000

DESCENT = "descent"
FARM_F1 = "farm_f1"
FARM_F2 = "farm_f2"
SCENARIOS: tuple[str, ...] = (DESCENT, FARM_F1, FARM_F2)
FARM_FLOOR: dict[str, int] = {FARM_F1: 1, FARM_F2: 2}

DESCENT_FIRST_FLOOR = 1
UNLOCK_FLOOR = 5
DESCENT_LAST_FLOOR = 9
HP_MIN = 30.0
HP_MAX = 100.0
HP_DECIMALS = 1
FARM_HP_PCT = 100.0
FARM_N = 1
FARM_WEIGHT = 1.15
EXPECTED_FARM_KILLS: dict[int, int] = {1: 7, 2: 8}
DESCENT_HP_DIST = "uniform(30,100) rounded to 0.1"
DESCENT_ENEMIES_DIST = "uniform{1..spawn.count+1}"
FARM_HP_DIST = "fixed 100.0"
FARM_ENEMIES_DIST = "fixed 1"

SKILL_COUNTS: tuple[int, ...] = (3, 5)
EQUAL = "equal"
SKEWED = "skewed"
SHARES: tuple[str, ...] = (EQUAL, SKEWED)
SLOTS: tuple[int, ...] = (2, 3, 4)
EXTRAPOLATED_SLOT = SLOT_MAX
THRESHOLD_CYCLES: dict[int, int] = {2: 1, 3: 1, 4: 2}
EXPECTED_PRICES: dict[int, float] = {1: 20.0, 2: 40.0, 3: 80.0, 4: 160.0}
EXPECTED_CONSTANTS = (20.0, 2.0, 5)
FRESH_USE_COUNT = 0.0
FRESH_PROFICIENCY = 0.0

CYCLE_SECONDS = curves.RESPAWN_AFTER_TICKS_DEFAULT / curves.TICKS_PER_LEGACY_SECOND
TURNS_PER_CYCLE = curves.RESPAWN_AFTER_TICKS_DEFAULT / BASE_INTERVAL_TICKS
UPPER_BOUND_FIRES_PER_CYCLE = curves.RESPAWN_AFTER_TICKS_DEFAULT // BASE_INTERVAL_TICKS

AFFORDABLE = "affordable"
UNREACHED = "unreached"
STRUCTURAL = "structurally_unaffordable"
HORIZON = "horizon"
DESCENT_EXHAUSTED = "descent_exhausted"
PLACES = 4
EXPECTED_ROWS = len(SCENARIOS) * len(SEEDS) * len(K_VALUES) * len(SKILL_COUNTS) * len(SHARES) * len(SLOTS) + len(
    SKILL_COUNTS
) * len(SHARES)
BRUTE_SEED = SEEDS[0]
BRUTE_MARGIN = 40
CLOSED_FORM_TOLERANCE = 1
EVENT_ID = re.compile(r"^(descent|farm_f1|farm_f2):\d+:\d+:\d+$")
FORBIDDEN_KEYS = frozenset({"id", "event_id", "event_ids"})

Row = dict[str, object]


class VerificationError(Exception):
    """A ``--verify`` invariant failed."""


@dataclasses.dataclass(frozen=True)
class Fire:
    """One skill fire: where it happened, the event, and its credit."""

    index: int
    floor: int
    event: Event
    credit: float


@dataclasses.dataclass(frozen=True)
class Config:
    """One skill-count configuration: how many skills are held and how fires are shared."""

    n: int
    share: str

    def weights(self) -> list[int]:
        if self.share == EQUAL:
            return [1] * self.n
        return [2 ** (self.n - 1 - i) for i in range(self.n)]

    def ids(self) -> list[str]:
        return [f"skill:{i}" for i in range(self.n)]


CONFIGS: tuple[Config, ...] = tuple(Config(n, share) for n in SKILL_COUNTS for share in SHARES)


def roster_spawns(floor: int, seed: int) -> list[Spawn]:
    """The chamber spawns of the generated roster; the boss, if any, is dropped."""
    spawns, _boss = generate_roster(floor, seed, generate_layout(floor, seed))
    return spawns


def kills_on(floor: int, seed: int) -> int:
    return sum(spawn.count for spawn in roster_spawns(floor, seed))


def _event(scenario: str, seed: int, index: int, ctx: Mapping[str, object]) -> Event:
    return make_event(id=f"{scenario}:{seed}:{ctx['floor']}:{index}", ctx=make_ctx(**ctx))


def _descent_events(seed: int, k: int) -> Iterator[tuple[int, Event]]:
    """Floors 1 to 9 in order, ``k`` fires per hostile killed, contexts from the ``ctx`` stream."""
    index = 0
    for floor in range(DESCENT_FIRST_FLOOR, DESCENT_LAST_FLOOR + 1):
        rng = keyed_random(seed, floor, "ctx", DESCENT)
        for spawn in roster_spawns(floor, seed):
            for _fire in range(spawn.count * k):
                index += 1
                hp_pct = round(rng.uniform(HP_MIN, HP_MAX), HP_DECIMALS)
                enemies = rng.randint(1, spawn.count + 1)
                ctx = {"hp_pct": hp_pct, "enemies_in_range": enemies, "telegraph_tier": spawn.telegraph_tier}
                yield floor, _event(DESCENT, seed, index, {**ctx, "floor": floor})


def _farm_events(scenario: str, seed: int, k: int) -> Iterator[tuple[int, Event]]:
    """One floor's roster replayed every cycle at full HP and one enemy in range, without end."""
    floor = FARM_FLOOR[scenario]
    spawns = roster_spawns(floor, seed)
    index = 0
    for _cycle in itertools.count():
        for spawn in spawns:
            for _fire in range(spawn.count * k):
                index += 1
                ctx = {"hp_pct": FARM_HP_PCT, "enemies_in_range": FARM_N, "telegraph_tier": spawn.telegraph_tier}
                yield floor, _event(scenario, seed, index, {**ctx, "floor": floor})


class FireStream:
    """The fires of one (scenario, seed, k), built lazily and kept, so every configuration replays the same ones."""

    def __init__(self, scenario: str, seed: int, k: int) -> None:
        self.scenario = scenario
        self.seed = seed
        self.k = k
        self.fires: list[Fire] = []
        source = _descent_events(seed, k) if scenario == DESCENT else _farm_events(scenario, seed, k)
        self._source = source

    def get(self, index: int) -> Fire | None:
        """The 1-based ``index``-th fire, or ``None`` past the end of a descent."""
        while len(self.fires) < index:
            produced = next(self._source, None)
            if produced is None:
                return None
            floor, event = produced
            self.fires.append(Fire(len(self.fires) + 1, floor, event, fire_credit(event, dormant=False)))
        return self.fires[index - 1]

    def floor_bounds(self, floor: int) -> tuple[int, int] | None:
        """The first and last fire index on ``floor``, from the full stream through that floor."""
        index = 1
        while (fire := self.get(index)) is not None and fire.floor <= floor:
            index += 1
        on_floor = [fire.index for fire in self.fires if fire.floor == floor]
        return (on_floor[0], on_floor[-1]) if on_floor else None


class MotifStream:
    """Assigns each fire to one skill's motif, from the ``motif`` stream of its floor."""

    def __init__(self, scenario: str, seed: int, config: Config) -> None:
        self._seed = seed
        self._entity = f"{scenario}:{config.n}:{config.share}"
        self._population = range(config.n)
        self._cum_weights = list(itertools.accumulate(config.weights()))
        self._rngs: dict[int, random.Random] = {}

    def pick(self, fire: Fire) -> int:
        rng = self._rngs.get(fire.floor)
        if rng is None:
            rng = keyed_random(self._seed, fire.floor, "motif", self._entity)
            self._rngs[fire.floor] = rng
        return rng.choices(self._population, cum_weights=self._cum_weights)[0]


def pool_size(n: int, held: int) -> int:
    """How many held skills a purchase at ``held`` slots can be paid from: neither kept nor the new slot's."""
    return n - held - 1


def named_by_proficiency(proficiency: Mapping[str, float], count: int) -> list[str]:
    """The ``count`` highest-proficiency skills, ties by id: the worst case for affordability."""
    return sorted(proficiency, key=lambda skill_id: (-proficiency[skill_id], skill_id))[:count]


def keep(proficiency: Mapping[str, float], held: int) -> KeepDecision:
    return decide_keep(named_by_proficiency(proficiency, held + 1), True, held, True, proficiency)


@dataclasses.dataclass
class Bought:
    index: int
    weighted: float
    floor: int
    decision: KeepDecision


@dataclasses.dataclass
class Scan:
    """What one configuration's scan of one stream found."""

    bought: dict[int, Bought]
    last: dict[int, KeepDecision]
    fires_scanned: int
    reason: str | None
    assignments: list[int]
    use_count: list[float]


def scan(stream: FireStream, config: Config) -> Scan:
    """Replay the stream, crediting each fire's skill, until every slot with a pool is bought or the scan stops."""
    ids = config.ids()
    motifs = MotifStream(stream.scenario, stream.seed, config)
    use_count = [FRESH_USE_COUNT] * config.n
    proficiency = dict.fromkeys(ids, FRESH_PROFICIENCY)
    pending = [slot for slot in SLOTS if pool_size(config.n, slot - 1) >= 1]
    result = Scan({}, {}, 0, None, [], use_count)
    weighted = 0.0
    while pending:
        if result.fires_scanned >= MAX_TOTAL_FIRES:
            result.reason = HORIZON
            break
        fire = stream.get(result.fires_scanned + 1)
        if fire is None:
            result.reason = DESCENT_EXHAUSTED
            break
        result.fires_scanned = fire.index
        skill = motifs.pick(fire)
        result.assignments.append(skill)
        use_count[skill] += fire.credit
        proficiency[ids[skill]] = skill_proficiency_from_use_count(use_count[skill])
        weighted += fire.credit
        for slot in pending:
            decision = keep(proficiency, slot - 1)
            result.last[slot] = decision
            if decision.bought:
                result.bought[slot] = Bought(fire.index, weighted, fire.floor, decision)
        pending = [slot for slot in pending if slot not in result.bought]
    return result


def structural_decision(n: int, held: int) -> KeepDecision | None:
    """``decide_keep`` on a frame naming every held skill (pool 0), or ``None`` when no frame exists."""
    if pool_size(n, held) < 0:
        return None
    return keep(dict.fromkeys(Config(n, EQUAL).ids(), FRESH_PROFICIENCY), held)


def _rounded(value: float | None) -> float | None:
    return None if value is None else round(value, PLACES)


def _empty_row() -> Row:
    keys = (
        "afford_index",
        "raw_fires",
        "weighted_fires",
        "fires_scanned",
        "unreached_reason",
        "floor",
        "last_floor_scanned",
        "discarded",
        "refusal",
        "kills_per_cycle",
        "fires_per_cycle",
        "cycles",
        "cycles_fractional",
        "cycle_seconds",
        "fire_floor5_first_reached",
        "fire_floor5_end",
        "purchasable_early",
        "purchasable_end",
        "hp_pct_dist",
        "enemies_dist",
    )
    return dict.fromkeys(keys)


def _decision_fields(decision: KeepDecision | None) -> Row:
    if decision is None:
        return {}
    refusal = decision.refusal.value if decision.refusal is not None else None
    return {"price": decision.price, "discarded": _rounded(decision.discarded), "refusal": refusal}


def structural_row(config: Config, slot: int) -> Row:
    held = slot - 1
    row = _empty_row()
    row.update({"N": config.n, "share": config.share, "slot": slot, "held": held, "status": STRUCTURAL})
    row.update({"price": slot_price(held), "synthetic": True, "outside_acceptance": slot > max(SLOTS)})
    row.update(_decision_fields(structural_decision(config.n, held)))
    return row


def _status_fields(result: Scan, slot: int, stream: FireStream) -> Row:
    bought = result.bought.get(slot)
    if bought is None:
        row = _decision_fields(result.last.get(slot))
        reason = result.reason
        row.update({"status": UNREACHED, "unreached_reason": reason, "fires_scanned": result.fires_scanned})
        last = stream.get(result.fires_scanned) if result.fires_scanned >= 1 else None
        row["last_floor_scanned"] = last.floor if last is not None else None
        return row
    row = _decision_fields(bought.decision)
    row.update({"status": AFFORDABLE, "afford_index": bought.index, "raw_fires": bought.index})
    row.update({"fires_scanned": bought.index, "weighted_fires": _rounded(bought.weighted), "floor": bought.floor})
    row["last_floor_scanned"] = bought.floor
    return row


def _scenario_fields(stream: FireStream, row: Row) -> Row:
    afford = row["afford_index"]
    if stream.scenario == DESCENT:
        bounds = stream.floor_bounds(UNLOCK_FLOOR)
        first, end = bounds if bounds is not None else (None, None)
        fields: Row = {"fire_floor5_first_reached": first, "fire_floor5_end": end}
        fields.update({"hp_pct_dist": DESCENT_HP_DIST, "enemies_dist": DESCENT_ENEMIES_DIST})
        if isinstance(afford, int) and first is not None and end is not None:
            fields.update({"purchasable_early": max(first, afford), "purchasable_end": max(end, afford)})
        return fields
    floor = FARM_FLOOR[stream.scenario]
    kills = kills_on(floor, stream.seed)
    per_cycle = kills * stream.k
    fields = {"floor": floor, "kills_per_cycle": kills, "fires_per_cycle": per_cycle, "cycle_seconds": CYCLE_SECONDS}
    fields.update({"hp_pct_dist": FARM_HP_DIST, "enemies_dist": FARM_ENEMIES_DIST})
    if isinstance(afford, int):
        fields.update({"cycles": math.ceil(afford / per_cycle), "cycles_fractional": _rounded(afford / per_cycle)})
    return fields


def scenario_rows(stream: FireStream) -> list[Row]:
    """Every (configuration, slot) row of one (scenario, seed, k)."""
    rows: list[Row] = []
    for config in CONFIGS:
        result = scan(stream, config)
        for slot in SLOTS:
            if pool_size(config.n, slot - 1) < 1:
                row = structural_row(config, slot)
            else:
                row = _empty_row()
                row.update({"N": config.n, "share": config.share, "slot": slot, "held": slot - 1})
                row.update({"price": slot_price(slot - 1), "synthetic": True, "outside_acceptance": False})
                row.update(_status_fields(result, slot, stream))
            row.update({"scenario": stream.scenario, "seed": stream.seed, "k": stream.k})
            row.update(_scenario_fields(stream, row))
            rows.append(row)
    return rows


def extrapolated_rows() -> list[Row]:
    """Slot 5 (price 160) per (N, share): outside the acceptance, and structurally unaffordable at N <= 5."""
    rows = []
    for config in CONFIGS:
        row = structural_row(config, EXTRAPOLATED_SLOT)
        row.update({"scenario": None, "seed": None, "k": None})
        rows.append(row)
    return rows


def _sort_key(row: Row) -> tuple[int, int, int, int, str, int]:
    scenario = row["scenario"]
    order = SCENARIOS.index(scenario) if isinstance(scenario, str) else len(SCENARIOS)
    seed, k, n, slot = row["seed"], row["k"], row["N"], row["slot"]
    return (
        order,
        seed if isinstance(seed, int) else 0,
        k if isinstance(k, int) else 0,
        n if isinstance(n, int) else 0,
        str(row["share"]),
        slot if isinstance(slot, int) else 0,
    )


def build_rows() -> list[Row]:
    rows: list[Row] = []
    for scenario in SCENARIOS:
        for seed in SEEDS:
            for k in K_VALUES:
                rows.extend(scenario_rows(FireStream(scenario, seed, k)))
    rows.extend(extrapolated_rows())
    return sorted(rows, key=_sort_key)


def serialise(rows: Sequence[Row]) -> str:
    return "".join(json.dumps(row, sort_keys=True) + "\n" for row in rows)


def read_rows(path: Path) -> list[Row]:
    return [json.loads(line) for line in path.read_text().splitlines() if line.strip()]


# --- --decide ---------------------------------------------------------------------------------------------------


def median(values: Sequence[float]) -> float:
    """Median; with an even count the mean of the two middle values, so +infinity propagates."""
    ordered = sorted(values)
    middle = len(ordered) // 2
    if len(ordered) % 2:
        return ordered[middle]
    return (ordered[middle - 1] + ordered[middle]) / 2


def _number(row: Mapping[str, object], key: str) -> float:
    """A row's numeric field, +infinity for an ``unreached`` row."""
    if row["status"] == UNREACHED:
        return math.inf
    value = row[key]
    if isinstance(value, int | float):
        return float(value)
    msg = f"row field {key} is not numeric: {value!r}"
    raise TypeError(msg)


@dataclasses.dataclass(frozen=True)
class Cell:
    """One configuration over its seeds: its status, and its median when that is finite."""

    status: str
    median: float | None


def cell_summary(rows: Sequence[Mapping[str, object]], key: str) -> Cell:
    if any(row["status"] == STRUCTURAL for row in rows):
        return Cell(STRUCTURAL, None)
    value = median([_number(row, key) for row in rows])
    if math.isinf(value):
        return Cell(UNREACHED, None)
    return Cell(AFFORDABLE, round(value, PLACES))


def select(rows: Sequence[Row], scenarios: Sequence[str], k: int, slot: int) -> dict[str, list[Row]]:
    """The rows of ``k`` and ``slot`` on ``scenarios``, grouped by configuration (``scenario/N<n>/share``)."""
    groups: dict[str, list[Row]] = {}
    for row in rows:
        if row["k"] == k and row["slot"] == slot and row["scenario"] in scenarios:
            groups.setdefault(f"{row['scenario']}/N{row['N']}/{row['share']}", []).append(row)
    return groups


FARMS: tuple[str, ...] = (FARM_F1, FARM_F2)


@dataclasses.dataclass(frozen=True)
class SlotVerdict:
    best_median_cycles: float | None
    best_cell: str | None
    threshold_cycles: int
    discount: bool


@dataclasses.dataclass(frozen=True)
class Verdict:
    fires_per_cycle: dict[str, int]
    slots: dict[str, SlotVerdict]
    discount_needed_now: bool

    def vector(self) -> tuple[bool, ...]:
        return (*(verdict.discount for verdict in self.slots.values()), self.discount_needed_now)


def slot_verdict(rows: Sequence[Row], k: int, slot: int) -> SlotVerdict:
    """The best (minimum) median cycles over affordable farm configurations, against the slot's threshold."""
    cells = {name: cell_summary(group, "cycles") for name, group in select(rows, FARMS, k, slot).items()}
    affordable = sorted((cell.median, name) for name, cell in cells.items() if cell.median is not None)
    threshold = THRESHOLD_CYCLES[slot]
    if not affordable:
        return SlotVerdict(None, None, threshold, discount=False)
    best, name = affordable[0]
    return SlotVerdict(best, name, threshold, discount=best <= threshold)


def verdict_at(rows: Sequence[Row], k: int) -> Verdict:
    slots = {f"slot_{slot}": slot_verdict(rows, k, slot) for slot in SLOTS}
    per_cycle = {
        str(row["scenario"]): int(_number(row, "fires_per_cycle"))
        for row in rows
        if row["k"] == k and row["scenario"] in FARMS and row["status"] != UNREACHED
    }
    return Verdict(per_cycle, slots, any(verdict.discount for verdict in slots.values()))


def primary_cells(rows: Sequence[Row]) -> dict[str, dict[str, object]]:
    """Every farm configuration at the primary k: median cycles, fractional cycles and raw fires."""
    table: dict[str, dict[str, object]] = {}
    for slot in SLOTS:
        cells: dict[str, object] = {}
        for name, group in select(rows, FARMS, FIRES_PER_KILL, slot).items():
            cells[name] = {
                "status": cell_summary(group, "cycles").status,
                "median_cycles": cell_summary(group, "cycles").median,
                "median_cycles_fractional": cell_summary(group, "cycles_fractional").median,
                "median_raw_fires": cell_summary(group, "raw_fires").median,
            }
        table[f"slot_{slot}"] = cells
    return table


def upper_bound(rows: Sequence[Row]) -> dict[str, object]:
    """Best median cycles if a skill fired on every turn of a cycle. Not a verdict input."""
    best: dict[str, float | None] = {}
    for slot in SLOTS:
        medians = []
        for group in select(rows, FARMS, FIRES_PER_KILL, slot).values():
            if all(row["status"] == AFFORDABLE for row in group):
                medians.append(
                    median([math.ceil(_number(row, "raw_fires") / UPPER_BOUND_FIRES_PER_CYCLE) for row in group])
                )
        best[f"slot_{slot}"] = min(medians) if medians else None
    return {
        "turns_per_cycle": round(TURNS_PER_CYCLE, PLACES),
        "fires_per_cycle": UPPER_BOUND_FIRES_PER_CYCLE,
        "best_median_cycles": best,
    }


def decide(rows: Sequence[Row]) -> dict[str, object]:
    """The pre-registered rule (pre-flight resolution 6), applied mechanically."""
    by_k = {k: verdict_at(rows, k) for k in K_VALUES}
    primary = by_k[FIRES_PER_KILL]
    return {
        "rule": "discount needed now iff a farmed floor affords slot 4 in <= 2 refill cycles, or slot 2 or 3 in <= 1",
        "aggregation": "median over 8 seeds (mean of middle two; unreached = +inf), best over farm configurations",
        "primary_k": FIRES_PER_KILL,
        "cycle_seconds": CYCLE_SECONDS,
        "per_slot_discount": {name: verdict.discount for name, verdict in primary.slots.items()},
        "discount_needed_now": primary.discount_needed_now,
        "verdict_flips_with_k": any(verdict.vector() != primary.vector() for verdict in by_k.values()),
        "by_k": {f"k={k}": dataclasses.asdict(verdict) for k, verdict in by_k.items()},
        "cells_at_primary_k": primary_cells(rows),
        "upper_bound_every_turn": upper_bound(rows),
    }


# --- --summary ----------------------------------------------------------------------------------------------------


def _fmt(value: float) -> str:
    if math.isinf(value):
        return UNREACHED
    return f"{value:g}" if value.is_integer() else f"{value:.2f}"


def spread(group: Sequence[Row], key: str) -> str:
    """``median (min-max; affordable seeds)``; an unreached seed or median is shown as ``unreached``."""
    cell = cell_summary(group, key)
    if cell.status == STRUCTURAL:
        return STRUCTURAL
    values = [_number(row, key) for row in group]
    middle = _fmt(cell.median) if cell.median is not None else UNREACHED
    reached = sum(1 for row in group if row["status"] == AFFORDABLE)
    return f"{middle} ({_fmt(min(values))}-{_fmt(max(values))}; {reached}/{len(group)})"


def summary_tables(rows: Sequence[Row], k: int) -> list[str]:
    """One markdown table per scenario at ``k``: every configuration and slot, over the seeds."""
    lines = [f"### k = {k}", ""]
    for scenario in SCENARIOS:
        tail = ["purchasable_early", "purchasable_end"] if scenario == DESCENT else ["cycles", "cycles_fractional"]
        keys = ["raw_fires", "weighted_fires", *tail]
        lines += [f"{scenario}:", "", "| slot | config | " + " | ".join(keys) + " |", "|---" * (len(keys) + 2) + "|"]
        for slot in SLOTS:
            for name, group in select(rows, (scenario,), k, slot).items():
                cells = " | ".join(spread(group, key) for key in keys)
                lines.append(f"| {slot} | {name.split('/', 1)[1]} | {cells} |")
        lines.append("")
    return lines


# --- --verify -----------------------------------------------------------------------------------------------------


def _require(condition: bool, message: str) -> None:
    if not condition:
        raise VerificationError(message)


def verify_prices() -> None:
    for held, price in EXPECTED_PRICES.items():
        _require(slot_price(held) == price, f"slot_price({held}) is {slot_price(held)}, not {price}")
    constants = (SLOT_PRICE_BASE, SLOT_PRICE_GROWTH, SLOT_MAX)
    _require(constants == EXPECTED_CONSTANTS, f"SLOT_* constants changed: {constants}")


def verify_fresh_state() -> None:
    fields = GrantedSkill.model_fields
    _require(fields["use_count"].default == FRESH_USE_COUNT, "GrantedSkill.use_count default is not 0.0")
    _require(fields["proficiency"].default == FRESH_PROFICIENCY, "GrantedSkill.proficiency default is not 0.0")


def verify_kills() -> None:
    for seed in SEEDS:
        for floor, expected in EXPECTED_FARM_KILLS.items():
            layout = generate_layout(floor, seed)
            chambers = sum(1 for room in layout.rooms if room.kind is RoomKind.CHAMBER)
            checkpoints = sum(1 for room in layout.rooms if room.kind is RoomKind.CHECKPOINT)
            kills = kills_on(floor, seed)
            _require(kills == expected, f"floor {floor} seed {seed}: {kills} kills, expected {expected}")
            _require(kills == chambers * curves.hostiles_per_room(floor), f"floor {floor}: kills != chambers x pack")
            _require(checkpoints == 1, f"floor {floor} seed {seed}: {checkpoints} checkpoint rooms")


def verify_farm_weight() -> None:
    for seed in SEEDS:
        stream = FireStream(FARM_F1, seed, FIRES_PER_KILL)
        for index in range(1, EXPECTED_FARM_KILLS[1] * FIRES_PER_KILL + 1):
            fire = stream.get(index)
            _require(fire is not None and fire.credit == FARM_WEIGHT, f"farm floor 1 fire {index} is not 1.15")


def verify_credit(stream: FireStream, config: Config, result: Scan) -> None:
    """Each stored credit is ``fire_credit(event, dormant=False)``; each use_count is its skill's credit sum."""
    totals = [0.0] * config.n
    for fire, skill in zip(stream.fires, result.assignments, strict=False):
        _require(fire.credit == fire_credit(fire.event, dormant=False), f"fire {fire.index}: stale credit")
        totals[skill] += fire.credit
    _require(totals == result.use_count, f"{stream.scenario} {config}: use_count is not the sum of credits")


def brute_bought(stream: FireStream, config: Config, held: int, limit: int) -> list[bool]:
    """``decide_keep(...).bought`` after each of the first ``limit`` fires, each recomputed from fresh state."""
    motifs = MotifStream(stream.scenario, stream.seed, config)
    fires = [fire for index in range(1, limit + 1) if (fire := stream.get(index)) is not None]
    assigned = [motifs.pick(fire) for fire in fires]
    ids = config.ids()
    verdicts = []
    for upto in range(1, len(fires) + 1):
        use_count = [FRESH_USE_COUNT] * config.n
        for fire, skill in zip(fires[:upto], assigned[:upto], strict=True):
            use_count[skill] += fire.credit
        fired = set(assigned[:upto])
        proficiency = {
            ids[i]: skill_proficiency_from_use_count(use_count[i]) if i in fired else FRESH_PROFICIENCY
            for i in range(config.n)
        }
        verdicts.append(keep(proficiency, held).bought)
    return verdicts


def verify_crossings() -> None:
    """The scan's first afford equals a brute-force rescan's, and affordability stays bought after it."""
    for scenario in SCENARIOS:
        stream = FireStream(scenario, BRUTE_SEED, FIRES_PER_KILL)
        for config in CONFIGS:
            result = scan(stream, config)
            verify_credit(stream, config, result)
            for slot in SLOTS:
                if pool_size(config.n, slot - 1) < 1:
                    continue
                bought = result.bought.get(slot)
                where = f"{scenario} {config} slot {slot}"
                if bought is None:
                    verdicts = brute_bought(stream, config, slot - 1, result.fires_scanned)
                    _require(True not in verdicts, f"{where}: unreached, but the rescan affords it")
                    continue
                verdicts = brute_bought(stream, config, slot - 1, bought.index + BRUTE_MARGIN)
                first = verdicts.index(True) + 1 if True in verdicts else None
                _require(first == bought.index, f"{where}: scan {bought.index}, rescan {first}")
                _require(all(verdicts[bought.index - 1 :]), f"{where}: affordability is not monotone")


def verify_closed_form() -> None:
    """One discardable skill at the farm's constant weight needs ceil(use_count_from_proficiency(P) / w) fires."""
    first = FireStream(FARM_F1, BRUTE_SEED, FIRES_PER_KILL).get(1)
    if first is None:
        msg = "the farm stream is empty"
        raise VerificationError(msg)
    credit = first.credit
    for held in range(1, max(SLOTS)):
        kept = {f"kept:{i}": PCT_SCALE for i in range(held + 1)}
        use_count, fires = FRESH_USE_COUNT, 0
        while not keep({**kept, "skill:c": skill_proficiency_from_use_count(use_count)}, held).bought:
            fires += 1
            use_count += credit
            _require(fires <= MAX_TOTAL_FIRES, f"held {held}: closed-form scan ran past the horizon")
        expected = math.ceil(use_count_from_proficiency(slot_price(held)) / credit)
        _require(abs(fires - expected) <= CLOSED_FORM_TOLERANCE, f"held {held}: {fires} fires, closed form {expected}")


def verify_structural(rows: Sequence[Row]) -> None:
    for config in CONFIGS:
        for slot in (*SLOTS, EXTRAPOLATED_SLOT):
            held = slot - 1
            decision = structural_decision(config.n, held)
            if pool_size(config.n, held) == 0:
                refused = decision is not None and decision.refusal is SlotRefusal.UNAFFORDABLE
                empty = decision is not None and decision.discarded == 0.0
                _require(refused and empty, f"{config} slot {slot}: pool 0 must be unaffordable with 0.0 discarded")
            if pool_size(config.n, held) < 0:
                _require(decision is None, f"{config} slot {slot}: no frame exists, decide_keep must not be called")
            if pool_size(config.n, held) < 1:
                cells = [row for row in rows if row["N"] == config.n and row["share"] == config.share]
                statuses = {row["status"] for row in cells if row["slot"] == slot}
                _require(statuses == {STRUCTURAL}, f"{config} slot {slot}: {statuses}, expected {STRUCTURAL}")
    slot5 = [row for row in rows if row["slot"] == EXTRAPOLATED_SLOT]
    _require(len(slot5) == len(CONFIGS), f"{len(slot5)} slot-5 rows")
    _require(all(row["outside_acceptance"] is True for row in slot5), "slot-5 rows must be outside the acceptance")


def _descent_total(seed: int, k: int) -> int:
    return sum(kills_on(floor, seed) for floor in range(DESCENT_FIRST_FLOOR, DESCENT_LAST_FLOOR + 1)) * k


def verify_statuses(rows: Sequence[Row]) -> None:
    """Termination, and each status's field pairing."""
    for row in rows:
        scanned = row["fires_scanned"]
        where = f"{row['scenario']} seed {row['seed']} k {row['k']} {row['N']}/{row['share']} slot {row['slot']}"
        _require(not isinstance(scanned, int) or scanned <= MAX_TOTAL_FIRES, f"{where}: scanned past the horizon")
        if row["status"] == AFFORDABLE:
            _require(row["afford_index"] == row["raw_fires"] == scanned, f"{where}: affordable fields disagree")
        elif row["status"] == UNREACHED:
            _require(row["afford_index"] is None and row["raw_fires"] is None, f"{where}: unreached has an index")
            seed, k = row["seed"], row["k"]
            if row["scenario"] == DESCENT and isinstance(seed, int) and isinstance(k, int):
                ok = row["unreached_reason"] == DESCENT_EXHAUSTED and scanned == _descent_total(seed, k)
            else:
                ok = row["unreached_reason"] == HORIZON and scanned == MAX_TOTAL_FIRES
            _require(ok, f"{where}: unreached reason and fires_scanned disagree")
        else:
            _require(row["status"] == STRUCTURAL and scanned is None, f"{where}: bad structural row")


def verify_unlock(rows: Sequence[Row]) -> None:
    for row in rows:
        seed, k = row["seed"], row["k"]
        if row["scenario"] != DESCENT or not isinstance(seed, int) or not isinstance(k, int):
            continue
        before = sum(kills_on(floor, seed) for floor in range(DESCENT_FIRST_FLOOR, UNLOCK_FLOOR)) * k
        end = before + kills_on(UNLOCK_FLOOR, seed) * k
        bounds = (row["fire_floor5_first_reached"], row["fire_floor5_end"])
        _require(bounds == (before + 1, end), f"descent seed {seed} k {k}: unlock bounds {bounds}")


def verify_stable(rows: Sequence[Row], built: Sequence[Row]) -> None:
    _require(len(rows) == EXPECTED_ROWS, f"{len(rows)} rows, expected {EXPECTED_ROWS}")
    for row in rows:
        _require(not FORBIDDEN_KEYS & row.keys(), "a row carries an event id key")
        texts = [value for value in row.values() if isinstance(value, str)]
        _require(not any(EVENT_ID.match(text) for text in texts), "a row carries an event id")
    _require(serialise(built) == serialise(rows), "selected results do not match build_rows()")
    _require(serialise(build_rows()) == serialise(built), "two in-process builds differ")


def verify(path: Path) -> int:
    rows = read_rows(path)
    built = build_rows()
    checks: list[tuple[str, Callable[[], None]]] = [
        (
            "committed results",
            lambda: _require(
                path.read_text() == serialise(built),
                "selected results file does not match build_rows()",
            ),
        ),
        ("prices", verify_prices),
        ("fresh state", verify_fresh_state),
        ("kills per cycle", verify_kills),
        ("farm weight", verify_farm_weight),
        ("first crossings and credit", verify_crossings),
        ("closed form", verify_closed_form),
        ("structural cells", lambda: verify_structural(rows)),
        ("termination and statuses", lambda: verify_statuses(rows)),
        ("unlock proxy", lambda: verify_unlock(rows)),
        ("byte-stability", lambda: verify_stable(rows, built)),
    ]
    for name, check in checks:
        try:
            check()
        except VerificationError as exc:
            print(f"FAIL {name}: {exc}", file=sys.stderr)
            return 1
        print(f"ok   {name}")
    print(f"ok   {len(rows)} rows")
    return 0


def _parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    mode = parser.add_mutually_exclusive_group(required=True)
    for flag in ("--verify", "--run", "--decide", "--summary"):
        mode.add_argument(flag, action="store_true")
    parser.add_argument("--out", type=Path, default=RESULTS, help="results file to write or read")
    return parser


def main(argv: Sequence[str] | None = None) -> int:
    args = _parser().parse_args(argv)
    path: Path = args.out
    if args.verify:
        return verify(path)
    if args.run:
        rows = build_rows()
        path.write_text(serialise(rows))
        print(f"wrote {len(rows)} rows")
        return 0
    rows = read_rows(path)
    if args.decide:
        print(json.dumps(decide(rows), indent=2, sort_keys=True))
        return 0
    for k in K_VALUES:
        print("\n".join(summary_tables(rows, k)))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
