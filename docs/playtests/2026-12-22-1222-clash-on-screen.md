# The clash on screen — 2026-12-22

Ticket `#1222` (RFC 0020 B4). Renderer captures of the words a clash floats over
the two bodies: the reaction a strike drew, and the rung a counter cost the
striker. They are evidence for the operator's judgement, not a decision. The
words are proposed (`docs/glossary.md`, "The clash").

## How it was captured

- **Revision.** `dev/1222` at `e57475f8`.
- **Command.** Run once per seed, on a desktop display, with an absolute path:
  `godot --rendering-method gl_compatibility --path game res://tools/play/play_main.tscn --write-movie <absolute-dir>/f.png --fixed-fps 30 -- --bot=full-run --run-floors=1 --bot-meditate-floor=0 --seed=<seed> --skip-intro --port=7778`
- **Seeds.** 16, 102 and 189. Each run wrote 36 frames at 1152x648. The four
  below are copied unedited. The plan expected one run; three are used because
  no single recorded run showed all three reaction words legibly.
- **What drives it.** The full-run bot fights floor zero. `play_driver.gd`'s
  scripted presses run alongside it for the first 307 frames; these runs end
  well before that.
- **The bot is faster than a person.** It resolves the whole fight in
  simulation frames 9 to 14, so words from several turns are on screen
  together, and the player has already walked off when they show. A person taking
  turns would see them further apart in time.

## What the frames show

- **[frame-1](captures/2026-12-22-1222-clash-on-screen/frame-1.png)** (seed 102,
  movie frame 9). Before the fight: three hostiles, "ROUND 6 • YOUR TURN" on the
  battle bar, no clash word.
- **[frame-2](captures/2026-12-22-1222-clash-on-screen/frame-2.png)** (seed 16,
  movie frame 9). **Shows a rung.** "Turned" sits one row above "Countered". Both
  are whole. "Countered" crosses the bodies' bars.
- **[frame-3](captures/2026-12-22-1222-clash-on-screen/frame-3.png)** (seed 102,
  movie frame 10). **Shows a rung.** "Turned" is above "Blocked", and "Countered"
  is to the right, cut by the window edge.
- **[frame-4](captures/2026-12-22-1222-clash-on-screen/frame-4.png)** (seed 189,
  movie frame 10). **Shows a rung.** "Turned" is above "Dodged". "Dodged" and
  "Countered" come from two neighbouring hostiles and print partly over each
  other, so "Countered" is hard to read.

## What they do not show

- The three higher rungs (stumble, chip, backlash). A headless scan of seeds 1 to
  about 254 with these flags listed no run with one, but it printed only seeds
  with two or more kinds of outcome, so it does not rule them out.
- The lean on an observed enemy: the bot does not observe in these runs.
- The Opening entry on the status strip.

`test_clash_screen.gd`, `test_observe_weakness.gd` and `test_status_readout.gd`
cover those.

## Findings

- **Fixed before these frames.** An earlier recording printed "Turned" over
  "Countered" on one row, because touching bodies stand closer than the words are
  wide. A rung's word now goes one row higher (`e57475f8`).
- **Left as is.** Reactions from two neighbouring hostiles can still overlap when
  their strikes resolve within one word's fade, as in frame-4.
