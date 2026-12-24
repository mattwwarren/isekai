# Ranks on screen: 2026-12-24

Ticket `#1290` (RFC 0021 B4). Renderer captures of how a heavy, a rare and a
unique read before a fight, and of what observe says their points bought. They
are evidence for the operator's judgement, not a decision. The words are
proposed (`docs/glossary.md`, "Ranks and builds").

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

## How it was captured

- **Revision.** `dev/1290` at `e9b22fbd`, Godot 4.7.2, on a desktop display.
  The code that places observe's lines was split up afterwards; the desktop observe
  frame was taken again from that code and is identical, pixel for pixel.
- **Tool.** `game/tools/rank_capture/`, a scripted arena: the real arena, floor
  builder, spawner, turn clock and player surfaces, without the bootstrap or an
  oracle.
- **Command.** One run a frame:
  `godot --rendering-method gl_compatibility --disable-vsync --path game res://tools/rank_capture/rank_capture.tscn --resolution 1152x648 --write-movie <absolute-dir>/f.png --fixed-fps 30 --quit-after 120 -- --doc=<absolute path to floor-input.json> --encounter=<id> --shot=<shot>`
- **Shots.** `stand` for grunts, heavy (with `--angle=160`) and rare; `target`,
  `observe` and `big-blow` for the unique.
- **Touch.** The same with `--resolution 844x390` and `--touch` at the end, and a
  temporary `game/override.cfg` setting the viewport to 844x390, deleted after
  the runs. Without it the movie writer keeps 1152x648 and stretches the frame.
  It is a phone's logical size, not a capture from a device.
- **`--disable-vsync`** because a covered window was slowed to about a frame a
  second. It changes no simulated time under `--fixed-fps`.
- **Frames.** Every run wrote 120. The ones kept are movie frame 28, and 40 for
  `observe`, copied unedited.

**What was scripted.** Which room, where the player stands, and the one observe
press, which goes through the player's real action request. The big blow's tell
was not set by the script: the unique prepared it itself.

## What the frames show

- **Grunts** ([desktop](captures/2026-12-24-1290-ranks-on-screen/desktop-grunts.png),
  [touch](captures/2026-12-24-1290-ranks-on-screen/touch-grunts.png)): no word and
  the plain size.
- **Heavy** ([desktop](captures/2026-12-24-1290-ranks-on-screen/desktop-heavy.png),
  [touch](captures/2026-12-24-1290-ranks-on-screen/touch-heavy.png)): two larger
  bodies, each with "Heavy". They stand on the stairs marker, so the first word
  crosses its lowest step. It is still readable.
- **Rare** ([desktop](captures/2026-12-24-1290-ranks-on-screen/desktop-rare.png),
  [touch](captures/2026-12-24-1290-ranks-on-screen/touch-rare.png)): "Rare" beside
  the grunt below it, not on it.
- **Unique** ([desktop](captures/2026-12-24-1290-ranks-on-screen/desktop-unique.png),
  [touch](captures/2026-12-24-1290-ranks-on-screen/touch-unique.png)): the target
  ring stands outside the larger body, and the battle bar reads "target: Marrow".
  The touch status line names no target, as for every other body.
- **Observe** ([desktop](captures/2026-12-24-1290-ranks-on-screen/desktop-observe.png),
  [touch](captures/2026-12-24-1290-ranks-on-screen/touch-observe.png)): "crushing,
  strong, fast" over "leans to dodge", both clear of the bars. The end of the
  longer line touches the player. On desktop the battle bar covers "Unique".
- **Big blow** ([desktop](captures/2026-12-24-1290-ranks-on-screen/desktop-big-blow.png),
  [touch](captures/2026-12-24-1290-ranks-on-screen/touch-big-blow.png)): the diamond
  goes round the larger body and the word is clear of it.

## What they do not show

- A clash word beside a rank word. No strike was exchanged by the player.
- "weak to ..." in the same stack: this unique has no weakness.
- A break banner with the unique's name.
- Bodies walking. The rank word moves with its body, so in a fight it can cross
  another body or the player.

`test_rank_look.gd`, `test_observe_weakness.gd` and `test_rank_spawns.gd` cover
the rules behind these, and the walk through every door and corridor.

## Findings

- **Fixed before these frames.** The word first stood centred under the body.
  Encounters spawn a tile apart, so "Rare" printed on the grunt below and seemed
  to name it. It now starts at the body's lower right corner.
- **Left as is: the screen's own panels cover the world.** On a phone the pool row
  and the status line hide what is more than about 35 px above the player, and the
  action row hides part of the lower right. An observed body level with the player
  or above therefore has its bars and its spend line behind them. The touch
  observe frame was taken from above the body for that reason, and `--angle=160`
  keeps the heavies' words off the action row. On desktop the turn list can cover
  the same lines near the top.
