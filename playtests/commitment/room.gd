extends Control

const SERIF := preload("res://assets/fonts/SourceSerif4-Regular.ttf")
const SANS := preload("res://assets/fonts/Inter-Regular.ttf")
const GOLD := Color("e9bc72")
const LIGHT := Color("f6eddc")
const MUTED := Color("a1b0b5")
const TEAL := Color("79dacc")
const LINE := Color("34424a")
const RED := Color("fc9180")
const OUTCOMES := {
	Practice.DEFLECTED: "deflected",
	Practice.HIT: "hit",
	Practice.EMPTY: "miss",
	Practice.SHORTFALL: "tired"
}

var trial: PracticeTrial
var state: Dictionary
var arena := PracticeArena.new()
var editor := PracticeEditor.new()
var playing := false
var playback_rate := 1.0
var _sim: PracticeResolver
var _attempt := 0
var _profile := Practice.STARTER
var _preset := false
var _mastery := false
var _openings := {}
var _wave := true
var _fixture := Practice.WAVE_REVISION
var _health := 0.0
var _strikes := 0
var _cycles := 0
var _swings := []
var _review_index := 0
var _view := {}
var _log := RichTextLabel.new()
var _groups := {}
var _living := 0
var _marks: Array = []
var _seen: Array = []
var _status := ""
var _comparison := ""
var _body := 0.0
var _compact := false
var _cleared := false


func _ready() -> void:
	if not offline_args(OS.get_cmdline_args() + OS.get_cmdline_user_args()):
		printerr("Practice is offline. Network and Oracle options are unavailable.")
		get_tree().quit(2)
		return
	get_window().min_size = Vector2i(844, 390)
	add_child(arena)
	add_child(editor)
	add_child(_log)
	_log.add_theme_font_override("normal_font", SANS)
	_log.add_theme_font_size_override("normal_font_size", 13)
	_log.add_theme_color_override("default_color", MUTED)
	var panel := StyleBoxFlat.new()
	panel.bg_color = Color("0d151ef2")
	panel.set_content_margin_all(4)
	_log.add_theme_stylebox_override("normal", panel)
	_log.scroll_following = true
	_log.focus_mode = FOCUS_NONE
	arena.picked.connect(editor.select_target)
	arena.placed.connect(editor.select_point)
	editor.aim_changed.connect(arena.set_place)
	editor.cursor_moved.connect(arena.move_cursor)
	editor.cursor_picked.connect(arena.pick_cursor)
	arena.landed.connect(_landed)
	arena.finished.connect(_finish)
	editor.changed.connect(_edit)
	editor.committed.connect(_commit)
	editor.pilot_requested.connect(_draft)
	editor.review_requested.connect(_review_next)
	editor.retried.connect(_retry)
	editor.profile_changed.connect(_select_profile)
	editor.mastery_changed.connect(_toggle_mastery)
	editor.arrangement_changed.connect(_arrange)
	resized.connect(_layout)
	_layout()
	_start()
	if get_tree().current_scene == self:
		offer_trial(DisplayServer.get_name() == "headless" or OS.has_feature("editor"))


func offer_trial(synthetic: bool, order := []) -> void:
	trial = PracticeTrial.new()
	add_child(trial)
	trial.offer(self, synthetic, order)
	editor.paused.connect(trial.pause)
	editor.end_attempt.connect(trial.options)
	editor.leave_set.connect(trial._leave.bind("stopped"))


func practice_menu() -> void:
	editor.leave_comparison()
	arena.show()
	_profile = Practice.STARTER
	_mastery = false
	_arrange(Practice.WAVE_REVISION)


func _notification(what: int) -> void:
	if is_instance_valid(trial):
		if what in [NOTIFICATION_APPLICATION_FOCUS_OUT, NOTIFICATION_WM_WINDOW_FOCUS_OUT]:
			trial.focus(false)
		elif what in [NOTIFICATION_APPLICATION_FOCUS_IN, NOTIFICATION_WM_WINDOW_FOCUS_IN]:
			trial.focus(true)


