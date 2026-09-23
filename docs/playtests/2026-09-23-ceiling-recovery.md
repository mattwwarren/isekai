# The ceiling spent on the panel, and what restores it — 2026-09-23

RFC 0007 B1 (`#320`, PR #334): meditation restores the ceiling a downed body
spent on the panel, while a scar's cut survives it. This capture connects the
game to a real oracle and shows the *spend* half live: a player is downed, the
panel takes aggress, escape, and a landed call out off `hp_max` in sequence,
and the on-screen "ceiling N" reading confirms each cost. The *restore* half
— meditation, death/respawn, and rebirth all draining
`Actor._downed_ceiling_spent` back into `hp_max` — is proven at the unit level
(`game/tests/test_meditation.gd`, 24/24 passing at this commit) but could not
be reached as a scripted, on-screen capture: no existing scripted-play surface
can walk a body back onto a floor's checkpoint trigger, and the one surface
that can force a death (`--death-frame=`) cuts its own recording window
before a death's slower, RFC 0007-era resolution finishes. Both gaps are
reported below rather than patched by editing `game/` or `tools/`.

Decisions this is evidence for: D-DOWNED, D-MEDITATE, D-DEATH
([ARCHITECTURE.md](../../ARCHITECTURE.md)). This report is evidence, not the
contract.

## Setup

Built from `origin/main` at `02a49b5` ("feat(#318): apply skill sacrifice on
panel_resolved (#336)"), on branch `playtest/b1-ceiling-recovery`. This is
main after B1 #320 (PR #334) landed, immediately before B2 #321 (which lets a
panel spend pull from a skill or a scar instead of only the ceiling) — so
every option on the panel in this build still spends `hp_max` alone, exactly
what B1's own restore targets.

**Postgres.** The existing `isekai-oracle-postgres` container (`postgres:15`,
published on `localhost:5432`) was already running; no new container was
started. `cd oracle && uv run alembic heads` reported `d91c4a70e8b2 (head)` —
already current, no migration needed.

**Ports.** No conflicting process was found on 7777 or 8000 at the start of
this task (`ss -tlnp` showed neither bound), unlike the two prior reports in
this series, which both found a concurrent sibling session holding them. This
task still used the alternate ports the constraints specify regardless —
oracle on `127.0.0.1:8001`, game listen port `--port=7778` — rather than
assume no other session would start one mid-task.

**Oracle.** Run from this worktree against the shared Postgres, through the
same `python -c` logging wrapper the two prior reports used (`main.py` sets
no `logging.basicConfig()`, so the plain `uvicorn` CLI drops the app's own
structured log lines silently):

```bash
cd oracle
DATABASE_URL="postgresql+asyncpg://app:app@127.0.0.1:5432/app" \
  uv run python -c "
import logging
logging.basicConfig(level=logging.INFO, format='%(levelname)s %(name)s: %(message)s')
import uvicorn
uvicorn.run('isekai_oracle.main:app', host='127.0.0.1', port=8001)
"
```

`ORACLE_TOKEN` is unset (the oracle's own disabled-check default), same as
before.

## Reaching a scripted spend (no code change)

Reused the embers-tell report's method exactly: no `--bot=`, `--death-frame=5`
to down the player at spawn, and `play_driver.gd`'s existing
`_DOWNED_OPTION_SCHEDULE` presses aggress, escape, then call out at fixed
offsets after the down — the same panel key a player would press. A fresh
run's `embers == 1` default (`RunState.start_run`) makes the scheduled call
out land deterministically (D-EMBER: no roll, a decision), so this sequence
needs no seed search: aggress and escape always spend regardless of their own
roll, and call out always ends the downed state here. No new scripted-play
option was needed — this ticket changes no input surface.

## The capture

```bash
godot --rendering-method gl_compatibility --path game \
  res://tools/play/play_main.tscn \
  --write-movie <absolute-path>/docs/playtests/captures/2026-09-23-ceiling-recovery/f.png \
  --fixed-fps 30 --quit-after 180 \
  -- --death-frame=5 --seed=1 --skip-intro --realtime \
  --port=7778 --oracle=http://127.0.0.1:8001 --world=world-1
```

167 frames recorded, ending on `play_driver.gd`'s own `_report_frame()`
(`5 + 72 + _DEATH_TAIL_FRAMES`, the same formula the embers-tell report
derives). 6 of the 167 are committed under
`docs/playtests/captures/2026-09-23-ceiling-recovery/`, kept at their
original frame numbers, bracketing each spend.

The local stdout log, in order:

```
downed: player:1 downed by play:driver
panel_resolved: player:1 aggress fail
panel_resolved: player:1 escape success
panel_resolved: player:1 call_out success
```

## What was observed

**The panel's own "ceiling N" reading confirms each spend, frame by frame.**
This build's starting ceiling (base `hp_max` plus a vitals bonus) is 149, not
the ~101 the two prior reports in this series saw — a base-stat change
somewhere between `a514659`/`e9a950a` and `02a49b5`, unrelated to this ticket
and not investigated further.

- `docs/playtests/captures/2026-09-23-ceiling-recovery/f00000009.png` — before
  any spend: "DOWNED • ceiling 149 • every answer spends it".
- `f00000016.png` — one frame after aggress resolves: "ceiling 134"
  (149 − 15, `aggress_cost`). Aggress's own roll failed
  (`panel_resolved: player:1 aggress fail`) but the cost applied anyway — the
  same "spend on every attempt, land or not" behavior the downed-panel report
  established.
- `f00000034.png` — before escape resolves: still "ceiling 134".
- `f00000036.png` — one frame after: "ceiling 124" (134 − 10, `escape_cost`).
  Escape landed (`panel_resolved: player:1 escape success`) but landing an
  escape does not end the downed state (`DownedResolver.resolve`'s
  `ends_downed` is true only for a landed struggle or call out) — the panel is
  still open and unchanged in shape.
- `f00000054.png` — before call out resolves: still "ceiling 124", all four
  options visible.
- `f00000055.png` — one frame later: the panel is gone. Call out landed
  (ember paid, not rolled) and `ends_downed` was true, so the body stood.
  The panel closes the same frame it resolves, so no frame shows a bare
  "ceiling 119" reading; the number follows from `DownedResolver.cost_for`
  (124 − 5, `call_out_cost`) and is not asserted from a screenshot.

**Total spent this episode: 30** (149 → 119), all off `hp_max`, none of it a
scar. The body that stood up at frame 55 carries a permanently reduced
ceiling that only the next meditation restores (D-MEDITATE) — the half this
capture could not reach; see below.

## What is not shown, and why

**A live, on-screen meditation restoring the spend.** `Meditation.try_meditate`
only ever runs from `Checkpoint.touch()` (`game/floors/checkpoint.gd:37`), a
physical `Area2D.body_entered` edge on the one checkpoint tile a floor
document names (`Arena._place_triggers`, `checkpoint_room := doc["checkpoint"]`).
No existing scripted-play surface can put a player's body back on that tile
after a panel spend:

- `play_driver.gd` has no waypoint or "move to room" capability at all — its
  only movement is the fixed, frame-indexed `_SCHEDULE` dict, baked into the
  file and blind to floor geometry. There is no CLI flag that parameterizes
  it.
- `--bot=full-run` does have floor-aware navigation, but `_play_frame()`
  checks `_arena.is_floor_cleared()` *before* `_play_current_floor()`
  (`full_run_bot.gd:180-186`): the instant the floor's last hostile falls, the
  bot abandons its walk through `_target_rooms` (which include every ordinary
  room, checkpoint included) and heads straight for the stairs. Read against
  all three bundled offline floors (`game/floors/local/floor_{0,1,2}.json`),
  this always skips the checkpoint: on floor 0 and floor 2 the checkpoint room
  is the very next target after the floor's only hostile room, so the clear
  flag flips before the bot ever reaches it; on floor 1 the checkpoint sits
  *before* the last hostile room in visit order, so it is touched once, too
  early to meditate (the floor is not yet clear), and the bot's route from
  the last hostile room to the stairs (a direct graph edge in every case
  checked) never revisits it. A meditation needs a *second*, later touch, and
  nothing in the bot's own policy ever produces one.
- Being on floor 0's own hub tile does not help either: `is_neutral_ground`
  allows a meditation there even before the floor clears
  (`FloorTransitions.is_in_the_hub`), but the *checkpoint* trigger itself
  still lives at whatever room the floor document names — room `room:2` on
  floor 0, not the entry room — so hub standing and the physical touch can
  never coincide.

This is a genuine gap, not a balance question: reaching this scenario would
need either a CLI-parameterized walk-to-room hook on `play_driver.gd` or a
full-run bot policy that revisits an unvisited target room after the floor
clears, and this task is not authorized to add either.

**A live, on-screen death restoring the spend.** This one *should* be
reachable through the already-established `--bot=full-run --death-frame=`
combination (the first prior report's method), since `full_run_bot.gd`'s
downed policy is hard-coded to `STRUGGLE`, and enough consecutive failures
exhausts the ceiling into a real, unpayable death
(`_check_downed_afford_or_die`). Two problems surfaced trying it here, against
the current build:

1. **The combination is no longer fully deterministic.** `play_driver.gd`'s
   own `_DOWNED_OPTION_SCHEDULE` fires on every `--death-frame=` run
   regardless of `--bot=`, racing the bot's own per-frame
   `request_downed_action(STRUGGLE)` call for the same attempt. The embers-tell
   report described the bot as winning that race "every time"; it does not,
   here. Two headless runs of the identical command (`--bot=full-run
   --death-frame=5 --seed=230`, oracle-connected) produced two different
   final `hp_max` values at death — `2.9364522229813` and `3.26820159517791`
   — because the scheduled aggress press occasionally lands between the bot's
   own struggle attempts. Neither run is wrong; the sequence is just not
   pinned to the seed alone the way the first report's method assumed.
2. **The capture's own tail is too short for RFC 0007's slower death.**
   `play_driver.gd`'s `_report_frame()` still sizes its post-death recording
   window (`_DEATH_TAIL_FRAMES`, from `GameOverFlow.DEATH_DELAY_MS`) for the
   single-hop death this repo had before this RFC: hold 1.5s, then warp home.
   The first prior report already flagged this margin as stale once a downed
   episode's own resolution (`_DOWNED_OPTION_SCHEDULE_SPAN_FRAMES`) sits ahead
   of it. Here, with the oracle configured, a truly unpayable ceiling still
   routes through the *older*, pre-RFC-0007 decay-debt fork
   (`Arena._on_debt_received`, `game/scenes/game_over_flow.gd:126` `end_game`)
   before RFC 0007's own paths ever run, because a scripted body at frame 5
   holds no skills yet to decay against — "nothing left to sacrifice" fires
   from the *old* system, not from B1's ceiling math. Offline (no `--oracle=`,
   `decay_client` unconfigured), the run instead should fall through to
   `GameOverFlow._open_rebirth_choices()` and, since `run_state.is_active()`
   is true from `start_run()` regardless of `--skip-intro`, open the rebirth
   screen `FullRunBot._choose_rebirth()` already knows how to answer
   (`full_run_bot.gd:508-519`) — which itself calls
   `Actor._restore_downed_ceiling()` before rebirth, exactly the code path
   `test_death_and_rebirth_with_a_scar_restores_ceiling_before_the_scar_clamp_runs`
   pins. In four attempts (headless and with a real `gl_compatibility`
   renderer, `--fixed-fps 30` both with and without `--write-movie`), that
   resolution never became visible before `play_driver.gd`'s own timer ended
   the process at frame 167 — the run was still `is_downed`/`is_dead` with no
   panel and no rebirth screen at the last progress line
   (`FULL_RUN_PROGRESS`) before the forced quit. Whether the rebirth screen
   is genuinely slow to open here, or opens and is never detected as
   `is_open()` under these render conditions, was not root-caused; either way,
   the existing tail is not long enough to show it landing.

Both restore sites are instead evidenced at the unit level, the same
compensating move the embers-tell report made for an uncapturable scenario:

- `game/tests/test_meditation.gd:319` `test_meditation_restores_ceiling_spent_on_the_downed_panel`
- `game/tests/test_meditation.gd:334` `test_meditation_does_not_restore_a_scars_cut_to_the_ceiling`
- `game/tests/test_meditation.gd:353` `test_ceiling_spent_on_the_panel_survives_a_floor_transition_until_meditation`
- `game/tests/test_meditation.gd:369` `test_death_and_respawn_restores_ceiling_spent_on_the_downed_panel`
- `game/tests/test_meditation.gd:387` `test_death_and_rebirth_with_a_scar_restores_ceiling_before_the_scar_clamp_runs`

`scripts/game-tests.sh -a tests/test_meditation.gd`: 24/24 passing, 0 errors,
0 failures, at this commit.

**No two-client or Android pass** — single desktop listen-server capture
only, same scope as every prior report in this series.

**No fresh full regression-suite run.** Only `test_meditation.gd` was run
(above), to confirm the specific behavior this report is about. The full
suite (`scripts/game-tests.sh` with no `-a`) was not run this session; this is
a docs-only branch and neither `game/`, `oracle/`, nor `contract/` files were
changed.

## Anything that looked like a bug

- **A relative `--write-movie` path resolves against `--path`'s directory,
  not the shell's working directory, and fails silently.** The first attempt
  at this capture used the same relative-path style the two prior reports'
  commands show
  (`--write-movie docs/playtests/captures/.../f.png` from the repo root, with
  `--path game`). Godot resolved it to
  `<repo>/game/docs/playtests/captures/.../f.png` — a directory that does not
  exist — logged `ERROR: Condition "d.is_null()" is true` once and an
  `ERROR: Condition "f_wav.is_null()"` on every subsequent frame, then still
  printed a normal-looking "Done recording movie... 167 frames" summary and
  exited 0. Zero files were written anywhere. The fix used for this report's
  real capture was an absolute `--write-movie` path. Worth a debt ticket:
  today, a scripted capture that hits this silently reports success with no
  evidence at all, which is a worse failure mode than an outright crash.
- The now-familiar `contract: isekai/contract_root is unset` push_warning on
  every launch; pre-existing, unrelated, falls back correctly.
- The oracle's own structured `link_*_reported` log lines still need the
  `python -c logging.basicConfig()` wrapper to be visible at all under a
  plain `uv run uvicorn` launch — the same gap the first two reports in this
  series found and left as debt (`oracle/` untouched here too).
- `--bot=full-run` combined with `--death-frame=` is not fully deterministic
  per seed at this commit, contradicting the embers-tell report's "the bot's
  own per-frame... call wins the race every time" — see "What is not shown"
  above for the two differing `hp_max` values from one identical command.
  Worth a debt ticket if this combination is meant to keep being used for
  scripted capture.
- `play_driver.gd`'s `_report_frame()` tail (`_DEATH_TAIL_FRAMES`) does not
  budget for RFC 0007's slower death — a downed-panel exhaustion followed by
  a rebirth-choice screen, rather than the old single-hop warp home. The
  first prior report predicted exactly this drift ("could under-run its own
  margin for a slower ceiling-drain in a future scripted capture"); this
  report is that future capture, and the prediction held. Not fixed here
  (`game/` untouched from this branch).

## Regression evidence

`scripts/game-tests.sh -a tests/test_meditation.gd`: 24/24 passing (see
above). No other suite was re-run this session. This is a docs-only branch;
no `game/`, `oracle/`, or `contract/` files were changed.
