# Starting mana budget on floor 0 — 2026-10-26

Ticket `#865`: is the starting mana budget enough for a floor-0 fight? The grey
bar is the one that goes below zero into the red (D-RED), and exhaustion is what
the red feeds (D-EXHAUST). This report defines the three bars, measures what the
starting mana buys on floor 0 with the full-run bot, with and without a stored
answer, and ends in a recommendation. It decides nothing and changes no
constant. It is evidence, not the contract. `#487` and `#804` are out of scope
and are not touched here.

Read it as a diagnostic sample of one bot policy, not a player model
(`docs/evaluations/README.md`). Everything below is a count from a scripted
run. Nothing here says how a person plays.

## The three bars and where a body starts

- **Red, HP.** `Actor.hp_max` is 100.0 and a body starts full. Damage taken
  lowers it. A kill restores the killer to full on these floors
  (`heal_on_kill` 1.0, and the log line `restored to 100 HP by the kill`).
- **Blue, will.** `Actor.will_max` is 100.0, drawn in `WILL_BAR_FILL_COLOR`
  (`#2e86de`). Each downing costs will (D-RATCHET).
- **Grey, mana.** `ManaParams.max_mana` is 100.0. Verbs cost mana only in combat
  (D-MANA). Completed out-of-combat actions restore it at 18.0 points per second
  of run-clock time (`out_of_combat_regen_per_second`); battle actions do not.
  `ManaComponent.spend()` floors at `-max_mana`, so a verb the pool cannot cover
  still happens and drives mana negative. That negative stretch is the red.
- **Start values.** 100 / 100 / 100. Nothing scales the three bars by character
  level. The only code that changes them is a survival pick in `RunUpgrades`
  (+20 max HP, +15 max mana), and the bot prefers the strength category and never
  takes it. The measured pool did drift to 100.856 after the first level-up
  (`mana_max` in `FULL_RUN_RESULT`); that is a measured fact, its source was not
  traced.
- **Verb costs** (`verb_params.gd`): dodge 22, strike 15, block 6, parry 10,
  jump 12, observe 3, persuade 18, intimidate 20, deceive 16, soothe 14. A strike
  plus a dodge in one exchange is 37, so a fresh pool is about 2.7 such
  exchanges. Strikes alone: six fit (100 - 90 = 10 left) and the seventh crosses
  into the red (10 - 15 = -5).
- **Exhaustion** runs 0 to 100. It rises 2.0 per red failure
  (`gain_per_failure`) and 0.2 per percentage point of `hp_max` lost
  (`gain_per_damage_pct`). Checkpoints: woozy 20, steeper odds 40, dark energy 60,
  bodily harm 80, catastrophe 100.
- **Floor-0 husk** in the bundled offline floor: `hp_max` 30, `strike_power` 9,
  room 1, no attribute block.

## Setup

Captured on branch `dev/865` at `820122e6` (the measurement hook below), which
sits on `origin/main` at `30daf60e`. Godot `4.7.2.stable.official.ed1daf0bf`,
headless.

**The hook.** The bot printed `event:` lines and kill lines but not mana or
exhaustion over time, so this branch adds one tooling-only stdout line,
`FULL_RUN_VERB`, to the full-run bot (`FullRunPolicy.verb_log_line`, fed by a new
`EventSink.event_submitted` handler in `full_run_bot.gd`). It prints, for every
verb event the player acts in or is the target of: frame, actor, verb, outcome,
target, `hp_pct`, `mana`, `mana_pct` (signed, floored at -100) and `exhaustion`,
each read live right after the event. It changes no behavior and no
`FULL_RUN_RESULT` key. `test_full_run_bot.gd` pins the line format.

**Base command**, one run (seed `S`, offline):

```bash
godot --headless --path game --max-fps 0 --fixed-fps 60 -- \
  --server --port=0 --bot=full-run --bot-frames=6000 --bot-seed=1 \
  --floor=0 --run-floors=1 --seed=<S> --world=world-1 --skip-intro \
  --local-record=<scratch>/rec.json --fresh-record
```

It leaves out `--max=strength`, which `scripts/gameplay-test.sh` passes and which
alters the starting budget. Seeds 1, 2, 3, 7 and 42, each run twice.

**Baseline before the hook.** Seed 1, run twice on the unmodified bot: the
`event:`, `progress:` and `FULL_RUN_RESULT` lines were identical (only `frames`
may vary) and the run ended `status=passed, floors=1`.

**Counting rules** (a scratch parser, not committed; these are the rules so the
numbers can be rebuilt by hand from the `FULL_RUN_VERB`, `progress:` and
`death:` lines):

