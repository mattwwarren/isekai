"""Check the #1291 captures and write `aggregates.json`. Stdlib only.

usage: python3 -B aggregate.py --verify --rows <arm>_runs.jsonl.gz ... --out aggregates.json

Rules the tables keep. A missing observation is absent, never a zero: a floor a descent did
not enter, a rank or mix the legacy build does not have. One-floor starts and descents are
never added together. A fight is `survived`, `fatal` (the one a dead run ended in, which the
bot has already closed) or `censored` (still open when the run ended).
"""

import argparse
import gzip
import json
import math
import re
import sys
from collections import Counter, defaultdict
from collections.abc import Callable, Iterable, Iterator
from pathlib import Path
from typing import Any

import runner
from runner import check_twins, label

Row = dict[str, Any]

RUNGS = ("turned", "stumble", "chip", "backlash")
STRIKES = ("strikes_landed", "strikes_missed", "strikes_softened", "strikes_turned")
COSTS = ("hp_lost", "hp_healed", "heal_wasted", "body_spent", "body_refunded")
COUNTS = ("downings", "dodges", "blocks", "openings_spent")
FIGHT_FIELDS = (
    *(f"rung_{rung}" for rung in RUNGS),
    *STRIKES,
    *COSTS,
    *COUNTS,
    "turns",
    "presses",
    "hostiles",
)
SPENDS = ("might", "speed", "guard", "big_blow")
RARE_RANKS = ("rare", "unique")
CLEAR_XP_BASE, XP_FLOOR_STEP = 25, 10  # game/run/run_state.gd
BUNDLED_FLOORS = 3
# game/combat/clash.gd, BASE_RATES: dodge, block, counter.
BASE_RATES = {
    "husk": (0.03, 0.05, 0.07),
    "pikeman": (0.03, 0.08, 0.04),
    "censer-bearer": (0.04, 0.07, 0.04),
    "kennel-hound": (0.08, 0.02, 0.05),
    "stitched-choir": (0.07, 0.03, 0.05),
    "lamp-thief": (0.09, 0.02, 0.04),
}
REACTIONS = ("dodge", "block", "counter")
RARE_LEAD, RARE_OTHER = 4, 2
LOCAL_PATH = re.compile(r"/home/|/Users/|/tmp/|tmp\.[A-Za-z0-9]{10}")
SHARED_RESULT = (
    "status",
    "reason",
    "floors",
    "deaths",
    "path",
    "level_ups",
    "upgrades",
)


def group_key(row: Row, *more: Any) -> tuple[Any, ...]:
    return (row["arm"], row["policy"], row["unit"], *more)


def table(names: str, groups: dict[tuple[Any, ...], Row]) -> list[Row]:
    """One flat line per group, in key order; `names` labels the key's parts."""
    labels = ["arm", "policy", "unit", *names.split()]
    return [
        {**dict(zip(labels, group, strict=True)), **groups[group]}
        for group in sorted(groups, key=lambda parts: [str(part) for part in parts])
    ]


# --- What one run, fight or body is ---------------------------------------------------


def run_class(row: Row) -> str:
    """`cleared`, `death`, `incomplete` or `runner_failure`. The exit code decides nothing."""
    result = row["result"]
    if result is None:
        return "runner_failure"
    if result["status"] == "passed":
        return "cleared"
    return "death" if result["reason"].startswith("game-over:") else "incomplete"


def floors_entered(row: Row) -> list[int]:
    if row["result"] is None:
        return []
    return [
        int(step[6:]) for step in row["result"]["path"] if step.startswith("floor:")
    ]


def floor_state(row: Row, floor: int) -> str:
    return "reached" if floor in floors_entered(row) else "not_reached"