func _exit_tree() -> void:
	if is_instance_valid(trial):
		trial.close()


func _edit(targets: Array) -> void:
	if editor.blind:
		trial.edited(editor.source)
	_preview(targets)


static func offline_args(args: PackedStringArray) -> bool:
	for arg in args:
		var key := arg.get_slice("=", 0).to_lower()
		if (
			key.begins_with("--oracle")
			or key in ["--server", "--connect", "--host", "--port", "--listen", "--join"]
		):
			return false
	return true


func _layout() -> void:
	_compact = size.y < 620 or size.x < 1000
	var pad := 8.0 if _compact else 20.0
	var top := 39.0 if _compact else 74.0
	var bottom := 6.0 if _compact else 46.0
	var width := 326.0 if _compact else clampf(size.x * 0.29, 350.0, 420.0)
	if _compact and state.get("incoming", false):
		width = 346.0
	editor.position = Vector2(size.x - width - pad, top)
	editor.size = Vector2(width, size.y - top - bottom)
	arena.position = Vector2(pad, top)
	arena.size = Vector2(editor.position.x - 3 * pad, editor.size.y - (55 if _compact else 94))
	_log.position = arena.position + Vector2(6, arena.size.y - PracticeArena.LOG_HEIGHT)
	_log.size = Vector2(arena.size.x - 12, PracticeArena.LOG_HEIGHT)
	queue_redraw()


func _arrange(fixture: String) -> void:
	if not playing and not editor.blind:
		_fixture = fixture
		_wave = fixture != Practice.REVISION
		_preset = fixture == Practice.BROKEN
		_start()


func _select_profile(profile: String) -> void:
	if not playing and not editor.blind:
		_preset = false
		_profile = profile
		_start()


func _toggle_mastery() -> void:
	if not playing and not editor.blind:
		_mastery = not _mastery
		_retry()


func _retry() -> void:
	if editor.blind:
		trial.options()
	else:
		_start()


func _start() -> void:
	if playing:
		return
	_attempt += 1
	if _preset:
		_profile = Practice.DEX
	var revision := int(state.get("revision", 0)) + 1
	var setup := Practice.comparison(_fixture, _profile, 1 if editor.blind else revision)
	var initial: Dictionary = setup.state
	var capture: PracticeEvidence
	if editor.blind:
		capture = trial.record
		setup.erase("state")
		capture.allocation = setup
	if initial.incoming:
		initial.mastery = _mastery
	_sim = PracticeResolver.new(initial, {}, capture)
	state = _sim.snapshot()
	_openings.clear()
	_health = state.get("player_hp", 0.0)
	_swings.clear()
	_strikes = 0
	_cycles = 0
	_layout()
	_living = Practice.enemies(state)
	_log.visible = false
	_log.text = ""
	_groups.clear()
	_body = state.body
	_cleared = false
	_marks = []
	_seen = []
	_status = "Choose grunts in order"
	arena.reset(state)
	editor.reset(_profile, _fixture, _mastery)
	if _preset:
		editor.route()
	else:
		_preview([])
	queue_redraw()


func _draft(tactic: String) -> void:
	if not playing and not _cleared and not editor.blind:
		var facts := PracticeWitness.pilot(state)
		editor.submit(
			PracticePilot.choose(facts, _seen.duplicate(true), tactic), true, "pilot " + tactic
		)


func _preview(targets: Array) -> void:
	if playing or _cleared:
		return
	_view = _sim.preview(state, Practice.chart(state, targets))
	_view.people = state.hp.duplicate()
	_view.origin = state.get("player", Vector2.ZERO)
	_view.remaining = maxi(0, state.tick + Practice.WINDOW - _view.ready)
	_marks = _view.marks
	_seen = []
	_status = "Choose grunts in order" if targets.is_empty() else "Planned strikes"
	if _wave:
		_status = "Plan actions" if targets.is_empty() else "Planned actions"
		_log.visible = not _marks.is_empty() or not _view.carry.is_empty()
		_log.text = _estimate()
	editor.show_preview(_view)
	arena.show_marks(_bars(), false, _view.estimates)
	queue_redraw()


