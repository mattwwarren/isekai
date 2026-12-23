# The expected strike per floor — 2026-12-23

Ticket `#1283` (RFC 0021 T2, [the point pool](../rfcs/0021-the-point-pool.md)).
This report measures what one plain player strike deals on floors 0 to 9 and
proposes the per-floor expected strike. It recommends; the operator decides. No
code, tuning value or contract fixture changes.

Read the bot runs as a diagnostic sample of one scripted bot, not a player
model (`docs/evaluations/README.md`). The bot runs offline on basic verbs with
no skill ledger. Nothing in them says a floor is balanced or how a person plays.

## Commit, seeds, commands

- **Commit**: `00165eb7f39e4c5039d991b7a0ff2b5ba39d1695` (`origin/main` when the
  runs were taken).
- **Godot** `4.7.2.stable.official.ed1daf0bf`, headless.
- **Flags**, per-floor runs (`F` is 0 to 9):

  ```bash
  env XDG_DATA_HOME=<per-worktree dir> godot --headless --path game \
    --max-fps 0 --fixed-fps 60 -- \
    --server --port=0 --bot=full-run --bot-seed=1 \
    --floor=F --run-floors=1 --seed=<S> --world=world-1 --skip-intro \
    --spawn-attributes
  ```

  Full descents use `--floor=0 --run-floors=10`. No `--max` or `--max-stats`
  (they set strike power to 1000), no `--oracle`, no `--bot-ledger`.
- **Seeds** 1 to 20 and 42 (21), two repeats each: 420 per-floor runs and 42
  descents.
- **`--spawn-attributes`** is on because offline hostiles have no attribute
  block without it (it defaults to off), and then `con` does not follow the
  floor. See "Conditions on the table".
- Floors 0 to 2 are the bundled `game/floors/local/floor_N.json`, with no blocks,
  so their `con` reads 50 and seeds do not vary them. Floors 3 to 9 are generated
  from the run seed.
- The worktree's first import printed `ERROR` lines; a second import printed
  none. No run log has a line containing `ERROR`.

## Definitions

- **Plain strike**: the basic strike with no block, damage type, fired skill,
  timed modifier or power surge (`game/tools/bot/full_run_pace.gd`,
  `_on_strike_dealt` and `_note_plain_strike`).
- **Ordinary body**: a non-special hostile with no `guard` spend. Boss, bravest
  and persona are excluded (`_is_special`).
- **Expected strike `E(f)`**: the plain strike of a player with `str` 50, power
  12, no placed points and no proficiency against `con` exactly at floor `f`'s
  attribute base, rounded down. Rounded down because D-RANK says a player who
  deals less than `E` will see grunts survive.
- **The formula** (`game/combat/strike_swing.gd:84-86,116-121`,
  `game/combat/gap_curve.gd:16`, `contract/schema/common.json:96`):

  ```
  damage  = strike.power * 2 * gap(attacker str, target con)   (no rounding)
  gap(a,b) = 1 / (1 + exp(-(a - b) / 25))
  con base = 50 + max(0, f - 4)          (floors/curves.py, attribute_base)
  E(f)     = floor(24 * gap(50, min(100, con base)))
  ```

## Proposed table

`hp` is `5 * strikes * E // 6` for grunt, heavy and rare
(`floors/encounters.py`, `rank_hp_max`). "Worst grunt" is the damage at `con` =
base + 8 (`GRUNT_CON_MARGIN`). Samples are ordinary plain strikes from the
per-floor runs of repeat 1.

```
floor con   samples  sampled damage          damage   E   hp            worst grunt
      base           min    median  max      at base      grunt/hvy/rare damage falls
0     50     63      12.000 12.000  12.000   12.000   12  10/20/50      10.096 yes
1     50    188      12.000 12.000  12.000   12.000   12  10/20/50      10.096 yes
2     50     63      12.000 12.000  12.000   12.000   12  10/20/50      10.096 yes
3     50    446      10.331 12.000  13.669   12.000   12  10/20/50      10.096 yes
4     50    501      10.331 12.000  13.669   12.000   12  10/20/50      10.096 yes
5     51    460      10.096 11.520  13.433   11.760   11   9/18/45       9.863 yes
6     52    170      10.567 11.760  13.196   11.520   11   9/18/45       9.631 yes
7     53    116       9.631 11.042  12.719   11.281   11   9/18/45       9.402 yes
8     54     95       9.402 10.804  12.240   11.042   11   9/18/45       9.174 yes
9     55     89      10.096 10.804  12.240   10.804   10   8/16/41       8.948 yes
```

