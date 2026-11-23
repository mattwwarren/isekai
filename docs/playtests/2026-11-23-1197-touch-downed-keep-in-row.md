# Phone downed: keep choices in the bottom row — 2026-11-23

Ticket `#1197`. On a phone (`TouchTopRow.applies`) a downed body's keep choices
are pages of the one bottom row that `#1194` built, in the action row's own
slots and at its circle size, behind the one pager target. The separate keep
pager and the row-mode keep placement under the status band are retired, and the
keep status, the price and the last result are one clipped line in the status
band. This note is evidence for the operator's judgement, not a decision. It
records what the headless suites check and what the orchestrator's renderer
captures show.

## Revision and method

- **Revision.** `dev/1197`, the commit that adds this file (the pushed head is
  the revision under test).
- **Method used.** Headless gdUnit4 suites only, through `scripts/game-tests.sh`:
  `test_touch_pager`, `test_downed_keep_row_mode` (rewritten),
  `test_touch_bottom_row`, `test_downed_keep`, `test_touch_downed_result`, and
  the unchanged `test_downed_keep_touch`, `test_status_touch`,
  `test_touch_top_row` and `test_bespoke_surface_tokens`. Their literals come
  from the plan's arithmetic (row centre y `vy - 84 - 100 s`, radius `60 s`, row
  step `144 s`, page counts), not read back from the code.
- **Renderer.** The implementation session had no display-backed renderer, so no
  capture was rendered and none was synthesised. The orchestrator rendered them
  afterwards. See `Captures`.

## Page order (decision recorded in the plan)

- The row's pages run: the downed options, then the keep group, then the payers,
  four to a page (`TouchPager.PAGE_SIZE`). Let go is the last option, so its keep
  choices are one forward step or one swipe back from it, and who pays comes
  after.
- Keep pages exist only while `DownedKeepRow.entries()` is non-empty (the row is
  shown). A hidden row gives today's pages exactly (options, then payers).
- 12 skills on two held slots (buy hidden) is 2 + 3 + 4 = 9 pages (`› 1/9` on
  page 0). The keep group is pages 2-4 and the payers (12 skills, the ceiling
  and the scar) are pages 5-8.
- There is one marker: the pager target's `p/N` counts every page of the row. A
  keep page is recognised by its circles and by the band line leading with
  `keeping: ...`. A group-tagged marker is out of scope, since widening the 44 px
  target would change `TouchBottomRow.scale_for` for every phone layout.

## Status band text (decision recorded in the plan)

- Nothing is drawn between the status band and the row while downed:
  `TouchKeepLayout.text_blocks` and `TouchDownedResult.block` return nothing in
  row mode.
- `TouchKeepLayout.band_line(row, result, keep_page)` joins the non-empty parts
  of the keep status, the price line and the last result with `TurnStatus.SEP`.
  On a keep page the order is status, price, result. On any other page it is
  result, status, price. A shown row with no circles still adds its
  `keeping nothing`.
- `TouchBottomRow.band_block` fits that line with the `#1190`/`#1192` ladder
  (`TouchLayout.status_avail`, `status_text`, `status_rect`, then `status_text`
  against the rect) at `TouchControls.LABEL_FONT_SIZE`. It clips with an ellipsis
  and never wraps. `draw_band` draws it as the turn status line is drawn. A
  downed body is never in combat, so the turn line never shares the band with it.
- No new user-facing string: the parts are `DownedKeepRow.status_line`,
  `RunSlots.PRICE_LINE` and `DownedResult.line`.

## What the suites pin

- At 844x390, 667x375, 640x360, 576x390, 800x300, 844x344 and 844x340 with the
  84 px guard, at 844x390 and 576x390 with the guard off, and at 844x390 with
  47 px side insets:
  - every option, keep entry and payer entry is reached exactly once, in order,
    over the 9 pages;
  - every action, keep and payer circle on every page has one centre y and the
    action circles' radius, with its top on the row's circle top;
  - each keep circle is the row's slot (`TouchLayout.button_center`), is hit by
    `TouchKeepLayout.entry_at` and claimed by `TouchStatusTap`, and misses the
    action pager target, the stick zone and the player's square;
  - the band line's rect is inside `TouchTopRow.band_rect` and touches no control
    circle;
  - a real touch press then release on a keep circle toggles it through
    `DownedKeepRow.toggle` on release, not on press, and the status reads
    `keeping: <name>`.
