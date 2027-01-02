class_name PracticeEditor
extends Control

signal paused
signal end_attempt
signal leave_set
signal changed(targets: Array)
signal committed(targets: Array)
signal arrangement_changed(fixture: String)
signal aim_changed(place: bool)
signal mastery_changed
signal review_requested
signal retried
signal profile_changed(profile: String)
signal cursor_moved(direction: Vector2i)
signal cursor_picked
signal pilot_requested(tactic: String)

const SPANS := [0, 700, 280, 1260]
const SIDES := [Vector2i.ZERO, Vector2i.LEFT, Vector2i.RIGHT, Vector2i.UP, Vector2i.DOWN]
const INTER := preload("res://assets/fonts/Inter-Regular.ttf")
const SERIF := preload("res://assets/fonts/SourceSerif4-Regular.ttf")
const INK := Color("#121920")
const IVORY := Color("#f6efdc")
const BRASS := Color("#e9bc72")
const TEAL := Color("#79dacc")
const SOFT := Color("#b3c2cb")
const WARN := Color("#ffa68e")

var blind := false
var source := "hand"
var quick := QuickControls.new()
var origin := Vector2.ZERO
var _set_bar: HBoxContainer
var _targets: Array = []
var _locked := false
var _valid := false
var _outside := false
var _profile := Practice.STARTER
var _profile_buttons := {}
var _more := false
var _quick_page := false
var _quick_button: Button
var _more_button: Button
var _layouts: HBoxContainer
var _arrangements: HBoxContainer
var _finished := false
var _has_swings := false
var _cleared := false
var _column := VBoxContainer.new()
var _wave := false
var _fixture := Practice.REVISION
var _active := false
var _choices := {}
var _effort: Button
var _effort_bar: HBoxContainer
var _editing_effort := false
var _push := {"step": false, "strike": false}
var _defending := false
var _panel: Array[HBoxContainer] = []
var _toggle: Button
var _buttons := {}
var _profiles: HBoxContainer
var _span := 0
var _remaining := 0
var _side := 0
var _evade := 0
var _repeat := false
var _dodge := false
var _variants: HBoxContainer
var _trials: HBoxContainer
var _crossing: Button
var _sealed: Button
var _late: Button
var _pass_button: Button
var _pull_button: Button
var _pull := false
var _aim: HBoxContainer
var _person: Button
var _place: Button
var _reuse: Button
var _review: Button
var _previous := {}
var _people := {}
var _at_place := false
var _movement: HBoxContainer
var _undo_button: Button
var _clear_button: Button
var _commit_button: Button
var _retry_button: Button
var _rows := VBoxContainer.new()
var _status: Label
var _heading: Label
var _empty: Label