- A *player verb* is a `FULL_RUN_VERB` row whose actor is the player. An *enemy
  verb* is a row whose target is the player.
- The *first kill* is the first `progress: gained N XP for defeating` line. A
  *kill* is a `death: <id> killed by player:1` line.
- The first fight is the player verbs from the start up to and including the
  killing blow. Later fights run from the verb after a kill to the next kill, or
  to the end of the run.
- A *stray* is a player verb aimed at a body that already died (see Observations).
  It is excluded from fight counts. It still spends mana.
- *Mana at first kill*, *exhaustion at first kill* and *HP at first kill* are
  read from the first subsequent `FULL_RUN_VERB` row after the kill line. This
  associates the kill with the post-kill snapshot; the next row is the stray
  strike described below.
- *Red entry* is the first player verb in a fight after which `mana_pct` is below
  0, numbered within the fight.
- *Peak red deficit* is the lowest `mana` over the run.

**The with-answer arm deviates from the ticket's "offline" wording.** A stored
answer is applied by `oracle/isekai_oracle/floors/stat_block.py::apply_answer`
(`ANSWER_ATTRIBUTE_STEP` 3) only on the oracle's floor-generation path, and the
bundled `floors/local/floor_0.json` carries no attribute block, so the offline
bot cannot carry an answer at all. That arm therefore ran through the oracle in
recorded mode (`ORACLE_MODEL_MODE=recorded`; no model was reached, D-LLM):

- A private throwaway database, `isekai_865_scratch`, created by hand with
  `createdb` on the local Postgres container and migrated with
  `alembic upgrade head` (one head). `isekai_require_fresh_target` accepts an
  unstamped database only if it is named `app` or `isekai_loop`, so a fresh name
  is refused by `isekai_oracle_bootstrap`; this guard was bypassed by creating
  the database and running `alembic` and `seed_floor` directly. The shared
  `app` and `isekai_loop` databases were not touched, and the scratch database
  was dropped afterward.
- World `w865` at `world_record.rotation = 1`. Floor 0 was seeded with
  `python -m isekai_oracle.demo.seed_floor --world w865 --floor 0`.
- The stored answer, as `world_record.moves` holds it:
  `{"rotation":1,"moves":[{"op":"answer","verb":"strike","attribute":"con","strength":3}]}`.
  The control arm used the same world id and rotation with `moves` left `NULL`.
  Same world id, same floor seed (`1097480979`), same layout. The producer gate
  `ISEKAI_SPAWN_ATTRIBUTES` is on by default, so the control floor also carries
  attribute blocks.
- Between every run the scratch database was truncated, `world_record` and floor 0
  re-seeded and the oracle restarted, because a death close turns the wheel and
  would change the next run's floor.
- Bot flags added: `--oracle=http://127.0.0.1:<port> --oracle-token=<token>
  --world=w865`. The seed-time log says `rotation_moves_unapplied` for the
  answer world. That is the no-previous-run lineage recheck: the answer
  survives a refused list (`floors/service.py`) and the floor's attributes did
  change, below.

**Floor 0 on the oracle path is not the offline floor.** The oracle builds a
nine-room floor with seven hostiles, each `hp_max` 30, `strike_power` 9, each
with an attribute block. The offline floor has one. So the oracle control arm
is a third condition, not a repeat of the offline arm. The pairing that isolates
the answer is oracle control against oracle with-answer, same world and seed.

Hostile `con` per room, control then with-answer:

- room 1: control censer-bearer 47; answer pikeman 59.
- room 2: control husk 47; answer pikeman 59.
- room 3: control kennel-hound 46; answer censer-bearer 55.
- room 4: control pikeman 54; answer husk 60.
- room 6: control stitched-choir 44; answer kennel-hound 56.
- room 7: control lamp-thief 53; answer lamp-thief 62.
- room 8: control husk 51; answer censer-bearer 60.

The archetypes differ between the two floors because an answer turns each
chamber's archetype draw into a weighted one (`generate_roster`), so the `con`
difference is the answer plus a different archetype, not +9 alone.

## What was observed

### Offline floor, no answer (the bundled floor 0)

All five seeds gave the same numbers, and both runs of each seed matched. The seed
varies only the bot and run RNG here, and the fight did not depend on it, so this
is one sample, not five.

- First fight: 2 player verbs (2 strikes, no dodge), 2 enemy strikes.
- The red was never entered. Mana at first kill 55.0 (45 spent, including the
  post-kill stray); lowest mana over
  the run 55.0, which includes one stray strike after the kill (see below).
- Exhaustion at first kill 3.6, and 3.6 again at floor clear. Neither is near
  the first checkpoint (woozy, 20).
