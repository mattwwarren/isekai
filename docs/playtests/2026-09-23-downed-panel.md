# The downed panel over a live oracle — 2026-09-23

RFC 0006 B2 (`#258`, PR #295): a downed body's four answers — struggle,
aggress, escape, call out — each labelled with what they take off the
`hp_max` ceiling. This capture connects the game to a real oracle and
exercises the whole downed arc in one scripted run: HP zero downs the player
rather than killing them (B1, `#257`), the panel offers all four options with
live, updating costs, an option resolves and spends the ceiling, and the
ceiling eventually runs out — the fall-through to real death (D-DEATH). Also
checked: whether the panel's own `panel_resolved` link frames reach the
oracle, and whether a player's `downed` frame does (it does not — `#294`,
tracked separately, and reproduced below).

Decisions this is evidence for: D-DOWNED, D-DEATH, D-INPUT
([ARCHITECTURE.md](../../ARCHITECTURE.md)). This report is evidence, not the
contract.

## Setup

Built from `origin/main` at `a514659` ("feat(#258): downed panel resolves
options through one resolver (RFC 0006 B2) (#295)"), on branch
`playtest/rfc0006-downed`. This commit is main after S1/S2/A1/A2/A2b/A3/B4/B1/B5/B2
all merged.

**Desktop binary.** The prior `~/isekai-build/isekai.x86_64` was from
`e9c6346` (2026-09-21, pre-sprint) and was moved aside to
`~/isekai-build/isekai-e9c6346.x86_64`. A fresh Linux/x86_64 release export was
built from `a514659` with the repo's own exporter:

```bash
GODOT=/home/matthew/.local/bin/godot scripts/export-godot.sh "Linux" \
  ~/isekai-build/isekai.x86_64
```

76MB, executable, verified booting (see below). The scripted-play capture
itself was run against the source tree (`godot --path game …`), the same
binary the exporter reads from; the exported binary was not separately used
for the capture, only built and smoke-checked as this task's deliverable.

**Postgres.** The existing `isekai-oracle-postgres` container
(`postgres:15`, published on `localhost:5432`) was already running; no new
container was started. `cd oracle && uv run alembic heads` and
`uv run alembic current` both reported `d91c4a70e8b2 (head)` — already
current, no migration needed.

**Port collision found and worked around.** Before starting anything, a
live `godot` process (pid 2982957, later replaced by a fresh one at pid
3495514) was already listening on UDP 7777, and a live
`uv run uvicorn isekai_oracle.main:app --host 127.0.0.1 --port 8000` (pid
2981721, later 3490122) already held TCP 8000 — both launched from the main
checkout (`/home/matthew/workspace/companies/isekai`, not this worktree) at
21:52, i.e. a concurrent session already mid-playtest on this same machine
against the same Postgres. A gdUnit4 test runner (`--ignoreHeadlessMode`) was
also observed running concurrently from another sibling later. None of these
were touched or killed. Per this repo's CLAUDE.md, port 7777 must be free
before a listen run — it was not, because of this pre-existing external
process, not because of anything this task did. Rather than kill someone
else's session, every game/oracle process this task started used alternate
ports instead: the oracle on `127.0.0.1:8001`, the game's own listen port on
`--port=7778`/`--port=7779` (both freed after use). This is a deviation from
the letter of the port-7777 rule, made because the rule's actual intent —
don't collide with another run — pointed the other way given who got there
first.

**Oracle.** Run from this worktree against the shared Postgres:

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

Started via a one-line `python -c` wrapper instead of the plain `uvicorn`
CLI so the app's own `logging.getLogger(__name__).info(...)` calls (the
`link_panel_resolved_reported` / `link_downed_reported` lines `oracle/isekai_oracle/api/link.py`
emits) actually reach a handler — with no `logging.basicConfig()` anywhere in
`isekai_oracle/main.py`, the plain `uv run uvicorn …` CLI leaves those on the
root logger with no handler at all, so they are silently dropped even though
`isekai_oracle` correctly logs them. This is a logging-configuration gap, not
a functional bug (worth a debt ticket, not fixed here — no `oracle/` files
were touched). `ORACLE_TOKEN` is unset (the oracle's own disabled-check
default).

## Reaching a scripted downed state (no code change)

The scripted-play driver (`game/tools/play/play_driver.gd`, used by
`res://tools/play/play_main.tscn`) already supports `--death-frame=<N>`,
which calls `player.take_damage(player.hp_max * 2.0, "play:driver")` — the
same real `take_damage` chain a killing blow takes. Before this sprint that
produced a death; after B1 (`Actor._on_downed`/`GameOverFlow.handle_downed`)
the *same, unmodified* flag now downs the player instead, so it was reused
as-is: **no new scripted-play option was needed to reach downed.**

Resolving the panel is a different story. `play_driver.gd`'s
`dispatch_action()` only forwards a raw key event when a `BattleActionMenu`
is open (`_battle_action_menu()` looks for that class by name); `DownedPanel`
is a separate `Control` with its own `_unhandled_input()` listening for raw
`KEY_1..KEY_4`, and nothing in the driver's schedule can reach it without
adding a new raw-key path — that would be a `game/` code change, which this
task is explicitly not authorized to make. Rather than write one, this
capture used the *other* existing scripted-play surface instead:
`game/tools/bot/full_run_bot.gd:153-156` already calls
`actor.request_downed_action(DownedResolver.STRUGGLE)` unconditionally
whenever `actor.is_downed` — the same resolver path the panel's own buttons
and the touch buttons call. `--bot=full-run` is parsed by
`game_bootstrap.gd` independently of which scene loads it, so it attaches to
the same `PlayerActor` `--death-frame=` drives. Combining the two existing
flags — no new code — reaches down, resolves, and (deterministically, by
RNG seed) exhausts the ceiling, all in one continuous scripted run.

## The capture

```bash
godot --rendering-method gl_compatibility --path game \
  res://tools/play/play_main.tscn \
  --write-movie docs/playtests/captures/2026-09-23-downed-panel/f.png \
  --fixed-fps 30 --quit-after 150 \
  -- --bot=full-run --death-frame=5 --seed=136 --skip-intro --realtime \
  --port=7779 --oracle=http://127.0.0.1:8001 --world=world-1
```

`--seed=136` was picked deliberately: `DownedResolver`'s odds are seeded from
`run_seed` (`_downed_rng`, `game/combat/turn_based_combat.gd:340-342`), so the
sequence of struggle successes/fails is fully deterministic per seed. A
20-seed headless scan (no video, `--death-frame=5 --bot=full-run`, offline
sandbox) found seed 136 produces ten consecutive struggle *failures* with no
success — exhausting the 100 HP ceiling (`struggle_cost` 10.0 each) down past
what any option can afford, and demonstrating the fall-through to death in
the same run as the down and the resolve. The same seed was then re-run
against the live oracle and produced the identical sequence (floor room
count differed — 9 real-oracle rooms vs. 4 offline-sandbox rooms — the
downed RNG did not, since it depends only on `run_seed` and attempt count,
not on the floor).

The engine's own `FullRunBot._finish()` ended the run at frame 22 (its own
`get_tree().quit(1)`, not `play_driver.gd`'s own `_death_frame`-based
report timer, which never got the chance to fire) — a small, complete
capture. 22 frames, 364KB, all committed under
`docs/playtests/captures/2026-09-23-downed-panel/` (`f00000000.png` …
`f00000021.png`).