func _estimate() -> String:
	return (
		(
			"Est. %d Body (+%d) · save %d ticks · strain %d → %d\n"
			% [_view.price, _view.extra, _view.saved, state.strain, _view.strain]
		)
		+ (
			"%s · recovery %d + debt %d · next window %d/%d"
			% [_view.risk, _view.ordinary, _view.debt, _view.occupancy, Practice.WINDOW]
		)
	)


func _effort_label(event: Dictionary, label: String) -> String:
	match event.phase:
		"debt":
			return "Extra recovery +%d ticks to %d" % [event.delay, event.end]
		"start":
			label += " · %d ticks" % (event.end - event.start)
			if event.has("ordinary"):
				label += " incl. %d recovery" % event.ordinary
			if event.has("push"):
				label += (
					" · pushed (+%d Body) · saved %d · strain %d"
					% [event.extra, event.saved, event.strain]
				)
		"impact":
			if event.outcome == Practice.DEFLECTED:
				label += " · stumble +%d ticks" % event.delay
	return label


func _bars() -> Array:
	var prefix: Array = [] if _view.carry.is_empty() else [_view.carry]
	return prefix + state.get("locked", []) + _marks


func _commit(targets: Array) -> void:
	if playing or _cleared:
		return
	if editor.blind:
		trial.mark("waiting")
		trial.record.origin = editor.source
	var result := _sim.resolve(state, Practice.chart(state, targets))
	if not result.valid:
		if editor.blind:
			trial.edited(editor.source)
		editor.quick.stop("Invalid chart")
		_preview(targets)
		return
	playing = true
	var source := editor.source
	editor.accepted(targets)
	_seen = []
	_swings.clear()
	_review_index = 0
	_groups.clear()
	_log.text = ""
	_log.visible = false
	if not editor.quick.held:
		editor.quick.reason = ""
	_status = "Committed"
	_comparison = ""
	if editor.blind:
		trial.accepted(targets, source)
	arena.play(result.trace, state.tick, result.state.tick, playback_rate * state.get("pace", 1.0))
	queue_redraw()


func _landed(event: Dictionary) -> void:
	editor.quick.observe(event)
	_seen.append(event)
	if _wave:
		_record(event)
	_body = event.body
	_status = "Resolving"
	queue_redraw()


func _record(event: Dictionary) -> void:
	if state.incoming:
		_active_row(event)
		return
	var label: String = event.outcome
	var who: String = event.actor
	if event.phase == "impact":
		label = OUTCOMES[event.outcome]
		who = event.target
		if event.outcome == Practice.HIT and event.hp <= 0:
			_living -= 1
	if event.phase == "start":
		label += " starts · −%d Body" % event.cost
	if event.phase == "arrival" and who == state.actor:
		label += " at %s" % event.position
	label = _effort_label(event, label)
	if event.reason:
		label += " (%s)" % event.reason
	var group := "%d  %s" % [event.tick, label]
	if not _groups.has(group):
		_groups[group] = []
	_groups[group].append(who)
	var lines := PackedStringArray()
	for key: String in _groups:
		lines.append("%s  %s" % [key, ", ".join(_groups[key])])
	_log.visible = true
	_log.text = "Observed    " + "     •     ".join(lines)


