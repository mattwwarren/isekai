extends SceneTree

## Run after autoload registration. No editor, account or campaign entry.
var _practice: Script
var _practice_evidence: Script
var _practice_resolver: Script
var _practice_trial: Script
var _practice_pilot: Script
var _practice_witness: Script
var _arena: Script
var _landed := []
var _finishes := 0


func _initialize() -> void:
	_run.call_deferred()


func _run() -> void:
	_practice = load("res://commitment/practice.gd")
	_practice_evidence = load("res://commitment/evaluation/practice_evidence.gd")
	_practice_resolver = load("res://commitment/sim/practice_resolver.gd")
	_practice_trial = load("res://commitment/evaluation/practice_trial.gd")
	_practice_pilot = load("res://commitment/editor/practice_pilot.gd")
	_practice_witness = load("res://commitment/sim/practice_witness.gd")
	_arena = load("res://commitment/playback/arena.gd")
	var args := OS.get_cmdline_user_args()
	var report := {}
	var failure := ""
	match args[0]:
		"inspect":
			failure = await _inspect(args[1], report)
		"replay":
			failure = _practice_evidence.replay(args[1], report)
		"capture", "compare":
			failure = await _play(args[1], args[0] == "capture", report)
		"controls":
			failure = _controls(args[1], report)
		_:
			failure = "Unknown mode"
	if failure or report.get("checked", 0) <= 0:
		printerr(
			"Replay failed after ",
			report.get("checked", 0),
			" checks: ",
			failure if failure else "no comparisons"
		)
		quit(1)
		return
	print("Checked ", report.checked, " · ", args[0])
	quit(0)


func _play(directory: String, capture: bool, report: Dictionary) -> String:
	var initial: Dictionary = _practice.active(_practice.APPROACH, true)
	var record: RefCounted = _practice_evidence.new(directory if capture else "")
	var sim: RefCounted = _practice_resolver.new(initial, {}, record, not capture)
	var view: Dictionary = sim.snapshot()
	var chart: Dictionary = _practice.chart(
		view, [{"kind": "strike", "target": "A"}, {"kind": "strike", "target": "B"}]
	)
	var result: Dictionary = sim.resolve(view, chart)
	if (
		not result.valid
		or record.failed
		or result.trace.is_empty()
		or sim.resolve(view, chart) != result
	):
		return "Missing trace, failed capture or changed receipt"
	var expected := RecordCodec.read(directory + "/window-0.json")
	var difference: String = _practice_evidence.compare(expected, record.windows[0])
	if difference:
		return difference
	var arena: Control = _arena.new()
	root.add_child(arena)
	arena.size = Vector2(460, 290)
	arena.landed.connect(func(row): _landed.append(row))
	arena.finished.connect(func(): _finishes += 1)
	for rate in [0.5, 1.0, 2.0]:
		_landed.clear()
		_finishes = 0
		arena.reset(view)
		arena.play(result.trace, view.tick, result.state.tick, rate)
		await arena.finished
		await process_frame
		if _finishes != 1 or _landed != result.trace:
			arena.free()
			return "Playback delivery mismatch at " + str(rate)
		report.checked = report.get("checked", 0) + _landed.size() + expected.instants.size()
	arena.free()
	return ""


func _controls(directory: String, report: Dictionary) -> String:
	var index := {"synthetic": true, "trials": []}
	for layout: String in _practice_trial.ROOMS.values():
		for profile: String in _practice.PLACEMENTS:
			var fixed := [{"kind": "strike", "target": "A"}]
			if layout == _practice.REVISION:
				fixed = ["A"]
			elif layout in [_practice.ACTIVE_WAVE, _practice.WAVE_REVISION]:
				fixed = [{"kind": "strike", "target": "E"}]
			elif layout in _practice.PASSAGES:
				fixed = [{"kind": "step", "direction": Vector2i.RIGHT, "pass": true}]
			elif layout in _practice.CROSSINGS:
				fixed[0].pull = true
			if not _trial(directory, index, layout, profile, "fixed", fixed):
				return "Fixed control failed"
			if layout in _practice.CROSSINGS:
				continue
			for tactic in ["nearest", "intercept"]:
				if not _trial(directory, index, layout, profile, tactic, []):
					return "Pilot control failed"
				var order: Array = index.trials.back().charts.front()
				for receiver: String in _practice.PLACEMENTS:
					if not _trial(
						directory,
						index,
						layout,
						receiver,
						"exchange " + profile + " " + tactic,
						order
					):
						return "Exchange failed"
	if index.trials.size() != 985 or not _prior_controls(directory, index):
		return "Incomplete controls"
	if not RecordCodec.write(directory + "/controls.json", index):
		return "Control index write failed"
	report.checked = index.trials.size()
	return ""


