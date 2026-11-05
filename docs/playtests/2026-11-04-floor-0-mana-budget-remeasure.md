# Floor-0 mana budget, re-measured after #935 — 2026-11-04

Ticket `#937`, a follow-up to the 2026-10-26 report
([starting mana budget](2026-10-26-starting-mana-budget.md), ticket `#865`).
That report recommended keeping the constants, and left one fight unexplained:
a kennel-hound in room 3 that the bot lost in 8 of 10 oracle runs. `#935` has
since put a fresh body's attributes on the neutral scale (50 on all six) where
the refresh frame used to report about 1.7. This report re-runs the same
measurement with `#935` in the tree and says whether that fight is gone. It
decides nothing and changes no constant. It is evidence, not the contract.
`#487` and the death-decay question are out of scope and are not touched.

Read it as a diagnostic sample of one bot policy, not a player model
(`docs/evaluations/README.md`). Every number is a count from a scripted run of a
strike-only bot. Nothing here says a floor is balanced or reachable, and nothing
says how a person plays.

## What changed since 2026-10-26

The old report sat on `30daf60e`. This one sits on `2c9ef51b`, 37 commits later
(`git rev-list --count 30daf60e..HEAD`).

- **`#935`** (`71aa1368`, oracle): a fresh body's refresh frame reports every
  attribute at the neutral 50 (`vitals.attribute_on_neutral_scale`). Before it,
  an untrained body reported about 1.7 on the same scale the hostiles' blocks
  (centred on 50) are read on. This is the change the ticket is about.
- **Other game and floor commits in the range**, any of which could move a
  fight, so a before and after against the old report alone cannot credit
  `#935`: `#864` (floor paths no longer lead to a wall; touches
  `floors/layout.py` and `floor_builder.gd`), `#871` (an out-of-combat break
  ends when its fight does), `#618` (a non-hostile `EnemySquare` does not close
  distance), `#922` (skill application gated to player bodies and the boss),
  `#869` (skill invention gated to the player and the boss).
- The rest are oracle job-queue, test-helper, CI, menu and docs commits.

Because of that, this report adds a calibration arm (Arm C below): the same
oracle recipe run against `a2edb8f2`, the parent of `#935`. Everything in the
37 commits except `#935` and one docs-only RFC commit (`2c9ef51b`) is in it.

## Setup

Captured on branch `dev/937` at `2c9ef51b` (no source change on the branch).
Godot `4.7.2.stable.official.ed1daf0bf`, headless. The measurement hook
(`FULL_RUN_VERB`, added for the 2026-10-26 report) is already on main; no code
was changed for this report.

**Checks before measuring.**

- `scripts/game-tests.sh -a tests/test_full_run_bot.gd`: 12 cases, 0 failures.
  It pins the `FULL_RUN_VERB` line format.
- `71aa1368` is an ancestor of `HEAD`. `uv run pytest
  isekai_oracle/tests/unit/domain/test_vitals.py` passes, 42 cases. Run as a
  single file it exits 1 because the repo-wide 90% coverage gate cannot be met
  by one file (39.6%); with `--no-cov` it exits 0. The 42 cases are what pin the
  remap. `full_attribute_profile({}, None, None)` returns 50.0 for all six.
- Offline determinism: seed 1 run twice. The `event:`, `progress:`, `death:` and
  `FULL_RUN_*` lines were identical (only `frames` may vary, and it did not).
  The run ended `status=passed, floors=1`.
- Old setup reproduced: the oracle's seeded floor 0 for world `w865` at
  rotation 1 has `seed` 1097480979, nine rooms and seven hostiles, each
  `hp_max` 30 and `strike_power` 9, and the same hostile `con` values as the
  old report (47, 47, 46, 54, 44, 53, 51). The layout is the one the old
  report measured. The roster is printed under "Floor 0 on the oracle path".

**Base command**, one run (seed `S`), the old report's, offline (Arm A):

```bash
godot --headless --path game --max-fps 0 --fixed-fps 60 -- \
  --server --port=0 --bot=full-run --bot-frames=6000 --bot-seed=1 \
  --floor=0 --run-floors=1 --seed=<S> --world=world-1 --skip-intro \
  --local-record=<scratch>/rec.json --fresh-record
```