- **Every ordinary sample matches the formula**: 4111 samples across all runs
  (34 more are special), worst difference 3.9e-14. Every per-floor sample has
  `str` 50 and power 12.
- **Spread**: sampled `con` base runs from base - 7 to base + 7 on floors 3 and
  4, and stays inside that range on floors 5 to 9. Each floor has samples at
  `con` = base: 63, 188, 63, 46, 51, 41, 23, 13, 14 and 7 for floors 0 to 9.
- **Every sampled strike is at least that floor's grunt hp.**
- **Contrast with today's flat 12**: grunt hp is 10 on every floor, and the
  worst-grunt damage is below it from floor 5 (9.863).
- **Hand check** of `24 / (1 + exp((base - 50) / 25))`: floor 4 gives 12.000000,
  floor 5 11.760032, floor 9 10.803984. `balance.gap.gap` gives the same values.

**Heavy check**: two strikes at `con` base + 7 reach heavy hp, and one strike at
base - 7 does not.

```
floor  heavy hp  two strikes at base+7  one strike at base-7
0-4       20            20.662                13.669
5         18            20.192                13.433
6         18            19.726                13.196
7         18            19.263                12.958
8         18            18.804                12.719
9         16            18.348                12.480
```

**Rare check**: D-RANK gives a rare, and a unique (same as rare), 5 clean
strikes. Under this table four strikes already reach rare hp on some floors.
Damage of four strikes, with `yes` where it reaches rare hp:

```
floor  rare hp  four at con = base  four at base-7
0-2       50          48.000 no          -
3-4       50          48.000 no     54.676 yes
5         45          47.040 yes    53.733 yes
6         45          46.081 yes    52.784 yes
7         45          45.123 yes    51.832 yes
8         45          44.168 no     50.877 yes
9         41          43.216 yes    49.919 yes
```

So a rare or unique falls in 4 clean strikes, not 5:

- at `con` = floor base, on floors 5, 6, 7 and 9;
- at `con` = base - 7, on floors 3 to 9 (floors 0 to 2 read `con` 50, so that
  case does not occur there).

A heavy or rare with a `guard` spend is tougher by design and is not covered by
`E`.

## Deeper floors

The proposal is the same formula on every floor, so `E` keeps falling while
`con` rises, and stops at floor 54 where `con` reaches 100.

```
floor  con base  damage at base   E   grunt/heavy/rare hp  worst grunt
10        56        10.567       10        8/16/41            8.725
15        61         9.402        9        7/15/37            7.648
20        66         8.286        8        6/13/33            6.645
30        76         6.268        6        5/10/25            4.902
31        77         6.084        6        5/10/25            4.748
37        83         5.060        5        4/8/20             3.899
54       100         2.861        2        1/3/8              2.861
```

- **Rounding exceptions**: of floors 0 to 100, the worst grunt survives one
  plain strike only on floors 30, 31 and 37. Integer rounding of `E` and of hp
  causes it.
- **Rejected alternative, "hold at 10"**: keeping `E` at 10 past floor 9 keeps
  grunt hp at 8. The worst grunt then survives from floor 14, and a grunt at the
  floor's base survives from floor 22 (arithmetic).

## Growth on both sides

The proposed number is **L0**. L1 and L2 are **modeled, not measured**; they use
the oracle's own functions (script below) and do not feed `E`.

- **L0**: only hostile `con` grows.
- **L1**: plus the player's `str`, use-derived and from placed points.
- **L2**: plus proficiency on `verb.strike.power`.

Inputs, one rule for every floor:

- **Strikes before floor f** is the sum over floors 0 to f-1 of the median
  `strikes_landed` of the per-floor runs. It is a **sum of per-floor medians**,
  not a measured descent. Floors 6 to 9 undercount, because every per-floor run
  there ended in game over, so their terms are partial.
- **Weighted use** is that count times 1 or 4 (`DIFFICULTY_MIN`,
  `DIFFICULTY_MAX`), for a user who only strikes.