- A swipe that starts on a keep circle pages and toggles nothing, and pager
  taps step through the keep group and wrap. Paging submits nothing and spends no
  turn (D-TURN).
- `TouchBottomRow.pager_targets` lists one target. On the first keep page it
  reads page 2 of 9.
- Option N is still the Nth downed option (D-INPUT).
- The keep circles stay while the pool panel's open list is up, clear of the
  list's rect, and keep their input. The open list no longer hides them.
- Standing up returns the row to page 0 with no keep pages. Dropping skills
  while on a payer page clamps the page index and submits nothing.
- Within the hit margin, the nearest keep circle wins, as for the action circles.
- Desktop (1152x648) is unchanged: one page, the keep circles at the
  `TouchKeepLayout.center` literals (92,44), (164,44), (92,116), text blocks from
  y 156, and no band line.

## Keep labels after #1196

#1196 is merged into this branch. Keep circle labels pass through its
`TouchLabelFit` limit (`fit_label`). `TouchKeepLayout.label`'s 5-character
`NAME_CHARS` cut still runs first, as it does on main. Desktop has to stay
pixel-identical, so it keeps the cut.

## Captures

The orchestrator rendered these at `5827e2bd`. The method is the `#1194` one:

- Godot 4.7.2 with `--rendering-method gl_compatibility`, under
  `Xvfb :95 -screen 0 2048x1200x24`.
- `--write-movie` with an absolute path, at `--fixed-fps 30`, for 90 frames per
  run. Each frame is movie frame 60, copied unedited.
- `--touch` passed after `--`.
- A temporary `override.cfg`, boot scene and capture driver, all deleted
  afterwards.
- Each PNG is the size of its viewport.
- Frames are in
  `docs/playtests/captures/2026-11-23-1197-touch-downed-keep-in-row/`.

The downed state is the same in every frame:

- 12 skills plus `six_states`.
- Two held slots on a started run, with buy hidden.
- Lethal damage, so the body is downed (`is_downed=true`).
- Camera zoom 2.0.

A keep page is reached by real touch taps on the pager target (`1/9`, then
`2/9`, then `3/9`), then one real tap on the first keep circle.

What the frames show:

- **Same row as the actions.**
  - Keep circles have the action circles' centre y and radius at every phone
    size:
    - 254.13 and 31.125 at 844x390 and 576x390;
    - 243.81 and 28.31 at 667x375;
    - 175.26 and 24.44 at 800x300.
  - They sit in the action row's four slots.
  - There is one pager target. It reads `› 3/9` on the keep page and `› 1/9`
    on the action page.
- **Nothing between the band and the row.**
  - `text_blocks` and `TouchDownedResult.block` return nothing.
  - A pixel scan of the strip from the band's bottom (y 86) to the circle top
    finds no text. The only light pixels in it are the D-pad's ring and arrows.
- **Band line.**
  - It reads `keeping: Skill 00` on the keep page and `keeping nothing` on the
    action page.
  - It sits inside the band rect (y 52 to 86) at every size and does not need
    to ellipsize.
  - It touches no circle and no pager.
- **Keep labels.**
  - Every label is within its circle's inner width.
  - The labels are 16 px: `1 Skil` (38 px wide) on the toggled circle, and
    `Skill` (31 px) on the others.
- **Player.**
  - No circle or pager overlaps the player's square. The closest is 4.0 px, at
    576x390.
  - The player's own floating pool bars are hidden for the local body. The
    nearest visible bar is at least 88.7 px from any circle.
- **Top row.** No top-row control ends past the row's right edge at any size,
  and no sliver shows past it.
- **Pad.**
  - It clears the band at every size.
  - At 800x300 its top is y 91.41 against the band at 86, and its foot is 4.0 px
    above the guard, as in #1196.
- **Desktop 1152x648 downed, against `origin/main` (`72fdf376`).**
  - Frame 60: 416 differing pixels, all inside the player-sprite flicker box
    (552,300)-(604,352).
  - Frame 47: 0 differing pixels.
  - Every frame from 30 to 89 differs only inside that box, across four run
    pairings.

## Findings for the operator

- With the 5-character cut, keep circles show only the first word of a skill's
  name: `Skill` four times in these frames, and `1 Skil` once ordered. The
  #1196 fit would leave room for more on a phone: at 12 px, `Skill 00` fits a
  54 px inner width. Dropping the cut in row mode would make phone keep choices
  easier to tell apart. That is a follow-up product call. The keep row on main
  has the same cut.
- At 576x390 the first circle on a keep page is 4.0 px from the player's
  square.