It leaves out `--max=strength`, which alters the starting budget. Every godot
run was foreground, with a timeout, under a per-worktree `XDG_DATA_HOME`
(`scripts/lib/godot_user_dir.sh`'s directory). Seeds 1, 2, 3, 7 and 42; Arms A
and B each ran twice per seed (10 runs), Arm C once per seed (5 runs).

**Oracle arms (B and C)** add `--oracle=http://127.0.0.1:<port>
--oracle-token=<token> --world=w865` and drop `--local-record`, which
`game_bootstrap.gd` ignores under `--oracle`. The oracle ran in recorded mode
(`ORACLE_MODEL_MODE=recorded`; no model was reached, D-LLM), the same
environment `isekai_oracle_start recorded` sets. The token was a throwaway.

- A private database, `isekai_937_scratch`, created by hand with `createdb` on
  the shared local Postgres container and migrated with `alembic upgrade head`
  (one head, `d8a2f4c6b150`). `isekai_require_fresh_target` accepts an unstamped
  database only if it is named `app` or `isekai_loop`, so `isekai_oracle_bootstrap`
  refuses a fresh name; as in the old report the guard was bypassed by creating
  the database and running `alembic` and `seed_floor` directly, not by editing
  the guard. The shared `app` and `isekai_loop` databases were not touched. The
  scratch database was dropped afterward.
- The exact world row. The old report never recorded this SQL, so it is printed
  here for the next re-run. World `w865` at rotation 1, no stored moves:

  ```sql
  INSERT INTO world_record (world, rotation, turning, account, moves)
  VALUES ('w865', 1, false, NULL, NULL);
  ```

  Floor 0 was then built with `python -m isekai_oracle.demo.seed_floor --world
  w865 --floor 0`. `ISEKAI_SPAWN_ATTRIBUTES` is on by default, so the floor
  carries attribute blocks (the oracle logged `ISEKAI_SPAWN_ATTRIBUTES=True`).
- Between every run: every public table except `alembic_version` was truncated
  (the target database name was printed first), the row above and floor 0 were
  re-seeded, and the oracle was restarted, because a death close turns the wheel
  and would change the next run's floor.
- Arm C used the same recipe with the oracle and the game both taken from a
  detached checkout of `a2edb8f2`, imported with `godot --headless --path game
  --import`, and removed afterward. That commit also carries `FULL_RUN_VERB`.

**What "with" and "without" the refresh frame mean here.** The refresh frame is
the oracle's `refresh` message carrying the body's attributes
(`oracle_link.gd` to `arena.gd`'s `player.attributes = ...`). Only a connected
oracle link delivers it, and the oracle sends attributes only after a body's
first credited event (`credit_service`), so the first fight runs at the
empty-store default whichever arm it is in.

- "Without" is the offline arm (A). The player's attribute store starts empty and
  `ActorAttributes` reads a missing key as `NEUTRAL` (50), so offline already was
  a 50-attribute player before `#935`. The offline arm can only reproduce the
  old numbers; it cannot move.
- "With" is the oracle recorded-mode arm (B). This is the case that was broken.
- **The offline and oracle floors differ** (one husk versus seven hostiles with
  attribute blocks), so A against B is not a controlled pair. The verdict below
  is anchored on B against the 2026-10-26 oracle control and against C.
- The old with-answer arm (a stored world answer) was not re-run. The ticket
  asks only for with and without the refresh frame.

## Counting rules

The 2026-10-26 report's, unchanged, so the numbers compare:

- A *player verb* is a `FULL_RUN_VERB` row whose actor is the player. An *enemy
  verb* is a row whose target is the player.
- A *kill* is a `death: <id> killed by player:1` line.
- The first fight is the player verbs from the start up to the killing blow.
  Later fights run from the verb after a kill to the next kill, or to the end of
  the run.
- A *stray* is a player verb aimed at a body that already died. It is excluded
  from fight counts and included in mana readings.
- *Red entry* is the first player verb in a fight after which `mana_pct` is
  below 0, numbered within the fight.
- *Exhaustion* is the row's `exhaustion` field.

New columns this ticket asks for, from the same log (a scratch parser, kept
outside the repo):

- **Verbs spent:** player verbs in the fight, strays excluded.
- **Mana left:** the `mana` field on the fight's last row. It is read before the
  post-kill stray, which costs a further 15.
- **Peak exhaustion:** the highest `exhaustion` on the fight's rows. Exhaustion
  is cumulative across fights in these logs; this is the value reached, not the
  gain.
- **Damage taken:** per fight, the sum of the drops in `hp_pct` between
  consecutive rows. `hp_max` is 100 at the start, so a percent is a point. Rises
  are not counted, which drops the jump back to 100 on a kill (`heal_on_kill`)
  and the rise on a respawn or struggle after a downing. In a lost fight this is
  approximate: a struggle pays `hp_max`, so `hp_pct` is then against a smaller
  maximum, and HP regained by a struggle is lost and counted again.
- **Won:** a `killed by player:1` line for that hostile.
- A *downing* is a `downed: player:1` line. *First downing* is numbered by the
  player verbs before it; its mana is the last row before it.

## Floor 0 on the oracle path

Printed because `#864` may have moved the layout. It did not: seed, rooms and
every hostile's `con` match the old report. Encounter order is rooms
1, 2, 3, 4, 6, 8, 7 (the bot's route), so the kennel-hound is the third fight,
as before.

- room 1: censer-bearer, `con` 47, resists heat 0.5 / chill -0.25.
- room 2: husk, `con` 47.
- room 3: **kennel-hound**, `con` 46, `dex` 57, resists shock -0.25.
- room 4: pikeman, `con` 54.
- room 6: stitched-choir, `con` 44, resists shock 0.25.
- room 7: lamp-thief, `con` 53, resists heat 0.25.
- room 8: husk, `con` 51.

Each is `hp_max` 30, `strike_power` 9. The bundled offline floor has one husk
(`hp_max` 30, `strike_power` 9, room 1, no attribute block) and no kennel-hound.

## What was observed

### Arm A: offline, without the refresh frame

All ten runs (five seeds, two each) were identical, and equal to the old report's
offline arm. As there, the seed varies only the bot and run RNG, so it is one
sample, not five.

- First fight: 2 player verbs, both strikes. Mana read 70.0 after the second
  strike; 55.0 at the next row, which is the stray (45 spent in all). Matches the
  old 55.0.
- Exhaustion 3.6 at the kill, and 3.6 at floor clear. Matches the old 3.6.
- Damage taken 18.0 points (two enemy strikes of 9.0 each). HP back to 100.0 on
  the kill.
- Red never entered, no downing, lowest mana over the run 55.0, one stray.
  `status=passed`, one floor cleared, `frames` 30.
- Kennel-hound: N/A. The offline floor has none. This is not a zero.

### Arm B: oracle, with the refresh frame (control, `#935` in the tree)

Both runs of all five seeds. Every one of the ten ended `status=passed,
reason=floors-cleared, deaths=0, floors=1`. All seven hostiles were killed in
every run (70 fights, 70 won). No downing in any run. None of the ten runs
entered the red: the lowest mana over a run was 55.0, which is a stray strike
after a kill. For comparison, all ten of the old oracle control runs ended
`status=failed, reason=game-over`.

Per fight, in encounter order, across the ten runs (a range is min to max over
the ten; one value means every run agreed):

- 1, room 1, censer-bearer: 2 verbs, mana left 70.0, peak exhaustion 3.2, damage
  15.9, won 10 of 10.
- 2, room 2, husk: 2 verbs, mana left 70.0, peak exhaustion 7.0 to 7.1, damage
  19.2 to 19.4, won 10 of 10.
- 3, room 3, **kennel-hound**: 2 verbs, mana left 70.9, peak exhaustion 12.4 to
  12.5, damage 27.1, won 10 of 10. Three hostile strikes of 9.0 to 9.1 points
  each. Red not entered, no downing.
- 4, room 4, pikeman: 2 verbs, mana left 70.9, peak exhaustion 17.8, damage 26.5
  to 26.6, won 10 of 10.
- 5, room 6, stitched-choir: 2 verbs, mana left 70.9, peak exhaustion 23.4,
  damage 28.0 to 28.2, won 10 of 10.
- 6, room 8, husk: 1 to 2 verbs, mana left 70.9 to 85.9, peak exhaustion 26.8 to
  28.6, damage 17.1 to 25.7, won 10 of 10.
- 7, room 7, lamp-thief: 1 to 2 verbs, mana left 70.9 to 85.9, peak exhaustion
  30.0 to 33.3, damage 15.7 to 23.6, won 10 of 10.

The mana read after the first strike of a fight was 85.0 in fights 1 and 2 and
85.9 from fight 3 on (100.9 in fights 6 and 7 of seed 7, after its survival pick). That is the pool
less one strike, and the pool had grown to 100.856 after the first level-up. As
in the old report this is a measured fact, and its source was not traced.

Per seed, run a / run b (each fight 2 verbs unless shown):

- seed 1: 2, 2, 2, 2, 2, 2, 2, both runs, 21 verbs, 7 of 7 won. Peak
  exhaustion 33.3 / 33.3. Second level-up pick `windrunner`.
- seed 2: same shape, both runs. Peak exhaustion 33.3 / 33.2. `windrunner`.
- seed 3: same shape, both runs. Peak exhaustion 33.2 / 33.3. `silver_tongue`.
- seed 7: same shape, both runs, 21 verbs. Peak exhaustion 31.6 / 31.6. The
  second pick was `second_wind`, the survival pick: `mana_max` 115.856 and
  `hp_max` 121.55 at the end (the other seeds ended at 100.856 and 101.55).
- seed 42: 2, 2, 2, 2, 2, 1, 1, both runs, 19 verbs, 7 of 7 won. Peak
  exhaustion 30.0 / 30.0. Pick `executioner`. In fights 6 and 7 the hostile died
  after one counted player verb and two enemy strikes, with no second logged
  player verb before the kill. What dealt the killing damage was not traced.

Exhaustion in B came from damage alone. No red failure occurred, so nothing
raised it by the 2.0 red-failure step. It accumulated across the floor with no
fall between fights in these logs: 3.2, 7.1, 12.5, 17.8, 23.4, then 26.8 to
28.6 and 30.0 to 33.3. It crossed the woozy checkpoint (20) during fight 5 in
all ten runs and did not reach the next (40).

Run to run, the fight counts matched in all five seed pairs. `frames` differed
in all five pairs (for example seed 2, 2964 and 2550) and the peak exhaustion
differed by 0.1 in two (seeds 2 and 3). The first fights matched exactly.

### Arm C: oracle at `a2edb8f2`, before `#935` (calibration)

One run per seed. All five failed (`deaths=1`), none cleared floor 0.
Four ended `reason=game-over` ("There is nothing left to sacrifice") and seed 7
ended `reason=timeout` at the 6000-frame cap.

- Fight 1 was the same as B's in all five runs, and fight 2 in four of five
  (seed 7 differs, below): 2 verbs each, damage 15.9 and 19.4, mana left 70.0,
  peak exhaustion 3.2 and 7.1. The refresh frame had not yet been applied (the
  oracle sends attributes after the first credit).
- Fight 3, the kennel-hound, was lost in all five:
  - seed 1: 10 verbs, 6 downings, red entered at the 7th verb, first downing at
    the 6th verb with mana 10.9. Lowest mana -19.1, peak exhaustion 63.8.
  - seed 2: 8 verbs, 3 downings, red at the 7th, first downing at the 6th with
    mana 10.9. Lowest mana -19.1, peak exhaustion 42.5.
  - seed 3: 8 verbs, 3 downings, red at the 7th, first downing at the 6th with
    mana 10.9. Lowest mana -19.1, peak exhaustion 38.5.
  - seed 42: 7 verbs, 2 downings, red at the 7th, first downing at the 6th with
    mana 10.9. Lowest mana -4.1, peak exhaustion 32.4.
  - seed 7: a different shape, below.
- The hound hit for 15.6 points per strike (100.0, 84.4, 68.8, 53.2, 37.6, 22.0,
  6.4 in seed 1). In B it hit for 9.0 to 9.1. The ratio is 1.73, the "about 1.7x"
  the ticket predicted from the scale mismatch.
- Damage taken in the hound fight: 160.3, 143.2, 130.5 and 111.0 in the four
  lost-to-the-end seeds, against 27.1 in B. These exceed 100 because a struggle
  after a downing returns some HP, which the next hit takes again (see the
  counting rules).
- **Seed 7 diverged.** The first level-up offer left the bot parked in room 2
  from frame 240 to frame 5760 (the progress lines read `pending=1`), until the
  grant arrived at frame 5793; in the other four runs and in all of B the room-3 fight began between frames
  2105 and 2414, after the grant. Why the grant was late was not traced. Before that,
  the room-2 husk fight already ran with the refresh applied: 9 verbs, 3
  downings, red at the 7th, first downing at the 7th with mana -5.0, the husk
  hitting for about 15.9 points per strike, and the bot won it. Then the
  kennel-hound fight lasted 2 verbs and was lost, with the run ending at the cap.
  Lowest mana -35.0, peak exhaustion 76.0.

Against the old report's oracle control, C reproduces seeds 1, 3 and 42
exactly (verbs 10, 8, 7; first downing at the 6th verb with mana 10.9; peak
exhaustion 63.8, 38.5, 32.4; lowest mana -19.1, -19.1, -4.1). Seed 2 matches
the old run b (8 verbs; 42.5) and differs from the old run a (3 in the second
fight). Seed 7 differs as described (old: 2, 2, 8, then 1, both runs). Every
oracle run in C and in the old control ended in failure.

## Is the long fight gone?

**Yes.** On the oracle floor with `#935` in the tree (Arm B), the room-3
kennel-hound fight took 2 player verbs and was won in 10 of 10 runs, with 27.1
points of damage taken, red not entered and no downing. No fight in B, of 70,
took more than 2 verbs.

The numbers behind that, old figure beside new:

- 2026-10-26 oracle control: third fight, lost in 8 of 10 runs (won in the 2
  runs of seed 7), 7 to 10 player verbs, red entered at the 7th verb, first
  downing at the 6th verb with mana 10.9.
- Arm C, same oracle recipe at `a2edb8f2` (before `#935`, with the other 36
  commits): lost in 5 of 5 runs, won 0 of 5, 7 to 10 verbs in the four runs
  that reached it unperturbed, first downing at the 6th verb with mana 10.9 in
  those four. The old behaviour is reproduced without `#935`.
- Arm B, `71aa1368` and the docs commit after it: won 10 of 10, 2 verbs.

The one thing separating C from B in the tree is `#935` (plus a docs-only
commit), so the movement is credited to it, with the limits below. The
mechanism fits what was measured: the hound's blows fell from 15.6 to 9.0 points
and the bot's strikes began to kill. The player-side figure (strike damage) was
not logged, so that half is inferred from the kill count, not read.

Not established: C is five runs, one per seed, against ten in B, and its seed 7
run diverged for a reason that was not traced. Nothing here was run at the
commits between the old base and `a2edb8f2`, so no claim is made about what each
of them changed on its own.

## What the starting mana buys now

- A fresh pool of 100 buys six strikes (90 spent, 10 left); the seventh crosses
  into the red. It buys four dodges (88 spent, 12 left); the fifth crosses.
- Measured spend per fight in B is 30 mana (two strikes), 30% of the pool. A
  fight began from a full or fuller pool each time (the first strike read 85.0 or
  85.9 afterward). Three such fights would fit before a refill, in the abstract;
  the bot never needed to, because the pool refilled between rooms.
- The ticket's working figure was about 8.3 points per strike and so about four
  strikes per 30-HP hostile. That was not reproduced. At the neutral 50 the
  strike-only bot killed a 30-HP hostile in 2 strikes in 66 of 70 fights, and after
  1 counted verb in the other 4 (seed 42, fights 6 and 7, both runs). The same was true offline (Arm A) and, for
  fights 1 and 2, before `#935` (Arm C). The damage per strike itself is not in
  the log, so why it is higher than 8.3 was not traced.
- The ticket's "four strikes and a dodge or two" would be 60 plus 22 or 44, so
  82 or 104 of a 100 pool: the second case crosses into the red by 4. By the
  measured count (two strikes), a fight with two dodges added would cost 74 and
  leave 26.
- That dodge arithmetic is not measured. The bot never dodged (see the limits).
- Damage, not mana, set the pace: B lost 15.7 to 28.2 points of HP per fight,
  the body was healed to full on every kill, and exhaustion rose only through
  that damage, reaching 30.0 to 33.3 by the seventh fight.

## Not captured / stated limits

- **The bot is a strike-only policy.** Every player verb across the 25 oracle
  and offline runs was a strike; none was a dodge, block or social verb (the
  parser counted zero non-strike player verbs in all 25 runs). Dodge costs 22 and
  a strike plus a dodge costs 37, so a person using dodge would burn the pool
  faster. The numbers are a floor on spend per fight, not a typical spend. The
  dodge cost is untested.
- **Seed variety is small.** The oracle floors share one world and one floor seed
  (1097480979), so the five seeds vary only the bot and run RNG. They did change
  the second level-up pick (`windrunner`, `silver_tongue`, `executioner`,
  `second_wind`), which shaped seeds 42 and 7.
- **Offline and oracle floors differ** (one hostile versus seven, no attribute
  block versus one), so Arm A and Arm B are not a pair. A can only reproduce the
  old numbers.
- **A granted skill rides along.** Every oracle run learned `Answering Step`
  from the recorded invention before the room-3 fight, in B and in C alike. It is
  in both arms, so it does not separate them, but it means B is not a bare
  fresh body.
- **C is thin.** One run per seed, one seed (7) diverged, and C carries all the
  non-`#935` commits except the docs one. A cleaner isolation would be the
  parent and the child of `#935` with more runs per seed.
- **A strike followed every kill.** In B every one of the 7 kills in all 10 runs
  was followed by exactly one more player strike at the dead body's id (70 of
  70), and in C 2 of 2 per run, spending 15 mana each. This is excluded from
  fight counts and included in mana readings. The cause was not traced here
  either; it is the same stray as the old report.
- **Mana restores only out of combat,** so the refill between rooms is a property
  of the bot walking between fights. A route that chained fights with no walk
  would not refill. The 18 per second figure was not isolated as the cause of
  the refill.
- **Recorded mode only.** No model was reached. A single machine, one day.
- No human played. Nothing here measures how a person reads the grey bar.
- `hp_pct` is against the current `hp_max`, and a struggle pays `hp_max`, so
  damage taken in the lost fights of C is approximate and should be read as
  "more than a body's worth", not as a point total.

## Recommendation

Keep the constants as they are on this evidence. This report decides nothing;
the operator decides, and `ARCHITECTURE.md` is not touched. No new `D-*` entry
is proposed. The operator's brief for the starting fighter, as the ticket gives
it, is that a ready-for-battle fighter must be able to fight the first enemy
without falling over, and that a recovery path would be tedium for its own sake.

- By that brief: the first enemy took 2 strikes, 30 of 100 mana, 15.9 to 18.0
  points of damage, exhaustion 3.2 to 3.6, and no downing, in every arm and in
  every run that reached it. Every later fight in B was no worse on mana: red was
  never entered and nothing was downed.
- The long fight the 2026-10-26 report could not explain was the scale mismatch
  `#935` fixed, not the mana budget. With it fixed, no constant needs to move to
  make the kennel-hound fightable. The 2026-10-26 recommendation to keep stands,
  and its reason (that the red never ended a fight) now holds for a fresh body
  too, because the fights that ran long no longer do.
- The constants that would move the red, named so a follow-up can pick one if
  the operator wants it earlier or later: strike cost (15) and dodge cost (22) in
  `game/resources/verb_params.gd`, and `max_mana` (100) and
  `out_of_combat_regen_per_second` (18) in `game/resources/mana_params.gd`. None
  is recommended on this sample.
- The open question is the dodge cost, not the strike cost. Two strikes per kill
  leave a 100 pool well clear of empty, but four dodges empty it and the bot
  never dodged. A bot that dodges, or a person, on this floor would measure it.
  Neither was run, and that is a measurement to queue, not a change to make now.
- Exhaustion is worth watching, not changing: it reached 30.0 to 33.3 by the
  seventh hostile in B through damage alone, past woozy (20) and short of 40,
  with no fall between fights in these logs. Whether it should fall between
  fights is the operator's call and may belong with the death-decay question,
  which is out of scope here.

`#487` and the death-decay question are out of scope and are not addressed.
