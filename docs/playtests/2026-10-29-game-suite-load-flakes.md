# Game suite flakes under load — 2026-10-29

Ticket `#921`: the game suite failed intermittently in three ways across `#900`,
`#917` (PR `#923`) and `#920` (PR `#925`). This report records the cause of each
that could be found, what was and was not reproduced, and what changed. It is
evidence, not the contract. It decides nothing and mints no `D-*` entry
(see "Proposed ARCHITECTURE.md entry").

## The three failures

- `test_local_record_runs` and `test_full_run_bot_ascend` failed on a first
  `scripts/ci-local.sh` run and passed alone (`#900`, `#917`).
- A different full-run-bot test was red on a later full run; the next run was
  green with 2857 cases (`#917`).
- `test_hit_feedback > test_a_landed_will_hit_shivers_in_place_and_spawns_a_blue_number`
  hung to gdUnit4's five-minute case timeout, 1 error and 0 failures
  (`#920`, `#925`), on a diff that touched none of it.

## Cause 1: the hang (reproduced, deterministic)

Two cases ended in `await component.offset_tween.finished`. A Godot
`Tween.finished` that has already fired never fires again, so a tween that
ended before the case reached the await leaves it waiting out the case timeout.
The knockback case had the same await, guarded only by an assertion that does
not stop the case when it fails.

Proof, a scratch case under `timeout 90`: intimidate, `component._process(0.0)`,
`tween.pause()`, `tween.custom_step(10.0)` so the tween ends, then
`await tween.finished`. Exit code 124, no output after the await. The ended
tween still reported `is_valid() == true` right after the step, so a validity
check alone does not make the await safe.

Fix: `_run_tween_out(tween) -> bool` in `test_hit_feedback.gd` pauses the tween
and steps it on its own clock (`custom_step(0.05)`, at most 200 steps, ten
seconds of tween time against a longest real tween of about 0.3 s) until it
reports no steps left. No wall-clock wait, no retry. It returns false at the
bound and the case says which tween never ended. Three cases pin it: an
already-ended tween, a mid-flight one, and one that never ends. Real-frame
tween progress stays covered by the suite's existing `custom_step` cases
(`test_the_knockback_lurch_waits_out_the_hit_stop_freeze` and the camera-shake
twin), so the helper loosens nothing.

