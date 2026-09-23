# A broken player body acts out its break — 2026-09-23

RFC 0007 B5 (`#324`, PR `#344`): when a player's will is emptied by a social
verb, the authority drives the player's body through the break state the verb
chose — flee, follow, betray or yield — ignoring the player's own input until
the break ends; in turn-based mode the broken body is turn-gated and passes
its turn when it has nowhere to go. This capture connects the game to a
natural, non-scripted hostile encounter and shows the *flee* half live: a
sequence of distinct hostiles land `intimidate` on the player and the on-screen
will bar visibly drains, at exactly the rate the code predicts. Whether the
threshold is actually crossed — the moment the body stops taking bot/keyboard
input and starts moving on its own — could not be shown on video within this
task's constraints, for a tooling reason documented below rather than
papered over. A headless log shows the threshold crossed on runs that reach
it (two seeds, frame-bracketed), but that run isn't reliably reproducible
(see below). The behaviour after the break is confirmed by the 20-case unit
suite RFC 0007 B5 shipped with.

Decisions this is evidence for: D-SOCIAL (the reword), D-DOWNED ("downed is
its own state and not a D-SOCIAL break")
([ARCHITECTURE.md](../../ARCHITECTURE.md)). This report is evidence, not the
contract.

## Setup

Branch `playtest-b5-player-break`, created from `origin/main` at
`8f760c5d53f14eb84881087c70a56ec96365381c` ("fix(#324): RFC 0007 B5 — a
broken player body acts out its break (#344)") — main's tip at task start,
already after B5 merged. No later commit landed on `origin/main` during this
task.

**Ports.** `ss -tlnp`/`ss -ulnp` showed nothing on 7777/8000 at task start;
this capture still used the constrained alternates anyway (game listen port
`--port=7778`; no oracle was started — every run in this report is offline,
local floors only, so no oracle port was needed at all). Dev Postgres
(`isekai-oracle-postgres`) was left untouched and unused.

**No game/tools code was touched.** Every command below uses an existing
scripted-play surface (`play_main.tscn`, `play_driver.gd`'s existing flags,
`--bot=full-run`, `scripts/game-tests.sh`).

## Reaching a broken player body (no code change)

D-SOCIAL's break only ever reaches a player through a *landed* social verb
against them. Grepping non-test `game/` code for who casts one:

```
game/actors/enemy_square.gd:398  func _maybe_intimidate_on_first_aggro() -> void:
```

is the **only** AI-invoked social verb anywhere in shipped code — one
`intimidate` per `EnemySquare` instance, fired once, the first time an
opponent is inside intimidate's own range (`_has_intimidated` latches on any
landed `success`/`partial`, never resets). Nothing in non-test code ever has
an NPC or hostile cast `persuade`, `deceive` or `soothe`. Since `intimidate`
always resolves through `VerbController._break_will`'s `"intimidate"` branch
(`verb_controller.gd:799-800`, into `_break_into_flight` at `:809`), the **only** break state
reachable on a player through any existing, unmodified scripted-play surface
is `FLEE` (or `EXTRACT`, intimidate's other branch, gated on the target
already being hurt and holding a rumor — a fresh player holds no rumor, so
every natural break in this report is `FLEE`). Reaching `FOLLOW`/`YIELD`
(persuade) or `BETRAY` (deceive) on a player needs either a second player
casting the verb (a two-client capture, out of scope per this series'
existing precedent) or a direct `verb_controller.resolve()` call the way the
unit suite makes it — not a hook this task is authorized to add.

`--bot=full-run --realtime` (the `--realtime` flag matters: without it the
default `--turn-based` mode leaves the bot's continuous movement calls
inert — confirmed by a headless probe that sat motionless at spawn for the
full 18000-frame budget) walks the player through a normal floor, fighting
every hostile it meets. Each hostile's first-aggro intimidate lands on the
player as an ordinary, unscripted consequence of that walk — no `--death-
frame=`, no new flag. `EventSink.submit()` prints every accepted event with
its actor (`event: <actor> <verb> <outcome>`, `game/net/event_sink.gd:38`),
so `enemy:<room-id> intimidate success` lines are directly greppable, giving
a free, code-verifiable tally.

The will math is exact and reproducible from the source:
`_social_will_damage` (`verb_controller.gd:762-776`) with `intimidate.power =
20.0` (`verb_params.gd:20`), the player's default `disposition = 0.0`
(factor `1.0`) and `wis = 50.0` against `wis_divisor = 200.0`
(`defence = 1.0 - 50/200 = 0.75`) gives **15.0 will damage per landed
intimidate**, off a `will_max = 100.0` default. `enter_break_state()`
(`actor.gd:383-388`) resets `will = will_max` the instant a break starts, so
damage is cumulative across separate hostiles (nothing else restores it) —
the *n*-th distinct successful intimidate against an undamaged player breaks
the will on the 7th (`100 - 7*15 = -5`, clamped to 0).

## Observed headless (no `--fixed-fps`), not reliably reproducible

Review rerun this exact command twice on the same seed and commit and got
opposite outcomes: one matched the runs below (7 intimidates,
`"reason":"floors-cleared"`); the other froze at `target=room:4
waypoint=room:0` for about 2100 frames and timed out (`"reason":"timeout"`,
5 intimidates, floor 1 never cleared). `FullRunBot` ticks on the variable
`_process` tick, and its own comment near `FLOOR_CLEAR_GRACE_FRAMES` calls its
frame margins "a margin rather than a guarantee" under load. So treat the
runs below as observations of what happens when the run gets that far, not
as a deterministic reproduction.

```
godot --headless --path game res://tools/play/play_main.tscn \
  -- --bot=full-run --death-frame=999999 --seed=1 --skip-intro --realtime \
  --port=7778 --world=world-1
```

(`--death-frame=999999` is a deliberately-unreachable value: it exists only
to defeat `play_driver.gd`'s short default `_REPORT_FRAME=360` quit timer,
which otherwise cuts the run off long before the bot reaches floor 1's later
rooms; the frame is never actually hit.)

Two seeds (`--seed=1`, `--seed=2`), both offline (no `--oracle=`), both landed
**exactly 7 successful hostile intimidates** against the player before floor 1
cleared, in the same structural place: 1 on floor 0, then on floor 1 —
`room:1:0:0`, `room:1:0:1`, `room:2:1:1`, `room:2:1:0`, then, later in the
route, `room:4:2:0`/`room:4:2:1` — the 7th (second of that last pair) is the
one that crosses zero. `hp` stays `100.0` throughout in both logs (the player
is never hit physically; every unaffordable/failed swing is a `strike fail`,
not damage) — the will drain is the only thing being spent. Both floors
cleared normally afterward (`FULL_RUN_CLEAR floor=1 count=2`, then floor 2,
then `"reason":"floors-cleared"`), consistent with a 12-second `FLEE`
(`flee_duration_ms = 12000`, `social_params.gd:23`) ending and the bot
resuming its walk — exactly D-SOCIAL's "ignored until the break ends, then
honoured again," inferred from the run's own recovery, not observed frame by
frame (see next section for why not).

## The live capture — what it shows and where it stops

```
godot --rendering-method gl_compatibility --path game \
  res://tools/play/play_main.tscn \
  --write-movie <repo>/docs/playtests/captures/2026-09-23-player-break/f.png \
  --fixed-fps 30 --quit-after 2400 \
  -- --bot=full-run --death-frame=999999 --seed=1 --skip-intro --realtime \
  --port=7778 --world=world-1
```

(Absolute `--write-movie` path used throughout, per `#339`; verified 2401
frames on disk before trimming to the committed subset.)

2401 frames recorded. 5 are committed under
`docs/playtests/captures/2026-09-23-player-break/`.

**1. Multiple distinct hostiles land intimidate on the player; the will bar
visibly drains.** By frame 240 this run's own log shows 5 successful
`enemy:… intimidate success` lines (1 on floor 0, 4 on floor 1) — `100 -
5*15 = 25` will remaining, 25% of the bar.

- `f00000005.png` — before any intimidate: player square (light, right)
  carries a full red HP bar and a full blue will bar.
- `f00000060.png` — moments after the first (floor 0) intimidate: the blue
  bar is already visibly shorter than at frame 5.
- `f00000250.png` — after the 4 floor-1 hits stack on top of it (5 total):
  the blue bar reads roughly a quarter of its frame-5 width, while the red HP
  bar stays full-length — matching "will spent, HP untouched" exactly. (Pixel
  isolation of the exact percentage was attempted the way the embers-tell
  report isolated its exhaustion tint, but the player and the hostile it is
  fighting stand close enough that their two will-bar sprites overlap in this
  cluster, and a blind horizontal-run scan cannot cleanly separate the two —
  noted rather than reported as a false-precision number. The relevant
  quantitative claim — 15.0 will per hit, cumulative, no regen — comes from
  the source, cited above, not from pixel-counting a crowded HUD.)

**2. The capture could not reach the 7th hit, or the break itself, on
video.** `_play_current_floor()`'s route-then-arrive logic
(`game/tools/bot/full_run_bot.gd:300-335`) permanently stalls under
`--fixed-fps` — reproduced at **both** `--fixed-fps 30` and `--fixed-fps 60`,
headless, **two seeds**, no `--write-movie` needed to trigger it (so it is
not a movie-writer artifact). `--fixed-fps` triggers it every time, but review
also saw the same freeze once in a plain `--realtime` run with no `--fixed-fps`.
The likelier general cause is `FullRunBot`'s load-sensitive `_process`-tick
arrival logic, which `--fixed-fps` makes certain: the bot walks its
route, finds no hostile or event left in the target room, and — with
`_at_room(target_room)` apparently never satisfied at the fixed tick rate's
resting position — simply stops driving, forever. `f00000600.png` and
`f00002280.png`, 1680 frames (56 seconds of simulated time) apart, are
pixel-identical: same player position, same two nearby hostiles, same "TO
PREVIOUS FLOOR / STAIRS UP" overlay. Nothing in this task's write-movie
capture can travel far enough to reach the 6th and 7th intimidates (which
land around frame 1680-1800 in the unconstrained headless log) because the
bot stops moving around frame 360-370 every time `--fixed-fps` is present.
This is a genuine, reproducible capture-tooling gap, not evidence that the
break is unreachable. The headless log two sections up reaches it on runs
that don't stall, with no `--fixed-fps` involved. Filed as #345.

## What is not shown, and why

- **The break itself: input ignored, the body moving on its own, the break
  ending and input honoured again — on video.** Blocked by the
  `full_run_bot` + `--fixed-fps` stall above. Confirmed instead at the unit
  level, real-time and turn-based, remote and local:
  - `game/tests/test_player_break_state.gd:51`
    `test_player_broken_by_intimidate_flees_the_breaker` — a held `move_right`
    key does not stop the body walking *away* from its breaker.
  - `:68` `test_player_broken_by_intimidate_ignores_verb_input` — a held
    `strike` press never reaches the resolver while broken.
  - `:84` `test_player_broken_into_follow_walks_with_the_breaker`, `:110`
    `test_player_broken_into_betray_attacks_the_nearest_ally` — the two break
    states no shipped AI ever casts on a player (see above), exercised
    directly.
  - `:134` `test_a_players_break_ends_and_input_is_honoured_again` — the
    deadline passing hands input back.
  - `:156` `test_a_downed_player_never_runs_break_movement` — D-DOWNED's "not
    a D-SOCIAL break" holds even if both flags are set.
  - `:173` `test_remote_client_sees_the_same_broken_player_movement`, `:372`
    `test_a_remote_players_zero_direction_break_reaches_the_server_via_rpc` —
    a listen-server loopback, not just the authority's own process.
  - `:331`
    `test_a_yielded_player_in_turn_based_mode_passes_its_turns_until_the_break_ends`
    — the turn queue advances (`turns.turn_index` increments) instead of
    stalling while a broken player has nowhere to go, exactly the turn-based
    half this task asked for; `:271`
    `test_player_break_movement_advances_only_on_its_own_turn` covers a break
    that *does* have somewhere to go, one board step per turn.
  - `scripts/game-tests.sh -a tests/test_player_break_state.gd`: **20/20
    passing, 0 errors, 0 failures**, at this commit.
- **`YIELD` and `BETRAY` on a player, and `FOLLOW`, via any hostile action** —
  no code change is authorized to add the missing hook
  (`enemy_square.gd` has no `_maybe_persuade_…`/`_maybe_deceive_…`
  equivalent of `_maybe_intimidate_on_first_aggro`); see "Reaching a broken
  player body" above. This is the missing scripting hook the task asked to
  be named precisely if found: **there is none, for three of the four break
  states, on the player side, via any existing NPC/hostile behavior.**
- **Turn-based mode's own natural reach.** Getting a *natural* intimidate to
  land while `arena.turn_controller.enabled` (the default, no `--realtime`)
  needs the bot's own turn-based movement, and the earlier probe already
  showed that combination inert (motionless for the full 18000-frame budget,
  no `--fixed-fps` even involved) — a second, independent `full_run_bot`
  gap from the one above, not investigated further since `game/` is out of
  scope.
- No two-client or Android pass — single desktop listen-server capture only,
  same scope as every prior report in this series.
- No fresh full regression-suite run. Only `test_player_break_state.gd` was
  run (above), to confirm the specific behavior this report is about. This is
  a docs-only branch; no `game/`, `oracle/`, or `contract/` files were
  changed.

## Anything that looked like a bug

- **`full_run_bot`'s route-arrival logic permanently stalls under
  `--fixed-fps`, at any rate.** `_play_current_floor()`
  (`game/tools/bot/full_run_bot.gd:300-335`): once `_walk_route()` reports
  its route finished and no hostile/event remains in the target room, arrival
  is judged solely by `_at_room(target_room)` (line 334); if that predicate
  never comes true at the resting position a fixed tick rate lands the body
  at, nothing in the function drives another approach — it silently does
  nothing, every frame, forever. Reproduced headless (no video, ruling out
  the movie writer as the cause) at **both** `--fixed-fps 30` and
  `--fixed-fps 60`, **two seeds** (1, 2): position frozen (to 6 decimal
  places) across hundreds to low thousands of frames each time, always
  shortly after the bot's first real fight. Every prior report in this series
  that combined `--bot=full-run` with `--write-movie` kept the run short
  enough (a `--death-frame=` kill within the first few frames) to never
  reach this; this is the first task to ask `full_run_bot` to navigate
  multiple rooms under `--fixed-fps`, and it does not survive that. Worth a
  debt ticket: today, any future capture that needs `full_run_bot` to travel
  more than roughly one fight's distance under `--write-movie` will silently
  hang instead of finishing, and the movie writer still reports a normal-
  looking "Done recording movie" with a full frame count (this is not the
  zero-frames failure `#339` describes — frames are real and non-empty, they
  just all show the same frozen instant).
- **`--turn-based` (the default) leaves `--bot=full-run`'s movement
  completely inert**, independent of `--fixed-fps` — a headless,
  no-video probe sat at the spawn position for the full 18000-frame default
  budget with `target=room:1 waypoint=room:1` never advancing. Not
  investigated further (out of scope, `game/` untouched), but worth flagging
  alongside the `--fixed-fps` stall above since both mean `full_run_bot`'s
  useful capture window is narrower than any prior report in this series
  needed to discover.
- The now-familiar `contract: isekai/contract_root is unset` push_warning on
  every launch; pre-existing, unrelated, falls back correctly.
- `_break_will`'s `"intimidate"` branch (`verb_controller.gd:799-800`,
  into `_break_into_flight` at `:809`) is reachable by any body against any other body
  through `resolve()` — the unit suite calls it directly on an `EnemySquare`
  against a `PlayerActor` with no special-casing needed. The *only* thing
  standing between today's build and, say, `YIELD` landing on a player via
  ordinary play is that no AI policy ever calls `resolve("persuade", …)`.
  That is stated as balance/scope in the RFC ("whether today's enemies are
  strong enough… is balance, not contract") for *how much* will damage
  lands, not for *which verbs* AI ever attempts — worth clarifying which one
  future tuning is expected to touch, since right now it is not a dial, it is
  an absence.

## Regression evidence

`scripts/game-tests.sh -a tests/test_player_break_state.gd`: **20/20
passing, 0 errors, 0 failures**, at `8f760c5d53f14eb84881087c70a56ec96365381c`.
No other suite was re-run this session. This is a docs-only branch; no
`game/`, `oracle/`, or `contract/` files were changed.
