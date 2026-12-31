# Playtest runbook

This directory contains the reproducible playtest contract and dated evidence.
The dated reports record what was observed; this file records how to reproduce
it and what evidence is still missing.

## Source of truth

Use tracked RFCs and playtest reports for decisions. Claude Code transcripts
and handoffs are useful provenance, but they are machine-local archives and are
not a substitute for recording a decision here or in an RFC.

The current design context comes from:

- [RFC 0004](../rfcs/0004-the-curve-and-the-war.md): the hub stays free of
  hostiles before the first descent, and the first hostile is a floor-zero
  body in the second room; early floors are deliberately readable fodder.
- [the entry-NPC capture](2026-09-14-153-entry-npc.md): the neutral entry body
  is `npc:room:0:1:0` and the hostile is in the adjacent room.
- [the historical touch capture](2026-09-09-round-3.md): the old visible
  control was an analog stick. It must not be used as evidence for the current
  D-pad contract.
- [the current touch/network report](2026-09-19-touch-network.md): the
  present mobile surface and late-join roster behavior.

When a transcript or an agent review discovers a decision that matters to
runtime behavior, add the decision, its test, and its capture requirement to a
tracked document before treating it as settled.

## Fast regression gate

Run from the repository root:

```bash
scripts/game-tests.sh -a tests/test_networking_authority.gd \
  -a tests/test_touch_controls.gd
```

This covers both the visible D-pad behavior and the late-join ordering bug. The
runner's own summary reports the case total; no count is pinned here, because
it drifts with every suite change. The adjacent floor/spawn/battle suites:

```bash
scripts/game-tests.sh \
  -a tests/test_turn_based_battle.gd \
  -a tests/test_arena_spawn_order.gd \
  -a tests/test_floor_spawns.gd \
  -a tests/test_floor_fixture_instantiation.gd \
  -a tests/test_full_run_bot.gd
```

Headless tests prove the input mapping and packet-ordering guard. They do not
prove that a physical phone can reach the host or that two real devices render
the roster correctly.

## Oracle

Start the oracle with the plain command, from `oracle/`. Use `scripts/db-up.sh`
to start the local Postgres and `scripts/db-url.sh` to print its URL:

```bash
cd oracle && DATABASE_URL="$(../scripts/db-url.sh)" \
  uv run uvicorn isekai_oracle.main:app --host 127.0.0.1 --port 8000
```

`isekai_oracle.*` INFO lines (for example `link_downed_reported`) print to
stderr as `INFO <logger>: <message>` with no wrapper. `LOG_LEVEL` sets the
level for those loggers (default `debug`; an unrecognized value falls back to
`info`). Older dated reports launch the oracle through a `python -c` wrapper
that calls `logging.basicConfig`; it is no longer needed. Those reports are
evidence and are left as written.

## Desktop smoke

Preview the player-facing touch surface:

```bash
godot --path game -- --touch
```

Expected result:

- The lower-left surface is a four-way D-pad in exploration and combat.
- Holding a direction in exploration holds its InputMap action.
- Tapping a direction in combat advances one board step.
- The lower-right action/social buttons remain available.

For a network smoke, start a host in one terminal:

```bash
godot --headless --path game -- --server --turn-based --port=7777
```

Join from a second desktop client with:

```bash
godot --path game -- --connect=<host-address>:7777
```

`--server` is the game's own flag. It makes the host a dedicated server with no
local body (`LaunchMode.HEADLESS_SERVER`); a host launched without it is a listen
server that also spawns its own player, which puts a second body in the world.
`--server` does not mean no window and no renderer. That is Godot's own
`--headless`, an engine flag, so it goes before `--path` and not after the `--`.