func _ready() -> void:
	var background := Panel.new()
	background.add_theme_stylebox_override("panel", _style(INK, Color("#33414a")))
	add_child(background)
	background.set_anchors_and_offsets_preset(PRESET_FULL_RECT)
	add_child(_column)
	_column.set_anchors_and_offsets_preset(PRESET_FULL_RECT)
	quick.build(self)
	_set_bar = _bar()
	_button(_set_bar, "Pause", paused.emit)
	_button(_set_bar, "End attempt", end_attempt.emit).name = "EndAttempt"
	_button(_set_bar, "Leave set", leave_set.emit).name = "LeaveSet"
	var arrangements := _bar()
	_arrangements = arrangements
	arrangements.add_theme_constant_override("separation", 2)
	_choice(arrangements, "Long wave", "LongWave", Practice.WAVE_REVISION)
	_choice(arrangements, "Stationary", "StationaryFour", Practice.REVISION)
	_choice(arrangements, "Active wave", "ActiveWave", Practice.ACTIVE_WAVE)
	_choice(arrangements, "Approach", "Approach", Practice.APPROACH)
	_variants = _bar()
	_choice(_variants, "On time", "OnTime", Practice.APPROACH)
	_choice(_variants, "One tick late", "Late", Practice.LATE)
	_choice(_variants, "Broken route", "BrokenRoute", Practice.BROKEN)
	_trial_controls()
	_profiles = _bar()
	for profile: String in Practice.PLACEMENTS:
		var button := _button(_profiles, profile, profile_changed.emit.bind(profile))
		button.add_theme_font_size_override("font_size", 12)
		_profile_buttons[profile] = button
	_profile_buttons[Practice.DEX].name = "FloorFive"
	_more_button = _button(_profiles, "More", _switch_more)
	_layouts = _bar()
	_choice(_layouts, "Solo grunt", "Solo", Practice.SOLO)
	_choice(_layouts, "Flank", "Flank", Practice.FLANK)
	_choice(_layouts, "Split", "Split", Practice.SPLIT)
	_effort_bar = _bar()
	for kind: String in ["all", "step", "strike"]:
		var button := _button(_effort_bar, kind, _toggle_effort.bind(kind))
		button.name = {"all": "PushAll", "step": "PushMove", "strike": "PushStrike"}[kind]
		button.add_theme_font_size_override("font_size", 13)
	_defense_controls()
	_aim = _bar()
	_person = _button(_aim, "Person", _mode.bind(false))
	_place = _button(_aim, "Place", _mode.bind(true))
	_review = _button(_aim, "Review", func(): review_requested.emit())
	_movement = _bar()
	_movement.add_theme_constant_override("separation", 3)
	for direction: Vector2i in Practice.DIRECTIONS:
		var step := {"kind": "step", "direction": direction}
		var button := _button(_movement, Practice.DIRECTIONS[direction], _append.bind(step))
		button.add_theme_font_size_override("font_size", 13)
	_button(_movement, "Wait", _append.bind({"kind": "wait"}))
	var title := _bar()
	_heading = _label(title, "Strike order", 23, IVORY)
	_heading.add_theme_font_override("font", SERIF)
	_effort = _button(title, "Effort", _open_effort)
	_toggle = _button(title, "Defense", _switch_panel)
	_undo_button = _button(title, "Undo", _undo)
	_clear_button = _button(title, "Clear", _clear)
	_empty = _label(
		_column, "Click a target to add a strike.\nChoose more in order, then commit.", 15, SOFT
	)
	_empty.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_empty.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	_empty.size_flags_vertical = SIZE_EXPAND_FILL
	var scroll := ScrollContainer.new()
	scroll.follow_focus = true
	scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	scroll.size_flags_vertical = SIZE_EXPAND_FILL
	_column.add_child(scroll)
	_rows.size_flags_horizontal = SIZE_EXPAND_FILL
	scroll.add_child(_rows)
	_status = _label(_column, "", 14, TEAL)
	_status.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	var actions := _bar()
	_retry_button = _button(actions, "Retry", func(): retried.emit())
	_reuse = _button(actions, "Reuse", _restore)
	_quick_button = _button(actions, "Quick", _switch_quick)
	_commit_button = _button(actions, "Commit", _commit)
	_commit_button.size_flags_stretch_ratio = 2.5
	_commit_button.add_theme_font_size_override("font_size", 18)
	for state in ["normal", "hover", "pressed"]:
		var fill := BRASS.lightened(0.18) if state == "hover" else BRASS
		_commit_button.add_theme_stylebox_override(state, _style(fill, fill))
		if state != "normal":
			_commit_button.add_theme_color_override("font_%s_color" % state, INK)
	_commit_button.add_theme_color_override("font_color", INK)
	_commit_button.add_theme_color_override("font_focus_color", INK)
	resized.connect(_layout)
	_layout()
	reset(Practice.STARTER)


func _switch_more() -> void:
	if not _locked:
		_more = not _more
		_panel_state()


func _switch_quick() -> void:
	if _locked:
		quick.stop("Stop")
		return
	_quick_page = not _quick_page
	_defending = false
	_editing_effort = false
	if _at_place:
		_mode(false)
	_panel_state()


