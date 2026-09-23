# Embers answer a call-out, and the exhaustion tell reads on the body — 2026-09-23

RFC 0006 B5 (`#261`, PR #293): a body's exhaustion reads as a tint and a
tremor before any checkpoint's mechanical effect fires on it. RFC 0006 B3
(`#259`, PR #304): a call-out with nobody living to answer it may be
answered by the dead, at the cost of one ember (D-EMBER), landing
deterministically rather than on a roll. This capture connects the game to a
real oracle and shows both in one continuous scripted run: a scripted kill
credits `ExhaustionComponent` the same way a landed strike does (`#300`,
PR #309) and the tell reads on the body immediately; the same downed episode
then calls out, an ember pays it, and the body stands back up.

Decisions this is evidence for: D-EXHAUST (B5's tell), D-EMBER, D-DOWNED
([ARCHITECTURE.md](../../ARCHITECTURE.md)). This report is evidence, not the
contract.

## Setup

Built from `origin/main` at `e9a950a` ("fix(#300): scripted play can drive
the downed panel; death tail covers a downed run (#309)"), on branch
`playtest/rfc0006-embers-tell`. This is main after B3 and B5 both merged,
immediately following the #300 fix this report's method depends on.

**Postgres.** The existing `isekai-oracle-postgres` container
(`postgres:15`, published on `localhost:5432`) was already running; no new
container was started. `cd oracle && uv run alembic heads` and
`uv run alembic current` both reported `d91c4a70e8b2 (head)` — already
current, no migration needed.

**Port collisions found and worked around, same shape as the previous
report.** Before starting anything, a live `godot` process (pid 3495514) was
already bound to UDP `7777` (`ss -ulnp`), and a live
`uv run uvicorn isekai_oracle.main:app --host 127.0.0.1 --port 8000` (pid
3490122) already held TCP `8000` — both from a concurrent interactive session
on this same machine. Neither was touched. This task's own game and oracle
processes used `--port=7778` and oracle port `8001` instead.

**Oracle.** Run from this worktree against the shared Postgres, through the
same `python -c` logging wrapper the previous report used (`main.py` sets no
`logging.basicConfig()`, so the plain `uvicorn` CLI drops the app's own
`link_panel_resolved_reported` / `link_downed_reported` lines silently):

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

## Reaching a scripted call-out with an ember to pay it (no code change)

`RunState.start_run()` (`game/run/run_state.gd:112-138`) sets
`embers = 1` on every fresh run, unconditionally — "a first ember and point
make the first death/event a choice instead of a soft-lock" — so an ordinary
launch with no special flag already has an ember available the first time
anything downed calls out. No seed or flag search was needed for this half of
the ask; the default run state already provides it.

`play_driver.gd`'s new `_DOWNED_OPTION_SCHEDULE` (`#300`) presses aggress,
escape, call out, then struggle at fixed offsets after `--death-frame=`, each
through the same panel key the player would press
(`DownedPanel._unhandled_input`). Reused as-is, with **no `--bot=full-run`**:
combining the bot with `--death-frame` was tried first and defeats the
schedule outright — `full_run_bot.gd`'s own per-frame
`request_downed_action(DownedResolver.STRUGGLE)` while `is_downed` wins the
race every time, so aggress/escape/call-out are never reached (confirmed
below, "What is not shown"). Dropping `--bot=` and driving the panel through
`play_driver.gd` alone was sufficient.

## The capture

```bash
DISPLAY=:0 godot --rendering-method gl_compatibility --path game \
  res://tools/play/play_main.tscn \
  --write-movie docs/playtests/captures/2026-09-23-embers-tell/f.png \
  --fixed-fps 30 --quit-after 180 \
  -- --death-frame=5 --seed=1 --skip-intro --realtime \
  --port=7778 --oracle=http://127.0.0.1:8001 --world=world-1
```

167 frames recorded (`f00000000.png` … `f00000166.png`, ending on the
driver's own `_report_frame()` = `5 + 72 + 90` = `167`, per its
`_DOWNED_OPTION_SCHEDULE_SPAN_FRAMES` and `_DEATH_TAIL_FRAMES`). 9 of the 167
are committed under
`docs/playtests/captures/2026-09-23-embers-tell/` — the frames that bracket
each state change below — kept at their original frame numbers so they stay
correlated to the log.

The local stdout log, in order:

```
downed: player:1 downed by play:driver
panel_resolved: player:1 aggress fail
panel_resolved: player:1 escape success
panel_resolved: player:1 call_out success
downed: npc:persona:0:16 downed by player:1
death: npc:persona:0:16 killed by player:1
downed: player:1 downed by enemy:room:4:3:0
PLAY_EVENTS total=9 verbs={ "intimidate/success": 2, "strike/success": 5, "dodge/success": 1, "observe/success": 1 }
```

## What was observed

**1. The exhaustion tell (tint) appears on the damaged body, B5.**
`_kill_player()`'s `take_damage(hp_max * 2.0, …)` now also calls
`exhaustion_component.credit_damage(amount, hp_max)` (`#300`). With
`gain_per_damage_pct = 0.2` and a 200%-of-`hp_max` hit, that credits
`0.2 * 200 = 40` exhaustion in one frame — past `woozy_at = 20` by a full
`onset_ramp = 20`, so the woozy checkpoint's onset is certain (`1.0`) and
`steeper_odds_at = 40` sits at exactly zero onset (`(40-40)/20 = 0`).
`tell_color()` therefore reads as pure `woozy_tint` (`0.78, 0.76, 0.86`) with
nothing blended past it.

Measured directly, not eyeballed: cropping the player square's fill pixel at
the same coordinates before and after the hit —

- `docs/playtests/captures/2026-09-23-embers-tell/f00000006.png` (before,
  frame 6): RGB `(211, 216, 224)`, the plain body colour, no panel.
- `docs/playtests/captures/2026-09-23-embers-tell/f00000010.png` (frame 10,
  right after the hit — the "100" damage number is still on screen): RGB
  `(199, 194, 219)`.

`(199, 194, 219)` is `woozy_tint * 255` rounded exactly
(`0.78*255=198.9`, `0.76*255=193.8`, `0.86*255=219.3`) — an exact match, not
an approximation, confirming the tell is reading at full onset the instant
the checkpoint is credited. The tint holds at the same RGB through every
later frame checked while exhaustion stays at 40 (frames 20, 45, 54, 55, 70,
115, 160 all measured the same).

**Tremor: present in the formula, not resolvable in these stills.**
`tell_severity()` at this exhaustion is `(1.0 + 0 + 0 + 0) / 4 = 0.25`, so
`tremor_offset()`'s amplitude is `0.25 * tremor_max_px(2.0) = 0.5` world
pixels at a 120ms period — computed from the source, not measured. A
horizontal-edge scan of the player square across 15 consecutive frames while
downed (`f00000015.png` … `f00000029.png`, same row) found its left and
right edges at the identical pixel (`552`/`599`) in every frame — no
frame-to-frame shift at this render scale and half-pixel amplitude. The
tremor call (`game/actors/actor.gd:540`) is real and wired to `Time.get_ticks_msec()`
every `_update_body_visual()`; it is just below what a static PNG at this
window size can show at this exhaustion level. Not claiming to have seen
motion that these frames do not show.

**2. A downed player calls out and an ember answers it: the body stands,
the log confirms the resolver's decision, B3.** With `embers == 1` from
`start_run()`, `TurnBasedCombat.request_downed_action`
(`game/combat/turn_based_combat.gd:438`) computes
`ember_paid := option == CALL_OUT and _arena.run_state.embers > 0` — true
here — and `DownedResolver.resolve()` (`game/combat/downed_resolver.gd:74`)
makes `landed := ember_paid` for `CALL_OUT`: no roll, a decision. The local
log's `panel_resolved: player:1 call_out success` is that decision landing.
`_apply_downed_outcome`'s `CALL_OUT` branch (`turn_based_combat.gd:543`) then
runs unconditionally on a landed call-out: `_arena.run_state.embers -= 1`
(1 → 0) before checking whether the body actually stands — this run's ceiling
(76, after aggress and escape had already spent it down from ~101) still
covered `call_out`'s `-5` with room to spare, so `ends_downed` was also true
and the body stood.

Bracketing frames:
- `docs/playtests/captures/2026-09-23-embers-tell/f00000054.png` — last frame
  before the call-out resolves: `DOWNED • ceiling 76 • every answer spends
  it`, all four options still enabled, body still down.
- `docs/playtests/captures/2026-09-23-embers-tell/f00000055.png` — one frame
  later: the downed panel is gone. The body stood up.
- `docs/playtests/captures/2026-09-23-embers-tell/f00000070.png` — the
  standing body, still carrying the woozy tint from item 1, back in ordinary
  combat against the room's hostiles.

**No on-screen counter shows the ember spend directly** — `run_state.embers`
is displayed only on the build/rebirth/event screens
(`game/ui/build_screen.gd:46`, `run_event_screen.gd:195`,
`rebirth_screen.gd:178`), none of which are open during a downed episode, and
no print statement logs the `ember_spent` signal
(`game/run/run_state.gd:22`, emitted but unsubscribed in `game/` code). The
`embers -= 1` line is what the code runs on every landed call-out
(`turn_based_combat.gd:543`) — cited above rather than screenshotted, because
there is nothing on screen to screenshot. The body standing up on a call-out
that the log reports as `success`, with no living ally in the fight to have
answered it (`call_out_awaiting_answer` has no other `PlayerActor` to find in
a solo run), is the observable half of "an ember answered": something paid
for this landing, and D-EMBER says an unaccompanied call-out has exactly one
payer.

## What is not shown

- **A call-out with zero embers, resolving as a refusal (B3's other half).**
  No existing flag, seed, or CLI argument sets `run_state.embers` below its
  `start_run()` default of `1` before a scripted downed episode. The only
  in-game ways to spend that first ember — a shop choice
  (`RunState.event_choices`'s `cost_embers: 1 if kind == "shop"`) or a
  landed call-out itself — both require the run to have already progressed
  past `start_run()`, and the only scripted surface that drives that kind of
  progression, `--bot=full-run`, was tried and conflicts with the very
  schedule that presses `call_out`: a headless timing run
  (`--bot=full-run --death-frame=800`, offline sandbox, not committed) logged
  four consecutive `panel_resolved: player:1 struggle …` lines and **no**
  `aggress`/`escape`/`call_out` line at all — the bot's own hard-coded
  struggle spam resolves (and often ends) the downed episode before
  `play_driver.gd`'s scheduled presses ever land. `play_driver.gd` also
  supports exactly one forced kill per process (`--death-frame=<N>`, a single
  int); there is no second-kill flag to force a body down twice in one run
  so a first call-out could spend the ember and a second could find it gone.
  This run's own natural second `downed: player:1 downed by enemy:room:4:3:0`
  near the end (log line above, `embers` already `0` by then from item 2)
  landed a few frames before the driver's own report/quit fired — the frames
  that exist for it
  (`docs/playtests/captures/2026-09-23-embers-tell/f00000160.png`) show the
  body marked downed (a yellow ring) but the panel itself never rendered
  before `_report()` called `get_tree().quit()`, so there is no frame of a
  refused call-out here either, scripted or accidental. Concluding, per the
  task's own instruction: no existing flag or seed reaches this state without
  a code change (an `--embers=` override, or a second `--death-frame`, would
  each do it). **The exact mechanic is regression-tested at the unit level**
  — `game/tests/test_downed_panel.gd:127`
  (`test_call_out_with_no_ember_resolves_as_a_refusal_not_a_hang`) sets
  `_arena.run_state.embers = 0` directly and asserts the resolver returns a
  `fail` outcome with `embers` still `0`, i.e. exactly "a refusal, not a
  hang" — just not as a scripted capture with frames.
- **B6 (turn order with more than one player) was not attempted.** It needs
  two clients (a listen-server host plus a `--connect=` peer) driven and
  timed against each other, which is not cheap to script correctly inside
  this task's window without risking a half-working capture; per the task's
  own instruction it is listed here as not shown rather than attempted
  cheaply and badly.
- No two-client or Android pass generally — single desktop listen-server
  capture only, same scope as every prior report in this series.
- No fresh regression-suite run in this session. Port `7777` was held by a
  concurrent sibling session for this capture's entire window (see Setup);
  running `scripts/game-tests.sh` now risked either a false failure (bind
  conflict) or interfering with someone else's live run, so it was skipped.
  This is a docs-only branch; `game/tests/test_downed_panel.gd` and
  `test_exhaustion_tell.gd` are unchanged by it.

## Anything that looked like a bug

- The now-familiar `contract: isekai/contract_root is unset` push_warning on
  every launch; pre-existing, unrelated, falls back correctly.
- Same oracle logging-configuration gap the previous report found:
  `isekai_oracle.main` sets no `logging.basicConfig()`, so a plain
  `uv run uvicorn isekai_oracle.main:app` drops every `isekai_oracle.*` INFO
  line, including `link_panel_resolved_reported`/`link_downed_reported`, with
  no handler at all. Not fixed here (`oracle/` untouched); worked around the
  same way, with the `python -c` wrapper.
- `--bot=full-run` combined with `--death-frame=<N>` silently drops
  `play_driver.gd`'s new aggress/escape/call-out schedule in favour of the
  bot's own hard-coded struggle-only downed handling, with no warning that
  the schedule never fired. Worth a debt ticket if `#300`'s schedule is meant
  to compose with `--bot=full-run` capture in the future — today the two are
  mutually exclusive for exercising aggress/escape/call-out, and this cost
  real time in this task to discover empirically rather than from a comment
  or a guard. Not fixed here (`game/` untouched from this branch).
- The natural second `downed` this run hit near its own report/quit boundary
  (see "What is not shown") suggests `_report_frame()`'s fixed tail, sized
  for the *scripted* death's own downed-option schedule, has no margin for a
  second, unscripted down landing late in the same window — here it just
  meant a bare yellow-ring frame instead of a rendered panel, harmless in
  this capture, but a coincidence rather than something the driver accounts
  for.

## Regression evidence

None re-run in this session (see "What is not shown"). This is a docs-only
branch (`docs/playtests/` only); no `game/`, `oracle/`, or `contract/` files
were changed.
