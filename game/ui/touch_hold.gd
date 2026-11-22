class_name TouchHold
extends RefCounted

## Touch-surface helpers for the hold toggle (RFC 0016 B3, D-HOLD): the "hold" circle, its
## toggle feedback, and the fire-preview suffix on the turn status line. Kept out of
## `TouchControls`, which is at its line ceiling. It reads `InfusionSelector` and
## `FirePreview` only, never `TouchControls`, so no load cycle forms.

const ACTION := "hold"
## Two full circle rows (8) is the most the grid fits above the social palette on the
## reference viewport (`TouchControls.BUTTON_COLUMNS` wide). Hold yields to the call-out
## Answer circle rather than force a third row.
const MAX_CIRCLES := 8


## The hold circle shows in a fight, only for a body that holds a skill, and only while
## fewer than `MAX_CIRCLES` circles are already shown.
static func visible_for(player: PlayerActor, shown: int) -> bool:
	if player == null or shown >= MAX_CIRCLES:
		return false
	return not SkillLedger.skills_for(player.actor_id).is_empty()


## Flips the hold flag on the player's turn and returns the feedback text; "" when the
## press cannot act, so nothing changes.
static func press(selector: InfusionSelector, player: PlayerActor, can_choose: bool) -> String:
	if selector == null or player == null or not can_choose:
		return ""
	selector.toggle_hold()
	return "HOLD: ON" if selector.is_holding() else "HOLD: OFF"


## Whether the hold circle reads lit: its own action, while the hold flag is on.
static func lit(action: String, selector: InfusionSelector) -> bool:
	return action == ACTION and selector.is_holding()


## The fire-preview suffix for the turn status line: the one-line prediction while it
## can be shown on the player's turn, "" otherwise. It carries the first non-firing skill's
## reason and a count of the rest (#1172), with no verb probe: the line is redrawn per frame.
## With a valid `measure` (#1190) the preview is fitted to `room` pixels less the leader; a room
## smaller than the leader fits to zero, so the tightest line still gets the shortest form.
static func status_suffix(
	player: PlayerActor,
	selector: InfusionSelector,
	can_choose: bool,
	room := -1.0,
	measure := Callable()
) -> String:
	if selector == null or not can_choose or not FirePreview.available(player):
		return ""
	var holding := selector.is_holding()
	var rows: Array = [] if holding else FirePreview.why(player, false)
	var inner := -1.0
	if measure.is_valid():
		inner = maxf(0.0, room - float(measure.call(FirePreview.WHY_SEP)))
	return (
		FirePreview.WHY_SEP
		+ FirePreview.fit_line(FirePreview.read(player), holding, rows, inner, measure)
	)