func _pages() -> void:
	_arrangements.visible = not _more and not _quick_page
	_layouts.visible = _more and not _quick_page
	_more_button.text = "Back ‹" if _more else "More ›"
	var labels := {
		Practice.STARTER: "Starter",
		Practice.DEX: "F5 +20 Dex +1 Str",
		Practice.STR: "+20 Str +1 Dex",
		Practice.BALANCED: "7 each",
		Practice.UNSPENT: "21 free"
	}
	for profile: String in _profile_buttons:
		var button: Button = _profile_buttons[profile]
		button.visible = _more == (profile not in [Practice.STARTER, Practice.DEX])
		button.text = (("✓ " if profile == _profile else "") + labels[profile])
		button.disabled = _locked or (profile == _profile and _fixture != Practice.BROKEN)
		button.tooltip_text = (
			profile + " · Dex / Str / Con added " + str(Practice.PLACEMENTS[profile])
		)
	_quick_button.disabled = (
		(_locked and (not quick.held or _quick_page))
		or (not _quick_page and not _targets.is_empty() and not quick.held)
	)
	_quick_button.text = "Edit" if _quick_page else ("Stop" if quick.held else "Quick")
	quick.display(_quick_page, _wave, not _locked and not _cleared and _targets.is_empty(), _people)
	_aim.visible = _active and not _quick_page
	_movement.visible = _wave and not _quick_page
	if _quick_page and not _wave:
		_empty.text = "A–D strike now · Shift + letter adds.\nDraft a plan to edit before committing."
	elif _quick_page:
		_empty.text = "Hold to travel. Release to stop.\nArrows · A–I strike · W wait · Esc stop"
	else:
		_empty.text = "Tap a target or Shift + letter to add.\nMore for fighters & rooms · Quick to act."


func _trial_controls() -> void:
	_trials = _bar()
	_trials.add_theme_constant_override("separation", 3)
	_choice(_trials, "Gap", "Gap", Practice.GAP)
	_sealed = _choice(_trials, "Sealed", "Sealed", Practice.SEALED)
	_crossing = _choice(_trials, "Crossing", "Crossing", Practice.EARLY)
	_late = _choice(_trials, "Late", "CrossLate", Practice.CROSS_LATE)
	var step := {"kind": "step", "direction": Vector2i.RIGHT, "pass": true}
	_pass_button = _button(_trials, "Pass", _append.bind(step))
	_pull_button = _button(_trials, "Pull", _toggle_pull)
	_pull_button.add_theme_font_size_override("font_size", 13)


func _toggle_pull() -> void:
	if not _pull_button.disabled:
		_pull = not _pull
		_panel_state()


func _defense_controls() -> void:
	_panel = [_bar(), _bar(), _bar()]
	for fixture: String in Practice.DEFENSE:
		var label: String = Practice.DEFENSE[fixture]
		_choice(_panel[0], label, label, fixture)
	for key: String in ["Mastery", "Response", "Evade", "Repeat", "Priority", "Span", "Reserve"]:
		var bar := _panel[1] if key in ["Mastery", "Response", "Evade", "Repeat"] else _panel[2]
		var button := _button(bar, key, _configure.bind(key))
		button.add_theme_font_size_override("font_size", 13)
		_buttons[key] = button
	_buttons.Mastery.text = "Novice"
	_buttons.Priority.tooltip_text = "Prefer this side on a tie. Otherwise answer the first."
	_buttons.Span.tooltip_text = "Cycle fixed ticks or reserve the rest of this window."
	_buttons.Reserve.tooltip_text = "Include 70 ticks to prepare. Pay only for actual responses."


func _open_effort() -> void:
	if _locked or _cleared:
		return
	_more = false
	_quick_page = false
	_editing_effort = not _editing_effort
	_defending = false
	_panel_state()


func _set_push(action: Dictionary, enabled: bool) -> void:
	if enabled:
		action.push = true
	else:
		action.erase("push")


func _toggle_effort(kind: String) -> void:
	if _locked or _cleared:
		return
	var enabled: bool = not (_push.step and _push.strike) if kind == "all" else not _push[kind]
	for motion: String in _push:
		if motion == kind or kind == "all":
			_push[motion] = enabled
	for action: Dictionary in _targets:
		if action.kind in _push and (kind == "all" or action.kind == kind):
			_set_push(action, enabled)
	_panel_state()
	if not _targets.is_empty():
		_edited()


func _toggle_row(index: int) -> void:
	if _locked or _finished:
		return
	var action: Dictionary = _targets[index]
	_set_push(action, not action.has("push"))
	_edited()


func _switch_panel() -> void:
	if _locked:
		return
	_editing_effort = false
	_more = false
	_quick_page = false
	_defending = not _defending
	_panel_state()


