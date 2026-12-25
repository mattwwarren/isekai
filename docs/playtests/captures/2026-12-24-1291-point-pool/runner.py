"""Run the #1291 matrix, one JSON row per run. Stdlib only; extends the #1283 runner.

usage: python3 -B runner.py --tree head=<abs path> --tree head-obs=<abs path> ... \
           --commit head=<sha> ... --data <abs dir> --out <dir> [--jobs N] [--pilot]

A tree named `<arm>-obs` is the arm's observed copy (`observer-hook.patch`). `--data` holds
one Godot data dir per tree. Writes `<out>/<arm>_runs.jsonl.gz` and the raw logs under
`<out>/logs`, which are not committed. Set GODOT to override the binary.
"""

import argparse
import gzip
import hashlib
import json
import os
import re
import subprocess
import sys
import time
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path
from typing import Any

Row = dict[str, Any]

SEEDS = [*range(1, 21), 42]
FLOORS = range(10)
POLICIES = {
    "head": ("plain", "defend"),
    "legacy": ("plain", "defend"),
    "pre-t1": ("plain",),
}
OBSERVED = {"head": (False, True), "legacy": (False, True), "pre-t1": (False,)}
OBSERVED_SUFFIX = "-obs"
TIMEOUT_S = 600
# Concatenations of the per-fight lists under `ends`, so stored once.
FLOOR_COPIES = ("plain_strikes", "builds", "counters")

FLOOR_LINE = re.compile(r"^FULL_RUN_FLOOR floor=(\d+) ")
GAIN_LINE = re.compile(r"^progress: gained (\d+) XP for defeating (\S+)")
REFUND_LINE = re.compile(
    r"^progress: defeat refund victor=\S+ body=(-?[\d.]+) mana=(-?[\d.]+)"
)
LEVEL_LINE = re.compile(r"^progress: player:\S+ level-up \d+ awards ")
PANEL_LINE = re.compile(r"^panel_resolved: player:\S+ (\S+) (\S+)")


def key(row: Row) -> tuple[Any, ...]:
    return tuple(
        row[name] for name in ("arm", "policy", "unit", "floor", "seed", "observed")
    )


def label(row: Row) -> str:
    return "/".join(str(part) for part in key(row))


def plan() -> list[Row]:
    """Every run of the matrix: 21 seeds times 10 one-floor starts and one descent."""
    units = [("start", floor) for floor in FLOORS] + [("descent", 0)]
    return [
        {
            "arm": arm,
            "policy": policy,
            "unit": unit,
            "floor": floor,
            "seed": seed,
            "observed": observed,
        }
        for arm, policies in POLICIES.items()
        for policy in policies
        for unit, floor in units
        for seed in SEEDS
        for observed in OBSERVED[arm]
    ]


def parse(log: str, first_floor: int) -> Row:
    """What one log says. Absent observations stay absent: nothing here writes a zero for them."""
    floor = first_floor
    out: Row = {
        "result": None,
        "defeats": [],
        "level_ups": {},
        "panels": {},
        "error_lines": 0,
    }
    events: list[str] = []
    seen: dict[str, list[Row]] = {"floor": [], "body": [], "strike": [], "blow": []}
    dealt: Row | None = None
    level_ups_before = 0
    for line in log.splitlines():
        if "ERROR" in line:
            out["error_lines"] += 1
        if line.startswith("event: "):
            events.append(line)
        elif found := FLOOR_LINE.match(line):
            floor = int(found[1])
        elif LEVEL_LINE.match(line):
            # Printed just before the defeat line, or the floor clear, that paid for it.
            out["level_ups"][str(floor)] = out["level_ups"].get(str(floor), 0) + 1
            level_ups_before += 1
        elif line.startswith("FULL_RUN_CLEAR "):
            level_ups_before = 0
        elif found := GAIN_LINE.match(line):
            out["defeats"].append(
                {
                    "f": floor,
                    "id": found[2],
                    "xp": int(found[1]),
                    "level_ups": level_ups_before,
                }
            )
            level_ups_before = 0
        elif found := REFUND_LINE.match(line):
            out["defeats"][-1].update(
                body_after=float(found[1]), mana_after=float(found[2])
            )
        elif found := PANEL_LINE.match(line):
            panels = out["panels"].setdefault(str(floor), {})
            name = f"{found[1]}_{found[2]}"
            panels[name] = panels.get(name, 0) + 1
        elif line.startswith("FULL_RUN_RESULT "):
            out["result"] = json.loads(line.split(" ", 1)[1])
        elif line.startswith("E1 "):
            record = json.loads(line[3:])
            kind = record.pop("k")
            if kind in ("floor", "body", "blow"):
                seen[kind].append(record)
            elif kind == "dealt":
                dealt = record
            elif kind == "strike":
                # The blow is announced before its Event; a strike that never reached has none.
                if dealt is not None:
                    record["dealt"] = {
                        name: dealt[name]
                        for name in dealt
                        if name not in ("f", "in", "id")
                    }
                dealt = None
                seen["strike"].append(record)
            elif kind == "heal":
                out["defeats"][-1]["heal"] = record
            elif kind == "refund":
                out["defeats"][-1]["body_moved"] = record["body"]
            elif kind == "finish":
                out["finish"] = record
    out["events"] = len(events)
    out["events_sha256"] = hashlib.sha256("\n".join(events).encode()).hexdigest()
    if seen["floor"]:
        out["seen"] = seen
    return out


