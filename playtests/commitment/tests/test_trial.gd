extends GdUnitTestSuite

const S := preload("res://commitment/tests/commitment_support.gd")
const ROOM := preload("res://commitment/room.tscn")
const QUESTIONS := [
	"Which route, if any, became possible?",
	"If you missed, what do you think caused the miss?",
	"What, if anything, would you change on another attempt?",
	"If you stood still, did that feel like your choice?",
	"If you tried an extra strike, was it worth the risk to you?"
]
const ORDER := ["Strength", "Balanced", "Unspent", "Dexterity"]

var room: Control
var trial: PracticeTrial
var now := 0
var _prior_size: Vector2i


func before_test() -> void:
	_prior_size = get_window().size


func _open(dimensions := Vector2(844, 390), order := ORDER) -> void:
	if is_instance_valid(room):
		room.free()
	room = ROOM.instantiate()
	room.set_anchors_preset(Control.PRESET_TOP_LEFT)
	add_child(room)
	get_window().size = Vector2i(dimensions)
	room.size = dimensions
	room.arena.set_process(false)
	room.offer_trial(true, order)
	trial = room.trial
	trial.clock = func(): return now
	await get_tree().process_frame
	await get_tree().process_frame


func after_test() -> void:
	get_window().size = _prior_size
	room.free()
	await get_tree().process_frame
	TestSupport.assert_input_flag_clear(self)


func _tap(key: String, device := "mouse") -> void:
	var panel: Control = trial if trial.visible else room.editor
	await S.activate(self, panel.find_child(key, true, false), device)


func _start(device := "mouse") -> void:
	await _tap("Join", device)
	await _tap("Begin", device)


func test_decline_restores_ordinary_practice() -> void:
	for device in ["mouse", "touch", "keyboard"]:
		await _open()
		await S.check_frozen_layout(self, room, trial)
		await _tap("Practice", device)
		var index := RecordCodec.read(trial.path + "/index.json")
		assert_str(index.status).is_equal("declined")
		assert_bool(index.synthetic).is_true()
		assert_array(index.attempts).is_empty()
		await _ordinary(device)


func _ordinary(device: String) -> void:
	await _tap("More", device)
	await _tap("Solo", device)
	await _tap("FloorFive", device)
	await _tap("Quick", device)
	await _tap("QuickA", device)
	room.arena._process(4.0)
	await _tap("Retry", device)
	assert_bool(room.editor.blind).is_false()
	assert_str(room.state.fixture).is_equal(Practice.SOLO)
	assert_float(room.state.dex).is_equal(70.0)
	assert_int(room.state.window).is_zero()


func test_blind_order_feedback_and_explicit_verdict() -> void:
	for verdict in ["Continue", "Revise", "Stop"]:
		var order := ORDER.duplicate()
		if verdict == "Revise":
			order.reverse()
		await _open(Vector2(1280, 720), order)
		await _start("keyboard")
		var base: Dictionary = room.state.duplicate(true)
		for profile in [Practice.STARTER] + order:
			assert_str(room._profile).is_equal(profile)
			assert_dict(room.state.merged({"dex": 50.0, "str": 50.0, "con": 50.0}, true)).is_equal(
				base
			)
			await S.check_frozen_layout(self, room, room.editor)
			await _tap("Quick")
			for button: Button in room.editor.find_children("*", "Button", true, false):
				if button.is_visible_in_tree():
					for spoiler in [
						"Dex",
						"Str +",
						"Balanced",
						"21 free",
						"Draft",
						"Novice",
						"Mastery",
						"7 each"
					]:
						(
							assert_bool((button.text + button.tooltip_text).contains(spoiler))
							. is_false()
						)
			await _tap("EndAttempt")
			assert_bool(room.editor.visible).is_false()
			await _tap("Next", "touch")
		for i in QUESTIONS.size():
			assert_str(trial.prompt.text).is_equal(QUESTIONS[i])
			assert_bool(trial.prompt.is_visible_in_tree()).is_true()
			TestSupport.press(self, KEY_A)
			TestSupport.release(self, KEY_A)
			assert_bool(room.playing).is_false()
			await S.check_frozen_layout(self, room, trial)
			if i == 0:
				trial.answer.text = "synthetic"
				await _tap("Answer")
			else:
				await _tap("Skip", "touch")
			assert_bool(trial.data.has("revealed")).is_false()
		await _tap("Reveal", "keyboard")
		assert_bool(trial.prompt.text.contains(order.front())).is_true()
		assert_bool(trial.data.has("verdict")).is_false()
		await _tap(verdict)
		var saved := RecordCodec.read(trial.path + "/observations.json")
		assert_str(saved.verdict).is_equal(verdict)
		assert_int(saved.feedback.size()).is_equal(5)
		assert_str(saved.feedback[1].status).is_equal("skipped")