def censored_fight(row: Row) -> Row | None:
    """The fight still open when the run ended, in the shape of an `ends` entry."""
    finish = row.get("finish", {})
    if not finish.get("open"):
        return None
    fight = finish["fight"]
    end: Row = {name: fight[name] for name in ("turns", "presses", "plain_strikes")}
    for part in ("strikes", "rungs", "costs", "counts"):
        end.update(fight[part])
    end["hostiles"] = len(fight["hostiles"])
    # Absent on the legacy build, and left absent.
    if "builds" in fight:
        end["builds"] = list(fight["builds"].values())
    if "counters" in fight:
        end["counters"] = fight["counters"]
    return {"floor": fight["floor"], "end": end, "fatal": False}


def completed_fights(row: Row) -> list[Row]:
    """Every fight the bot closed. A player's death empties the turn queue, so the bot's poll
    closes that fight before the run ends: it is the last one on the last floor, `fatal`."""
    if row["result"] is None:
        return []
    fights = [
        {"floor": int(floor), "end": end, "fatal": False}
        for floor, bucket in row["result"]["pace"].items()
        for end in bucket["ends"]
    ]
    died = run_class(row) == "death" and censored_fight(row) is None
    if died and fights and fights[-1]["floor"] == floors_entered(row)[-1]:
        fights[-1]["fatal"] = True
    return fights


def all_fights(row: Row) -> Iterator[tuple[str, int, Row]]:
    for fight in completed_fights(row):
        yield "fatal" if fight["fatal"] else "survived", fight["floor"], fight["end"]
    if censored := censored_fight(row):
        yield "censored", censored["floor"], censored["end"]


def roster(row: Row, floor: int) -> dict[str, Row]:
    return {body["id"]: body for body in row["seen"]["body"] if body["f"] == floor}


def mix_of(ranks: Iterable[str]) -> str:
    """The generator's name for an encounter holding `ranks`."""
    held = set(ranks)
    if held & set(RARE_RANKS):
        return "rare"
    return "heavies" if "heavy" in held else "grunts"


def group_of(actors: list[str], bodies: dict[str, Row]) -> str:
    """The mix of the one encounter `actors` belong to, else `multiple`, or `unknown` when any
    of them has no encounter on record. The mix is the encounter's, not only who pressed."""
    encounters = {bodies.get(actor, {}).get("encounter") or None for actor in actors}
    if None in encounters or not encounters:
        return "unknown"
    if len(encounters) > 1:
        return "multiple"
    (encounter,) = encounters
    return mix_of(
        body["rank"] for body in bodies.values() if body.get("encounter") == encounter
    )


def rank_of(body: Row | None) -> str:
    if body is None:
        return "unknown"
    if body["special"]:
        return "special"
    return body.get("rank") or "unranked"


def is_plain(strike: Row) -> bool:
    """A landed strike shaped by nothing but attributes and power (`FullRunPace`'s rule)."""
    dealt = strike["dealt"]
    altered = dealt["blocked"] or dealt["type"] or dealt["modified"] or strike["skills"]
    return not altered


def struck_bodies(row: Row) -> list[Row]:
    """Each body the player struck at: `clean`, `unclean` or `incomplete`.

    A clean kill took plain strikes only and they account for all its HP. `hits` are the
    strikes that landed, `swings` also those it dodged, turned or that failed."""
    by_body: dict[tuple[int, str], list[Row]] = defaultdict(list)
    for strike in row["seen"]["strike"]:
        by_body[strike["f"], str(strike["id"])].append(strike)
    out = []
    for (floor, actor), strikes in by_body.items():
        body = roster(row, floor).get(actor)
        landed = [strike for strike in strikes if "dealt" in strike]
        status = "incomplete"
        if any(strike["dealt"]["lethal"] for strike in landed):
            dealt = sum(strike["dealt"]["damage"] for strike in landed[:-1])
            whole = body is not None and math.isclose(
                landed[-1]["dealt"]["target_hp"], body["hp_max"] - dealt
            )
            status = "clean" if whole and all(map(is_plain, landed)) else "unclean"
        out.append(
            {
                "floor": floor,
                "id": actor,
                "rank": rank_of(body),
                "spends": sorted(body.get("spends", [])) if body else [],
                "status": status,
                "hits": len(landed),
                "swings": len(strikes),
            }
        )
    return out