func _active_row(event: Dictionary) -> void:
	_health = event.player_hp
	var label: String = event.outcome
	var own: bool = event.actor == state.actor
	match event.phase:
		"start":
			if own and event.kind == "strike":
				_strikes += 1
			label += " starts"
			if own and event.outcome == "pass":
				label += " · ready %d" % event.end
		"pull":
			label += " · ally %s at %s · ready %d" % [event.ally, event.position, event.end]
			_comparison = (
				"Ally %s at %d · %s · ready %d" % [event.ally, event.tick, event.outcome, event.end]
			)
			if event.outcome == "pulled":
				for i in _marks.size():
					if _marks[i].start == event.start and _marks[i].has("pull"):
						_marks[i].pulled = true
						editor.show_pull(i, event.end)
				if _view.carry.get("start") == event.start:
					_view.carry.pulled = true
		"cue", "trigger":
			label += " · %s from %s" % [event.striker, Practice.DIRECTIONS[event.side]]
			if event.has("effective"):
				label += " → %d" % event.effective
		"prepare":
			label += " 70 ticks"
			if own:
				label += " · booked to %d" % event.end
		"defense":
			label += " against %s" % event.striker
			if not (own and state.mastery and event.outcome == "parry succeeded"):
				label += " · recovery to %d" % event.end
		"return":
			label += " at %s · ready %d" % [event.intended, event.end]
		"opening":
			label = "opening %s · %s" % [event.opponent, event.outcome]
			if event.expiry:
				label += " until %d" % event.expiry
			if own and event.opponent != "unseen":
				if event.expiry:
					_openings[event.opponent] = event.expiry
				else:
					_openings.erase(event.opponent)
		"complete":
			if own:
				_cycles += 1
			else:
				return
		"defeat":
			if Practice.enemy(state, event.actor):
				_living -= 1
		"sight":
			if event.outcome == "lost":
				_openings.erase(event.actor)
			if Practice.enemy(state, event.actor):
				_living += 1 if event.outcome == "seen" else -1
		"release":
			label = "released at %s (%d°)" % [event.intended, roundi(rad_to_deg(event.aim.angle()))]
		"impact":
			if own:
				_swings.append(event)
			label = (
				"%s → %s"
				% [
					OUTCOMES.get(event.outcome, event.outcome),
					event.target if event.target else "air"
				]
			)
			if own and event.has("observed"):
				label += " · %s at %s" % [event.intended, event.observed]
		"arrival":
			label += " at %s" % event.position
			if event.has("intercept"):
				label += " · guard reached lane at %d" % event.intercept
			if own and _fixture in Practice.PASSAGES and event.get("pass", false):
				var result: String = event.reason if event.reason else "Through"
				_comparison = "%s · x=%d at %d" % [result, event.position.x, event.tick]
				if event.has("intercept"):
					_comparison += " · guard %d" % event.intercept
		"rung":
			if event.delay:
				label += " +%d ticks" % event.delay
			if event.outcome == Clash.BACKLASH:
				label += " · shorter reach for 3 actions"
	if own:
		label = _effort_label(event, label)
	if event.get("damage", 0) > 0:
		label += " −%.1f HP" % event.damage
	if event.reason:
		label += " (%s)" % event.reason
	if event.get("cost", 0) > 0:
		label += " −%d Body" % event.cost
	_log.visible = true
	if _log.text.is_empty():
		_log.text = "Observed\n"
	_log.text += "%d  %s  %s\n" % [event.tick, event.actor, label]


func _finish() -> void:
	if editor.blind:
		trial.mark("waiting")
	state = _sim.snapshot()
	_openings = state.get("openings", {}).duplicate()
	_body = state.body
	var defeated: bool = state.get("terminal", "") == "defeat"
	_cleared = not state.terminal.is_empty() if state.incoming else state.hp.values().max() <= 0.0
	if _wave:
		_aftermath(defeated)
		_view = _sim.preview(state, Practice.chart(state, []))
		_marks = []
		arena.show_marks(_bars(), true, _view.estimates)
	var remaining := maxi(0, state.tick + Practice.WINDOW - state.get("ready", state.tick))
	editor.finish(_cleared, defeated, not _swings.is_empty(), remaining, state)
	if not _cleared and not _comparison.is_empty():
		editor.review_caption(_comparison)
	playing = false
	_status = "Room clear" if _cleared else "Next window"
	if defeated:
		_status = "Defeated"
	queue_redraw()
	if editor.blind:
		trial.finished(_status if _cleared else "")
	_continue_travel()