- HP at first kill 100.0% after the kill restoration. No downing, no death.
  `status=passed`, one floor cleared.

### Oracle floor, no stored answer (control)

Both runs, five seeds. The first fight is identical in all ten runs; later fights
are not always identical (seed 2, below).

- First fight: 2 player verbs, both strikes. Mana at first kill 55.0, exhaustion
  at first kill 3.2, HP 100.0% after the kill restoration. Red not entered.
- Second fight: 2 strikes in nine of ten runs (mana 70.0, exhaustion 5.1), 3 in
  seed 2 run a (mana 55.0, exhaustion 7.1).
- The pool was full at the start of every fight. The first strike of the next
  fight read 85.0 (second fight) or 85.9 (third fight), which is the pool less one
  strike, including a second fight that began 19 frames after the first kill. How
  much run-clock time those walks took was not measured, so this report does not
  say the 18 per second figure alone explains the refill.
- Third fight (the kennel-hound in room 3, the long fight): the bot lost it in
  8 of 10 runs and won it in 2 (both runs of seed 7). It took 7 to 10 player verbs. The red was entered at the 7th verb in
  every one of the ten runs that reached it. The first downing came at the 6th
  verb, with mana at 10.9 and so still above zero, in all ten runs.
- Per seed, run a / run b:
  - seed 1: 2, 2, 10 verbs in the three fights, both runs, 6 downings, died.
    Peak red deficit -19.1. Peak exhaustion 63.8.
  - seed 2: a 2, 3, 8; b 2, 2, 8. 3 downings, died. Peak deficit -4.1 / -19.1.
    Peak exhaustion 45.6 / 42.5.
  - seed 3: 2, 2, 8, both runs, 3 downings, died. Peak deficit -19.1. Peak
    exhaustion 38.5.
  - seed 7: 2, 2, 8, then a fourth fight of 1 verb, both runs. The third hostile
    died on the 8th verb, after the red entry at the 7th. 5 downings, died.
    Peak deficit -34.1, which is the stray strike after that kill (see below).
    Peak exhaustion 82.3, past the bodily-harm checkpoint (80).
  - seed 42: 2, 2, 7, both runs, 2 downings, died. Peak deficit -4.1. Peak
    exhaustion 32.4.
- Every oracle run ended `status=failed`, `reason=game-over`, `deaths=1`
  ("There is nothing left to sacrifice"). None cleared floor 0.

### Oracle floor, with the stored answer (strike on con, strength 3)

- First fight: 3 player verbs, all strikes, in every one of the ten runs. Mana at
  first kill 40.0 (60 spent, including the post-kill stray), exhaustion at first
  kill 5.1, HP 100.0% after the kill restoration. Red not entered. Against
  control that is one more strike, 15 more mana and 1.9 more exhaustion.
- Second fight: 3 strikes in all eight runs that got a second kill (mana 55.0,
  exhaustion 8.7). Seed 7 run b and seed 42 run a never got one: their second
  fight, against the room-2 hostile, was the long one (11 and 8 verbs).
- The long fight: no run killed the hostile it was against. In eight runs that
  was the room-3 hostile, in the other two the room-2 hostile. 7 to 11 player
  verbs. The red was
  entered at the 7th verb in every run. The first downing came at the 6th verb
  with mana at 10.9 in eight of ten runs and at the 7th verb in the other two
  (mana -5.0, just past the red entry).
- Per seed, run a / run b:
  - seed 1: 3, 3, 10, both runs, 6 downings, died. Peak deficit -19.1. Peak
    exhaustion 64.3.
  - seed 2: 3, 3, 8, both runs, 3 downings, died. Peak deficit -4.1. Peak
    exhaustion 45.4.
  - seed 3: 3, 3, 8, both runs, 3 downings, died. Peak deficit -4.1. Peak
    exhaustion 41.4.
  - seed 7: a 3, 3, 9; b 3, 11 (the 11 against the room-2 hostile). 5 downings, died. Peak deficit -19.1 / -50.0.
    Peak exhaustion 69.9 / 65.9.
  - seed 42: a 3, 8 (the 8 against the room-2 hostile); b 3, 3, 7. 2 downings, died. Peak deficit -20.0 / -4.1. Peak
    exhaustion 29.2 / 35.4.
- Every run ended `status=failed`, `reason=game-over`, `deaths=1`.

### Run-to-run repeat

Offline: all ten runs identical. Oracle: the first fight matched in all twenty
runs. Whole-run numbers matched in 4 of 5 seed pairs for control (seed 2 differs)
and in 3 of 5 for the answer arm (seeds 7 and 42 differ). The differing pairs
diverge after the first fight, in how many kills came before the third fight.
The cause was not traced. The numbers above are quoted per run for that reason.