- **Placed points** are 0, or 3 per level-up all into `str`, capped at 20
  (`PLACED_CEILING`). Level-ups are the descents' median up to floor 5, the
  deepest floor every descent entered. Floors 6 to 9 are **replayed**: per floor,
  the median defeat XP of the per-floor runs plus the clear award
  `25 + floor * 10`, assuming every floor is cleared. The replay matches the
  descent median on floors 0 to 5. The median defeat XP on floors 7 to 9 is 0, so
  the replay undercounts there; the cap is already reached at 7 level-ups.

```
floor  strikes before          level-ups        points
       sum of     descents     replay  descents
       medians    (runs)
0          0        0 (21)        0       0          0
1          3        3 (21)        0       0          0
2         12       12 (21)        1       1          3
3         15       15 (21)        2       2          6
4         39       39 (21)        4       4         12
5         66       66 (21)        5       5         15
6         94       93 (18)        7       -         20
7        104        -             7       -         20
8        110        -             7       -         20
9        116        -             7       -         20
```

Damage against `con` at the floor base. Each pair is "no placed points / all
points into `str`".

```
floor  L0      weighted use = strikes x 1             weighted use = strikes x 4
               L1               L2                    L1               L2
0      12.000  12.000/12.000    12.000/12.000         12.000/12.000    12.000/12.000
1      12.000  12.010/12.010    12.127/12.127         12.048/12.048    12.223/12.223
2      12.000  12.048/12.767    12.223/12.953         12.464/13.181    13.282/14.046
3      12.000  12.065/13.497    12.265/13.720         12.767/14.184    14.081/15.644
4      12.000  12.303/15.110    12.866/15.802         15.679/18.067    23.136/26.660
5      11.760  12.721/16.144    14.334/18.191         15.640/18.556    23.457/27.831
6      11.520  13.657/17.907    17.378/22.785         15.422/19.201    23.134/28.802
7      11.281  13.851/18.055    18.370/23.946         15.201/19.046    22.801/28.569
8      11.042  13.849/18.054    18.772/24.472         14.977/18.887    22.465/28.330
9      10.804  13.822/18.033    19.096/24.914         14.750/18.724    22.125/28.086
```

Under L2 at weight 4, one strike on floors 4 to 9 reaches the proposed heavy hp.
A player who grows like that would drop heavies in one strike; that is a tuning
question this report does not answer.

## What the runs show besides the table

- **Per-floor runs** (one fresh player per floor):

  ```
  floor  runs  cleared  deaths  strikes landed  plain samples
  0       21     21       0           63             63
  1       21     21       0          188            188
  2       21     21       0           63             63
  3       21     19       2          476            446
  4       21     20       1          552            501
  5       21     17       4          548            474
  6       21      0      21          204            170
  7       21      0      21          123            116
  8       21      0      21          112             95
  9       21      0      21          108             89
  ```

  Every run has at least one plain sample except two on floor 9. "Plain samples"
  counts special bodies too: 14 of floor 5's are a bravest, left out of the
  table.
- **Landed strikes without a sample**: from floor 3 the samples are fewer than
  the landed strikes. The sampler drops blocked, typed, surged, modified and
  skill strikes; the results do not say which applied to each dropped strike.
- **Descents** all ended in game over: 18 of 21 on floor 6, and seeds 5, 6 and 11
  on floor 5.
- **Repeats** agree on `pace`, `status`, `floors` and `deaths` in all 231 pairs.
- **Raw results**:
  `captures/2026-12-23-1283-expected-strike/full_run_results.jsonl`, 231 lines
  (repeat 1: 210 per-floor, 21 descents). Each has the commit, floor or
  `"descent"`, seed, repeat, the run's `FULL_RUN_RESULT` with sorted keys,
  level-ups and defeat XP by the floor they happened on, and the count of log
  lines containing `ERROR`.

## What the bot cannot show

- Attribute points a person would place.
- Use-derived attributes and proficiency; they exist only with an oracle.
- Skills, infusion and typed strikes.
- Run upgrades in per-floor runs (fresh player), such as `Executioner` (+6
  power), and the dark-energy surge.
- Ranked bodies and spends offline (RFC 0021 B1 and B3 are not in this path).
- The oracle's own floors.
- A full descent past floor 6.
- Bodies a dead run never reached: samples from such runs cover only the bodies
  it struck.
- Bosses and social verbs.

## Conditions on the table

