# 2026-11-23: #1196 phone row polish (labels, floor pad, skills caption)

Evidence for the #1196 change. It is not a decision record: the layout rules it
relies on are the #1192 and #1194 phone-row rules, and this note adds the three
floor-scale fixes below.

## What changed

- Circle labels fit their circle. `TouchLabelFit` steps a label down the type
  scale (16, 14, 12) to the circle's inner width (diameter less 8 px), then
  ellipsizes at 12 px. Words are unchanged. Unbounded outside the phone row mode,
  so desktop draws as before.
- At the 800x300 floor (scale 44/108) the stick and pad drop by 7.407 px
  (`TouchBottomRow.pad_drop`), the room between the pad's foot and the gesture
  guard less a 4 px gap. The pad clears the status band (top 91.407 against the
  band's bottom at 86) and stays 4 px above the guard. The D-pad's lowest button
  bottom now sits at baseline + 7.407 at this viewport only. Everywhere else
  `pad_drop` is 0.0 and the #1194 numbers are unchanged, pinned at 844x340 and
  844x344.
- The compact skill row hides the "Skills +N" caption when no measured room is
  left beside the chips and the Armed entry. At 844x390, 667x375 and 576x390 with
  12 skills the caption is hidden and every top-row control stays inside the row.
- Capture review (R-CAP) found acceptance 3 still failing on screen: the chips and
  the Armed entry drew past the row's right edge (576x390: fourth chip 24 px past,
  Armed off screen; 844x390 and 800x300: a 2 px sliver of Armed at the screen edge).
  Cause: `SkillRow._compact_slots` counted chips at the `SKILL_ROW_CHIP_WIDTH`
  token (48 px), but a compact chip line draws 70 px (35 sigil, 4 gap, 31 cost
  chip). Four chips plus the 64 px Armed entry take 344 px in a 300 px group.
  Fix: slots count whole chips by their measured line width after the Armed
  entry's measured width, so a short row shows fewer chips (3 in the 300 px group,
  2 in the 256 px group at 576 wide). The caption gate uses the same widths. The
  header end-aligns so the Armed entry sits at the row's right end, where its tap
  zone is, and a tap on a chip hits the chip it lands on. Skills not shown as chips
  stay reachable through the open list (tap the row, D-INPUT).

## What the suites pin

- `game/tests/test_touch_phone_polish.gd`, 22 cases: label fit at four viewports,
  social labels at the floor, desktop/non-row identity, pad drop unit value,
  pad clear at 800x300 with the baseline invariant, regression pins at 844x340
  and 844x344, keep first centre at 800x300 (193.54, 140.0), and the caption
  hidden/shown/column cases, and (R-CAP fix) the acceptance-3 walk: downed, 12
  skills, two held slots, every visible `Control` under `TopRow` (recursive, the
  Armed entry and chips included) ends inside the row's right edge at 844x390,
  667x375, 576x390 and 800x300, with the Armed entry ending at it, plus a tap on
  each drawn chip hitting that chip.
- Why the old walk passed: it did walk the Armed entry and the chips, but it read
  rects without awaiting a frame after `refresh()` rebuilt the chip lines. At that
  moment the chips box was 0 px wide and the Armed entry sat at the row's start, so
  nothing was past the edge. It measured an unsettled width, not the drawn one, and
  it never downed the body or visited 800x300. The new tests settle first.
- `game/tests/test_touch_top_row.gd`: the 576x390 row holds two chips, not three.
- Kill-check (R-CAP fix): with `skill_row.gd` reverted to its pre-fix state the
  downed walk is red at all four viewports (Armed end 880 against 836 at 844x390),
  the caption tests are red on the chip count, and the tap test is red. The file
  was restored with `git checkout`.
- `game/tests/test_downed_keep_row_mode.gd`: the 800x300 first-centre pin moves
  194.07 to 193.54. Capacities and pager positions are unchanged.
- Kill-check: forcing `pad_drop` to 0.0 turns three tests red (6 assertions).
  The change was reverted from git afterwards.

## Gates run

- Full game suite (`scripts/game-tests.sh`) after the R-CAP fix: 4831 cases, 0 failures.
- `scripts/ci-local.sh` and `scripts/loop-test.sh` at the final head: see the PR's
  Testing section, which the orchestrator re-ran at the captures commit.
- gdformat and both gdlint passes clean on the changed files.

## Captures

The orchestrator rendered these at `4fb8b709`.

- **Setup.** Godot 4.7.2 with `--rendering-method gl_compatibility`, on
  `Xvfb :95 -screen 0 2048x1200x24`, `--write-movie` with an absolute path at
  `--fixed-fps 30`, 90 frames per run.
- **Frames.** Each is movie frame 60, copied unedited. Each PNG is the size of
  its viewport, which is smaller than the X screen.
