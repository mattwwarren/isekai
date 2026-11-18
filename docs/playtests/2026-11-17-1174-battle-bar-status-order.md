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

## Captures owed

No capture was rendered by this change. Per the capture rules the orchestrator
renders it on a display-backed renderer, and none is linked here until it
exists. The frame owed is the 1024x768 long-status frame: a real Arena with a
local player and one hostile enemy named "Warden of the Drowned Bell-Tower
Stair", heat held and armed, hold on, YOUR TURN, round 1, one settled frame. The
expected status reads `... YOUR TURN • choose an action • infusing: heat •
holding • target: Warden of the Dro…`, with Hold still at the same x as in the
short-status bar.
