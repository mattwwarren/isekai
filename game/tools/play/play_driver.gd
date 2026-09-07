extends Node

## A scripted stand-in for a player, so a change to how a hit *reads* can be
## reviewed as frames rather than as a description of frames. Presses and
## releases the real input actions on a fixed frame schedule, then dumps a
## tally of everything `EventSink` collected and quits.
##
## Deliberately frame-indexed rather than time-indexed: the capture runs under
## `--fixed-fps`, so a frame number is the only clock that means the same thing
## in the recording as it did in the run.
##
## Lives under the tree root (see `play_main.gd`) so it outlives the scene
## change into `main.tscn`.

## Frame number -> [action name, pressed]. A press and its release are separate
## entries because a held stance (block, the social radial) is a different verb
## from a tapped one.
const _SCHEDULE := {
	30: ["move_right", true],
	75: ["move_right", false],
	85: ["strike", true],
	87: ["strike", false],
	105: ["strike", true],
	107: ["strike", false],
	125: ["dodge", true],
	127: ["dodge", false],
	155: ["observe", true],
	157: ["observe", false],
	# The radial fires on the menu's *release*, so the aim key has to still be
	# down at that frame — releasing it first is how a player cancels.
	175: ["social_menu", true],
	180: ["move_up", true],
	195: ["social_menu", false],
	200: ["move_up", false],
	215: ["social_menu", true],
	220: ["move_right", true],
	235: ["social_menu", false],
	240: ["move_right", false],
	255: ["dodge", true],
	257: ["dodge", false],
	275: ["strike", true],
	277: ["strike", false],
	305: ["jump", true],
	307: ["jump", false],
}
## Late enough that every scheduled action has resolved and its cooldown has
## run, so the tally describes a finished run rather than one still in flight.
const _REPORT_FRAME := 360
## The capture's own `--fixed-fps` argument, so a frame count derived from a
## millisecond duration divides by the same clock the recording runs on.
const _CAPTURE_FPS := 30
## Room either side of the delay itself for the dim to ramp in, the cut to
## land, and the dim to lift.
const _DEATH_TAIL_MARGIN_FRAMES := 45
## What a scripted death adds to `_REPORT_FRAME`: `Arena.DEATH_DELAY_MS`
## converted to frames, plus the margin above. Derived rather than a bare
## literal so a future tune of the delay carries this along with it instead of
## quietly falling out of step (#83 round 3).
const _DEATH_TAIL_FRAMES := Arena.DEATH_DELAY_MS * _CAPTURE_FPS / 1000 + _DEATH_TAIL_MARGIN_FRAMES
## The same derivation for the shorter beat a killed enemy gets (#90): the fade
## it is left standing for, converted to frames, plus the same margin either side
## so the capture opens before the blow lands and closes after the body is gone.
const _KILL_TAIL_FRAMES := Arena.NPC_DEATH_FADE_MS * _CAPTURE_FPS / 1000 + _DEATH_TAIL_MARGIN_FRAMES

var _frame: int = 0
## Frame to kill the local player on, or -1. Opt-in through a user argument so
## the ordinary capture is unchanged: a death is worth recording on its own
## (#83), not worth appending to every future frame dump.
var _death_frame: int = -1
## Frame to kill the nearest enemy on, or -1. The same opt-in for the other half
## of the death rule: what the *room* does with a body that falls (#90).
var _kill_enemy_frame: int = -1


func _ready() -> void:
	for argument in OS.get_cmdline_user_args():
		if argument.begins_with("--death-frame="):
			_death_frame = argument.trim_prefix("--death-frame=").to_int()
		elif argument.begins_with("--kill-enemy-frame="):
			_kill_enemy_frame = argument.trim_prefix("--kill-enemy-frame=").to_int()


func _process(_delta: float) -> void:
	_frame += 1
	if _SCHEDULE.has(_frame):
		var action: Array = _SCHEDULE[_frame]
		var name: String = action[0]
		if bool(action[1]):
			Input.action_press(name)
		else:
			Input.action_release(name)
	if _frame == _death_frame:
		_kill_player()
	if _frame == _kill_enemy_frame:
		_kill_enemy()
	if _frame == _report_frame():
		_report()
		get_tree().quit()


## Whichever scripted death was asked for pushes the report out far enough to
## record its own tail; an ordinary capture keeps the schedule's own end.
func _report_frame() -> int:
	if _death_frame >= 0:
		return _death_frame + _DEATH_TAIL_FRAMES
	if _kill_enemy_frame >= 0:
		return _kill_enemy_frame + _KILL_TAIL_FRAMES
	return _REPORT_FRAME


## Straight through `take_damage`, not `Arena.handle_death`, so the capture
## records the same chain a real killing blow takes -- the HP bar emptying
## included.
func _kill_player() -> void:
	var found := get_tree().root.find_children("*", "PlayerActor", true, false)
	if found.is_empty():
		push_warning("play: no PlayerActor to kill at frame %d" % _frame)
		return
	var player: PlayerActor = found[0]
	player.take_damage(player.hp_max * 2.0, "play:driver")


## The same real chain, against the first hollow the floor stood up: the bar
## empties, the hit feedback plays on a body that is still there, and the fade
## and the free are what the frames after this one record.
func _kill_enemy() -> void:
	var found := get_tree().root.find_children("*", "EnemySquare", true, false)
	if found.is_empty():
		push_warning("play: no EnemySquare to kill at frame %d" % _frame)
		return
	var enemy: EnemySquare = found[0]
	enemy.take_damage(enemy.hp_max * 2.0, "play:driver")


## One line the capture wrapper can grep: how many Events landed, and how they
## split across verb/outcome pairs.
func _report() -> void:
	var verbs: Dictionary = {}
	var total: int = 0
	for event: Dictionary in EventSink.events():
		total += 1
		var key: String = "%s/%s" % [str(event.get("verb", "?")), str(event.get("outcome", "?"))]
		verbs[key] = int(verbs.get(key, 0)) + 1
	print("PLAY_EVENTS total=%d verbs=%s" % [total, verbs])
