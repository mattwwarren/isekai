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
- **Renderer.** Not run. The implementation session had no reliable
  display-backed renderer, and a headless Godot cannot write movie frames (the
  dummy renderer crashes in the movie writer; see `CLAUDE.md`, Toolchain). No
  capture below was synthesised or mocked.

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

## Captures owed

None of these exist yet. Each must be a real renderer frame at its viewport,
smaller than the X screen, taken by the #1192 method (a temporary uncommitted boot
scene, an absolute `--write-movie` path, Xvfb larger than the viewport, `--touch`),
saved under `docs/playtests/2026-11-23-1194-touch-bottom-row/`.

- 844x390: exploring.
- 844x390: fight, hostile at the player's right by `Arena.TILE_PX` (32), turn
  controller enabled, `begin_battle`.
- 844x390: fight with page 2 shown, after a swipe or a tap on the pager.
- 844x390: fight with social open.
- 844x390: downed with 12 skills, keep row paged (pager target and marker
  visible), text lines under it.
- 844x390: exploring with the open list (middle placement).
- 667x375: the same five states, the open list showing the `beside_pad`
  placement.
- 576x390: downed with the keep row paged.
- 800x300: downed with the keep row paged (the short-viewport case).
- 1152x648: exploring, compared against `origin/main` at the same frame; 0
  differing pixels expected.
- 1152x648: downed with the keep row, compared against `origin/main`; 0
  differing pixels expected.

## Known risks the captures should look at

- The keep row's bottom edge (y 176 at zero insets) can reach about 5 px into a
  hostile one tile right (top y 171 at 844x390); main's keep row also covers the
  playfield. Out of scope for #1194, recorded so the frames can show it.
- At 576x390 only the keep status line is expected to fit under the circles.
