class_name PracticeTrial
extends VBoxContainer

## Own the invitation, blind mapping and observations, outside the combat clock.
const QUESTIONS := [
	"Which route, if any, became possible?",
	"If you missed, what do you think caused the miss?",
	"What, if anything, would you change on another attempt?",
	"If you stood still, did that feel like your choice?",
	"If you tried an extra strike, was it worth the risk to you?"
]
const ROOMS := {
	"Long wave": Practice.WAVE_REVISION,
	"Stationary": Practice.REVISION,
	"Solo": Practice.SOLO,
	"Active wave": Practice.ACTIVE_WAVE,
	"Approach": Practice.APPROACH,
	"Late": Practice.LATE,
	"Broken route": Practice.BROKEN,
	"Charge": Practice.CHARGE,
	"Waiting": Practice.WAITING,
	"Spaced": Practice.SPACED,
	"Duel": Practice.DUEL,
	"Gap": Practice.GAP,
	"Sealed": Practice.SEALED,
	"Flank": Practice.FLANK,
	"Split": Practice.SPLIT,
	"Early crossing": Practice.EARLY,
	"Late crossing": Practice.CROSS_LATE
}
var path: String
var data: Dictionary
var record: PracticeEvidence
var prompt: Label
var answer: LineEdit
var clock: Callable = Time.get_ticks_msec
var alias_name := ""
var failed := false
var _room: Control
var _slot := 0
var _layout := 0
var _attempt := {}
var _phase := ""
var _since := 0
var _paused := ""
var _return_phase := ""
var _route := []
var _previous := []
var _question := 0


func offer(room: Control, synthetic: bool, order: Array) -> void:
	_room = room
	path = RecordCodec.session(synthetic)
	data = {"synthetic": synthetic, "status": "invited", "attempts": []}
	set_anchors_and_offsets_preset(PRESET_FULL_RECT, PRESET_MODE_MINSIZE, 36)
	alignment = BoxContainer.ALIGNMENT_CENTER
	add_theme_constant_override("separation", 9)
	_page(
		(
			"Build 5 D2 · Optional offline comparison\nPlay five fighters in one room. "
			+ "No rewards. This set saves actions, timings and optional feedback locally. "
			+ "Nothing is uploaded. Practice records only your decline."
		)
	)
	_button("Join", "Choose comparison room", _choose.bind(order))
	_button("Practice", "Ordinary Practice", _leave.bind("declined"))


func _page(text: String) -> void:
	_room.editor.quick.stop("Paused")
	_room.editor.hide()
	_room.arena.hide()
	_room._log.hide()
	_room.queue_redraw()
	show()
	for child in get_children():
		remove_child(child)
		child.queue_free()
	prompt = Label.new()
	prompt.text = text
	prompt.add_theme_font_override("font", PracticeEditor.INTER)
	prompt.add_theme_font_size_override("font_size", 18)
	prompt.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	prompt.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	add_child(prompt)


func _button(key: String, caption: String, action: Callable) -> Button:
	var button: Button = _room.editor._button(self, caption, action)
	button.name = key
	return button


func _input(event: InputEvent) -> void:
	if (
		visible
		and event is InputEventKey
		and event.pressed
		and event.keycode == KEY_TAB
		and not get_viewport().gui_get_focus_owner()
	):
		var buttons := find_children("*", "Button", true, false)
		if not buttons.is_empty():
			buttons[-1 if event.shift_pressed else 0].grab_focus()
			get_viewport().set_input_as_handled()


func _choose(order: Array) -> void:
	var profiles := order.duplicate()
	if profiles.is_empty():
		profiles = Practice.PLACEMENTS.keys()
		profiles.erase(Practice.STARTER)
		var rng := RandomNumberGenerator.new()
		rng.randomize()
		for i in range(profiles.size() - 1, 0, -1):
			var j := rng.randi_range(0, i)
			var value: String = profiles[i]
			profiles[i] = profiles[j]
			profiles[j] = value
	data.order = [Practice.STARTER] + profiles
	data.feedback = []
	data.status = "choosing"
	_page("Choose one room for the whole set")
	_button("Previous", "Previous room", _cycle.bind(-1))
	_button("Begin", "Begin", _start.bind(""))
	_button("NextRoom", "Next room", _cycle.bind(1))
	_button("LeaveSet", "Leave for Practice", _leave.bind("left"))
	_cycle(0)


func _cycle(step: int) -> void:
	_layout = posmod(_layout + step, ROOMS.size())
	var title: String = ROOMS.keys()[_layout]
	data.layout = ROOMS[title]
	$Begin.text = "Begin · " + title


func _start(retry: String) -> void:
	hide()
	_room.arena.show()
	_room.editor.show()
	_room.editor.blind = true
	_room._fixture = data.layout
	_room._wave = data.layout != Practice.REVISION
	_room._mastery = false
	_room._preset = false
	_room._profile = data.order[_slot]
	alias_name = "Starter" if _slot == 0 else "Fighter %d" % _slot
	var number: int = data.attempts.size()
	_attempt = {
		"id": number,
		"slot": _slot,
		"status": "unfinished",
		"intervals": [],
		"sources": [],
		"windows": 0
	}
	if retry:
		_attempt.retry = retry
		_attempt.previous = number - 1
	else:
		_previous = []
	_route = []
	data.attempts.append(_attempt)
	data.status = "playing"
	record = PracticeEvidence.new(path + "/attempt-%d" % number)
	record.stream = true
	_save()
	_room._start()
	mark("thinking proxy")
	_save()