func _panel_state() -> void:
	_pages()
	var gap := _fixture in Practice.PASSAGES
	var crossing := _fixture in Practice.CROSSINGS
	_trials.visible = _active and not _defending and not _quick_page
	_sealed.visible = gap
	_pass_button.visible = gap
	_pass_button.disabled = _locked or _outside or _cleared
	_crossing.text = "Crossing · Early" if crossing else "Crossing"
	_late.visible = crossing
	_pull_button.visible = crossing
	_pull_button.disabled = _locked or _cleared
	_pull_button.text = "Pull if ally: On" if _pull else "Pull if ally: Off"
	if _active and not _quick_page:
		_empty.text = (
			"Reserve a span, then commit.\nFirst answers the earliest threat."
			if _defending
			else "Person tracks a fighter. Place fixes aim.\nDefense opens charge and parry setups."
		)
		if gap and not _defending:
			_empty.text = "Pass races the guard through the lane.\nCompare Starter and Floor five."
		if crossing and not _defending:
			_empty.text = "Starter · Turn on Pull, then strike A.\nTry Late with Reuse."
	_toggle.visible = _active
	_toggle.text = "Actions" if _defending else "Defense"
	_effort.visible = _wave
	_effort.disabled = _locked or _cleared
	_effort.text = "Profiles" if _editing_effort else "Effort"
	_effort_bar.visible = _editing_effort
	_effort_bar.get_child(0).text = "Ease all" if _push.step and _push.strike else "Push all"
	_effort_bar.get_child(1).text = "Move · Push" if _push.step else "Move · Easy"
	_effort_bar.get_child(2).text = "Strike · Push" if _push.strike else "Strike · Easy"
	for button: Button in _effort_bar.get_children():
		button.disabled = _locked or _cleared
	_profiles.visible = not _defending and not _editing_effort and not _quick_page
	_variants.visible = (
		not _quick_page
		and not _defending
		and _fixture in [Practice.APPROACH, Practice.LATE, Practice.BROKEN]
	)
	for bar in _panel:
		bar.visible = _defending
	_buttons.Response.text = "Dodge" if _dodge else "Parry"
	_buttons.Evade.visible = _dodge
	_buttons.Evade.text = Practice.DIRECTIONS[Practice.DIRECTIONS.keys()[_evade]]
	_buttons.Priority.text = (
		"First" if _side == 0 else "Prefer " + Practice.DIRECTIONS[SIDES[_side]]
	)
	_buttons.Repeat.text = "Repeat" if _repeat else "Once"
	_buttons.Span.text = "Rest %d" % _remaining if _span == 0 else "%d ticks" % SPANS[_span]
	_buttons.Reserve.disabled = (
		_locked or _cleared or _outside or _remaining <= 0 or SPANS[_span] > _remaining
	)
	_set_bar.visible = blind
	for button: Button in _set_bar.get_children():
		button.disabled = _locked
	_buttons.Mastery.visible = not blind
	_buttons.Mastery.tooltip_text = "Switch capability and restart. Reuse restores your last plan."
	for choice: Button in _choices:
		choice.visible = (
			not blind
			and (
				choice not in [_sealed, _late]
				or (choice == _sealed and gap)
				or (choice == _late and crossing)
			)
		)
	if blind:
		for bar in [_arrangements, _layouts, _profiles, _variants, quick._pilots, _panel[0]]:
			bar.hide()
		for profile: Button in _profile_buttons.values():
			profile.text = ""
			profile.tooltip_text = ""
		_buttons.Mastery.tooltip_text = ""
		_trials.visible = _trials.visible and (gap or crossing)
		_empty.text = "Tap a target to add. Quick acts now.\nTab moves focus. Space selects."
		if _editing_effort:
			_effort.text = "Done"


func _configure(key: String) -> void:
	if _locked or _buttons[key].disabled:
		return
	match key:
		"Mastery":
			mastery_changed.emit()
		"Response":
			_dodge = not _dodge
		"Evade":
			_evade = (_evade + 1) % Practice.DIRECTIONS.size()
		"Repeat":
			_repeat = not _repeat
		"Priority":
			_side = (_side + 1) % SIDES.size()
		"Span":
			_span = (_span + 1) % SPANS.size()
		"Reserve":
			var intent := {
				"kind": "reserve",
				"response": "dodge" if _dodge else "parry",
				"span": _remaining if _span == 0 else SPANS[_span],
				"prefer": SIDES[_side],
				"repeat": _repeat
			}
			if _dodge:
				intent.evade = Practice.DIRECTIONS.keys()[_evade]
			_append(intent)
	_panel_state()