def compact(result: Row) -> Row:
    """Drop the floor-level copies of the per-fight lists, after checking they are copies."""
    for floor, bucket in result["pace"].items():
        for name in FLOOR_COPIES:
            joined = [item for end in bucket["ends"] for item in end.get(name, [])]
            if name in bucket and bucket[name] != joined:
                message = f"floor {floor} {name} is not the concatenation of its fights"
                raise ValueError(message)
            bucket.pop(name, None)
    return result


def without_frames(result: Row | None) -> Row | None:
    return result and {
        name: value for name, value in result.items() if name != "frames"
    }


def check_twins(rows: list[Row]) -> list[str]:
    """Neutrality: the observer changes no outcome, and a run repeats."""
    observed = {key(row)[:-1]: row for row in rows if row["observed"]}
    problems = []
    for row in rows:
        twin = observed.get(key(row)[:-1])
        if row["observed"] or twin is None:
            continue
        differ = [name for name in ("exit", "events_sha256") if row[name] != twin[name]]
        if without_frames(row["result"]) != without_frames(twin["result"]):
            differ.append("result")
        if differ:
            problems.append(f"{label(row)}: observed twin differs on {differ}")
    return problems


def run_one(
    job: Row, trees: dict[str, Path], commits: dict[str, str], data: Path, logs: Path
) -> Row:
    tree = job["arm"] + (OBSERVED_SUFFIX if job["observed"] else "")
    command = [
        os.environ.get("GODOT") or str(Path("~/.local/bin/godot").expanduser()),
        "--headless",
        "--path",
        str(trees[tree] / "game"),
        "--max-fps",
        "0",
        "--fixed-fps",
        "60",
        "--",
        "--server",
        "--port=0",
        "--bot=full-run",
        "--bot-seed=1",
        f"--floor={job['floor']}",
        f"--run-floors={10 if job['unit'] == 'descent' else 1}",
        f"--seed={job['seed']}",
        "--world=world-1",
        "--skip-intro",
        "--spawn-attributes",
    ]
    if job["policy"] == "defend":
        command.append("--bot-defend")
    log_path = logs / ("_".join(str(part) for part in key(job)) + ".log")
    exit_code: int | None = None
    with log_path.open("w", encoding="utf-8") as log:
        try:
            exit_code = subprocess.run(
                command,
                env={**os.environ, "XDG_DATA_HOME": str(data / tree)},
                stdout=log,
                stderr=subprocess.STDOUT,
                timeout=TIMEOUT_S,
                check=False,
            ).returncode
        except subprocess.TimeoutExpired:
            print(f"timeout after {TIMEOUT_S}s: {key(job)}", flush=True)
    parsed = parse(log_path.read_text(encoding="utf-8", errors="replace"), job["floor"])
    if parsed["result"] is None:
        print(f"runner_failure exit={exit_code}: {key(job)}", flush=True)
    return {**job, "commit": commits[job["arm"]], "exit": exit_code, **parsed}


def write(path: Path, rows: list[Row]) -> None:
    text = "".join(
        json.dumps(row, sort_keys=True, separators=(",", ":")) + "\n" for row in rows
    )
    path.write_bytes(gzip.compress(text.encode(), compresslevel=9, mtime=0))


def pairs(values: list[str]) -> dict[str, str]:
    return dict(value.split("=", 1) for value in values)


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--tree", action="append", required=True)
    parser.add_argument("--commit", action="append", required=True)
    parser.add_argument("--data", type=Path, required=True)
    parser.add_argument("--out", type=Path, required=True)
    parser.add_argument("--jobs", type=int, default=8)
    parser.add_argument(
        "--pilot", action="store_true", help="seed 1, floors 0, 5, 9 and a descent"
    )
    args = parser.parse_args()
    trees = {arm: Path(path) for arm, path in pairs(args.tree).items()}
    commits = pairs(args.commit)
    logs = args.out / "logs"
    logs.mkdir(parents=True, exist_ok=True)
    jobs = plan()
    if args.pilot:
        jobs = [
            job
            for job in jobs
            if job["seed"] == 1
            and (job["unit"] == "descent" or job["floor"] in (0, 5, 9))
        ]

    started = time.monotonic()
    with ThreadPoolExecutor(args.jobs) as pool:
        rows = list(
            pool.map(lambda job: run_one(job, trees, commits, args.data, logs), jobs)
        )
    elapsed = time.monotonic() - started
    print(
        f"runs={len(rows)} jobs={args.jobs} wall_s={elapsed:.1f} job_s_per_run={elapsed * args.jobs / len(rows):.2f}"
    )

    # Raw twins first: compaction must not be what makes them agree.
    problems = check_twins(rows)
    for problem in problems:
        print(problem)
    for row in rows:
        if row["result"] is not None:
            compact(row["result"])
    for arm in POLICIES:
        write(
            args.out / f"{arm.replace('-', '_')}_runs.jsonl.gz",
            [row for row in sorted(rows, key=key) if row["arm"] == arm],
        )
    return 1 if problems else 0


if __name__ == "__main__":
    sys.exit(main())
