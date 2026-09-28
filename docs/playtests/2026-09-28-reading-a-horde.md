# Reading a horde — 2026-09-28

RFC 0009 B4 (`#420`): hostiles of one archetype in one speed band, due at the
same tick, read as one entry on a new turn strip ("×12 Husks"), while every
member still telegraphs and lands its own strike. This capture puts the strip
on screen beside the battle panel's existing "INCOMING STRIKE ×N" line, which
still counts individual strikes.

Decisions this is evidence for: D-GROUP and D-PACE as RFC 0009 describes them.
Neither is in `ARCHITECTURE.md` yet. This report is evidence, not the contract.

## Setup

First captured on branch `dev/420` at `bb6a82c`, on top of `origin/main` at
`e77b8e0`. That capture found the strip's count disagreeing with the panel
(Decided, below). Recaptured after the fix on `dev/420` at `8cd7a23`, which
merges `origin/main` at `a7318fe` (B3's ticks, #436). The frames and logs below
come from the recapture. The branch carries the B4 implementation and the
`--horde=` driver flag below.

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
event: player:1 strike fail
event: enemy:horde:3 strike success
event: enemy:horde:1 strike success
downed: player:1 downed by enemy:horde:0 (downing #1)
event: enemy:horde:0 strike success
PLAY_EVENTS total=12 verbs={ "strike/success": 10, "strike/fail": 2 }
```

The player's second strike (ninth line) is not stable between runs of the same
command on the same commit. Two further run-B captures at `8cd7a23` logged it
once as `success` and once as `fail`, and every other line matched. The first
capture logged `success`. The strip reads state and never writes it, so the
count fix cannot move this line. Observation 5 below covers it.

## What was observed

**1. A horde reads as one row, and its strikes still land one by one.**
`horde12-f00000005.png` (run A, turn 1, before any decision): the strip at the
top of the screen reads "×12 Husks", and the panel's status line reads "INCOMING
STRIKE ×12". The scripted `move_right` at frame 30 is the first decision. The
log then shows each member landing its own strike in clock order. The player is
downed by the tenth, and the two members still due after that do not land,
because the target is no longer targetable. Grouping did not merge or skip any
strike: every strike that landed came from its own body.

**2. The strip no longer counts a body the player cannot see.** Run A has a
thirteenth husk: `room:1`'s floor spawn, standing in the next room. It has the
same archetype and speed, and it is due at the same tick, so it still shares the
horde's clock entry. The first capture counted it, and the strip read "×13
Husks" against the panel's "×12". The strip now counts only members in strike
range (Decided, below), so that husk is left out. It still acts as it did
before; it just is not shown as incoming.

**3. The strip and the panel agree across decisions.** `horde4-f00000080.png`
(run B, turn 2) and `horde4-f00000100.png` (run B, turn 3): the strip reads "×3
Husks" on both turns, and the panel reads "INCOMING STRIKE ×3". Before the fix
the strip read "×5 Husks" here. The two extra were `horde:2`, which the
player's first scripted step to the right left out of strike range, and the
off-screen `room:1` husk. Neither has swung since, and neither is counted now.

**4. The strip is hidden once the player is downed.**
`horde12-f00000036.png` (run A, just after the beat): the downed panel is up
and the strip is gone. A downed body is not targetable, so `is_combat_for` is
false. That is the same gate that hides the battle panel.

**5. Replays of one seed are not identical under capture.** See the note under
run B's log. The same `--seed=1` command, on the same commit, landed the
player's second strike in one run and missed it in another. D-WALL says a run
is a pure function of its seed. This report does not find the cause. Hit
resolution, the driver's frame-timed script, or a remaining wall-clock
dependency are all candidates. It is recorded here as evidence for a follow-up,
not diagnosed.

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

## Decided

The first capture was the playtest B4's adopted assumption ("count = clock-entry
membership, regardless of range") was waiting for. It showed the strip
disagreeing with the panel's incoming count on every beat where a body of the
same kind was out of reach. Anywhere else on the floor counts as out of reach.
The report proposed counting only members whose `prepare_turn_attack` succeeded
this beat and left the choice to the operator.

The operator decided it on `#420` (2026-09-28): the turn strip's `×N` counts the
members that will strike this beat, meaning the members of the clock entry that
are in strike range. It is not the group's whole membership. Out-of-range
members still act as they do today but are not counted as incoming. A group with
no member in range shows no incoming count. This reverses the adopted
assumption.

`TurnBasedCombat.pending_strip_entries` now counts each group's members that
also prepared a tell into `_pending_attacks`. That is the same set "INCOMING
STRIKE ×N" counts, so the two cannot drift apart. It drops a group whose
in-range count is zero rather than showing "×0". Tests:
`test_strip_excludes_an_out_of_range_member_from_its_count`,
`test_strip_omits_a_group_with_no_member_in_range`,
`test_strip_shows_no_rows_when_no_member_is_in_range`, and the strip assertion in
`test_a_member_out_of_strike_range_does_not_act_as_part_of_the_group`.
Observations 1–3 above are the recapture. This belongs in D-GROUP's
`ARCHITECTURE.md` entry when that entry lands, not in this report.
