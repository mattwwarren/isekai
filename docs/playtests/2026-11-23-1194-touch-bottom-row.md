# Phone landscape bottom row — 2026-11-23

Ticket `#1194`. The phone-landscape layout where `TouchTopRow.applies`: the 3-row
action grid becomes one row of up to four circles on the bottom margin, right of
the D-pad, with today's rows as pages (swipe the row or tap the pager target),
the D-pad's lowest button on the row's baseline, and the downed keep row as one
paged row under the status band. This note is evidence for the operator's
judgement, not a decision. It records what was checked by the headless suites and
lists the renderer captures that are still owed.

## Revision and method

- **Revision.** `dev/1194`, the commit that adds this file (the pushed head is
  the revision under test).
- **Method used.** Headless gdUnit4 suites only: `scripts/game-tests.sh`
  (`test_touch_pager`, `test_touch_bottom_row`, `test_downed_keep_row_mode`, and
  the re-derived `test_touch_top_row`, `test_touch_cluster`, `test_status_touch`,
  `test_status_list`, `test_downed_keep`). Their literals are written from the
  plan's arithmetic (scale, baseline, pager rects, keep capacities), not read back
  from the code.
- **Renderer.** The implementation session had no display-backed renderer. The
  orchestrator rendered the captures below afterwards, at `4111413b`.

## What the suites pin

- One scale for the pad, the D-pad and the circles at the four phone viewports
  with the 84 px guard: 844x390 is 83/160 (0.51875), 667x375 is 0.471875,
  640x360 is 0.425, 576x390 is 0.51875; 844x344, 844x340 and 800x300 sit at the
  `TouchTopRow.MIN_SCALE` floor.
- The circles' bottoms and the D-pad's lowest button bottom land on
  `vy - 84 - 40 s`; no circle meets the top row, the status band, the turn strip,
  the pager target, another circle, the screen centre, or a hostile one tile left,
  right or above.
- Paging reaches all twelve exploring actions, the fight's seven (six plus Hold),
  the five downed options then every payer entry, and the four social circles in
  the same slots with a Back target that returns to the page that held Social.
  Paging (swipe or pager tap) presses nothing and spends no turn.
- A tap commits on release as a replayed press under a synthetic touch index,
  held two physics ticks (Jump, Block and Dodge are tap-length presses outside a
  fight). Desktop and wide viewports keep press-on-touch-down.
- The keep row is one row of 36 px circles a hit margin under the status band,
  right of the stick zone; capacities 9, 7, 6, 5 unpaged and 8, 6, 6, 4 per page
  at the four named viewports (main's 8, 6, 6, 4 is the floor), 844x340 and
  800x300 page 4 and 3 per page, and every option is reachable by paging. It
  yields to the open list.
- The open list opens at `middle` at 844x390 and at the new `beside_pad` rung at
  667x375, 640x360 and 576x390.

## Captures

Rendered by the orchestrator at `4111413b`: Godot 4.7.2,
`--rendering-method gl_compatibility`, on `Xvfb :95 -screen 0 2048x1200x24`,
`--write-movie` with an absolute path at `--fixed-fps 30`, 90 frames per run.
Every frame is movie frame 60, copied unedited, and each PNG's size equals its
viewport, which is smaller than the X screen. The window size came from a
temporary `game/override.cfg`, and a temporary boot scene and capture driver
replaced `PlayDriver` (the #1192 method). `--touch` was passed after `--`. All
were deleted afterwards, and no tracked file was edited. Frames are in
`docs/playtests/captures/2026-11-23-1194-touch-bottom-row/`.

- **How each state was reached.**
  - **Base.** Three granted skills plus `StatusSupport.six_states`.
  - **Fight.** `TestSupport.make_combat_arena(arena, player, Arena.TILE_PX)`,
    `turn_controller.enabled`, then `begin_battle`.
  - **Page 2.** A real touch press and release on the pager target.
  - **Social.** Page 2, then a real tap on Social.
  - **Open list.** `status_strip().activate(StatusStrip.TARGET_MORE)`.
  - **Downed.** 12 skills, `RunSlots.store` with two held slots, then lethal
    damage.
- The camera zoom is 2.0, so the player's square sits at the screen centre.

What the frames show:

- **Explore and fight, 844x390 and 667x375.**
  - Every action circle centre is on one y: 254.1 at 844 and 243.8 at 667.
  - The D-pad's lowest button bottom equals the row baseline.
  - The pager target reads `› 1/3` when exploring and `› 1/2` in a fight. The
    exploring pages are Strike/Observe/Dodge/Block, Jump/Talk/Social/Build and
    Warp/Crouch/Sneak/Armed. The fight's page 2 is Jump/Social/Hold.
  - No circle meets the player, the screen centre, the top row, the status band
    or the turn strip.
  - A hostile one tile right clears the nearest circle: 16 px at 844, 4 px at
    667. At 844 the pager target sits 4 px under the hostile's square and cuts
    its selection ring.
  - The status line clips with an ellipsis. At 667 it reads "INCOMING STRIKE ×1
    •  answer the tell…".
- **Social, 844x390 and 667x375.**
  - The pager target reads `Back`, and Persuade/Intimidate/Deceive/Soothe sit
    in the same four slots.
  - The labels are wider than their circles. At 667, "Persuade", "Intimidate"
    and "Deceive" run into each other.
- **Downed keep, 844x390 and 667x375.**
  - The action row pages (`› 1/6`): Struggle/Aggress/Escape/Call out, then Let
    go, then the payer pages.
  - The keep row is full-size 72 px circles at y 104–176 under the band: eight
    at 844 with `› 1/2`, six at 667 with `› 1/2`. Its pager sits flush at the
    right screen edge.
  - The keep row overlaps the player's square by 5 px at 844 and 12.5 px at 667,
    and covers the player's floating pool bars.
  - With 12 skills, the top row's chips push a "Skills" label past the row's
    right edge, where it is cut.
- **Downed keep, 576x390.**
  - Four keep circles per page (`› 1/3`), one of which overlaps the player by
    5 px.
  - The downed action labels are wider than their circles and touch each other.
- **Downed keep, 800x300.**
  - The scale is at the 0.4074 floor, with three keep circles per page
    (`› 1/4`).
  - The D-pad's top overlaps the status band by 2 px.
  - The action labels run into each other.
- **Open list.**
  - At 844x390 (`middle`) the list runs from the band's bottom to y 294, above
    the gesture guard. All seven lines show, and it covers the player.
  - At 667x375 (`beside_pad`) the list runs y 86–193.5 and scrolls, and it
    covers the top 30 px of the player.
- **Desktop 1152x648, explore and downed keep, against `origin/main`
  (`b8225f5a`).**
  - The downed frame matches with 0 differing pixels.
  - The explore frame differs only inside a 52x52 box at the player sprite. A
    run of this PR against itself differs in the same box, so that is run-to-run
    sprite flicker. Everything outside it is identical.

## Findings for the operator

- #1194's layout holds at the four phone sizes: one bottom row, the D-pad on its
  baseline, and the middle clear in exploring and fights.
- These are follow-ups, and none is new in #1194:
  - Labels overflow small circles in the social and downed pages.
  - The downed keep row is full-size across the middle and overlaps the player.
  - The 800x300 D-pad touches the status band.
  - The cut "Skills" label.
