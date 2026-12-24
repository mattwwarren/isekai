# 異世界 — isekai

A top-down soulsborne descent where your skills are invented from how you play.

Dodge a lot and the game notices, names what you are doing, and makes it a
skill with effects it balanced against everyone else — talk your way through a
floor instead and a charisma tree grows the same way. There are thirteen verbs
and no skill points: the model never invents a verb, only skills and effects
inside a grammar the oracle validates and balances before anything is granted.
Social verbs are combat verbs, so the game is beatable without a strike.

## The opening

A listen host that has somebody to ask starts on two silent-film cards — *There
is but one truth. Death is infinite and impermanent.* / *We become one to
vanquish evil. What we do from now on is entirely our own.* — and then asks for
the **First Loan**. Every player body gets its own loan: one leaning (the shape
of the body the dead lend you) and one borrowed rite (a named figure that is
not yours yet). A joining client receives the choice after it connects; it does
not replay the opening cards. Any press moves a card on; the loan is answered
with `1`–`6` twice, and `Backspace` goes back to the first half.

The leaning spends the first level of an ordinary run upgrade, so the starting
boost and every later level-up use one vocabulary. The borrowed rite is granted
as a real skill document through the same validation an oracle grant passes, at
zero proficiency — it fires only when you make its figure yourself, and only
reaches its authored strength once you have. See
[docs/lore/0001-the-one-truth.md](docs/lore/0001-the-one-truth.md) for what any
of that means, [RFC 0003](docs/rfcs/0003-origin-and-the-first-loan.md) for why it
works this way, and `contract/origins/shipped.json` for the offer itself.

Add `--skip-intro` to launch straight into the run. A scripted local body — a
`--bot=`, tool driver, or the server process itself — is never asked, because it
has nobody to answer with. A headless `--server` still arms the per-player loan
for clients that join it; `--skip-intro` disables that too.

## The controls

- **Esc**, held — skip the opening or a taunt card; **Enter** or the Next button — next card
- **WASD** — move
- **Shift** — sprint (drains stamina while held)
- **Space** — jump
- **Ctrl** — dodge (i-frames, so it is a read on the tell, not an escape)
- **C** — crouch
- **Alt** — sneak
- **E** — observe
- **Left mouse** — strike
- **Right mouse** — block; released tight against an incoming blow, it parries
- **Q** (or middle mouse), held — the legacy social radial used by internal
  regression runs; the player-facing combat build uses discrete named choices
- **T** — near a named NPC, open its conversation; during a hostile turn, open
  the readable battle action panel and choose a social verb by name
- **Tab** — warp menu
- **Touchscreen** — virtual D-pad and action buttons; hold a direction during
  exploration, or tap a direction for one board step in combat. Use `--touch`
  on a desktop to preview the mobile controls.

Battle is turn-based: once a hostile enters a targeted-verb range, its tell waits
for your decision, and movement advances one board step per turn. The player-
facing build has no real-time combat. Point-and-click applies to the action panel
for desktop; on touch devices, exploration and combat share the same four-way
D-pad, while combat adds named action/social buttons. Target selection remains
nearest-target based while the rules are being tuned. The exact mobile and
late-join smoke contract is in
[docs/playtests/2026-09-19-touch-network.md](docs/playtests/2026-09-19-touch-network.md).

With the live Oracle connected, walk up to either named NPC and press **T**, type
a line, and press Enter. The Oracle supplies the NPC's next line and keeps the
transcript for the next turn. Conversation, replacement-NPC and skill requests use
`reasoning_effort: none`, verified against LM Studio with Qwen and Gemma. NPC
prompts include system instructions and world context; replacement dialogue also
uses a JSON schema. Skill invention, evolution, teaching and offers use a shared
output schema derived from the engine contract, with a 512-token completion
budget. Names, flavor and valid effect combinations remain open to invention;
the engine still checks clamps, power budget and balance before granting a skill.
See the [NPC evaluation](docs/evaluations/2026-09-19-llm.md) and
[skill schema evaluation](docs/evaluations/2026-09-19-skill-schema.md)
for timings, captures and the limits of the model comparison. The reusable
[evaluation rubric](docs/evaluations/README.md) explains which claims require
mechanical validation, balance checks, or human transcript review.
LM Studio requires the exact model identifier shown by its `/v1/models` endpoint;
for example, this machine's quantized model has used:

```bash
ORACLE_MODEL_NAME=qwen3.8-27b@q3_k_xl scripts/demo.sh http://<lm-studio-host>:1234/v1
```

Replace `<lm-studio-host>` with your LM Studio host's current address; it is on DHCP and moves, so confirm it before a live run (see [Run the demo](#run-the-demo)).

An offline floor still shows the regular combat/social sandbox but has no
model-backed conversation.

## Run the mechanics playground

For a local sandbox session, launch the game with a maxed-out player. This is
development-only and does not change ordinary launches or the balance table:

```
godot --path game -- --max-stats --floor=3
```

Add `--touch` after the `--` separator to show the mobile controls on a desktop:

```
godot --path game -- --touch
```

When touch mode is active during a turn-based fight, the step pad and named
buttons replace the readable action panel while using the same turn resolver.

There is no real-time mode: the `--realtime` switch was deleted (#421, PR #448),
and the regression harnesses run turn-based too.

To run the real game with a no-input startup observer and print the
player/input/camera/collision trace, use the game-only diagnostic driver. It
supplies no movement input and exits non-zero if the body moves on its own:

```
scripts/repro-startup.sh --oracle=http://127.0.0.1:8000 \
  --oracle-token=demo-token --world=world-1 --turn-based
```

Omit the Oracle arguments to use the bundled floor. It observes for six seconds
without generating movement input, so a stuck physical action or input
generated by the game remains visible in the trace. It defaults to port
`7778`, so it can run while the demo's listen server is on `7777`; pass
`--port=<port>` to override it. To intentionally replay the left/up/diagonal
path that exposed the camera issue, add `--repro-drive`.

If `5174` is already occupied, set `VIEWER_PORT` to a free port before running
the demo; the viewer now fails loudly instead of silently moving to another
port while printing the old URL.

Add `--skip-intro` to drop the opening cards and the First Loan:

```
godot --path game -- --skip-intro --floor=3
```

Every offline floor but a boss floor holds ranked encounters (RFC 0021 B3): the
bundled floors 0 to 2 author theirs, and the generator spends a pool of points
on floors 3 to 10. There is no setting for it. A host sends its floors to the
peers that join it, so every peer needs a build with RFC 0021 B1, B2 and B4
before any host runs a build with B3: an older game refuses the floor, or plays
a rare as a grunt.

Each ranked hostile carries the six attributes its points bought, on a bundled
floor and a generated one. Add `--spawn-attributes` to buy them onto a stat
block derived from the floor and the archetype instead of a neutral one, and to
give generated floors an archetype's resistance and typed blow and the boss a
stat block (RFC 0012 B3). It changes neither the bundled floors nor which rooms,
ranks, spends, HP or counts a floor has. It does not follow the oracle's
`ISEKAI_SPAWN_ATTRIBUTES`, which now defaults on: the sandbox stays off unless
you pass this flag. It applies on the host only and does nothing under
`--oracle`, where the oracle's own setting decides:

```
godot --path game -- --skip-intro --floor=3 --spawn-attributes
```

`--max-stats` (or its shorter alias `--chaos`) makes every verb free and
instant, gives strike/social verbs extreme reach and power, makes dodge/parry
windows generous, and maxes movement, stealth, stamina, HP, will, and WIS.
Use `--max=dodge,sneak,speed,strength` to combine only the dimensions you want;
the available names are `dodge`, `sneak`, `speed`, `strength`, `social`, and
`survival`. `--floor=0`, `--floor=1`, or `--floor=2` starts directly on a
bundled floor. Any non-negative floor through floor ten is playable offline
(the full descent is played online); floor 3 onward is generated from the run
seed. For a repeatable test run:

```
godot --path game -- --max-stats --floor=3 --seed=42
```

The offline game remembers. It keeps one file, `user://local_record.json` (the
game's first file under Godot's per-user data directory), holding only the last
run that ended in death: how many such runs there have been (the rotation), the
deepest floor that run reached (at most ten), each persona that died on each
floor with what kind of thing killed it, and the names of the skills kept on a
let go. It never leaves the machine. The next launch reads it into its floors
as rumors about the last descender. A run that ends with everyone back up
changes nothing, and a launch with `--oracle=<url>` neither reads nor writes
the file (RFC 0010 D-MEMORY; the oracle keeps the online record).

So a run is a function of its seed and the record: after a death, the same
`--seed=` builds floors that remember it. To keep a repeatable run, point the
record at a scratch file of your own, and add `--fresh-record` to begin each
launch from rotation zero:

```
godot --path game -- --max-stats --floor=3 --seed=42 --local-record=/tmp/isekai-record.json
godot --path game -- --max-stats --floor=3 --seed=42 --local-record=/tmp/isekai-record.json --fresh-record
```

`--fresh-record` applies once per launch, not again on the in-game restart, so
a death in that launch still writes the record the restart then reads. It
deletes only a file that reads as a valid record: any other file at a
`--local-record=<path>` is left alone, with a warning, and the launch starts
from rotation zero. A headless `--server`, a `--bot=` run and the test suites
never touch the default file.

Generated floors keep a connected room graph, checkpoint, boss, and an
escalating hostile roster. Deeper floors can also contain a miniboss. Walk into
its room after the fight and choose with `1`–`3` (or click): event choices buy
run upgrades with points and embers, while the `B` panel shows those upgrades
alongside skills invented by the oracle. Defeating
hostiles and clearing floors also award XP; when the meter fills, each live
player is awarded attribute points of their own (a level-up opens no menu).
A skill offer is a separate moment: when the oracle reports that a player's skill
XP has reached what the next offer costs, the offer opens for that player once
they are out of combat, never mid-fight, and it holds only that player's turn. Its
candidates can be new skills or an evolution or fusion of skills they already
hold, and those cards name the skills they replace. A skill offer has no clock:
it stays open until that player picks (#672, PR #716), and only the wait for the
model is bounded (see the level-up wait paragraph under "Run the demo"). An
offline run has no oracle to report skill XP, so it gets no skill offer. A cleared floor pays
more resources, so a build can specialize in dodge, sneak, speed, strength,
social power, or survival rather than taking every bonus.

Offline death is a rebirth choice after the death beat: spend an ember to keep
the build intact, let one LLM skill lose proficiency, or take a scar for a
per-run HP penalty. With `--oracle=<url>`, the live path keeps using the
oracle-owned selective-decay screen and LLM skill ledger; if a live death owes
decay but the player has no skill left to sacrifice, the run ends on a game-over
screen with a new-run restart. The offline path is the fast mechanics
playground and never calls a model.

To play a bounded run as an integration test, use the deterministic strong-arm
bot. It walks the generated room graph, fights with the real strike verb,
chooses strength when affordable, resolves events, reaches the stairs, and
loads the next floor:

```
scripts/gameplay-test.sh
```

The script plays the default seed set `42 43 2 1:1:4`: seeds 42, 43 and 2
start at generated floor 3 and clear one floor, and `1:1:4` is seed 1 from
floor 1 for four floors. Seed 2 and `1:1:4` are the two runs that once stuck
navigating (#459). Each `SEEDS` entry is `SEED[:START_FLOOR[:RUN_FLOORS]]`, and
a part left out takes `START_FLOOR` / `RUN_FLOORS`. Every seed is replayed at
`--fixed-fps` (`FIXED_FPS`, default 60; empty also means 60) to compare the
deterministic route and choices, then played once more at `FIXED_FPS_ALT`
(default 30; empty or `0` skips it), which must match too, because a run must
not depend on the frame rate. The first seed is also played without
`--fixed-fps`, `GAMEPLAY_REPEAT` times (default 2), and every unfixed run must
match the others and the fixed signature. Adjust the scope without changing the
game code, for example:

```
START_FLOOR=0 RUN_FLOORS=3 SEEDS="42" scripts/gameplay-test.sh
SEEDS="42 2:3 1:1:4" FIXED_FPS_ALT= scripts/gameplay-test.sh
```

`REPLAY=0` runs each seed once, with no replay and no alternate fps leg. Conversation remains a separate recorded-oracle
test because free-form model output is not a deterministic gameplay action.

## Export a build

`game/export_presets.cfg` contains Linux x86_64, Windows x86_64, and Android
presets. Install the matching Godot 4.7.2 export templates before exporting;
the command-line exporter looks under
`~/.local/share/godot/export_templates/4.7.2.stable/`. The editor's **Manage
Export Templates** dialog can install the official template bundle.

Exported clients include the small runtime contract payload under
`game/contract`; CI checks that it stays synchronized with the canonical root
`contract/` directory.

Then export both desktop clients with the repository helper (it creates the
output directory and resolves the game path from any working directory):

```
scripts/build-desktop.sh builds
```

Both desktop clients can connect with `--connect`; the same binaries host a
listen server when launched with no flags, or a dedicated host with
`--headless -- --server` (`--server` alone still opens a window). Build them
locally when you want a playtest package. The player-facing combat mode in both exports is turn-based.

The Android preset is intentionally export-only, using the prebuilt APK
template, arm64, landscape, the Godot 4.7.2 default minimum SDK, and Internet
permission. For a LAN or WireGuard playtest, set the Android-only
project-setting override in a temporary working change before exporting so a
phone can join without a command line:

```
[isekai]
default_connect_host.android="192.168.1.50"
default_connect_port.android=7777
```

Replace the example address with the host's current reachable address. Do not
commit a personal address: restore the empty setting after exporting. The
complete host, firewall, APK, and evidence procedure is in
[the touch/network playtest runbook](docs/playtests/README.md).

Android export also needs a compatible Java SDK and Android SDK with
`platform-tools` and `build-tools` configured in Godot's Editor Settings; the
prebuilt template avoids a Gradle build but Godot still uses those signing
tools.

Keep a personal address out of commits. Once Java, the Android SDK, and the
Godot Android debug template are installed, export a debug APK with the helper:

```
scripts/export-android.sh debug builds/isekai-debug.apk
```

The helper reads the SDK and Java locations from `ANDROID_SDK_ROOT` (or
`ANDROID_HOME`) and `JAVA_HOME`. For a shell where they are not already set:

```
ANDROID_SDK_ROOT=/path/to/android-sdk JAVA_HOME=/path/to/jdk \
  scripts/export-android.sh debug builds/isekai-debug.apk
```

The helper validates `ANDROID_SDK_ROOT` (or `ANDROID_HOME`), `JAVA_HOME`,
`adb`, and `apksigner`, then creates a cache-local debug keystore if one is not
already present. No keystore or signing credential belongs in the repo. The
default location is under the user cache directory so repeated local exports
can update an installed client; set `GODOT_ANDROID_KEYSTORE_DEBUG_PATH` and
`GODOT_ANDROID_KEYSTORE_DEBUG_PASSWORD` to choose another keystore. If its
alias is not `androiddebugkey`, also set
`GODOT_ANDROID_KEYSTORE_DEBUG_USER`. The `CI` workflow
([`.github/workflows/ci.yml`](.github/workflows/ci.yml)) runs six jobs: `oracle`,
`viewer`, `scripts`, `game`, `loop` and `contract`. The separate
[`Release builds` workflow](.github/workflows/release.yml)
runs on `v*` tags or manual dispatch and uploads desktop binaries plus an arm64
Android debug APK for a playtest device.

## Run the demo

Needs `docker`, `uv`, `npm`, and Godot 4.7.2 on your `PATH` (or `GODOT=` set to
it), plus LM Studio reachable on your LAN serving an OpenAI-compatible endpoint.

```
scripts/demo.sh http://<lm-studio-host>:1234/v1
```

The base URL is required and has no default: that host is on DHCP and moves, so
a hardcoded address would be a wrong answer that looks like a working one.

Live model completions are allowed up to five minutes per attempt by default,
which gives a local model time to generate a full skill. Override that server
setting when needed, for example:

```
ORACLE_MODEL_TIMEOUT_S=600 scripts/demo.sh http://<lm-studio-host>:1234/v1
```

The level-up panel still falls back to its recorded choices after 60 seconds so
the game remains playable; a valid slow model offer is retained for the next
level-up for up to six minutes. By default an evolve or fuse pick waits up to
six minutes for its new skill, and the menu says the oracle is forging it; a
skill that lands after that is still delivered. This six-minute bound is fixed
and does not follow `--level-up-wait-s`. An entry pick that never grants (a
failed, rejected or shed evolve or fuse job sends the game no frame) waits out
the full six minutes before the menu falls back to the recorded choices. Prefetching normally starts the request before
the level-up screen opens, so the generated offer appears without a visible
wait when the model is healthy. That 60 seconds is the wait for the model
only: once candidates are on screen they stay until you pick one, and a
skill-offer menu never times out on the player. The request goes out at three
quarters of the way to a due offer (`earned` over `required` in the oracle's
skill XP), and the menu opens only after combat.

When the oracle cannot deliver an owed offer (the 60 seconds pass, the offer
comes back empty, or its grant never lands), the recorded choices show once and
the offer stays owed, because picking one of them spends no skill XP. The game
then asks the oracle again quietly after each later fight, at most one request
per player per fight and no menu until an answer has arrived, until the oracle
delivers or the skill XP is consumed. A request still waiting on its answer
holds that player's one offer slot, so a new one goes out only after it resolves
or its six-minute bound passes.

The 60 seconds is the default. The host sets it with
`--level-up-wait-s=<seconds>` (30 to 600; a joining client's flag is ignored),
and a slow offer is then kept for that wait plus five minutes. Keep it above
the oracle's own offer window, or the game gives up first:

```
godot --path game -- --oracle=http://127.0.0.1:8000 --level-up-wait-s=300
```

It starts Postgres, the oracle in live mode against your model, and the tree
viewer at `http://localhost:5174/worlds/world-1/actors/player:1`. It leaves
Godot to a separate terminal so the service stack does not claim the game port
or open a second game window.

Start the turn-based host it prints, or use the default demo values directly:

```
godot --path game -- \
  --oracle=http://127.0.0.1:8000 --oracle-token=demo-token \
  --world=world-1 --turn-based
```

Then join from another terminal on the same machine with:

```
godot --path game -- --connect=127.0.0.1:7777
```

Roll through a square's swings and answer each one with a strike, a dozen
times or so. The oracle notices "dodge, then strike" as a pattern, asks the
model for a skill that comes out of it, checks the answer against the Effect
grammar and the balance band, and grants it. It shows up in the viewer with the
name and flavour line the model wrote, and the node's panel shows the events
that earned it.

A friend on your network joins the same run with:

```
godot --path game -- --connect=<your machine's address>
```

For the current playtest camera, `game/actors/player_camera_rig.gd` exposes a
single `CAMERA_ZOOM_MULTIPLIER` constant (currently `2.0`). Movement follows
the player immediately, with no velocity lead or smoothing; the multiplier
changes the world view while HUD and touch controls remain screen-sized. Fixed
origin and level-up decision cards scale up to `2.0x` on wide phone viewports
so their generated text remains readable.

## Run the loop test

The same loop with no model in it — a scripted bot plays, recorded fixtures
stand in for the model, and the run fails unless the play banked a crossing
(RFC 0017 A1: a crossing banks a candidate and grants nothing):

```
scripts/loop-test.sh
```

This is what CI runs (`.github/workflows/ci.yml`, the `loop` job). No test in
this repo ever reaches a live model.

The loop's game server takes an OS-chosen port, so it can run beside a listen
server on `7777`.

It runs in a database of its own, `isekai_loop`, so a loop run and a demo
session never share state. Every local run drops and recreates that database
empty, then migrates it to this tree's head and reseeds it (#1122). A database
left at a newer migration head by another worktree (for example
`e4a9c2f81b36`) therefore no longer makes an older tree refuse to migrate. The
drop is `dropdb` without `FORCE`, so it usually fails loudly when a session is
still attached; it does not kill a run in progress. Concurrent worktrees must
each set a distinct `LOOP_DB_NAME` (`isekai_loop` or `isekai_loop_<suffix>`)
and `ORACLE_PORT`. The script refuses any other name, and it refuses `app`.

Both scripts take the Postgres they start as the
one they connect to, and refuse to run against a database whose migration
history is not this repo's — if 5432 is already busy on your machine, set
`HOST_PORT` and the whole chain follows it:

```
HOST_PORT=5433 scripts/loop-test.sh
```

## Where things live

- `contract/` — the JSON Schema and golden fixtures both processes validate
  against. Drift between the two sides is a CI failure, not a mystery.
- `oracle/` — Python service: motif detection, invention, validation, balance,
  floors, personas, persistence. Never on the frame hot path.
- `game/` — Godot 4.7 project: the real-time simulation, server-authoritative
  from the first commit.
- `viewer/` — the browser skill-tree viewer.
- [ARCHITECTURE.md](ARCHITECTURE.md) — the contract: every standing decision as
  a one-paragraph principle, whether it came from an RFC or was recorded
  directly from a ticket or a playtest.
- `docs/rfcs/` — the design, and the full rationale behind the decisions that
  came from one. Start with
  [RFC 0001](docs/rfcs/0001-skill-engine-and-sandbox.md).

The fonts in `game/assets/fonts/` (SIL OFL 1.1) and `game/addons/gdUnit4/` (MIT)
keep their own licenses beside the repository's Unlicense.