func _layout() -> void:
	var compact := size.y < 460 or size.x < 340
	_column.set_anchors_and_offsets_preset(
		PRESET_FULL_RECT, PRESET_MODE_MINSIZE, 8 if compact else 18
	)
	_column.add_theme_constant_override("separation", 3 if compact else 12)
	_heading.add_theme_font_size_override("font_size", 19 if compact else 23)
	_rows.add_theme_constant_override("separation", 2 if compact else 10)
	for button: Button in _column.find_children("*", "Button", true, false):
		if button.get_parent().get_parent() != _rows:
			button.custom_minimum_size.y = 27 if compact and _active else 32
	_commit_button.custom_minimum_size.y = 32 if compact else 50


func _highlight(selected: Button, other: Button) -> void:
	selected.add_theme_stylebox_override("disabled", _style(Color("#203c3e"), TEAL))
	selected.add_theme_color_override("font_disabled_color", TEAL)
	other.add_theme_stylebox_override("disabled", _retry_button.get_theme_stylebox("disabled"))
	other.add_theme_color_override(
		"font_disabled_color", _retry_button.get_theme_color("font_disabled_color")
	)


func _choice(bar: HBoxContainer, caption: String, key: String, fixture: String) -> Button:
	var button := _button(bar, caption, func(): arrangement_changed.emit(fixture))
	button.name = key
	button.add_theme_font_size_override("font_size", 12)
	_choices[button] = fixture
	return button


func _mode(place: bool) -> void:
	if _locked or _cleared:
		return
	_at_place = place
	aim_changed.emit(place)
	set_locked(false)
	if place:
		_message("Tap field or arrows + P to aim.", SOFT)
	else:
		_message("Tap a fighter or Shift + letter to add.", SOFT)


func _restore() -> void:
	if _reuse.disabled:
		return
	_targets = _previous[_wave].duplicate(true)
	_quick_page = false
	_finished = false
	_edited("reuse")


func select_point(point: Vector2, quick: bool) -> void:
	if _active and _at_place and (not quick or _targets.is_empty()):
		_append({"kind": "strike", "point": point}, quick)


func _edited(entry := "") -> void:
	if entry:
		source = entry
	elif _targets.is_empty():
		source = "hand"
	elif source != "hand" and not source.begins_with("edited "):
		source = "edited " + source
	changed.emit(_targets.duplicate(true))


func leave_comparison() -> void:
	blind = false
	_previous.clear()
	_defending = false
	_span = 0
	_side = 0
	_evade = 0
	_repeat = false
	_dodge = false
	show()


func reset(profile: String, fixture := Practice.REVISION, mastery := false) -> void:
	source = "hand"
	quick.stop("Restart")
	quick.reason = ""
	_profile = profile
	_more = false
	_quick_page = false
	_wave = fixture != Practice.REVISION
	_active = fixture not in [Practice.REVISION, Practice.WAVE_REVISION, Practice.SOLO]
	_fixture = fixture
	_at_place = false
	_pull = false
	_editing_effort = false
	_push = {"step": false, "strike": false}
	_defending = _active and _defending
	_buttons.Mastery.text = "Mastery" if mastery else "Novice"
	_targets.clear()
	_finished = false
	_cleared = false
	_locked = false
	show_preview({"marks": [], "valid": false, "reason": ""})
	_layout()


func route() -> void:
	if blind or _locked or _fixture != Practice.BROKEN:
		return
	_targets = [
		{"kind": "strike", "target": "A"},
		{"kind": "step", "direction": Vector2i.LEFT},
		{"kind": "strike", "target": "B", "section": "always"},
		{"kind": "wait", "section": "always"}
	]
	_edited("preset")


func select_target(id: String, quick: bool) -> void:
	if _at_place or (quick and not _targets.is_empty()):
		return
	_append({"kind": "strike", "target": id} if _wave else id, quick)


func submit(intents: Array, editable := false, entry := "quick") -> void:
	if _locked or _cleared or not _targets.is_empty():
		return
	_targets = intents.duplicate(true)
	_finished = false
	if editable:
		_quick_page = false
	_edited(entry)
	if not editable:
		_commit()


func _quick(intent: Variant, append := false) -> void:
	if not append and not _targets.is_empty():
		return
	if intent is Vector2i:
		_append({"kind": "step", "direction": intent}, not append)
	elif intent == "wait":
		_append({"kind": "wait"}, not append)
	else:
		select_target(intent, not append)


