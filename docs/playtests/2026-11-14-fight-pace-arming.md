# Fight pace before and after arming, bot half — 2026-11-14

Ticket `#1030` (RFC 0016 E1, [the armed hand](../rfcs/0016-the-armed-hand.md)),
bot half only. `Refs #1030`: the operator playtest half and the A1 stack
verdicts are still open and are the operator's (see "Operator playtest
(pending)"). This report runs T1's full-run bot with the recorded ledger on
fixed seeds at three commits and says what arming did to fight pace. It
proposes a target band and a keep or change for the cap curve, and decides
nothing. D-FIGHTPACE, D-ARMCAP and D-STACK are RFC proposals, not yet in
`ARCHITECTURE.md`; no `D-*` entry is minted or reworded here, and no code, tuning
or contract fixture changes.

Read it as a diagnostic sample of one scripted bot, not a player model
(`docs/evaluations/README.md`). Every number is a count from a strike-only bot
with no hold, offline, on the floors `LocalFloorGenerator` builds. Nothing here
says a floor is balanced or reachable, and nothing says how a person plays.

## Regime and commits

Three arms, the same five seeds on each. All SHAs in full:

- **before**: `0f43ac420b78bd6b776bf5ab79161abb6d8e098e`, "crossing banks a
  candidate, grants nothing (RFC 0017 A1) (#1061) (#1112)". The commit before
  PR #1113 (B1). T1's bot (`cd9fe6d1`, PR #1105) is an ancestor, so the bot is
  there.
- **B1 only**: `2ad74596cf3451c630593f38971c384e62efb400`, PR #1113, "arm skill
  grants, fire only armed skills (RFC 0016 B1)". A single commit whose parent is
  `0f43ac42`, so before to B1 is B1 alone.
- **head**: `9a5432eeb69accc2b21f3902dcaa1ac5592f75df`, "hold and fire preview
  on battle panel (RFC 0016 B3)". Re-confirmed at run time: `git fetch origin
  main` then `git rev-parse origin/main` printed `9a5432ee...` again, so the
  runs were taken while head equalled `origin/main`. **It has moved since.** A
  fetch before pushing printed `b03943417731ecd2a416edfdd6f3fdf811e70c0f`, two
  commits later: `d5c4c8d0` "cleansed floors replace the leave-timer refill (RFC
  0019 B1) (#1097) (#1130)" and `b0394341` "placed attribute layer, storage,
  placement, decay (#1063) (#1131)". Both touch `game/` (17 files, 467
  insertions, 548 deletions: `floors/floor_state.gd`, `floors/floor_spawner.gd`,
  `scenes/arena.gd`, the contract-check autoloads, tests). The head arm stays
  `9a5432ee` and was not re-run at the new SHA; what landed after is not
  measured here. Neither commit touches `game/tools`, the ledger fixture or
  `game/net/game_bootstrap.gd`, so the bot and its flags are unchanged.

The ticket's "after" is `origin/main`; the B1-only arm is an addition the
operator asked for so that arming can be separated from the rest of the range.

- **Seeds** `1, 2, 3, 7, 42` (`--seed=`, the run seed), `--bot-seed=1` on every
  run, floors 0, 1, 2 (`--floor=0 --run-floors=3`). Seeds 1, 2 and 3 produced
  byte-identical results on every arm, so there are three distinct samples, not
  five (see "Method and determinism").
- **Flags**, verbatim, identical on all three arms and run from each arm's own
  tree (`<tree>` is the checkout of that arm; no `--max`, no `--local-record`):

  ```bash
  env XDG_DATA_HOME=<per-worktree dir> godot --headless --path <tree>/game \
    --max-fps 0 --fixed-fps 60 -- \
    --server --port=0 --bot=full-run --bot-frames=6000 --bot-seed=1 \
    --floor=0 --run-floors=3 --seed=<S> --world=world-1 --skip-intro \
    --bot-ledger=res://tests/fixtures/ledger_2026-11-12_run.json
  ```

- **Godot** `4.7.2.stable.official.ed1daf0bf`, headless. Every run foreground
  under a 600 s timeout; none came near it (the one run timed on its own took
  about two seconds).
- **Fixture** `game/tests/fixtures/ledger_2026-11-12_run.json`: git blob
  `156447ca19cddb71cc848716886b29159284551c` at all three commits (one blob id
  printed three times), file sha256
  `15dd58837c3e07d226f8097a6955d6f5b5979a1c2b3da37f49074c4ed6c5b4af`. The export
  sha256 pinned in `test_full_run_ledger.gd` (`a4dbab3a...b01`) is the export's
  bytes after the `_note` line, not the file. Twenty skills in ledger order.
- **The bot is identical on all three arms.** `git diff --stat <a> <b> --
  game/tools game/tests/fixtures/ledger_2026-11-12_run.json
  game/net/game_bootstrap.gd` printed nothing for `0f43ac42` to `2ad74596` and
  for `2ad74596` to `9a5432ee`. Each arm ran its own tree's bot unmodified; no
  measurement code was ported.
- **The two-pool regime.** `BodyParams.max_body` 150.0 and `ManaParams.max_mana`
  100.0, each regenerating out of combat at 18/s and not in combat. Ledger-seeded
  body, strike-only bot, offline floors, no hold. A level-up pick can grow a pool:
  seed 7 picked `second_wind` and ended at `mana_max` 115.0 and `hp_max` 120.0 on
  every arm.
- **RFC 0015 E1 (#989)** measures under the same commit (the RFC 0016 E1
  context says so), so the two reports should name the regime they ran under.
  This report's regime is the one in this section: body 150 / mana 100, offline
  floors, ledger-seeded, strike-only, no hold, over the seven-commit range
  `0f43ac42..9a5432ee`.

## What each arm can and cannot show

- **before** (`0f43ac42`): no arming. Every matching skill fires. Baseline pace.
- **B1 only** (`2ad74596`): arming and the cap, but no hold, no Armed screen
  (B2) and no battle-panel hold or fire preview (B3). This arm isolates arming
  from the rest of the range.
- **head** (`9a5432ee`): arming plus B2, B3, RFC 0017 S3 and A2, RFC 0019 S1 and
  A1. Hold exists (`game/combat/hold.gd` is added by B3, `9a5432ee`), but the bot
  never holds or edits the armed hand, so none of it can show a pace effect here.
  Any difference from B1 only is unattributed.

The bot never holds, on any arm.

## What else changed

- **Before to B1**: B1 alone, 19 game-side files (`git diff --stat 0f43ac42
  2ad74596 -- game`, 1066 insertions, 16 deletions). That includes four test
  suites with their `.uid` files and one tracked `game/.godot` class cache. The
  step is attributed to arming.
- **B1 to head**: six commits that are not B1, listed as unisolated confounds:
  - `0d96585c` RFC 0017 S3, placed attributes on the link (#1114)
  - `0d04fa27` RFC 0016 B2, Armed screen, arm/disarm request, touch entry (#1120)
  - `369d23d6` RFC 0017 A2, skill XP fills from new patterns (#1123)
  - `408ee066` RFC 0019 S1, `respawn_after_ticks` optional, persona kind (#1126)
  - `84d2c5b1` RFC 0016 A1, price the armed stack via the sim (#1128); an
    oracle commit with no game-side file
  - `9a5432ee` RFC 0016 B3, hold and fire preview on battle panel (#1129)

  That step touches 76 game-side files (`git diff --stat 2ad74596 9a5432ee --
  game`, 3212 insertions, 99 deletions): 34 under `game/tests` (suites, fixtures
  and `.uid` files) and 42 elsewhere: `ui/` 14, `autoload/` 7, `combat/` 6,
  `actors/` 4, `run/` 3, `net/` 3, `scenes/` 2, `floors/` 1, the tracked
  `game/.godot` class cache and `project.godot`. Every one is an unisolated
  confound for this step: the combat hold/infusion code, `effect_interpreter.gd`
  (changed by B1 and again by B3), the contract-check autoloads, the link, and the
  floors. This report does not separate them.

## Method and determinism

Checks before measuring:

- `scripts/game-tests.sh -a tests/test_full_run_ledger.gd -a
  tests/test_full_run_bot.gd` at head: 29 cases (15 ledger, 14 bot), 0 errors,
  0 failures, exit 0.
- Three arms, three trees: two scratch `git worktree add --detach` trees outside
  the repo (`0f43ac42`, `2ad74596`), this worktree for head. Each imported with
  `godot --headless --path <tree>/game --import` under that tree's own
  `XDG_DATA_HOME` (`scripts/lib/godot_user_dir.sh`), never exported script-wide.
  `git -C <tree> rev-parse HEAD` printed the full SHA and `status --short` was
  empty for both scratch trees. Both trees were removed afterward.
- Offline only. No `--oracle=`, so no oracle, database or port was used.

Counting rules, from the bot's own output (`FULL_RUN_RESULT.pace`, no other
measuring step):

- A *turn* is a `phase_changed(ENEMY)`, so approach steps count. A *press* is the
  player's verb press inside a fight. A *fight* belongs to the floor current when
  it opens; only completed fights count.
- `turns_per_fight` and `fires_per_press` are the bot's ratios on the floor's
  totals. End-of-fight *mana* and *body* are the pools read when each fight
  ends, before any out-of-combat refill, so they are a trough, not the level the
  next fight starts from. Ranges below are min / median / max over that floor's
  fights.

**Determinism.** 30 runs: 3 arms x 5 seeds x 2 repeats. For every arm and seed the
two repeats had byte-identical `pace`, `status`, `reason`, `floors`,
`level_ups`, `deaths` and `path`: 0 mismatches in 15 pairs. `frames` was equal in
every pair too. Seeds 1, 2 and 3 are identical to each other on each arm (same
`pace` object); seeds 7 and 42 differ from them and from each other on floors 1
and 2 (different level-up picks, below). So each arm holds three distinct pace
samples.

**All 30 runs ended `status=passed`, `reason=floors-cleared`, `floors=3`,
`deaths=0`, `level_ups=2`.** No run failed or timed out, so none is dropped.
Level-up picks: seed 1 `quickstep`, `windrunner`; seed 2 `shadow`, `windrunner`;
seed 3 `windrunner`, `silver_tongue`; seed 7 `executioner`, `second_wind`; seed 42
`executioner`, `executioner`; the same on every arm.

**Arm-is-real assertions** (every fight of every run, both repeats):

- before: 50 of 50 fights fired at least one skill, and fires per press exceeded
  2 on at least one fight (end-of-fight maximum 12.0; the verb lines show up to 14
  skills in one press). The comparison is not vacuous.
- B1 only: 50 of 50 fights fired at least one skill; the end-of-fight maximum
  fires per press is 2.0, no fight is above the cap, and the largest
  `FULL_RUN_VERB skills_fired` on a player row is 2. Levels reached are 1 to 3, so
  `armed_cap(level)` is 2 throughout.
- head: the same, to the digit: 50 of 50 fights fired, maximum 2.0, largest verb
  row 2.

The "at least one skill fired" check is what rules out the not-armed-under-bot
artifact: the hand exists when the ledger seeds, and the armed arms do fire.
By the arming rule (read from `armed_hand.gd`, not traced per press) the armed
set is the first two skills in ledger order (granted_at): Full-Weight Swing (mana
4, `mined:high_hp_solo_duel`) and Still-Step Counter (mana 15,
`mined:tier0_striker`). The check above shows arming happened; it does not show
which two fired. Floor 0 averages 1.0 fire per press on both armed arms, so on
that floor one of the two matched per press on average; this was not traced.

## Results

Per arm, a row per seed x floor, from repeat 1 (repeat 2 is identical). `fights`,
`tpf` (turns per fight), `fpp` (fires per press), `presses` and `fired` are the
bot's counts and ratios for that floor. Mana and body are end-of-fight, min /
median / max.

Before, `0f43ac42`:

```
seed fl fights   tpf    fpp  presses fired | end mana min/med/max   | end body min/med/max
   1  0    1    8.000  5.000     2     10  |  -6.00 /  -6.00 /  -6.00 | 73.49 /  73.49 /  73.49
   1  1    3   12.667  3.167    12     38  | -70.00 / -17.00 /  -7.00 | 84.41 /  93.89 / 110.06
   1  2    1    7.000 12.000     1     12  | -22.00 / -22.00 / -22.00 | 117.56 / 117.56 / 117.56
 2, 3     identical to seed 1 on all three floors
   7  0    1    8.000  5.000     2     10  |  -6.00 /  -6.00 /  -6.00 | 73.49 /  73.49 /  73.49
   7  1    3   11.333  5.000     8     40  | -70.00 / -17.00 /   5.50 | 105.89 / 108.89 / 131.04
   7  2    1    7.000 10.000     1     10  |  11.25 /  11.25 /  11.25 | 98.39 /  98.39 /  98.39
  42  0    1    8.000  5.000     2     10  |  -6.00 /  -6.00 /  -6.00 | 73.49 /  73.49 /  73.49
  42  1    3   11.667  4.000     9     36  | -70.00 / -17.00 /   5.00 | 105.89 / 108.89 / 131.54
  42  2    1    7.000 11.000     1     11  | -10.00 / -10.00 / -10.00 | 124.04 / 124.04 / 124.04
```

B1 only, `2ad74596`:

```
seed fl fights   tpf    fpp  presses fired | end mana min/med/max   | end body min/med/max
   1  0    1    8.000  1.000     2      2   |  96.00 /  96.00 /  96.00 | 150.00 / 150.00 / 150.00
   1  1    3   12.667  2.000    12     24   |  54.00 /  54.00 /  54.00 | 140.76 / 140.76 / 140.76
   1  2    1    9.000  2.000     2      4   |  77.00 /  77.00 /  77.00 | 146.46 / 146.46 / 146.46
 2, 3     identical to seed 1 on all three floors
   7  0    1    8.000  1.000     2      2   |  96.00 /  96.00 /  96.00 | 150.00 / 150.00 / 150.00
   7  1    3   11.000  2.000     7     14   |  73.00 /  92.00 / 111.50 | 150.00 / 150.00 / 150.00
   7  2    1    7.000  2.000     1      2   | 113.25 / 113.25 / 113.25 | 150.00 / 150.00 / 150.00
  42  0    1    8.000  1.000     2      2   |  96.00 /  96.00 /  96.00 | 150.00 / 150.00 / 150.00
  42  1    3   11.000  2.000     7     14   |  73.00 /  92.00 /  92.00 | 150.00 / 150.00 / 150.00
  42  2    1    7.000  2.000     1      2   |  96.00 /  96.00 /  96.00 | 150.00 / 150.00 / 150.00
```

Head, `9a5432ee`: the same pace object, row for row, as B1 only. The pace
objects of B1 and head were compared per seed and are byte-identical on all five
seeds (so are the routes, `path`). Printing them again would repeat the table
above; the rows are the same, `status=passed` and `level_ups=2` on all.

What each metric derives from: `tpf` is total turns over completed fights on the
floor; `fpp` is total skills fired over total presses on the floor; pools are the
`ends` entries. All come from `FULL_RUN_RESULT.pace`; the raw lines are in
`captures/2026-11-14-fight-pace-arming/full_run_results.jsonl` (30 lines, each
labelled with arm, full SHA, seed and repeat; each `result` is the run's
`FULL_RUN_RESULT` object re-serialised with sorted keys, content unchanged).

Whole-run view, 25 fights per arm (five seeds x the floors' fights, repeat 1):

```
arm      turns/fight min/med/max (mean) | presses/fight | skills fired/fight | fights ending mana < 0
before     7 / 11 / 14   (10.32)        |  1 / 3 / 4    |   10 / 12 / 15     | 22 of 25
B1 only    7 / 11 / 14   (10.44)        |  1 / 2 / 4    |    2 /  4 /  8     |  0 of 25
head       7 / 11 / 14   (10.44)        |  1 / 2 / 4    |    2 /  4 /  8     |  0 of 25
```

### Before to B1 (attributed to arming)

Deltas B1 minus before, per seed x floor, on the same rows (`tpf`, `fpp`, and
the median end-of-fight pools):

```
seed fl |  d tpf   d fpp  d end mana med  d end body med
 1,2,3 0 | +0.000  -4.000     +102.00        +76.51
 1,2,3 1 | +0.000  -1.167      +71.00        +46.87
 1,2,3 2 | +2.000 -10.000      +99.00        +28.90
   7   0 | +0.000  -4.000     +102.00        +76.51
   7   1 | -0.333  -3.000     +109.00        +41.11
   7   2 | +0.000  -8.000     +102.00        +51.61
  42   0 | +0.000  -4.000     +102.00        +76.51
  42   1 | -0.667  -2.000     +109.00        +41.11
  42   2 | +0.000  -9.000     +106.00        +25.96
```

- Fires per press fell on every row, from 3.2 to 12.0 down to 1.0 or 2.0, the
  cap. That is the arming effect on the count, and it is what B1 is for.
- Turns per fight did not move on 10 of 15 rows (floors 0 and 1 for seeds 1 to 3;
  floors 0 and 2 for seeds 7 and 42); it moved by -0.667 to +2.000 turns on the
  other five.
  The one rise, +2.000 on floor 2 for seeds 1 to 3, is a fight that took 1 press
  and 12 skills before and 2 presses and 4 skills after: with fewer skills
  firing it needed a second press. The two falls (seeds 7 and 42, floor 1) are
  -0.333 and -0.667 turns, inside the one-turn grain of a three-fight floor.
- The pools moved a long way. Before, 22 of 25 fights ended with mana below
  zero (down to -70.0) and body as low as 73.49. With arming no fight ended below
  54.0 mana or 140.76 body. Median end-of-fight mana rose by 71 to 109 and body by
  26 to 77. This is a change in the two pools, not in fight length.
- Why the pools moved was not traced to a per-skill cost. It is consistent with
  10 to 14 skills firing in a press before, against 1 to 2 after.

### B1 to head (unattributed, six confounds)

Every delta is exactly zero: `tpf`, `fpp`, median end mana and median end body on
all 15 rows, and in the byte comparison of the whole pace object. The six
commits listed under "What else changed", and the 76 game-side files they carry,
moved nothing this bot can see: not turns, not presses, not fires, not the pools.
That is a result about this bot and this regime, not a clearance: the bot never
holds, never opens the Armed screen, plays offline floors and never reaches level
6, so a change confined to those is invisible to it. The zero is also not
attributed to any one commit.

## What arming, hold and the cap curve did

- **Arming**: measured by the before-to-B1 step. It cut skills fired per press
  from a floor-level average of 3.6 to 11.4 (floor 0: 5.0, floor 1: 3.6, floor 2:
  11.4, over the five seeds) to 1.0 to 2.0, kept the pools out of the red and left
  turns per fight where they were, to within about two turns on a floor.
- **Hold**: not measured. The bot never holds, on any arm; hold first exists at
  B3, and head equals B1 only to the digit.
- **Cap curve**: observed only at the levels the runs reached. The maximum level
  reached across all 30 runs is 3 (`START_LEVEL` 1 plus the 2 accepted
  level-ups). `armed_cap(level) = 2 + floor((level - 1) / 5)` is 2 at levels 1 to
  5, so every fight ran under a cap of 2. **The rise to 3 at level 6 is untested
  by this report.** On the armed arms no press exceeded the cap. Counted from the
  `FULL_RUN_VERB` lines with `actor=player:` in the ten runs of each armed arm
  (verb logs not committed; the captures hold only `FULL_RUN_RESULT`): each armed
  arm has 136 player verb rows, of which 126 fired skills (exactly 2 each) and 10
  fired none. These are per-arm counts, not a total across both arms; B1-only and
  head show the same histogram. The largest count on any row was 2.

## Not captured / stated limits

- **One strike-only bot.** No dodge, block, social verb or hold. These are a
  floor on the verbs a person would use, not a typical spend.
- **Offline floors only.** `LocalFloorGenerator`, not the oracle's floors, so
  no model, no attribute blocks, and no hostile roster like the oracle's.
- **Three distinct samples per arm.** Seeds 1 to 3 are identical, so the
  five-seed list is really three samples. The seeds changed the level-up picks
  and, for 7 and 42, floor 1 and 2 pace; what in the pick caused the pace change
  was not traced. Single machine, one day.
- **No hold on any arm.** Head cannot separate hold from the rest of B1 to head.
- **Cap curve beyond level 5 is unexercised.** The bot gained 2 level-ups over
  three floors, ending at level 3.
- **The B1-to-head step is confounded by six commits**, and the zero delta does
  not credit or clear any of them. The B1-only arm lacks B2, B3 and hold.
- **Ledger ordering sets which two skills arm.** Ledger order is `granted_at`,
  so the first two grants fire. A different ledger would arm a different pair and
  could move pace either way.
- **A fixed arming and cost mix.** Mana costs per skill in the ledger vary (0 to
  25); only the armed pair fires, so the pools show that pair's costs, not the
  cap's.
- **`origin/main` drift**: none between the plan and the runs, then two commits
  (`d5c4c8d0`, `b0394341`) before this report was pushed; the head arm is
  `9a5432ee`, not the current `origin/main` (see "Regime and commits").
- **`--max=strength` is not used**: it sets strike cost to 0 and power to 1000
  (`DebugLoadout._max_strength`), which makes pace degenerate. The runbook's
  example command uses it; these runs do not.
- **Pools are end-of-fight troughs**, read before refill, not what a fight
  starts from.
- **D-SIM is unchanged**: the bot stays a mechanics gate, never a grant gate.
- **Stack verdicts are the operator's** (A1; below). Nothing here reads a
  verdict.

## Proposal (propose only; this report decides nothing)

The operator sets the band and decides the cap. The evidence, with its caveats:

- **Target band for turns per fight**: observed 7 to 14 turns per fight, median
  11, mean about 10.4, on every arm, 25 fights each. The band moved with
  neither arming nor the rest of the range, so on this bot these turn counts are
  set by approach, the enemy phase and the presses a fight needs, not by how
  many skills fire. A band for the operator to start from would be the observed
  7 to 14, and it would only constrain pace if it is read per floor: floor 0
  held 8, floor 1 9 to 14, floor 2 7 to 9. It says nothing about
  whether a person feels that as quick or slow; that is the playtest's question.
  The ceiling to watch is the +2 turns that fewer fires per press added where a
  fight became two presses.
- **Cap curve starting values** (`BASE=2`, `STEP=5`, vectors in
  `contract/fixtures/armed_cap/01_vectors.json`): **keep, not contradicted, level-6
  step not exercised.** On the before-to-B1 step a cap of 2 left turns per fight
  at the same 7 to 14 turns, held the end pools well clear of the red (lowest
  mana 54.0, lowest body 140.76 against a 100 and 150 pool) and cut fires per press
  to 1.0 to 2.0. It drew on the before-to-B1 step only, at levels 1 to 3. It does
  not speak to the step to 3 at level 6, to a body that holds skills with other
  costs, or to a person. If the operator later changes a value, a retune edits
  both twins and regenerates the fixture; this report does not.
- This report decides nothing, edits no `D-*` entry, and `ARCHITECTURE.md` is not
  touched; the operator's C1 pull request is separate.

## Operator playtest (pending)

Open, and the operator's. The playtest bullet and the stack-verdict bullet of
RFC 0016 E1 stay unchecked by this report. What to capture:

- A normal run (not the bot) that reaches level 6 or more, to exercise the
  cap's rise; and a run that uses hold, which the bot cannot do.
- Per-fight pace by feel, and a screenshot of the armed set (the Armed screen,
  B2).
- **The A1 stack verdicts recorded during play**, by a read-only query on the
  oracle's `invention_job` table. The columns exist in
  `oracle/isekai_oracle/models/invention_job.py` (table name at `:140`,
  `balance_code` at `:91`, `stack_code` at `:92`, `stack_delta` at `:99`,
  `stack_size` at `:102`, `stack_unmodeled` at `:104`), with `id` and
  `created_at` from `TimestampedTable` (`oracle/isekai_oracle/models/base.py`),
  and `status`. The migration is `028b834324f9`.

  ```sql
  SELECT id, status, balance_code, stack_code, stack_delta, stack_size,
         stack_unmodeled
  FROM invention_job
  WHERE stack_code IS NOT NULL
  ORDER BY created_at;
  ```

  Read only: no `INSERT`, `UPDATE` or `DELETE`. A `NULL` `stack_code` means the
  job was never priced: a crossing grant, a straggler demoted at the offer
  deadline, a pricing that failed, or one cancelled before its COMMIT, so the
  query leaves those rows out. `stack_size` should be at most `armed_cap(level)`
  at the offer's level. `stack_code` shares the `balance_code` vocabulary
  (`balance_accepted`, `balance_dominant`, `balance_harmful`); it is recorded
  and never gates. `stack_delta` is the stack's win rate minus the bare
  baseline's at the crossing's tier, not the candidate's marginal contribution.
  `stack_unmodeled` is true when any member of the stack carried an unmodeled
  condition.

No stack verdict is written here, and none was fabricated: this report ran no
oracle and no database.

## Reproducing

Everything above can be re-run from a clean checkout of the three SHAs with the
flags under "Regime and commits". The aggregation was a throwaway Python script
kept outside the repo (as in the 2026-11-04 report); the raw results it read are
in the captures file, so a reader can recompute every row from it.