# --- Tables ---------------------------------------------------------------------------


def run_table(rows: list[Row]) -> list[Row]:
    names = (
        "n",
        "cleared",
        "death",
        "incomplete",
        "runner_failure",
        "deaths",
        "fights",
        "fatal",
        "censored",
    )
    groups: dict[tuple[Any, ...], Row] = defaultdict(lambda: dict.fromkeys(names, 0))
    for row in rows:
        line = groups[group_key(row, row["floor"])]
        line["n"] += 1
        line[run_class(row)] += 1
        line["deaths"] += row["result"]["deaths"] if row["result"] else 0
        for kind, _floor, _end in all_fights(row):
            line["censored" if kind == "censored" else "fights"] += 1
            line["fatal"] += kind == "fatal"
    return table("floor", groups)


def descent_table(rows: list[Row]) -> list[Row]:
    names = ("n", "entered", "not_reached", "died", "incomplete")
    groups: dict[tuple[Any, ...], Row] = defaultdict(lambda: dict.fromkeys(names, 0))
    for row in rows:
        if row["unit"] != "descent":
            continue
        for floor in runner.FLOORS:
            line = groups[group_key(row, floor)]
            line["n"] += 1
            line[
                "entered" if floor_state(row, floor) == "reached" else "not_reached"
            ] += 1
            if floors_entered(row)[-1:] == [floor]:
                line["died"] += run_class(row) == "death"
                line["incomplete"] += run_class(row) == "incomplete"
    return table("floor", groups)


def fight_table(rows: list[Row]) -> list[Row]:
    """Rungs, strikes and costs per floor and kind of fight. `counters` is the rungs' sum."""
    groups: dict[tuple[Any, ...], Row] = {}
    for row in rows:
        for kind, floor, end in all_fights(row):
            line = groups.setdefault(
                group_key(row, floor, kind), dict.fromkeys(("fights", "counters"), 0)
            )
            line["fights"] += 1
            for name in FIGHT_FIELDS:
                line[name] = round(line.get(name, 0) + end.get(name, 0), 3)
            line["counters"] += sum(end.get(f"rung_{rung}", 0) for rung in RUNGS)
    return table("floor kind", groups)


def rung_mix_table(rows: list[Row]) -> list[Row]:
    """Counters of the player's strikes by who pressed. Only the merged build reports them."""
    groups: dict[tuple[Any, ...], Row] = {}
    for row in rows:
        for kind, floor, end in all_fights(row):
            for counter in end.get("counters", []):
                group = group_of(counter["contributors"], roster(row, floor))
                line = groups.setdefault(
                    group_key(row, floor, kind, group),
                    {
                        "counters": 0,
                        **dict.fromkeys(RUNGS, 0),
                        "peak_pressure": 0.0,
                        "by_points": {},
                    },
                )
                line["counters"] += 1
                line[counter["rung"]] += 1
                line["peak_pressure"] = max(
                    line["peak_pressure"], round(counter["pressure"], 3)
                )
                points = line["by_points"].setdefault(
                    str(counter.get("points_in_reach", "none")), {}
                )
                points[counter["rung"]] = points.get(counter["rung"], 0) + 1
    return table("floor kind group", groups)


def met_table(rows: list[Row]) -> list[Row]:
    """Completed fights by the mix of the ranked bodies met, with what each cost."""
    groups: dict[tuple[Any, ...], Row] = {}
    for row in rows:
        for fight in completed_fights(row):
            end = fight["end"]
            if not end.get("builds"):
                continue
            group = group_of(
                [build["actor"] for build in end["builds"]], roster(row, fight["floor"])
            )
            line = groups.setdefault(
                group_key(row, fight["floor"], group),
                {
                    "fights": 0,
                    "fatal": 0,
                    "with_downing": 0,
                    "hp_lost": 0.0,
                    "points": 0,
                    **dict.fromkeys(RUNGS, 0),
                },
            )
            line["fights"] += 1
            line["fatal"] += fight["fatal"]
            line["with_downing"] += end["downings"] > 0
            line["hp_lost"] = round(line["hp_lost"] + end["hp_lost"], 3)
            line["points"] += sum(build["points"] for build in end["builds"])
            for rung in RUNGS:
                line[rung] += end[f"rung_{rung}"]
    return table("floor group", groups)