func _prior_controls(directory: String, index: Dictionary) -> bool:
	var support: Script = load("res://commitment/tests/commitment_support.gd")
	var comparisons := [
		[_practice.REVISION, "stationary", [["B", "A"]]],
		[_practice.REVISION, "fast order", [["B", "A", "D", "C"]]],
		[_practice.REVISION, "paid miss", [["B", "B"]]],
		[_practice.BROKEN, "always", [support.route("always")]],
		[_practice.BROKEN, "if reached", [support.route("reached")]],
		[_practice.DUEL, "counterfighters", [[support.reserve(1260), support.strike("A")]]],
		[_practice.CHARGE, "mastery", [[support.reserve()]]],
		[_practice.WAVE_REVISION, "deflection", [support.burst("DEGCF"), [{"kind": "wait"}]]]
	]
	for layout in [_practice.APPROACH, _practice.LATE]:
		comparisons.append([layout, "interception", [["A", "B", "D", "C"].map(support.strike)]])
	for layout in [_practice.CHARGE, _practice.WAITING, _practice.SPACED]:
		for repeat in [false, true]:
			var bar: Dictionary = support.reserve(1400, Vector2i.ZERO, repeat)
			comparisons.append([layout, "repeat" if repeat else "once", [[bar]]])
	for push in [false, true]:
		var route := []
		for group in ["DEFC", "GB", "H", "", "AI"]:
			var orders: Array = (
				support.burst(group) if push else Array(group.split("")).map(support.strike)
			)
			route.append([{"kind": "wait"}] if group.is_empty() else orders)
		comparisons.append([_practice.WAVE_REVISION, "pushed" if push else "comfortable", route])
	for item in comparisons:
		for profile in _practice.PLACEMENTS:
			if not _trial(directory, index, item[0], profile, "control " + item[1], item[2]):
				return false
	return true


func _trial(
	directory: String,
	index: Dictionary,
	layout: String,
	profile: String,
	policy: String,
	fixed: Array
) -> bool:
	var entry := {
		"id": index.trials.size(),
		"layout": layout,
		"profile": profile,
		"policy": policy,
		"charts": [],
		"status": "unfinished"
	}
	index.trials.append(entry)
	var record: RefCounted = _practice_evidence.new(directory + "/attempt-%d" % entry.id)
	record.stream = true
	var setup: Dictionary = _practice.comparison(layout, profile)
	var initial: Dictionary = setup.state
	setup.erase("state")
	record.allocation = setup
	if policy == "control mastery":
		initial.mastery = true
	var sim: RefCounted = _practice_resolver.new(initial, {}, record)
	var history := []
	var sequence := policy.begins_with("control ")
	var spans := fixed.size() if sequence else (3 if fixed.is_empty() else 1)
	for i in spans:
		var view: Dictionary = sim.snapshot()
		var actions: Array = fixed[i] if sequence else fixed
		if fixed.is_empty():
			actions = _practice_pilot.choose(_practice_witness.pilot(view), history, policy)
		entry.charts.append(actions)
		record.origin = policy
		var result: Dictionary = sim.resolve(view, _practice.chart(view, actions))
		if not result.valid:
			entry.status = "rejected"
			entry.reason = result.reason
			return (
				(sequence or policy.begins_with("exchange"))
				and not record.failed
				and not result.reason.is_empty()
			)
		history = result.trace
		if result.state.get("terminal", "") != "" or result.state.hp.values().max() == 0:
			entry.status = result.state.get("terminal", "clear")
			break
	return not record.failed


func _inspect(directory: String, report: Dictionary) -> String:
	var room: Control = load("res://commitment/room.tscn").instantiate()
	root.add_child(room)
	for dimensions in [Vector2i(844, 390), Vector2i(1280, 720)]:
		root.size = dimensions
		room._arrange(_practice.WAVE_REVISION)
		room._select_profile(_practice.STARTER)
		for button in ["More", "Unspent", "Quick", "QuickBack"]:
			await process_frame
			room.editor.find_child(button, true, false).pressed.emit()
		await room.arena.finished
		await process_frame
		await RenderingServer.frame_post_draw
		var frame := root.get_texture().get_image()
		if (
			frame.get_size() != dimensions
			or frame.save_png(directory + "/wave-%d.png" % dimensions.x) != OK
		):
			return "Missing rendered preview"
		report.checked = report.get("checked", 0) + 1
	room.free()
	return ""