What was not shown: why the tween was already over in the `#925` run. The
wall-clock `remaining` assertions (`is_between`) did not fail there, and they
were left alone. The engine banking a stalled frame and paying it out later
(`TestSupport.settle_engine_clock`, #257) is a candidate, not a finding.

## Cause 2: once-per-iteration sampling (mechanism shown by staging it)

`FullRunBot` is driven by `_physics_process` tick counting only, so the bot is
not load-sensitive. The tests that watch it are. Each loop awaits
`physics_frame` then `process_frame` and reads state once per iteration, which
assumes one physics tick per iteration. After a stalled frame the engine runs
up to `max_physics_steps_per_frame` (8, not overridden in `project.godot`)
ticks at once. `Arena.floor_index` is level state: the next load overwrites it,
so a floor entered and left inside one iteration is never seen.

How big the window is, from an unloaded run of the ascent: the bot crosses
floor 1 to floor 0 and back in about 10 physics ticks and stands on floor 0 for
about 4 of them. One burst of 5 ticks or more can hide the stay.

Staged: a 120 ms `OS.delay_msec` before each iteration (the idiom of
`test_dodge_trail.gd`). Gate 1c, 2000 stalled iterations: every iteration
advanced 6 to 8 physics ticks (7 in 1565, 8 in 433, 6 in 2; none under 3).
Gate 1d, a probe on `physics_frame` over the same 2000 iterations: the logged
`Engine.get_physics_frames()` values were strictly consecutive, once per tick
(0 non-consecutive pairs), so a per-tick probe sees every tick of a burst.

Old loops, stalled, 10 runs each, unloaded (C0):
- `test_local_record_runs` bot case: 10 of 10 red. Floors `[0, 1, 2]` against
  `[1, 0, 1]`, and four floor loads against the asserted three.
- `test_full_run_bot_ascend`: 10 of 10 red. Floors `[0, 1, 2]` against
  `[1, 0, 1]`.
- `test_full_run_bot_meditate` step-off case, stalled within 160 px of the
  checkpoint: 10 of 10 red, `_saw_clear_of_checkpoint` never set.
- `test_full_run_bot_bossless_descent` stairs-room case, stalled within 160 px
  of the stairs: 0 of 10 red. Dropped under the keep rule; see below.

Fix: floors are read off the loader's `floor_loaded` signal
(`FloorFixtures.record_floor_loads`), which is delivered synchronously inside
the load and cannot miss one; the meditate overlap is read by a probe on every
`physics_frame`. Assertions are unchanged and as strict as before (`[S, S-1, S]`
compared against every recorded load, not a prefix). Two deterministic cases in
`test_floor_fixture_instantiation.gd` prove the recorder hears a back-to-back
burst that one end-of-iteration read sees as a single floor, and ignores a
refused load.

## What was and was not reproduced

Natural failure was not reproduced in this session. Unmodified old loops, 1b
instrumentation (per-iteration physics-tick delta, loads per iteration, floor):
- C0 (no load), 6 runs of each of the two suites: 0 failures. The largest
  single-iteration delta was 3 ticks, seen once, on the first iteration of a
  bot case; 4 others were 2 ticks.
- C2 (8 niced busy loops and the test run both confined to cores 0 and 1), 6
  runs of each: 0 failures. No logged iteration advanced more than 1 tick.
- The first worker's report of 5 ticks in one iteration and 2 failures in 3
  unloaded runs was not seen here. The 1b stop rule is conditioned on a failing
  run, and there was none, so it never applied.

C2 is weak. Nice-19 loops barely slow a nice-0 godot on this 24-core machine,
and the ambient load that produced the original failures (up to three game
lanes, oracle pytest runs and other workers on the same box) was not recreated.
So this session shows that the hazard exists and what it does under a staged
burst. It does not show that load alone produces the original failures, and it
does not claim so.

## Keep rule outcome: bossless descent

The stairs trigger is polled each tick, and the bot stands within the 64 px
`ROOM_EPSILON_PX` of the stairs room centre for 8 physics ticks (probe over 3
unloaded runs, 8 each). A once-per-iteration sample taken at most 8 ticks apart
always lands inside an 8-tick window, so this loop cannot miss it at
`max_physics_steps_per_frame = 8`. Hazard not demonstrated (0 of 10 red on the
old loop); `test_full_run_bot_bossless_descent.gd` is unchanged and its stress
case was dropped. It is the narrowest margin of the group: a larger step cap
or a slower bot would open it.

## Examined, not changed

- `test_full_run_bot_false_bottom`: `seen` is fed by a signal, and serving the
  pending floor once per iteration acts on state that stays pending. Nothing
  skippable. Kept as an unchanged control in the matrix.
- `test_full_run_bot_account`: signal-fed, or loops that stop on end state.
- `test_full_run_bot_level_up`, `test_full_run_bot`: no loop, or pure route.
- `test_full_run_bot_turn_based_movement`: calls `_drive_to` in fixed loops and
  does not wait on physics ticks.
- `test_turn_order_multiplayer`: the HP assert follows `pump_until(turn_index ==
  3)`, and the tells land in the same synchronous call that increments the
  index (`turn_based_combat.gd` `_consume_turn`), so it is ordered, not timed.
- `NodeLoopback.pump_until` is bounded at 600 frames and silent at the bound.
  Whether 600 frames always outlast loopback RPC delivery under heavy load is
  unmeasured and unchanged. Unmeasured risk.

## Results after the fix

Per-suite case counts against the baseline full run (210 suites, 2849 cases):
`test_hit_feedback` 16 to 19, `test_local_record_runs` 14 to 15,
`test_full_run_bot_ascend` 1 to 2, `test_full_run_bot_meditate` 6 to 7,
`test_floor_fixture_instantiation` 2 to 4. Nothing else changed. Total 2857,
which is 9 added minus the dropped bossless case.

Acceptance matrix, every run green:
- The five full-run-bot suites (`local_record_runs`, `ascend`, `meditate`,
  `bossless_descent`, unchanged `false_bottom`): 6 of 6 in C0 and 6 of 6 in
  C2 each, 60 runs, 0 failures. The stress cases are included.
- `test_hit_feedback`: 6 of 6 in C2, 19 cases, no hang.
- One full forward run with 8 niced loops on all cores (C1): 2857 cases, 0
  failures, 265 s (the baseline is 155 s unloaded; other workers were also
  active, load average about 10).
- Full run forward and `--reverse`, unloaded: 2857 cases, 0 failures each.

Totals for the session: 24 mechanism runs (1b), 2000 stalled iterations (1c,
1d), 40 red-on-old runs (1f), 66 short acceptance runs, and 3 full runs (C1,
forward, reverse) plus the baseline full run. Scratch logs and the per-run TSV stay untracked in the git dir.

## Proposed ARCHITECTURE.md entry

None. The change is test-only; D-WALL is not engaged (the stall sits in
`game/tests/`, as in `test_dodge_trail.gd`).