def fell_table(rows: list[Row]) -> list[Row]:
    """Bodies struck by rank and how they ended; `clean_hits` counts clean kills by their hits,
    and `clean_hits_by_guard` splits those by how many `guard` the body bought."""
    groups: dict[tuple[Any, ...], Row] = {}
    for row in rows:
        for body in struck_bodies(row):
            line = groups.setdefault(
                group_key(row, body["floor"], body["rank"]),
                {
                    "struck": 0,
                    "clean": 0,
                    "unclean": 0,
                    "incomplete": 0,
                    "clean_swings": 0,
                    "clean_hits": {},
                },
            )
            line["struck"] += 1
            line[body["status"]] += 1
            if body["status"] != "clean":
                continue
            line["clean_swings"] += body["swings"]
            hits = str(body["hits"])
            line["clean_hits"][hits] = line["clean_hits"].get(hits, 0) + 1
            if body["rank"] in ("unranked", "special"):
                continue
            guards = line.setdefault("clean_hits_by_guard", {}).setdefault(
                str(body["spends"].count("guard")), {}
            )
            guards[hits] = guards.get(hits, 0) + 1
    return table("floor rank", groups)


def pay_table(rows: list[Row]) -> list[Row]:
    """What credited defeats paid. `*_offered` is before the pool's own cap."""
    groups: dict[tuple[Any, ...], Row] = {}
    names = ("defeats", "xp", "healed", "wasted", "body_moved", "mana_moved", "hp_full")
    for row in rows:
        for defeat in row["defeats"]:
            heal = defeat["heal"]
            body = roster(row, defeat["f"]).get(defeat["id"])
            line = groups.setdefault(
                group_key(row, defeat["f"], rank_of(body)), dict.fromkeys(names, 0)
            )
            line["defeats"] += 1
            line["xp"] += defeat["xp"]
            line["healed"] = round(line["healed"] + heal["healed"], 3)
            line["wasted"] = round(line["wasted"] + heal["wasted"], 3)
            # A refund into a full pool moves nothing and announces nothing.
            line["body_moved"] = round(
                line["body_moved"] + defeat.get("body_moved", 0.0), 3
            )
            line["mana_moved"] = round(
                line["mana_moved"] + defeat["mana_after"] - heal["mana"], 1
            )
            line["hp_full"] += heal["healed"] == 0.0
    return table("floor rank", groups)


def share_table(rows: list[Row]) -> list[Row]:
    """The share of the floor's whole pay each defeat paid, as [lowest, highest]: XP against
    `50 + 10 * (floor + tier)`, the heal offered against `heal_on_kill`, and the body and mana
    refunds against `pool_on_defeat` where the pool had room for all of it."""
    groups: dict[tuple[Any, ...], dict[str, list[float]]] = {}
    for row in rows:
        floors = {floor["f"]: floor for floor in row["seen"]["floor"]}
        for defeat in row["defeats"]:
            heal, doc = defeat["heal"], floors[defeat["f"]]
            body = roster(row, defeat["f"]).get(defeat["id"])
            if body is None:
                continue
            got = groups.setdefault(group_key(row, rank_of(body)), defaultdict(list))
            whole_xp = 50 + XP_FLOOR_STEP * (defeat["f"] + body["tier"])
            got["xp"].append(defeat["xp"] / whole_xp)
            got["heal"].append(
                (heal["healed"] + heal["wasted"])
                / (heal["hp_max"] * doc["heal_on_kill"])
            )
            shares = doc["pool_on_defeat"]
            if defeat["body_after"] < heal["body_max"]:
                got["body"].append(
                    defeat.get("body_moved", 0.0) / (heal["body_max"] * shares["body"])
                )
            if defeat["mana_after"] < heal["mana_max"]:
                got["mana"].append(
                    (defeat["mana_after"] - heal["mana"])
                    / (heal["mana_max"] * shares["mana"])
                )
    lines = {
        group: {
            name: {
                "n": len(values),
                "low": round(min(values), 3),
                "high": round(max(values), 3),
            }
            for name, values in got.items()
        }
        for group, got in groups.items()
    }
    return table("rank", lines)


