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

var _frame: int = 0


func _process(_delta: float) -> void:
	_frame += 1
	if _SCHEDULE.has(_frame):
		var action: Array = _SCHEDULE[_frame]
		var name: String = action[0]
		if bool(action[1]):
			Input.action_press(name)
		else:
			Input.action_release(name)
	if _frame == _REPORT_FRAME:
		_report()
		get_tree().quit()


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
