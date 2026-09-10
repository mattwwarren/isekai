# 異世界 — isekai

A top-down soulsborne descent where your skills are invented from how you play.

Dodge a lot and the game notices, names what you are doing, and makes it a
skill with effects it balanced against everyone else — talk your way through a
floor instead and a charisma tree grows the same way. There are thirteen verbs
and no skill points: the model never invents a verb, only skills and effects
inside a grammar the oracle validates and balances before anything is granted.
Social verbs are combat verbs, so the game is beatable without a strike.

## The controls

- **WASD** — move
- **Shift** — sprint (drains stamina while held)
- **Space** — jump
- **Ctrl** — dodge (i-frames, so it is a read on the tell, not an escape)
- **C** — crouch
- **Alt** — sneak
- **E** — observe
- **Left mouse** — strike
- **Right mouse** — block; released tight against an incoming blow, it parries
- **Q** (or middle mouse), held — the social radial in the real-time path; aim
  with WASD and release to fire persuade, intimidate, deceive or soothe
- **T** (or click Talk) — open the readable battle action panel and choose a
  social verb by name
- **Tab** — warp menu
- **Touchscreen** — virtual stick and action buttons; use `--touch` on a desktop
  to preview the mobile controls

Battle starts in the turn-based mechanics playground: once a hostile enters a
targeted-verb range, its tell waits for your decision, and WASD moves one board
step per turn. Use `--realtime` to restore the original continuous combat clock
for the dodge-bot loop or a real-time comparison run. Point-and-click applies
to the action panel for now; Strike, Observe, Dodge, Block, Jump, and Talk are
visible there, while world movement and target selection remain
keyboard/nearest-target based while the rules are being tuned.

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

When touch mode is active during a turn-based fight, its buttons replace the
readable action panel and still use the same local input-action poll.

Add `--realtime` to play the legacy continuous combat loop.

`--max-stats` (or its shorter alias `--chaos`) makes every verb free and
instant, gives strike/social verbs extreme reach and power, makes dodge/parry
windows generous, and maxes movement, stealth, stamina, HP, will, and WIS.
Use `--max=dodge,sneak,speed,strength` to combine only the dimensions you want;
the available names are `dodge`, `sneak`, `speed`, `strength`, `social`, and
`survival`. `--floor=0`, `--floor=1`, or `--floor=2` starts directly on a
bundled floor. Any non-negative floor through `9999` is playable offline;
floor 3 onward is generated from the run seed. For a repeatable test run:

```
godot --path game -- --max-stats --floor=3 --seed=42
```

Generated floors keep a connected room graph, checkpoint, boss, and an
escalating hostile roster. Deeper floors can also contain a shop, firepit,
social room, or miniboss. Walk into an event room and choose with `1`–`3` (or
click): event choices buy run upgrades with points and embers, while the `B`
panel shows those upgrades alongside skills invented by the oracle. Defeating
hostiles and clearing floors also award XP; when the meter fills, combat pauses
on a level-up choice with three seeded upgrade options. A cleared floor pays
more resources, so a build can specialize in dodge, sneak, speed, strength,
social power, or survival rather than taking every bonus.

Offline death is a rebirth choice after the death beat: spend an ember to keep
the build intact, let one LLM skill lose proficiency, or take a scar for a
per-run HP penalty. With `--oracle=<url>`, the live path keeps using the
oracle-owned selective-decay screen and LLM skill ledger; the offline path is
the fast mechanics playground and never calls a model.

## Export a build

`game/export_presets.cfg` contains Linux x86_64, Windows x86_64, and Android
presets. Install the matching Godot 4.7.2 export templates before exporting;
the command-line exporter looks under
`~/.local/share/godot/export_templates/4.7.2.stable/`. The editor's **Manage
Export Templates** dialog can install the official template bundle.

Exported clients include the small runtime contract payload under
`game/contract`; CI checks that it stays synchronized with the canonical root
`contract/` directory.

Then export either desktop client (the output directory must already exist):

```
mkdir -p builds
godot --headless --path game --export-release "Linux" builds/isekai-linux.x86_64
godot --headless --path game --export-release "Windows Desktop" builds/isekai-windows.exe
```

Both desktop clients can connect with `--connect`; the same binaries can host a
listen server with `-- --server`. CI repeats both exports on every pull request
and push to `main`, then uploads them as the `desktop-builds` artifact.

The Android preset is intentionally export-only, using the prebuilt APK
template, arm64, landscape, the Godot 4.7.2 default minimum SDK, and Internet
permission. Set the Android-only project-setting override before exporting so a
phone can join a LAN or WireGuard host without a command line:

```
[isekai]
default_connect_host.android="192.168.1.50"
default_connect_port.android=7777
```

Android export also needs a compatible Java SDK and Android SDK with
`platform-tools` and `build-tools` configured in Godot's Editor Settings; the
prebuilt template avoids a Gradle build but Godot still uses those signing
tools.

Keep a personal address out of commits. For a local debug APK, configure a
debug keystore outside the repository and pass its values through
`GODOT_ANDROID_KEYSTORE_DEBUG_PATH`,
`GODOT_ANDROID_KEYSTORE_DEBUG_USER`, and
`GODOT_ANDROID_KEYSTORE_DEBUG_PASSWORD`, then run:

```
mkdir -p builds
godot --headless --path game --export-debug "Android" builds/isekai-debug.apk
```

CI or another build host may create the same keystore from a secret before
running that command; no keystore or signing credential belongs in the repo.

## Run the demo

Needs `docker`, `uv`, `npm`, and Godot 4.7.2 on your `PATH` (or `GODOT=` set to
it), plus LM Studio reachable on your LAN serving an OpenAI-compatible endpoint.

```
scripts/demo.sh http://<lm-studio-host>:1234/v1
```

The base URL is required and has no default: that host is on DHCP and moves, so
a hardcoded address would be a wrong answer that looks like a working one.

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

## Run the loop test

The same loop with no model in it — a scripted bot plays, recorded fixtures
stand in for the model, and the run fails unless the play earned a skill:

```
scripts/loop-test.sh
```

This is what CI runs (`.github/workflows/ci.yml`, the `loop` job). No test in
this repo ever reaches a live model.

It runs in a database of its own, `isekai_loop`, so a loop run and a demo
session never share state. Both scripts take the Postgres they start as the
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
- `docs/rfcs/` — the design. Start with
  [RFC 0001](docs/rfcs/0001-skill-engine-and-sandbox.md); its
  `## Resolved decisions` are the contract.
- [ARCHITECTURE.md](ARCHITECTURE.md) — every one of those decisions restated as
  a one-paragraph principle, which is the faster read.
