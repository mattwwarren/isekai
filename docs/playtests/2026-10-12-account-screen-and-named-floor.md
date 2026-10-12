# The account screen and the named floor — 2026-10-12

RFC 0010 B2 (`#535`): the account from above — one paragraph per world from the
people the Descent left behind — shown to each body once per rotation, in the
hub, on a plain screen in the run-event screen's style; and a floor's optional
`name` shown beside its number on every surface that says `Floor %d`.

Decisions this is evidence for: RFC 0010's D-ACCOUNT (proposed; ARCHITECTURE.md
entry pending #538), and D-CARD and D-LORE as they already stand (the account is
a screen, never a card, and gates nothing). This report is evidence, not the
contract.

## Setup

Captured on branch `dev/535` at `658f320`, on top of `origin/main` at `ddc0303`,
with Godot 4.7.2 stable. Offline runs: no oracle, no Postgres. Nothing held UDP
7777–7779; `--port=7778` anyway, to match the recent reports' command. The host
had no `xvfb-run`, so each capture ran on a private `Xvfb :97` display
(`DISPLAY=:97`), never `--headless`.

**Getting the account on screen.** Offline, a human launch holds the shipped
paragraph (the oracle's `SHIPPED_ACCOUNT`, Lore 0003's last three sentences) at
boot. The scripted capture is a suppressed launch (`play_main.gd` sets
`GameBootstrap.suppress_intro`), and a launch with nobody at the keys
auto-dismisses and holds nothing (R5). `play_driver.gd` takes an opt-in
`--account-frame=N`: from frame N, offline only, until it has asked once, it
lifts the auto-dismissal and holds the shipped paragraph. That is the first
offer, and the authority offers it on its next physics tick to a body standing
in floor zero's entry room. Frame 12 is before the schedule's first move (frame
30), so the body is still in the hub.

**Getting a name on screen.** An offline floor has no name; only the oracle
names floors, from rotation one (A3). `--floor-name=<text>` writes `name` onto
the loaded offline floor document while it has none, every frame, so a floor
rebuilt between the death beat and the game-over frame is named again. It is
capture-only: it writes the loaded document, never the oracle's. The default
downed schedule never reaches death (the 2026-09-24 report's Run C), so the run
carries `--downed-options=let_go`.

## The captures

Run A, the account screen:

```bash
godot --rendering-method gl_compatibility --path game res://tools/play/play_main.tscn \
  --write-movie <scratch-a>/f.png --fixed-fps 30 --quit-after 420 \
  -- --account-frame=12 --seed=1 --skip-intro --port=7778 --world=world-1
```

Run B, the named floor, reaching the death overlay and the game-over screen by
let-go:

```bash
godot --rendering-method gl_compatibility --path game res://tools/play/play_main.tscn \
  --write-movie <scratch-b>/f.png --fixed-fps 30 --quit-after 420 \
  -- "--floor-name=The Lantern Stair" --death-frame=60 --downed-options=let_go \
  --seed=1 --skip-intro --port=7778 --world=world-1
```

Baselines: each command again without `--account-frame=12` and without
`--floor-name=...`, into their own scratch directories.

Frames written (`ls <scratch>/f*.png | wc -l`): Run A 360, Run B 177, baseline A
360, baseline B 181. Each run quits at the driver's own report frame, before
`--quit-after`. Four frames are committed under
`docs/playtests/captures/2026-10-12-account-screen-and-named-floor/`.

Run A's log:

```
account: player:1 offered rotation 0 (state=open, auto=false)
PLAY_EVENTS total=0 verbs={  }
```

Baseline A's log (no `account:` line):

```
event: player:1 strike success
event: player:1 strike success
event: player:1 dodge success
event: player:1 observe success
event: player:1 dodge success
event: player:1 strike fail
event: player:1 jump success
PLAY_EVENTS total=7 verbs={ "strike/success": 2, "dodge/success": 2, "observe/success": 1, "strike/fail": 1, "jump/success": 1 }
```

Run B's log (baseline B's is the same three lines):

```
downed: player:1 downed by play:driver (downing #1)
panel_resolved: player:1 let_go success cost=0.0
death: player:1 killed by play:driver
PLAY_EVENTS total=0 verbs={  }
```

## What was observed

**1. The account screen, offered in the hub.** `account-f00000020.png`: the
title "What the people above say", the shipped paragraph, a Close button and the
hint "Press any key, or click, to close.", over the dimmed entry room. It is up
from recorded frame 12 (frame 11 is the bare room) to the end of the run, frame
359.