Without `--headless`, a `--server` host opens a window. If that window is hidden
or minimised, the compositor stops asking it to draw, the main thread blocks
presenting a frame, and it stops polling the network too. The 2026-10-28
symptoms were a full UDP receive buffer on port 7777, client timeouts, delayed
movement, the account screen reappearing, and the D-SAME and #499 failures that
followed. A bare `--server` on a real display logs a warning at boot
(`windowed_server_warning`, #917); it warns and does nothing else.

Join from an exported client (`scripts/build-desktop.sh` writes the binaries).
Keep the `--` before `--connect`: the game reads its flags only after it, and
without it the flag is silently ignored.

```bash
./isekai-linux.x86_64 -- --connect=<host-address>:7777
```

Windows, from cmd:

```bat
isekai-windows.exe -- --connect=<host-address>:7777
```

Windows, from PowerShell (a quoted path followed by arguments needs the call
operator `&`):

```powershell
& "C:\path\to\isekai-windows.exe" -- --connect=<host-address>:7777
```

The host must be reachable on the same LAN or through an already-working
WireGuard route. Public-internet play needs an explicit route or port forward;
the game does not provide relay or NAT traversal.

### Scripted meditation capture

Meditation (D-MEDITATE) restores the ceiling the downed panel spent, but only at
the checkpoint after the floor clears, so a fixed frame schedule cannot reach it.
`--bot-meditate-floor=N` (full-run bot only) sends the bot to floor N's
checkpoint once that floor is clear, and the capture driver then waits for the
meditation instead of quitting ~45 frames after the stand:

```bash
godot --rendering-method gl_compatibility --path game res://tools/play/play_main.tscn \
  --write-movie <absolute-dir>/f.png --fixed-fps 30 \
  -- --bot=full-run --run-floors=1 --bot-meditate-floor=0 --death-frame=5 --seed=1 --skip-intro
ls <absolute-dir>/f*.png | wc -l
```

- `--write-movie`'s path must be absolute and the `ls` count must be non-zero;
  never combine `--headless` with `--write-movie`.
- Expected stdout, in order: `panel_resolved: ... struggle ...`, then
  `meditate: player:1 floor 0`, then a `FULL_RUN_RESULT` line. Its `status` says
  whether the bot finished or failed loud (`no-checkpoint:<floor>`,
  `meditation-not-fired:<room>`).
- The capture ends at whichever comes first: the driver's report 45 frames after
  the meditation, or the bot finishing its run. A bot-side failure surfaces
  through its `FULL_RUN_RESULT` line, not through the driver's warnings.
- Without `--bot=full-run` the driver ignores the flag and warns.

Not yet run live: this recipe is covered by the suites, not by a recorded
capture. Capturing the restore half of B1 and B4's ratchet is a separate
playtest ticket.

### Fight-pace report

A scripted full-run bot reports how each floor's fights went: turns, presses and
skills fired, read off the live battle (RFC 0016 T1, #1025). It is measured,
never gated: it decides nothing, and it changes no `status` or `reason`.

Run it like any full-run bot, with the recorded ledger switch when you want the
body to hold the 2026-11-12 run's skills:

    godot --headless --path game --max-fps 0 --fixed-fps 60 -- --server --port=0 \
      --bot=full-run --bot-frames=6000 --bot-seed=1 --max=strength --floor=3 \
      --run-floors=1 --seed=42 --world=world-1 \
      --bot-ledger=res://tests/fixtures/ledger_2026-11-12_run.json

- `--bot-ledger=<path>` (full-run only, default off) seeds the body's skill
  ledger from a recorded oracle export before the run. A `res://` or absolute
  path. It is refused with `reason: "ledger:oracle-active"` when `--oracle=` is
  set, so a measurement fixture never reaches a live oracle.
- The fixture `game/tests/fixtures/ledger_2026-11-12_run.json` is the operator's
  recorded export of the twenty skills granted to the 2026-11-12 body. Its
  provenance is in its `_note`, and its bytes are the export's own. It is never
  regenerated by a test or a model call (D-LLM).
- Each `FULL_RUN_VERB` line gains a trailing ` skills_fired=<n>`: the count of
  skills the event lists as fired, before the verb's gate (the count the oracle
  credits). The old line is a prefix of the new one.
- `FULL_RUN_RESULT` ends with `"pace"`, keyed by the floor number as a string.
  Each floor carries the integer counts (`fights`, `turns`, `presses`,
  `skills_fired`), the two ratios `turns_per_fight` and `fires_per_press`, and
  `ends`, one entry per completed fight with that fight's `turns`, `presses`,
  `skills_fired`, and end-of-fight `mana` and `body`. Ratios and pools are
  rounded to three decimals. A fight belongs to the floor current when it opens.
  Only completed fights are reported. A press outside a fight is not counted, and
  a zero-press fight still counts with `fires_per_press` 0.0.
- Each `ends` entry also carries `not_fired` (#1172): `{skill_id: {reason: presses}}`,
  `{}` when none. At each of the body's turns the bot snapshots why each held skill
  will not fire (`FirePreview.why`: `not_armed`, `no_mana`, `next_turn`, `not_yet`), and
  the next press tallies each snapshot row whose skill the Event did not list in
  `skills_fired`. A second press in one turn is not tallied again. It is measured, never
  gated, and sits outside the determinism signature.
- Counts are the source of truth, so any ratio can be recomputed under another
  denominator. A "turn" is a battle turn (`phase_changed(ENEMY)`), so approach
  steps count too; `presses` shows the exchange on its own.

Without `--bot-ledger=`, the result is the same as before except for the new
trailing `pace` key and the `skills_fired=0` suffix on verb lines.

### Scripted account-screen and named-floor capture

The account from above (RFC 0010 B2) is offered only to a body standing in the
hub, and a scripted capture is a suppressed launch that auto-dismisses it and
holds nothing. `--account-frame=N` (offline only) asks for the shipped paragraph
from frame N until it has asked once, lifting the auto-dismissal, so it is the
first offer. `--floor-name=<text>` (offline only) names the loaded floor document
while it has no name, for the four named surfaces:

```bash
godot --rendering-method gl_compatibility --path game res://tools/play/play_main.tscn \
  --write-movie <absolute-dir>/f.png --fixed-fps 30 --quit-after 420 \
  -- --account-frame=12 --seed=1 --skip-intro --port=7778 --world=world-1
godot --rendering-method gl_compatibility --path game res://tools/play/play_main.tscn \
  --write-movie <absolute-dir-2>/f.png --fixed-fps 30 --quit-after 420 \
  -- "--floor-name=The Lantern Stair" --death-frame=60 --downed-options=let_go \
  --seed=1 --skip-intro --port=7778 --world=world-1
ls <absolute-dir>/f*.png | wc -l
```

- Pick N before the schedule's first move (frame 30), or the body has left the
  hub's entry room and the driver warns that no screen opens.
- Expected stdout for the first: `account: player:1 offered rotation 0
  (state=open, auto=false)`, and no `event:` lines while the screen is up. The
  schedule presses actions, not input events, so it never dismisses the screen.
- The second needs `--downed-options=let_go`: the default schedule never reaches
  death. It shows the name on the death overlay, then on the game-over screen.
- `--floor-name=` writes the loaded document only, never the oracle's.

Recorded in [the 2026-10-12 capture](2026-10-12-account-screen-and-named-floor.md).

## Android LAN package

The repository keeps `default_connect_host.android` empty so a personal address
does not leak into source control. For a package intended to auto-join a host:

1. Confirm the host's current address. DHCP addresses change; never reuse an
   address from an older report.
2. Make a temporary edit to `game/project.godot`:

   ```ini
   [isekai]
   default_connect_host.android="<current-host-address>"
   default_connect_port.android=7777
   ```

3. Export the package:

   ```bash
   ANDROID_SDK_ROOT=/path/to/android-sdk JAVA_HOME=/path/to/jdk \
     scripts/export-android.sh debug builds/isekai-debug-lan.apk
   ```

4. Restore `default_connect_host.android` to an empty string and confirm
   `git diff -- game/project.godot` is empty. The address belongs to the build
   handoff, not the repository.
5. Start the host and allow UDP 7777 through the host firewall.
6. Record the APK SHA-256, host address, port, device OS, and whether the
   client joined over LAN or WireGuard. Do not record a stale address as a
   project default.

The APK is a client package; the desktop host still owns the listen server and
the authoritative floor. A real-device pass is required to close the LAN
playtest even when the headless networking gate is green.

## Reading the body: tremor versus break

Two different things can show on a body, and a capture should not read one as
the other (#863).

- **Tremor and tint are exhaustion** (D-EXHAUST). The side-to-side shake and the
  colour pulled over the body come from `ExhaustionComponent.tremor_offset` and
  `ExhaustionComponent.tell_color`. Exhaustion climbs on a failed red roll and on
  a landed strike's damage, so one hard enemy can raise it. Neither the tremor
  nor the tint says anything about a break.
- **A break shows a status line and, for yield and follow, a badge.** While a
  D-SOCIAL break holds, the local player's screen reads
  `Not your move: <cause> — <state> — <N> turns left` at the top centre, under
  the turn strip when that shows. The badge is the small dot over the body. A
  downing-cost hijack draws it orange (`FeedbackParams.hijack_color`) and floats
  "Your body is no longer yours"; a verb's break draws it in that verb's colour.
  Flee, extract and betray have the status line but no badge.

**Resolved finding: a driven body that did not move out of combat (#871).** Out
of combat a break's driven body stood still whenever it had nowhere to step (no
follow target, a target already inside follow range, a step blocked by a body),
and nothing advanced the run clock, so the break never expired and the turns
left on the status line stopped counting down. A player's break now ends as soon
as no hostile is in reach, on the next authority physics frame, without the
clock; in a fight the broken turn is still passed, so the deadline stays
reachable. A downing from the body's own mana self-bleed no longer hijacks at
all. `game/tests/test_break_status.gd` and `test_downed_break.gd` cover both.

## Evidence matrix

Every finding should end in one row with a status, a regression test, and a
capture or explicit statement that capture is still pending.

| Finding | Expected behavior | Automated evidence | Human capture | Status |
| --- | --- | --- | --- | --- |
| Touch movement | D-pad is visible and works in exploration and combat | `test_touch_controls.gd` | Phone or `--touch` screenshot/video | Automated pass; current dated capture pending |
| Late join | `enemy:room:1:0:0` and `npc:room:0:1:0` survive the first client floor build | `test_networking_authority.gd` | Two-client floor-zero screenshot/log | Automated pass; real-device capture pending |
| LAN reachability | Friend's client connects to host on UDP 7777 | None in the headless suite | APK hash, topology, host log, remote-client screenshot | Pending until a friend/device run |
| First-floor playability | A hostile and a neutral body are present, so the run has an actionable opening | Floor fixture and networking suites | Short opening-floor recording | Automated roster pass; player-facing capture pending |
| Taunt card (D-TAUNT, #395) | One card per body per run naming the boss, held behind every other modal, body frozen while it plays, never shown to scripted or bot bodies | `test_taunt_card.gd`, `test_oracle_link.gd`, `test_oracle_link_refresh.gd`, `test_play_driver_capture.gd` | [2026-09-29 `--taunt-frame` capture](2026-09-29-taunt-card.md) | Automated pass; listen-server capture done; live-oracle and remote-client capture pending |
| Account screen and named floor (RFC 0010 B2, #535) | The account offered once per rotation per body in the hub, waiting behind every other modal, dismissed by any press from its first frame, body frozen while it is up, never shown to a scripted or non-answering bot body; a floor's name beside its number on four surfaces, unnamed floors unchanged | `test_run_account.gd`, `test_account_screen.gd`, `test_oracle_link_account.gd`, `test_floor_names.gd`, `test_full_run_bot_account.gd`, `test_game_bootstrap_account.gd`, `test_play_driver_account.gd`, `test_offline_record_parity.py` | [2026-10-12 `--account-frame` / `--floor-name` capture](2026-10-12-account-screen-and-named-floor.md) | Automated pass; listen-server capture done; live-oracle, remote-client and guest-reconnect capture pending |
| Mist dissolve (D-OVERKILL, #801) | An ordinary hostile one-shot from full HP at overkill 3.0 or more breaks into drifting motes over a 600 ms fade on every drawing peer; a boss, a persona-backed body, a hazard kill, a damaged body, a below-threshold kill and a player never mist; the death frame, XP, dead-spawn record, clock and turn queue are unchanged | `test_killing_blow.gd`, `test_mist_dissolve.gd`, `test_networking_mist.gd`, `test_play_driver_capture.gd` | [2026-10-24 `--kill-enemy-overkill` capture](2026-10-24-mist-death.md) | Automated pass; listen-server capture done; remote-client capture pending |
| Break status and hijack legibility (D-SOCIAL, D-RATCHET, #863) | A broken player sees `Not your move: <cause> — <state> — <N> turns left` for every break state, ending on the tick the break ends; a hijack's badge is orange and its banner reads "Your body is no longer yours", never "NPC follows you"; a verb's break keeps its verb's colour. A player's break ends as soon as no hostile is in reach, so a driven body out of combat no longer stalls the run clock (#871) | `test_break_status.gd`, `test_break_legibility.gd`, `test_downed_break.gd` | Hijack screencast with the status line visible | Automated pass; capture pending |
| Placing attribute points on the build screen (RFC 0017 B2, #1067) | The build screen lists the six attributes with their totals and the points to place, one Place button each, outside a fight; in a fight the numbers show and Place is shut with one plain line; with no game server the numbers show and one line says placing needs it; the header line carries the count; the body is held while the screen is open outside a fight | `test_build_screen_attributes.gd`, `test_build_screen_geometry.gd`, `test_run_placement.gd`, `test_oracle_link_placement.gd` | Build screen with points to place at 1152x648 and 844x390, before and after one placement | Automated pass; capture pending |
| The clash on screen (RFC 0020 B4, #1222) | A strike that is reacted to floats the reaction's word over the target, and a counter floats its rung's word over the striker one row higher; an observed enemy names the reaction it leans to; a held opening shows on the status strip; no odds or rates on screen | `test_clash_screen.gd`, `test_clash_reactions.gd`, `test_clash_ladder.gd`, `test_observe_weakness.gd`, `test_status_readout.gd` | [2026-12-22 report](2026-12-22-1222-clash-on-screen.md): all three reaction words and the `Turned` rung | Automated pass; captured for reactions and `Turned`; higher rungs, lean and opening capture pending |
| The clash in play (RFC 0020 E1, #1224) | Fights on floors 0 to 4 compared before and after reactions, the ladder and one-hit fodder; tuning kept or changed by the operator | `test_full_run_pace.gd`, `test_full_run_pace_run.gd`, `test_full_run_bot.gd` (the report tool only) | [2026-12-22 bot report](2026-12-22-1224-clash-pace.md): 21 seeds, three commits, strike-only bot, plus the operator's notes | Captured; the operator asked for no tuning change |
| The point pool in play (RFC 0021 E1, #1291) | Rungs, strikes to fell each rank, fight costs, pay and deaths compared before and after the point pool on floors 0 to 9; tuning kept or changed by the operator | `test_aggregate.py` beside the captures (manual, not in CI) | [2026-12-24 report](2026-12-24-1291-point-pool.md): 21 seeds, two policies, one-floor starts and descents, plus the operator's four live runs of 2026-12-26 to 12-31, the last to floor ten | Captured; the operator kept the merged tuning (#1321, #1331) for milestone 19; #611 stays open and the speed-2 big blow cancellation is unobserved |

The old round-3 analog-stick image is historical evidence only. If a new
capture disagrees with this matrix, first record the build commit and package
hash; do not silently rewrite the expected behavior.