func test_chart_origin_and_retry_routes() -> void:
	await _open()
	await _start()
	await S.check_frozen_layout(self, room, room.editor)
	await _tap("Pause", "keyboard")
	await S.check_frozen_layout(self, room, trial)
	await _tap("Resume", "touch")
	for i in 3:
		if i == 0:
			await _tap("Wait")
		else:
			await _tap("Reuse")
			if i == 2:
				await _tap("Back")
		await _tap("Commit")
		var entry: Dictionary = trial.record.windows[0]
		assert_str(entry.origin).is_equal(["hand", "reuse", "edited reuse"][i])
		room.arena._process(4.0)
		await _tap("Retry", "keyboard")
		await _tap("RetrySame" if i != 2 else "Different")
		assert_bool(room.editor.blind).is_true()
	var attempts: Array = trial.data.attempts
	assert_int(attempts.size()).is_equal(4)
	assert_array(attempts[0].sources).is_equal(["hand"])
	assert_array(attempts[1].sources).is_equal(["reuse"])
	assert_array(attempts[2].sources).is_equal(["edited reuse"])
	assert_str(room.editor.source).is_equal("hand")
	assert_bool(attempts[1].changed).is_false()
	assert_bool(attempts[2].changed).is_true()
	assert_str(attempts[3].retry).is_equal("different route")
	await _tap("LeaveSet")
	assert_bool(trial.data.has("verdict")).is_false()
	await _ordinary("touch")
	await _tap("Quick")
	await _tap("Nearest")
	assert_str(room.editor.source).is_equal("pilot nearest")
	await _tap("Wait")
	assert_str(room.editor.source).is_equal("edited pilot nearest")


func test_timing_proxy_pause_and_interruption() -> void:
	await _open()
	await _start()
	now = 10
	trial.focus(false)
	now = 40
	trial.focus(true)
	await _tap("Wait")
	await _tap("Commit")
	var path := trial.record.path
	var root := trial.path
	var recorded := RecordCodec.read(root + "/observations.json")
	assert_str(recorded.attempts.back().status).is_equal("unfinished")
	assert_bool(path.contains("synthetic")).is_true()
	now = 70
	await _open()
	var prior := RecordCodec.read(root + "/observations.json")
	assert_str(prior.attempts.back().status).is_equal("interrupted")
	assert_bool(prior.has("verdict")).is_false()
	assert_str(PracticeEvidence.replay(path)).is_empty()
	assert_str(root).is_not_equal(trial.path)
	var intervals: Array = prior.attempts.back().intervals
	assert_int(intervals.front().end).is_equal(10)
	assert_str(intervals[1].phase).is_equal("pause")
	assert_int(intervals[1].end).is_equal(40)
	assert_int(intervals.back().end).is_equal(70)
	assert_str(intervals.back().phase).is_equal("watching")


func test_feedback_refusal_does_not_reveal_or_decide() -> void:
	await _open()
	await _start("touch")
	for i in 5:
		await _tap("EndAttempt")
		await _tap("Next")
	await _tap("DeclineFeedback")
	assert_bool(trial.data.has("revealed")).is_false()
	assert_bool(trial.data.has("verdict")).is_false()
	await _tap("LeaveSet")
	assert_bool(room.editor.blind).is_false()


func test_active_pages_and_partial_exit_at_both_sizes() -> void:
	for dimensions in [Vector2(844, 390), Vector2(1280, 720)]:
		await _open(dimensions)
		await _tap("Join", "touch")
		for i in 6:
			await _tap("NextRoom", "keyboard")
		await _tap("Begin")
		assert_str(room.state.fixture).is_equal(Practice.BROKEN)
		assert_array(room.editor._targets).is_empty()
		for key in ["Defense", "Defense", "Effort", "Effort", "Quick", "Quick"]:
			await _tap(key, "keyboard")
			await S.check_frozen_layout(self, room, room.editor)
			for hidden in [
				"FloorFive",
				"Starter",
				"More",
				"Mastery",
				"Nearest",
				"Intercept",
				"BrokenRoute",
				"Charge"
			]:
				var button: Button = room.editor.find_child(hidden, true, false)
				assert_bool(button.is_visible_in_tree()).is_false()
				assert_bool(button.has_focus()).is_false()
		await _tap("LeaveSet", "touch")
		await _ordinary("keyboard")
