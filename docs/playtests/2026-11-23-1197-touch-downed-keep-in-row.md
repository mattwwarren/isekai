# Phone downed: keep choices in the bottom row — 2026-11-23

Ticket `#1197`. On a phone (`TouchTopRow.applies`) a downed body's keep choices
are pages of the one bottom row that `#1194` built, in the action row's own
slots and at its circle size, behind the one pager target. The separate keep
pager and the row-mode keep placement under the status band are retired, and the
keep status, the price and the last result are one clipped line in the status
band. This note is evidence for the operator's judgement, not a decision. It
records what the headless suites check and lists the renderer captures that are
still owed.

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
  capture was rendered and none was synthesised. See `Captures owed`.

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

## Label overflow until #1196

Keep circle labels still use `TouchKeepLayout.label`'s `NAME_CHARS` cut. On a
phone the circles are 49-62 px across, so a label can overflow its circle, as
`#1194` notes for the other pages. The `#1196` label fit is not duplicated here.
Once `#1196` merges, the keep circles bind to its `fit_label`.

## Captures owed

None of these was rendered, and none may be synthesised or mocked (R-CAP1). Use
the `#1194` method in `2026-11-23-1194-touch-bottom-row.md`: Godot 4.7.2
`--rendering-method gl_compatibility` under Xvfb `:95` at
`-screen 0 2048x1200x24`, `--write-movie` with an absolute path at
`--fixed-fps 30` for 90 frames, movie frame 60 copied unedited, `--touch` after
`--`, window size from a temporary `override.cfg`, and a temporary boot scene and
capture driver, all deleted afterwards. Each PNG's pixel size must equal its
viewport (R-CAP3).

Shared downed state for every capture: 12 skills (`LedgerSupport.grant_many`)
and `StatusSupport.six_states`; `RunSlots.store` with held 2 (`HELD_KEY: 2`,
`UNLOCKED_KEY: false`, `NEXT_PRICE_KEY: 0.0`) on a started run; lethal damage so
the body is downed; camera zoom 2.0.

1. 844x390, keep page (`› 3/9`), reached with real touch taps on the pager
   target, after one real tap on a keep circle so the band reads
   `keeping: <name>`.
2. 844x390, action page (`› 1/9`).
3. 667x375, keep page, as capture 1. The band line clips with an ellipsis.
4. 667x375, action page, as capture 2.
5. 1152x648 downed with the keep row shown, rendered from this branch and from
   `origin/main` (`b06daf20`) with the same driver, plus a pixel diff of the two.
   Expected: 0 differing pixels.

Frames go in `docs/playtests/captures/2026-11-23-1197-touch-downed-keep-in-row/`.
What to check in them: the keep circles are on the action row's y and size;
nothing draws between the band and the row; the band text clips and does not
overlap; the player's floating pool bars are uncovered.
