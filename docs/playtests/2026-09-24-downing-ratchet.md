# The downing ratchet — 2026-09-24

RFC 0007 B4 (`#323`, PR #356): a run counts how many times each body has been
downed, and struggle's success chance falls with each downing, to a floor.
This capture connects a scripted downed episode to the authority path
(`TurnBasedCombat.request_downed_action` -> `RunState.record_downing` ->
`DownedResolver.chance_for`) and shows the first half of that chain live: a
downing is counted and the count rides the `downed` frame. The other half —
struggle actually resolving at a lower chance on a second downing — could not
be reached on video with any existing scripted-play surface; it is evidenced
at the unit level instead (`game/tests/test_downed_ratchet.gd`, 12/12
passing at this commit).

Decisions this is evidence for: D-RATCHET as RFC 0007 states it
([RFC 0007](../rfcs/0007-the-price-of-standing.md); not yet restated in
ARCHITECTURE.md, which RFC 0007's own C1 ticket does). This report is
evidence, not the contract.

## Setup

Branch `docs/323-playtest`, created from `origin/main` at `c37f0d1`
("feat(#323): ratchet struggle chance by downing count (RFC 0007 B4) (#356)")
— `origin/main`'s tip at task start. No `game/`, `oracle/`, or `contract/`
files were touched; `git status` shows only the new report and its captures.

**Ports.** A live `godot` process was already bound to UDP 7777 (another
session's concurrent work; not touched or killed). This capture ran offline
(no oracle involved — the ratchet is pure local `RunState`/`DownedResolver`
logic, nothing an oracle observes), so only the game's own listen port
mattered; it used `--port=7778` per this task's constraints regardless. Dev
Postgres (`isekai-oracle-postgres`) was not needed and not touched.

## Reaching a scripted downing (no code change)

Reused the sacrifice report's method exactly: `--death-frame=5` downs the
player at spawn, and `play_driver.gd`'s existing `_DOWNED_OPTION_SCHEDULE`
presses aggress, escape, then call out at fixed offsets after the down. A
fresh run's `embers == 1` default makes the scheduled call-out land
deterministically (D-EMBER), so no seed search was needed to reach a downing
and a stand.

**This is also the ceiling of what a no-code-change capture can drive for the
ratchet specifically**, for two independent reasons:

1. **Struggle is never pressed while the panel is open, in this or any run
   using the existing schedule.** `_DOWNED_OPTION_SCHEDULE`
   (`game/tools/play/play_driver.gd:96-105`) presses struggle last, at offset
   70, deliberately after call out at offset 50 — but call out landing (with
   the default ember) sets `ends_downed` true
   (`game/combat/downed_resolver.gd:200-203`) and closes the panel around 5
   frames later. The struggle press at offset 70 lands on empty air. Since
   the ratchet only touches `chance_for(STRUGGLE, …)`
   (`game/combat/downed_resolver.gd:150-166`), no run driven by this schedule
   ever exercises the one option the ratchet changes, on a first downing or
   any other.
2. **A second downing cannot be reached at all.** `play_driver.gd` takes
   exactly one `--death-frame=<N>` value, and its own `_report_frame()`
   (`game/tools/play/play_driver.gd:150-156`) fixes the run's end at
   `death_frame + 72 (_DOWNED_OPTION_SCHEDULE_SPAN_FRAMES) + 90
   (_DEATH_TAIL_FRAMES, derived from GameOverFlow.DEATH_DELAY_MS)` — 167
   frames after the forced kill, always. There is no flag to force a second
   kill, and `--bot=full-run`'s own hard-coded struggle-only policy both
   fights the schedule's timing (documented in the embers-tell report) and,
   per this repo's own known limits, rarely reaches even a first downing
   before stalling. Neither surface gets a body downed twice inside a single
   scripted capture.

Both gaps are structural — not a seed or a flag away — and no `game/` file
was changed to add the missing hooks, per this task's constraints.

## The capture

```bash
godot --rendering-method gl_compatibility --path game \
  res://tools/play/play_main.tscn \
  --write-movie <this-worktree>/docs/playtests/captures/2026-09-24-downing-ratchet/f.png \
  --fixed-fps 30 --quit-after 200 \
  -- --death-frame=5 --seed=1 --skip-intro --realtime --port=7778 --world=world-1
```

167 frames recorded, matching `_report_frame()`'s own arithmetic exactly. 5
are committed under
`docs/playtests/captures/2026-09-24-downing-ratchet/`.

The local stdout log, in order:

```
downed: player:1 downed by play:driver
panel_resolved: player:1 aggress fail
panel_resolved: player:1 escape success
panel_resolved: player:1 call_out success
event: enemy:room:1:0:0 intimidate success
event: player:1 strike success
event: player:1 strike fail
event: enemy:room:1:0:0 strike success
event: player:1 dodge success
event: player:1 observe success
PLAY_EVENTS total=6 verbs={ "intimidate/success": 1, "strike/success": 2, "strike/fail": 1, "dodge/success": 1, "observe/success": 1 }
```

## What was observed

**1. This body's first downing is counted, and the count rides the `downed`
frame — confirmed from source, not from the wire.** `GameOverFlow.handle_downed`
calls `arena.run_state.record_downing(actor.actor_id)` and passes the
resulting ordinal straight into `_report_persona_downed`
(`game/scenes/game_over_flow.gd:57-61`), which sets `downing_ordinal` on the
payload (`game/scenes/game_over_flow.gd:311-322`). For this run's single
downing that ordinal is `1`. **Nothing in this run's own visible output
shows the number**: `EventSink.submit_downed`'s local print
(`game/net/event_sink.gd:66`) is `"downed: %s downed by %s"` — actor and
`downed_by` only, no `downing_ordinal` — the same class of omission the
sacrifice report found for `paid_with` on `panel_resolved`. The field is
confirmed present here by reading the code path it travels, not by a log
line or a frame; the unit suite's
`test_the_downed_frame_carries_the_downing_ordinal` is what actually asserts
the value on the wire payload (see below).

**2. The ordinary downed→spend→stand arc is unaffected in shape.** Frames
match the sacrifice report's timings under the same schedule, now one commit
later:
- `docs/playtests/captures/2026-09-24-downing-ratchet/f00000009.png` —
  "DOWNED • ceiling 100 • paying with Ceiling", all four options enabled,
  before any spend.
- `f00000016.png` — one frame after aggress resolves (fail): "ceiling 85"
  (100 − 15).
- `f00000036.png` — one frame after escape resolves (success, does not end
  downed): "ceiling 75" (85 − 10).
- `f00000055.png` — the panel is gone; call out landed (ember paid) and
  `ends_downed` was true, so the body stood.
- `f00000166.png` (the run's last frame) — the body (still carrying the
  exhaustion tint from the scripted kill) is back in ordinary combat,
  targeting a hostile. No second downing occurred in the frames remaining
  after it stood.

**3. Struggle's chance itself is never shown on screen for any downing, by
design.** The downed panel's buttons show only the option name, key and cost
(`"%s [%d] %s"`, `game/ui/downed_panel.gd:109`) — no percentage. Even if this
run had reached a struggle press, the ratchet's actual effect (a
probability) has no on-screen representation to capture; only the ceiling
delta a *landed* option leaves behind is visible, and that delta does not
depend on the chance that produced it.

## What is not shown, and why

**A second downing, and struggle resolving at a lower chance than its
first — the acceptance criteria this ticket is actually about.** Blocked by
the two structural gaps in "Reaching a scripted downing" above: no existing
`play_driver.gd`/`full_run_bot.gd` surface presses struggle while the panel
is still open, and none can force a body down twice inside one scripted run.
Reaching either would need a `game/` change (a driver flag to force a second
kill, or a schedule that does not let call-out win the race first) that this
task is not authorized to make. Evidenced instead at the unit level, same
commit, `game/tests/test_downed_ratchet.gd`:

- `test_struggle_chance_is_unchanged_before_the_engage_point` — the first
  downing (ordinal 1) struggles at the unmodified `struggle_chance`.
- `test_struggle_chance_falls_at_and_past_the_engage_point` — ordinals 2 and
  3 each fall by one more `ratchet_step`, and 3 is strictly lower than 2.
- `test_struggle_chance_never_falls_below_the_floor` — ordinal 50 clamps to
  `ratchet_floor`.
- `test_with_the_engage_parameter_set_past_the_current_downing_chance_is_unchanged`
  and `test_ratchet_engage_past_current_downing_leaves_struggle_unaffected_end_to_end`
  — acceptance criterion 3, at the pure-function level and end to end through
  the authority path.
- `test_only_struggle_is_ratcheted` — aggress and escape keep their own
  fixed chances regardless of downing ordinal.
- `test_record_downing_counts_from_one_and_increments_per_call`,
  `test_downing_counts_are_independent_per_actor` — the counter itself.
- `test_meditation_does_not_clear_the_downing_count` — acceptance criterion
  2's first half, through `Meditation.try_meditate`.
- `test_starting_a_new_run_clears_the_downing_count` — acceptance criterion
  2's second half, through `RunState.start_run`.
- `test_the_downed_frame_carries_the_downing_ordinal` — acceptance criterion
  4: two downings in sequence produce `downed` frames with `downing_ordinal`
  1 then 2, each validated against the `downed` and `link_message` schemas.
- `test_a_bodys_second_downing_struggles_out_at_a_lower_chance_than_its_first`
  — acceptance criterion 1, end to end: with a fixed ratchet
  (`struggle_chance=1.0`, `ratchet_step=1.0`, `ratchet_floor=0.0`,
  `ratchet_engage_at=2`), the first downing's struggle always lands and the
  second's — at the floor, exactly `0.0` — never does, resolved through
  `TurnBasedCombat.request_downed_action` itself, not the bare resolver
  function.
- `scripts/game-tests.sh -a tests/test_downed_ratchet.gd`: **12/12 passing,
  0 errors, 0 failures, 0 flaky, exit code 0**, at this commit.

**No two-client or Android pass, no fresh full regression suite** — same
scope as every prior report in this series; only the suite above was run, to
confirm the specific behavior this report is about.

## Anything that looked wrong

- **Neither of this report series' two usual logs names the downing
  ordinal, even though naming it is the entire point of this ticket** — the
  same shape of gap the sacrifice report found for `paid_with`. The local
  print (`game/net/event_sink.gd:66`) carries `actor` and `downed_by` only.
  `oracle/isekai_oracle/api/link.py`'s `link_downed_reported` log line was
  not re-checked against `downing_ordinal` specifically in this session (no
  oracle was run for this capture — the ratchet has no oracle-side behavior
  to exercise), but given the identical pattern already found twice for
  `panel_resolved`'s `paid_with`/`cost`, it is worth checking as part of
  whatever debt ticket already covers that omission, rather than assuming it
  is fine by default.
- The now-familiar `contract: isekai/contract_root is unset` push_warning on
  every launch; pre-existing, unrelated, falls back correctly.
- `play_driver.gd`'s `_DOWNED_OPTION_SCHEDULE` scheduling struggle after
  call-out (see "Reaching a scripted downing") means no scripted capture
  using this schedule has ever exercised struggle's resolution, ratchet or
  not, across this whole report series. Worth a debt ticket if a future
  ticket needs struggle's own landing on video — today it needs a
  `game/tools/play/play_driver.gd` change (a schedule that doesn't let
  call-out win first, or a flag to omit call-out) that this task is not
  authorized to make.

## Regression evidence

`scripts/game-tests.sh -a tests/test_downed_ratchet.gd`: 12/12 test cases, 0
errors, 0 failures, 0 flaky, 0 skipped, exit code 0, at `c37f0d1`. No other
suite was re-run this session — this is a docs-only branch; no `game/`,
`oracle/`, or `contract/` files were changed.
