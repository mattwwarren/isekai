# Battle bar status order — 2026-11-17

Ticket `#1174`. The #1169 long-status frame showed the bar's status clipping at
"target: Warden of the Drowned B…", which hid "infusing: heat" and "holding".
These are test and measurement results for the reorder that fixes it. They are
evidence for the operator's judgement, not a decision, and no `D-*` entry is
touched.

## The change

`TurnStatus.battle_line` (`game/ui/turn_status.gd`) now orders its segments:
round, intent, `infusing: <type>`, `holding`, `target: <name>`. Before, the
target came straight after the intent. Every literal is byte-identical, the
signature is unchanged, and no button, font or layout code moved. The status
label was already the bar's trailing slot, clipped with an ellipsis and never a
layout input, so only the part of the text that reaches the clip changed: the
target, which the field also marks with its ring, instead of the player's own
infusion and hold. The touch line has no round or target and is untouched.

## Test evidence

- `game/tests/test_turn_status_parity.gd`: the order case pins the full line for
  armed and holding, armed only, holding only and neither; a second case asserts
  the line ends with a long target name when heat is armed and hold is on.
  Run on the old order, both cases failed; run on the new order, 9 of 9 pass.
- `game/tests/test_battle_infusion_buttons.gd`:
  - `test_a_long_target_name_clips_the_target_and_keeps_infusing_and_holding_at_1024`
    at 1024x768, round 1, YOUR TURN, heat armed, hold on, the long name above.
    It asserts the text contains "infusing: heat" and "holding", that the text
    through "holding" is no wider than the status slot, that the whole text is
    wider than the slot, and that the text ends with the target. On the old
    order it failed on the fit and the ends-with assertions; on the new order
    it passes and measured (it did not stand down).
  - `test_no_button_moves_when_the_status_is_long_and_state_is_armed` compares
    every button's x, Hold included, between a plain baseline and the armed,
    held, long-name state, a frame after each layout. It passes on both orders
    by design: it is a guard, not a red test.
  - Run: 15 of 15 pass.
- Regression: `test_infusion_inputs.gd` 24 of 24, `test_strike_aim.gd` 13 of
  13, `test_turn_idle_bound.gd` 52 of 52.
- The fixture's enemy is in strike range, so `begin_battle` leaves one tell
  pending and the bar reads INCOMING, not YOUR TURN. The acceptance test pushes
  the enemy's clock past the player's next decision and re-prepares the beat so
  that no tell is due, which gives the YOUR TURN state the ticket describes, and
  asserts the line starts with `ROUND 1  •  YOUR TURN`.

## Measured fit at 1024x768

Widths are the text server's, headless, in the status label's own font. The
status slot (`_menu._status.size.x`) is 605 px in all three states. The long
name is "Warden of the Drowned Bell-Tower Stair", heat armed, hold on.

- **Acceptance, round 1, YOUR TURN.** Text through "holding" is 489 px; full
  text is 825 px. The prefix fits (489 of 605 px); the target clips.
- **INCOMING, round 1.** Text through "holding" is 535 px; full text is 870 px.
  The prefix fits (535 of 605 px).
- **2-digit round, round 10, YOUR TURN.** Text through "holding" is 498 px; full
  text is 834 px. The prefix fits (498 of 605 px).

Only the acceptance state is asserted. The other two are measured by a
temporary test that was deleted before the commit. The slot's width comes from
the acceptance layout, which is the same layout for every state because the
status width is never a layout input.

## Capture

One renderer frame, rendered after the change. It is evidence for the
operator's judgement, not a decision, and no `D-*` entry is touched.

### How it was captured

- **Revision.** `a7f8ab0f`, the PR head, from the `dev/1174` worktree.
- **Renderer.** Godot 4.7.2, `--rendering-method gl_compatibility`, on a
  display-backed `Xvfb :95 -screen 0 2048x1200x24`, with `--write-movie` at
  `--fixed-fps 30` and an absolute output path. The window size came from a
  temporary `game/override.cfg` (1024x768). The orchestrator session made the
  capture.
- **Scene.** A throwaway proof scene, not committed, deleted with the override
  after the run. It built a real Arena with `TestSupport.make_arena` and
  `make_combat_arena` (a local player and one hostile enemy) and began the
  battle. It read the bar the player's own screens build
  (`player.screens.battle_action_menu()`), not a second menu added beside it:
  a first run with an extra `BattleActionMenu` drew that menu's ghost over the
  real one and showed none of the armed state, so it was discarded.
- **State.** Heat was granted as a held type, the enemy renamed "Warden of the
  Drowned Bell-Tower Stair", heat armed and hold turned on through the bar's
  `InfusionSelector`, as in `test_a_long_target_name_clips_the_target_and_keeps_infusing_and_holding_at_1024`.
  The enemy's clock was pushed past the player's next decision and the beat
  re-prepared, so no tell is due and the bar reads YOUR TURN, not INCOMING.
  The run's log read back the bar's status text, status slot (605 px) and
  button x values after 20 and 40 frames; the two reads agree. The scene is
  static once set, so all 80 recorded frames are byte-identical; the kept
  frame is frame 60 of 80 (`f00000060.png`).

### What the frame shows

The status reads, on screen:

`ROUND 1 • YOUR TURN • choose an action • infusing: heat • holding • target: War…`

The log's full text is `ROUND 1  •  YOUR TURN  •  choose an action  •
infusing: heat  •  holding  •  target: Warden of the Drowned Bell-Tower Stair`.
The ellipsis comes after "target: War", earlier than the "Dro" this doc's
earlier draft guessed. "infusing: heat" and "holding" show whole and
unclipped; the target is the part that clips. Hold shows its pressed look and
the preview "HOLD: no skill fires, no skill mana".

Against the #1169 long-status frame (`bar-long-status-1024x768.png`, taken
before the fix):

- **Hold.** Hold stays at x 32, and the Hold button's pixels are identical in
  both frames.
- **Other buttons.** Strike, Observe, Dodge, Block, Jump and Talk keep their
  left edges (x 32, 184, 357, 518, 672, 826 by the log; the same edge columns
  in both frames). Strike, Observe, Talk and the strike + heat button are
  pixel-identical; Dodge and Block differ slightly in interior shading, not in
  position, and I did not trace the cause.
- **Bar.** 984 by 154 px in both, bottom 20 px above the viewport's.
- **Not the same state.** The #1169 frame read INCOMING with heat, chill and
  shock held (three infused buttons) and no armed type; this frame is YOUR
  TURN with only heat held (one infused button). Only the first line's text
  and the infused row differ because of that.
- No overlap and no button off-screen.

Frame: [status order at 1024x768](captures/2026-11-17-1174-battle-bar-status-order/bar-status-order-1024x768.png)