func _continue_travel() -> void:
	var quick := editor.quick
	if quick.repeatable(state, editor._targets.is_empty(), _cleared):
		var orders := [{"kind": "step", "direction": quick.direction}]
		var plan := _sim.preview(state, Practice.chart(state, orders))
		if plan.valid:
			quick.expect(state.player)
			editor.submit(orders, false, "held")
			return
		quick.stop(plan.reason)
	if not quick.reason.is_empty():
		editor.review_caption("Stopped · " + quick.reason)


func _aftermath(defeated: bool) -> void:
	var spent := 0.0
	var saved := 0
	var extra := 0.0
	for row: Dictionary in _seen:
		if row.actor == state.actor and row.phase == "start":
			spent += row.cost
			saved += row.get("saved", 0)
			extra += row.get("extra", 0.0)
	var report := "Locked · est. free %d" % state.ready
	if defeated:
		report = "Down at %d" % state.tick
	elif state.first_free >= 0:
		report = "First free %d · %.1f Body" % [state.first_free, state.free_body]
	if state.has("kill_tick"):
		report = "Last kill %d · owed %d\n" % [state.kill_tick, state.kill_debt] + report
	_log.text += "\nSpent %d Body (+%d) · saved %d motion ticks" % [spent, extra, saved]
	_log.text += "\n%s · strain %d · debt %d" % [report, state.strain, state.debt]
	_log.visible = true


func _review_next() -> void:
	if playing or _swings.is_empty():
		return
	var hit: Dictionary = _swings[_review_index]
	_review_index = (_review_index + 1) % _swings.size()
	arena.review(hit)
	var contact: String = hit.reason if hit.reason else "%s %s" % [hit.outcome, hit.target]
	editor.review_caption(
		"%s · Release %d → %d · %s" % [hit.intended, hit.release, hit.tick, contact]
	)


func _process(_delta: float) -> void:
	if playing:
		queue_redraw()


func _draw() -> void:
	if state.is_empty():
		return
	draw_rect(Rect2(Vector2.ZERO, size), Color("0b1117"))
	if trial and trial.failed:
		draw_string(SANS, Vector2(10, size.y - 4), "Local evidence incomplete", 0, -1, 14, RED)
	if trial and trial.visible:
		return
	var left := arena.position.x
	var y := 26.0 if _compact else 46.0
	var x := left + (134 if _compact else 206)
	draw_string(SERIF, Vector2(left, y), "The Descent", 0, -1, 21 if _compact else 33, LIGHT)
	draw_string(
		SANS,
		Vector2(x, y - 1),
		"◆   ACTIVE" if state.incoming else "◆   PRACTICE",
		0,
		-1,
		12 if _compact else 14,
		GOLD
	)
	if state.incoming:
		var name_text: String = Practice.DEFENSE.get(
			_fixture, "Long wave" if _fixture == Practice.ACTIVE_WAVE else "Approach"
		)
		if _fixture in Practice.FORMATIONS:
			name_text = "Flank" if _fixture == Practice.FLANK else "Split"
		if _fixture == Practice.LATE:
			name_text = "Late"
		if _fixture == Practice.BROKEN:
			name_text = "Broken route"
		if _fixture in Practice.PASSAGES:
			name_text = "Gap" if _fixture == Practice.GAP else "Sealed"
		if _fixture in Practice.CROSSINGS:
			name_text = "Crossing · Early" if _fixture == Practice.EARLY else "Crossing · Late"
		var counts := (
			"%s · %d visible · Strikes %d started / %d done"
			% [name_text, _living, _strikes, _cycles]
		)
		if _fixture in Practice.CROSSINGS:
			counts = "%s · Foes %d · Strikes %d/%d done" % [name_text, _living, _cycles, _strikes]
		if not _openings.is_empty():
			counts = (
				"%s · Open %s · Strikes %d/%d done"
				% [name_text, ", ".join(_openings.keys()), _cycles, _strikes]
			)
		draw_string(SANS, Vector2(x + 108, y - 1), counts, 0, -1, 12 if _compact else 15, LIGHT)
	elif _wave:
		var reminder := "Long wave  ·  %d/9 alive  ·  Grunts can’t attack or react" % _living
		if _fixture == Practice.SOLO:
			reminder = "Solo grunt · %d/1 alive · No attacks or reactions" % _living
		draw_string(SANS, Vector2(x + 112, y - 1), reminder, 0, -1, 12 if _compact else 15, LIGHT)
	else:
		draw_string(
			SANS,
			Vector2(x + 112, y - 1),
			"Stationary four  ·  Grunts can’t attack or react",
			0,
			-1,
			12 if _compact else 15,
			LIGHT
		)
	var stats := (
		"Window %02d      •      Body %d / %d"
		% [state.window if _cleared else state.window + 1, floori(_body), Practice.BODY.max_body]
	)
	if state.incoming:
		stats = "HP %d  ·  Body %.1f  ·  Tick %d" % [ceili(_health), _body, arena.elapsed_tick()]
	var fighter := ("" if _profile == Practice.STARTER else "F5 ") + _profile
	stats = (trial.alias_name if editor.blind else fighter) + " · " + stats
	var stat_size := 12 if _compact else 15
	draw_string(
		SANS,
		Vector2(size.x - left - SANS.get_string_size(stats, 0, -1, stat_size).x, y),
		stats,
		0,
		-1,
		stat_size,
		TEAL
	)
	_draw_timeline()
	if not _compact:
		var hints := (
			"Quick   Arrows / A–I / W     Shift   Append     Tab + Space   Controls     "
			+ "Right click   Strike     Backspace   Undo     Enter   Commit     R   Retry"
		)
		draw_string(SANS, Vector2(left, size.y - 17), hints, 0, -1, 14, MUTED)


