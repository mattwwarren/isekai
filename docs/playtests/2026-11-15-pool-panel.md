# Pool panel: the four pools as numbers — 2026-11-15

Ticket `#1082` (RFC 0018 H1, epic `#1073`, part of `#1042`). Scope: D-SELF,
D-NUMERIC, D-POOLHUE, D-TOKENS, D-PLAIN, D-RED as written in
[RFC 0018](../rfcs/0018-the-plain-screen.md). None of these is in
`ARCHITECTURE.md` yet (ticket C1); nothing here edits it.

## What changed

- `game/ui/pool_panel.gd`: persistent top-left panel, local body only. HP, Will,
  Mana, Body as labelled bars in their hues, with current/maximum integers.
  Mana or Body below zero shows its deficit and a named red line.
- `game/ui/pool_readout.gd`: pure static arithmetic and copy (integers, deficit,
  red line, hue and track lookup).
- `game/ui/ui_tokens.gd`: `PANEL_POOLS`, `POOL_BAR_HEIGHT`, `POOL_LABEL_WIDTH`,
  `POOL_NUMBER_WIDTH`.
- `game/actors/player_local_surfaces.gd`: `_attach_pool_panel()`, first in
  `attach_all()`. Hides the five over-body bars of the local body only.
- Tests: `test_pool_readout.gd` (12 cases), `test_pool_panel.gd` (16 cases),
  plus pins in `test_ui_tokens.gd` and `test_plain_words.gd`.
- `game/tests/fixtures/plain_words.json`: two stale `reward` baseline rows
  removed (`res://ui/level_up_screen.gd`, `res://run/run_state.gd`). Both
  already absent from the source on `main`; the sweep requires unlisting them.

## Gates run

- `scripts/game-tests.sh` (all suites): 3941 cases, 0 failures, exit 0.
- `scripts/game-tests.sh --reverse`: 3941 cases, 0 failures, exit 0.
- `scripts/ci-local.sh`: `PASS: game`, exit 0 (includes contract matrix and
  gameplay test).
- `scripts/loop-test.sh` (`LOOP_DB_NAME=isekai_loop_1082`, `ORACLE_PORT=8782`):
  exit 0.
- `gdformat` on changed files: clean. `gdlint` (both passes): clean.

## Captures

Godot 4.7.2, `--rendering-method gl_compatibility`, display `:0` (real X
display, not headless). Command shape:

    godot --rendering-method gl_compatibility --path game res://tools/play/play_main.tscn \
      --write-movie <abs>/f.png --fixed-fps 30 --quit-after <N> -- \
      --seed=1 --skip-intro --port=7778 --world=world-1 [--horde=4] [--touch]

Non-zero frame counts were confirmed for every run (120 to 240 frames). Frames
were taken from the last written frame. Phone viewports used a temporary
`game/override.cfg` (removed afterwards; `git status` shows none).

| File | Viewport | Scene | Read |
|---|---|---|---|
| `after-1152x648-idle.png` | 1152x648 | idle, desktop | Panel top-left, all four pools, integers and hues. Clear of the centre. |
| `after-1152x648-fight.png` | 1152x648 | fight, `--horde=4` | Player at HP 0 (downed) at this frame: panel reads `0/100`, no red line (HP floors at 0, D-RED). Downed panel and battle surface at bottom do not overlap the panel. |
| `after-1152x648-touch-fight.png` | 1152x648 | fight, `--touch --horde=4` | Panel clear of the D-pad, the action buttons and the turn status chip. |
| `after-2640x1080-touch-idle.png` | 2640x1080 | idle, touch | **BLOCKED:** the PNG header is 2640x1080, but the runtime viewport was 1920x1080; not acceptance evidence. |
| `after-2640x1080-touch-fight.png` | 2640x1080 | fight, touch | **BLOCKED:** the PNG header is 2640x1080, but the runtime viewport was 1920x1080; not acceptance evidence. |
| `after-844x390-touch-fight.png` | 844x390 | fight, touch (informational) | Panel overlaps the touch D-pad and the action buttons. See open item 2. |

Viewport note: under the 2640x1080 override the engine reported a 1920x1080
viewport. The panel's own position read back as (26.7, 26.7) at scale 1.67,
inside the viewport.

## Blocked follow-up

1. **2640x1080 visual acceptance is blocked.** The existing frames are not valid
   evidence because the engine rendered with a 1920x1080 runtime viewport and
   only wrote 2640x1080 PNG headers. A display-backed rerun was attempted with
   `Xvfb -screen 0 2640x1080x24`, but this environment cannot start Xvfb because
   `/tmp/.X11-unix` is owned by an inaccessible service user; no display-backed
   renderer is available here. The geometry test
   (`test_the_panel_is_clear_of_the_touch_surface_and_the_battle_bar`) passes,
   but it is not the visual proof the ticket asks for. Follow-up ticket required:
   rerun both 2640x1080 captures on a host with a display-backed 2640x1080 X
   server, verify the runtime viewport and PNG headers, then replace these two
   artifacts and this blocked note.
2. **844x390 overlaps the touch D-pad and action buttons.** Expected per the
   plan: the existing touch layout already runs off-screen at that size, and
   `game/ui/touch_controls.gd` is at the 1000-line gdlint cap, so this ticket
   does not touch it. Left as an informational frame for the operator to judge.

## Not in this change

- No change to `ARCHITECTURE.md`, no new `D-*` id, no change to
  `touch_controls.gd`, `actor.gd`, `player_screens.gd` or `player_actor.tscn`.
- Red-line wording is a candidate for the contract; proposed in the PR, not
  written as a `D-*` entry.
