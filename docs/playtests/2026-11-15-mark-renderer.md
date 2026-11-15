# Verb mark renderer: captures — 2026-11-15

Ticket `#1083` (RFC 0018 B1: the verb mark renderer, proposal D-MARKS, not yet
in ARCHITECTURE.md). This report is evidence for the operator's judgement. It
decides nothing and changes no contract. **Whether the marks match P1's
accepted drawings is the operator's visual judgement (D-PROOF).** The tests
back it with a geometry check, and nothing more: headless Godot has no pixels,
so no test proves how a mark looks.

## What was built

- `MarkCatalog` (`game/autoload/mark_catalog.gd`) reads the shipped marks
  document through `ContractLoader.contract_dir()` and validates it before
  adopting it.
- `VerbMark` (`game/ui/verb_mark.gd`) is the one control. It draws any key from
  stroke data and branches only on the closed stroke-kind set, so there is no
  per-verb drawing code. Width is `max(1, px / 16 * 1.1)`, dots are never under
  1.2 px in radius, arcs are 24 segments, strokes are antialiased and the draw
  origin is rounded to a whole pixel. These are the numbers P1's proof used.
  Ink is `UITokens.INK`, and `UITokens.INK_DISABLED` while the parent button is
  disabled.
- `VerbMarkButton` puts a 16 px mark left of a button's word and widens the
  button's left content margin by 24 px. It refuses a button with no word.
- `TouchVerbMarks` draws a 24 px mark above the word on a touch circle.
- Surfaces: the main row and the Talk-open social row, the infused rows (an
  infused row carries its verb's mark, with no damage-type modifier and no hue,
  operator Resolution R1), and the touch verb circles. Answer, Talk and Back
  have no mark.
- No file under `contract/` or `game/contract/` changed (Resolution R2).

## How it was captured

- Godot 4.7.2 stable official, `--rendering-method gl_compatibility`, on a real
  X display (`DISPLAY=:0`), never `--headless` with `--write-movie`.
- Every `--write-movie` path was absolute. Each run's frame count was checked
  with `ls <dir>/f*.png | wc -l`: 30 for each sheet run, 100 for each
  `play_main` run, 20 for each bar run. Each kept PNG's size was checked
  (`file`): 1152x648, or 844x390 for the phone sheet.
- 844x390 used a temporary, untracked `game/override.cfg` (`[display]`
  `window/size/viewport_width=844`, `viewport_height=390`), deleted after the
  run; `git status` showed no `override.cfg` afterwards. Same method as the P1
  report (`2026-11-13-marks-proof.md`).
- Commands:
  - sheet: `godot --rendering-method gl_compatibility --path game res://tools/marks_sheet/marks_sheet.tscn --write-movie <abs>/f.png --fixed-fps 30 --quit-after 30`, last frame.
  - main row and touch: `res://tools/play/play_main.tscn ... --quit-after 100 -- [--touch] --horde=4 --seed=1 --skip-intro --port=7778 --world=world-1`, frame `f00000089.png`.
  - Talk-open and infused rows: a throwaway scene, not kept and not committed,
    that built the battle bar in the test arena (`TestSupport` helpers), granted
    held heat, chill and shock skills, set mana short so each infused row carries
    its cost hint, and opened Talk. Last frame of a 20-frame run. The bar is the
    shipped `BattleActionMenu`; only the set-up was a stand-in.
- Marks are native pixels: the project sets no stretch mode, so a 16 px mark is
  16 screen pixels.

## The sheet, next to P1's accepted round 3

What to look at: each cell of the real control against P1's cell of the same
key. The sigil frames in P1's sheet are B2's and are not drawn here, so the
right-hand three cells of each P1 row have no counterpart.

![B1 sheet 1152x648](captures/2026-11-15-mark-renderer/sheet-1152x648.png)
![P1 round 3 reference 1152x648](captures/2026-11-13-marks-proof/round-3/ref-1152x648.png)

On the phone-sized sheet `count` and `condition` start a second row at each
size, where P1's did (the sheet reserves room for P1's three sigil frames so
every cell sits where P1 put it):

![B1 sheet 844x390](captures/2026-11-15-mark-renderer/sheet-844x390.png)
![P1 round 3 phone 844x390](captures/2026-11-13-marks-proof/round-3/phone-844x390.png)

What the tests do pin: every stroke of all thirteen verbs, `count` and
`condition` equals P1's own mark data (`marks_proof.gd`) to 1e-4, and the plan
for each mark at 16, 24 and 32 px has one primitive per stroke, with the P1
width, dot and arc parameters, and stays inside its box plus half a stroke.

## The battle bar

Main row, a hostile aimed (a 16 px mark left of each word):

![main row](captures/2026-11-15-mark-renderer/bar-main-row-1152x648.png)

Talk open, a target aimed. The social rows carry `Persuade (100/100)` to
`Soothe (100/100)`, the longest labels on the bar, and fit inside the 844 px row:

![Talk open](captures/2026-11-15-mark-renderer/bar-talk-open-1152x648.png)

A held infused strike, Talk closed. `strike + heat` shows the same mark as
`Strike [1]`:

![infused strike](captures/2026-11-15-mark-renderer/bar-infused-strike-1152x648.png)

Three held types, Talk open, every row hinted (mana short, the orange cost
hint). Twelve infused rows, each with its own verb's mark in the pale ink, no
hue and no type texture on the mark; the hint colour is on the word only:

![infused rows, Talk open](captures/2026-11-15-mark-renderer/bar-infused-talk-open-1152x648.png)

## Touch

`--touch`, a hostile horde. Each verb circle (`strike`, `observe`, `dodge`,
`block`, `jump`) shows a 24 px mark above its word. `social` has no mark of its
own (it is a menu, not a verb). Circles dim with the combat state through their
own alpha; the mark is drawn at full ink, so a dimmed circle still shows its
mark at full strength.

![touch circles](captures/2026-11-15-mark-renderer/touch-1152x648.png)

## Things a later run should know

- Phone-sized frames of the touch layer and the battle bar at 844x390 were
  taken and not kept. At that viewport size the touch circles overlap the
  d-pad and status strip, and the 880 px battle panel is wider than the 844 px
  viewport. Both are the existing layouts, not changes in this ticket, and a
  frame at that size would read as a mark defect when it is a layout one. The
  sheet at 844x390 is kept because it shows only marks.
- No mark that cannot be drawn from the S1 data was found. All thirteen verbs, both modifiers and the fallback drew from the shipped
  document as is (R2), so nothing is raised on the ticket.
- The geometry parity test reads `game/tools/marks_proof/marks_proof.gd`'s
  private `_marks` dictionary. Deleting or reshaping that throwaway breaks the
  parity test, and the test should then be retired with it.
- The marks are checked here by eye at one display scale. A high-density
  phone screen, where one logical pixel is two or three physical ones, is not
  captured.
