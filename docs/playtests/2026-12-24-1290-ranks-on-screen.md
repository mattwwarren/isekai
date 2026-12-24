# Ranks on screen: 2026-12-24

Tickets `#1290` and `#1314` (RFC 0021 B4). Renderer captures of how a heavy, a
rare and a unique read before a fight, and of what observe says their points
bought. They are evidence for the operator's judgement, not a decision. The words
are proposed (`docs/glossary.md`, "Ranks and builds").

The first set, for `#1290`, showed the screen's own panels hiding observe's lines
and one rank word. `#1314` moved the words. Its review then found the line to a
moved stack ending on the rank word written across the body, and a stack going off
to the side when it could have gone straight up. Every frame here was taken again
after those were fixed.

## The input

[floor-input.json](captures/2026-12-24-1290-ranks-on-screen/floor-input.json) is
floor 7 of `world-1` at seed 3, rotation 0, exactly as the oracle's own builder
made it with recorded personas. Points and stat blocks were passed as arguments;
no setting or live flag was changed. Run from `oracle/`:

```
uv run python -c '
import json, pathlib
from isekai_oracle.contract.validate import check_document, round_trip
from isekai_oracle.floors.document import build_floor_document
from isekai_oracle.floors.persona_source import RecordedPersonaSource
floor = build_floor_document("world-1", 7, 3, persona_source=RecordedPersonaSource(), rotation=0, stat_blocks=True, floor_points=True)
document = round_trip("floor", floor.model_dump(mode="json", by_alias=True, exclude_none=False))
print(check_document("floor", document))
pathlib.Path("../docs/playtests/captures/2026-12-24-1290-ranks-on-screen/floor-input.json").write_text(json.dumps(document, indent=2, ensure_ascii=False) + "\n")
'
```

Both oracle validators accepted it, and the capture tool validates it again in
the game before it builds. Seeds were searched in order from 1 on floors 4, 6, 7,
8 and 9 for a document with all four kinds of encounter and a big blow on a
ranked body. The four used:

- `encounter:7:5`: four grunts.
- `encounter:7:2`: two heavies, on the stairs room's centre.
- `encounter:7:1`: a rare and three grunts.
- `encounter:7:0`: the unique, Marrow (`big_blow`, `might`, `speed`), and four
  grunts.

[heavies-input.json](captures/2026-12-24-1290-ranks-on-screen/heavies-input.json)
is floor 4 at the same seed, from the same command with `4` for `7` and its own
file name. It was built a second time for `#1314` and came out byte for byte the
same. One encounter of it is used:

- `encounter:4:2`: two heavies and two grunts, where the spawner stands them. The
  one observed has a weakness, a lean and two spends, so it shows all three lines.

## How it was captured

- **Revision.** `dev/1314` at `db66f549`, Godot 4.7.2, on a desktop display.
- **Tool.** `game/tools/rank_capture/`, a scripted arena: the real arena, floor
  builder, spawner, turn clock and player surfaces, without the bootstrap or an
  oracle.
- **Command.** One run a frame:
  `godot --rendering-method gl_compatibility --disable-vsync --path game res://tools/rank_capture/rank_capture.tscn --resolution 1152x648 --write-movie <absolute-dir>/f.png --fixed-fps 30 --quit-after 120 -- --doc=<absolute path to the input> --encounter=<id> --shot=<shot>`
- **Shots.** `stand` for grunts, heavy, rare and `heavies-grunts`; `target`,
  `observe` and `big-blow` for the unique; `observe` for `heavies-observe`. Every
  `observe` run logged `observed=true`. `touch-two-heavies` is `stand` with
  `--angle=0` on `encounter:4:2`.
- **Level and above.** `--angle` is where the player stands round the observed
  body, at the shot's own distance. For the heavies, `0` for `-level` and `90` for
  `-above`. The unique's room has no floor at that distance at exactly `0`, nor
  between `58` and `122`, so its frames use the nearest angles that fit: `1`, which
  is level, and `57`, which puts it above and to the left.
- **The camera** is the game's own. No spot was chosen to keep a word clear of a
  panel; the first set's `--angle=160` for the heavies is gone.
- **Touch.** The same with `--resolution 844x390` and `--touch` at the end, and a
  temporary `game/override.cfg` setting the viewport to 844x390, deleted after
  the runs. Without it the movie writer keeps 1152x648 and stretches the frame.
- **`--disable-vsync`** because a covered window was slowed to about a frame a
  second. It changes no simulated time under `--fixed-fps`.
- **Frames.** Every run wrote 120. The ones kept are movie frame 28, and 40 for
  `observe`, copied unedited.