def other_income_table(rows: list[Row]) -> list[Row]:
    """Income that is not a defeat's: listed, never added to `pay_table`. A level-up restores
    HP; the XP for clearing a floor is the game's formula, since no line prints it."""
    groups: dict[tuple[Any, ...], Row] = {}
    for row in rows:
        for index, floor in enumerate(floors_entered(row)):
            if floor > row["floor"] and row["unit"] == "start":
                continue  # Only stepped onto, past the one floor the run was for.
            line = groups.setdefault(
                group_key(row, floor),
                {"runs": 0, "level_ups": 0, "floor_clear_xp": 0, "stand_ups": 0},
            )
            cleared = index < row["result"]["floors"]
            line["runs"] += 1
            line["level_ups"] += row["level_ups"].get(str(floor), 0)
            line["floor_clear_xp"] += (CLEAR_XP_BASE + XP_FLOOR_STEP * floor) * cleared
            line["stand_ups"] += (
                row["panels"].get(str(floor), {}).get("struggle_success", 0)
            )
    return table("floor", groups)


def expected_rates(archetype: str, rank: str) -> tuple[int, tuple[float, ...]]:
    """The leading reaction's index and the row between equals (`Clash.base_rates`)."""
    rates = BASE_RATES[archetype]
    lead = rates.index(max(rates))
    if rank not in RARE_RANKS:
        return lead, rates
    return lead, tuple(
        rate * (RARE_LEAD if index == lead else RARE_OTHER)
        for index, rate in enumerate(rates)
    )


def reaction_table(rows: list[Row]) -> list[Row]:
    """What bodies drew when struck. A strike with no draw (`met_by` absent) or that spent an
    opening is in no rate. `expected_*` is the mean row between equals, with no attribute gap."""
    groups: dict[tuple[Any, ...], Row] = {}
    names = ("drawn", "none", *REACTIONS, "lead", "expected_lead", "expected_other")
    for row in rows:
        for strike in row["seen"]["strike"]:
            body = roster(row, strike["f"]).get(str(strike["id"]))
            if (
                "met_by" not in strike
                or strike.get("opening")
                or body is None
                or body["special"]
            ):
                continue
            lead, rates = expected_rates(body["archetype"], rank_of(body))
            line = groups.setdefault(
                group_key(row, rank_of(body)), dict.fromkeys(names, 0)
            )
            line["drawn"] += 1
            line[strike["met_by"]] += 1
            line["lead"] += strike["met_by"] == REACTIONS[lead]
            line["expected_lead"] += rates[lead]
            line["expected_other"] += sum(rates) - rates[lead]
    for line in groups.values():
        for name in ("expected_lead", "expected_other"):
            line[name] = round(line[name] / line["drawn"], 4)
    return table("rank", groups)


def blow_table(rows: list[Row]) -> list[Row]:
    """Big blows bought, on bodies met in a completed fight, refused, swung and landed."""
    groups: dict[tuple[Any, ...], Row] = {}
    for row in rows:
        buyers = {
            (body["f"], body["id"])
            for body in row["seen"]["body"]
            if "big_blow" in body.get("spends", [])
        }
        met = {
            (fight["floor"], build["actor"])
            for fight in completed_fights(row)
            for build in fight["end"].get("builds", [])
        }
        for floor in sorted({floor for floor, _actor in buyers}):
            line = groups.setdefault(
                group_key(row, floor),
                dict.fromkeys(("bought", "met", "refused", "swung", "landed"), 0),
            )
            line["bought"] += sum(where == floor for where, _actor in buyers)
            line["met"] += sum(where == floor for where, _actor in buyers & met)
            for blow in row["seen"]["blow"]:
                if blow["f"] != floor or not blow["striking"]:
                    continue
                line["swung" if blow["thrown"] else "refused"] += 1
                line["landed"] += blow["thrown"] and blow["outcome"] == "success"
    return table("floor", groups)


