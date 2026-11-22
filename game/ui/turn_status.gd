class_name TurnStatus
extends RefCounted

## The one place a turn's status wording is built (RFC 0018 A3, R4). The battle
## bar and the touch status line read the same intent states, separator and
## round word, so a player who moves between desktop and touch reads one
## vocabulary. The battle bar adds `ROUND n` and, last, the target; the touch line adds
## neither, because phone width rules them out.
##
## `docs/glossary.md`'s "Status states" table holds these literals, and the
## parity suite compares the two. Pure and static, so `touch_controls.gd` stays
## under its line ceiling (it asks this class for its text).

enum State { WAIT, AWAY, INCOMING, YOUR_TURN }

## Between the segments of one status line. Two spaces, a bullet, two spaces.
const SEP := "  •  "
## The battle bar's round word; `%d` is the turn index.
const ROUND_PREFIX := "ROUND %d"
const INTENT_WAIT := "ENEMY RESPONSE  •  wait"
const INTENT_AWAY := "AWAY  •  act to rejoin"
const INTENT_INCOMING := "INCOMING STRIKE ×%d  •  answer the tell"
const INTENT_YOUR_TURN := "YOUR TURN  •  choose an action"


## The state a player's turn is in. An idle-protected body is AWAY whether or not
## it may choose (A1: touch now says AWAY too, as the battle bar always did).
static func state_for(player: PlayerActor, can_choose: bool, pending: int) -> int:
	if player != null and player.turn_idle_protected:
		return State.AWAY
	if not can_choose:
		return State.WAIT
	return State.INCOMING if pending > 0 else State.YOUR_TURN


static func intent_text(state: int, pending: int) -> String:
	match state:
		State.AWAY:
			return INTENT_AWAY
		State.INCOMING:
			return INTENT_INCOMING % pending
		State.YOUR_TURN:
			return INTENT_YOUR_TURN
	return INTENT_WAIT


## The battle bar's full line: round, intent, then the player's own choices (infusion, hold),
## then the target last, because the bar clips the end of this line and the target is also
## marked on the field by its ring (#1174). `armed` is the infusion's armed text ("" for none).
static func battle_line(
	round_index: int, intent: String, target_name: String, armed: String, holding: bool
) -> String:
	var line := "%s%s%s" % [ROUND_PREFIX % round_index, SEP, intent]
	if not armed.is_empty():
		line += "%sinfusing: %s" % [SEP, armed]
	if holding:
		line += "%sholding" % SEP
	return line + "%starget: %s" % [SEP, target_name]


## The touch status line: the intent, then any feedback, then the fire preview.
## It carries no round and no target (R4). Pending strikes come from the arena
## when there is one. With `avail` pixels and a `measure` (#1190) the fire preview is fitted to
## what the intent and feedback leave of `avail`; without them it is the full form.
static func touch_text(
	player: PlayerActor,
	can_choose: bool,
	feedback: String,
	infusion: InfusionSelector,
	avail := -1.0,
	measure := Callable()
) -> String:
	var arena := Arena.containing(player) if player != null else null
	var pending := 0 if arena == null else arena.turn_controller.pending_attack_count(player)
	var status := intent_text(state_for(player, can_choose, pending), pending)
	if not feedback.is_empty():
		status += SEP + feedback
	if avail < 0.0 or not measure.is_valid():
		return status + TouchHold.status_suffix(player, infusion, can_choose)
	var room := avail - float(measure.call(status))
	return status + TouchHold.status_suffix(player, infusion, can_choose, room, measure)