- **Method.** The same as #1192 and #1194: a temporary `game/override.cfg`, boot
  scene and capture driver, all deleted afterwards. No tracked file was edited.
  `--touch` was passed after `--`.
- **State.**
  - Social: a real pager tap, then a real Social tap.
  - Downed: 12 skills, two held slots, then lethal damage.
- **Geometry.** Read by a probe at frame 58.
- **Location.** `docs/playtests/captures/2026-11-23-1196-phone-row-polish/`.

What the frames show:

- **Top row with 12 skills, downed (acceptance 3).**
  - The probe walked every `Control` under `TopRow`, recursively. No visible one
    ends past the row's right edge at 576x390, 844x390, 800x300 or 576x260.
  - The Armed entry ends exactly at the edge: 568, 836 and 792.
  - Two chips show at 576 wide and three at 844 and 800. The caption is hidden.
  - A pixel scan right of the row edge (y 0 to 60) finds no glyph and no sliver.
    The first render, at `d9184332`, showed the fourth chip cut at the screen
    edge at 576x390, and an Armed sliver at 844x390 and 800x300. Both are gone.
- **Labels.** Every drawn label is no wider than its circle's inner width
  (diameter less 8):
  - Social at 667x375 (inner 48.6):
    - `Persu…` at 12 px is 43 wide;
    - `Intimi…` at 12 px is 41 wide;
    - `Deceive` at 12 px is 46 wide;
    - `Soothe` at 14 px is 47 wide.
  - Social at 844x390 (inner 54.3): only `Intimid…` is ellipsized.
  - Downed actions at 844x390 and 576x390: `Struggle`, `Aggress`, `Escape` and
    `Call out`, all in full.
  - Downed actions at 800x300 and 576x260 (inner 40.9): `Stru…`, `Aggr…`,
    `Esca…` and `Call …`, all at 12 px.
- **Pad at 800x300.**
  - The scale is at the 0.4074 floor and `pad_drop` is 7.407.
  - The pad's top is at y 91.41, against the band's bottom at 86 (5.41 px clear).
  - The pad's foot is at y 212.00, 4.0 px above the guard at 216.
  - The D-pad's lowest button bottom is at baseline 199.70 + 7.407.
- **576x260, below the supported height.**
  - Row mode is on (`TopRow` present) and the scale is clamped at `MIN_SCALE`.
  - The pad's top is at y 51.41, so it covers the status band and the top row's
    lower edge, and hides the left of the status text.
  - The keep pager `› 1/12` overlaps the single keep circle by 13.8 px. The keep
    row is #1197's to replace.
- **Desktop 1152x648 against `origin/main` (`b06daf20`).**
  - Explore, frame 60: 0 differing pixels.
  - Downed, frame 60: 416 differing pixels, all inside the player-sprite flicker
    box (552,300)-(604,352).
  - Across frames 30 to 89, every frame of both pairs differs only inside that
    box.

## Findings for the operator

- At 800x300 the D-pad now sits 7.4 px below the action row's circle baseline
  (it previously shared it). The pad clears the status band and gesture guard
  at the ticketed floor and regression-pin viewports.
- The downed keep row's circle size and placement (72 px full size against the
  36 px radius in code) is a separate decision and is not changed here.
- Supported row-mode height: about 294.6 px at zero insets with the 84 px
  guard, so whole-pixel viewports from 295 px up.
  - At that height the floor-scale pad, dropped by `pad_drop` (capped 4 px
    above the guard), just clears the status band.
  - A review fix cycle removed the named constant. The limit is now the cap in
    `pad_drop` and is pinned by
    `test_floor_pad_stays_above_the_guard_when_band_and_guard_compete` at
    600x280.
  - Row-mode viewports shorter than that keep the 44 px touch target, and the
    pad meets the status band there. The 576x260 capture shows it.
  - No common landscape phone is that short; the smallest, 568x320, is 320 px
    tall. The ticket's pinned viewports (800x300, 844x340, 844x344) are all
    above the limit.
- Orchestrator scope decision (#1196, recorded at the finalize red merge gate
  on PR 1198):
  - Row mode applies at every height it applied at before this ticket, and no
    height leaves row mode.
  - Below about 295 px, the 44 px touch-target floor outranks band clearance.
  - So the clearance guarantee "at every row-mode viewport" covers only heights
    from about 295 px up.
  - `75ccb588` tried a cutoff that sent shorter viewports to the full-size grid,
    and it was reverted. It was worse: a 280 px viewport got a 324 px full-size
    pad, and `test_pool_panel.gd` pins row mode at 576x260.
- At 800x300 and 576x260 all four downed action labels are ellipsized
  (`Stru…`, `Aggr…`, `Esca…`, `Call …`). They fit their circles as the ticket
  asks, but at those sizes the words are hard to read.