def build_table(rows: list[Row]) -> list[Row]:
    """Ranked bodies struck at, by rank and what their points bought."""
    groups: dict[tuple[Any, ...], Row] = {}
    for row in rows:
        for body in struck_bodies(row):
            if body["rank"] in ("unranked", "special", "unknown"):
                continue
            line = groups.setdefault(
                group_key(row, body["rank"], "+".join(body["spends"])),
                {
                    "struck": 0,
                    "clean": 0,
                    "unclean": 0,
                    "incomplete": 0,
                    "clean_hits": 0,
                    "clean_swings": 0,
                },
            )
            line["struck"] += 1
            line[body["status"]] += 1
            if body["status"] == "clean":
                line["clean_hits"] += body["hits"]
                line["clean_swings"] += body["swings"]
    return table("rank spends", groups)


def spend_table(rows: list[Row]) -> list[Row]:
    """Completed fights with and without each spend among the bodies met. Association only:
    the fights with a spend also hold more points."""
    groups: dict[tuple[Any, ...], Row] = {}
    names = ("fights", "fatal", "with_downing", "hp_lost", "points")
    for row in rows:
        for fight in completed_fights(row):
            end = fight["end"]
            if not end.get("builds"):
                continue
            for spend in SPENDS:
                has = any(spend in build["spends"] for build in end["builds"])
                line = groups.setdefault(
                    group_key(row, fight["floor"], spend, has), dict.fromkeys(names, 0)
                )
                line["fights"] += 1
                line["fatal"] += fight["fatal"]
                line["with_downing"] += end["downings"] > 0
                line["hp_lost"] = round(line["hp_lost"] + end["hp_lost"], 3)
                line["points"] += sum(build["points"] for build in end["builds"])
    return table("floor spend present", groups)


def census_table(rows: list[Row]) -> list[Row]:
    """What the generator placed, each (floor, seed) once, off the plain one-floor starts."""
    floors: dict[int, list[Row]] = defaultdict(list)
    for row in rows:
        if row["arm"] == "head" and row["policy"] == "plain" and row["unit"] == "start":
            floors[row["floor"]].append(row)
    out = []
    for floor, starts in sorted(floors.items()):
        placed, largest, reserved = [], [], []
        mixes: Counter[str] = Counter()
        ranks: Counter[str] = Counter()
        spends: Counter[str] = Counter()
        by_bias: dict[str, Counter[str]] = defaultdict(Counter)
        for row in starts:
            doc = next(doc for doc in row["seen"]["floor"] if doc["f"] == floor)
            encounters: dict[str, list[Row]] = defaultdict(list)
            for body in roster(row, floor).values():
                if body.get("encounter"):
                    encounters[body["encounter"]].append(body)
            placed.append(doc["point_total"])
            largest.append(
                max(
                    sum(body["points"] for body in held) for held in encounters.values()
                )
            )
            for name, held in encounters.items():
                mix = mix_of(body["rank"] for body in held)
                mixes[mix] += 1
                by_bias[doc.get("bias") or "none"][mix] += 1
                ranks.update(body["rank"] for body in held)
                spends.update(spend for body in held for spend in body["spends"])
                if name == f"encounter:{floor}:0":
                    # D-ENCOUNTER's reserved encounter, pressing on a neutral `con` of 50.
                    reserved.append(
                        sum(
                            body["points"]
                            / (1 + math.exp((50 - body["attributes"]["str"]) / 25))
                            for body in held
                        )
                    )
        out.append(
            {
                "floor": floor,
                "source": "bundled" if floor < BUNDLED_FLOORS else "generated",
                "floors": len(starts),
                "pool": 20 + 2 * floor,
                "placed_min": min(placed),
                "placed_max": max(placed),
                "largest": max(largest),
                "encounters": mixes.total(),
                "grunts": mixes["grunts"],
                "heavies": mixes["heavies"],
                "rare": mixes["rare"],
                "biased": sum(counts[bias] for bias, counts in by_bias.items()),
                "by_bias": {bias: dict(counts) for bias, counts in by_bias.items()},
                "bodies": ranks.total(),
                "heavy_bodies": ranks["heavy"],
                "rares": ranks["rare"] + ranks["unique"],
                "uniques": ranks["unique"],
                "spends": dict(spends),
                "reserved_pressure_min": round(min(reserved), 4),
                "reserved_pressure_max": round(max(reserved), 4),
            }
        )
    return out