func _append(entry: Variant, quick := false) -> void:
	if _locked or _cleared or _outside:
		return
	_finished = false
	if entry is Dictionary:
		entry = entry.duplicate()
		if _push.get(entry.kind, false) and not (quick and entry.kind == "step"):
			_set_push(entry, true)
		if entry.kind == "strike" and _pull:
			entry.pull = true
	_targets.append(entry)
	_edited("quick" if quick else "")
	if quick:
		_commit()


func show_preview(view: Dictionary) -> void:
	origin = view.get("origin", Vector2.ZERO)
	_valid = view.valid
	_remaining = view.get("remaining", 0)
	_outside = false
	_heading.text = "Plan" if _wave else "Strike order"
	_people = view.get("people", {})
	for row in _rows.get_children():
		_rows.remove_child(row)
		row.queue_free()
	if view.marks.is_empty():
		for i in _targets.size():
			_add_row(
				i,
				(_targets[i] if _wave else {"kind": "strike", "target": _targets[i]}).merged(
					{"start": 0, "end": 0, "impact": 0, "outside": false, "invalid": true}
				)
			)
	for i in view.marks.size():
		_outside = _outside or view.marks[i].outside
		_add_row(i, view.marks[i])
	_empty.visible = _targets.is_empty()
	_rows.get_parent().visible = not _empty.visible
	if _empty.visible:
		_message(
			(
				"Right-click for a quick strike."
				if not _at_place
				else "Tap field or arrows + P to aim."
			),
			SOFT
		)
	elif _valid and _targets.back() is Dictionary and _targets.back().kind == "reserve":
		_message("Always · Prepare 70 ticks · Pay on trigger", TEAL)
	elif _valid:
		_message("Tap section to change its condition." if _active else "Ready to commit.", TEAL)
	else:
		_message(view.reason, WARN)
	set_locked(_locked)


func set_locked(value: bool) -> void:
	_locked = value
	_toggle.disabled = value
	for button: Button in _buttons.values():
		button.disabled = value
	_panel_state()
	for choice: Button in _choices:
		choice.disabled = value or _choices[choice] == _fixture
	_person.text = "Person" if _at_place else "✓ Person"
	_place.text = "✓ Place" if _at_place else "Place"
	_person.disabled = value or _cleared or not _at_place
	_place.disabled = value or _cleared or _at_place
	_reuse.disabled = value or _cleared or not _previous.has(_wave)
	_review.disabled = value or not _finished or not _has_swings
	_highlight(_place if _at_place else _person, _person if _at_place else _place)
	for button: Button in _movement.get_children():
		button.disabled = value or _outside or _cleared
	_retry_button.disabled = value
	_undo_button.disabled = value or _targets.is_empty()
	_clear_button.disabled = _undo_button.disabled
	_commit_button.disabled = _undo_button.disabled or not _valid
	for button: Button in _rows.find_children("*", "Button", true, false):
		button.disabled = value or _finished
	if value:
		_message("Playing actions…" if _wave else "Playing strikes…", BRASS)


func accepted(intents: Array) -> void:
	source = "hand"
	_previous[_wave] = intents.duplicate(true)
	set_locked(true)


func finish(
	cleared: bool, defeated := false, has_swings := false, remaining := 0, state := {}
) -> void:
	origin = state.get("player", Vector2.ZERO)
	_people = state.get("hp", {}).duplicate()
	_remaining = remaining
	_outside = false
	_targets.clear()
	_finished = true
	_has_swings = has_swings
	_cleared = cleared
	if cleared:
		_editing_effort = false
	set_locked(false)
	_heading.text = "Last plan" if _wave else "Last strikes"
	if defeated:
		_message("Defeated. Review or retry.", WARN)
		return
	_message(
		(
			"Room clear. Retry to play again."
			if cleared
			else ("Chart the next window." if _wave else "Pick a target for the next window.")
		),
		TEAL
	)


func review_caption(text: String) -> void:
	_message(text, BRASS)


func show_pull(index: int, end: int) -> void:
	var row := _rows.get_child(index)
	var timing: Label = row.get_node("Timing")
	timing.text = "Pulled"
	var caption: Label = row.get_node("Caption")
	caption.tooltip_text = "Stopped · Ready %d" % end


