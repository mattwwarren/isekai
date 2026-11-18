# Touch status strip clears the pool panel — 2026-11-17

Ticket `#1184`. Closes the open defect in
`docs/playtests/2026-11-17-1166-touch-phone.md`: at 844x390 the turn status
strip ran under the pool panel. This is evidence for the operator's judgement,
not a decision.

## How it was captured

- **Revision.** `dev/1184` at `07a9cca3` (the code commits are `87b4d8f7` and
  `030a805b`; `07a9cca3` adds the disc-band test).
- **Renderer.** Godot 4.7.2, `--rendering-method gl_compatibility`, on the
  display `:0`. `--write-movie` took an absolute path with `--fixed-fps 30`,
  and 40 frames were counted on disk before one was kept. The 844x390 window
  came from a temporary `game/override.cfg`, deleted afterwards. Godot flags
  sat before the `--` separator; `--write-movie` placed after it is ignored.
- **Scene.** The shipped play driver, `res://tools/play/play_main.tscn --
  --port=7791 --touch --horde=1`, unmodified. No tracked file was edited.
- **Frame.** `f00000025` of the fight run: the fight is live, the HP row reads
  "100/100", and the strip reads "INCOMING STRIKE ×1  •  answer the tell  •
  fires: none". Frames 0 to 2 are pre-fight and carry no strip. Frame 39 of
  the same run shows the strip with HP 88/100, so the keep was chosen for the
  full-HP reading the ticket names.

## What the frame shows

Captured at 844x390. The pool panel spans x 16 to 240 (right edge 240) and
y 16 to 272, as in #1166.

- **Strip position.** Read off the frame, the strip spans about x 320 to 763
  and y 18 to 52. The layout arithmetic gives x 320.5 to 763.5, centred in the
  free span 256 to 828. The strip starts 80 px right of the panel's edge, so it
  no longer overlaps it.
- **Pad and grid.** The pad ring's top is near y 87, below the strip's bottom
  (52). The strip sits above the grid's top row, with no disc under it.
- **Text.** The whole line fits; nothing is clipped at this width.

The social menu open state and the 1152x648 and 2640x1080 placements are pinned
by `game/tests/test_touch_compact.gd`, not captured. The social-open capture
stays optional, as the plan allows.