func mark(phase: String) -> void:
	if _phase == "pause" and _paused and phase:
		_paused = phase
		return
	if _attempt.is_empty() or phase == _phase:
		return
	var at: int = clock.call()
	if _phase:
		_attempt.intervals.append({"phase": _phase, "start": _since, "end": at})
	_phase = phase
	_since = at


func focus(active: bool) -> void:
	if not active and _phase and _phase != "pause":
		_paused = _phase
		mark("pause")
	elif active and _phase == "pause" and _paused:
		var next := _paused
		_paused = ""
		mark(next)


func edited(source: String) -> void:
	mark("repeat" if source in ["reuse", "held"] else "editing")


func accepted(actions: Array, source: String) -> void:
	_attempt.sources.append(source)
	_route.append(actions.duplicate(true))
	_attempt.windows = record.count
	_save()
	mark("watching")


func finished(outcome: String) -> void:
	mark("waiting")
	if outcome:
		_attempt.status = outcome
	_save()
	mark("review" if outcome else "thinking proxy")


func pause() -> void:
	_return_phase = _phase
	mark("paused by player")
	_page("Paused")
	_button("Resume", "Resume", _resume)


func options() -> void:
	if _room.playing:
		return
	_return_phase = _phase
	mark("choice")
	_page("End this attempt? A retry gives no reward.")
	_button("RetrySame", "Retry same setup", _again.bind("same setup"))
	_button("Different", "Try a different route", _again.bind("different route"))
	_button("Next", "Decline retry · next", _next)
	_button("Resume", "Return to attempt", _resume)
	_button("LeaveSet", "Stop set · Practice", _leave.bind("stopped"))


func _resume() -> void:
	hide()
	_room.editor.show()
	_room.arena.show()
	_room._log.visible = not _room._log.text.is_empty()
	_room.queue_redraw()
	mark(_return_phase)


func _finalize(reason: String) -> void:
	if _attempt.is_empty():
		return
	mark("")
	_paused = ""
	_attempt.exit = reason
	if _attempt.status == "unfinished" and reason == "interrupted":
		_attempt.status = reason
	if _attempt.has("previous") and not _route.is_empty() and not _previous.is_empty():
		_attempt.changed = _previous != _route
	_previous = _route
	_save()
	_attempt = {}
	record = null


func _again(choice: String) -> void:
	_finalize("voluntary retry")
	_start(choice)


func _next() -> void:
	_finalize("declined retry")
	_slot += 1
	if _slot < data.order.size():
		_start("")
	else:
		data.status = "feedback"
		_ask()


func _ask() -> void:
	_save()
	if _question == QUESTIONS.size():
		_offer_reveal()
		return
	_page(QUESTIONS[_question])
	answer = LineEdit.new()
	answer.placeholder_text = "Optional · avoid personal information"
	add_child(answer)
	_button("Answer", "Submit", _respond.bind("answered"))
	_button("Skip", "Skip", _respond.bind("skipped"))
	_button("Uncertain", "Unsure", _respond.bind("uncertain"))
	_button("DeclineFeedback", "Decline feedback", _respond.bind("declined"))
	_button("LeaveSet", "Leave for Practice", _leave.bind("left"))


func _respond(status: String) -> void:
	var item := {"question": _question, "status": status}
	if status == "answered":
		if answer.text.strip_edges().is_empty():
			answer.grab_focus()
			return
		item.text = answer.text
	data.feedback.append(item)
	_question = QUESTIONS.size() if status == "declined" else _question + 1
	_ask()


func _offer_reveal() -> void:
	_page("Feedback finished. Show placements?")
	_button("Reveal", "Reveal placements", _reveal)
	_button("LeaveSet", "Leave without reveal", _leave.bind("left"))


func _reveal() -> void:
	data.revealed = true
	data.status = "verdict pending"
	_save()
	var lines := PackedStringArray(["Added Dexterity / Strength / Constitution"])
	for i in range(1, data.order.size()):
		var profile: String = data.order[i]
		lines.append("Fighter %d · %s %s" % [i, profile, Practice.PLACEMENTS[profile]])
	lines.append("Should the project continue, be revised or stop?")
	_page("\n".join(lines))
	for verdict in ["Continue", "Revise", "Stop"]:
		_button(verdict, verdict, _decide.bind(verdict))
	_button("LeaveSet", "Leave undecided", _leave.bind("verdict pending"))


func _decide(verdict: String) -> void:
	data.verdict = verdict
	data.status = "decided"
	_save()
	_page("Decision recorded locally." if not failed else "Could not save decision.")
	_button("LeaveSet", "Practice", _leave.bind("decided"))


func _leave(reason: String) -> void:
	_finalize(reason)
	data.status = reason
	_save()
	hide()
	alias_name = ""
	_room.practice_menu()


func close() -> void:
	if record:
		_finalize("interrupted")
		data.status = "interrupted"
		_save()


func _save() -> void:
	if record and record.failed:
		_attempt.incomplete = true
		failed = true
	if data.status != "declined" and not RecordCodec.write(path + "/observations.json", data, true):
		failed = true
	var index := {
		"format": 1,
		"synthetic": data.synthetic,
		"status": data.status,
		"attempts": [],
		"incomplete": failed
	}
	for item in data.attempts:
		index.attempts.append({"id": item.id, "status": item.status, "windows": item.windows})
	if not RecordCodec.write(path + "/index.json", index, true):
		failed = true
	if failed:
		_room.queue_redraw()