**What was scripted.** Which room, where the player stands, and the one observe
press, which goes through the player's real action request. The big blow's tell
was not set by the script: the unique prepared it itself.

## What the frames show

### Observe

In all twelve observe frames every line of words is whole and outside every panel,
and no line or dot is on a rank word. A stack that still stands over its body has
no line.

- **The unique** ([desktop](captures/2026-12-24-1290-ranks-on-screen/desktop-observe.png),
  [touch](captures/2026-12-24-1290-ranks-on-screen/touch-observe.png)), low on the
  screen: "crushing, strong, fast" over "leans to dodge", straight over "Unique"
  with no line. On desktop the lines sit a few px left of the body's centre, clear of
  the player's own square.
- **Level** ([desktop](captures/2026-12-24-1290-ranks-on-screen/desktop-observe-level.png),
  [touch](captures/2026-12-24-1290-ranks-on-screen/touch-observe-level.png)): on desktop
  straight over "Unique" with no line. On touch the panels hide that room, so the
  lines are up and to the right, and the line comes in to the body's top right,
  clear of "Unique".
- **Above** ([desktop](captures/2026-12-24-1290-ranks-on-screen/desktop-observe-above.png),
  [touch](captures/2026-12-24-1290-ranks-on-screen/touch-observe-above.png)): the
  lines are right of the body, below "Unique". The first letter touches the corner
  of a grunt's big blow diamond and is still readable.
- **A heavy with three lines** ([desktop](captures/2026-12-24-1290-ranks-on-screen/desktop-heavies-observe.png),
  [touch](captures/2026-12-24-1290-ranks-on-screen/touch-heavies-observe.png)):
  "strong, crushing", "leans to block" and "weak to chill", up and to the left with
  a line. On touch the two "Heavy" words stand side by side, each over its own
  body's bars, with so little room between them that they can be read as one,
  "HeavyHeavy". The line passes under both.
- **The same, level** ([desktop](captures/2026-12-24-1290-ranks-on-screen/desktop-heavies-observe-level.png),
  [touch](captures/2026-12-24-1290-ranks-on-screen/touch-heavies-observe-level.png)):
  on desktop straight over "Heavy" with no line. On touch the only near place is
  under the grunt below; the line crosses that grunt and ends on the heavy under
  its "Heavy".
- **The same, above** ([desktop](captures/2026-12-24-1290-ranks-on-screen/desktop-heavies-observe-above.png),
  [touch](captures/2026-12-24-1290-ranks-on-screen/touch-heavies-observe-above.png)):
  on desktop straight over "Heavy" with no line. Touch is the hardest case: the
  heavy itself is behind the pool row and status line. The three lines are readable
  beside them, and the line to the body goes under the status line with its dot.

**Two positions compared, not kept here.** The same desktop `observe` of the unique
with `--angle=-21.8 --gap=83.7`, the body 100 px left of the player and 40 px below,
and with `--angle=-52.3 --gap=75.8`, 61 and 79 px. In both the words stand over
"Unique" and nothing is drawn to tie them.

### Rank words

- **Grunts** ([desktop](captures/2026-12-24-1290-ranks-on-screen/desktop-grunts.png),
  [touch](captures/2026-12-24-1290-ranks-on-screen/touch-grunts.png)): no word and
  the plain size.
- **Two heavies and two grunts** ([desktop](captures/2026-12-24-1290-ranks-on-screen/desktop-heavies-grunts.png),
  [touch](captures/2026-12-24-1290-ranks-on-screen/touch-heavies-grunts.png)): on
  desktop one "Heavy" is over its body's bars and the other at its body's outer
  corner, neither beside a grunt. **On touch both words are mostly hidden**: the
  player stands below, both heavies are behind the pool row and status line, and
  their words are on them. Nothing misnames a grunt, but nothing names the heavies
  either.
- **The same two heavies, both named** ([touch](captures/2026-12-24-1290-ranks-on-screen/touch-two-heavies.png)):
  the player stands level with them. One "Heavy" is off its body's lower left corner
  and the other on its body.
- **Heavy** ([desktop](captures/2026-12-24-1290-ranks-on-screen/desktop-heavy.png),
  [touch](captures/2026-12-24-1290-ranks-on-screen/touch-heavy.png)): one word at
  each outer corner on desktop. On touch the action row has the right one's corner,
  so its word is on the body.
- **Rare** ([desktop](captures/2026-12-24-1290-ranks-on-screen/desktop-rare.png),
  [touch](captures/2026-12-24-1290-ranks-on-screen/touch-rare.png)): over the bars
  on desktop, on the body on touch.