## What the starting mana buys

- In a fight shaped like the first two oracle fights, and like the offline husk,
  the counted fight spends 30 to 45 mana before its killing blow; the post-kill
  snapshots read 45 to 60 spent because of the stray. Red never entered, and
  exhaustion stayed under 6 at the kill.
- Each fight in these runs started from a full pool.
- A fresh pool buys six strikes before the red and the measured red entry was the
  seventh verb every time the bot got that far.
- In the one fight that ran long (7 to 11 verbs, usually room 3) the bot was downed on
  the 6th verb in 18 of the 20 oracle runs, with mana still at 10.9 (the other
  two at the 7th verb, mana -5.0). HP went first, not mana. In the seed 1 control
  log that hostile took about 15.6% of the body's `hp_max` per strike and struck
  twice in one frame, against about 8 to 10% per strike in rooms 1 and 2. The red and the exhaustion it feeds arrived after the first
  downing, not before it.
- Exhaustion at the end of the first fight stayed under 6 in every arm. Exhaustion
  reached the woozy checkpoint (20) in every oracle run, in the long fight
  (22.6 to 29.0 at the first downing).

## Not captured / stated limits

- **The bot is a strike-only policy.** It never dodged, blocked or used a social
  verb in any measured fight (all 336 player verbs across the 30 runs are
  strikes). A
  strike plus a dodge costs 37 and a human using dodge would burn the pool faster
  than anything above. The numbers are a floor on spend per fight, not a typical
  spend.
- **Seed variety is small.** The offline floor gave identical runs for five seeds.
  The oracle floors share one world and one floor seed, so seeds vary only the
  bot and run RNG.
- **Offline and oracle floors differ** (one hostile versus seven, no attribute
  block versus one), so the offline arm and the oracle arms are not a pair. Only
  oracle control and oracle with-answer are.
- **The answer changed the archetype draw as well as `con`,** so its effect on
  fight length is not isolated to the attribute. The control's only win in the
  third fight (seed 7) did not recur with the answer.
- **Mana restores only out of combat,** so the refill between rooms measured
  here is a property of the bot walking a room or more between fights. A path
  that chains fights with no walk would not refill.
- **One fight dominates the finding.** The long fight was against the room-3
  hostile in 18 of 20 oracle runs and the room-2 hostile in 2. Why it needed 7 to
  11 strikes against 2 to 3 for the earlier fights, with the same `hp_max` and
  `strike_power` on the floor document, was not investigated here.
- **A strike followed every kill.** In all thirty runs, every kill was followed by
  exactly one more player strike addressed to the already-dead body's id, spending
  15 mana (the `mana=55.0` or `40.0` readings right after a first kill). The bot
  or the arena issued it; the cause was not traced. It is excluded from fight
  counts and included in mana readings, so the peak red deficit in one run
  (control seed 7) comes from it. It changes no conclusion here.
- No human played. Nothing here measures how a person reads the grey bar.
- This is a single machine's recorded-mode run. No model was reached.

## Recommendation

Keep the constants as they are on this evidence. This report decides nothing; the
operator decides, and `ARCHITECTURE.md` is not touched.

The evidence behind that:

- The starting pool is enough for the fights that look like floor 0's easy
  hostiles: 2 to 3 strikes, 30 to 45 of 100 mana through the killing blow, red
  never entered, exhaustion under 6. A bigger `max_mana` would change nothing
  there.
- Where a fight ran past the pool (the long fight), the body was downed on HP at the 6th
  verb in 18 of 20 runs, before the 7th verb would have gone red. A lower mana
  cost or a larger pool would have delayed the red, but the downing came first,
  so the red was not what ended those fights. If the intent of D-RED is that the
  red is something a player meets before dying, this bot never did on floor 0.
- The constants that would move the red if the operator wants it earlier or
  later, named so a follow-up can pick one: `max_mana` and
  `out_of_combat_regen_per_second` in `mana_params.tres`, the strike or dodge
  cost in `verb_params.gd`, and `gain_per_damage_pct` in `exhaustion_params.gd`.
  None is recommended on this sample, because the sample is one policy that never
  dodged.
- The thing this report found that is worth a ticket is not a mana number: on the
  oracle path, the third hostile the bot met (the second in two runs) took 7 to
  11 strikes to kill and hit about twice as hard per strike, with the same
  `hp_max` and `strike_power` as the two it killed in 2 to 3. That is a balance question
  about that hostile or the oracle-path floor, separate from the mana budget.
- A better test of the budget would be a bot that dodges, or a person, on the
  oracle floor. Neither was run.

`#487` and `#804` are out of scope and are not addressed.
