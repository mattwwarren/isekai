# Reading a horde — 2026-09-28

RFC 0009 B4 (`#420`): hostiles of one archetype in one speed band, due at the
same tick, read as one entry on a new turn strip ("×12 Husks"), while every
member still telegraphs and lands its own strike. This capture puts the strip
on screen beside the battle panel's existing "INCOMING STRIKE ×N" line, which
still counts individual strikes.

Decisions this is evidence for: D-GROUP and D-PACE as RFC 0009 describes them.
Neither is in `ARCHITECTURE.md` yet. This report is evidence, not the contract.

## Setup

Branch `dev/420` at `bb6a82c`, on top of `origin/main` at `e77b8e0`. The branch
carries the B4 implementation and the `--horde=` driver flag below.

**Getting a horde on screen.** Every shipped floor spawns at most one hostile
per room (`game/floors/local/floor_0.json` has one `husk` in `room:1`), so no
floor puts a horde in front of the player. `play_driver.gd` now takes an
opt-in `--horde=N`. It spawns N `husk` hostiles at speed 1.0 in a ring 52px
from the driven player once that player exists
(`game/tools/play/play_driver.gd`, `_spawn_horde`). Without the flag, a
capture is unchanged. This was chosen over a scratch floor JSON because a ring
around the player puts every member in strike range on the first beat without
touching floor generation.

**Ports.** Nothing held UDP 7777–7779. Offline run, `--port=7778` anyway to
match the 2026-09-25 report's command. No oracle and no Postgres.

## The captures

Run A, twelve members:

```bash
godot --rendering-method gl_compatibility --path game \
  res://tools/play/play_main.tscn \
  --write-movie <scratch-a>/f.png --fixed-fps 30 --quit-after 420 \
  -- --horde=12 --seed=1 --skip-intro --port=7778 --world=world-1
```

Run B, four members: same command with `--horde=4` and `<scratch-b>`.

Each run wrote 360 frames (`ls <scratch>/f*.png | wc -l`). The driver quits at
its report frame (360), before `--quit-after`. Four frames are committed under
`docs/playtests/captures/2026-09-28-reading-a-horde/`.

Run A's event log:

```
event: enemy:horde:6 strike fail
event: enemy:horde:3 strike success
event: enemy:horde:9 strike success
event: enemy:horde:10 strike success
event: enemy:horde:1 strike success
event: enemy:horde:5 strike success
event: enemy:horde:7 strike success
event: enemy:horde:4 strike success
event: enemy:horde:8 strike success
downed: player:1 downed by enemy:horde:2 (downing #1)
event: enemy:horde:2 strike success
PLAY_EVENTS total=10 verbs={ "strike/fail": 1, "strike/success": 9 }
```

Run B's event log:

```
event: enemy:horde:3 strike success
event: enemy:horde:1 strike success
event: enemy:horde:2 strike fail
event: enemy:horde:0 strike success
event: player:1 strike success
event: enemy:horde:3 strike success
event: enemy:horde:1 strike success
event: enemy:horde:0 strike success
event: player:1 strike success
event: enemy:horde:3 strike success
event: enemy:horde:1 strike success
downed: player:1 downed by enemy:horde:0 (downing #1)
event: enemy:horde:0 strike success
PLAY_EVENTS total=12 verbs={ "strike/success": 11, "strike/fail": 1 }
```

## What was observed

**1. A horde reads as one row, and its strikes still land one by one.**
`horde12-f00000005.png` (run A, turn 1, before any decision): the strip at the
top of the screen reads "×13 Husks". The panel's status line reads "INCOMING
STRIKE ×12". The scripted `move_right` at frame 30 is the first decision. The
log then shows each member landing its own strike in clock order. The player is
downed by the tenth, and the two members still due after that do not land,
because the target is no longer targetable. Grouping did not merge or skip any
strike: every strike that landed came from its own body.

**2. The strip counts a body the player cannot see.** The thirteenth husk in
run A is `room:1`'s floor spawn, standing in the next room. It has the same
archetype and speed, and it is due at the same tick, so it shares the horde's
clock entry. B4 adopted "count = clock-entry membership, regardless of range"
(plan Adopted Assumptions; exercised by
`test_strip_counts_the_full_group_even_with_an_out_of_range_member`). On
screen, that rule counts a hostile that is off camera, in another room, and not
in this fight in any sense the player would recognise.

**3. The gap persists across decisions.** `horde4-f00000080.png` (run B, turn 2)
and `horde4-f00000100.png` (run B, turn 3): the strip reads "×5 Husks" on both
turns, while the panel reads "INCOMING STRIKE ×3". The five are three ring
members in range, `horde:2` (left of the player), and the off-screen `room:1`
husk. `horde:2` had already telegraphed at the player's starting spot, so it
swung in beat one and missed ("strike fail"). The player's first scripted step
to the right left it out of strike range, and it has not swung since. Two of the five never
act.

**4. The strip is hidden once the player is downed.**
`horde12-f00000036.png` (run A, just after the beat): the downed panel is up
and the strip is gone. A downed body is not targetable, so `is_combat_for` is
false. That is the same gate that hides the battle panel.

## Not captured

- **D-PACE playback.** `TurnBasedCombat` emits each beat's presentation
  interval from the fastest standing body through `TimelineClock.interval()`;
  the local turn strip uses that measured duration for its row playback fade.
  `test_beat_pacing.gd` checks the actual strip playback interval and the
  unchanged resolved event sequence. This capture does not include a faster
  body, so it does not show the differing visual duration on screen.
- **A second row.** Both runs have one archetype on the floor, so the strip
  never shows two rows. The two-row case is covered by
  `test_strip_matches_the_current_beats_groups`.
- **Remote clients.** `pending_strip_entries` reads authority-only state
  (`_turn_player`, `_pending_groups`), the same as `pending_attack_count`. A
  remote client's strip therefore stays empty, just as its panel always shows
  "INCOMING STRIKE ×0". This capture ran as the listen server only.

## Proposed, not decided

Observations 2 and 3 are the playtest the adopted assumption was waiting for.
Counting clock-entry membership makes the strip disagree with the panel's
incoming count on every beat where a same-kind body is out of reach, and
anywhere else on the floor counts as out of reach. One alternative is to fold
only the members whose `prepare_turn_attack` succeeded this beat, which would
make the strip and "INCOMING STRIKE ×N" agree. That is the operator's call. It
belongs in D-GROUP's `ARCHITECTURE.md` entry when that entry lands, not in this
report.
