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
- The supported phone-row height range starts at 295 px with the default 84 px
  gesture guard and zero top inset. This is the minimum height at which the
  full pad halo can clear both the status band and the guard; shorter row-mode
  viewports are outside the supported range rather than receiving a partial
  pad clearance.
- The compact skill row hides the "Skills +N" caption when no measured room is
  left beside the chips and the Armed entry. At 844x390, 667x375 and 576x390 with
  12 skills the caption is hidden and every top-row control stays inside the row.

## What the suites pin

- `game/tests/test_touch_phone_polish.gd`, 17 cases: label fit at four viewports,
  social labels at the floor, desktop/non-row identity, pad drop unit value,
  pad clear at 800x300 with the baseline invariant, regression pins at 844x340
  and 844x344, keep first centre at 800x300 (193.54, 140.0), and the caption
  hidden/shown/column cases.
- `game/tests/test_downed_keep_row_mode.gd`: the 800x300 first-centre pin moves
  194.07 to 193.54. Capacities and pager positions are unchanged.
- Kill-check: forcing `pad_drop` to 0.0 turns three tests red (6 assertions).
  The change was reverted from git afterwards.

## Gates run

- Full game suite (`scripts/game-tests.sh`): 4809 cases, 0 failures.
- `scripts/ci-local.sh`: exit 0, 4826 cases, 0 failures.
- `scripts/loop-test.sh`: exit 0.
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
  (it previously shared it). The supported row-mode range is 295 px and above
  at the default guard; no ticket viewport is below that floor.
- The downed keep row's circle size and placement (72 px full size against the
  36 px radius in code) is a separate decision and is not changed here.
