# Mist death — 2026-10-24

RFC 0013 B3 (`#801`): a hostile overkilled by its first hit dissolves to mist
instead of fading out. The authority decides once, at the killing blow, and
replicates one bool, `dissolves_to_mist`; every drawing peer plays the dissolve
off that bool. This capture puts a mist death and a plain death side by side
from the same seed.

Decision this is evidence for: D-OVERKILL as RFC 0013 describes it. The rule as
built is narrower than D-OVERKILL's wording (Divergence, below). This report is
evidence, not the contract.

## Setup

Captured on branch `dev/801` at `7f32d95`, on top of `origin/main` at
`7f9de4a`. The branch carries the B3 implementation and the opt-in
`--kill-enemy-overkill=` driver flag below.

**Getting a mist on screen.** The play driver's existing `--kill-enemy-frame=N`
kills the first `EnemySquare` it finds on frame N for `hp_max * 2.0`, which is
overkill 2.0: below the 3.0 threshold, so a plain fade. `play_driver.gd` now
takes `--kill-enemy-overkill=X` (default 2.0) and deals `hp_max * X`
(`game/tools/play/play_driver.gd`, `_kill_enemy`). The target is the room-one
hollow `enemy:room:1:0:0`. Nothing touches it before frame 60, so the kill is a
one-shot from full HP, which is the eligible case. The kill tail now covers the
longer mist span, so the driver reports at frame 123 either way.

**Ports.** Nothing held UDP 7777–7779. Offline run, `--port=7778` to match the
earlier reports' command. No oracle and no Postgres.

## The captures

Mist run (overkill 4.0):

```bash
godot --rendering-method gl_compatibility --path game \
  res://tools/play/play_main.tscn \
  --write-movie <scratch-mist>/f.png --fixed-fps 30 --quit-after 240 \
  -- --kill-enemy-frame=60 --kill-enemy-overkill=4 --seed=1 --skip-intro \
  --port=7778 --world=world-1
```

Control run (overkill 2.0): the same command with `--kill-enemy-overkill=2` and
`<scratch-control>`.

Each run wrote 123 frames (`ls <scratch>/f*.png | wc -l`). The driver quits at
its report frame, before `--quit-after`. Both logs are identical:

```
progress: gained 50 XP for defeating enemy:room:1:0:0
death: enemy:room:1:0:0 killed by play:driver
event: player:1 strike success
event: player:1 strike success
PLAY_EVENTS total=2 verbs={ "strike/success": 2 }
```

Three frames are committed under
`docs/playtests/captures/2026-10-24-mist-death/`.

## What was observed

**1. The overkilled body breaks into motes.** `mist-f00000062.png` (mist run,
the first frame drawn after the killing blow): the body flashes white from the
strike, and about ten pale-red square motes stand around it.
`mist-f00000066.png` (mid-dissolve): the motes have drifted up and out from the
body and shrunk, while the body underneath fades. By frame 70 the motes are a
few faint pixels.

**2. The plain death is unchanged.** `control-f00000063.png` (control run, the
matching frame): the body lurches and fades, with no motes.

**3. Only the span differs.** A pixel count over the target's screen region
shows the control body gone from frame 70 and the mist body gone from frame 76.
Six frames at 30 fps is 200 ms, the difference between `MIST_DISSOLVE_MS` (600)
and `NPC_DEATH_FADE_MS` (400). The two runs' logs, XP and death line match line
for line. The first frames after the blow are held by the hit-stop freeze, so
the visible fade is shorter than its nominal span in both runs, by the same
amount.

**4. Caveat: the target is at the edge of the frame.** The camera follows the
player, and the room-one hollow stands at the right edge of the 1152 px frame
with about half its body off screen. The motes that drift left are visible; the
ones that drift right are not. The dissolve is also subtle at this scale. The
motes are about 5 px at the start, and they fade with the body's own alpha as well as
shrinking. A reviewer judging how the effect reads should treat these frames as
a lower bound.

## Not captured

- **A remote client.** `test_networking_mist.gd` pins that a remote client reads
  the verdict, plays the dissolve, and never holds the overkill number. No
  two-instance capture was made; this one ran as the listen server only.
- **The never-mist cases on screen.** A boss, a persona-backed body, a hazard
  kill and a damaged body are covered by `test_mist_dissolve.gd`, not by frames.

## Divergence from D-OVERKILL's wording, for C1 (#805) to propose

The rule as built (settled in `#801`'s pre-flight resolutions) is narrower than
"an overkilled body dissolves to mist". A body mists only when all of these
hold:

- its killing blow was its first hit (HP before the blow equals `hp_max`);
- that blow's overkill is at or above `KillingBlow.MIST_OVERKILL_THRESHOLD`
  (3.0, one tuning constant, retuned at E1);
- it is an ordinary hostile `EnemySquare`. Floor five's bravest counts as one.
  The boss (`FloorSpawner.BOSS_ACTOR_ID`) does not, nor does a persona-backed
  body or a body killed by a hazard.

Players never mist. A finishing blow on a damaged body never mists, at any
overkill. The `death` frame is byte-identical for a mist and a plain death.
C1 should carry this narrowing into D-OVERKILL's `ARCHITECTURE.md` entry. This
report proposes it and does not record it.
