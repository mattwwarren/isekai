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
- `scripts/ci-local.sh`: exit 0, 4826 cases, 0 failures (before the R-CAP fix; not re-run for it).
- `scripts/loop-test.sh`: exit 0 (before the R-CAP fix; not re-run for it).
- gdformat and both gdlint passes clean on the changed files.

## Owed: captures (not produced)

This run had no display-backed renderer, so no frames were captured and none were
synthesised. The orchestrator renders these with the #1192/#1194 method
(Godot 4.7.2, `--rendering-method gl_compatibility`, Xvfb larger than the viewport,
`--write-movie` with an absolute path, frame 60):

- `touch-fight-social-667x375.png`: fight, page 2, Social open; four labels in circles.
- `touch-downed-keep-800x300.png`: downed with keep, 12 skills, action row page 1;
  pad clear of the band and 4 px above the guard.
- `desktop-explore-1152x648.png`, `desktop-downed-keep-1152x648.png`: diff against
  the main build; expect no pixel change outside the known sprite flicker box.

## Findings for the operator

- At 800x300 the D-pad now sits 7.4 px below the action row's circle baseline
  (it previously shared it). The pad clears the status band and gesture guard
  at the ticketed floor and regression-pin viewports.
- The downed keep row's circle size and placement (72 px full size against the
  36 px radius in code) is a separate decision and is not changed here.
- Supported row-mode height floor: `TouchBottomRow.MIN_CLEAR_HEIGHT_PX`, about
  294.6 px (whole-pixel viewports from 295 up). Row-mode viewports shorter than
  it keep the 44 px touch target, and the pad may meet the status band there.
  This is an explicit, tested limit, not an accident. No real landscape phone
  is that short (568x320 is the smallest common one, 320 tall), and the
  ticket's pinned viewports (800x300, 844x340, 844x344) all sit above it.
- Orchestrator scope decision (#1196, recorded at the finalize red merge gate
  on PR 1198): row mode applies at every height it applied at before this
  ticket, and nothing leaves row mode. Below `MIN_CLEAR_HEIGHT_PX` the 44 px
  touch-target floor outranks band clearance, so the pad may meet the band
  there. The "at every row-mode viewport" clearance guarantee therefore covers
  heights `>= MIN_CLEAR_HEIGHT_PX` only. A short-height cutoff that sends such
  viewports to the full-size grid was tried in 75ccb588 and reverted: a
  280 px viewport gets a 324 px full-size pad, which is worse.