# --- Checks on the captures ------------------------------------------------------------


def check_keys(rows: list[Row]) -> list[str]:
    planned = {runner.key(job) for job in runner.plan()}
    seen = Counter(runner.key(row) for row in rows)
    return [
        *(f"missing run {key}" for key in sorted(planned - seen.keys())),
        *(f"unplanned run {key}" for key in seen.keys() - planned),
        *(f"duplicate run {key}" for key, count in seen.items() if count > 1),
    ]


def check_paths(rows: list[Row]) -> list[str]:
    return [
        f"{label(row)}: holds a local path"
        for row in rows
        if LOCAL_PATH.search(json.dumps(row))
    ]


def agrees(one: Any, two: Any) -> bool:
    """Equal on every key both sides have; lists must match in length."""
    if isinstance(one, dict) and isinstance(two, dict):
        return all(agrees(one[name], two[name]) for name in one.keys() & two.keys())
    if isinstance(one, list) and isinstance(two, list):
        return len(one) == len(two) and all(map(agrees, one, two))
    return bool(one == two)


def check_t1(rows: list[Row]) -> list[str]:
    """T1's instrumentation changed no plain-policy outcome both builds report."""
    legacy = {
        (row["unit"], row["floor"], row["seed"]): row["result"]
        for row in rows
        if row["arm"] == "legacy" and row["policy"] == "plain" and not row["observed"]
    }
    problems = []
    for row in rows:
        other = legacy.get((row["unit"], row["floor"], row["seed"]))
        if row["arm"] != "pre-t1" or other is None:
            continue
        mine = row["result"]
        same = all(mine[name] == other[name] for name in SHARED_RESULT)
        if (
            not same
            or mine["pace"].keys() != other["pace"].keys()
            or not agrees(mine["pace"], other["pace"])
        ):
            problems.append(f"{label(row)}: differs from the instrumented baseline")
    return problems


def check_lethal_paid(row: Row) -> list[str]:
    paid = {(defeat["f"], defeat["id"]) for defeat in row["defeats"]}
    return [
        f"{label(row)}: lethal strike on {strike['id']} (floor {strike['f']}) paid no XP"
        for strike in row["seen"]["strike"]
        if strike.get("dealt", {}).get("lethal")
        and (strike["f"], strike["id"]) not in paid
    ]


def check_plain(row: Row) -> list[str]:
    """The observer's plain strikes in a fight are the bot's, the open fight's included."""
    reported: dict[int, list[float]] = defaultdict(list)
    for _kind, floor, end in all_fights(row):
        reported[floor].extend(sample["damage"] for sample in end["plain_strikes"])
    observed: dict[int, list[float]] = defaultdict(list)
    for strike in row["seen"]["strike"]:
        if (
            strike["in"]
            and strike["outcome"] == "success"
            and "dealt" in strike
            and is_plain(strike)
        ):
            observed[strike["f"]].append(strike["dealt"]["damage"])
    return [
        f"{label(row)}: floor {floor} plain strikes do not reconcile"
        for floor in reported.keys() | observed.keys()
        if reported[floor] != observed[floor]
    ]