## What was observed

**1. HP zero downs, does not kill (B1).** `_kill_player()`'s
`take_damage(hp_max * 2.0, …)` at frame 5 did not end the run or show a
death/game-over screen at that point — the player became `is_downed` and the
run continued for another 16 frames of struggle attempts before an actual
death. Confirmed by frames 6-17 (the downed panel visible and updating) and
by the local log never mentioning game-over until frame ~18.

**2. The downed panel offers all four options, live.**
`docs/playtests/captures/2026-09-23-downed-panel/f00000010.png` — "DOWNED •
ceiling 61 • every answer spends it", with `Struggle [1] −10`,
`Aggress [2] −15`, `Escape [3] −10`, `Call Out [4] −5` all present and
enabled.
`f00000015.png` — ceiling down to 11: `Aggress [2] −15` is now visibly
greyed out/disabled (11 < 15) while the other three remain payable — the
panel's own affordability check (`DownedResolver.can_afford`) drawn live,
exactly as `downed_panel.gd:refresh()` describes it.

**3. An option resolves and spends the ceiling.** The local log shows ten
consecutive resolutions, each one a real RPC through
`turn_based_combat.gd:request_downed_action`:

```
panel_resolved: player:1 struggle fail   (×10)
```

Each spent 10.0 off `hp_max`: 100.0 → (a small vitals bonus put the starting
ceiling at 101.28) → 91.28 → 81.28 → … → 1.28, matching the final
`FULL_RUN_RESULT`'s `"hp_max":1.27859637427956`.

**4. The fall-through to death.** After the tenth failed struggle,
`DownedResolver.can_afford_any(1.28, params)` is false (cheapest option,
`call_out`, costs 5.0) — `GameOverFlow._check_downed_afford_or_die` set
`is_downed = false` and called `_on_death()` directly, with **no** eleventh
panel offered. The game-over screen's own flavor text confirms the D-DEATH
path specifically:

`docs/playtests/captures/2026-09-23-downed-panel/f00000021.png` — "Game
over — This run has ended. — There is nothing left to sacrifice." — and the
engine's own structured result:

```
FULL_RUN_RESULT {"reason":"game-over:There is nothing left to sacrifice.", "hp_max":1.27859637427956, "seed":136, ...}
```

`f00000018.png` shows the intermediate "You died / floor 0" transition
overlay a frame before the full game-over screen.

## Whether `panel_resolved` reached the oracle

Yes, confirmed in the oracle's own structured log (once logging was actually
configured to show it — see Setup):

```
INFO isekai_oracle.api.link: link_panel_resolved_reported   (×10)
```

Ten lines, one per local `panel_resolved` print, matching exactly. The
run's final death also reached the oracle over plain HTTP:

```
INFO:     127.0.0.1:48362 - "POST /worlds/world-1/actors/player%3A1/deaths HTTP/1.1" 200 OK
```

`oracle/isekai_oracle/api/link.py`'s own docstring on `_dispatch_report` is
explicit that neither `downed` nor `panel_resolved` frames are persisted or
broadcast yet ("credit and persistence for the downed state belong to a
later oracle ticket") — so this is log evidence of arrival, not a database
row. No `panel_resolved` row exists to query.

**The known gap, reproduced as expected.** No `link_downed_reported` line
appears anywhere in the oracle log for this run — `GameOverFlow._report_persona_downed`
(`game/scenes/game_over_flow.gd:287-301`) returns early when
`actor.persona_id.is_empty()`, which the player body always is. This is
issue #294, tracked separately; this capture confirms it is present and
behaves exactly as expected (present and absent, not present and broken):
the ten `panel_resolved` frames arrived, the one `downed` frame for
`player:1` never was sent at all.

## What is not shown

- **The exhaustion tell (B5) and calm/meditation (A1/B4) were not reached in
  this run**, and are not fabricated here. `play_driver.gd`'s
  `--death-frame=` calls `Actor.take_damage()` directly, which does **not**
  call `ExhaustionComponent.credit_damage()` — that credit only happens
  inside real combat verb resolution
  (`game/actors/verb_controller.gd:657`, landed-strike path). A forced
  scripted kill therefore does not raise exhaustion, and this run's
  `--death-frame=5` fires before any real combat has landed a hit. A
  separate natural, longer `--bot=full-run` probe (no forced death, 2 floors,
  live oracle) was tried to reach a natural down instead, but stalled
  indefinitely on an unrelated, pre-existing bug: `_handle_level_up()` never
  resolves a pending level-up against the live oracle's real choice payload
  (stuck at `pending=1` from frame ~1320 through the full 6000-frame budget,
  never fighting again). That stall is not part of RFC 0006 and was not
  investigated further or fixed — flagging it here as debt rather than
  silently working around it.
- **Aggress and escape were not exercised** — `full_run_bot.gd`'s policy is
  hard-coded to `DownedResolver.STRUGGLE` only (by design, per its own
  comment). The panel's frames above show all four options are *offered* and
  correctly priced/disabled; only struggle's resolution path was actually
  exercised end-to-end.
- **Call out was not exercised** for the same reason; per `DownedResolver`
  it never lands regardless (`chance_for(CALL_OUT, …)` is 0.0, "no answerer
  yet").
- No two-client or Android pass — single desktop listen-server capture only,
  same scope as every prior report in this series.
- No fresh regression-suite run in this session. `scripts/game-tests.sh`
  boots a game server on port 7777 (`#244`'s trap), which was held by the
  concurrent sibling session for this capture's entire window (see Setup) —
  running it now risked either a false failure (bind conflict) or interfering
  with someone else's live run, so it was skipped rather than forced. Existing
  `test_downed_panel.gd` / `test_downed_state.gd` / `test_exhaustion_tell.gd`
  suites were not re-run here; they are unchanged by this docs-only branch.

## Anything that looked like a bug

- The now-familiar `contract: isekai/contract_root is unset` push_warning on
  every launch (falls back to the sibling `contract/` directory correctly);
  pre-existing, unrelated.
- The oracle's own `link_panel_resolved_reported` / `link_downed_reported`
  structured log lines are silently dropped under a plain
  `uv run uvicorn isekai_oracle.main:app` launch — no `logging.basicConfig()`
  anywhere in `isekai_oracle/main.py` means the app logger has no handler
  and nothing at INFO level from `isekai_oracle.*` loggers is visible on the
  console, only uvicorn's own access/lifecycle lines. Worth a debt ticket:
  today, *nothing* short of reading application code confirms these frames
  are being emitted at all from the oracle's own visible output. Not fixed
  here (`oracle/` untouched); worked around for this capture only by
  launching uvicorn from a one-line `python -c` wrapper that calls
  `logging.basicConfig()` first.
- `full_run_bot.gd`'s `_handle_level_up()` appears to hang indefinitely
  against a live oracle's real level-up choices in at least one seed/run
  (see "What is not shown" above) — reproduced once, not bisected further,
  and out of this task's scope (not part of RFC 0006, and `game/` is not to
  be touched from this branch). Worth a ticket if this bot is going to keep
  being used for playtest capture.
- `play_driver.gd`'s `_report_frame()` (`_DEATH_TAIL_FRAMES`, derived from
  `GameOverFlow.DEATH_DELAY_MS`) still assumes every `--death-frame=` kill
  ends in an actual death needing that tail. Under B1 it usually now means
  "downed", which has no death tail of its own — harmless in this capture
  only because `FullRunBot`'s own quit fired first, well inside that window,
  but the assumption is stale relative to RFC 0006 and could under-run its
  own margin for a slower ceiling-drain in a future scripted capture. Not
  fixed here — it is a `game/` file.

## Regression evidence

None re-run in this session (see "What is not shown"). This is a docs-only
branch (`docs/playtests/` only); no `game/`, `oracle/`, or `contract/` files
were changed.