func _draw_timeline() -> void:
	var x := arena.position.x
	var w := arena.size.x
	var y := arena.position.y + arena.size.y + (19 if _compact else 32)
	var font_size := 13 if _compact else 16
	var ink := TEAL if _cleared else LIGHT
	var caption := "Try %d · %s" % [_attempt, _status] if _wave else _status
	draw_string(SANS, Vector2(x, y), caption, 0, -1, font_size, ink)
	if _wave:
		_wave_timeline(x, w, y, font_size)
		return
	var summary := ""
	for hit: Dictionary in _seen:
		var label: String = OUTCOMES[hit.outcome]
		summary += "    %s %s" % [hit.target, label]
	draw_string(SANS, Vector2(x, y), summary, HORIZONTAL_ALIGNMENT_RIGHT, w, font_size, MUTED)
	y += 19 if _compact else 32
	draw_rect(Rect2(x, y - 2, w, 4), LINE)
	var base := int(state.tick) - (Practice.WINDOW if not playing and not _seen.is_empty() else 0)
	var scale_x := w / Practice.WINDOW
	for i in _marks.size():
		var mark: Dictionary = _marks[i]
		if mark.get("outside", false):
			continue
		var start := x + (int(mark.start) - base) * scale_x
		var impact := x + (int(mark.impact) - base) * scale_x
		var end := x + (int(mark.end) - base) * scale_x
		var color := GOLD
		if i < _seen.size():
			color = TEAL if _seen[i].outcome == Practice.HIT else RED
		draw_rect(Rect2(start + 1, y - 4, impact - start - 1, 8), color.darkened(0.25))
		draw_rect(Rect2(impact, y - 4, end - impact - 2, 8), color.darkened(0.64))
		draw_circle(Vector2(impact, y), font_size, color, true, -1, true)
		draw_string(
			SANS,
			Vector2(impact - font_size, y + 5),
			mark.target,
			HORIZONTAL_ALIGNMENT_CENTER,
			2 * font_size,
			font_size,
			Color("111920")
		)
	if playing:
		var pos := x + (arena.elapsed_tick() - base) * scale_x
		draw_line(Vector2(pos, y - 16), Vector2(pos, y + 16), LIGHT, 2)


func _recovery_bar(first: float, last: float, y: float) -> void:
	draw_rect(Rect2(first, y - 5, maxf(0, last - first), 10), RED)
	for x in range(ceili(first), floori(last) - 4, 6):
		draw_line(Vector2(x, y + 5), Vector2(x + 4, y - 5), LINE, 2)