func _notification(what: int) -> void:
	if what in [NOTIFICATION_APPLICATION_FOCUS_OUT, NOTIFICATION_WM_WINDOW_FOCUS_OUT]:
		quick.stop("Focus lost")


func _input(event: InputEvent) -> void:
	if not is_visible_in_tree():
		return
	if quick.handle(self, event):
		get_viewport().set_input_as_handled()
		return
	if not event is InputEventKey or not event.pressed:
		return
	# Entry and page changes can leave the viewport without a focus owner.
	# Once inside the editor, let Godot traverse and scroll the controls.
	if event.keycode == KEY_TAB and not get_viewport().gui_get_focus_owner():
		var buttons := _column.find_children("*", "Button", true, false)
		if event.shift_pressed:
			buttons.reverse()
		for button: Button in buttons:
			if button.is_visible_in_tree() and not button.disabled:
				button.grab_focus()
				get_viewport().set_input_as_handled()
				return
	# Take Enter before a button with mouse focus can consume ui_accept.
	if event.keycode not in [KEY_BACKSPACE, KEY_ENTER, KEY_KP_ENTER, KEY_R]:
		return
	get_viewport().set_input_as_handled()
	if _locked or event.echo:
		return
	match event.keycode:
		KEY_BACKSPACE:
			_undo()
		KEY_ENTER, KEY_KP_ENTER:
			_commit()
		KEY_R:
			retried.emit()


func _commit() -> void:
	if not _commit_button.disabled:
		committed.emit(_targets.duplicate(true))


func _undo() -> void:
	if not _undo_button.disabled:
		_remove(_targets.size() - 1)


func _remove(index: int) -> void:
	if _locked or _finished:
		return
	_targets.remove_at(index)
	_edited()


func _clear() -> void:
	if _locked or _finished:
		return
	_targets.clear()
	_edited()


func _earlier(index: int) -> void:
	if _locked or _finished:
		return
	var target: Variant = _targets.pop_at(index)
	_targets.insert(index - 1, target)
	_edited()


func _section(index: int) -> void:
	if _locked or _finished:
		return
	var entry: Dictionary = _targets[index]
	var reached: bool = index > 0 and _targets[index - 1].kind == "step"
	match entry.get("section", ""):
		"always":
			if reached:
				entry.section = "reached"
			else:
				entry.erase("section")
		"reached":
			entry.erase("section")
		_:
			entry.section = "always"
	_edited()