With spawn attributes off, hostiles have no block and read `con` 50, so a plain
strike deals 12 on every floor. The table then undershoots: grunts still fall,
and on floors 5 to 9 a rare or unique falls in 4 strikes, not 5 (48 damage
against rare hp 45 on floors 5 to 8 and 41 on floor 9).

## Reproducing

This report and its captures do not exist at the commit above. First save the
three scripts below in a scratch directory outside the tracked tree, named by
its absolute path. Then check out that commit and, from the repo root:

```bash
env XDG_DATA_HOME="$(git rev-parse --path-format=absolute --git-path isekai-godot-data)" \
  godot --headless --path game --import
python3 -I <scratch>/runner.py <scratch>
python3 -I <scratch>/aggregate.py <scratch>/repeat1.jsonl <scratch>/repeat2.jsonl
cd oracle && uv run python - <scratch>/repeat1.jsonl < <scratch>/model.py
```

`repeat1.jsonl` is the committed captures file. The runner gives Godot the same
`XDG_DATA_HOME` as the import above, and finds Godot at `~/.local/bin/godot`
unless `GODOT` is set.

### `runner.py`

```python
"""Run the #1283 matrix and write one JSON line per run. Start it from the repo root.

usage: python3 -I runner.py <out-dir>
Writes <out-dir>/repeat1.jsonl and <out-dir>/repeat2.jsonl. Set GODOT to override the binary.
"""

import json
import os
import re
import subprocess
import sys

SEEDS = [*range(1, 21), 42]
GODOT = os.environ.get("GODOT") or os.path.expanduser("~/.local/bin/godot")
FLOOR_LINE = re.compile(r"^FULL_RUN_FLOOR floor=(\d+) ")
GAIN_LINE = re.compile(r"^progress: gained (\d+) XP for defeating ")
LEVEL_LINE = re.compile(r"^progress: player:\S+ level-up \d+ awards ")


def git(*args):
    return subprocess.run(["git", *args], check=True, capture_output=True, text=True).stdout.strip()


def parse(log, first_floor):
    """The result, the level-ups and defeat XP by floor, and the count of error lines."""
    level_ups, defeat_xp = {}, {}
    floor, result, errors = first_floor, None, 0
    for line in log.splitlines():
        if "ERROR" in line:
            errors += 1
        if found := FLOOR_LINE.match(line):
            floor = int(found[1])
        elif found := GAIN_LINE.match(line):
            defeat_xp[str(floor)] = defeat_xp.get(str(floor), 0) + int(found[1])
        elif LEVEL_LINE.match(line):
            # Printed just before the defeat line, or the floor-clear, that paid for it.
            level_ups[str(floor)] = level_ups.get(str(floor), 0) + 1
        elif line.startswith("FULL_RUN_RESULT "):
            result = json.loads(line.split(" ", 1)[1])
    return result, level_ups, defeat_xp, errors


def run(data_dir, floor, floors, seed):
    command = [
        GODOT, "--headless", "--path", "game", "--max-fps", "0", "--fixed-fps", "60", "--",
        "--server", "--port=0", "--bot=full-run", "--bot-seed=1", f"--floor={floor}",
        f"--run-floors={floors}", f"--seed={seed}", "--world=world-1", "--skip-intro",
        "--spawn-attributes",
    ]
    done = subprocess.run(
        command,
        env={**os.environ, "XDG_DATA_HOME": data_dir},
        stdout=subprocess.PIPE,
        stderr=subprocess.STDOUT,
        text=True,
        timeout=140,
    )
    result, level_ups, defeat_xp, errors = parse(done.stdout, floor)
    if result is None:
        sys.exit(f"no FULL_RUN_RESULT: floor={floor} seed={seed} exit={done.returncode}\n{done.stdout[-3000:]}")
    return result, level_ups, defeat_xp, errors


def main():
    out_dir = sys.argv[1]
    commit = git("rev-parse", "HEAD")
    data_dir = git("rev-parse", "--path-format=absolute", "--git-path", "isekai-godot-data")
    plan = [(floor, floor, 1) for floor in range(10)] + [("descent", 0, 10)]
    for repeat in (1, 2):
        with open(os.path.join(out_dir, f"repeat{repeat}.jsonl"), "w", encoding="utf-8") as out:
            for label, floor, floors in plan:
                for seed in SEEDS:
                    result, level_ups, defeat_xp, errors = run(data_dir, floor, floors, seed)
                    row = {
                        "commit": commit, "floor": label, "seed": seed, "repeat": repeat,
                        "result": result, "level_ups": level_ups, "defeat_xp": defeat_xp,
                        "error_lines": errors,
                    }
                    out.write(json.dumps(row, sort_keys=True, separators=(",", ":")) + "\n")
                    out.flush()
                print(f"repeat={repeat} floor={label} done", flush=True)


if __name__ == "__main__":
    main()
```

