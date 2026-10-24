# RFC 0009 — The clock

**Date:** 2026-09-25
**Status:** shipped — design settled with the operator 2026-09-25 (item 6 taken under delegation); [v0.6.0](https://github.com/mattwwarren/isekai/milestone/7) closed, issues #411–#422; C1 #422 merged
**Project:** isekai (異世界)
**Milestone:** [v0.6.0 — The clock](https://github.com/mattwwarren/isekai/milestone/7)
**Issues:** #411–#422

## Summary

D-TURN made the game turn-based and left two things unsaid: how cooldowns count
in turns, and what the turn layer sits on. What it sits on today is the wall
clock. Every verb cooldown, every social break, every dodge window and every
floor refill is a deadline read off `Time.get_ticks_msec()`, underneath a turn
layer that gives every body exactly one action per rotation. The result is a
turn-based game whose outcomes still depend on how fast the machine runs: the
full-run bot freezes under `--fixed-fps` (#345) because one strike cooldown
spans a thousand frames, and no run is reproducible from its seed.

This RFC replaces that substrate with one clock. **Turns are fluid, and time is
relative to the fastest thing on the field.** Every body has a speed; its next
action lands at its last action plus a base interval over its speed, on a fixed
integer tick; whoever is due soonest acts next. A player decision still
resolves first and everything due before the player's next decision lands after
it, in clock order, as one beat. A fast hostile acts twice in that beat; a slow
one sometimes not at all. A horde does not become a wall of individual turns:
bodies of one archetype in one speed band share one entry and act together.

Cooldowns count the acting body's own turns (#238), so a faster body gets more
of everything and the cooldown remains the brake. No gameplay decision reads the
operating-system clock again; wall time drives presentation only. `--realtime`
is deleted, the harnesses run the game players play, and a run is a pure
function of its seed, which is a CI gate.

## Motivation

- **The turn layer rides on the wall clock.** `TurnBasedCombat`
  (`game/combat/turn_based_combat.gd`) owns phases, a `turn_index`, and D-ORDER's
  `_turn_queue` of players, and `_prepare_attacks` gives every standing hostile
  in range exactly one telegraphed attack per turn. There is no speed, initiative
  or frequency anywhere. Beneath it, `verb_controller.gd:614` sets
  `cooldowns[verb] = Time.get_ticks_msec() + spec.cooldown_ms` and `:561`
  gates every player verb on it; only the enemy-internal `resolve_turn` path
  bypasses the gate (`:222-228`).
- **It is observably wrong.** #345's live repro: 1977 strike attempts refused on
  `cooldown` against 5 that landed, because `--fixed-fps` runs ~0.45 ms of wall
  time per engine frame. The same freeze is intermittent under `--realtime`,
  depending on machine load. #345 is parked on this RFC.
- **It is everywhere.** Roughly sixty `Time.get_ticks_msec()` call sites in
  `game/`. The gameplay-deciding ones include social breaks (`actor.gd:378,398`),
  dodge i-frames and stagger (`guarded_body.gd:31-37,67-71`), the backlash
  fallback (`backlash_remap.gd:46-51,124-140`), floor refill
  (`floor_state.gd:161-163`), the level-up listening deadline
  (`run_level_up.gd:326`), the observe/deceive attention deadline
  (`actor.gd:355,360`), the block-to-parry window (`verb_controller.gd:468-476,639`), the death delay (`game_over_flow.gd:209`), and motif
  window trimming (`effect_interpreter.gd:158`). `scripts/loop-test.sh:68-70`
  states the dependency outright: every cooldown, telegraph and motif window "is
  measured in real milliseconds".
- **The harnesses test a mode nobody plays.** D-TURN keeps `--realtime` "only so
  regression harnesses and bots can exercise verb resolution without a clock",
  and both harnesses use it (`gameplay-test.sh:38`, `loop-test.sh:78`). #346 has
  since made the full-run bot move through turn-gated steps, so the reason is
  gone.
- **D-TURN's open item is load-bearing.** In turn-based play a cooldown in
  milliseconds is meaningless (#238): a turn has no duration, so every verb is
  effectively off cooldown by the next decision unless the wall clock happens to
  disagree. RFC 0005's D-TEMPO, still a draft, would make turn frequency the
  reward for a build, and cooldowns are the only brake on it.

## Design

### What the engine does today, and what has to move

Read against `origin/main` at `dd2bce6` on 2026-09-25.

1. **Two kinds of "real time".** OS-clock reads (`Time.get_ticks_msec()`) are
   nondeterministic across machines and load; delta-accumulated counters
   (`enemy_square.gd:27-28,61-68`, `_elapsed_ms += delta * 1000.0`) are
   deterministic per frame count but still count frames, not turns. Both move to
   the clock; presentation keeps both.
2. **Backlash is already dual-clocked.** `backlash_remap.gd` treats
   `duration_turns` as authoritative whenever `Arena.containing()` resolves and
   keeps `active_backlash_until_ms` only for the bare-fixture case. That is the
   pattern this RFC generalises, and the fallback is what it removes: tests get
   a test clock instead of a wall-clock escape hatch.
3. **`cooldown_ms` is a contract field.** `contract/schema/common.json:149-161`
   enumerates `verb.<verb>.cooldown_ms` and `window_ms` for all thirteen verbs
   as Effect targets. The oracle reads the same units in `VerbModifier`
   (`domain/credit.py`), the invention clamps (`skills/clamps.py:37`,
   `add=(-500,500)`), and the balance model (`balance/fight.py:167-190`). Stored
   skills in the ledger carry effects that target it. Changing the unit is one
   seam across all three and a data migration. Under D-WINDOW the `window_ms`
   targets are removed rather than converted.
4. **The oracle's balance model has no clock either.** `fight.py` alternates
   rounds (`MAX_ROUNDS=120`, `ENEMY_ATTACK_PERIOD_ROUNDS=3`). With every speed at
   1.0 the new clock is that model; the model only changes units.
5. **D-ORDER's queue survives as an ordering rule.** `_turn_queue` is join order,
   rotated after each turn. On the clock, players are bodies with a due time, and
   D-ORDER's rule ("a second player is another body with decisions, not a second
   clock") is exactly what the clock implements.
6. **Tests that assert wall time.** `test_backlash_remap.gd`,
   `test_break_legibility.gd`, `test_break_states.gd`,
   `test_player_break_state.gd`, `test_dodge_iframes.gd`, `test_parry_window.gd`,
   `test_floor_respawn.gd`, `test_level_up_offers.gd`, and
   `test_verb_authority_and_events.gd:172` stamp or wait on
   `Time.get_ticks_msec()`. `test_turn_based_battle.gd` and
   `test_turn_order_multiplayer.gd` test queue mechanics and are largely
   clock-agnostic.
7. **A determinism harness exists.** `scripts/gameplay-test.sh` with
   `GAMEPLAY_REPLAY=1` runs each seed twice and diffs a decision and route
   signature, excluding raw physics-frame counts. This RFC extends it and makes
   it the gate; it does not invent another.

### Epic I — The clock

One authority-owned clock for the whole run. Its unit is an integer tick that
never changes. Every body carries a `speed` (a positive number; 1.0 for every
body this RFC ships) and a `next_at` tick. A body that acts is rescheduled at
`next_at + BASE_INTERVAL_TICKS / speed`, rounded on the tick; the body with the
smallest `next_at` acts next; ties break by a seeded order so a run is a
function of its seed. A player decision — a panel verb or one board step, as
D-TURN has it — resolves first. Every hostile action due before that player's
next decision then lands after it, in clock order, as one beat. With every speed
at 1.0 that is exactly today's one-attack-per-hostile turn, which is the
equivalence the first ticket proves before anything is tuned.

The clock does not stop outside a fight. D-TURN already says hostile movement
never advances on the wall clock with the mode on, in or out of a fight; out of
a fight each player decision simply advances the clock by that player's
interval, which is what lets a left floor refill on ticks rather than seconds. The
barrier between the two is D-TURN's existing fight-start rule, unchanged; how
that barrier should really work — visible encounters the player chooses, aggro
areas a player can walk between — is a later design (#406), not this RFC's.

Speed comes from the spawn and the body this RFC ships, never from the gap:
deriving it from the attribute gap is D-TEMPO's, in RFC 0005, and this clock is
the substrate that makes D-TEMPO a one-line change to where `speed` comes from.

"Relative to the fastest thing on the field" is how the clock is paced and
shown, not its unit. The beat between two player decisions plays out at a pace
normalised to the fastest body present, and the turn strip reads in those terms.
If the unit itself were the fastest body's interval, killing that body would
rescale every pending action and cooldown mid-fight.

### Epic II — Cooldowns in turns

A cooldown counts the acting body's own turns: "strike: ready again after one of
your turns". A faster body cycles its verbs faster in field time, which is what
makes speed a reward, and slower bodies are braked the same way. The contract
unit becomes `cooldown_turns` (an integer), converted once from the shipped
milliseconds at 700 ms to the turn, rounded up, and every consumer moves in the same
change: the Effect targets, `VerbSpec`, `verb_params.tres`, the oracle's
`VerbModifier`, the invention clamps, the balance model, every fixture, and every
stored skill whose effect targets a cooldown. Woozy's multiplier applies to turns
and rounds up. Response windows go entirely (D-WINDOW): under D-TURN a dodge,
block or parry already answers the attack that lands after it, so a window in
milliseconds has nothing left to measure.

### Epic III — No wall clock

No gameplay decision reads the operating-system clock or accumulates frame
deltas. Breaks, dodge i-frames and stagger, backlash, floor refill, the level-up
listening deadline, the death delay and motif windows count clock ticks or the
body's own turns; the backlash wall-clock fallback goes, and tests drive a test
clock. Presentation — telegraph animation, hit feedback, afterimages, rings,
hit-stop, touch controls — keeps wall time and says so in one line where it
reads it. A guard test fails the build when a gameplay file reads
`Time.get_ticks_msec()` outside an explicit presentation allowlist.

`--realtime` is deleted. `gameplay-test.sh` and `loop-test.sh` run turn-based,
`dodge_bot.gd` stops converting milliseconds to physics frames, and the replay
harness asserts that the same seed produces the same full signature twice with
or without `--fixed-fps`. #345 is re-run against the result: its regression test
stays, and the freeze should simply be gone.

### Epic IV — Reading a horde

A horde must not read as thirty separate turns. Hostiles of one archetype whose
speeds fall in one band share one clock entry and act as one group in the beat.
A turn strip shows what is in front of the player — the next few entries, groups
as "×12 husks" — and never a body's internal numbers.

## Phasing

| Wave | Track A (oracle) | Track B (game) | Seams / docs |
|------|------------------|----------------|--------------|
| 0 (seams, blocking) | | | S1 — contract: cooldowns in turns |
| 1 | A1 — the oracle counts turns | B1 — the timeline clock | |
| 2 | | B2 — the cooldown gate counts turns · B3 — no wall clock in gameplay · B4 — reading a horde | |
| 3 | | B5 — delete `--realtime`; determinism is a gate | |
| 4 | | | C1 — carry these decisions into ARCHITECTURE.md |

## Resolved decisions

Every `D-*` below is a **proposal**. None is the contract until a pull request
touching `ARCHITECTURE.md` carries it and the operator merges that pull request.
Rewords of standing entries are marked as such.

Carried into ARCHITECTURE.md by #422. Where the shipped contract differs from a
proposal below, ARCHITECTURE.md states what shipped: D-WALL records that a motif
carries no evaluation window (#442) rather than `window_ticks` (item 6 below is
superseded) and bounds downstream round-trips on the wall clock under D-AUTH
(#419); D-COOLDOWN's example is strike 420 → 1; D-WINDOW states the
block-to-parry rule and says a skill left with no effect is kept in quarantine;
and D-GROUP carries the operator's #420 decisions on what a group resolves and
what the strip counts.

- **D-CLOCK — One seeded clock, owned by the authority, for the whole run.** Its unit is a fixed integer tick. Every body has a `speed` and a `next_at`; a body that acts is rescheduled at `next_at + BASE_INTERVAL_TICKS / speed`; the body due soonest acts next, ties broken by a seeded order. A player decision resolves first and every hostile action due before that player's next decision lands after it, in clock order, as one beat. The clock runs in and out of a fight; out of a fight each decision advances it by the deciding player's interval. D-TURN's fight-start rule remains the barrier between the two.
- **D-SPEED — Speed comes from the spawn, and is 1.0 for everything this RFC ships.** The clock is proven equivalent to today's one-action-per-rotation turn at uniform speed before anything is tuned. Deriving speed from the attribute gap is D-TEMPO's (RFC 0005, draft) and is not built here.
- **D-PACE — Time is paced relative to the fastest thing on the field.** The beat between two player decisions plays at a pace normalised to the fastest body present, and the turn strip reads in those terms. The clock's unit never changes with who is present.
- **D-COOLDOWN — A cooldown counts the acting body's own turns.** The contract unit is `cooldown_turns`, an integer, converted once from the shipped `cooldown_ms` at 700 ms to the turn, rounded up (strike 1400 → 2, dodge 350 → 1); a nonzero delta converts to at least one turn in its direction. This closes D-TURN's open item on how cooldowns count in turns.
- **D-WALL — No gameplay decision reads the wall clock.** Cooldowns, breaks, stagger, backlash, floor refill, deadlines and motif windows count clock ticks or own turns; a motif's `window_ms` becomes `window_ticks` in the contract. Presentation may read wall time and says so where it does. A run is a pure function of its seed, and the replay harness gates it in CI.
- **D-WINDOW — Response windows are gone.** `window_ms` is removed as a `VerbSpec` field and as an Effect target. A dodge, block or parry answers the attacks that land after it in the same beat, as D-TURN already has it, and the block-to-parry conversion becomes a turn rule that keeps today's turn-based outcome. Stored skill effects that target a window are removed by migration; a skill left with no effect is removed from the ledger, and each removal is logged.
- **D-GROUP — A horde acts as groups.** Hostiles of one archetype in one speed band share one clock entry and act together in the beat; the turn strip shows the next entries, groups as a count, and no internal numbers.
- **D-TURN — Combat pauses at the decision.** *Rewords the standing D-TURN.* The turn clock is D-CLOCK, not a layer over a real-time simulation; the sentence keeping `--realtime` for harnesses is deleted; the open item on cooldowns is closed by D-COOLDOWN. The decision-then-waiting-attacks order and explicit target selection's open status are unchanged.
- **D-BACKLASH — Losing control is a backlash the model invents.** *Rewords the standing D-BACKLASH.* "A bounded number of turns, or their equivalent in real time" becomes "a bounded number of the body's own turns"; the wall-clock fallback is removed.
- **D-ASCENT — Stairs go up, and a left floor refills.** *Rewords the standing D-ASCENT.* A left floor's `respawn_after_s` becomes a refill after a number of clock ticks; the rule is otherwise unchanged.
- **D-ORDER — The clock tracks every player in a fight.** Unchanged. D-CLOCK is the one queue D-ORDER already requires; players are bodies with due times.
- **D-SIM — Two simulators with different jobs.** Unchanged. Its text is untouched; A1 moves the balance model's inputs from milliseconds to turns.
- **D-LLM — One model, recorded in tests.** Unchanged. If any prompt renders the Effect target list, its fixtures re-record against the new target names.
- **D-MOVE — Momentum-based movement.** Unchanged. Velocity and friction animate a step between decisions; they never decide when anything happens.

### Settled with the operator — 2026-09-25

1. **Windows are dropped.** The operator: "Do whatever makes sense for the game.
   I think dropping it is the right call." D-WINDOW removes `window_ms` rather
   than converting it.
2. **700 ms to the turn, rounded up.** The operator: "I think your conversion
   rate makes sense." Written into D-COOLDOWN.
3. **One clock outside fights, with a clear barrier.** The operator: "Yes, one
   clock outside of fights but I think that also necessitates a clear barrier
   between combat and non-combat", in the spirit of recent Pokémon games
   (visible hostiles, chosen encounters) and Toontown (walking between enemies
   without pulling aggro), and "probably too much for this particular RFC".
   This RFC keeps D-TURN's fight-start rule as the barrier; the design is filed
   as #406. RFC 0005's "out of combat there is no clock at all" is reworded when
   0005 is revised.
4. **"Relative to the fastest" is pacing.** The operator: "I think you got the
   reading correct. The pace is determined by whoever is fastest." D-PACE
   stands.
5. **RFC 0005.** The operator: "That seems fine." This RFC builds the substrate
   and takes nothing else from 0005.

Taken without an operator answer, under item 1's "do whatever makes sense for
the game", and open to the operator's override before buildout:

6. **Motif windows convert to ticks.** A motif's `window_ms`
   (`contract/schema/motif.json`, `contract/motifs/shipped.json`) is a separate
   contract field that both B3's game-side trim (`effect_interpreter.gd:158`)
   and the oracle's motif matching read. It becomes `window_ticks` in S1, with
   the shipped motifs and any stored motif documents migrated, so the authority
   and the oracle count a motif window in one unit. Unlike a response window it
   still measures something on the clock: how close together a body's actions
   must fall to count as one figure.

## Tickets

### S1 — Contract: cooldowns in turns, response windows dropped

- **Epic:** II
- **Wave:** 0
- **Sprint:** 0
- **Depends on:** none
- **Context:** Replace `verb.<verb>.cooldown_ms` with `verb.<verb>.cooldown_turns` (integer, minimum 0) in the Effect target enumeration (`contract/schema/common.json:149-161`), remove every `verb.<verb>.window_ms` target (D-WINDOW), and replace a motif's `window_ms` with `window_ticks` in `contract/schema/motif.json` and `contract/motifs/shipped.json`. Convert every fixture under `contract/fixtures/` and re-sync `game/contract/` (`scripts/sync-game-contract.sh`). Add an alembic data migration that converts every stored skill effect targeting a cooldown (700 ms to the turn, rounded up; `mul` unchanged; a nonzero `add` becomes at least one turn in its direction), removes every stored effect targeting a window, removes and logs any skill left with no effect, and converts stored motif windows to ticks. The oracle and game consumers move in A1 and B2; this ticket lands the contract, the fixtures and the migration, and both sides keep validating.
- **Scope:** D-COOLDOWN, D-WINDOW, D-WALL, D-LLM
- **Acceptance:**
  - No schema or fixture under `contract/` mentions `cooldown_ms`; every Effect fixture that targeted it targets `cooldown_turns` with the converted value, and the drift test between the schema and both implementations passes.
  - The pull request lists every shipped verb's `cooldown_ms` and its converted `cooldown_turns`, at 700 ms to the turn, rounded up, and every shipped motif's converted `window_ticks`.
  - No schema, fixture or shipped motif mentions `window_ms`.
  - The alembic migration converts a seeded ledger containing a cooldown-targeting skill, drops a window-targeting effect, removes and logs a skill left with no effect, and is reversible; `uv run alembic heads` prints one head.
  - `scripts/ci-local.sh` is green.

### A1 — Oracle: the oracle counts turns

- **Epic:** II
- **Wave:** 1
- **Sprint:** 1
- **Depends on:** S1
- **Context:** Move every oracle consumer of cooldown and window milliseconds to turns: `VerbModifier`'s deltas and `BASE_VALUES`/`PER_POINT` (`domain/credit.py`), the invention clamps (`skills/clamps.py:37`, whose `add=(-500,500)` becomes a bound in turns), and the balance model's `strike_hit_chance` and `dodge_avoid_chance` (`balance/fight.py:167-190`) and its reference constants. If any invention, evolution or backfill prompt renders the Effect target list, the affected recorded fixtures re-record against the new names (D-LLM) and the LAN model's address is confirmed before the run.
- **Scope:** D-COOLDOWN, D-SIM, D-LLM
- **Acceptance:**
  - `git grep -n cooldown_ms oracle/` returns nothing outside the migration from S1.
  - The invention clamp bounds a model-proposed cooldown delta in turns, with a test for each bound.
  - The balance model's outputs for the shipped verb set at uniform speed are within the existing tolerance of today's outputs, shown in a test.
  - `pytest` passes in recorded mode with no by-motif fallback; `ruff`, `ruff format --check` and `mypy --strict` are clean from the `oracle/` root.

### B1 — Game: the timeline clock

- **Epic:** I
- **Wave:** 1
- **Sprint:** 1
- **Depends on:** none
- **Context:** Replace `TurnBasedCombat`'s rotation (`game/combat/turn_based_combat.gd`, `_turn_queue`, `_rotate_queue_after_turn`, `_prepare_attacks`, `_resolve_pending_attacks`, `_consume_turn`) with D-CLOCK: an integer tick, `speed` and `next_at` on every body (spawn field, default 1.0), a priority queue ordered by `next_at` with a seeded tie-break, and the beat: the player's decision resolves first, then every hostile action due before that player's next decision lands in clock order. Players stay in the same queue (D-ORDER). Out of a fight a player decision advances the clock by that player's interval. Keep the existing public calls (`request_player_move_step` and the panel path) so bots and the play driver keep working.
- **Scope:** D-CLOCK, D-SPEED, D-ORDER
- **Acceptance:**
  - With every speed at 1.0, `test_turn_based_battle.gd` and `test_turn_order_multiplayer.gd` pass unchanged, and a new test shows the resolved event sequence for a scripted fight equals the pre-change sequence.
  - A body at speed 2.0 acts twice per beat against a player at 1.0, and a body at 0.5 acts every other beat, both in clock order after the player's decision.
  - Two runs of the same seed produce the same order of actions, including ties.
  - gdUnit4 covers the queue, the beat and the tie-break; `TestSupport.assert_input_flag_clear` passes after each test.

### B2 — Game: the cooldown gate counts turns

- **Epic:** II
- **Wave:** 2
- **Sprint:** 2
- **Depends on:** S1, B1
- **Context:** `VerbSpec.cooldown_ms` becomes `cooldown_turns` (`game/resources/verb_spec.gd`, converted values in `verb_params.tres`). The verb gate (`verb_controller.gd:480,561,614`) records the body's own turn count when a verb fires and refuses it until that many of the body's own turns have passed, read from the clock, never `Time.get_ticks_msec()`. The enemy-internal `resolve_turn` bypass (`:222-228`) goes, since hostiles now obey the same gate on their own turns. `window_ms` leaves `VerbSpec` (D-WINDOW), and the block-to-parry conversion (`parry_window_ms()` and `is_parrying()` at `:468-476`, the `block_press_time_ms` stamp at `:639`) becomes a turn rule: the plan measures what today's turn-based play yields for a block answering a telegraphed attack and states that outcome as the rule. Woozy multiplies turns and rounds up (`:368-371`). `EffectInterpreter.FIELDS`/`INT_FIELDS` (`effect_interpreter.gd:51-52`) follow the new target names. `dodge_bot.gd:171` stops converting cooldowns to physics frames.
- **Scope:** D-COOLDOWN, D-WINDOW, D-CLOCK
- **Acceptance:**
  - A strike with `cooldown_turns = 2` is refused on the body's next turn and accepted on the one after, whatever the frame rate, shown under `--fixed-fps 30` and without it.
  - A body at speed 2.0 gets its strike back in half the field ticks of a body at 1.0.
  - A skill that modifies a cooldown through the Effect grammar changes the turn count, with a test.
  - `test_parry_window.gd` and `test_dodge_iframes.gd` assert the turn rules instead of millisecond windows, and a block answering a telegraphed attack produces the same outcome it does in today's turn-based play.
  - `test_verb_authority_and_events.gd` no longer stamps `Time.get_ticks_msec()`; `git grep -n cooldown_ms game/` returns nothing outside generated contract copies.

### B3 — Game: no wall clock in gameplay

- **Epic:** III
- **Wave:** 2
- **Sprint:** 2
- **Depends on:** B1
- **Context:** Move every gameplay-deciding wall-clock read and frame-delta accumulator onto the clock: the observe/deceive attention deadline (`actor.gd:355,360`), social breaks (`actor.gd:378,398`), stagger (`guarded_body.gd:31-37,67-71`; its dodge i-frames go with D-WINDOW), the backlash fallback (`backlash_remap.gd:46-51,124-140`, keeping `duration_turns` and deleting `active_backlash_until_ms`), floor refill (`floor_state.gd:161-163`), the level-up listening deadline (`run_level_up.gd:326`), the death delay (`game_over_flow.gd:209`), motif window trimming (`effect_interpreter.gd:158`), and the hostile telegraph state machine (`enemy_square.gd:27-28,61-68`). Presentation files keep wall time with a one-line comment saying so. Add a test clock that suites drive instead of waiting, and a guard test that fails when a file outside a named presentation allowlist calls `Time.get_ticks_msec()` or `Time.get_ticks_usec()`.
- **Scope:** D-WALL, D-BACKLASH, D-ASCENT
- **Acceptance:**
  - The guard test passes on the tree and fails when a gameplay file adds a wall-clock read.
  - Every suite listed in this RFC's Design item 6 drives the test clock instead of stamping or waiting on wall time, and passes.
  - A left floor refills after its tick count, shown in `test_floor_respawn.gd`.
  - A backlash in a bare fixture with no arena lasts its turns on the test clock, with no millisecond path.

### B4 — Game: reading a horde

- **Epic:** IV
- **Wave:** 2
- **Sprint:** 2
- **Depends on:** B1
- **Context:** Group hostiles of one archetype whose speeds fall in one band into a single clock entry that acts as one group in the beat (D-GROUP), and add a turn strip that shows the next few entries in plain register, groups as a count ("×12"), with no internal numbers. Pace the beat's playback relative to the fastest body present (D-PACE); pacing changes presentation only. The strip is a screen element, not a card (D-CARD).
- **Scope:** D-GROUP, D-PACE
- **Acceptance:**
  - Twelve identical fodder at one speed produce one strip entry and one group action per beat; one of a different archetype or speed band gets its own entry.
  - The strip updates on every decision and never shows HP, will, speed or tick values.
  - Beat playback length scales with the fastest body present, and the resolved event sequence is identical at any pacing, shown in a test.
  - A playtest capture of a horde fight is filed under `docs/playtests/`, with the frame count checked per `CLAUDE.md`.

### B5 — Game: delete `--realtime`; determinism is a gate

- **Epic:** III
- **Wave:** 3
- **Sprint:** 3
- **Depends on:** B2, B3
- **Context:** Delete `--realtime` (`game_bootstrap.gd:184`, `parse_launch_mode`, and `test_game_bootstrap_launch_mode.gd:69-76`) and the continuous-movement path it selects in `movement_component.gd`. Move `scripts/gameplay-test.sh` and `scripts/loop-test.sh` to turn-based play, deleting `loop-test.sh`'s real-milliseconds comment. Extend `gameplay-test.sh`'s replay check so the same seed must produce the same full signature twice, both with and without `--fixed-fps`, and keep `.github/workflows/ci.yml` and `scripts/ci-local.sh` in step parity. Re-run #345's repro and its regression test on dev/345.
- **Scope:** D-WALL, D-TURN
- **Acceptance:**
  - `git grep -n -e '--realtime' -- game scripts .github CLAUDE.md` returns nothing; dated playtest reports are left as written.
  - The gameplay integration and loop jobs pass turn-based in `scripts/ci-local.sh`, and the replay check fails when a deliberately nondeterministic change is introduced in a scratch run.
  - #345's repro no longer freezes under `--fixed-fps 30` or `60`, and #345 is closed or narrowed with that evidence.

### C1 — Docs: carry these decisions into ARCHITECTURE.md

- **Epic:** none
- **Wave:** 4
- **Sprint:** 4
- **Depends on:** A1, B4, B5
- **Context:** Add D-CLOCK, D-SPEED, D-PACE, D-COOLDOWN, D-WINDOW, D-WALL and D-GROUP to ARCHITECTURE.md under the concerns they belong to, apply the D-TURN, D-BACKLASH and D-ASCENT rewords, and note D-ORDER, D-SIM, D-LLM and D-MOVE as unchanged. Record in RFC 0005 that its D-TEMPO now derives `speed` on D-CLOCK. The operator approves and merges this pull request; no agent merges a change to ARCHITECTURE.md.
- **Scope:** D-CLOCK, D-SPEED, D-PACE, D-COOLDOWN, D-WINDOW, D-WALL, D-GROUP, D-TURN, D-BACKLASH, D-ASCENT
- **Acceptance:**
  - Each new `D-*` appears in ARCHITECTURE.md with a link to this RFC's resolved decisions, and each reword is marked as one.
  - D-ORDER, D-SIM, D-LLM and D-MOVE are cited as unchanged and their text is not edited.
  - No `confirmed by the operator` line is written by an agent.

## References

- `game/combat/turn_based_combat.gd` — D-TURN's layer: `_turn_queue`, `_rotate_queue_after_turn`, `_prepare_attacks`, `_resolve_pending_attacks`, `_consume_turn`; no speed anywhere.
- `game/actors/verb_controller.gd:614` — the cooldown deadline off `Time.get_ticks_msec()`; `:480` `cooldown_remaining_ms`, `:561` `_on_cooldown`, `:222-228` the enemy-internal bypass, `:368-371` woozy, `:468-476` and `:639` the block-to-parry window.
- `game/resources/verb_spec.gd` and `verb_params.tres` — `cooldown_ms` and `window_ms` per verb.
- `game/actors/actor.gd:355,360` — the observe/deceive attention deadline; `:378,398` — social breaks; both on the wall clock.
- `game/actors/guarded_body.gd:31-37,67-71` — dodge i-frames and stagger on the wall clock.
- `game/combat/backlash_remap.gd:46-51,124-140` — the one dual clock: `duration_turns` with a millisecond fallback.
- `game/floors/floor_state.gd:161-163` — `respawn_after_s` refill on the wall clock.
- `game/run/run_level_up.gd:326`, `game/scenes/game_over_flow.gd:209` — gameplay deadlines on the wall clock.
- `game/net/effect_interpreter.gd:51-52,158` — Effect fields and motif window trimming.
- `game/actors/enemy_square.gd:27-28,61-68` — the delta-accumulated telegraph machine.
- `game/net/game_bootstrap.gd:184` — `parse_launch_mode` and `--realtime`.
- `game/tools/bot/dodge_bot.gd:171` — cooldowns converted to physics frames.
- `scripts/gameplay-test.sh:34,38,90-115` — `--fixed-fps`, `--realtime`, and the replay determinism check.
- `scripts/loop-test.sh:68-70,78` — the stated real-milliseconds dependency and `--realtime`.
- `contract/schema/common.json:149-161` — `verb.<verb>.cooldown_ms` and `window_ms` as Effect targets.
- `oracle/isekai_oracle/domain/credit.py` — `VerbModifier` in milliseconds.
- `oracle/isekai_oracle/skills/clamps.py:37` — the invention clamp on cooldown deltas.
- `oracle/isekai_oracle/balance/fight.py:31,35,167-190` — the round-based balance model and its millisecond constants.
- `docs/rfcs/0005-the-gap-the-clock-and-the-descent.md` — D-TEMPO and its B2, which this clock is the substrate for.
- #238 — turn duration and cooldowns; #345 — the freeze this RFC removes, parked on it.

## Issues

Issues: Epics #411 (I), #412 (II), #413 (III), #414 (IV). Tickets S1 #415,
A1 #416, B1 #417, B2 #418, B3 #419, B4 #420, B5 #421, C1 #422. Pulled in:
#238, #345 (moved from v0.5.0), #342, #266, #232. Milestone:
https://github.com/mattwwarren/isekai/milestone/7