func _add_row(index: int, mark: Dictionary) -> void:
	var row := HBoxContainer.new()
	row.add_theme_constant_override("separation", 3 if _wave else 6)
	_rows.add_child(row)
	row.name = ("Action%d" if _wave else "Strike%d") % (index + 1)
	var color := WARN if mark.outside else TEAL
	var number := _label(row, "%02d" % (index + 1), 14, color)
	number.size_flags_horizontal = SIZE_SHRINK_BEGIN
	var caption := "Wait"
	var detail := "Start %d   ·   End %d" % [mark.start, mark.end]
	if mark.kind == "strike":
		caption = "Strike %s" % mark.get("target", "Place")
		if mark.has("target") and mark.has("invalid") and _people.get(mark.target, 0.0) <= 0:
			caption = "%s missing" % mark.target
			color = WARN
		detail = "Start %d   ·   Impact %d   ·   End %d" % [mark.start, mark.impact, mark.end]
	elif mark.kind == "reserve":
		var side: String = Practice.DIRECTIONS.get(mark.prefer, "First")
		caption = (
			"Dodge " + Practice.DIRECTIONS[mark.evade] if mark.response == "dodge" else "Parry"
		)
		caption += " · " + side + (" · Repeat" if mark.repeat else "")
		detail += " · Always · Prepare 70 ticks"
	elif mark.kind == "step":
		caption = "Pass →" if mark.has("pass") else Practice.DIRECTIONS[mark.direction]
	if mark.has("pull"):
		caption += " · Pull"
	if mark.has("invalid"):
		color = WARN
	var target := _label(row, caption, 13 if _active else 15, color if _active else IVORY)
	target.name = "Caption"
	if mark.kind == "reserve" or mark.has("pull"):
		target.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
		target.size_flags_stretch_ratio = 2.5
	if _wave and mark.kind in _push:
		var effort := _button(row, "Push" if mark.has("push") else "Easy", _toggle_row.bind(index))
		effort.name = "Push%d" % (index + 1)
		effort.size_flags_horizontal = SIZE_SHRINK_END
		effort.add_theme_font_size_override("font_size", 12)
		effort.tooltip_text = "Switch between comfortable and pushed effort."
		if mark.has("push"):
			effort.add_theme_color_override("font_color", BRASS)
		if _active:
			target.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
			target.size_flags_stretch_ratio = 2.0
	if _active and index > 0 and mark.kind != "reserve":
		var label: String = {"reached": "If reached", "always": "Always", "": "Continue"}[mark.get(
			"section", ""
		)]
		var section := _button(row, label, _section.bind(index))
		section.name = "Section%d" % (index + 1)
		section.add_theme_font_size_override("font_size", 12)
		section.tooltip_text = "Cycle section. If reached requires the preceding step."
		section.size_flags_horizontal = SIZE_SHRINK_END
	target.tooltip_text = detail
	if _wave and not mark.outside and not mark.has("invalid"):
		var time := "Impact %d" % mark.impact if mark.has("impact") else "Start %d" % mark.start
		if mark.kind == "reserve":
			time = "%d–%d" % [mark.start, mark.end]
		elif _active:
			time = str(mark.get("impact", mark.start))
		var timing := _label(row, time, 12, SOFT)
		timing.name = "Timing"
		timing.size_flags_horizontal = SIZE_SHRINK_END
	target.mouse_filter = MOUSE_FILTER_STOP
	if mark.outside:
		_label(row, "Outside", 13, color)
	if index > 0:
		var earlier := _button(row, "↑", _earlier.bind(index))
		earlier.name = "Earlier"
		earlier.tooltip_text = "Move earlier"
		earlier.size_flags_horizontal = SIZE_SHRINK_END
	var remove := _button(row, "×", _remove.bind(index))
	remove.name = "Remove"
	remove.size_flags_horizontal = SIZE_SHRINK_END
	remove.tooltip_text = "Remove action"


func _message(message: String, color: Color) -> void:
	_status.text = message
	_status.add_theme_color_override("font_color", color)


func _bar() -> HBoxContainer:
	var bar := HBoxContainer.new()
	bar.add_theme_constant_override("separation", 6)
	_column.add_child(bar)
	return bar


func _label(parent: Control, caption: String, points: int, color: Color) -> Label:
	var label := Label.new()
	label.text = caption
	label.add_theme_font_override("font", INTER)
	label.add_theme_font_size_override("font_size", points)
	label.add_theme_color_override("font_color", color)
	label.size_flags_horizontal = SIZE_EXPAND_FILL
	parent.add_child(label)
	return label


func _button(parent: Control, caption: String, action: Callable) -> Button:
	var button := Button.new()
	button.name = caption
	button.text = caption
	button.custom_minimum_size = Vector2(34, 28 if parent.get_parent() == _rows else 32)
	button.size_flags_horizontal = SIZE_EXPAND_FILL
	button.add_theme_font_override("font", INTER)
	button.add_theme_font_size_override("font_size", 14)
	button.add_theme_color_override("font_color", IVORY)
	button.add_theme_color_override("font_disabled_color", Color("#8fa0ad"))
	button.add_theme_stylebox_override("normal", _style(Color("#202b34"), Color("#455661")))
	button.add_theme_stylebox_override("hover", _style(Color("#31404a"), TEAL))
	button.add_theme_stylebox_override("disabled", _style(Color("#192129"), Color("#2a353e")))
	button.add_theme_stylebox_override("pressed", _style(INK, BRASS))
	button.pressed.connect(action)
	button.gui_input.connect(_touch.bind(button))
	parent.add_child(button)
	return button


# This project disables touch-to-mouse emulation.
func _touch(event: InputEvent, button: Button) -> void:
	if (
		event is InputEventScreenTouch
		and event.pressed
		and not event.canceled
		and not button.disabled
	):
		button.accept_event()
		button.pressed.emit()


func _style(fill: Color, line: Color) -> StyleBoxFlat:
	var style := StyleBoxFlat.new()
	style.bg_color = fill
	style.border_color = line
	style.set_border_width_all(1)
	style.set_corner_radius_all(4)
	style.content_margin_left = 5
	style.content_margin_right = 5
	return style