**2. The body is frozen while it is up.** `account-f00000090.png` is the same
screen 70 frames later. The schedule's presses (a move at 30, strikes at 85 and
105, a dodge at 125, an observe at 155, a jump at 305) all fall inside the
screen's window, and none of them is in Run A's log: zero events against
baseline A's seven. They go through `Input.action_press`, not input events, so
none of them is the "any press" that dismisses the screen — a scripted capture
cannot dismiss it, which is the point of the frozen-body evidence. Dismissal by
a key, a click and a touch is covered by `test_account_screen.gd`.

**3. Absent by default.** Baseline A, the same suppressed launch without the
flag, logs no `account:` line, and none of its frames 10 to 359 dims to the
screen's backdrop (the frames checked; the screen would be up from frame 12).

**4. The named floor on the death overlay.** `named-overlay-f00000080.png`:
"You died" over "floor 0 — The Lantern Stair", the overlay's own lowercase
label kept. The overlay is up from about frame 71 to 128. Baseline B's overlay
at frame 80 reads "floor 0" alone.

**5. The named floor on the game-over screen.** `named-gameover-f00000129.png`:
"Floor 0 — The Lantern Stair   •   Level 1   •   0 rebirth(s)". By the
2026-09-24 precedent (let-go, nothing kept, solo) the run ends there; it is up
from frame 129 to the end. Baseline B's game-over screen (from frame 135) reads
"Floor 0   •   Level 1   •   0 rebirth(s)", today's text exactly.

Run B reached both of the surfaces it was aimed at, so neither is listed below.

## Not captured

- **A live oracle hello.** The capture holds the shipped paragraph directly.
  The wire path — `47_hello_with_account.json` through `OracleLink.receive_frame`
  to `account_received` and a held paragraph — is covered by
  `test_oracle_link_account.gd`, `test_run_account.gd` and
  `test_game_bootstrap_account.gd`.
- **The hold behind other modals.** The screen waiting behind a level-up, a run
  event, the taunt card, the origin flow or a loan still owed, a downed body, the
  death beat or a loading floor is covered by `test_account_screen.gd`; this
  capture has none of them up at frame 12.
- **A remote owner.** The replicated entry, the guarded dismissal RPC, a spoofed
  one refused and a lost one re-arming after `REPLY_TICKS` physics ticks are
  covered by the `NetLoopback` cases in `test_run_account.gd`. This capture ran
  as the listen server only.
- **The build and run-event surfaces.** The scripted schedule never opens them;
  `test_floor_names.gd` covers both, named and unnamed.
- **A guest reconnect re-show.** Unverified: ENet assigns peer ids at connect, so
  a reconnecting guest is a new `actor_id` and is expected to be shown the
  paragraph again (pinned at the `actor_id` level by `test_run_account.gd`).

## What "once per rotation per body" means

From the operator's reply on `#535`, recorded here as behaviour, not as a
contract entry:

- The lifetime of the seen-memory is the game process. Nothing is persisted.
- Its key is `actor_id`: the host is always `player:1`, a guest is
  `player:<peer id>`.
- So it re-shows after an offline human relaunch (the same fixed paragraph
  again), after a connected relaunch, and for a guest with a new peer id
  (unverified). Persisting it is a separate ticket if the repeat is a nuisance.
- A dev-only edge: after the oracle's `turn <world> --reset` against a live
  connected host, the process keeps its old held rotation and seen-memory, so the
  reset world's early paragraphs are not shown until the rotation passes the old
  one — "a stale one is never re-shown".

## Stated limits

- **An auto-dismissed offline host offers its guests nothing.** An offline host
  whose own launch is auto-dismissed (`--skip-intro`, a tool-main capture, a bot
  that does not answer the screen) holds nothing at boot (R5), so a remote human
  guest of that host is not offered the shipped paragraph either. The connected
  path has no such corner: the hello's account is offered to every guest, and
  only the host's own body is auto-seen. Rare, and one boot-time condition to
  lift if it matters.
- **A late paragraph arrives on the next hello.** The account reaches the game
  only on a hello — a reconnect, a newly hosted actor, or the fresh hello a new
  run's `name_run` sends — so a connected player's paragraph for the newest turn
  may appear a run later. A guest joining mid-descent is not in the hub and is
  not offered the account that run.
- **`--floor-name=` is capture-only.** It names the loaded offline document so
  the surfaces can be seen; a real name comes only from the oracle.