### `aggregate.py`

```python
"""Check the #1283 captures and print the sample tables. Stdlib only.

usage: python3 -I aggregate.py <repeat1.jsonl> [<repeat2.jsonl>]
"""

import json
import math
import statistics
import sys

POWER = 12.0


def gap(a, b):
    return 1.0 / (1.0 + math.exp(-(a - b) / 25.0))


def base(floor):
    return 50 + max(0, floor - 4)


def load(path):
    with open(path, encoding="utf-8") as lines:
        return [json.loads(line) for line in lines]


def samples(row):
    for floor, bucket in row["result"]["pace"].items():
        for sample in bucket["plain_strikes"]:
            yield int(floor), sample


def check_repeats(first, second):
    keys = ("pace", "status", "floors", "deaths")
    other = {(row["floor"], row["seed"]): row for row in second}
    assert len(first) == len(second) == len(other)
    bad = [
        (row["floor"], row["seed"], key)
        for row in first
        for key in keys
        if row["result"][key] != other[row["floor"], row["seed"]]["result"][key]
    ]
    print(f"repeats: {len(first)} pairs, {len(bad)} mismatches on {keys} {bad[:10]}")


def main():
    rows = load(sys.argv[1])
    if len(sys.argv) > 2:
        check_repeats(rows, load(sys.argv[2]))
    per_floor = [row for row in rows if row["floor"] != "descent"]
    print(f"lines: {len(per_floor)} per-floor, {len(rows) - len(per_floor)} descent")
    print(f"log lines containing ERROR: {sum(row['error_lines'] for row in rows)}")

    ordinary, special, worst = 0, 0, 0.0
    for row in rows:
        for floor, s in samples(row):
            assert floor == s["floor"]
            if s["special"]:
                special += 1
                continue
            ordinary += 1
            worst = max(worst, abs(s["damage"] - s["power"] * 2 * gap(s["str"], s["target_con"])))
    print(f"formula: {ordinary} ordinary samples ({special} special), worst error {worst:.2e}")
    assert worst < 1e-6

    odd = [
        (row["floor"], row["seed"], s["str"], s["power"], s["strike_power"])
        for row in per_floor
        for _, s in samples(row)
        if not (s["str"] == 50 and s["power"] == POWER and s["strike_power"] == POWER)
    ]
    print(f"per-floor samples off str 50 / power 12: {len(odd)} {odd[:10]}")

    print("\nfloor base   n  con_lo con_hi at_base  dmg_min  dmg_med  dmg_max  at_base_dmg   E  grunt/heavy/rare  worst_grunt falls  heavy2@+7 heavy1@-7")
    for floor in range(10):
        got = [s for row in per_floor if row["floor"] == floor for _, s in samples(row) if not s["special"]]
        damage = [s["damage"] for s in got]
        cons = [s["target_con_base"] for s in got]
        b = base(floor)
        low, high = (b - 7, b + 7) if floor >= 3 else (50, 50)
        assert all(low <= c <= high for c in cons), (floor, min(cons), max(cons))
        at_base = sum(s["target_con"] == b for s in got)
        exact = 2 * POWER * gap(50, b)
        strike = math.floor(exact)
        grunt, heavy, rare = (5 * n * strike // 6 for n in (1, 2, 5))
        worst_grunt = 2 * POWER * gap(50, b + 8)
        two = 2 * 2 * POWER * gap(50, b + 7)
        one = 2 * POWER * gap(50, b - 7)
        print(
            f"{floor:5d} {b:4d} {len(got):4d} {min(cons):6.0f} {max(cons):6.0f} {at_base:7d} "
            f"{min(damage):8.3f} {statistics.median(damage):8.3f} {max(damage):8.3f} {exact:12.3f} {strike:3d}"
            f"  {grunt:2d}/{heavy:2d}/{rare:2d}          {worst_grunt:8.3f} {worst_grunt >= grunt!s:5}"
            f"  {two:6.3f} {two >= heavy!s:5} {one:6.3f} {one < heavy!s:5}"
        )

    print("\nfloor rare_hp four@base four@base-7 four@attrs_off")
    for floor in range(10):
        b = base(floor)
        rare = 5 * 5 * math.floor(2 * POWER * gap(50, b)) // 6
        # Floors 0-2 are bundled with no blocks, so no body there reads base - 7.
        lows = [("at_base", b)] + ([("low", b - 7)] if floor >= 3 else [])
        four = {name: 4 * 2 * POWER * gap(50, con) for name, con in lows}
        four["off"] = 4 * 2 * POWER * gap(50, 50)
        cell = {name: f"{damage:6.3f} {damage >= rare!s:5}" for name, damage in four.items()}
        print(f"{floor:5d} {rare:7d} {cell['at_base']} {cell.get('low', '-'):12} {cell['off']}")

    print("\nhand check: 24 / (1 + exp((base - 50) / 25))")
    for floor in (4, 5, 9):
        print(f"  floor {floor}: {24 / (1 + math.exp((base(floor) - 50) / 25)):.6f}")

    print("\nfloor runs cleared deaths  runs_with_samples  landed  plain")
    for floor in range(10):
        runs = [row for row in per_floor if row["floor"] == floor]
        landed = sum(b["strikes_landed"] for row in runs for b in row["result"]["pace"].values())
        plain = sum(1 for row in runs for _ in samples(row))
        print(
            f"{floor:5d} {len(runs):4d} {sum(row['result']['floors'] >= 1 for row in runs):7d}"
            f" {sum(row['result']['deaths'] for row in runs):6d} {sum(any(samples(row)) for row in runs):18d}"
            f" {landed:7d} {plain:6d}"
        )

    print("\ndescents: seed status floors_cleared deaths deepest_floor_entered level_ups")
    for row in rows:
        if row["floor"] != "descent":
            continue
        result = row["result"]
        deepest = max(int(step[6:]) for step in result["path"] if step.startswith("floor:"))
        print(
            f"  {row['seed']:3d} {result['status']} {result['floors']} {result['deaths']} {deepest}"
            f" {sum(row['level_ups'].values())} {result['reason']}"
        )


if __name__ == "__main__":
    main()
```