def check_costs(row: Row) -> list[str]:
    """Per floor, the fights' heal, waste and body refund are the defeats' own."""
    sums: dict[tuple[int, str], float] = defaultdict(float)
    fights = 0
    for _kind, floor, end in all_fights(row):
        fights += 1
        for name in ("hp_healed", "heal_wasted", "body_refunded"):
            sums[floor, name] += end[name]
    for defeat in row["defeats"]:
        if defeat["heal"]["in"]:
            sums[defeat["f"], "hp_healed"] -= defeat["heal"]["healed"]
            sums[defeat["f"], "heal_wasted"] -= defeat["heal"]["wasted"]
            sums[defeat["f"], "body_refunded"] -= defeat.get("body_moved", 0.0)
    # Each fight's figure is rounded to three decimals.
    slack = 0.0005 * fights + 1e-6
    return [
        f"{label(row)}: floor {floor} {name} is off by {off:.4f}"
        for (floor, name), off in sums.items()
        if abs(off) > slack
    ]


def check_deaths(row: Row) -> list[str]:
    """A dead run ended in a fight that downed the player, or one is still open."""
    if run_class(row) != "death" or censored_fight(row) is not None:
        return []
    if any(
        fight["fatal"] and fight["end"]["downings"] > 0
        for fight in completed_fights(row)
    ):
        return []
    return [
        f"{label(row)}: died, and no fight on its last floor downed the player last"
    ]


def verify(rows: list[Row]) -> list[str]:
    problems = [
        problem
        for check in (check_keys, check_paths, check_twins, check_t1)
        for problem in check(rows)
    ]
    for row in rows:
        if row["observed"] and row["result"] is not None:
            for check_row in (
                check_lethal_paid,
                check_plain,
                check_costs,
                check_deaths,
            ):
                problems += check_row(row)
    return problems


TABLES: dict[str, Callable[[list[Row]], list[Row]]] = {
    "runs": run_table,
    "descents": descent_table,
    "fights": fight_table,
    "rungs_by_mix": rung_mix_table,
    "fights_by_mix": met_table,
    "strikes_to_fell": fell_table,
    "pay": pay_table,
    "pay_shares": share_table,
    "other_income": other_income_table,
    "reactions": reaction_table,
    "big_blows": blow_table,
    "builds": build_table,
    "spends": spend_table,
    "census": census_table,
}


def load(paths: list[Path]) -> list[Row]:
    rows: list[Row] = []
    for path in paths:
        with gzip.open(path, "rt", encoding="utf-8") as lines:
            rows += [json.loads(line) for line in lines]
    return rows


def dump(tables: dict[str, list[Row]]) -> str:
    """JSON with one line per table line, so a diff reads."""
    parts = [
        f"{json.dumps(name)}: [\n"
        + ",\n".join(json.dumps(line) for line in lines)
        + "\n]"
        for name, lines in tables.items()
    ]
    return "{\n" + ",\n".join(parts) + "\n}\n"


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--rows", type=Path, nargs="+", required=True)
    parser.add_argument("--out", type=Path)
    parser.add_argument("--verify", action="store_true")
    args = parser.parse_args()
    rows = load(args.rows)
    print(f"rows: {len(rows)}, classes: {dict(Counter(map(run_class, rows)))}")
    print(f"log lines containing ERROR: {sum(row['error_lines'] for row in rows)}")
    if args.verify:
        problems = verify(rows)
        print("\n".join(problems[:40]))
        print(f"verify: {len(problems)} problems")
        if problems:
            return 1
    if args.out:
        # One observed row per run; the unobserved twins only check it.
        watched = [row for row in rows if row["observed"]]
        args.out.write_text(
            dump({name: build(watched) for name, build in TABLES.items()}),
            encoding="utf-8",
        )
    return 0


if __name__ == "__main__":
    sys.exit(main())