- **Unique** ([desktop](captures/2026-12-24-1290-ranks-on-screen/desktop-unique.png),
  [touch](captures/2026-12-24-1290-ranks-on-screen/touch-unique.png)): the target
  ring stands outside the larger body, and the battle bar reads "target: Marrow".
  The touch status line names no target, as for every other body. The player stands
  over the bars, so the word is on the body.
- **Big blow** ([desktop](captures/2026-12-24-1290-ranks-on-screen/desktop-big-blow.png),
  [touch](captures/2026-12-24-1290-ranks-on-screen/touch-big-blow.png)): the diamond
  goes round the larger body, and the word is inside it, on the body.

## Beside a clash word

Run at `c08fd84f`, on frames that are not kept here, and not run again: no `observe`
is pressed in them, and where a rank word goes has not changed since. The command is the one
above with `--shot=clash`, which presses a real strike on the ranked body at physics
frame 30. The words are on screen from about movie frame 19 to 40. Frame 28 of every run
was looked at, and frame 45 of each run whose rank word was hidden at 28:

- `--encounter=encounter:7:0 --shot=clash --angle=90 --gap=40`, and again with
  `--gap=55`: the unique, struck from straight below.
- `--encounter=encounter:7:1 --shot=clash --angle=30 --gap=40`: the rare, struck from
  its lower right.
- `--encounter=encounter:7:0 --shot=clash --angle=-60 --gap=40 --touch`: the unique,
  struck from above, on touch only.

The first three were run on desktop and touch.

**What was scripted.** Where the player stands, the strike press, and the run seed,
which the tool moves to the first one that draws a counter. The odds, the draw, the
rung it cost and the enemies' own blows are the game's.

- **The rank word gives way more often than before `#1314`.** A word over the bars is
  where the body's own "Countered" rises. In all three desktop runs the rank word was
  hidden at frame 28 and back over the bars at frame 45. At the corner it used to
  stay up from the rare's side. The rule that hides it is `#1290`'s and is unchanged.
- **Touch.** From below, "Backlash" crossed "Unique" on the body and hid it at frame
  28; it was back at 45. On the rare and from above, the word stayed up.
- **The bars.** "Countered" crosses the bars, as it does over any body (`#1222`).
- **Touch panels.** From below or level the pool row and status line still hide most
  of "Countered". From above it is whole and "Backlash" is hidden.

## What they do not show

- "Dodged", "Blocked" and the lower rungs beside a rank word. They are placed by the
  same code as the two seen.
- A break banner with the unique's name.
- Bodies walking.
- A second player's screen. `test_word_placement.gd` checks that another player's
  observe puts no words on this one.

`test_word_placement.gd`, `test_rank_look.gd`, `test_observe_weakness.gd` and
`test_rank_spawns.gd` cover the rules behind these, and the walk through every door
and corridor.

## Findings

- **Fixed: the screen's own panels hid the words** (`#1314`). On a phone the pool row
  and the status line hide what is more than about 35 px above the player, and on
  desktop the battle bar covered "Unique". Observe's lines now go to the nearest place
  clear of the panels, the bodies and the other words, and a rank word takes the first
  clear one of its lower right corner, lower left corner, over its bars, and on its
  body.
- **Fixed: a heavy's word read as a grunt's** (`#1314`). At the lower right corner one
  heavy's word sat under a grunt and the other's on one.
- **Fixed during these captures** (`#1314`). The first `desktop-unique` frame had
  "Rare" straight under a grunt at the edge of the screen. A rare's or unique's corner
  is just far enough down to clear the grunt beside it. The room under another body now
  counts as that body's.
- **Fixed earlier** (`#1290`). The word first stood centred under the body, on the
  grunt below; and a blow's word could print across the rank word.

## Remaining limits

- The panels still cover the bodies themselves. A rank word with no clear place goes on
  its own body unchecked, so it is hidden with it (`touch-heavies-grunts`).
- With no place clear of everything, observe's lines keep out of the panels only, and
  may print across a body. With none clear of the panels either, they stay over the
  body, behind whatever is there.
- The line to the body can cross other bodies and bars, and another body's rank word
  when there is no way round it. It never crosses its own body's rank word; if it
  cannot reach the body without doing so, none is drawn. It ends under a panel when
  the body is under one.
- Two rank words may stand with almost no room between them (`touch-heavies-observe`).
- Nothing holds a word to its last place, so it can jump while bodies or the camera move.
- Observe's lines do not avoid damage and clash words, the big blow's diamond, the break
  banner or the teach prompt. Neither kind of word avoids the desktop downed panel, which
  stands taller than the battle bar.
- Only a body with a spend line has its lines moved. One without keeps the old place.
- Touch is a phone's logical size, 844x390, not a capture from a device.