### `model.py`

```python
"""The #1283 growth layers (L0, L1, L2) and deeper floors, from the oracle's own functions.

usage, from oracle/: uv run python - <scratch>/repeat1.jsonl < <scratch>/model.py
"""

import json
import math
import statistics
import sys

from isekai_oracle.balance.gap import gap
from isekai_oracle.contract.common import EffectOp, Verb
from isekai_oracle.contract.link_placed import PLACED_CEILING
from isekai_oracle.domain.credit import (
    DIFFICULTY_MAX,
    DIFFICULTY_MIN,
    base_curve_modifiers,
    proficiency_from_use_count,
    verb_modifier_delta,
)
from isekai_oracle.domain.placed import POINTS_PER_LEVEL_UP, add_placed
from isekai_oracle.domain.vitals import full_attribute_profile
from isekai_oracle.floors import curves, encounters
from isekai_oracle.skills import clamps

POWER = 12
# game/run/run_state.gd:35-37 and game/run/run_level_up.gd:32-35, 298-299
FLOOR_CLEAR_XP_BASE, DEFEAT_XP_FLOOR_STEP = 25, 10
XP_PER_LEVEL, XP_LEVEL_STEP = 100, 100


def load(path):
    with open(path, encoding="utf-8") as lines:
        return [json.loads(line) for line in lines]


def levels_gained(xp):
    gained = 0
    while xp >= XP_PER_LEVEL + gained * XP_LEVEL_STEP:
        xp -= XP_PER_LEVEL + gained * XP_LEVEL_STEP
        gained += 1
    return gained


def landed(row, floor):
    return row["result"]["pace"].get(str(floor), {}).get("strikes_landed", 0)


def layers(floor, uses, points):
    """(str, L1 damage, L2 damage) for a strike-only user with ``uses`` weighted uses."""
    proficiency = proficiency_from_use_count(uses)
    strength = add_placed(full_attribute_profile({Verb.STRIKE: proficiency}, None, None), {"str": points})["str"]
    target = "verb.strike.power"
    low, high = clamps.allowed_range(target, EffectOp.MUL)
    multiplier = min(max(base_curve_modifiers(Verb.STRIKE, proficiency)[target], low), high)
    power = POWER + (verb_modifier_delta(Verb.STRIKE, "power", multiplier) if uses else 0.0)
    share = gap(strength, curves.attribute_base(floor))
    return strength, POWER * 2 * share, power * 2 * share


def main():
    rows = load(sys.argv[1])
    per_floor = [row for row in rows if row["floor"] != "descent"]
    descents = [row for row in rows if row["floor"] == "descent"]
    by_floor = {floor: [row for row in per_floor if row["floor"] == floor] for floor in range(10)}
    strikes = {f: statistics.median(landed(row, f) for row in by_floor[f]) for f in range(10)}
    defeat_xp = {f: statistics.median(row["defeat_xp"].get(str(f), 0) for row in by_floor[f]) for f in range(10)}
    entered = min(
        max(int(step[6:]) for step in row["result"]["path"] if step.startswith("floor:")) for row in descents
    )

    print("floor  median_strikes  median_defeat_xp")
    for floor in range(10):
        print(f"{floor:5d} {strikes[floor]:15.1f} {defeat_xp[floor]:17.1f}")

    print(f"\nevery descent entered floor {entered}")
    print("floor strikes_before descent_median(n) replayed_levels descent_levels used points")
    inputs = {}
    for floor in range(10):
        before = sum(strikes[g] for g in range(floor))
        reached = [row for row in descents if f"floor:{floor}" in row["result"]["path"]]
        walked = (
            f"{statistics.median(sum(landed(row, g) for g in range(floor)) for row in reached):.1f} ({len(reached)})"
            if reached
            else "-"
        )
        replayed = levels_gained(
            sum(defeat_xp[g] + FLOOR_CLEAR_XP_BASE + g * DEFEAT_XP_FLOOR_STEP for g in range(floor))
        )
        measured = (
            statistics.median(sum(n for g, n in row["level_ups"].items() if int(g) < floor) for row in descents)
            if floor <= entered
            else None
        )
        levels = replayed if measured is None else measured
        points = int(min(POINTS_PER_LEVEL_UP * levels, PLACED_CEILING))
        inputs[floor] = before, points
        print(
            f"{floor:5d} {before:14.1f} {walked:>17} {replayed:15d} {measured if measured is not None else '-'!s:>14}"
            f" {'replayed' if measured is None else 'descent':>8} {points:3d}"
        )

    print(f"\nweights {DIFFICULTY_MIN:g} and {DIFFICULTY_MAX:g}; damage as points=0 / points=all str")
    print("floor base     L0 | w1: str      L1            L2            | w4: str      L1            L2")
    for floor, (before, points) in inputs.items():
        cells = []
        for weight in (DIFFICULTY_MIN, DIFFICULTY_MAX):
            none = layers(floor, before * weight, 0)
            placed = layers(floor, before * weight, points)
            cells.append(
                f"{none[0]:5.2f}/{placed[0]:5.2f} {none[1]:6.3f}/{placed[1]:6.3f} {none[2]:6.3f}/{placed[2]:6.3f}"
            )
        base = curves.attribute_base(floor)
        print(f"{floor:5d} {base:4d} {POWER * 2 * gap(50, base):6.3f} | {cells[0]} | {cells[1]}")

    numerator, denominator = encounters.HP_MARGIN
    breaks = []
    print("\ndeeper floors: floor base con_used L0_damage E grunt heavy rare worst_grunt")
    for floor in range(101):
        base = curves.attribute_base(floor)
        exact = POWER * 2 * gap(50, min(100, base))
        strike = math.floor(exact)
        hp = [numerator * encounters.RANK_STRIKES[r] * strike // denominator for r in ("grunt", "heavy", "rare")]
        worst = POWER * 2 * gap(50, min(100, base + encounters.GRUNT_CON_MARGIN))
        if worst < hp[0]:
            breaks.append(floor)
        if floor in (10, 15, 20, 30, 31, 37, 54, 100):
            print(f"{floor:5d} {base:4d} {min(100, base):4d} {exact:7.3f} {strike:3d} {hp} {worst:.3f}")
    print(f"floors 0-100 where the worst grunt survives one strike: {breaks}")
    print("cross-check 24 * gap(50, base), floors 0-9:", [round(24 * gap(50, curves.attribute_base(f)), 6) for f in range(10)])


if __name__ == "__main__":
    main()
```
