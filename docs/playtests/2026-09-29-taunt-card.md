# The taunt card — 2026-09-29

RFC 0008 B2 (`#395`): the one line floor five's boss below fires when its
bravest are bested, shown once per body per run as a single silent-film
intertitle in the opening's register — black ground, iris, serif, flicker. The
card waits behind every other modal, freezes the body while it plays, and is
never shown to a scripted, `--skip-intro` or bot body.

Decisions this is evidence for: D-TAUNT and D-CARD as RFC 0008 describes them.
This report is evidence, not the contract.

## Setup

Captured on branch `dev/395` at `9d515f4`, on top of `origin/main` at
`2d217fc`. Offline run: no oracle, no Postgres. Nothing held UDP 7777–7779;
`--port=7778` anyway, to match the recent reports' command.

**Getting a taunt on screen.** A taunt reaches the game only from the oracle
(`refresh.taunts`, or `hello.taunts` on a reconnect), and an offline capture
has no oracle. The scripted capture is also a suppressed launch: `play_main.gd`
sets `GameBootstrap.suppress_intro`, so `RunTaunt.card_suppressed` is true and
the card never shows. `play_driver.gd` now takes an opt-in `--taunt-frame=N`.
At frame N, offline only, it lifts `card_suppressed` and makes one
`RunTaunt.show_taunt_for` call with the boss name and text of
`contract/fixtures/link_message/valid/45_refresh_with_taunt.json` — the entry
point a live push reaches through `OracleLink.taunt_received`. Without the
flag, a capture is unchanged.

## The captures

Run T, the card at frame 45:

```bash
godot --rendering-method gl_compatibility --path game \
  res://tools/play/play_main.tscn \
  --write-movie <scratch-t>/f.png --fixed-fps 30 --quit-after 420 \
  -- --taunt-frame=45 --seed=1 --skip-intro --port=7778 --world=world-1
```

Run B, the baseline: the same command without `--taunt-frame=45`, into
`<scratch-b>`.

Each run wrote 360 frames (`ls <scratch>/f*.png | wc -l`). The driver quits at
its report frame (360), before `--quit-after`. Four frames of run T are
committed under `docs/playtests/captures/2026-09-29-taunt-card/`.

Run T's event log:

```
event: player:1 dodge success
event: player:1 strike fail
event: player:1 jump success
PLAY_EVENTS total=3 verbs={ "dodge/success": 1, "strike/fail": 1, "jump/success": 1 }
```

Run B's event log:

```
event: player:1 strike success
event: player:1 strike success
event: player:1 dodge success
event: player:1 observe success
event: player:1 dodge success
event: player:1 strike fail
event: player:1 jump success
PLAY_EVENTS total=7 verbs={ "strike/success": 2, "dodge/success": 2, "observe/success": 1, "strike/fail": 1, "jump/success": 1 }
```

## What was observed

**1. One card, in the opening's register, naming the boss.**
`taunt-f00000050.png` (the iris opening) and `taunt-f00000090.png` (held): the
floor is gone behind a black ground, the boss's name sits above its line, and
the line wraps inside a black margin. The card is up for recorded frames 44 to
187, which is 144 frames: `IntroSequence.CARD_S` (4.8s) at 30 fps. It ends on
its own clock; nothing in the schedule dismissed it.

**2. The body is frozen while the card plays.** Run B's schedule lands a strike
at frames 85 and 105, a dodge at 125 and an observe at 155. All four fall inside
the card's window in run T, and none of them is in run T's log. The three events
run T does log are the schedule's dodge at 255, strike at 275 and jump at 305,
after the card closed, and they match run B's last three lines.
`taunt-f00000043.png` (the frame before) and `taunt-f00000188.png` (the first
frame after) show the body where the card left it.

**3. Suppressed by default.** Run B, the same suppressed launch without the
flag, has no card: none of its 360 frames is dark.

**4. A long line ran off the frame (fixed on this branch).** The first run T, at
`166dcc0`, drew the fixture line on one unwrapped label: at 1152px wide the text
ran off both edges, and the end of the sentence was cut. The opening's two
cards break their own lines by hand, so the label never needed to wrap before;
a taunt is up to 400 model-written characters. `IntroSequence` now word-wraps
its label inside a 12% black margin each side (`9d515f4`, test
`test_a_long_line_wraps_inside_the_frame`). The frames above are the recapture.

## Not captured

- **A live oracle push.** The capture calls `show_taunt_for` directly. The wire
  path — a `45_refresh_with_taunt.json`-shaped refresh through
  `OracleLink.receive_frame` to a rendered card, and a `41_hello_with_taunts.json`
  resend showing nothing — is covered by
  `test_a_fixture_taunt_frame_opens_the_card_and_a_hello_resend_shows_nothing`.
- **A scripted run that fells the floor-five miniboss.** Scripted bodies are
  suppressed, so no such run shows a card. Which floor fires a taunt, and that
  floor fifteen fires none, is decided oracle-side
  (`oracle/isekai_oracle/tests/integration/test_taunt_service.py`).
- **The hold.** The card waiting behind a level-up, run event, conversation,
  origin, build, warp or death surface, a downed body or a loading floor is
  covered by `test_taunt_card.gd`; this capture has none of them up at frame 45.
- **A remote owner.** The per-peer RPC and the remote-side hold are covered by
  the `NetLoopback` cases in `test_taunt_card.gd`. This capture ran as the
  listen server only.