func _wave_timeline(x: float, w: float, y: float, px: int) -> void:
	var summary := "Est. exposure %d ticks   ·   Ready %d" % [_view.exposure, _view.ready]
	if not _view.carry.is_empty():
		summary = "Locked %d ticks · " % (state.ready - state.tick) + summary
		if state.incoming or _view.carry.phase == "stumble":
			summary = (
				"Locked %d ticks · %s · Ready %d"
				% [
					state.ready - state.tick,
					_view.carry.get("phase", _view.carry.kind),
					_view.ready
				]
			)
	if _view.ready > state.tick + Practice.WINDOW:
		summary += "  (carry)"
	if state.incoming and _cleared:
		summary = "Review or retry" if not _swings.is_empty() else "Retry"
	if _seen.size() and not playing and state.first_free >= 0:
		summary = "First free %d · %.1f Body" % [state.first_free, state.free_body]
	var available := w - SANS.get_string_size("Try %d · %s" % [_attempt, _status], 0, -1, px).x - 10
	var font_size := px
	while font_size > 10 and SANS.get_string_size(summary, 0, -1, font_size).x > available:
		font_size -= 1
	draw_string(SANS, Vector2(x, y), summary, HORIZONTAL_ALIGNMENT_RIGHT, w, font_size, TEAL)
	y += 19 if _compact else 32
	var scale_x := w / Practice.WINDOW
	draw_rect(Rect2(x, y - 2, w, 4), LINE)
	var bars := _bars()
	for i in bars.size():
		var mark: Dictionary = bars[i]
		if mark.get("outside", false):
			continue
		var locked: bool = mark.get("locked", false) or mark.start < state.tick
		var first := x + maxi(0, mark.start - state.tick) * scale_x
		var last := x + mini(Practice.WINDOW, mark.end - state.tick) * scale_x
		var color := MUTED if locked else (GOLD if mark.kind == "strike" else TEAL)
		draw_rect(Rect2(first, y - 5, maxf(0, last - first - 2), 10), color.darkened(0.45))
		if mark.kind == "debt":
			_recovery_bar(first, last, y)
			continue
		if mark.has("recovery") and not locked:
			var debt_end := minf(x + w, last + mark.recovery * scale_x)
			_recovery_bar(last, debt_end, y)
		var text: String = Practice.DIRECTIONS[mark.direction] if mark.kind == "step" else "Wait"
		var at := (first + last) * 0.5
		if mark.kind == "reserve":
			text = mark.response.capitalize()
			draw_rect(
				Rect2(first, y - 6, minf(last - first, PreparedDefense.PREP * scale_x), 12), GOLD
			)
		elif mark.kind in ["parry", "dodge", "stagger"]:
			text = mark.kind.capitalize()
		elif mark.has("pass"):
			text = "Pass"
		elif mark.get("pulled", false):
			text = "Pulled"
		elif mark.kind == "strike":
			if mark.impact < state.tick or mark.impact > state.tick + Practice.WINDOW:
				continue
			at = x + (mark.impact - state.tick) * scale_x
			var number := i + 1 - (bars.size() - _marks.size())
			text = ("•" if locked else str(number)) + mark.get("target", "◎")
			draw_circle(Vector2(at, y), 5, color)
		var width := SANS.get_string_size(text, 0, -1, px).x + 6
		at = clampf(at, x + width / 2, x + w - width / 2)
		draw_rect(Rect2(at - width / 2, y - px, width, 2 * px), color)
		draw_string(
			SANS,
			Vector2(at - width / 2, y + px * 0.36),
			text,
			HORIZONTAL_ALIGNMENT_CENTER,
			width,
			px,
			Color("10171e")
		)
	if playing:
		var pos := x + minf(w, (arena.elapsed_tick() - state.tick) * scale_x)
		draw_line(Vector2(pos, y - 16), Vector2(pos, y + 16), LIGHT, 2)
